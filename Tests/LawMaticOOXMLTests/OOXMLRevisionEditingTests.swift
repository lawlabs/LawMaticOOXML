#if os(macOS)
import Foundation
import Testing
@testable import LawMaticOOXML

@Suite("Accept and reject one inline Word revision")
struct OOXMLRevisionEditingTests {
    private static let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"

    private func sample(_ body: String, settings: String = "<w:trackRevisions/>") throws -> OOXMLPackage {
        let main = """
        <w:document xmlns:w="\(Self.w)"><w:body>\(body)<w:sectPr/></w:body></w:document>
        """
        return try OOXMLPackage(data: OOXMLPackage.createArchive(parts: [
            OOXMLPackage.mainDocumentPath: Data(main.utf8),
            "word/settings.xml": Data("<w:settings xmlns:w=\"\(Self.w)\">\(settings)</w:settings>".utf8),
            "customXml/untouched.xml": Data("<unchanged/>".utf8)
        ]))
    }

    private func run(_ value: String) -> String {
        "<w:r><w:t xml:space=\"preserve\">\(value)</w:t></w:r>"
    }

    private func xml(_ package: OOXMLPackage) throws -> XMLDocument {
        let bytes = try #require(package.parts[OOXMLPackage.mainDocumentPath])
        return try XMLDocument(data: bytes, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
    }

    private func paragraphText(_ package: OOXMLPackage) throws -> [String] {
        let document = try xml(package)
        let paragraphs = try document.nodes(forXPath: "//*[local-name()='body']/*[local-name()='p']")
        return try paragraphs.map {
            try $0.nodes(forXPath: ".//*[local-name()='t']").reduce(into: "") {
                if let element = $1 as? XMLElement { $0 += OOXMLDocumentXML.literalWordText(in: element) }
            }
        }
    }

    @Test("Four commands change only one selected revision, preserve literal spaces and other parts")
    func allFourOperations() throws {
        let inserted = #"<w:ins w:id="1" w:author="Lawyer A"><w:r><w:rPr><w:b/></w:rPr><w:t xml:space="preserve"> новое </w:t></w:r></w:ins>"#
        let deleted = #"<w:del w:id="2" w:author="Lawyer B"><w:r><w:rPr><w:i/></w:rPr><w:delText xml:space="preserve"> старое </w:delText></w:r></w:del>"#
        let package = try sample("<w:p>\(run("А"))\(inserted)\(deleted)\(run("Б"))</w:p><w:p>\(run(" "))\(run("Параграф"))</w:p>")
        let items = try package.reviewCatalog().items
        #expect(items.count == 2)
        #expect(package.resolvableReviewRevisionIDs() == Set(items.map(\.id)))
        let expected = [["А новое Б", " Параграф"], ["АБ", " Параграф"],
                        ["А новое Б", " Параграф"], ["А новое  старое Б", " Параграф"]]
        for (index, item) in items.enumerated() {
            #expect(package.canResolveReviewRevision(item))
            for (step, accept) in [true, false].enumerated() {
                let output = try package.resolvingReviewRevision(item, accept: accept)
                let updated = try OOXMLPackage(data: output)
                #expect(try paragraphText(updated) == expected[index * 2 + step])
                #expect(updated.parts.filter { $0.key != OOXMLPackage.mainDocumentPath }
                        == package.parts.filter { $0.key != OOXMLPackage.mainDocumentPath })
                let remaining = try updated.reviewCatalog().items
                #expect(remaining.count == 1)
                #expect(remaining.first?.kind == items[1 - index].kind)
                #expect(remaining.first?.author == items[1 - index].author)
                #expect(remaining.first?.text == items[1 - index].text)
                let root = try xml(updated)
                if index == 0 && accept {
                    #expect(try root.nodes(forXPath: "//*[local-name()='p']/*[local-name()='r']/*[local-name()='rPr']/*[local-name()='b']").count == 1)
                }
                if index == 1 && !accept {
                    #expect(try root.nodes(forXPath: "//*[local-name()='p']/*[local-name()='r']/*[local-name()='rPr']/*[local-name()='i']").count == 1)
                    #expect(try root.nodes(forXPath: "//*[local-name()='delText']").isEmpty)
                }
            }
        }
        #expect(try package.reviewCatalog().items == items)
    }

