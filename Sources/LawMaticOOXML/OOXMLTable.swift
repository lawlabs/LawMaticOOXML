import AppKit
import Foundation

public extension NSAttributedString.Key {
    static let ooxmlTableID = NSAttributedString.Key("com.lawmatic.ooxml.table-id")
    static let ooxmlTableCellID = NSAttributedString.Key("com.lawmatic.ooxml.table-cell-id")
}

public struct OOXMLTableBorder: Equatable, Sendable {
    public let style: String
    public let widthPoints: Double
    public let colorRGB: String?

    public init(style: String = "single", widthPoints: Double = 0.5, colorRGB: String? = nil) {
        self.style = style
        self.widthPoints = widthPoints
        self.colorRGB = colorRGB
    }
}

public struct OOXMLTableCell: Equatable, Sendable, Identifiable {
    public let id: String
    public let row: Int
    public let column: Int
    public let rowSpan: Int
    public let columnSpan: Int
    public let paragraphIndices: [Int]
    public let widthPoints: Double
    public let fillRGB: String?
    public let marginsPoints: [Double]
    public let borders: [OOXMLTableBorder?]

    public init(
        id: String,
        row: Int,
        column: Int,
        rowSpan: Int,
        columnSpan: Int,
        paragraphIndices: [Int],
        widthPoints: Double,
        fillRGB: String?,
        marginsPoints: [Double],
        borders: [OOXMLTableBorder?]
    ) {
        self.id = id
        self.row = row
        self.column = column
        self.rowSpan = rowSpan
        self.columnSpan = columnSpan
        self.paragraphIndices = paragraphIndices
        self.widthPoints = widthPoints
        self.fillRGB = fillRGB
        self.marginsPoints = marginsPoints
        self.borders = borders
    }
}

public struct OOXMLTableDescriptor: Equatable, Sendable, Identifiable {
    public let id: String
    public let columnWidthsPoints: [Double]
    public let rowCount: Int
    public let cells: [OOXMLTableCell]

    public init(id: String, columnWidthsPoints: [Double], rowCount: Int, cells: [OOXMLTableCell]) {
        self.id = id
        self.columnWidthsPoints = columnWidthsPoints
        self.rowCount = rowCount
        self.cells = cells
    }
}

public struct OOXMLTableCatalog: Equatable, Sendable {
    public let tables: [OOXMLTableDescriptor]
    public init(tables: [OOXMLTableDescriptor] = []) { self.tables = tables }
    public static let empty = OOXMLTableCatalog()
}

