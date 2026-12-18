#if os(macOS)
import AppKit
import Testing
@testable import LawMaticOOXML

@Suite("Next-page section breaks")
@MainActor
struct OOXMLNextPageSectionBreakTests {
    private let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    private let r = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private let rel = "http://schemas.openxmlformats.org/package/2006/relationships"

    private func fixture(body: String, start: Int? = nil, tailProperties: String = "") throws -> OOXMLPackage {
        let start = start.map { "<w:pgNumType w:start=\"\($0)\"/>" } ?? ""
        let main = """
        <w:document xmlns:w="\(w)" xmlns:r="\(r)" xmlns:w14="http://schemas.microsoft.com/office/word/2010/wordml">
        <w:body>\(body)<w:sectPr><w:headerReference w:type="default" r:id="header"/>
        <w:footerReference w:type="default" r:id="footer"/>
        <w:pgSz w:w="12240" w:h="15840"/><w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="720" w:footer="720" w:gutter="0"/>
        \(start)\(tailProperties)</w:sectPr></w:body></w:document>
        """
        let types = """
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>
        <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
        <Override PartName="/word/header1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml"/>
        <Override PartName="/word/footer1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml"/>
        </Types>
        """
        let strings = [
            "[Content_Types].xml": types,
            "_rels/.rels": "<Relationships xmlns=\"\(rel)\"><Relationship Id=\"root\" Type=\"\(r)/officeDocument\" Target=\"word/document.xml\"/></Relationships>",
            "word/_rels/document.xml.rels": """
            <Relationships xmlns="\(rel)"><Relationship Id="header" Type="\(r)/header" Target="header1.xml"/>
            <Relationship Id="footer" Type="\(r)/footer" Target="footer1.xml"/></Relationships>
            """,
            "word/document.xml": main,
            "word/header1.xml": "<w:hdr xmlns:w=\"\(w)\"><w:p><w:r><w:t>KEEP HEADER</w:t></w:r></w:p></w:hdr>",
            "word/footer1.xml": "<w:ftr xmlns:w=\"\(w)\"><w:p><w:fldSimple w:instr=\"PAGE\"><w:r><w:t>97</w:t></w:r></w:fldSimple></w:p></w:ftr>",
            "customXml/protected.xml": "<unchanged>opaque</unchanged>"
        ]
        return try OOXMLPackage(data: OOXMLPackage.createArchive(parts: strings.mapValues { Data($0.utf8) }))
    }

    private func main(_ package: OOXMLPackage) throws -> XMLDocument {
        try XMLDocument(data: #require(package.parts["word/document.xml"]), options: [.nodePreserveAll])
    }

    @Test("Splits one ordinary Unicode run, preserving both formats and inheritance")
    func midUnicodeRun() throws {
        let original = try fixture(body: """
        <w:p><w:r><w:t>LEAD</w:t></w:r></w:p>
        <w:p w14:paraId="ABCD1111"><w:pPr><w:spacing w:after="80"/><w:jc w:val="center"/></w:pPr>
        <w:r><w:rPr><w:b/><w:sz w:val="30"/></w:rPr><w:t xml:space="preserve">👩🏽‍💻  Left: Right </w:t></w:r>
        <w:r><w:rPr><w:i/></w:rPr><w:t>italic</w:t></w:r></w:p>
        <w:p><w:r><w:t>TAIL</w:t></w:r></w:p>
        """)
        let caret = "LEAD\n👩🏽‍💻  Left:".utf16.count
        let result = try original.insertingNextPageSectionBreak(atEditorUTF16Location: caret,
                                                               editorText: "LEAD\n👩🏽‍💻  Left: Right italic\nTAIL\n")
        let changed = try OOXMLPackage(data: result.data)
        #expect(result.normalizedCaret == caret + 1)
        #expect(changed.parts.keys.filter { changed.parts[$0] != original.parts[$0] } == ["word/document.xml"])
        #expect(try OOXMLDocumentXML(data: #require(changed.parts["word/document.xml"])).paragraphTexts
                == ["LEAD", "👩🏽‍💻  Left:", " Right italic", "TAIL"])
        let xml = try main(changed)
        let ps = try xml.nodes(forXPath: "//*[local-name()='body']/*[local-name()='p']")
        let section = try #require(ps[1].nodes(forXPath: "./*[local-name()='pPr']/*[local-name()='sectPr']").first)
        #expect(try section.nodes(forXPath: "./*[local-name()='headerReference' or local-name()='footerReference']").count == 2)
        #expect(try xml.nodes(forXPath: "//*[local-name()='body']/*[local-name()='sectPr']/*[local-name()='headerReference' or local-name()='footerReference']").isEmpty)
        #expect(try xml.nodes(forXPath: "//*[local-name()='br']").isEmpty)
        #expect(try ps[1].nodes(forXPath: ".//*[local-name()='b']").count == 1)
        #expect(try ps[2].nodes(forXPath: ".//*[local-name()='b']").count == 1)
        #expect(try ps[2].nodes(forXPath: ".//*[local-name()='i']").count == 1)
        #expect(try ps[2].nodes(forXPath: ".//*[local-name()='jc']").count == 1)
        #expect((ps[1] as? XMLElement)?.attributes?.contains { $0.localName == "paraId" } == true)
        #expect((ps[2] as? XMLElement)?.attributes?.contains { $0.localName == "paraId" } != true)
        let state = try changed.defaultSectionHeaderFooterState(for: .header, sectionIndex: 1)
        #expect(state.text == "KEEP HEADER" && state.isLinkedToPrevious && !state.restartsInSecondSection)
    }

