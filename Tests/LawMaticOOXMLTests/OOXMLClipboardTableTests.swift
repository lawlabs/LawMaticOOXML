#if os(macOS)
import Foundation
import Testing
@testable import LawMaticOOXML

@Suite("Structural clipboard tables")
struct OOXMLClipboardTableTests {
    private let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    private let package = "http://schemas.openxmlformats.org/package/2006"
    private let office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    private func fixture(_ body: String) throws -> OOXMLPackage {
        let types = """
        <Types xmlns="\(package)/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
        </Types>
        """
        let rels = """
        <Relationships xmlns="\(package)/relationships"><Relationship Id="rId1" Type="\(office)/officeDocument" Target="word/document.xml"/></Relationships>
        """
        let main = "<w:document xmlns:w=\"\(w)\"><w:body>\(body)<w:sectPr/></w:body></w:document>"
        let parts = ["[Content_Types].xml": types, "_rels/.rels": rels, "word/document.xml": main,
                     "customXml/untouched.xml": "<preserve>raw</preserve>"].mapValues { Data($0.utf8) }
        return try OOXMLPackage(data: OOXMLPackage.createArchive(parts: parts))
    }

    private func rectangle() -> OOXMLClipboardTable {
        func cell(_ text: String, bold: Bool = false, fill: String? = nil,
                  align: OOXMLEditorParagraphStyle.Alignment = .left) -> OOXMLClipboardTable.Cell {
            let run = OOXMLClipboardTable.Run(text, style: .init(isBold: bold, fontName: "Arial", fontSize: 12))
            return .init(paragraphs: [.init(runs: text.isEmpty ? [] : [run], alignment: align)], fillRGB: fill)
        }
        return .init(widthsTwips: [1500,2200,2800], rows: [
            .init(cells: [cell("Header ", bold: true, fill: "DCEAF7"), cell("Этап", align: .center), cell("Сумма")], repeatsHeader: true),
            .init(cells: [cell("Заявка"), cell("", fill: "FFF2CC"), cell("1 250,00", align: .right)])
        ], border: .init(eighthPoints: 4, colorRGB: "000000"), horizontalPaddingTwips: 108)
    }