extension OOXMLPackage {
    public func tableCatalog() throws -> OOXMLTableCatalog {
        guard let data = parts[Self.mainDocumentPath] else {
            throw OOXMLPackageError.missingMainDocument
        }
        let document = try XMLDocument(data: data, options: [.nodePreserveAll])
        let stylesDocument = try parts["word/styles.xml"].map {
            try XMLDocument(data: $0, options: [.nodePreserveAll])
        }
        let allParagraphs = try document.nodes(
            forXPath: "//*[local-name()='body']//*[local-name()='p']"
        ).compactMap { $0 as? XMLElement }
        let paragraphIndices = Dictionary(uniqueKeysWithValues: allParagraphs.enumerated().map {
            (ObjectIdentifier($0.element), $0.offset)
        })
        let tableNodes = try document.nodes(
            forXPath: "//*[local-name()='body']//*[local-name()='tbl' and not(ancestor::*[local-name()='tbl'])]"
        ).compactMap { $0 as? XMLElement }
        var tables: [OOXMLTableDescriptor] = []
        for (tableIndex, table) in tableNodes.enumerated() {
            let grid = table.lmTableChild("tblGrid")?.children?.compactMap { $0 as? XMLElement }
                .filter { $0.lmTableLocalName == "gridCol" }
                .compactMap { $0.lmTableTwips("w") } ?? []
            let rows = table.children?.compactMap { $0 as? XMLElement }
                .filter { $0.lmTableLocalName == "tr" } ?? []
            let tableProperties = table.lmTableChild("tblPr")
            let styleID = tableProperties?.lmTableChild("tblStyle")?.lmTableAttribute("val")
            let styled = Self.tableStyleProperties(styleID: styleID, document: stylesDocument)
            let tableBorders = Self.readBorderMap(
                tableProperties?.lmTableChild("tblBorders"),
                inherited: styled.borders
            )
            let tableMargins = Self.readMargins(
                tableProperties?.lmTableChild("tblCellMar"),
                inherited: styled.margins
            )
            let tableColumnCount = max(
                1,
                grid.count,
                rows.map { row in
                    row.children?.compactMap { $0 as? XMLElement }
                        .filter { $0.lmTableLocalName == "tc" }
                        .reduce(0) { total, cell in
                            total + max(1, cell.lmTableChild("tcPr")?
                                .lmTableChild("gridSpan")?.lmTableIntValue ?? 1)
                        } ?? 0
                }.max() ?? 0
            )

            final class MutableCell {
                let row: Int
                let column: Int
                let columnSpan: Int
                var rowSpan = 1
                var paragraphs: [Int]
                let width: Double
                let fill: String?
                let margins: [Double]
                let borders: [OOXMLTableBorder?]

                init(row: Int, column: Int, columnSpan: Int, paragraphs: [Int], width: Double, fill: String?, margins: [Double], borders: [OOXMLTableBorder?]) {
                    self.row = row
                    self.column = column
                    self.columnSpan = columnSpan
                    self.paragraphs = paragraphs
                    self.width = width
                    self.fill = fill
                    self.margins = margins
                    self.borders = borders
                }
            }

            var cells: [MutableCell] = []
            var activeVertical: [Int: MutableCell] = [:]
            for (rowIndex, row) in rows.enumerated() {
                var column = 0
                var occupiedThisRow = Set<Int>()
                for cellElement in row.children?.compactMap({ $0 as? XMLElement })
                    .filter({ $0.lmTableLocalName == "tc" }) ?? [] {
                    while occupiedThisRow.contains(column) { column += 1 }
                    let properties = cellElement.lmTableChild("tcPr")
                    let span = max(1, properties?.lmTableChild("gridSpan")?.lmTableIntValue ?? 1)
                    let merge = properties?.lmTableChild("vMerge")
                    let mergeValue = merge?.lmTableAttribute("val")
                    let paragraphs = (try? cellElement.nodes(forXPath: ".//*[local-name()='p']"))?
                        .compactMap { ($0 as? XMLElement).flatMap { paragraphIndices[ObjectIdentifier($0)] } } ?? []
                    let width = properties?.lmTableChild("tcW")?.lmTableTwips("w")
                        ?? grid.dropFirst(column).prefix(span).reduce(0, +)
                    let fill = properties?.lmTableChild("shd")?.lmTableAttribute("fill")
                    let margins = Self.readMargins(properties?.lmTableChild("tcMar"), inherited: tableMargins)
                    let inheritedBorders = Self.cellBorders(
                        from: tableBorders,
                        row: rowIndex,
                        rowCount: rows.count,
                        column: column,
                        columnSpan: span,
                        columnCount: tableColumnCount
                    )
                    let borders = Self.readBorders(
                        properties?.lmTableChild("tcBorders"),
                        inherited: inheritedBorders
                    )

                    if merge != nil, mergeValue == nil || mergeValue == "continue",
                       let existing = activeVertical[column] {
                        existing.rowSpan += 1
                        existing.paragraphs += paragraphs
                    } else {
                        let cell = MutableCell(
                            row: rowIndex,
                            column: column,
                            columnSpan: span,
                            paragraphs: paragraphs,
                            width: width,
                            fill: fill,
                            margins: margins,
                            borders: borders
                        )
                        cells.append(cell)
                        if mergeValue == "restart" {
                            for index in column..<(column + span) { activeVertical[index] = cell }
                        } else {
                            for index in column..<(column + span) { activeVertical.removeValue(forKey: index) }
                        }
                    }
                    for index in column..<(column + span) { occupiedThisRow.insert(index) }
                    column += span
                }
            }
            let inferredColumns = max(
                grid.count,
                cells.map { $0.column + $0.columnSpan }.max() ?? 1
            )
            let widths = grid.isEmpty
                ? Array(repeating: 72.0, count: inferredColumns)
                : grid
            let tableID = "table-\(tableIndex)"
            tables.append(OOXMLTableDescriptor(
                id: tableID,
                columnWidthsPoints: widths,
                rowCount: rows.count,
                cells: cells.enumerated().map { ordinal, cell in
                    OOXMLTableCell(
                        id: "\(tableID)-cell-\(ordinal)",
                        row: cell.row,
                        column: cell.column,
                        rowSpan: cell.rowSpan,
                        columnSpan: cell.columnSpan,
                        paragraphIndices: cell.paragraphs,
                        widthPoints: cell.width,
                        fillRGB: cell.fill,
                        marginsPoints: cell.margins,
                        borders: cell.borders
                    )
                }
            ))
        }
        return OOXMLTableCatalog(tables: tables)
    }

