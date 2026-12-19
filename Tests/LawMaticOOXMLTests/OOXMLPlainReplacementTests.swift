#if os(macOS)
import Foundation
import Testing
@testable import LawMaticOOXML

@Suite("Exact plain text replacements")
struct OOXMLPlainReplacementTests {
    private let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"

    private func fixture(_ body: String) throws -> OOXMLPackage {
        let types = """
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
        </Types>
        """
        let rels = """
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
        </Relationships>
        """
        let main = "<w:document xmlns:w=\"\(w)\"><w:body>\(body)<w:sectPr/></w:body></w:document>"
        let parts = ["[Content_Types].xml": types, "_rels/.rels": rels, "word/document.xml": main,
                     "customXml/untouched.xml": "<preserve>raw</preserve>"].mapValues { Data($0.utf8) }
        return try OOXMLPackage(data: OOXMLPackage.createArchive(parts: parts))
    }

    @Test("Identical fragments after emoji stay distinct; only selected XML text changes")
    func exactUnicodeTarget() throws {
        let before = "🙂 А\n🙂 А\nEND"
        let old = try fixture("""
            <w:p><w:r><w:t>🙂 А</w:t></w:r></w:p>
            <w:p><w:r><w:rPr><w:i/><w:lang w:val="ru-RU"/></w:rPr><w:t>🙂 А</w:t></w:r></w:p>
            <w:p><w:r><w:t>END</w:t></w:r></w:p>
            """)
        let selection = (before as NSString).range(of: "А", options: .backwards)
        let result = try OOXMLPackage(data: old.replacingPlainText(in: selection, with: "Я 👩🏽‍💻",
                                                                   editorText: before))
        let changed = Set(result.parts.keys).union(old.parts.keys).filter { result.parts[$0] != old.parts[$0] }
        #expect(changed == Set(["word/document.xml"]))
        let document = try #require(result.parts["word/document.xml"])
        #expect(try OOXMLDocumentXML(data: document).paragraphTexts == ["🙂 А", "🙂 Я 👩🏽‍💻", "END"])
        let xml = try XMLDocument(data: document)
        #expect(try xml.nodes(forXPath: "//*[local-name()='lang']/@*[local-name()='val']").first?.stringValue == "ru-RU")
        #expect(try xml.nodes(forXPath: "//*[local-name()='i']").count == 1)
    }

    @Test("A range selects the second identical leaf, and an ambiguous caret seam is refused")
    func exactLeafAndAmbiguousSeam() throws {
        let before = "АА"
        let old = try fixture("""
            <w:p><w:r><w:rPr><w:b/></w:rPr><w:t>А</w:t></w:r>
                 <w:r><w:rPr><w:i/></w:rPr><w:t>А</w:t></w:r></w:p>
            """)
        let changed = try OOXMLPackage(data: old.replacingPlainText(in: .init(location: 1, length: 1),
                                                                   with: "Б", editorText: before))
        let xml = try XMLDocument(data: #require(changed.parts["word/document.xml"]))
        #expect(try xml.nodes(forXPath: "//*[local-name()='t']").compactMap(\.stringValue) == ["А", "Б"])
        #expect(throws: OOXMLPackageError.unsafeStructuralParagraphEdit) {
            _ = try old.replacingPlainText(in: .init(location: 1, length: 0), with: "Б", editorText: before)
        }
    }

    @Test("Surrogate halves, paragraphs inside open fields, and stale projection are refused")
    func unsafeTargets() throws {
        let old = try fixture("<w:p><w:r><w:t>🙂 А</w:t></w:r></w:p>")
        #expect(throws: OOXMLPackageError.unsafeTextMapping) {
            _ = try old.replacingPlainText(in: .init(location: 1, length: 1), with: "Б", editorText: "🙂 А")
        }
        #expect(throws: OOXMLPackageError.unsafeTextMapping) {
            _ = try old.replacingPlainText(in: .init(location: 3, length: 1), with: "Б", editorText: "🙂 Г")
        }
        let field = try fixture("""
            <w:p><w:r><w:fldChar w:fldCharType="begin"/></w:r></w:p>
            <w:p><w:r><w:t>FIELD RESULT</w:t></w:r></w:p>
            <w:p><w:r><w:fldChar w:fldCharType="end"/></w:r></w:p>
            """)
        #expect(throws: OOXMLPackageError.unsafeStructuralParagraphEdit) {
            _ = try field.replacingPlainText(in: .init(location: 1, length: 12), with: "Б",
                                             editorText: "\nFIELD RESULT\n\n")
        }
    }
}
#endif
