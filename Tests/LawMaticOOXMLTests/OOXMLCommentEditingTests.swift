#if os(macOS)
import AppKit
import Foundation
import Testing
@testable import LawMaticOOXML

@Suite("Atomic classic DOCX comment editing")
struct OOXMLCommentEditingTests {
    private static let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    private static let opc = "http://schemas.openxmlformats.org/package/2006/relationships"
    private static let docRel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"
    private static let types = "http://schemas.openxmlformats.org/package/2006/content-types"
    private static let relPath = "word/_rels/document.xml.rels"
    private static let commentPath = "word/comments.xml"
    private static let main = OOXMLPackage.mainDocumentPath
    private let date = Date(timeIntervalSince1970: 1_767_326_645)

    private func fixture(body: String, relations: String = "", overrides: String = "",
                         extra: [String: Data] = [:]) throws -> OOXMLPackage {
        let document = """
        <w:document xmlns:w="\(Self.w)"><w:body>\(body)<w:sectPr/></w:body></w:document>
        """
        let types = """
        <Types xmlns="\(Self.types)"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>
        <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>\(overrides)</Types>
        """
        let rels = """
        <Relationships xmlns="\(Self.opc)"><Relationship Id="rId1" Type="\(Self.docRel)officeDocument" Target="word/document.xml"/></Relationships>
        """
        var parts = extra
        parts[Self.main] = Data(document.utf8)
        parts["[Content_Types].xml"] = Data(types.utf8)
        parts["_rels/.rels"] = Data(rels.utf8)
        if !relations.isEmpty {
            parts[Self.relPath] = Data("<Relationships xmlns=\"\(Self.opc)\">\(relations)</Relationships>".utf8)
        }
        parts["customXml/read-only.xml"] = Data("<preserve>synthetic</preserve>".utf8)
        return try OOXMLPackage(data: OOXMLPackage.createArchive(parts: parts))
    }

    private func add(_ input: OOXMLPackage, at index: Int, expected: String, range: NSRange,
                     note: String = "Neutral note", author: String = "Synthetic Reviewer") throws -> OOXMLPackage {
        try OOXMLPackage(data: input.addingReviewComment(paragraphIndex: index, range: range,
            expectedParagraph: expected, text: note, author: author, date: date))
    }

    private static func xml(_ package: OOXMLPackage, path: String) throws -> XMLDocument {
        try XMLDocument(data: #require(package.parts[path]), options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
    }

    private func names(_ package: OOXMLPackage, at paragraph: Int) throws -> [String] {
        let xml = try Self.xml(package, path: Self.main)
        let nodes = try xml.nodes(forXPath: "//*[local-name()='body']/*[local-name()='p']")
        return nodes[paragraph].children?.compactMap { ($0 as? XMLElement)?.localName } ?? []
    }

    @Test("An exact UTF-16 range splits styled runs and adds only required OPC comment parts")
    func addStyledRange() throws {
        let full = "🧑‍⚖️ При\u{0432}ет мир"
        let p = try fixture(body: """
        <w:p><w:r><w:t>Дублирующий абзац</w:t></w:r></w:p>
        <w:p><w:pPr><w:jc w:val="left"/></w:pPr>
        <w:r><w:rPr><w:b/></w:rPr><w:t xml:space="preserve">🧑‍⚖️ При</w:t></w:r>
        <w:r><w:rPr><w:i/></w:rPr><w:t>вет мир</w:t></w:r></w:p>
        <w:p><w:r><w:t xml:space="preserve"> </w:t></w:r></w:p>
        """)
        let range = (full as NSString).range(of: "ривет м")
        let added = try add(p, at: 1, expected: full, range: range, note: "Первая\tстрока\n\nВторая")
        let list = try added.reviewCatalog().items
        let item = try #require(list.first)
        #expect(list.count == 1 && item.kind == .comment)
        #expect(item.paragraphIndex == 1 && item.paragraphOffset == range.location && item.paragraphLength == range.length)
        #expect(item.paragraphText == full && item.text == "Первая\tстрока\n\nВторая")
        #expect(item.author == "Synthetic Reviewer" && item.date == ISO8601DateFormatter().string(from: date))
        #expect(try names(added, at: 1) == ["pPr", "r", "commentRangeStart", "r", "r", "commentRangeEnd", "r", "r"])
        let main = try Self.xml(added, path: Self.main)
        let line = try #require(main.nodes(forXPath: "//*[local-name()='body']/*[local-name()='p']")[1] as? XMLElement)
        let runs = line.elements(forLocalName: "r", uri: Self.w)
        #expect(runs.count == 5)
        #expect(runs.map { $0.elements(forLocalName: "rPr", uri: Self.w).first?.children?.first?.localName }
            == ["b", "b", "i", nil, "i"])
        let parts = p.parts
        let touched = Set(parts.keys).union(added.parts.keys).filter { parts[$0] != added.parts[$0] }
        #expect(touched == Set([Self.main, Self.relPath, "[Content_Types].xml", Self.commentPath]))
        #expect(added.parts["customXml/read-only.xml"] == parts["customXml/read-only.xml"])
        #expect(added.canEditReviewComment(item))
        if let location = ProcessInfo.processInfo.environment["LAWMATIC_COMMENT_WRITE_WITNESSES"] {
            try added.originalData.write(to: URL(fileURLWithPath: location).appendingPathComponent("classic-comment-range.docx"))
        }
    }

