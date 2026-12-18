#if os(macOS)
import AppKit
import Testing
@testable import LawMaticOOXML

@Suite("Ordinary OOXML header and footer")
@MainActor
struct OOXMLHeaderFooterEditingTests {
    private let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    private let r = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private let rel = "http://schemas.openxmlformats.org/package/2006/relationships"

    private func fixture(section: String = "<w:sectPr/>", relationships: String = "",
                         extra: [String: String] = [:]) throws -> OOXMLPackage {
        let main = """
        <w:document xmlns:w="\(w)" xmlns:r="\(r)"><w:body><w:p><w:r><w:t>BODY</w:t></w:r><w:r><w:t xml:space="preserve"> </w:t></w:r><w:r><w:t>TEXT</w:t></w:r></w:p>\(section)</w:body></w:document>
        """
        let types = """
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>
        """
        var input = [
            "[Content_Types].xml": types,
            "_rels/.rels": "<Relationships xmlns=\"\(rel)\"><Relationship Id=\"root\" Type=\"\(r)/officeDocument\" Target=\"word/document.xml\"/></Relationships>",
            "word/document.xml": main,
            "word/_rels/document.xml.rels": "<Relationships xmlns=\"\(rel)\">\(relationships)</Relationships>",
            "customXml/keep.xml": "<data>opaque</data>"
        ]
        for (key, value) in extra { input[key] = value }
        return try OOXMLPackage(data: OOXMLPackage.createArchive(parts: input.mapValues { Data($0.utf8) }))
    }

    private func relation(_ id: String, _ kind: String, _ target: String) -> String {
        "<Relationship Id=\"\(id)\" Type=\"\(r)/\(kind)\" Target=\"\(target)\"/>"
    }

    @Test("Adds and removes only its own right-aligned genuine PAGE field")
    func addsAndRemovesPageNumber() throws {
        let input = try fixture(section: "<w:sectPr><w:pgNumType w:start=\"0\"/></w:sectPr>")
        let plain = try OOXMLPackage(data: input.settingSimpleHeaderFooterText("  Договор & Акт  ", for: .footer))
        let edited = try OOXMLPackage(data: plain.settingStandardPageNumber(true))
        #expect(Set(plain.parts.keys.filter { plain.parts[$0] != edited.parts[$0] }) == ["word/footer1.xml"])
        let footer = try #require(edited.headerFooterCatalog().first)
        #expect(footer.attributedString.string == "  Договор & Акт  \n0")
        #expect(footer.replacingPageNumberFields(with: 12).string == "  Договор & Акт  \n12")
        #expect(try edited.settingStandardPageNumber(true) == edited.originalData)
        let removed = try OOXMLPackage(data: edited.settingStandardPageNumber(false))
        #expect(try removed.simpleHeaderFooterText(for: .footer) == "  Договор & Акт  ")
        #expect(removed.parts["word/document.xml"] == plain.parts["word/document.xml"])
        #expect(try removed.settingStandardPageNumber(false) == removed.originalData)
    }


    @Test("Preserves a whitespace-only original footer through PAGE addition and removal")
    func preservesLiteralFooterSpacesWithPageNumber() throws {
        let input = try fixture()
        let plain = try OOXMLPackage(data: input.settingSimpleHeaderFooterText("   ", for: .footer))
        let edited = try OOXMLPackage(data: plain.settingStandardPageNumber(true))
        #expect(try edited.headerFooterCatalog().first?.replacingPageNumberFields(with: 2).string == "   \n2")
        let removed = try OOXMLPackage(data: edited.settingStandardPageNumber(false))
        #expect(try removed.simpleHeaderFooterText(for: .footer) == "   ")
    }