    @Test("Word boundary behavior authors one real empty paragraph on the proper side")
    func boundaryAndEOF() throws {
        let body = "<w:p><w:r><w:t>Lead</w:t></w:r></w:p><w:p><w:r><w:t>Tail</w:t></w:r></w:p>"
        let source = try fixture(body: body, start: 2)
        for (offset, expected, boundary) in [
            (0, ["", "Lead", "Tail"], 0),
            (4, ["Lead", "", "Tail"], 0),
            (5, ["Lead", "", "Tail"], 1),
            (9, ["Lead", "Tail", ""], 1),
            (10, ["Lead", "Tail", ""], 1)
        ] {
            let value = try source.insertingNextPageSectionBreak(atEditorUTF16Location: offset, editorText: "Lead\nTail\n")
            let edited = try OOXMLPackage(data: value.data)
            #expect(try OOXMLDocumentXML(data: #require(edited.parts["word/document.xml"])).paragraphTexts == expected)
            let layouts = try edited.documentLayout().sections
            #expect(layouts[0].endParagraphIndex == boundary)
            #expect(layouts[1].startParagraphIndex == boundary + 1 && layouts[1].breakKind == .nextPage)
            let state = try edited.defaultSectionHeaderFooterState(for: .footer, sectionIndex: 1)
            #expect(state.restartsInSecondSection && state.documentStartPageNumber == 2 && state.text == nil)
            #expect(try edited.headerFooterCatalog().filter { $0.region == .footer }.allSatisfy {
                $0.linkedRestartsInSecondSection && $0.pageNumberRanges.count == 1
            })
        }
    }

    @Test("Rejects an invalid Unicode caret and unsupported body and section structure")
    func preservesProtectedMarkup() throws {
        let ordinary = try fixture(body: "<w:p><w:r><w:t>👩🏽‍💻 tail</w:t></w:r></w:p>")
        #expect(throws: OOXMLNextPageSectionBreakError.protectedParagraph) {
            try ordinary.insertingNextPageSectionBreak(atEditorUTF16Location: 1, editorText: "👩🏽‍💻 tail\n")
        }
        let plain = "<w:p><w:r><w:t>T</w:t></w:r></w:p>"
        for fragment in ["<w:tbl><w:tr><w:tc>\(plain)</w:tc></w:tr></w:tbl>",
                         "<w:p><w:fldSimple w:instr=\"PAGE\"><w:r><w:t>T</w:t></w:r></w:fldSimple></w:p>",
                         "<w:p><w:pPr><w:numPr/></w:pPr><w:r><w:t>T</w:t></w:r></w:p>",
                         "<w:p><w:pPr><w:pageBreakBefore/></w:pPr><w:r><w:t>T</w:t></w:r></w:p>"] {
            let input = try fixture(body: fragment)
            #expect(throws: OOXMLNextPageSectionBreakError.protectedParagraph) {
                try input.insertingNextPageSectionBreak(atEditorUTF16Location: 0, editorText: "T\n")
            }
        }
        for props in ["<w:cols w:num=\"2\"/>", "<w:titlePg/>", "<w:docGrid/><w:sectPrChange/>"] {
            let input = try fixture(body: plain, tailProperties: props)
            #expect(throws: OOXMLNextPageSectionBreakError.unsupportedDocument) {
                try input.insertingNextPageSectionBreak(atEditorUTF16Location: 0, editorText: "T\n")
            }
        }
    }
}
#endif
