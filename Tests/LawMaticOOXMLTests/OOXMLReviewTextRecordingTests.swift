#if os(macOS)
import Foundation
import Testing
@testable import LawMaticOOXML

@Suite("Record one explicit inline tracked edit")
struct OOXMLReviewTextRecordingTests {
    private static let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    private let date = Date(timeIntervalSince1970: 1_798_000_000)

    private func sample(_ body: String, settings: String = "") throws -> OOXMLPackage {
        try OOXMLPackage(data: OOXMLPackage.createArchive(parts: [
            OOXMLPackage.mainDocumentPath: Data("<w:document xmlns:w=\"\(Self.w)\"><w:body>\(body)<w:sectPr/></w:body></w:document>".utf8),
            "word/settings.xml": Data("<w:settings xmlns:w=\"\(Self.w)\">\(settings)</w:settings>".utf8),
            "customXml/untouched.xml": Data("<untouched/>".utf8)
        ]))
    }

    private func record(_ p: OOXMLPackage, _ index: Int, _ r: NSRange, _ original: String, _ replacement: String) throws -> OOXMLPackage {
        try OOXMLPackage(data: p.recordingReviewTextChange(paragraphIndex: index, range: r,
                                                            expectedParagraph: original, replacement: replacement,
                                                            author: "Редактор & Jurist", date: date))
    }

    @Test func styledReplacement() throws {
        let p = try sample("""
        <w:p><w:r><w:rPr><w:b/></w:rPr><w:t xml:space="preserve">до старая</w:t></w:r>
        <w:r><w:rPr><w:i/></w:rPr><w:t xml:space="preserve"> сумма после</w:t></w:r></w:p>
        <w:p><w:ins w:id="0" w:author="Someone"><w:r><w:t>не менять</w:t></w:r></w:ins></w:p>
        """)
        let original = "до старая сумма после"
        let r = (original as NSString).range(of: "старая сумма")
        let modified = try record(p, 0, r, original, "новая сумма")
        #expect(modified.parts.filter { $0.key != OOXMLPackage.mainDocumentPath }
                == p.parts.filter { $0.key != OOXMLPackage.mainDocumentPath })
        let main = String(decoding: try #require(modified.parts[OOXMLPackage.mainDocumentPath]), as: UTF8.self)
        #expect(main.contains("> сумма</w:delText>"))
        #expect(main.contains("<w:i/>"))
        #expect(main.contains("<w:b/>"))
        #expect(main.contains("Редактор &amp; Jurist"))
        let items = try modified.reviewCatalog().items
        #expect(items.count == 3)
        let del = try #require(items.first { $0.kind == .deletion })
        let ins = try #require(items.first { $0.kind == .insertion && $0.text == "новая сумма" })
        #expect(del.text == "старая сумма")
        #expect(ins.paragraphText == "до новая сумма после")
        #expect(modified.canResolveReviewRevision(del))
        #expect(modified.canResolveReviewRevision(ins))
        let acceptedDelete = try OOXMLPackage(data: modified.resolvingReviewRevision(del, accept: true))
        let insertedAfter = try #require(acceptedDelete.reviewCatalog().items.first { $0.text == "новая сумма" })
        #expect(insertedAfter.paragraphText == "до новая сумма после")
        let clean = try OOXMLPackage(data: acceptedDelete.resolvingReviewRevision(insertedAfter, accept: true))
        #expect(try clean.reviewCatalog().items.map(\.text) == ["не менять"])
    }

    @Test func insertionAndDeletion() throws {
        let p = try sample("<w:p/><w:p><w:r><w:t>стереть</w:t></w:r></w:p>", settings: "<w:trackRevisions/>")
        #expect(try p.reviewTrackingIsEnabled())
        let inserted = try record(p, 0, NSRange(location: 0, length: 0), "", "👩🏽‍💻 & X ")
        #expect(try inserted.reviewTrackingIsEnabled())
        #expect(try inserted.reviewCatalog().items.first?.text == "👩🏽‍💻 & X ")
        let deleted = try record(p, 1, NSRange(location: 0, length: 7), "стереть", "")
        #expect(try deleted.reviewCatalog().items.first?.text == "стереть")
        let end = try record(p, 1, NSRange(location: 7, length: 0), "стереть", "!")
        #expect(try end.reviewCatalog().items.first?.paragraphText == "стереть!")
        let off = try sample("<w:p/>", settings: "<w:trackRevisions w:val=\"0\"/>")
        #expect(try !off.reviewTrackingIsEnabled())
        let bad = try sample("<w:p/>", settings: "<w:trackRevisions w:val=\"maybe\"/>")
        #expect(throws: OOXMLReviewRevisionEditingError.self) { try bad.reviewTrackingIsEnabled() }
    }

