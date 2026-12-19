#if os(macOS)
import Foundation

/// A validated, local raster and its inline frame in document points.
public struct OOXMLClipboardImage: Sendable {
    public let data: Data
    public let fileExtension: String
    public let widthPoints: Double
    public let heightPoints: Double
    public init(data: Data, fileExtension: String, widthPoints: Double, heightPoints: Double) {
        self.data=data; self.fileExtension=fileExtension
        self.widthPoints=widthPoints; self.heightPoints=heightPoints
    }
}

/// An already verified rectangle from a local clipboard representation.
public struct OOXMLClipboardTable: Sendable {
    public struct Run: Sendable {
        public let text: String
        public let style: OOXMLEditorTextStyle
        public init(_ text: String, style: OOXMLEditorTextStyle) { self.text = text; self.style = style }
    }
    public struct Paragraph: Sendable {
        public enum Inline: Sendable {
            case text(Run)
            case image(OOXMLClipboardImage)
        }
        public let inlines: [Inline]
        public var runs: [Run] { inlines.compactMap { if case let .text(value)=$0 { value } else { nil } } }
        public var images: [OOXMLClipboardImage] { inlines.compactMap { if case let .image(value)=$0 { value } else { nil } } }
        public let alignment: OOXMLEditorParagraphStyle.Alignment
        public init(runs: [Run], alignment: OOXMLEditorParagraphStyle.Alignment) {
            self.init(inlines:runs.map(Inline.text),alignment:alignment)
        }
        public init(inlines: [Inline], alignment: OOXMLEditorParagraphStyle.Alignment) {
            self.inlines=inlines; self.alignment=alignment
        }
        var editorText: String {
            inlines.map {
                switch $0 {
                case let .text(value): value.text
                case .image: String(OOXMLImageCatalog.objectCharacter)
                }
            }.joined()
        }
    }
    public struct Cell: Sendable {
        public let paragraphs: [Paragraph]
        public let fillRGB: String?
        public let vertical: String
        public init(paragraphs: [Paragraph], fillRGB: String? = nil, vertical: String = "top") {
            self.paragraphs = paragraphs
            self.fillRGB = fillRGB
            self.vertical = vertical
        }
    }
    public struct Row: Sendable {
        public let cells: [Cell]
        public let repeatsHeader: Bool
        public let keepsTogether: Bool
        public init(cells: [Cell], repeatsHeader: Bool = false, keepsTogether: Bool = false) {
            self.cells = cells
            self.repeatsHeader = repeatsHeader
            self.keepsTogether = keepsTogether
        }
    }
    public struct Border: Sendable {
        public let eighthPoints: Int
        public let colorRGB: String
        public init(eighthPoints: Int, colorRGB: String) {
            self.eighthPoints = eighthPoints
            self.colorRGB = colorRGB
        }
    }
    public let widthsTwips: [Int]
    public let rows: [Row]
    public let border: Border?
    public let horizontalPaddingTwips: Int

    public init(widthsTwips: [Int], rows: [Row], border: Border? = nil, horizontalPaddingTwips: Int = 80) {
        self.widthsTwips = widthsTwips
        self.rows = rows
        self.border = border
        self.horizontalPaddingTwips = horizontalPaddingTwips
    }

    public var totalWidthPoints: Double {
        Double(widthsTwips.reduce(0) { $0 + min(max(0, $1), 20_000) }) / 20
    }
}

/// Top-level ordinary Word fragments remain ordered and are applied as one edit.
public struct OOXMLClipboardFragment: Sendable {
    public enum Block: Sendable {
        case paragraph(OOXMLClipboardTable.Paragraph)
        case table(OOXMLClipboardTable)
    }

    public static let maximumTables = 32
    public static let maximumCells = 512
    public static let maximumParagraphs = 1024
    public static let maximumUTF16Units = 100_000