    @Test("Keeps unknown, locked and cross-paragraph fields as original caches")
    func protectsUnsupportedPageFields() throws {
        let section = "<w:sectPr><w:footerReference w:type=\"default\" r:id=\"f\"/></w:sectPr>"
        let rels = relation("f", "footer", "footer1.xml")
        for payload in [
            "<w:p><w:fldSimple w:instr=\"PAGE\" w:fldLock=\"1\"><w:r><w:t>97</w:t></w:r></w:fldSimple></w:p>",
            "<w:p><w:fldSimple w:instr=\"NUMPAGES\"><w:r><w:t>97</w:t></w:r></w:fldSimple></w:p>",
            "<w:p><w:r><w:fldChar w:fldCharType=\"begin\"/></w:r></w:p><w:p><w:fldSimple w:instr=\"PAGE\"><w:r><w:t>97</w:t></w:r></w:fldSimple></w:p><w:p><w:r><w:fldChar w:fldCharType=\"end\"/></w:r></w:p>"
        ] {
            let input = try fixture(section: section, relationships: rels,
                  extra: ["word/footer1.xml": "<w:ftr xmlns:w=\"\(w)\">\(payload)</w:ftr>"])
            let story = try #require(input.headerFooterCatalog().first)
            #expect(story.pageNumberRanges.isEmpty)
            #expect(story.replacingPageNumberFields(with: 44).string.contains("97"))
            #expect(throws: OOXMLPageNumberEditError.unsupportedFooter) { try input.settingStandardPageNumber(true) }
            #expect(throws: OOXMLPageNumberEditError.unsupportedFooter) { try input.settingStandardPageNumber(false) }
        }
    }

    @Test("Bounds measurable text stories without changing signed authored page margins")
    func measuresOnlyRepresentedStoryGeometry() throws {
        let ref = """
        <w:sectPr><w:headerReference w:type="default" r:id="h"/>
        <w:pgMar w:top="-1440" w:bottom="1440" w:left="1440" w:right="1440" w:header="720" w:footer="720" w:gutter="0"/></w:sectPr>
        """
        let relationship = relation("h", "header", "header1.xml")
        let safe = """
        <w:p><w:pPr><w:spacing w:before="0" w:after="0" w:line="480" w:lineRule="exact"/></w:pPr>
        <w:r><w:rPr><w:rFonts w:ascii="Arial" w:hAnsi="Arial"/><w:sz w:val="22"/></w:rPr><w:t>VISIBLE</w:t></w:r></w:p>
        """
        let storyPath = "word/header1.xml"
        let reviewCases: [(text: String, hasStyles: Bool, measurable: Bool)] = [
            (safe + safe, false, true),
            (safe, true, true),
            ("<w:p><w:r><w:t>IMPLICIT</w:t></w:r></w:p>", true, false),
            (safe + "<w:p/>", false, true),
            ("<w:p><w:r><w:t>TABS</w:t><w:tab/></w:r></w:p>", false, false),
            ("<w:tbl><w:tr><w:tc>" + safe + "</w:tc></w:tr></w:tbl>", false, false),
            ("<w:p><w:fldSimple w:instr=\"NUMPAGES\"><w:r><w:t>97</w:t></w:r></w:fldSimple></w:p>", false, false)
        ]
        for review in reviewCases {
            var extra = [storyPath: "<w:hdr xmlns:w=\"\(w)\">\(review.text)</w:hdr>"]
            if review.hasStyles {
                extra["word/styles.xml"] = """
                <w:styles xmlns:w="\(w)"><w:docDefaults><w:pPrDefault><w:pPr>
                <w:spacing w:after="240"/>
                </w:pPr></w:pPrDefault></w:docDefaults></w:styles>
                """
            }
            let input = try fixture(section: ref, relationships: relationship, extra: extra)
            let story = try #require(input.headerFooterCatalog().first)
            #expect(story.canMeasureBodyReservation == review.measurable)
            #expect(try input.documentLayout().primaryPageLayout.marginTopPoints == -72)
            #expect(input.parts[storyPath] == Data(extra[storyPath]!.utf8))
        }
    }