    private func insertion(_ id: Int, _ value: String) -> String {
        #"<w:ins w:id="\#(id)" w:author="One Reviewer" w:date="2026-01-02T03:04:05Z">\#(run(value))</w:ins>"#
    }

    private func deletion(_ id: Int, _ value: String) -> String {
        #"<w:del w:id="\#(id)" w:author="One Reviewer" w:date="2026-01-02T03:04:05Z"><w:r><w:delText xml:space="preserve">\#(value)</w:delText></w:r></w:del>"#
    }

    @Test("Explicit two-mark decision changes only that pair in either order")
    func resolvesExplicitReplacement() throws {
        for firstIsInsert in [false, true] {
            let ins = insertion(11, "150 000")
            let del = deletion(12, "120 000")
            let chosen = firstIsInsert ? ins + del : del + ins
            let independent = insertion(13, "Б")
            let plain = try sample("""
                <w:p>\(run("⚖️ сумма: "))\(chosen)\(independent)\(run(" конец."))</w:p>
                <w:p><w:commentRangeStart w:id="9"/>\(run("Другой абзац"))
                <w:commentRangeEnd w:id="9"/><w:r><w:commentReference w:id="9"/></w:r></w:p>
                """)
            let package = try OOXMLPackage(data: plain.dataByUpdatingParts(updating: [
                "word/_rels/document.xml.rels": Data("""
                    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
                    <Relationship Id="comment" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/comments" Target="comments.xml"/>
                    </Relationships>
                    """.utf8),
                "word/comments.xml": Data("""
                    <w:comments xmlns:w="\(Self.w)"><w:comment w:id="9" w:author="Reviewer">
                    <w:p><w:r><w:t>Оставить примечание</w:t></w:r></w:p></w:comment></w:comments>
                    """.utf8)
            ]))
            let cards = try package.reviewCatalog().items
            let addition = try #require(cards.first { $0.text == "150 000" })
            let removal = try #require(cards.first { $0.text == "120 000" })
            let note = try #require(cards.first { $0.kind == .comment })
            #expect(package.canResolveReviewRevision(addition) && package.canResolveReviewRevision(removal))
            let preview = try package.reviewReplacementPreview(addition, removal)
            #expect(preview.oldText == "120 000" && preview.newText == "150 000")
            #expect(try package.reviewReplacementPreview(removal, addition) == preview)
            for accept in [false, true] {
                let output = try OOXMLPackage(data: package.resolvingReviewReplacement(removal, addition, accept: accept))
                let amount = accept ? "150 000" : "120 000"
                #expect(try paragraphText(output) == ["⚖️ сумма: \(amount)Б конец.", "Другой абзац"])
                let retained = try output.reviewCatalog().items
                #expect(retained.count == 2 && retained.first?.text == "Б")
                #expect(retained.last == note)
                #expect(output.parts.filter { $0.key != OOXMLPackage.mainDocumentPath }
                    == package.parts.filter { $0.key != OOXMLPackage.mainDocumentPath })
            }
        }
    }

    @Test("Rejects a duplicate selection, separate paragraphs, a third mark between, or an active annotation")
    func replacementRefusals() throws {
        let ins = insertion(11, "новое")
        let del = deletion(12, "старое")
        let another = insertion(13, "другая")
        let bodies = [
            "<w:p>\(ins)</w:p><w:p>\(del)</w:p>",
            "<w:p>\(ins)\(another)\(del)</w:p>",
            "<w:p>\(ins)\(run(" "))\(del)</w:p>",
            #"<w:p><w:commentRangeStart w:id="9"/>\#(ins)\#(del)<w:commentRangeEnd w:id="9"/><w:r><w:commentReference w:id="9"/></w:r></w:p>"#
        ]
        for body in bodies {
            let package = try sample(body)
            let cards = try package.reviewCatalog().items
            let i = try #require(cards.first { $0.text == "новое" })
            let d = try #require(cards.first { $0.text == "старое" })
            #expect(throws: OOXMLReviewRevisionEditingError.unsupportedOrStale) {
                try package.resolvingReviewReplacement(i, d, accept: true)
            }
        }
        let package = try sample("<w:p>\(ins)\(del)</w:p>")
        let cards = try package.reviewCatalog().items
        let first = try #require(cards.first)
        #expect(throws: OOXMLReviewRevisionEditingError.unsupportedOrStale) {
            try package.reviewReplacementPreview(first, first)
        }
        let moved = try sample("<w:p>\(run("prefix paragraph"))</w:p><w:p>\(ins)\(del)</w:p>")
        #expect(throws: OOXMLReviewRevisionEditingError.unsupportedOrStale) {
            try moved.resolvingReviewReplacement(cards[0], cards[1], accept: false)
        }
    }

    @Test("Preview includes full original literals beyond the excerpt and detects stale hidden tails")
    func exactLongRevisionText() throws {
        let prefix = String(repeating: "а", count: 2_010)
        let old = prefix + "OLD-TAIL"
        let new = " " + prefix + "NEW-TAIL "
        let package = try sample("<w:p>\(run("Начало " ))\(deletion(7, old))\(insertion(8, new))\(run(" конец"))</w:p>")
        let cards = try package.reviewCatalog().items
        #expect(cards.allSatisfy { $0.text.utf16.count <= 2_000 })
        let preview = try package.reviewReplacementPreview(cards[0], cards[1])
        #expect(preview.oldText == old && preview.newText == new)
        let newer = try sample("<w:p>\(run("Начало " ))\(deletion(7, prefix + "CHANGED"))\(insertion(8, new))\(run(" конец"))</w:p>")
        let newerCards = try newer.reviewCatalog().items
        #expect(newerCards[0].text == cards[0].text && newerCards[0].id == cards[0].id)
        #expect(throws: OOXMLReviewRevisionEditingError.unsupportedOrStale) {
            try newer.reviewReplacementPreview(cards[0], cards[1])
        }
    }

    @Test("Optional native Microsoft Word replacement sample round-trips both decisions")
    func nativeWordReplacementWitness() throws {
        guard let input = ProcessInfo.processInfo.environment["LAWMATIC_WORD_REPLACEMENT_SOURCE"] else { return }
        let source = try OOXMLPackage(data: Data(contentsOf: URL(fileURLWithPath: input)))
        let cards = try source.reviewCatalog().items
        let del = try #require(cards.first { $0.kind == .deletion })
        let ins = try #require(cards.first { $0.kind == .insertion })
        let preview = try source.reviewReplacementPreview(del, ins)
        #expect(preview.oldText == "120 000" && preview.newText == "150 000")
        for accept in [true, false] {
            let data = try source.resolvingReviewReplacement(ins, del, accept: accept)
            let result = try OOXMLPackage(data: data)
            let amount = accept ? "150 000" : "120 000"
            #expect(try paragraphText(result) == ["Неустойка: \(amount) рублей."])
            #expect(try result.reviewCatalog().items.isEmpty)
            #expect(result.parts.filter { $0.key != OOXMLPackage.mainDocumentPath }
                == source.parts.filter { $0.key != OOXMLPackage.mainDocumentPath })
            if let dir = ProcessInfo.processInfo.environment["LAWMATIC_WORD_REPLACEMENT_WITNESSES"] {
                try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("pair-\(accept ? "accept" : "reject").docx"))
            }
        }
    }

    @Test("Equal revision snippets select by source ordinal, not matching text")
    func selectsUniqueSource() throws {
        let a = "<w:ins w:id=\"1\" w:author=\"QA\">\(run("совпадение"))</w:ins>"
        let b = "<w:ins w:id=\"2\" w:author=\"QA\">\(run("совпадение"))</w:ins>"
        let package = try sample("<w:p>\(a)</w:p><w:p>\(b)</w:p>")
        let cards = try package.reviewCatalog().items
        #expect(cards.count == 2 && cards[0].text == cards[1].text)
        let result = try OOXMLPackage(data: package.resolvingReviewRevision(cards[1], accept: false))
        #expect(try paragraphText(result) == ["совпадение", ""])
        let left = try result.reviewCatalog().items
        #expect(left.count == 1 && left[0].id == cards[0].id)
        #expect(!result.canResolveReviewRevision(cards[1]))
        #expect(throws: OOXMLReviewRevisionEditingError.unsupportedOrStale) {
            _ = try result.resolvingReviewRevision(cards[1], accept: true)
        }
    }

    @Test("Rejects nested, structural, overlaps, duplicate IDs, fields and document protection")
    func refusesUnsafeWrites() throws {
        let good = "<w:ins w:id=\"1\">\(run("простая"))</w:ins>"
        let cases = [
            try sample("<w:p><w:ins w:id=\"2\">\(good)</w:ins></w:p>"),
            try sample("<w:p><w:pPr><w:rPr><w:ins w:id=\"1\"/></w:rPr></w:pPr>\(run("текст"))</w:p>"),
            try sample("<w:tbl><w:tr><w:tc><w:p>\(good)</w:p></w:tc></w:tr></w:tbl>"),
            try sample("<w:p><w:commentRangeStart w:id=\"0\"/>\(run("начало"))</w:p><w:p>\(good)</w:p><w:p><w:commentRangeEnd w:id=\"0\"/><w:r><w:commentReference w:id=\"0\"/></w:r></w:p>"),
            try sample("<w:p>\(good)\(good)</w:p>"),
            try sample("<w:p><w:fldSimple w:instr=\"PAGE\">\(run("1"))</w:fldSimple>\(good)</w:p>"),
            try sample("<w:p><w:ins w:id=\"1\"><w:r><w:fldChar w:fldCharType=\"begin\"/></w:r></w:ins></w:p>"),
            try sample("<w:p>\(good)</w:p>", settings: "<w:documentProtection w:edit=\"trackedChanges\" w:enforcement=\"1\"/>")
        ]
        for package in cases {
            let cards = try package.reviewCatalog().items
            #expect(!cards.isEmpty)
            #expect(package.resolvableReviewRevisionIDs().isEmpty)
            for card in cards {
                #expect(!package.canResolveReviewRevision(card))
                #expect(throws: OOXMLReviewRevisionEditingError.unsupportedOrStale) {
                    _ = try package.resolvingReviewRevision(card, accept: false)
                }
            }
        }
    }

    @Test("Write protection and package signature origins refuse mutation before reserializing")
    func signatureAndWriteProtection() throws {
        let body = "<w:p><w:ins w:id=\"1\">\(run("правка"))</w:ins></w:p>"
        let plain = try sample(body)
        let signed = try OOXMLPackage(data: plain.dataByUpdatingParts(updating: [
            "_xmlsignatures/origin.sigs": Data()
        ]))
        let custom = try OOXMLPackage(data: plain.dataByUpdatingParts(updating: [
            "_rels/.rels": Data("""
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
              <Relationship Id="rIdSig" Type="http://schemas.openxmlformats.org/package/2006/relationships/digital-signature/origin"
                Target="Documents/Signatures/origin.sigs"/>
            </Relationships>
            """.utf8)
        ]))
        let protected = try sample(body, settings: #"<w:writeProtection/>"#)
        for package in [signed, custom, protected] {
            #expect(try !package.reviewPackageAllowsMutation())
            let card = try #require(package.reviewCatalog().items.first)
            #expect(!package.canResolveReviewRevision(card))
            #expect(throws: OOXMLReviewRevisionEditingError.unsupportedOrStale) {
                _ = try package.resolvingReviewRevision(card, accept: true)
            }
        }
    }

    @Test("Optional Microsoft Word scratch fixture permits individual inline decisions without touching comment parts")
    func nativeWordRevisionWitness() throws {
        guard let path = ProcessInfo.processInfo.environment["LAWMATIC_WORD_REVIEW_WITNESS"] else { return }
        let source = try OOXMLPackage(data: Data(contentsOf: URL(fileURLWithPath: path)))
        let original = try source.reviewCatalog().items
        let insertion = try #require(original.first { $0.kind == .insertion })
        let deletion = try #require(original.first { $0.kind == .deletion })
        for item in [insertion, deletion] {
            #expect(source.canResolveReviewRevision(item))
            for accept in [true, false] {
                let data = try source.resolvingReviewRevision(item, accept: accept)
                let updated = try OOXMLPackage(data: data)
                let cards = try updated.reviewCatalog().items
                #expect(!cards.contains(where: { $0.kind == item.kind }))
                #expect(cards.filter { $0.kind == .comment }.map(\.text) ==
                    original.filter { $0.kind == .comment }.map(\.text))
                #expect(updated.parts.filter { $0.key != OOXMLPackage.mainDocumentPath }
                        == source.parts.filter { $0.key != OOXMLPackage.mainDocumentPath })
                if let out = ProcessInfo.processInfo.environment["LAWMATIC_WORD_REVIEW_OUTPUT"] {
                    try data.write(to: URL(fileURLWithPath: out).appendingPathComponent("qa91-\(item.kind.rawValue)-\(accept ? "accept" : "reject").docx"))
                }
            }
        }
    }
}
#endif