    public let blocks: [Block]
    public init(blocks: [Block]) { self.blocks = blocks }
    public var tables: [OOXMLClipboardTable] {
        blocks.compactMap { if case let .table(value) = $0 { value } else { nil } }
    }
    public var inlineImages: [OOXMLClipboardImage] {
        blocks.flatMap { block -> [OOXMLClipboardImage] in
            if case let .paragraph(value)=block { return value.images }
            return []
        }
    }
}

public typealias OOXMLClipboardTableFragment = OOXMLClipboardFragment

public enum OOXMLClipboardTableError: LocalizedError, Equatable {
    case unsupportedSource
    case unsupportedDestination
    case conflictingAlternatives
    case tooWide

    public var errorDescription: String? {
        switch self {
        case .unsupportedSource:
            "Эту таблицу нельзя вставить целиком. Документ не изменён."
        case .unsupportedDestination:
            "Поставьте курсор в обычный абзац вне таблицы и повторите вставку."
        case .conflictingAlternatives:
            "Версии фрагмента в буфере различаются. Чтобы не потерять текст или таблицу, вставка отменена. Скопируйте фрагмент ещё раз или по частям."
        case .tooWide:
            "Таблица шире доступного поля страницы. Документ не изменён."
        }
    }
}

public extension OOXMLPackage {
    /// Only the main story XML changes. The real w:tbl goes exactly at the
    /// caret, splitting the paragraph if needed, instead of skipping its suffix.
    func insertingClipboardTable(_ input: OOXMLClipboardTable, at location: Int,
                                 editorText: String) throws -> (data: Data, tableID: String, paragraphTexts: [String]) {
        let result = try insertingClipboardTableFragment(.init(blocks: [.table(input)]),
                                                         at: location, editorText: editorText)
        // A successfully staged fragment always contains a verified table.
        guard let tableID = result.tableIDs.first else { throw OOXMLClipboardTableError.unsupportedSource }
        return (result.data, tableID, result.paragraphTexts)
    }

    /// Splice all tables and intervening paragraph blocks without publishing an
    /// intermediate package. Refuse adjacency that Word would merge.
    func insertingClipboardTableFragment(_ input: OOXMLClipboardTableFragment, at location: Int,
                                         editorText: String) throws
        -> (data: Data, tableIDs: [String], paragraphTexts: [String], addedMediaPaths: [String]) {
        try insertingClipboardTableFragment(input, replacing: NSRange(location: location, length: 0), editorText: editorText)
    }

