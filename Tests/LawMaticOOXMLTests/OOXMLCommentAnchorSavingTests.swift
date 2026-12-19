#if os(macOS)
import AppKit
import Foundation
import Testing
@testable import LawMaticOOXML

@Suite("Ordinary text saving preserves comment anchor semantics")
struct OOXMLCommentAnchorSavingTests {
    private let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    private let opc = "http://schemas.openxmlformats.org/package/2006/relationships"
    private let docRel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/"
    private let relPath = "word/_rels/document.xml.rels"
    private let notePath = "word/comments.xml"
    private let modernPath = "word/commentsExtended.xml"

    private func pkg(_ body: String, modern: Bool = false) throws -> OOXMLPackage {
        var parts = [
            OOXMLPackage.mainDocumentPath: Data("<w:document xmlns:w=\"\(w)\"><w:body>\(body)<w:sectPr/></w:body></w:document>".utf8),
            relPath: Data("<Relationships xmlns=\"\(opc)\"><Relationship Id=\"rId1\" Type=\"\(docRel)comments\" Target=\"comments.xml\"/></Relationships>".utf8),
            notePath: Data("<w:comments xmlns:w=\"\(w)\"><w:comment w:id=\"7\" w:author=\"Reviewer\"><w:p><w:r><w:t>Note content</w:t></w:r></w:p></w:comment></w:comments>".utf8),
        ]
        if modern {
            parts[modernPath] = Data("<w15:commentsEx xmlns:w15=\"http://schemas.microsoft.com/office/word/2012/wordml\"><w15:commentEx w15:paraId=\"00000001\" w15:done=\"0\"/></w15:commentsEx>".utf8)
        }
        return try OOXMLPackage(data: OOXMLPackage.createArchive(parts: parts))
    }

    private func inline(_ before: String, _ selected: String, _ after: String) -> String {
        """
        <w:p><w:r><w:t xml:space="preserve">\(before)</w:t></w:r>
        <w:commentRangeStart w:id="7"/><w:r><w:t>\(selected)</w:t></w:r><w:commentRangeEnd w:id="7"/>
        <w:r><w:commentReference w:id="7"/></w:r><w:r><w:t xml:space="preserve">\(after)</w:t></w:r></w:p>
        """
    }

    private func snapshot(_ text: String) -> OOXMLEditorSnapshot {
        .init(attributedString: NSAttributedString(string: text))
    }

    private func anchor(_ result: OOXMLPackage) throws -> (Int, String) {
        let item = try #require(result.reviewCatalog().items.first)
        let paragraph = try #require(item.paragraphText)
        let offset = try #require(item.paragraphOffset)
        let length = try #require(item.paragraphLength)
        return (try #require(item.paragraphIndex), (paragraph as NSString).substring(with: NSRange(location: offset, length: length)))
    }

    @Test("Exact replacement and boundary insertion refuse without publishing partial text")
    func refusesAmountDrift() throws {
        let p = try pkg(inline("перед ", "120000", " после"))
        let old = snapshot("перед 120000 после")
        for changed in ["перед 9500 после", "перед X120000 после", "перед 120000X после"] {
            let edited = snapshot(changed)
            #expect(throws: OOXMLPackageError.unsafeCommentAnchorEdit) { try p.validate(original: old, edited: edited) }
            #expect(throws: OOXMLPackageError.unsafeCommentAnchorEdit) { try p.applying(original: old, edited: edited) }
        }
        #expect(try anchor(p).1 == "120000")
        #expect(try p.applying(original: old, edited: old) == p.originalData)
    }

    @Test("Changing unrelated text shifts anchors correctly and retains notes and modern parts")
    func keepsUnicodeAnchorAndModernBytes() throws {
        let selected = "👩🏽‍💻 120000"
        let p = try pkg("<w:p><w:r><w:t>First</w:t></w:r></w:p>" + inline("перед ", selected, " после"), modern: true)
        let old = snapshot("First\nперед \(selected) после")
        for changed in ["First\nочень перед \(selected) после", "First\nперед \(selected) после слова",
                        "First\nExtra\nперед \(selected) после", "NewFirst\nперед \(selected) после слова"] {
            let edited = snapshot(changed)
            try p.validate(original: old, edited: edited)
            let saved = try OOXMLPackage(data: p.applying(original: old, edited: edited))
            #expect(try anchor(saved).1 == selected)
            #expect(try anchor(saved).0 == (changed.contains("Extra") ? 2 : 1))
            #expect(saved.parts.filter { $0.key != OOXMLPackage.mainDocumentPath }
                == p.parts.filter { $0.key != OOXMLPackage.mainDocumentPath })
        }
    }

    @Test("Repeated text across the range and intermediate paragraphs are protected")
    func rejectsAmbiguousAndCrossParagraph() throws {
        let duplicate = try pkg(inline("X111", "111", "Y"))
        let original = snapshot("X111111Y")
        #expect(throws: OOXMLPackageError.unsafeCommentAnchorEdit) {
            try duplicate.applying(original: original, edited: snapshot("X11111Y"))
        }
        let cross = try pkg("""
          <w:p><w:r><w:t xml:space="preserve">Before </w:t></w:r><w:commentRangeStart w:id="7"/><w:r><w:t>one</w:t></w:r></w:p>
          <w:p><w:r><w:t>middle</w:t></w:r></w:p>
          <w:p><w:r><w:t>end</w:t></w:r><w:commentRangeEnd w:id="7"/><w:r><w:commentReference w:id="7"/></w:r><w:r><w:t xml:space="preserve"> after</w:t></w:r></w:p>
        """)
        let old = snapshot("Before one\nmiddle\nend after")
        #expect(throws: OOXMLPackageError.unsafeCommentAnchorEdit) {
            try cross.applying(original: old, edited: snapshot("Before one\nchanged\nend after"))
        }
        #expect(throws: OOXMLPackageError.unsafeCommentAnchorEdit) {
            try cross.applying(original: old, edited: snapshot("Before one\nmid\ndle\nend after"))
        }
        let saved = try OOXMLPackage(data: cross.applying(original: old, edited: snapshot("Far Before one\nmiddle\nend after")))
        #expect(saved.parts[notePath] == cross.parts[notePath])
    }

    @Test("Ordinary formatting without text edits keeps the exact comment range")
    func keepsAnchorAcrossFormatting() throws {
        let p = try pkg(inline("Text ", "comment", " after"))
        let a = NSMutableAttributedString(string: "Text comment after")
        let old = OOXMLEditorSnapshot(attributedString: a)
        a.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: 5, length: 7))
        let changed = OOXMLEditorSnapshot(attributedString: a)
        let saved = try OOXMLPackage(data: p.applying(original: old, edited: changed))
        #expect(try anchor(saved).1 == "comment")
        #expect(saved.parts[notePath] == p.parts[notePath])
    }
}
#endif
