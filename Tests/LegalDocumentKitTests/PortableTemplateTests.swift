import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import LawMaticOOXMLCore
import Testing
@testable import LegalDocumentKit

struct PortableTemplateTests {
    private static let main = DOCXArchive.mainDocumentPath
    private static let namespace = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"

    @Test func rendersSplitTagsAndPreservesWordPrefixesAndUntouchedParts() throws {
        let body = """
        <?xml version="1.0"?>
        <?example keep?>
        <doc:document xmlns:doc="\(Self.namespace)"
                      xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006"
                      xmlns:w14="http://schemas.microsoft.com/office/word/2010/wordml"
                      xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
                      mc:Ignorable="w14">
          <doc:body>
            <!-- keep -->
            <doc:p w14:paraId="00C2A810">
              <doc:r><doc:rPr><doc:b/></doc:rPr><doc:t> {{на</doc:t></doc:r>
              <doc:r><doc:t>звание}} </doc:t></doc:r>
              <doc:r><a:t><![CDATA[{{drawing}}]]></a:t></doc:r>
            </doc:p>
            <doc:sectPr/>
          </doc:body>
        </doc:document>
        """
        let untouched = Data("<doc:ftr xmlns:doc=\"\(Self.namespace)\"><doc:p/></doc:ftr>".utf8)
        let header = Data("""
        <doc:hdr xmlns:doc="\(Self.namespace)"><doc:p><doc:r><doc:t>{{шапка}}</doc:t></doc:r></doc:p></doc:hdr>
        """.utf8)
        let original = try DOCXArchive.make(parts: [
            Self.main: Data(body.utf8),
            "word/footer1.xml": untouched,
            "word/header1.xml": header,
            "word/media/logo.bin": Data([0, 1, 255])
        ])
        let result = try TemplateRenderer().render(
            templateData: original,
            source: StaticDataSource(values: ["название": .text("ООО «А&B» <1>"), "шапка": .text("Отчёт")])
        )
        let rendered = try DOCXArchive(data: result.data)
        let document = try #require(rendered.parts[Self.main])
        let headerText = try #require(rendered.parts["word/header1.xml"])
        let xml = String(decoding: document, as: UTF8.self)

        #expect(XMLParser(data: document).parse())
        #expect(xml.contains("<?example keep?>"))
        #expect(xml.contains("<!-- keep -->"))
        #expect(xml.contains("mc:Ignorable=\"w14\""))
        #expect(xml.contains("xmlns:w14="))
        #expect(xml.contains("w14:paraId=\"00C2A810\""))
        #expect(xml.contains("<doc:b/>"))
        #expect(xml.contains("<doc:t xml:space=\"preserve\"> ООО «А&amp;B» &lt;1&gt;</doc:t>"))
        #expect(xml.contains("<a:t><![CDATA[{{drawing}}]]></a:t>"))
        #expect(!xml.contains("{{на"))
        #expect(String(decoding: headerText, as: UTF8.self).contains("Отчёт"))
        #expect(rendered.parts["word/footer1.xml"] == untouched)
        #expect(rendered.parts["word/media/logo.bin"] == Data([0, 1, 255]))
        #expect(result.report.isClean)
    }

    @Test func appliesRunEditsAfterACombiningCharacterThatSpansRuns() throws {
        let body = """
        <w:document xmlns:w="\(Self.namespace)"><w:body><w:p>
        <w:r><w:t>е</w:t></w:r><w:r><w:t>\u{0301} {{поле}}</w:t></w:r>
        </w:p></w:body></w:document>
        """
        let template = try DOCXArchive.make(parts: [Self.main: Data(body.utf8)])
        let result = try TemplateRenderer().render(
            templateData: template,
            source: StaticDataSource(values: ["поле": .text("значение")])
        )
        let archive = try DOCXArchive(data: result.data)
        let xml = try #require(archive.parts[Self.main])
        let content = String(decoding: xml, as: UTF8.self)
        #expect(content.contains("<w:t>е</w:t>"))
        #expect(content.contains("<w:t xml:space=\"preserve\">\u{0301} значение</w:t>"))
        #expect(result.report.isClean)
    }

    @Test func keepsOriginalArchiveIfNoTagsAreReplaced() throws {
        let blank = try DOCXDocument(blocks: []).data()
        #expect(try TemplateRenderer().render(templateData: blank, source: StaticDataSource()).data == blank)
    }

    @Test func rejectsInvalidXMLPart() throws {
        let broken = try DOCXArchive.make(parts: [Self.main: Data("<document>".utf8)])
        #expect(throws: TemplateError.self) {
            try TemplateRenderer().render(templateData: broken, source: StaticDataSource())
        }
    }
}