    /// Inserts a real block-level `w:tbl` beside the paragraph containing the
    /// editor caret while preserving all unrelated package parts and XML nodes.
    public func insertingTable(
        rows: Int,
        columns: Int,
        atEditorUTF16Location location: Int,
        editorText: String
    ) throws -> Data {
        guard (1...63).contains(rows), (1...63).contains(columns),
              let data = parts[Self.mainDocumentPath] else {
            throw OOXMLPackageError.unsafeStructuralParagraphEdit
        }
        let document = try XMLDocument(data: data, options: [.nodePreserveAll])
        let paragraphs = try document.nodes(
            forXPath: "//*[local-name()='body']//*[local-name()='p']"
        ).compactMap { $0 as? XMLElement }
        let editorParagraphs = OOXMLDocumentXML.editorParagraphTexts(editorText)
        guard !paragraphs.isEmpty, paragraphs.count == editorParagraphs.count else {
            throw OOXMLPackageError.unsafeTextMapping
        }

        var cursor = 0
        var paragraphIndex = paragraphs.count - 1
        var offsetInParagraph = (editorParagraphs.last! as NSString).length
        for (index, text) in editorParagraphs.enumerated() {
            let length = (text as NSString).length
            if location <= cursor + length {
                paragraphIndex = index
                offsetInParagraph = max(0, location - cursor)
                break
            }
            cursor += length + 1
        }

        let anchor = paragraphs[paragraphIndex]
        guard let parent = anchor.parent as? XMLElement,
              parent.lmTableLocalName == "body" || parent.lmTableLocalName == "tc",
              let anchorIndex = parent.children?.firstIndex(where: { $0 === anchor }) else {
            throw OOXMLPackageError.unsafeStructuralParagraphEdit
        }
        let contentWidth = (try? documentLayout().primaryPageLayout.contentWidthPoints) ?? 468
        let table = Self.makeTable(
            rows: rows,
            columns: columns,
            totalWidthTwips: Int((contentWidth * 20).rounded())
        )
        parent.insertChild(table, at: anchorIndex + (offsetInParagraph == 0 ? 0 : 1))

        var updatedParts = parts
        updatedParts[Self.mainDocumentPath] = document.xmlData(options: [.nodePreserveAll])
        return try Self.createArchive(parts: updatedParts)
    }

    private static func makeTable(rows: Int, columns: Int, totalWidthTwips: Int) -> XMLElement {
        let table = XMLElement(name: "w:tbl")
        let properties = XMLElement(name: "w:tblPr")
        let width = XMLElement(name: "w:tblW")
        width.lmAddTableAttribute("w", value: String(totalWidthTwips))
        width.lmAddTableAttribute("type", value: "dxa")
        properties.addChild(width)

        let borders = XMLElement(name: "w:tblBorders")
        for edge in ["top", "left", "bottom", "right", "insideH", "insideV"] {
            let border = XMLElement(name: "w:\(edge)")
            border.lmAddTableAttribute("val", value: "single")
            border.lmAddTableAttribute("sz", value: "4")
            border.lmAddTableAttribute("color", value: "000000")
            borders.addChild(border)
        }
        properties.addChild(borders)
        table.addChild(properties)

        let columnWidth = max(1, totalWidthTwips / columns)
        let grid = XMLElement(name: "w:tblGrid")
        for _ in 0..<columns {
            let column = XMLElement(name: "w:gridCol")
            column.lmAddTableAttribute("w", value: String(columnWidth))
            grid.addChild(column)
        }
        table.addChild(grid)

        for _ in 0..<rows {
            let row = XMLElement(name: "w:tr")
            for _ in 0..<columns {
                let cell = XMLElement(name: "w:tc")
                let cellProperties = XMLElement(name: "w:tcPr")
                let cellWidth = XMLElement(name: "w:tcW")
                cellWidth.lmAddTableAttribute("w", value: String(columnWidth))
                cellWidth.lmAddTableAttribute("type", value: "dxa")
                cellProperties.addChild(cellWidth)
                cell.addChild(cellProperties)
                cell.addChild(XMLElement(name: "w:p"))
                row.addChild(cell)
            }
            table.addChild(row)
        }
        return table
    }