    /// The original paragraph's surrounding runs survive either side of an
    /// ordinary single-paragraph selection. The model never pre-deletes it.
    func insertingClipboardTableFragment(_ input: OOXMLClipboardTableFragment, replacing range: NSRange,
                                         editorText: String) throws
        -> (data: Data, tableIDs: [String], paragraphTexts: [String], addedMediaPaths: [String]) {
        let location = range.location
        let sourceFailure = OOXMLClipboardTableError.unsupportedSource
        let sourceTables = input.tables
        guard (1...OOXMLClipboardTableFragment.maximumTables).contains(sourceTables.count),
              input.blocks.count <= OOXMLClipboardTableFragment.maximumParagraphs + sourceTables.count
        else { throw sourceFailure }
        var units = 0, cellCount = 0, paragraphCount = 0
        func charge(_ paragraph: OOXMLClipboardTable.Paragraph) throws {
            paragraphCount += 1
            guard paragraphCount <= OOXMLClipboardTableFragment.maximumParagraphs else { throw sourceFailure }
            for run in paragraph.runs {
                units += run.text.utf16.count
                guard units <= OOXMLClipboardTableFragment.maximumUTF16Units else { throw sourceFailure }
            }
        }
        var lastWasTable = false
        for block in input.blocks {
            switch block {
            case let .paragraph(value):
                try charge(value)
                lastWasTable = false
            case let .table(table):
                guard !lastWasTable, (1...63).contains(table.widthsTwips.count),
                      (1...63).contains(table.rows.count) else { throw sourceFailure }
                lastWasTable = true
                for row in table.rows {
                    guard row.cells.count == table.widthsTwips.count else { throw sourceFailure }
                    cellCount += row.cells.count
                    guard cellCount <= OOXMLClipboardTableFragment.maximumCells else { throw sourceFailure }
                    for cell in row.cells {
                        for paragraph in cell.paragraphs {
                            guard paragraph.images.isEmpty else { throw sourceFailure }
                            try charge(paragraph)
                        }
                    }
                }
            }
        }

        let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let failure = OOXMLClipboardTableError.unsupportedDestination
        guard let main = parts[Self.mainDocumentPath], main.count <= 8 * 1024 * 1024,
              location >= 0, location != NSNotFound, range.length >= 0,
              range.length <= OOXMLClipboardTableFragment.maximumUTF16Units
        else { throw failure }
        let baseline = try OOXMLDocumentXML(data: main).paragraphTexts
        let actual = OOXMLDocumentXML.editorParagraphTexts(editorText)
        func same(_ a: [String], _ b: [String]) -> Bool {
            a.count == b.count && zip(a, b).allSatisfy { $0.0.utf16.elementsEqual($0.1.utf16) }
        }
        guard !actual.isEmpty, same(baseline, actual) else { throw failure }
        let xml = try XMLDocument(data: main, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
        guard xml.dtd == nil, let root = xml.rootElement(), root.uri == w,
              root.resolveNamespace(forName: "w:p")?.stringValue == w,
              let body = root.elements(forLocalName: "body", uri: w).first else { throw failure }
        let paragraphs = try body.nodes(forXPath: ".//*[local-name()='p']").compactMap { $0 as? XMLElement }
        guard paragraphs.count == actual.count else { throw failure }
        let end = actual.reduce(0) { $0 + $1.utf16.count + 1 } - 1
        guard location <= end || (location == end + 1 && editorText.utf16.last == 10) else { throw failure }
        let cut = min(location, end)
        var cursor = 0
        guard let index = actual.firstIndex(where: { line in
            if cut <= cursor + line.utf16.count { return true }
            cursor += line.utf16.count + 1
            return false
        }) else { throw failure }
        let anchor = paragraphs[index]
        let text = actual[index] as NSString
        let offset = cut - cursor
        guard anchor.parent === body, anchor.uri == w, range.length <= text.length - offset,
              location == cut || range.length == 0,
              Self.compoundPasteTargetIsOutsideComplexField(anchor, in: body)
        else { throw failure }
        let endOffset = offset + range.length
        guard [offset, endOffset].allSatisfy({
            $0 == text.length || text.rangeOfComposedCharacterSequence(at: $0).location == $0
        }) else { throw failure }

        var insertedNodes: [XMLElement] = []
        var insertedTables: [XMLElement] = []
        var insertedText: [String] = []
        var media = input.inlineImages.isEmpty ? nil : try ClipboardMediaBatch(parts:parts,document:xml)
        for block in input.blocks {
            switch block {
            case let .paragraph(value):
                insertedNodes.append(try Self.makeClipboardParagraph(value,word:w) { image in
                    guard media != nil else { throw sourceFailure }
                    return try media!.makeInlineRun(image)
                })
                insertedText.append(value.editorText)
            case let .table(table):
                let rendered = try Self.makeClipboardTable(table, word: w)
                insertedNodes.append(rendered)
                insertedTables.append(rendered)
                insertedText += table.rows.flatMap { row in
                    row.cells.flatMap { cell in cell.paragraphs.map { $0.runs.map(\.text).joined() } }
                }
            }
        }
        try OOXMLDocumentXML.materializeLiteralSpaceNodes(in: xml)
        let parts: (left: XMLElement, right: XMLElement)
        if range.length == 0 {
            parts = try SectionBreakXML.split(anchor, at: offset, literal: text, word: w)
        } else {
            let atEnd = try SectionBreakXML.split(anchor, at: endOffset, literal: text, word: w)
            let atStart = try SectionBreakXML.split(atEnd.left, at: offset, literal: text.substring(to: endOffset) as NSString, word: w)
            if offset == 0, endOffset < text.length {
                // In this case only the right original passage survives.
                atEnd.right.attributes = anchor.attributes?.compactMap { $0.copy() as? XMLNode }
            }
            atStart.right.detach()
            parts = (atStart.left, atEnd.right)
        }
        let insertAt = parts.right.index
        for (index, entry) in insertedNodes.enumerated() { body.insertChild(entry, at: insertAt + index) }
        var projectedText = [String]()
        if offset == 0 { parts.left.detach() }
        else { projectedText.append(text.substring(to: offset)) }
        projectedText += insertedText
        let suffixIsReal = endOffset < text.length || text.length == 0
        let following = (body.children ?? []).dropFirst(parts.right.index + 1).compactMap { $0 as? XMLElement }
        let terminalTable = insertedNodes.last?.localName == "tbl" &&
            !following.contains(where: { $0.localName != "sectPr" || $0.uri != w })
        if suffixIsReal || terminalTable {
            projectedText.append(text.substring(from: endOffset))
        } else {
            parts.right.detach()
        }

        // Consecutive w:tbl with the same style are one table in Word. Do not
        // corrupt a nearby existing table or manufacture an unselected blank.
        let siblings = (body.children ?? []).compactMap { $0 as? XMLElement }
        for table in insertedTables {
            guard let index = siblings.firstIndex(where: { $0 === table }) else { throw failure }
            if index > 0, siblings[index-1].uri == w, siblings[index-1].localName == "tbl" { throw failure }
            if index+1 < siblings.count, siblings[index+1].uri == w, siblings[index+1].localName == "tbl" { throw failure }
        }
        var expected = baseline
        expected.replaceSubrange(index...index, with: projectedText)
        let newMain = xml.xmlData(options: [.nodePreserveAll])
        guard same(try OOXMLDocumentXML(data: newMain).paragraphTexts, expected) else { throw failure }
        let topLevel = try body.nodes(forXPath: ".//*[local-name()='tbl' and not(ancestor::*[local-name()='tbl'])]")
        let ids = try insertedTables.map { entry -> String in
            guard let tableIndex = topLevel.firstIndex(where: { $0 === entry }) else { throw failure }
            return "table-\(tableIndex)"
        }
        let data = try media?.archive(main:newMain) ?? dataByUpdatingParts(updating:[Self.mainDocumentPath:newMain])
        let catalog = try OOXMLPackage(data: data).tableCatalog()
        for (id, table) in zip(ids, sourceTables) {
            guard let created = catalog.tables.first(where: { $0.id == id }),
                  created.rowCount == table.rows.count,
                  created.columnWidthsPoints == table.widthsTwips.map({ Double($0) / 20 }),
                  created.cells.count == table.rows.count * table.widthsTwips.count,
                  created.cells.allSatisfy({ $0.columnSpan == 1 && $0.rowSpan == 1 })
            else { throw failure }
        }
        return (data,ids,expected,media?.added ?? [])
    }

    private static func makeClipboardParagraph(_ value:OOXMLClipboardTable.Paragraph, word:String,
                                               picture:((OOXMLClipboardImage)throws->XMLElement)? = nil)
        throws -> XMLElement {
        let p = XMLElement(name:"w:p",uri:word), pPr = XMLElement(name:"w:pPr",uri:word)
        let jc = XMLElement(name:"w:jc",uri:word)
        jc.addAttribute(XMLNode.attribute(withName:"w:val",uri:word,stringValue:value.alignment.rawValue) as! XMLNode)
        pPr.addChild(jc)
        p.addChild(pPr)
        for piece in value.inlines {
            guard case let .text(run)=piece else {
                guard case let .image(image)=piece, let picture else { throw OOXMLClipboardTableError.unsupportedSource }
                p.addChild(try picture(image))
                continue
            }
            guard !run.text.unicodeScalars.contains(where: {
                ($0.value < 32 && $0.value != 9) || [0x2028,0x2029,0xFFFC,0xFFFE,0xFFFF].contains($0.value)
            }),
            run.style.fontSize.map({ $0.isFinite && (1...300).contains($0) }) != false,
            run.style.foregroundRGB.map({ rgb in rgb.utf8.count == 6 && rgb.utf8.allSatisfy {
                (48...57).contains($0) || (65...70).contains($0)
            } }) != false else { throw OOXMLClipboardTableError.unsupportedSource }
            if !run.text.isEmpty { OOXMLDocumentXML.appendClipboardText(run.text, style: run.style, to: p) }
        }
        return p
    }

    private static func makeClipboardTable(_ input: OOXMLClipboardTable, word: String) throws -> XMLElement {
        let unsupported = OOXMLClipboardTableError.unsupportedSource
        let n = input.widthsTwips.count
        func validColor(_ rgb: String) -> Bool {
            rgb.utf8.count == 6 && rgb.utf8.allSatisfy { (48...57).contains($0) || (65...70).contains($0) }
        }
        guard (1...63).contains(n), (1...63).contains(input.rows.count), n * input.rows.count <= 512,
              input.widthsTwips.allSatisfy({ (60...20_000).contains($0) }),
              (0...720).contains(input.horizontalPaddingTwips),
              input.rows.allSatisfy({ $0.cells.count == n }) else { throw unsupported }
        func node(_ name: String, _ attributes: [(String,String)] = []) -> XMLElement {
            let result = XMLElement(name: "w:\(name)", uri: word)
            for (key, value) in attributes {
                result.addAttribute(XMLNode.attribute(withName: "w:\(key)", uri: word, stringValue: value) as! XMLNode)
            }
            return result
        }
        let table = node("tbl")
        let tblPr = node("tblPr")
        table.addChild(tblPr)
        tblPr.addChild(node("tblW", [("w", String(input.widthsTwips.reduce(0,+))), ("type", "dxa")]))
        if let border = input.border {
            guard validColor(border.colorRGB), (2...96).contains(border.eighthPoints) else { throw unsupported }
            let borders = node("tblBorders")
            for edge in ["top", "left", "bottom", "right", "insideH", "insideV"] {
                borders.addChild(node(edge, [("val", "single"), ("sz", String(border.eighthPoints)), ("color", border.colorRGB)]))
            }
            tblPr.addChild(borders)
        }
        tblPr.addChild(node("tblLayout", [("type","fixed")]))
        let margins = node("tblCellMar")
        for (side, twips) in [("top",0),("left",input.horizontalPaddingTwips),
                              ("bottom",0),("right",input.horizontalPaddingTwips)] {
            margins.addChild(node(side, [("w",String(twips)),("type","dxa")]))
        }
        tblPr.addChild(margins)
        let grid = node("tblGrid")
        for width in input.widthsTwips { grid.addChild(node("gridCol", [("w",String(width))])) }
        table.addChild(grid)
        for row in input.rows {
            let tr = node("tr")
            if row.keepsTogether || row.repeatsHeader {
                let pr = node("trPr")
                if row.keepsTogether { pr.addChild(node("cantSplit")) }
                if row.repeatsHeader { pr.addChild(node("tblHeader")) }
                tr.addChild(pr)
            }
            table.addChild(tr)
            for (i, value) in row.cells.enumerated() {
                guard (1...64).contains(value.paragraphs.count), ["top","center","bottom"].contains(value.vertical) else { throw unsupported }
                let cell = node("tc"), pr = node("tcPr")
                pr.addChild(node("tcW", [("w",String(input.widthsTwips[i])),("type","dxa")]))
                if let fill = value.fillRGB {
                    guard validColor(fill) else { throw unsupported }
                    pr.addChild(node("shd", [("val","clear"),("color","auto"),("fill",fill)]))
                }
                if value.vertical != "top" { pr.addChild(node("vAlign",[("val",value.vertical)])) }
                cell.addChild(pr)
                tr.addChild(cell)
                for paragraph in value.paragraphs {
                    cell.addChild(try makeClipboardParagraph(paragraph, word: word))
                }
            }
        }
        return table
    }
}
#endif

