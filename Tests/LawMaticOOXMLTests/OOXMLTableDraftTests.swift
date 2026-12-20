#if os(macOS)
import AppKit
import Testing
@testable import LawMaticOOXML

@Suite("New OOXML table drafts")
@MainActor
struct OOXMLTableDraftTests {
    @Test("Blank draft has a legal paragraph anchor and real table identity")
    func blankDraft() throws {
        let blank = NSAttributedString(string: "")
        let package = try OOXMLPackage.tableDraft(from: blank, pageLayout: .a4)
        let main = try #require(package.parts[OOXMLPackage.mainDocumentPath])
        #expect(try OOXMLDocumentXML(data: main).paragraphTexts == [""])
        let result = try package.insertingTableWithTarget(
            rows: 2, columns: 3, atEditorUTF16Location: 0, editorText: "\n"
        )
        let edited = try OOXMLPackage(data: result.data)
        let table = try #require(edited.tableCatalog().tables.first)
        #expect(result.tableID == table.id)
        #expect(table.cells.count == 6)
        #expect(table.cells.first?.row == 0)
        #expect(table.cells.first?.column == 0)
        #expect(try edited.documentLayout().primaryPageLayout == .a4)
    }

    @Test("Styled and terminal empty paragraphs stay exact after insertion")
    func preservesStyledText() throws {
        let source = "  Условия <&> 🦋 e\u{301}\tподпись  \nОкончание\n\n"
        let text = NSMutableAttributedString(string: source, attributes: [.font: NSFont.systemFont(ofSize: 13)])
        let marker = (source as NSString).range(of: "Условия")
        text.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 13), range: marker)
        let style = NSMutableParagraphStyle()
        style.alignment = .justified
        style.headIndent = 20
        style.firstLineHeadIndent = 35
        style.paragraphSpacing = 8
        style.tabStops = [NSTextTab(textAlignment: .right, location: 100)]
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
        let package = try OOXMLPackage.tableDraft(from: text, pageLayout: .a4)
        let draftMain = try #require(package.parts[OOXMLPackage.mainDocumentPath])
        #expect(try OOXMLDocumentXML(data: draftMain).paragraphTexts.joined(separator: "\n").utf16.elementsEqual(source.utf16))

        // EOF is a real empty paragraph, not a cursor past the OOXML body.
        let result = try package.insertingTableWithTarget(
            rows: 2, columns: 2, atEditorUTF16Location: text.length, editorText: source + "\n"
        )
        let edited = try OOXMLPackage(data: result.data)
        let main = try #require(edited.parts[OOXMLPackage.mainDocumentPath])
        let doc = try XMLDocument(data: main)
        let topLevel = try doc.nodes(forXPath: "//*[local-name()='body']/*[local-name()='p']")
        #expect(topLevel.count == 4)
        #expect(result.tableID == (try edited.tableCatalog()).tables.first?.id)
        #expect(try doc.nodes(forXPath: "//*[local-name()='r'][./*[local-name()='t']='Условия']/*[local-name()='rPr']/*[local-name()='b']").count == 1)
        #expect(try doc.nodes(forXPath: "//*[local-name()='ind']/@*[local-name()='firstLine']").first?.stringValue == "300")
        #expect(try doc.nodes(forXPath: "//*[local-name()='spacing']/@*[local-name()='after']").first?.stringValue == "160")
        #expect(try doc.nodes(forXPath: "//*[local-name()='tabs']/*[local-name()='tab']/@*[local-name()='pos']").first?.stringValue == "2000")
        #expect(try doc.nodes(forXPath: "//*[local-name()='sz-cs']|//@*[local-name()='first-line']").isEmpty)
    }

    @Test("Real target identifies the inserted table even when placed before an identical table")
    func identifiesExactTable() throws {
        let content = NSAttributedString(string: "Сначала\nПотом")
        let package = try OOXMLPackage.tableDraft(from: content, pageLayout: .a4)
        let first = try package.insertingTableWithTarget(
            rows: 1, columns: 1, atEditorUTF16Location: content.length, editorText: content.string + "\n"
        )
        let prior = try OOXMLPackage(data: first.data)
        let result = try prior.insertingTableWithTarget(
            rows: 1, columns: 1, atEditorUTF16Location: 0, editorText: "Сначала\nПотом\n\n"
        )
        let tables = try OOXMLPackage(data: result.data).tableCatalog().tables
        #expect(tables.count == 2)
        #expect(result.tableID == tables.first?.id)
        #expect(result.tableID != tables.last?.id)
    }

    @Test("Editing a new table and typing in a cell preserve surrounding split-run spaces")
    func preservesWhitespaceAcrossStructuralAndTextSaves() throws {
        let source = "ВВОДНАЯ 👩🏽‍💻 КУРСИВ\nКонец\n"
        let text = NSMutableAttributedString(string: source, attributes: [.font: NSFont.systemFont(ofSize: 12)])
        let before = (source as NSString).range(of: "ВВОДНАЯ")
        let after = (source as NSString).range(of: "КУРСИВ")
        text.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 15), range: before)
        text.addAttribute(.font, value: NSFontManager.shared.convert(.systemFont(ofSize: 12), toHaveTrait: .italicFontMask), range: after)
        let draft = try OOXMLPackage.tableDraft(from: text, pageLayout: .a4)
        let initial = try draft.insertingTableWithTarget(
            rows: 1, columns: 2, atEditorUTF16Location: text.length, editorText: source + "\n"
        )
        let tableID = try #require(initial.tableID)
        let first = try OOXMLPackage(data: initial.data)
        let edited = try first.editingTableStructure(tableID: tableID, row: 0, column: 0, edit: .insertRowAfter)
        let package = try OOXMLPackage(data: edited)
        let base = try NSAttributedString(
            data: edited, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
            documentAttributes: nil
        )
        let imported = try package.editorProjection(from: base).attributedString
        let live = NSMutableAttributedString(attributedString: imported)
        var location: Int?
        live.enumerateAttribute(.ooxmlTableCellID, in: NSRange(location: 0, length: live.length)) { value, range, stop in
            if value is String {
                location = range.location
                stop.pointee = true
            }
        }
        let offset = try #require(location)
        live.insert(NSAttributedString(string: "Данные 👩🏽‍💻", attributes: [
            .font: NSFont.systemFont(ofSize: 12), .underlineStyle: NSUnderlineStyle.single.rawValue
        ]), at: offset)
        let saved = try OOXMLPackage(data: package.applying(
            original: OOXMLEditorSnapshot(attributedString: imported),
            edited: OOXMLEditorSnapshot(attributedString: live)
        ))
        let main = try #require(saved.parts[OOXMLPackage.mainDocumentPath])
        let paragraphs = try OOXMLDocumentXML(data: main).paragraphTexts
        #expect(paragraphs[0].utf16.elementsEqual("ВВОДНАЯ 👩🏽‍💻 КУРСИВ".utf16))
        #expect(paragraphs[1] == "Конец")
        #expect(paragraphs.contains("Данные 👩🏽‍💻"))
        let xml = try XMLDocument(data: main)
        let properties = try xml.nodes(forXPath: "//*[local-name()='tc']//*[local-name()='rPr']/*")
        let items = properties.compactMap(\.localName)
        #expect(items.starts(with: ["rFonts", "sz", "szCs", "u"]))
    }

    @Test("Enter keeps new paragraphs in the cell that owns the insertion, including empty cells")
    func preservesCellOwnershipAtParagraphSeams() throws {
        let body = NSAttributedString(string: "Before\nAfter")
        let draft = try OOXMLPackage.tableDraft(from: body, pageLayout: .a4)
        let created = try draft.insertingTableWithTarget(
            rows: 1, columns: 2, atEditorUTF16Location: 7, editorText: body.string + "\n"
        )
        let blank = try OOXMLPackage(data: created.data)
        let mainPath = OOXMLPackage.mainDocumentPath
        let xml = try XMLDocument(data: try #require(blank.parts[mainPath]))
        let cells = try xml.nodes(forXPath: "//*[local-name()='tc']/*[local-name()='p']").compactMap { $0 as? XMLElement }
        try #require(cells.count == 2)
        OOXMLDocumentXML.appendClipboardText("LEFT 👩🏽‍💻", style: .init(isBold: true), to: cells[0])
        let data = try blank.dataByUpdatingParts(updating: [mainPath: xml.xmlData()])
        let source = try OOXMLPackage(data: data)
        let raw = try NSAttributedString(data: data, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
                                         documentAttributes: nil)
        let original = try source.editorProjection(from: raw).attributedString
        let table = try #require(source.tableCatalog().tables.first)
        let ranges = table.cells.map { cell -> NSRange? in
            var result: NSRange?
            original.enumerateAttribute(.ooxmlTableCellID, in: NSRange(location: 0, length: original.length)) {
                if $0 as? String == cell.id { result = $1; $2.pointee = true }
            }
            return result
        }
        let left = try #require(ranges[0]), right = try #require(ranges[1])
        for (insertion, owning, expected) in [(NSMaxRange(left) - 1, left, [3, 1]), (right.location, right, [1, 3])] {
            let buffer = NSMutableAttributedString(attributedString: original)
            buffer.insert(NSAttributedString(string: "\n\n",
                  attributes: original.attributes(at: owning.location, effectiveRange: nil)), at: insertion)
            let saved = try OOXMLPackage(data: source.applying(original: .init(attributedString: original),
                                                              edited: .init(attributedString: buffer)))
            let result = try #require(saved.tableCatalog().tables.first)
            #expect(result.cells.map { $0.paragraphIndices.count } == expected)
            let savedXML = try OOXMLDocumentXML(data: try #require(saved.parts[mainPath]))
            #expect(savedXML.paragraphTexts.filter { !$0.isEmpty } == ["Before", "LEFT 👩🏽‍💻", "After"])
            #expect(saved.parts.filter { $0.key != mainPath } == source.parts.filter { $0.key != mainPath })
        }
        let unowned = NSMutableAttributedString(attributedString: original)
        unowned.insert(NSAttributedString(string: "\n"), at: NSMaxRange(left))
        #expect(throws: OOXMLPackageError.unsupportedParagraphStructureChange) {
            _ = try source.applying(original: .init(attributedString: original), edited: .init(attributedString: unowned))
        }
    }

    @Test("Rich content which AppKit could silently flatten is refused")
    func refusesUnsupportedProjection() {
        let highlight = NSAttributedString(string: "text", attributes: [.backgroundColor: NSColor.yellow])
        #expect(throws: OOXMLPackageError.unsafeStructuralParagraphEdit) {
            _ = try OOXMLPackage.tableDraft(from: highlight, pageLayout: .a4)
        }
        let block = NSTextTableBlock(table: NSTextTable(), startingRow: 0, rowSpan: 1, startingColumn: 0, columnSpan: 1)
        let paragraph = NSMutableParagraphStyle()
        paragraph.textBlocks = [block]
        #expect(throws: OOXMLPackageError.unsafeStructuralParagraphEdit) {
            _ = try OOXMLPackage.tableDraft(
                from: NSAttributedString(string: "cell", attributes: [.paragraphStyle: paragraph]),
                pageLayout: .a4
            )
        }
    }
}
#endif