    @Test("True mid-paragraph split preserves both sides and authors exact grid including an empty shaded cell")
    func midParagraph() throws {
        let body = """
        <w:p><w:pPr><w:jc w:val="center"/></w:pPr><w:r><w:rPr><w:i/></w:rPr><w:t xml:space="preserve">ПРЕ 👩🏽‍💻 ПОСТ </w:t></w:r></w:p>
        <w:p><w:r><w:t xml:space="preserve"> END </w:t></w:r></w:p>
        """
        let old = try fixture(body)
        let cut = "ПРЕ 👩🏽‍💻 ".utf16.count
        let result = try old.insertingClipboardTable(rectangle(), at: cut, editorText: "ПРЕ 👩🏽‍💻 ПОСТ \n END \n")
        #expect(result.paragraphTexts == ["ПРЕ 👩🏽‍💻 ", "Header ", "Этап", "Сумма", "Заявка", "", "1 250,00", "ПОСТ ", " END "])
        let next = try OOXMLPackage(data: result.data)
        #expect(next.parts.keys.filter { next.parts[$0] != old.parts[$0] } == ["word/document.xml"])
        let grid = try #require(try next.tableCatalog().tables.first)
        #expect(grid.rowCount == 2 && grid.cells.count == 6)
        #expect(grid.columnWidthsPoints == [75,110,140])
        let xml = try XMLDocument(data: #require(next.parts["word/document.xml"]))
        #expect(try xml.nodes(forXPath: "//*[local-name()='tbl']//*[local-name()='shd']/@*[local-name()='fill']").map(\.stringValue) == ["DCEAF7","FFF2CC"])
        #expect(try xml.nodes(forXPath: "//*[local-name()='tbl']//*[local-name()='tblHeader']").count == 1)
        #expect(try xml.nodes(forXPath: "//*[local-name()='body']/*[local-name()='p']//*[local-name()='i']").count == 2)
    }

    @Test("A table replaces only an exact selected text range in one ordinary paragraph")
    func selectionReplacement() throws {
        let old = try fixture("""
            <w:p><w:r><w:rPr><w:b/></w:rPr><w:t>ЛЕВО👩🏽‍💻</w:t></w:r>
              <w:r><w:rPr><w:i/></w:rPr><w:t>ПРАВО</w:t></w:r></w:p>
            <w:p><w:r><w:t>NEXT</w:t></w:r></w:p>
            """)
        let editorText = "ЛЕВО👩🏽‍💻ПРАВО\nNEXT\n"
        let fragment = OOXMLClipboardTableFragment(blocks: [.table(rectangle())])
        let target = (editorText as NSString).range(of: "👩🏽‍💻")
        let result = try old.insertingClipboardTableFragment(fragment, replacing: target, editorText: editorText)
        #expect(result.paragraphTexts == ["ЛЕВО", "Header ", "Этап", "Сумма", "Заявка", "",
                                           "1 250,00", "ПРАВО", "NEXT"])
        let updated = try OOXMLPackage(data: result.data)
        #expect(updated.parts.keys.filter { updated.parts[$0] != old.parts[$0] } == ["word/document.xml"])
        let xml = try XMLDocument(data: #require(updated.parts["word/document.xml"]))
        let outerP = "//*[local-name()='body']/*[local-name()='p']"
        #expect(try xml.nodes(forXPath: outerP+"[1]//*[local-name()='b']").count == 1)
        #expect(try xml.nodes(forXPath: outerP+"[2]//*[local-name()='i']").count == 1)
        let atStart = try old.insertingClipboardTableFragment(fragment,
            replacing: .init(location: 0, length: 4), editorText: editorText)
        #expect(atStart.paragraphTexts.suffix(2) == ["👩🏽‍💻ПРАВО", "NEXT"])
        let whole = try old.insertingClipboardTableFragment(fragment, replacing:
            .init(location: 0, length: "ЛЕВО👩🏽‍💻ПРАВО".utf16.count), editorText: editorText)
        #expect(whole.paragraphTexts.count == 7 && whole.paragraphTexts.last == "NEXT")
        for invalid in [NSRange(location: target.location + 1, length: 1),
                        (editorText as NSString).range(of: "ПРАВО\nNEXT")] {
            #expect(throws: OOXMLClipboardTableError.unsupportedDestination) {
                try old.insertingClipboardTableFragment(fragment, replacing: invalid, editorText: editorText)
            }
        }
    }

    @Test("Boundaries avoid gratuitous blanks and preserve an editable paragraph after a terminal table")
    func boundaries() throws {
        let old = try fixture("<w:p><w:r><w:t>FIRST</w:t></w:r></w:p><w:p><w:r><w:t>LAST</w:t></w:r></w:p>")
        let baseline = "FIRST\nLAST\n"
        let atStart = try old.insertingClipboardTable(rectangle(), at: 0, editorText: baseline)
        #expect(atStart.paragraphTexts.suffix(2) == ["FIRST","LAST"])
        let atEnd = try old.insertingClipboardTable(rectangle(), at: baseline.utf16.count, editorText: baseline)
        #expect(atEnd.paragraphTexts.prefix(2) == ["FIRST","LAST"])
        #expect(atEnd.paragraphTexts.last == "")
    }

    @Test("Ordered independently sized tables, author text and blank paragraphs splice at exact Compose boundary")
    func orderedFragment() throws {
        let old = try fixture("<w:p><w:r><w:t>PRE👩🏽‍💻POST</w:t></w:r></w:p><w:p><w:r><w:t>SURVIVOR</w:t></w:r></w:p>")
        let mini = OOXMLClipboardTable(widthsTwips: [900], rows: [
            .init(cells: [.init(paragraphs: [.init(runs: [], alignment: .left)])])
        ])
        let word = OOXMLClipboardTable.Paragraph(runs: [.init("Начало", style:.init(isBold:true))], alignment:.center)
        let blank = OOXMLClipboardTable.Paragraph(runs: [], alignment:.left)
        let tail = OOXMLClipboardTable.Paragraph(runs: [.init("END", style:.init())], alignment:.left)
        let fragment = OOXMLClipboardTableFragment(blocks: [
            .paragraph(word), .table(rectangle()), .paragraph(blank), .paragraph(blank),
            .table(mini), .paragraph(tail)
        ])
        let result = try old.insertingClipboardTableFragment(fragment, at: "PRE👩🏽‍💻".utf16.count,
                                                              editorText:"PRE👩🏽‍💻POST\nSURVIVOR\n")
        #expect(result.tableIDs == ["table-0","table-1"])
        #expect(result.paragraphTexts == ["PRE👩🏽‍💻","Начало","Header ","Этап","Сумма","Заявка","",
                                         "1 250,00","","","","END","POST","SURVIVOR"])
        let next = try OOXMLPackage(data: result.data)
        #expect(next.parts.keys.filter { next.parts[$0] != old.parts[$0] } == ["word/document.xml"])
        let xml = try XMLDocument(data: #require(next.parts["word/document.xml"]))
        let nodes = try xml.nodes(forXPath: "//*[local-name()='body']/*").compactMap { $0 as? XMLElement }
        #expect(nodes.map(\.localName) == ["p","p","tbl","p","p","tbl","p","p","p","sectPr"])
        let catalog = try next.tableCatalog().tables
        #expect(catalog.map(\.columnWidthsPoints) == [[75,110,140],[45]])
        #expect(catalog.map { $0.cells.count } == [6,1])
    }

    @Test("Ambiguous table neighbors and over-budget ordered fragments refuse before writing")
    func orderedGuards() throws {
        let old = try fixture("<w:p><w:r><w:t>SAFE</w:t></w:r></w:p>")
        let table = rectangle()
        let bare = OOXMLClipboardTable.Paragraph(runs: [], alignment:.left)
        var oversized: [OOXMLClipboardTableFragment.Block] = []
        for _ in 0...OOXMLClipboardTableFragment.maximumTables {
            oversized.append(contentsOf:[.table(table),.paragraph(bare)])
        }
        for blocks: [OOXMLClipboardTableFragment.Block] in [[.table(table), .table(table)], oversized] {
            #expect(throws: OOXMLClipboardTableError.unsupportedSource) {
                try old.insertingClipboardTableFragment(.init(blocks:blocks), at:2, editorText:"SAFE\n")
            }
        }
        let adjacent = try fixture("<w:tbl><w:tr><w:tc><w:p><w:r><w:t>TABLE</w:t></w:r></w:p></w:tc></w:tr></w:tbl><w:p><w:r><w:t>SAFE</w:t></w:r></w:p>")
        #expect(throws: OOXMLClipboardTableError.unsupportedDestination) {
            try adjacent.insertingClipboardTableFragment(.init(blocks:[.table(table)]), at:6, editorText:"TABLE\nSAFE\n")
        }
    }

    @Test("No nested target, enclosing field, protected marker, or mismapped source")
    func refusesUnsafe() throws {
        for body in [
            "<w:tbl><w:tr><w:tc><w:p><w:r><w:t>MARK</w:t></w:r></w:p></w:tc></w:tr></w:tbl>",
            "<w:p><w:r><w:fldChar w:fldCharType=\"begin\"/></w:r></w:p><w:p><w:r><w:t>MARK</w:t></w:r></w:p><w:p><w:r><w:fldChar w:fldCharType=\"end\"/></w:r></w:p>",
            "<w:p><w:r><w:t>MARK</w:t><w:br w:type=\"page\"/></w:r></w:p>"
        ] {
            let old = try fixture(body)
            let xml = try OOXMLDocumentXML(data: #require(old.parts["word/document.xml"]))
            let flat = xml.paragraphTexts.joined(separator:"\n") + "\n"
            let mark = (flat as NSString).range(of:"MARK").location
            #expect(throws: (any Error).self) {
                try old.insertingClipboardTable(rectangle(), at: mark, editorText: flat)
            }
        }
    }
}
#endif