    private static func readMargins(_ element: XMLElement?, inherited: [Double] = [4, 4, 4, 4]) -> [Double] {
        let names = ["left", "top", "right", "bottom"]
        return names.enumerated().map { index, name in
            element?.lmTableChild(name)?.lmTableTwips("w") ?? inherited[index]
        }
    }

    private struct ResolvedTableStyle {
        var margins: [Double] = [4, 4, 4, 4]
        var borders: [String: OOXMLTableBorder] = [:]
    }

    private static func tableStyleProperties(
        styleID: String?,
        document: XMLDocument?
    ) -> ResolvedTableStyle {
        guard let styleID, let document else { return ResolvedTableStyle() }
        let styles = (try? document.nodes(
            forXPath: "//*[local-name()='style' and @*[local-name()='type']='table']"
        ))?.compactMap { $0 as? XMLElement } ?? []
        let byID = Dictionary(uniqueKeysWithValues: styles.compactMap { style -> (String, XMLElement)? in
            guard let id = style.lmTableAttribute("styleId") else { return nil }
            return (id, style)
        })

        func resolve(_ id: String, visited: Set<String>) -> ResolvedTableStyle {
            guard !visited.contains(id), let style = byID[id] else { return ResolvedTableStyle() }
            var visited = visited
            visited.insert(id)
            var result = style.lmTableChild("basedOn")?.lmTableAttribute("val")
                .map { resolve($0, visited: visited) } ?? ResolvedTableStyle()
            let properties = style.lmTableChild("tblPr")
            result.margins = readMargins(
                properties?.lmTableChild("tblCellMar"),
                inherited: result.margins
            )
            result.borders = readBorderMap(
                properties?.lmTableChild("tblBorders"),
                inherited: result.borders
            )
            return result
        }
        return resolve(styleID, visited: [])
    }

    private static func readBorderMap(
        _ element: XMLElement?,
        inherited: [String: OOXMLTableBorder] = [:]
    ) -> [String: OOXMLTableBorder] {
        var result = inherited
        for name in ["left", "top", "right", "bottom", "insideH", "insideV"] {
            guard let value = element?.lmTableChild(name) else { continue }
            let style = value.lmTableAttribute("val") ?? "single"
            if style == "nil" || style == "none" {
                result.removeValue(forKey: name)
            } else {
                result[name] = OOXMLTableBorder(
                    style: style,
                    widthPoints: (Double(value.lmTableAttribute("sz") ?? "") ?? 4) / 8,
                    colorRGB: value.lmTableAttribute("color")
                )
            }
        }
        return result
    }

    private static func cellBorders(
        from tableBorders: [String: OOXMLTableBorder],
        row: Int,
        rowCount: Int,
        column: Int,
        columnSpan: Int,
        columnCount: Int
    ) -> [OOXMLTableBorder?] {
        [
            tableBorders[column == 0 ? "left" : "insideV"],
            tableBorders[row == 0 ? "top" : "insideH"],
            tableBorders[column + columnSpan >= columnCount ? "right" : "insideV"],
            tableBorders[row + 1 >= rowCount ? "bottom" : "insideH"]
        ]
    }

