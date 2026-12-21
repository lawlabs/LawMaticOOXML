#if os(macOS)
import AppKit
import Foundation
import Testing
@testable import LawMaticOOXML

@Suite("Section ownership during ordinary paragraph editing")
struct SectionParagraphEditingTests {
    private static let main = OOXMLPackage.mainDocumentPath
    private static let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    private static let r = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    private func fixture() throws -> (OOXMLPackage, NSAttributedString) {
        let xml = """
        <w:document xmlns:w="\(Self.w)" xmlns:r="\(Self.r)"><w:body>
        <w:p><w:r><w:t>LEAD</w:t></w:r></w:p>
        <w:p><w:pPr><w:sectPr><w:headerReference w:type="default" r:id="rH1"/>
        <w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:left="1440" w:right="1440"/></w:sectPr></w:pPr><w:r><w:t>OUT-A OUT-B</w:t></w:r></w:p>
        <w:p><w:r><w:t>ANNEX</w:t></w:r></w:p>
        <w:sectPr><w:headerReference w:type="default" r:id="rH2"/>
        <w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:left="2160" w:right="1440"/></w:sectPr>
        </w:body></w:document>
        """
        let pkg = try OOXMLPackage(data: OOXMLPackage.createArchive(parts: [
            Self.main: Data(xml.utf8),
            "word/header1.xml": Data("<w:hdr xmlns:w=\"\(Self.w)\"><w:p/></w:hdr>".utf8),
            "word/header2.xml": Data("<w:hdr xmlns:w=\"\(Self.w)\"><w:p/></w:hdr>".utf8),
            "word/_rels/document.xml.rels": Data("""
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
            <Relationship Id="rH1" Type="\(Self.r)/header" Target="header1.xml"/>
            <Relationship Id="rH2" Type="\(Self.r)/header" Target="header2.xml"/></Relationships>
            """.utf8)
        ]))
        let imported = try pkg.editorProjection(from: NSAttributedString(string: "LEAD\nOUT-A OUT-B\nANNEX\n"))
        return (pkg, imported.attributedString)
    }

    @Test("Return and Backspace keep the outgoing section attached to its surviving paragraph mark")
    func roundTrips() throws {
        let (source, text) = try fixture()
        let original = OOXMLEditorSnapshot(attributedString: text)
        let raw = text.string as NSString
        let owner = raw.range(of: "OUT-A OUT-B")
        let annex = raw.range(of: "ANNEX")
        typealias Edit = (position: Int, removed: Int, inserted: String, expectedOwner: String)
        let cases: [Edit] = [
            (owner.location + 6, 0, "\n", "OUT-B"), // internal split
            (NSMaxRange(owner), 0, "\n", ""),       // split before the original paragraph mark
            (owner.location, 0, "\n", "OUT-A OUT-B"), // preceding empty paragraph
            (owner.location - 1, 1, "", "LEADOUT-A OUT-B"), // preceding ordinary mark deleted
            (annex.location, 0, "\n", "OUT-A OUT-B"), // different section, same normalized seam
            (2, 0, "\n", "OUT-A OUT-B") // unrelated preceding edit
        ]
        let reference = try XMLDocument(data: #require(source.parts[Self.main]), options: [])
        let boundary = "//*[local-name()='body']/*[local-name()='p']/*[local-name()='pPr']/*[local-name()='sectPr']"
        let final = "//*[local-name()='body']/*[local-name()='sectPr']"
        for e in cases {
            let value = NSMutableAttributedString(attributedString: text)
            value.replaceCharacters(in: NSRange(location: e.position, length: e.removed),
                                    with: NSAttributedString(string: e.inserted))
            let edited = OOXMLEditorSnapshot(attributedString: value)
            try source.validate(original: original, edited: edited)
            let saved = try OOXMLPackage(data: source.applying(original: original, edited: edited))
            let doc = try XMLDocument(data: #require(saved.parts[Self.main]), options: [])
            let ends = try doc.nodes(forXPath: boundary)
            #expect(ends.count == 1)
            let only = try #require(ends.first)
            let ownerText = try only.nodes(forXPath: "../../*[local-name()='r']/*[local-name()='t']")
                .map { $0.stringValue ?? "" }.joined()
            #expect(ownerText == e.expectedOwner)
            #expect(try ends.map(\.xmlString) == reference.nodes(forXPath: boundary).map(\.xmlString))
            #expect(try doc.nodes(forXPath: final).map(\.xmlString) == reference.nodes(forXPath: final).map(\.xmlString))
            #expect(saved.parts.filter { $0.key != Self.main } == source.parts.filter { $0.key != Self.main })
            #expect(try saved.documentLayout().sections.map(\.pageLayout.marginLeftPoints) == [72,108])
        }
    }

    @Test("Ambiguous, deleted or duplicate section paragraph marks fail before writing")
    func refusesMissingOrInvalidWitness() throws {
        let (pkg, text) = try fixture()
        let raw = text.string as NSString
        let owner = raw.range(of: "OUT-A OUT-B"), marker = NSMaxRange(owner)
        let original = OOXMLEditorSnapshot(attributedString: text)
        let fake = NSMutableAttributedString(attributedString: text)
        let duplicate = NSAttributedString(string: "\n", attributes: text.attributes(at: marker, effectiveRange: nil))
        fake.insert(duplicate, at: owner.location + 6)
        let lost = NSMutableAttributedString(attributedString: text)
        lost.deleteCharacters(in: NSRange(location: marker, length: 1))
        let unwitnessed = NSMutableAttributedString(attributedString: text)
        unwitnessed.removeAttribute(.ooxmlSectionBoundary, range: NSRange(location: marker, length: 1))
        unwitnessed.insert(NSAttributedString(string: "\n"), at: owner.location + 6)
        for value in [fake, lost, unwitnessed] {
            let edited = OOXMLEditorSnapshot(attributedString: value)
            #expect(throws: OOXMLPackageError.unsafeStructuralParagraphEdit) {
                try pkg.validate(original: original, edited: edited)
            }
            #expect(throws: OOXMLPackageError.unsafeStructuralParagraphEdit) {
                _ = try pkg.applying(original: original, edited: edited)
            }
        }
        #expect(try pkg.applying(original: original, edited: original) == pkg.originalData)
    }
}
#endif

