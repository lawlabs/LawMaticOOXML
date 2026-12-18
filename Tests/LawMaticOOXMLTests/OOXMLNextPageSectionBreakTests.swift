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
    private func edited(_ source:OOXMLPackage, xml:XMLDocument,
                        extra:[String:Data]=[:]) throws -> OOXMLPackage {
        var parts=source.parts
        parts["word/document.xml"]=xml.xmlData(options:[.nodePreserveAll])
        for (path,data) in extra {parts[path]=data}
        return try OOXMLPackage(data:OOXMLPackage.createArchive(parts:parts))
    }

    private func cut(_ source:OOXMLPackage,caret:Int,text:String) throws -> OOXMLPackage {
        let added=try source.insertingNextPageSectionBreak(atEditorUTF16Location:caret,editorText:text)
        return try OOXMLPackage(data:added.data)
    }

    @Test("Deleting a Next Page break merges Unicode runs, keeps following page setup and explicit PAGE stories")
    func removeKeepsPageSetupAndStories() throws {
        let source=try fixture(body:"""
        <w:p><w:r><w:t>LEAD</w:t></w:r></w:p>
        <w:p><w:pPr><w:spacing w:after="80"/></w:pPr>
        <w:r><w:rPr><w:b/></w:rPr><w:t xml:space="preserve">👩🏽‍💻  Left:</w:t></w:r>
        <w:r><w:rPr><w:i/></w:rPr><w:t xml:space="preserve"> Right </w:t></w:r></w:p>
        <w:p><w:r><w:t>TAIL</w:t></w:r></w:p>
        """,start:2)
        let caret="LEAD\n👩🏽‍💻  Left:".utf16.count
        let split=try cut(source,caret:caret,text:"LEAD\n👩🏽‍💻  Left: Right \nTAIL\n")
        let xml=try main(split)
        let following=try #require(try xml.nodes(forXPath:"//*[local-name()='body']/*[local-name()='sectPr']").first as? XMLElement)
        let outgoing=try #require(try xml.nodes(forXPath:"//*[local-name()='pPr']/*[local-name()='sectPr']").first as? XMLElement)
        for (i,ref) in ((outgoing.children ?? []).compactMap{$0 as? XMLElement}.filter{
            ["headerReference","footerReference"].contains($0.localName ?? "")
        }).enumerated() {
            following.insertChild(try #require(ref.copy() as? XMLElement),at:i)
        }
        let margins=try #require(following.elements(forLocalName:"pgMar",uri:w).first)
        margins.attributes?.first{$0.localName=="left"}?.stringValue="2160"
        let number=try #require(following.elements(forLocalName:"pgNumType",uri:w).first)
        number.attributes?.first{$0.localName=="start"}?.stringValue="5"
        let right=try #require(try xml.nodes(forXPath:"//*[local-name()='body']/*[local-name()='p'][3]/*[local-name()='pPr']/*[local-name()='spacing']").first as? XMLElement)
        right.attributes?.first{$0.localName=="after"}?.stringValue="170"
        let input=try edited(split,xml:xml)
        let result=try input.removingNextPageSectionBreak(atEditorUTF16Location:caret+1,
             editorText:"LEAD\n👩🏽‍💻  Left:\n Right \nTAIL\n")
        let saved=try OOXMLPackage(data:result.data)
        #expect(result.normalizedCaret==caret)
        #expect(saved.parts.keys.filter {saved.parts[$0] != input.parts[$0]}==["word/document.xml"])
        #expect(try saved.documentLayout().sections.count==1)
        #expect(try saved.documentLayout().primaryPageLayout.marginLeftPoints==108)
        let controls=try saved.headerFooterCatalog()
        #expect(controls.map(\.sourcePartPath)==["word/footer1.xml","word/header1.xml"])
        let footer=try #require(controls.first{$0.region == .footer})
        #expect(footer.sectionStartPageNumber==5 && footer.pageNumberRanges.count==1)
        #expect(footer.replacingPageNumberFields(with:5).string=="5")
        let actual=try main(saved)
        #expect(try OOXMLDocumentXML(data:#require(saved.parts["word/document.xml"])).paragraphTexts ==
                 ["LEAD","👩🏽‍💻  Left: Right ","TAIL"])
        #expect(try actual.nodes(forXPath:"//*[local-name()='body']/*[local-name()='p'][2]//*[local-name()='b' or local-name()='i']").count==2)
        #expect(try actual.nodes(forXPath:"//*[local-name()='pPr']/*[local-name()='sectPr']").isEmpty)
        let spacing=try #require(try actual.nodes(forXPath:"//*[local-name()='body']/*[local-name()='p'][2]/*[local-name()='pPr']/*[local-name()='spacing']").first as? XMLElement)
        #expect(spacing.attributes?.first{$0.localName=="after"}?.stringValue=="80")
    }

    @Test("An explicitly blank following footer masks the preceding PAGE; missing header stops inheriting")
    func blankFooterMasksPreviousAndEmptySeam() throws {
        let source=try fixture(body:"<w:p><w:r><w:t>A</w:t></w:r></w:p><w:p><w:r><w:t>B</w:t></w:r></w:p>",start:2)
        let split=try cut(source,caret:2,text:"A\nB\n")
        let xml=try main(split)
        let final=try #require(try xml.nodes(forXPath:"//*[local-name()='body']/*[local-name()='sectPr']").first as? XMLElement)
        final.insertChild(try XMLElement(xmlString:"<w:footerReference xmlns:w=\"\(w)\" xmlns:r=\"\(r)\" w:type=\"default\" r:id=\"blank\"/>"),at:0)
        let relDoc=try XMLDocument(data:#require(split.parts["word/_rels/document.xml.rels"]))
        try #require(relDoc.rootElement()).addChild(try XMLElement(xmlString:"<Relationship xmlns=\"\(rel)\" Id=\"blank\" Type=\"\(r)/footer\" Target=\"footer2.xml\"/>"))
        let input=try edited(split,xml:xml,extra:[
            "word/_rels/document.xml.rels":relDoc.xmlData,
            "word/footer2.xml":Data("<w:ftr xmlns:w=\"\(w)\"><w:p/></w:ftr>".utf8)
        ])
        let result=try input.removingNextPageSectionBreak(atEditorUTF16Location:3,editorText:"A\n\nB\n")
        let saved=try OOXMLPackage(data:result.data)
        #expect(try OOXMLDocumentXML(data:#require(saved.parts["word/document.xml"])).paragraphTexts==["A","B"])
        #expect(try saved.headerFooterCatalog().map(\.sourcePartPath)==["word/footer2.xml"])
        #expect(saved.parts.keys.filter {saved.parts[$0] != input.parts[$0]}==["word/document.xml"])
    }

    @Test("Both linked next-page stories become explicit after direct removal, for an empty or nonempty seam")
    func removeKeepsFullyLinkedPair() throws {
        for (splitAt,broken) in [(0,"\nLEFT:RIGHT\n"),(5,"LEFT:\nRIGHT\n")] {
            let source=try fixture(body:"<w:p><w:r><w:t>LEFT:RIGHT</w:t></w:r></w:p>",start:2)
            let input=try cut(source,caret:splitAt,text:"LEFT:RIGHT\n")
            let result=try input.removingNextPageSectionBreak(atEditorUTF16Location:splitAt+1,editorText:broken)
            let saved=try OOXMLPackage(data:result.data)
            #expect(try saved.headerFooterCatalog().map(\.sourcePartPath)==["word/footer1.xml","word/header1.xml"])
            #expect(try OOXMLDocumentXML(data:#require(saved.parts["word/document.xml"])).paragraphTexts==["LEFT:RIGHT"])
            #expect(saved.parts.keys.filter {saved.parts[$0] != input.parts[$0]}==["word/document.xml"])
        }
    }

    @Test("Unsafe or stale locations cannot delete input, even near a real boundary")
    func protectedSeamAndSpecialSection() throws {
        let source=try fixture(body:"<w:p><w:r><w:t>LEFT:RIGHT</w:t></w:r></w:p>")
        let split=try cut(source,caret:5,text:"LEFT:RIGHT\n")
        #expect(throws:OOXMLRemoveNextPageSectionBreakError.protectedBoundary) {
            try split.removingNextPageSectionBreak(atEditorUTF16Location:5,editorText:"LEFT:\nRIGHT\n")
        }
        let xml=try main(split)
        let right=try #require(try xml.nodes(forXPath:"//*[local-name()='body']/*[local-name()='p'][2]").first as? XMLElement)
        right.addChild(try XMLElement(xmlString:"<w:bookmarkStart xmlns:w=\"\(w)\" w:id=\"1\" w:name=\"protected\"/>"))
        let protected=try edited(split,xml:xml)
        #expect(throws:OOXMLRemoveNextPageSectionBreakError.protectedBoundary) {
            try protected.removingNextPageSectionBreak(atEditorUTF16Location:6,editorText:"LEFT:\nRIGHT\n")
        }
        let specialXML=try main(split)
        let final=try #require(try specialXML.nodes(forXPath:"//*[local-name()='body']/*[local-name()='sectPr']").first as? XMLElement)
        final.addChild(try XMLElement(xmlString:"<w:titlePg xmlns:w=\"\(w)\"/>"))
        let special=try edited(split,xml:specialXML)
        #expect(throws:OOXMLRemoveNextPageSectionBreakError.unsupportedSections) {
            try special.removingNextPageSectionBreak(atEditorUTF16Location:6,editorText:"LEFT:\nRIGHT\n")
        }
    }

}
#endif