    private static func readBorders(
        _ element: XMLElement?,
        inherited: [OOXMLTableBorder?] = [nil, nil, nil, nil]
    ) -> [OOXMLTableBorder?] {
        let names = ["left", "top", "right", "bottom"]
        return names.enumerated().map { index, name in
            guard let border = element?.lmTableChild(name) else { return inherited[index] }
            let style = border.lmTableAttribute("val") ?? "single"
            if style == "nil" || style == "none" { return nil }
            return OOXMLTableBorder(
                style: style,
                widthPoints: (Double(border.lmTableAttribute("sz") ?? "") ?? 4) / 8,
                colorRGB: border.lmTableAttribute("color")
            )
        }
    }
}

enum OOXMLTableProjection {
    static func apply(_ catalog: OOXMLTableCatalog, to value: NSMutableAttributedString) {
        guard !catalog.tables.isEmpty else { return }
        let ranges = paragraphRanges(in: value.string)
        for descriptor in catalog.tables {
            let table = NSTextTable()
            table.numberOfColumns = max(1, descriptor.columnWidthsPoints.count)
            table.collapsesBorders = true
            for cell in descriptor.cells {
                let block = NSTextTableBlock(
                    table: table,
                    startingRow: cell.row,
                    rowSpan: cell.rowSpan,
                    startingColumn: cell.column,
                    columnSpan: cell.columnSpan
                )
                block.setContentWidth(cell.widthPoints, type: .absoluteValueType)
                let edges: [NSRectEdge] = [.minX, .minY, .maxX, .maxY]
                for (index, edge) in edges.enumerated() {
                    block.setWidth(
                        cell.marginsPoints[index],
                        type: .absoluteValueType,
                        for: .padding,
                        edge: edge
                    )
                    if let border = cell.borders[index] {
                        block.setBorderColor(color(border.colorRGB) ?? .black, for: edge)
                        block.setWidth(
                            max(0.25, border.widthPoints),
                            type: .absoluteValueType,
                            for: .border,
                            edge: edge
                        )
                    }
                }
                if let fill = color(cell.fillRGB) { block.backgroundColor = fill }
                for paragraphIndex in cell.paragraphIndices where ranges.indices.contains(paragraphIndex) {
                    let range = ranges[paragraphIndex]
                    guard range.length > 0 else { continue }
                    let existing = value.attribute(.paragraphStyle, at: range.location, effectiveRange: nil)
                        as? NSParagraphStyle
                    let style = (existing?.mutableCopy() as? NSMutableParagraphStyle)
                        ?? NSMutableParagraphStyle()
                    style.textBlocks = [block]
                    value.addAttribute(.paragraphStyle, value: style, range: range)
                    value.addAttribute(.ooxmlTableID, value: descriptor.id, range: range)
                    value.addAttribute(.ooxmlTableCellID, value: cell.id, range: range)
                }
            }
        }
    }

    private static func color(_ rgb: String?) -> NSColor? {
        guard let rgb, rgb != "auto", rgb.count == 6,
              let value = Int(rgb, radix: 16) else { return nil }
        return NSColor(
            calibratedRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }

    private static func paragraphRanges(in text: String) -> [NSRange] {
        let source = text as NSString
        guard source.length > 0 else { return [NSRange(location: 0, length: 0)] }
        var ranges: [NSRange] = []
        var location = 0
        while location < source.length {
            let range = source.paragraphRange(for: NSRange(location: location, length: 0))
            ranges.append(range)
            location = NSMaxRange(range)
        }
        return ranges
    }
}

private extension XMLNode {
    var lmTableLocalName: String? { localName ?? name?.split(separator: ":").last.map(String.init) }
}

private extension XMLElement {
    func lmTableChild(_ localName: String) -> XMLElement? {
        children?.compactMap { $0 as? XMLElement }.first { $0.lmTableLocalName == localName }
    }

    func lmTableAttribute(_ localName: String) -> String? {
        attributes?.first { $0.lmTableLocalName == localName }?.stringValue
    }

    func lmAddTableAttribute(_ localName: String, value: String) {
        addAttribute(XMLNode.attribute(withName: "w:\(localName)", stringValue: value) as! XMLNode)
    }

    var lmTableIntValue: Int? { lmTableAttribute("val").flatMap(Int.init) }
    func lmTableTwips(_ localName: String) -> Double? {
        lmTableAttribute(localName).flatMap(Double.init).map { $0 / 20 }
    }
}
