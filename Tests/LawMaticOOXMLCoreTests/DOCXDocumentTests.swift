import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import LawMaticOOXMLCore
import Testing

struct DOCXDocumentTests {
    @Test func createsEditableDocumentWithRunningText() throws {
        let document = DOCXDocument(
            blocks: [
                .paragraph("Отчёт <1> & приложение\r\nстрока\tс отступом"),
                .table(.init(header: ["№", "Название"], rows: [["1", "ООО «Мир»"]]))
            ],
            header: "Досье",
            footer: "Конец"
        )
        let archive = try DOCXArchive(data: document.data())
        let main = try #require(archive.parts[DOCXArchive.mainDocumentPath])
        let relationships = try #require(archive.parts["word/_rels/document.xml.rels"])
        let body = String(decoding: main, as: UTF8.self)
        let rels = String(decoding: relationships, as: UTF8.self)

        for data in archive.parts.values { #expect(XMLParser(data: data).parse()) }
        #expect(body.contains("Отчёт &lt;1&gt; &amp; приложение"))
        #expect(body.contains("<w:br/>"))
        #expect(body.contains("<w:tab/>"))
        #expect(body.contains("<w:tbl><w:tblPr>"))
        #expect(body.contains("<w:tblHeader/>"))
        #expect(body.contains("<w:headerReference w:type=\"default\" r:id=\"rId-header\"/>"))
        #expect(body.contains("<w:footerReference w:type=\"default\" r:id=\"rId-footer\"/>"))
        #expect(rels.contains("Id=\"rId-header\""))
        #expect(rels.contains("Target=\"header1.xml\""))
        #expect(rels.contains("Id=\"rId-footer\""))
        #expect(rels.contains("Target=\"footer1.xml\""))
        #expect(archive.parts["word/header1.xml"] != nil)
        #expect(archive.parts["word/footer1.xml"] != nil)
    }

    @Test func requiresMatchingColumnCounts() {
        let document = DOCXDocument(blocks: [.table(.init(header: ["№", "Название"], rows: [["1"]]))])
        #expect(throws: DOCXDocument.DocumentError.invalidTable) { try document.data() }
    }

    @Test func updatesOnlyRequestedPartAndPreservesEmptyParts() throws {
        let initialParts = [DOCXArchive.mainDocumentPath: Data("body".utf8), "extension.bin": Data()]
        let input = try DOCXArchive.make(parts: initialParts)
        let original = try DOCXArchive(data: input)
        let updated = try original.dataByUpdatingParts(updating: [DOCXArchive.mainDocumentPath: Data("new".utf8)])

        #expect(try original.dataByUpdatingParts() == input)
        #expect(try DOCXArchive(data: updated).parts == [
            DOCXArchive.mainDocumentPath: Data("new".utf8), "extension.bin": Data()
        ])
    }
}