    @Test("First-page switch preserves both dormant first story parts and ordinary/even stories")
    func firstPageFlagDoesNotRewriteStories() throws {
        let headerRef = #"<w:headerReference w:type="first" r:id="hFirst"/>"#
        let footerRef = #"<w:footerReference w:type="first" r:id="fFirst"/>"#
        let evenRef = #"<w:footerReference w:type="even" r:id="fEven"/>"#
        let defaultRef = #"<w:footerReference w:type="default" r:id="fDefault"/>"#
        let refs = headerRef + footerRef + evenRef + defaultRef
        let rels = relation("hFirst", "header", "header1.xml") + relation("fFirst", "footer", "footer1.xml")
            + relation("fEven", "footer", "footer2.xml") + relation("fDefault", "footer", "footer3.xml")
            + relation("settings", "settings", "settings.xml")
        let pageField = #"<w:p><w:fldSimple w:instr="PAGE"><w:r><w:t>97</w:t></w:r></w:fldSimple></w:p>"#
        let extra = [
            "word/header1.xml": "<w:hdr xmlns:w=\"\(w)\"><w:p><w:r><w:t>FIRST HEADER</w:t></w:r></w:p></w:hdr>",
            "word/footer1.xml": "<w:ftr xmlns:w=\"\(w)\"><w:p><w:r><w:t>FIRST FOOTER</w:t></w:r></w:p></w:ftr>",
            "word/footer2.xml": "<w:ftr xmlns:w=\"\(w)\">\(pageField)</w:ftr>",
            "word/footer3.xml": "<w:ftr xmlns:w=\"\(w)\">\(pageField)</w:ftr>",
            "word/settings.xml": "<w:settings xmlns:w=\"\(w)\"><w:evenAndOddHeaders/></w:settings>"
        ]
        let original = try fixture(section: "<w:sectPr>\(refs)<w:pgNumType w:start=\"2\"/><w:docGrid/></w:sectPr>",
                                   relationships: rels, extra: extra)
        #expect(try original.settingDifferentFirstPage(false) == original.originalData)
        #expect(try original.headerFooterVariant(onPhysicalPage: 0) == .even)
        #expect(throws: OOXMLSimpleHeaderFooterError.inactiveFirstPage) {
            try original.settingSimpleHeaderFooterText("WRONG", for: .header, variant: .first)
        }
        let enabled = try OOXMLPackage(data: original.settingDifferentFirstPage(true))
        #expect(try enabled.differentFirstPageEnabled())
        #expect(try enabled.headerFooterVariant(onPhysicalPage: 0) == .first)
        #expect(try enabled.headerFooterVariant(onPhysicalPage: 1) == .default)
        #expect(try enabled.headerFooterVariant(onPhysicalPage: 2) == .even)
        #expect(try enabled.simpleHeaderFooterText(for: .header, variant: .first) == "FIRST HEADER")
        #expect(try enabled.simpleHeaderFooterText(for: .footer, variant: .first) == "FIRST FOOTER")
        #expect(try enabled.settingDifferentFirstPage(true) == enabled.originalData)
        let main = try #require(enabled.parts["word/document.xml"])
        #expect(try OOXMLDocumentXML(data: main).paragraphTexts == ["BODY TEXT"])
        let newXML = try XMLDocument(data: main)
        let section = try #require(try newXML.nodes(forXPath: "//*[local-name()='sectPr']").first as? XMLElement)
        #expect((section.children ?? []).compactMap { ($0 as? XMLElement)?.localName }.suffix(3)
                == ["pgNumType", "titlePg", "docGrid"])
        let edited = try OOXMLPackage(data: enabled.settingSimpleHeaderFooterText("Edited FIRST", for: .header, variant: .first))
        #expect(Set(enabled.parts.keys.filter { enabled.parts[$0] != edited.parts[$0] }) == ["word/header1.xml"])
        let disabled = try OOXMLPackage(data: edited.settingDifferentFirstPage(false))
        #expect(try !disabled.differentFirstPageEnabled())
        #expect(try disabled.headerFooterVariant(onPhysicalPage: 0) == .even)
        #expect(Set(edited.parts.keys.filter { edited.parts[$0] != disabled.parts[$0] }) == ["word/document.xml"])
        let again = try OOXMLPackage(data: disabled.settingDifferentFirstPage(true))
        #expect(try again.simpleHeaderFooterText(for: .header, variant: .first) == "Edited FIRST")
        #expect(try again.simpleHeaderFooterText(for: .footer, variant: .first) == "FIRST FOOTER")
        #expect(again.parts["word/footer2.xml"] == original.parts["word/footer2.xml"])
        #expect(again.parts["word/footer3.xml"] == original.parts["word/footer3.xml"])
    }

    @Test("A missing active first reference is blank and creates an independent part only on edit")
    func createsMissingFirstWithoutStealingExistingParts() throws {
        let latent = "<w:hdr xmlns:w=\"\(w)\"><w:p><w:r><w:t>Unreferenced</w:t></w:r></w:p></w:hdr>"
        let ordinary = "<w:hdr xmlns:w=\"\(w)\"><w:p><w:r><w:t>Default</w:t></w:r></w:p></w:hdr>"
        let package = try fixture(section: #"<w:sectPr><w:headerReference w:type="default" r:id="ordinary"/><w:titlePg/></w:sectPr>"#,
                                  relationships: relation("ordinary", "header", "header1.xml"),
                                  extra: ["word/header1.xml": ordinary, "word/HEADER2.xml": latent])
        #expect(try package.simpleHeaderFooterText(for: .header, variant: .first) == "")
        #expect(try package.settingSimpleHeaderFooterText("", for: .header, variant: .first) == package.originalData)
        let edited = try OOXMLPackage(data: package.settingSimpleHeaderFooterText("First only", for: .header, variant: .first))
        #expect(edited.parts["word/header1.xml"] == package.parts["word/header1.xml"])
        #expect(edited.parts["word/HEADER2.xml"] == package.parts["word/HEADER2.xml"])
        #expect(edited.parts["word/header3.xml"] != nil)
        #expect(try edited.simpleHeaderFooterText(for: .header) == "Default")
        #expect(try edited.simpleHeaderFooterText(for: .header, variant: .first) == "First only")
        #expect(try edited.simpleHeaderFooterText(for: .footer, variant: .first) == "")
    }

    @Test("Creates, replaces, clears and no-ops without writing unrelated parts")
    func createsAndEdits() throws {
        let input = try fixture()
        #expect(try input.simpleHeaderFooterText(for: .header) == "")
        #expect(try input.settingSimpleHeaderFooterText("", for: .header) == input.originalData)

        let upper = try OOXMLPackage(data: input.settingSimpleHeaderFooterText("  Дело & 🦋  ", for: .header))
        let lower = try OOXMLPackage(data: upper.settingSimpleHeaderFooterText("Подпись", for: .footer))
        #expect(try lower.simpleHeaderFooterText(for: .header) == "  Дело & 🦋  ")
        #expect(try lower.simpleHeaderFooterText(for: .footer) == "Подпись")
        #expect(try lower.headerFooterCatalog().map(\.attributedString.string) == ["Подпись", "  Дело & 🦋  "])
        let persistedBody = try #require(lower.parts["word/document.xml"])
        #expect(try OOXMLDocumentXML(data: persistedBody).paragraphTexts == ["BODY TEXT"])
        #expect(lower.parts["customXml/keep.xml"] == input.parts["customXml/keep.xml"])
        let replaced = try OOXMLPackage(data: lower.settingSimpleHeaderFooterText("   ", for: .header))
        let touched = Set(lower.parts.keys.filter { replaced.parts[$0] != lower.parts[$0] })
        #expect(touched == ["word/header1.xml"])
        #expect(try replaced.simpleHeaderFooterText(for: .header) == "   ")
        #expect(try replaced.headerFooterCatalog().first(where: { $0.region == .header })?.attributedString.string == "   ")
        let cleared = try OOXMLPackage(data: replaced.settingSimpleHeaderFooterText("", for: .header))
        #expect(try cleared.simpleHeaderFooterText(for: .header) == "")
        #expect(try cleared.settingSimpleHeaderFooterText("", for: .header) == cleared.originalData)
    }

    @Test("Word page parity uses actual linked settings and first-page flag value")
    func logicalParity() throws {
        let rels = relation("settings", "settings", "custom/set.xml")
        let settings = "<w:settings xmlns:w=\"\(w)\"><w:evenAndOddHeaders w:val=\"true\"/></w:settings>"
        let extra = ["word/custom/set.xml": settings]
        let off = try fixture(section: "<w:sectPr><w:pgNumType w:start=\"2\"/><w:titlePg w:val=\"false\"/></w:sectPr>",
                              relationships: rels, extra: extra)
        #expect(try off.isDefaultHeaderFooterPage(0) == false)
        #expect(try off.isDefaultHeaderFooterPage(1) == true)
        #expect(try off.isDefaultHeaderFooterPage(2) == false)
        let on = try fixture(section: "<w:sectPr><w:titlePg w:val=\"1\"/></w:sectPr>",
                             relationships: rels, extra: extra)
        #expect(try on.isDefaultHeaderFooterPage(0) == false)
        #expect(try on.isDefaultHeaderFooterPage(1) == false)
        #expect(try on.isDefaultHeaderFooterPage(2) == true)
        let implicit = try fixture(section: "", relationships: rels, extra: extra)
        #expect(try implicit.isDefaultHeaderFooterPage(1) == false)
    }

    @Test("Case-equivalent package part names and relationships are not overwritten")
    func protectsCaseEquivalentParts() throws {
        let story = "<w:hdr xmlns:w=\"\(w)\"><w:p><w:r><w:t>SPECIAL</w:t></w:r></w:p></w:hdr>"
        let special = "<w:sectPr><w:headerReference w:type=\"first\" r:id=\"rId1\"/><w:titlePg/></w:sectPr>"
        let input = try fixture(section: special, relationships: relation("rId1", "header", "Header1.xml"),
                                extra: ["word/Header1.xml": story])
        let created = try OOXMLPackage(data: input.settingSimpleHeaderFooterText("Ordinary", for: .header))
        #expect(created.parts["word/Header1.xml"] == input.parts["word/Header1.xml"])
        #expect(created.parts["word/header1.xml"] == nil)
        #expect(created.parts["word/header2.xml"] != nil)
        let sharedSection = "<w:sectPr><w:headerReference w:type=\"default\" r:id=\"rId1\"/><w:headerReference w:type=\"first\" r:id=\"rId2\"/></w:sectPr>"
        let shared = try fixture(section: sharedSection,
                                 relationships: relation("rId1", "header", "header1.xml") + relation("rId2", "header", "Header1.xml"),
                                 extra: ["word/header1.xml": story])
        #expect(throws: OOXMLSimpleHeaderFooterError.complexOrShared) {
            try shared.settingSimpleHeaderFooterText("Safe", for: .header)
        }
    }

    @Test("Rich stories, authored soft breaks, and multiple sections refuse writes")
    func refusesUnsafeStories() throws {
        let reference = "<w:sectPr><w:headerReference w:type=\"default\" r:id=\"rId1\"/></w:sectPr>"
        let relation = relation("rId1", "header", "header1.xml")
        for payload in [
            "<w:p><w:fldSimple w:instr=\"PAGE\"><w:r><w:t>1</w:t></w:r></w:fldSimple></w:p>",
            "<w:p><w:r><w:t>BEFORE</w:t><w:br/><w:t>AFTER</w:t></w:r></w:p>",
            "<w:p><w:r><w:t>1</w:t><w:tab/><w:t>2</w:t></w:r></w:p>",
            "<w:tbl><w:tr><w:tc><w:p/></w:tc></w:tr></w:tbl>",
            "<w:p><w:r><w:drawing/></w:r></w:p>",
            "<w:p><w:pPr><w:ind w:left=\"6000\"/></w:pPr><w:r><w:t>A</w:t></w:r></w:p>"
        ] {
            let input = try fixture(section: reference, relationships: relation,
                                    extra: ["word/header1.xml": "<w:hdr xmlns:w=\"\(w)\">\(payload)</w:hdr>"])
            #expect(throws: OOXMLSimpleHeaderFooterError.complexOrShared) {
                try input.settingSimpleHeaderFooterText("Safe", for: .header)
            }
        }
        let section = "<w:p><w:pPr><w:sectPr/></w:pPr></w:p><w:sectPr/>"
        #expect(throws: OOXMLSimpleHeaderFooterError.requiresSingleSection) {
            try fixture(section: section).settingSimpleHeaderFooterText("Safe", for: .header)
        }
        #expect(throws: OOXMLSimpleHeaderFooterError.invalidText) {
            try fixture().settingSimpleHeaderFooterText("Line\tBreak", for: .footer)
        }
    }
    @Test("Plain multi-paragraph stories round-trip long lines, styles, literal spaces and terminal blanks")
    func editsPlainParagraphs() throws {
        let section = #"<w:sectPr><w:headerReference w:type="default" r:id="header1"/></w:sectPr>"#
        let payload = """
        <w:hdr xmlns:w="\(w)">
          <w:p><w:pPr><w:spacing w:before="0" w:after="0" w:line="480" w:lineRule="exact"/><w:jc w:val="right"/></w:pPr>
            <w:r><w:rPr><w:rFonts w:ascii="Arial" w:hAnsi="Arial"/><w:b/><w:sz w:val="22"/></w:rPr><w:t>INITIAL</w:t></w:r></w:p>
          <w:p><w:pPr><w:jc w:val="center"/></w:pPr><w:r><w:t xml:space="preserve">   </w:t></w:r></w:p>
          <w:p><w:pPr><w:jc w:val="left"/></w:pPr><w:r><w:t>TAIL</w:t></w:r></w:p>
        </w:hdr>
        """
        let original = try fixture(section: section, relationships: relation("header1", "header", "header1.xml"),
                                   extra: ["word/header1.xml": payload])
        #expect(try original.simpleHeaderFooterText(for: .header) == "INITIAL\n   \nTAIL")
        let long = String(repeating: "Компания 👩🏽‍💻 · ", count: 18)
        let text = long + "\nNEW\n\n   \nTAIL\n"
        let edited = try OOXMLPackage(data: original.settingSimpleHeaderFooterText(text, for: .header))
        let actual = try #require(edited.headerFooterCatalog().first)
        #expect(try edited.simpleHeaderFooterText(for: .header).utf16.elementsEqual(text.utf16))
        #expect(actual.attributedString.string.utf16.elementsEqual(text.utf16))
        #expect(actual.textForLayout().string.utf16.elementsEqual((text + " ").utf16))
        #expect(actual.canMeasureBodyReservation)
        let document = try XMLDocument(data: #require(edited.parts["word/header1.xml"]))
        let paragraphs = try document.nodes(forXPath: "/*[local-name()='hdr']/*[local-name()='p']")
        #expect(paragraphs.count == 6)
        let styles = paragraphs.map { node in
            (node as? XMLElement)?.elements(forLocalName: "pPr", uri: w).first?
                .elements(forLocalName: "jc", uri: w).first.flatMap { OOXMLPackage.headerFooterWordAttribute($0, "val") }
        }
        // Even unchanged middle paragraphs keep distinct authored properties.
        #expect(styles == ["right", "right", "right", "center", "left", "left"])
        #expect(edited.parts.keys.filter { edited.parts[$0] != original.parts[$0] } == ["word/header1.xml"])
        #expect(try edited.settingSimpleHeaderFooterText(text, for: .header) == edited.originalData)
        let newFooter = try OOXMLPackage(data: edited.settingSimpleHeaderFooterText("Я\n\nБ\n", for: .footer))
        let lower = try #require(newFooter.headerFooterCatalog().first { $0.region == .footer })
        #expect(lower.canMeasureBodyReservation)
        #expect(lower.attributedString.string == "Я\n\nБ\n")
        #expect(lower.textForLayout().string == "Я\n\nБ\n ")
    }

    @Test("An ambiguous deletion cannot move formatting between identical story paragraphs")
    func protectsAmbiguousParagraphFormatting() throws {
        let section = #"<w:sectPr><w:headerReference w:type="default" r:id="header1"/></w:sectPr>"#
        let payload = """
        <w:hdr xmlns:w="\(w)">
          <w:p><w:pPr><w:jc w:val="left"/></w:pPr><w:r><w:t>IDENTICAL</w:t></w:r></w:p>
          <w:p><w:pPr><w:jc w:val="right"/></w:pPr><w:r><w:t>IDENTICAL</w:t></w:r></w:p>
          <w:p><w:r><w:t>UNIQUE</w:t></w:r></w:p>
        </w:hdr>
        """
        let original = try fixture(section: section, relationships: relation("header1", "header", "header1.xml"),
                                   extra: ["word/header1.xml": payload])
        #expect(try original.settingSimpleHeaderFooterText("IDENTICAL\nIDENTICAL\nUNIQUE", for: .header) == original.originalData)
        #expect(throws: OOXMLSimpleHeaderFooterError.complexOrShared) {
            try original.settingSimpleHeaderFooterText("IDENTICAL\nUNIQUE", for: .header)
        }
        let edited = try OOXMLPackage(data: original.settingSimpleHeaderFooterText("IDENTICAL\nIDENTICAL\nREVISED", for: .header))
        #expect(try edited.simpleHeaderFooterText(for: .header) == "IDENTICAL\nIDENTICAL\nREVISED")
    }

}
#endif