    @Test func refusesStaleOutOfScopeAndSplitGraphemes() throws {
        let p = try sample("<w:p><w:r><w:t>💡Z</w:t></w:r></w:p>")
        for r in [NSRange(location: 1, length: 1), NSRange(location: 4, length: 0), NSRange(location: 0, length: 0)] {
            #expect(throws: OOXMLReviewRevisionEditingError.self) {
                try record(p, 0, r, "💡Z", "")
            }
        }
        #expect(throws: OOXMLReviewRevisionEditingError.self) {
            try record(p, 0, NSRange(location: 2, length: 0), "💡Z", "\u{0301}")
        }
        let lock = try sample("<w:p/>", settings: "<w:documentProtection w:enforcement=\"1\"/>")
        #expect(throws: OOXMLReviewRevisionEditingError.self) { try record(lock, 0, NSRange(location: 0, length: 0), "", "X") }
        let pWithNeighbor = try sample("""
        <w:p><w:commentRangeStart w:id="90"/></w:p>
        <w:p><w:r><w:t>A</w:t></w:r></w:p>
        <w:p><w:commentRangeEnd w:id="90"/></w:p>
        """)
        #expect(throws: OOXMLReviewRevisionEditingError.self) {
            try record(pWithNeighbor, 1, NSRange(location: 1, length: 0), "A", "B")
        }
        let table = try sample("""
        <w:tbl><w:tr><w:tc><w:p><w:r><w:t>A</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
        <w:p><w:r><w:t>B</w:t></w:r></w:p>
        """)
        #expect(throws: OOXMLReviewRevisionEditingError.self) {
            try record(table, 0, NSRange(location: 1, length: 0), "A", "C")
        }
        #expect(try record(table, 1, NSRange(location: 1, length: 0), "B", "C")
            .reviewCatalog().items.first?.paragraphIndex == 1)
    }

    private func existingRevisionXML(_ package: OOXMLPackage, ids: Set<String>) throws -> [String] {
        let xml = try InlineReviewRevisions.parse(#require(package.parts[OOXMLPackage.mainDocumentPath]))
        return try xml.nodes(forXPath: "//*[local-name()='ins' or local-name()='del']")
            .compactMap { $0 as? XMLElement }
            .filter { ids.contains(InlineReviewRevisions.attribute($0, "id", word: Self.w) ?? "") }
            .map { $0.xmlString(options: [.nodePreserveAll]) }
    }

    @Test("Independent typing bursts at a previous insertion end retain every earlier wrapper")
    func sequentialInsertionsAndPlainEdits() throws {
        let source = try sample(#"<w:p><w:r><w:rPr><w:b/></w:rPr><w:t>Начало</w:t></w:r></w:p>"#,
                                settings: "<w:trackRevisions/>")
        let first = try record(source, 0, NSRange(location: 6, length: 0), "Начало", " 👩🏽‍💻")
        let firstText = "Начало 👩🏽‍💻"
        let second = try record(first, 0, NSRange(location: firstText.utf16.count, length: 0), firstText, " затем")
        let secondText = firstText + " затем"
        let third = try record(second, 0, NSRange(location: secondText.utf16.count, length: 0), secondText, " ещё")
        #expect(try existingRevisionXML(first, ids: ["0"]) == existingRevisionXML(third, ids: ["0"]))
        #expect(try existingRevisionXML(second, ids: ["0", "1"]) == existingRevisionXML(third, ids: ["0", "1"]))
        let previous = try third.reviewCatalog().items
        #expect(previous.map(\.text) == [" 👩🏽‍💻", " затем", " ещё"])
        #expect(previous.allSatisfy { $0.kind == .insertion })
        let originalText = "Начало 👩🏽‍💻 затем ещё"
        let removal = try record(third, 0, NSRange(location: 0, length: 1), originalText, "")
        #expect(try existingRevisionXML(third, ids: ["0", "1", "2"]) == existingRevisionXML(removal, ids: ["0", "1", "2"]))
        let confirmed = try removal.reviewCatalog().items
        #expect(confirmed.first?.kind == .deletion && confirmed.first?.text == "Н")
        #expect(confirmed.allSatisfy { $0.paragraphText == "ачало 👩🏽‍💻 затем ещё" })
        #expect(removal.parts.filter { $0.key != OOXMLPackage.mainDocumentPath }
                == source.parts.filter { $0.key != OOXMLPackage.mainDocumentPath })
    }

    @Test("Existing foreign marks remain in place and ambiguous caret or overlapping replacements refuse")
    func immutableEarlierRevisions() throws {
        let source = try sample("""
        <w:p><w:r><w:t xml:space="preserve">до </w:t></w:r>
        <w:ins w:id="8" w:author="Другой рецензент"><w:r><w:rPr><w:i/></w:rPr><w:t>вставка</w:t></w:r></w:ins>
        <w:r><w:t xml:space="preserve"> рядом </w:t></w:r>
        <w:del w:id="9" w:author="Другой рецензент"><w:r><w:delText> удалено </w:delText></w:r></w:del>
        <w:r><w:t xml:space="preserve">дальше дальше</w:t></w:r></w:p>
        """)
        let original = "до вставка рядом дальше дальше"
        let denied = [NSRange(location: 3, length: 0), NSRange(location: 6, length: 0),
                      NSRange(location: 7, length: 3), NSRange(location: 2, length: 2),
                      NSRange(location: 17, length: 0), NSRange(location: 16, length: 1),
                      NSRange(location: 17, length: 1), NSRange(location: 16, length: 2)]
        for r in denied {
            #expect(throws: OOXMLReviewRevisionEditingError.unsupportedOrStale) {
                try record(source, 0, r, original, "X")
            }
        }
        let prior = try existingRevisionXML(source, ids: ["8", "9"])
        for (r, value, expected) in [(NSRange(location: 0, length: 2), "раньше", "раньше вставка рядом дальше дальше"),
                                      (NSRange(location: 10, length: 0), "!", "до вставка! рядом дальше дальше"),
                                      (NSRange(location: 24, length: 6), "после", "до вставка рядом дальше после")] {
            let updated = try record(source, 0, r, original, value)
            #expect(try existingRevisionXML(updated, ids: ["8", "9"]) == prior)
            #expect(try updated.reviewCatalog().items.allSatisfy { $0.paragraphText == expected })
        }
    }

    @Test("Native Word input accepts a new mark after the genuine replacement without restyling it")
    func continuedNativeWordReplacement() throws {
        let env = ProcessInfo.processInfo.environment
        guard let source = env["LAWMATIC_WORD_REPLACEMENT_SOURCE"] else { return }
        let package = try OOXMLPackage(data: Data(contentsOf: URL(fileURLWithPath: source)))
        let old = "Неустойка: 150 000 рублей."
        let changed = (old as NSString).range(of: "150 000")
        let bytes = try package.recordingReviewTextChange(paragraphIndex: 0,
                                                          range: NSRange(location: NSMaxRange(changed), length: 0),
                                                          expectedParagraph: old, replacement: " ровно",
                                                          author: "LawMatic QA", date: date)
        let updated = try OOXMLPackage(data: bytes)
        let sourceCards = try package.reviewCatalog().items
        let savedCards = try updated.reviewCatalog().items
        #expect(savedCards.count == 3 && sourceCards.count == 2)
        #expect(savedCards.prefix(2).map(\.editableRevisionWitness) == sourceCards.map(\.editableRevisionWitness))
        #expect(savedCards.allSatisfy { $0.paragraphText == "Неустойка: 150 000 ровно рублей." })
        if let output = env["LAWMATIC_TRACKED_TEXT_WORD_OUTPUT"] {
            try bytes.write(to: URL(fileURLWithPath: output).appendingPathComponent("qa-native-sequential.docx"))
        }
    }

    @Test func nativeWordSource() throws {
        let env = ProcessInfo.processInfo.environment
        guard let source = env["LAWMATIC_TRACKED_TEXT_WORD_SOURCE"] else { return }
        let p = try OOXMLPackage(data: Data(contentsOf: URL(fileURLWithPath: source)))
        let original = "Вставка здесь."
        let changed = (original as NSString).range(of: "здесь")
        let edits = [
            ("insert", NSRange(location: original.utf16.count, length: 0), " Новый текст."),
            ("delete", changed, ""),
            ("replace", changed, "в конце")
        ]
        for (name, range, replacement) in edits {
            let bytes = try p.recordingReviewTextChange(paragraphIndex: 3, range: range,
                                                       expectedParagraph: original, replacement: replacement,
                                                       author: "LawMatic QA", date: date)
            let edited = try OOXMLPackage(data: bytes)
            #expect(edited.parts.filter { $0.key != OOXMLPackage.mainDocumentPath }
                == p.parts.filter { $0.key != OOXMLPackage.mainDocumentPath })
            #expect(try edited.reviewCatalog().items.filter { $0.paragraphIndex == 3 }.count
                    == (name == "replace" ? 2 : 1))
            if let output = env["LAWMATIC_TRACKED_TEXT_WORD_OUTPUT"] {
                try bytes.write(to: URL(fileURLWithPath: output).appendingPathComponent("qa93-tracked-\(name).docx"))
            }
        }
    }

}
#endif
