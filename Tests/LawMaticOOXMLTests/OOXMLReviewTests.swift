#if os(macOS)
import AppKit
import Foundation
import Testing
@testable import LawMaticOOXML

@Suite("Read-only DOCX review catalog")
struct OOXMLReviewTests {
    private static let transitional = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    private static let strict = "http://purl.oclc.org/ooxml/wordprocessingml/main"
    private static let relation = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/comments"
    private static let strictRelation = "http://purl.oclc.org/ooxml/officeDocument/relationships/comments"
    private static let opc = "http://schemas.openxmlformats.org/package/2006/relationships"

    private func package(body: String, comments: String = "", word: String = Self.transitional,
                         target: String = "../review/comments-main.xml", mode: String? = nil,
                         includeRelationship: Bool = true, extraRelations: String = "",
                         rawComments: Data? = nil) throws -> OOXMLPackage {
        let main = """
        <w:document xmlns:w="\(word)" xmlns:x="urn:impostor"><w:body>\(body)<w:sectPr/></w:body></w:document>
        """
        let relationship = word == Self.strict ? Self.strictRelation : Self.relation
        let modeAttribute = mode.map { #" TargetMode="\#($0)""# } ?? ""
        let relationships = """
        <Relationships xmlns="\(Self.opc)"><Relationship Id="rId3" Type="\(relationship)" Target="\(target)"\(modeAttribute)/>\(extraRelations)</Relationships>
        """
        var parts = [
            OOXMLPackage.mainDocumentPath: Data(main.utf8),
            "review/comments-main.xml": rawComments ?? Data("<w:comments xmlns:w=\"\(word)\">\(comments)</w:comments>".utf8),
            "customXml/test.xml": Data("<test>keep</test>".utf8)
        ]
        if includeRelationship { parts["word/_rels/document.xml.rels"] = Data(relationships.utf8) }
        return try OOXMLPackage(data: OOXMLPackage.createArchive(parts: parts))
    }

    private func definition(_ id: String, text: String = "Neutral synthetic comment") -> String {
        """
        <w:comment w:id="\(id)" w:author="Synthetic Reviewer" w:date="2026-01-02T03:04:05Z">
        <w:p><w:r><w:annotationRef/></w:r><w:r><w:t>\(text)</w:t></w:r></w:p>
        <w:p><w:r><w:t>Second line</w:t></w:r></w:p></w:comment>
        """
    }

    @Test("Classic OPC comment targets the second duplicate after a multi-scalar emoji")
    func exactDuplicateAndUTF16() throws {
        let p = try package(body: """
        <w:p><w:r><w:t>🧑‍⚖️ ПовторПовтор</w:t></w:r></w:p>
        <w:tbl><w:tr><w:tc><w:p><w:r><w:t xml:space="preserve">🧑‍⚖️ </w:t></w:r>
        <w:r><w:t>Повтор</w:t></w:r><w:commentRangeStart w:id="7"/><w:r><w:t>Повтор</w:t></w:r>
        <w:commentRangeEnd w:id="7"/><w:r><w:commentReference w:id="7"/></w:r></w:p></w:tc></w:tr></w:tbl>
        """, comments: definition("7"))
        let before = p.parts
        let catalog = try p.reviewCatalog()
        let comment = try #require(catalog.items.first)
        #expect(catalog.items.count == 1)
        #expect(comment.id == "comment-7")
        #expect(comment.kind == .comment)
        #expect(comment.author == "Synthetic Reviewer")
        #expect(comment.date == "2026-01-02T03:04:05Z")
        #expect(comment.text == "Neutral synthetic comment\nSecond line")
        #expect(comment.paragraphIndex == 1)
        #expect(comment.paragraphText == "🧑‍⚖️ ПовторПовтор")
        #expect(comment.paragraphOffset == "🧑‍⚖️ Повтор".utf16.count)
        #expect(comment.paragraphLength == "Повтор".utf16.count)
        #expect(try p.reviewCatalog() == catalog)
        #expect(p.parts == before)
        let attr = NSAttributedString(string: "🧑‍⚖️ ПовторПовтор\n🧑‍⚖️ ПовторПовтор\n")
        let same = OOXMLEditorSnapshot(attributedString: attr)
        #expect(try p.applying(original: same, edited: same) == p.originalData)
    }

    @Test("Tracked text, moves, formats and row structural edits are read without accepting changes")
    func revisionsAndWitnesses() throws {
        let p = try package(body: """
        <w:p><w:pPr><w:pPrChange w:id="1" w:author="Format"><w:pPr/></w:pPrChange></w:pPr>
        <w:r><w:t>🙂</w:t></w:r>
        <w:ins w:id="2" w:author="Insert" w:date="2026-01-02T03:04:05Z" xmlns:u="http://schemas.microsoft.com/office/word/2023/wordml/word16du" u:dateUtc="2026-01-02T00:04:05Z"><w:r><w:t>A</w:t><w:tab/><w:t>𐐷</w:t></w:r></w:ins>
        <w:del w:id="3" w:author="Delete"><w:r><w:delText>Старое</w:delText></w:r></w:del>
        <w:moveFrom w:id="4" w:author="Move"><w:r><w:delText>Сдвиг</w:delText></w:r></w:moveFrom>
        <w:moveTo w:id="5" w:author="Move"><w:r><w:t>Сдвиг</w:t></w:r></w:moveTo></w:p>
        <w:tbl><w:tr><w:trPr><w:ins w:id="6" w:author="Row"/></w:trPr>
        <w:tc><w:tcPr><w:cellIns w:id="7" w:author="Cell"/></w:tcPr><w:p><w:r><w:t>Row</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
        """)
        let list = try p.reviewCatalog().items
        #expect(list.map(\.kind) == [.formatChange, .insertion, .deletion, .moveFrom, .moveTo, .insertion, .other])
        #expect(Set(list.map(\.id)).count == list.count)
        #expect(list.map(\.paragraphIndex) == [0, 0, 0, 0, 0, nil, nil])
        #expect(list.map(\.text) == ["", "A\t𐐷", "Старое", "Сдвиг", "Сдвиг", "", ""])
        #expect(list[1].date == "2026-01-02T00:04:05Z")
        #expect(list[1].paragraphOffset == 2 && list[1].paragraphLength == 4)
        #expect(list[2].paragraphOffset == nil && list[3].paragraphOffset == nil)
        #expect(list[4].paragraphOffset == 6 && list[4].paragraphLength == 5)
        #expect(list[4].paragraphText == "🙂A\t𐐷Сдвиг")
    }

    @Test("Strict point comments, lone boundaries, cross-para ranges and malformed duplicates do not guess")
    func pointCrossAndAmbiguousAnchors() throws {
        let p = try package(body: """
        <w:p><w:commentRangeStart w:id="1"/><w:r><w:t>One</w:t></w:r>
        <w:commentRangeStart w:id="2"/><w:commentRangeStart w:id="2"/><w:r><w:commentReference w:id="2"/></w:r>
        <w:r><w:commentReference w:id="3"/></w:r><w:commentRangeEnd w:id="4"/><w:r><w:commentReference w:id="4"/></w:r>
        <w:r><w:commentReference w:id="5"/><w:commentReference w:id="5"/></w:r>
        <w:r><w:commentReference w:id="6"/></w:r></w:p>
        <w:p><w:r><w:t>Two</w:t></w:r><w:commentRangeEnd w:id="1"/><w:r><w:commentReference w:id="1"/></w:r></w:p>
        """, comments: (1...7).map { definition(String($0)) }.joined() + definition("06"),
            word: Self.strict, target: "/review/comments-main.xml", mode: "Internal")
        let items = try p.reviewCatalog().items
        #expect(items.map(\.id) == ["comment-1", "comment-2", "comment-3", "comment-4", "comment-5"])
        #expect(items.map(\.paragraphIndex) == [0, nil, 0, 0, nil])
        #expect(items.map(\.paragraphOffset) == [nil, nil, 3, 3, nil])
        #expect(items.map(\.paragraphLength) == [nil, nil, 0, 0, nil])
    }

    @Test("Unlinked, external, traversal, ambiguous and DTD comment parts cannot impersonate the main comment relationship")
    func rejectsUnsafePartsAndIgnoresSecondaryStories() throws {
        let body = """
        <w:p><w:r><w:commentReference w:id="1"/></w:r><x:ins x:id="9"><x:r><x:t>foreign</x:t></x:r></x:ins></w:p>
        <w:p><w:r><w:drawing><w:txbxContent><w:p><w:ins w:id="4"><w:r><w:t>textbox</w:t></w:r></w:ins></w:p></w:txbxContent></w:drawing></w:r></w:p>
        <w:p><w:ins w:id="3"><w:r><w:t>Main</w:t></w:r></w:ins></w:p>
        """
        let comment = definition("1")
        let unsafe = [
            try package(body: body, comments: comment, includeRelationship: false),
            try package(body: body, comments: comment, mode: "External"),
            try package(body: body, comments: comment, target: "../../../review/comments-main.xml"),
            try package(body: body, comments: comment, target: "https://invalid.example/review/comments-main.xml"),
            try package(body: body, comments: comment, target: "../review/%2e%2e/comments-main.xml"),
            try package(body: body, comments: comment, extraRelations: #"<Relationship Id="rId4" Type="\#(Self.relation)" Target="../review/comments-main.xml"/>"#),
            try package(body: body, comments: comment, extraRelations: #"<Relationship Id="rId3" Type="urn:other" Target="styles.xml"/>"#),
            try package(body: body, comments: comment, rawComments: Data("""
                <!DOCTYPE w:comments [<!ENTITY blocked "no">]>
                <w:comments xmlns:w="\(Self.transitional)"><w:comment w:id="1"><w:p><w:r><w:t>&blocked;</w:t></w:r></w:p></w:comment></w:comments>
                """.utf8))
        ]
        for p in unsafe {
            let cards = try p.reviewCatalog().items
            #expect(cards.map(\.kind) == [.insertion])
            #expect(cards.first?.paragraphIndex == 3)
            #expect(cards.first?.text == "Main")
        }
    }

    @Test("Opaque inline fields and split grapheme ranges cannot yield exact selections")
    func ambiguousParagraphAndGrapheme() throws {
        let p = try package(body: """
        <w:p><w:fldSimple w:instr="PAGE"><w:r><w:t>1</w:t></w:r></w:fldSimple>
        <w:ins w:id="1"><w:r><w:t>Plain</w:t></w:r></w:ins></w:p>
        <w:p><w:r><w:t>👩</w:t></w:r><w:commentRangeStart w:id="4"/><w:r><w:t>‍⚖️</w:t></w:r>
        <w:commentRangeEnd w:id="4"/><w:r><w:commentReference w:id="4"/></w:r></w:p>
        """, comments: definition("4"))
        let cards = try p.reviewCatalog().items
        #expect(cards.map(\.kind) == [.insertion, .comment])
        #expect(cards[0].paragraphIndex == nil)
        #expect(cards[1].paragraphIndex == 1)
        #expect(cards.allSatisfy { $0.paragraphOffset == nil && $0.paragraphLength == nil })
    }

    @Test("Optional scratch Word-authored witness reads classic part even with modern extension parts")
    func nativeWordFixtureWhenSupplied() throws {
        guard let path = ProcessInfo.processInfo.environment["LAWMATIC_WORD_REVIEW_WITNESS"] else { return }
        let bytes = try Data(contentsOf: URL(fileURLWithPath: path))
        let p = try OOXMLPackage(data: bytes)
        let source = p.parts
        let items = try p.reviewCatalog().items
        let comment = try #require(items.first { $0.kind == .comment })
        #expect(items.map(\.kind).contains(.insertion))
        #expect(items.map(\.kind).contains(.deletion))
        #expect(comment.paragraphIndex == 1)
        #expect(comment.paragraphLength != nil && comment.paragraphLength! > 0)
        #expect(comment.paragraphText != nil)
        #expect(p.parts == source && p.originalData == bytes)
    }
}
#endif