    @Test("Point comments at a Unicode caret edit and delete atomically, retaining bystanders")
    func lifecycle() throws {
        let source = try fixture(body: """
        <w:p><w:r><w:t>Hello world</w:t></w:r></w:p><w:p><w:r><w:t>⚖️ Юрист</w:t></w:r></w:p>
        """)
        let first = try add(source, at: 0, expected: "Hello world", range: NSRange(location: 0, length: 5), note: "Retain this")
        let second = try add(first, at: 1, expected: "⚖️ Юрист", range: NSRange(location: 3, length: 0), note: "Edit this")
        let initialItems = try second.reviewCatalog().items
        #expect(initialItems.count == 2 && initialItems[0].id != initialItems[1].id)
        let selected = initialItems[1]
        #expect(selected.paragraphOffset == 3 && selected.paragraphLength == 0)
        #expect(try names(second, at: 1) == ["r", "r", "r"])
        #expect(try second.editingReviewComment(selected, text: selected.text) == second.originalData)
        let edited = try OOXMLPackage(data: second.editingReviewComment(selected, text: "Теперь\nдве строки"))
        let editedItems = try edited.reviewCatalog().items
        #expect(editedItems[0] == initialItems[0])
        #expect(editedItems[1].text == "Теперь\nдве строки")
        #expect(editedItems[1].id == selected.id && editedItems[1].paragraphOffset == selected.paragraphOffset)
        #expect(second.parts.filter { $0.key != Self.commentPath } == edited.parts.filter { $0.key != Self.commentPath })
        #expect(!edited.canEditReviewComment(selected))
        #expect(throws: OOXMLCommentEditingError.self) { try edited.deletingReviewComment(selected) }
        let deleted = try OOXMLPackage(data: edited.deletingReviewComment(editedItems[1]))
        #expect(try deleted.reviewCatalog().items == [initialItems[0]])
        #expect(try OOXMLDocumentXML(data: #require(deleted.parts[Self.main])).paragraphTexts == ["Hello world", "⚖️ Юрист"])
        #expect(deleted.parts.filter { ![Self.main, Self.commentPath].contains($0.key) }
            == edited.parts.filter { ![Self.main, Self.commentPath].contains($0.key) })
        if let location = ProcessInfo.processInfo.environment["LAWMATIC_COMMENT_WRITE_WITNESSES"] {
            let folder = URL(fileURLWithPath: location)
            try edited.originalData.write(to: folder.appendingPathComponent("classic-comment-edited.docx"))
            try deleted.originalData.write(to: folder.appendingPathComponent("classic-comment-deleted.docx"))
        }
    }

    @Test("Exact whole graphemes and trusted plain paragraph contexts only")
    func rejectsUnsafePositions() throws {
        let p = try fixture(body: """
        <w:p><w:r><w:t>👩‍⚖️ Name</w:t></w:r></w:p>
        <w:p><w:ins w:id="1" w:author="A"><w:r><w:t>Tracked</w:t></w:r></w:ins></w:p>
        <w:p><w:r><w:t>A</w:t><w:tab/><w:t>B</w:t></w:r></w:p>
        <w:p><w:fldSimple w:instr="PAGE"><w:r><w:t>1</w:t></w:r></w:fldSimple></w:p>
        """)
        #expect(throws: OOXMLCommentEditingError.self) {
            try add(p, at: 0, expected: "👩‍⚖️ Name", range: NSRange(location: 2, length: 1))
        }
        #expect(throws: OOXMLCommentEditingError.self) {
            try add(p, at: 0, expected: "Changed", range: NSRange(location: 0, length: 1))
        }
        for (index, text) in [(1, "Tracked"), (2, "A\tB"), (3, "1")] {
            #expect(throws: OOXMLCommentEditingError.self) {
                try add(p, at: index, expected: text, range: NSRange(location: 0, length: 1))
            }
        }
        #expect(throws: OOXMLCommentEditingError.self) {
            try add(p, at: 0, expected: "👩‍⚖️ Name", range: NSRange(location: 0, length: 0), note: " \n\n ")
        }
        #expect(throws: OOXMLCommentEditingError.self) {
            try add(p, at: 0, expected: "👩‍⚖️ Name", range: NSRange(location: 0, length: 0), author: " ")
        }
    }

    @Test("Modern or ambiguous classic comments cannot be destructively edited")
    func rejectsUnsupportedCandidates() throws {
        let src = try fixture(body: "<w:p><w:r><w:t>Text</w:t></w:r></w:p>")
        let classic = try add(src, at: 0, expected: "Text", range: NSRange(location: 1, length: 2))
        let item = try #require(classic.reviewCatalog().items.first)
        let modern = try OOXMLPackage(data: classic.dataByUpdatingParts(updating: [
            "word/commentsIds.xml": Data("<modern/>".utf8)
        ]))
        #expect(!modern.canEditReviewComment(item))
        #expect(throws: OOXMLCommentEditingError.self) { try modern.editingReviewComment(item, text: "X") }
        let others = try OOXMLPackage(data: classic.dataByUpdatingParts(updating: [
            "outside/footnotes.xml": Data("<w:footnotes xmlns:w=\"\(Self.w)\"><w:commentReference w:id=\"0\"/></w:footnotes>".utf8)
        ]))
        #expect(!others.canEditReviewComment(item))
        #expect(throws: OOXMLCommentEditingError.self) { try others.deletingReviewComment(item) }
        let external = try fixture(body: "<w:p><w:r><w:t>Text</w:t></w:r></w:p>", relations:
            "<Relationship Id=\"rId2\" Type=\"\(Self.docRel)comments\" Target=\"https://example.invalid/comments.xml\" TargetMode=\"External\"/>")
        #expect(throws: OOXMLCommentEditingError.self) {
            try add(external, at: 0, expected: "Text", range: NSRange(location: 0, length: 0))
        }
    }

    @Test("An excerpt never substitutes for the full source of a classic comment")
    func refusesIncompleteCommentSource() throws {
        let src = try fixture(body: "<w:p><w:r><w:t>Text</w:t></w:r></w:p>")
        let classic = try add(src, at: 0, expected: "Text", range: NSRange(location: 1, length: 2), note: "seed")
        let part = String(decoding: try #require(classic.parts[Self.commentPath]), as: UTF8.self)
        #expect(part.contains(">seed<"))
        for raw in [
            String(repeating: "A", count: 2_100) + " HIDDEN TAIL",
            String(repeating: "A", count: 1_899) + "😀", // 1,900 Characters but 1,901 UTF-16 units
            "Ordinary&#x202E; text", // legal XML; suppressed in the catalog preview
            "Line&#13;break", // the editor's replacement normalizes it
            "Malformed<w:mock>hidden</w:mock> text" // not a plain text leaf
        ] {
            let modifiedPart = Data(part.replacingOccurrences(of: ">seed<", with: ">\(raw)<").utf8)
            let bytes = try classic.dataByUpdatingParts(updating: [Self.commentPath: modifiedPart])
            let imported = try OOXMLPackage(data: bytes)
            let item = try #require(imported.reviewCatalog().items.first)
            #expect(item.text.utf16.count <= 2_000)
            #expect(!item.text.contains("HIDDEN TAIL"))
            #expect(!imported.canEditReviewComment(item))
            #expect(imported.reviewCommentAccess(item) == .deleteOnlyIncompleteText)
            #expect(throws: OOXMLCommentEditingError.incompleteNote) {
                try imported.editingReviewComment(item, text: "A rewritten visible excerpt")
            }
            #expect(imported.originalData == bytes)
            #expect(imported.parts[Self.commentPath] == modifiedPart)
            let explicitlyDeleted = try OOXMLPackage(data: imported.deletingReviewComment(item))
            #expect(try explicitlyDeleted.reviewCatalog().items.isEmpty)
        }
    }

    @Test("A complete note at the UTF-16 limit edits without disturbing its anchor or other parts")
    func editsCompleteNoteAtLimit() throws {
        let src = try fixture(body: "<w:p><w:r><w:t>Text</w:t></w:r></w:p>")
        let original = String(repeating: "A", count: 1_894) + "😀\t\nB "
        #expect(original.utf16.count == 1_900)
        let classic = try add(src, at: 0, expected: "Text", range: NSRange(location: 1, length: 2), note: original)
        let item = try #require(classic.reviewCatalog().items.first)
        #expect(item.text.utf16.elementsEqual(original.utf16))
        #expect(classic.canEditReviewComment(item))
        #expect(classic.reviewCommentAccess(item) == .editAndDelete)
        #expect(try classic.editingReviewComment(item, text: original) == classic.originalData)
        let revised = try OOXMLPackage(data: classic.editingReviewComment(item, text: "Новое\n😀"))
        let changed = try #require(revised.reviewCatalog().items.first)
        #expect(changed.text == "Новое\n😀")
        #expect(changed.paragraphOffset == 1 && changed.paragraphLength == 2)
        #expect(revised.parts.filter { $0.key != Self.commentPath } == classic.parts.filter { $0.key != Self.commentPath })
    }

    @Test("Standalone API refuses signed or enforced Word-protected packages")
    func refusesProtection() throws {
        let body = "<w:p><w:r><w:t>Text</w:t></w:r></w:p>"
        let settings = "<Relationship Id=\"rId2\" Type=\"\(Self.docRel)settings\" Target=\"private/settings-x.xml\"/>"
        let guarded = try fixture(body: body, relations: settings, extra: [
            "word/private/settings-x.xml": Data("<w:settings xmlns:w=\"\(Self.w)\"><w:documentProtection w:edit=\"readOnly\" w:enforcement=\"1\"/></w:settings>".utf8)
        ])
        let signed = try fixture(body: body, extra: [
            "_xmlsignatures/sig1.xml": Data("<signature/>".utf8)
        ])
        for input in [guarded, signed] {
            #expect(throws: OOXMLCommentEditingError.self) {
                try add(input, at: 0, expected: "Text", range: NSRange(location: 0, length: 0))
            }
        }
    }
}
#endif
