#if os(macOS)
import AppKit
import Foundation
import Testing
@testable import LawMaticOOXML

@Suite("Exact OOXML run formatting")
struct OOXMLRunFormattingTests {
    private let regular = NSFont(name: "ArialMT", size: 12)!
    private let bold = NSFont(name: "Arial-BoldMT", size: 12)!

    @Test("The beginning, middle, and end of one Word run format independently, including UTF-16")
    func selectedTextOnly() throws {
        let value = "До 😀 после "
        let ns = value as NSString
        let ordinary = """
        <w:r w:rsidR="000A000B"><w:rPr><w:rStyle w:val="LegalEmphasis"/>
        <w:rFonts w:ascii="Arial" w:hAnsi="Arial" w:cs="Arabic Typesetting" w:eastAsia="Yu Mincho"/>
        <w:bCs/><w:color w:val="123456" w:themeColor="accent2"/><w:lang w:val="ru-RU"/></w:rPr>
        <w:t xml:space="preserve">\(value)</w:t></w:r>
        """
        let untouched = "<w:r><w:rPr><w:vanish/><ext:keep ext:flag=\"opaque\"/></w:rPr><w:t>Next</w:t></w:r>"
        let source = try package(body: """
        <w:p><w:bookmarkStart w:id="7" w:name="anchor"/>\(ordinary)<w:bookmarkEnd w:id="7"/></w:p>
        <w:p>\(untouched)</w:p>
        """)
        let initial = NSAttributedString(string: value + "\nNext\n", attributes: [.font: regular])
        for selectedText in ["До", "😀", "после "] {
            let selection = ns.range(of: selectedText)
            let edited = NSMutableAttributedString(attributedString: initial)
            edited.addAttribute(.font, value: bold, range: selection)
            let result = try save(source, original: initial, edited: edited)
            let paragraphs = try nodes(in: result, xpath: "//*[local-name()='body']/*[local-name()='p']")
            let runs = try #require(paragraphs.first).children?.compactMap { $0 as? XMLElement }
                .filter { $0.localName == "r" } ?? []
            let texts = runs.map { $0.elements(forLocalName: "t", uri: wmlURI).first?.stringValue ?? "" }
            #expect(texts.joined() == value)
            #expect(runs.count == (selectedText == "😀" ? 3 : 2))
            var emphasized: [String] = []
            for (run, text) in zip(runs, texts) {
                let properties = try #require(run.elements(forLocalName: "rPr", uri: wmlURI).first)
                let names = properties.children?.compactMap { $0.localName } ?? []
                if properties.elements(forLocalName: "b", uri: wmlURI).first?.attribute(forName: "w:val")?.stringValue == "1" {
                    emphasized.append(text)
                    #expect(names == ["rStyle", "rFonts", "b", "bCs", "color", "lang"])
                } else {
                    #expect(names == ["rStyle", "rFonts", "bCs", "color", "lang"])
                }
                #expect(run.attribute(forName: "w:rsidR")?.stringValue == "000A000B")
                #expect(properties.elements(forLocalName: "rStyle", uri: wmlURI).first?.attribute(forName: "w:val")?.stringValue == "LegalEmphasis")
                #expect(properties.elements(forLocalName: "rFonts", uri: wmlURI).first?.attribute(forName: "w:cs")?.stringValue == "Arabic Typesetting")
                #expect(properties.elements(forLocalName: "rFonts", uri: wmlURI).first?.attribute(forName: "w:eastAsia")?.stringValue == "Yu Mincho")
                #expect(properties.elements(forLocalName: "color", uri: wmlURI).first?.attribute(forName: "w:themeColor")?.stringValue == "accent2")
                #expect(properties.elements(forLocalName: "lang", uri: wmlURI).first?.attribute(forName: "w:val")?.stringValue == "ru-RU")
                #expect(properties.elements(forLocalName: "bCs", uri: wmlURI).count == 1)
                #expect(run.elements(forLocalName: "t", uri: wmlURI).first?.attribute(forName: "xml:space")?.stringValue == "preserve")
            }
            #expect(emphasized == [selectedText])
            #expect(paragraphs[0].elements(forLocalName: "bookmarkStart", uri: wmlURI).first?.attribute(forName: "w:id")?.stringValue == "7")
            #expect(paragraphs[0].elements(forLocalName: "bookmarkEnd", uri: wmlURI).first?.attribute(forName: "w:id")?.stringValue == "7")
            #expect(paragraphs[1].xmlString.contains(untouched))
            #expect(result.parts.filter { $0.key != OOXMLPackage.mainDocumentPath }
                == source.parts.filter { $0.key != OOXMLPackage.mainDocumentPath })
        }
    }

    @Test("Removing inherited bold writes a direct false, not a deletion")
    func inheritedBoldOff() throws {
        let source = try package(body: """
        <w:p><w:r><w:rPr><w:rStyle w:val="InheritedBold"/></w:rPr><w:t>AlphaBeta</w:t></w:r></w:p>
        """)
        let initial = NSAttributedString(string: "AlphaBeta\n", attributes: [.font: bold])
        let edited = NSMutableAttributedString(attributedString: initial)
        edited.addAttribute(.font, value: regular, range: NSRange(location: 5, length: 4))
        let result = try save(source, original: initial, edited: edited)
        let runs = try nodes(in: result, xpath: "//*[local-name()='p']/*[local-name()='r']")
        #expect(runs.count == 2)
        let first = try #require(runs.first?.elements(forLocalName: "rPr", uri: wmlURI).first)
        #expect(first.elements(forLocalName: "b", uri: wmlURI).isEmpty)
        let second = try #require(runs.last?.elements(forLocalName: "rPr", uri: wmlURI).first)
        #expect(second.elements(forLocalName: "rStyle", uri: wmlURI).first?.attribute(forName: "w:val")?.stringValue == "InheritedBold")
        #expect(second.elements(forLocalName: "b", uri: wmlURI).first?.attribute(forName: "w:val")?.stringValue == "0")
    }

    @Test("A normal text edit and local formatting can save together in a uniform run")
    func textAndFormat() throws {
        let source = try package(body: "<w:p><w:r><w:t>Alpha bravo</w:t></w:r></w:p>")
        let initial = NSAttributedString(string: "Alpha bravo\n", attributes: [.font: regular])
        let edited = NSMutableAttributedString(string: "Alpha 😎 bravo\n", attributes: [.font: regular])
        let range = (edited.string as NSString).range(of: "bravo")
        edited.addAttribute(.font, value: bold, range: range)
        let result = try save(source, original: initial, edited: edited)
        let runs = try nodes(in: result, xpath: "//*[local-name()='p']/*[local-name()='r']")
        let texts = runs.map { $0.elements(forLocalName: "t", uri: wmlURI).first?.stringValue }
        #expect(texts == ["Alpha 😎 ", "bravo"])
        #expect(runs[0].elements(forLocalName: "t", uri: wmlURI).first?.attribute(forName: "xml:space")?.stringValue == "preserve")
        #expect(runs[0].elements(forLocalName: "rPr", uri: wmlURI).isEmpty)
        #expect(runs[1].elements(forLocalName: "rPr", uri: wmlURI).first?.elements(forLocalName: "b", uri: wmlURI).count == 1)
    }

    @Test("An untouched snapshot is byte-identical; a split of revision or protected link is refused")
    func protectedContent() throws {
        let bodies = [
            "<w:p><w:hyperlink w:anchor=\"protected\"><w:r><w:t>ABC</w:t></w:r></w:hyperlink></w:p>",
            "<w:p><w:r><w:rPr><w:rPrChange w:id=\"3\" w:author=\"QA\"><w:rPr/></w:rPrChange></w:rPr><w:t>ABC</w:t></w:r></w:p>",
            "<w:p><w:r><w:t>A</w:t><w:t>BC</w:t></w:r></w:p>"
        ]
        for body in bodies {
            let source = try package(body: body)
            let initial = NSAttributedString(string: "ABC\n", attributes: [.font: regular])
            let snapshot = OOXMLEditorSnapshot(attributedString: initial)
            #expect(try source.applying(original: snapshot, edited: snapshot) == source.originalData)
            let edited = NSMutableAttributedString(attributedString: initial)
            edited.addAttribute(.font, value: bold, range: NSRange(location: 1, length: 1))
            #expect(throws: OOXMLPackageError.unsafeRunFormatting) {
                try save(source, original: initial, edited: edited)
            }
        }
    }

    @Test("Run with a tab or break is not split, while neighbouring normal text remains editable")
    func retainedSeparators() throws {
        for (marker, editorMarker) in [("<w:tab/>", "\t"), ("<w:br/>", "\u{2028}")] {
            let source = try package(body: "<w:p><w:r><w:t>AB</w:t>\(marker)<w:t>CD</w:t></w:r><w:r><w:t>tail</w:t></w:r></w:p>")
            let value = "AB\(editorMarker)CDtail\n"
            let initial = NSAttributedString(string: value, attributes: [.font: regular])
            let unsafe = NSMutableAttributedString(attributedString: initial)
            unsafe.addAttribute(.font, value: bold, range: NSRange(location: 1, length: 1))
            #expect(throws: OOXMLPackageError.unsafeRunFormatting) {
                try save(source, original: initial, edited: unsafe)
            }
            let safe = NSMutableAttributedString(attributedString: initial)
            safe.addAttribute(.font, value: bold, range: (value as NSString).range(of: "tail"))
            let result = try save(source, original: initial, edited: safe)
            let runs = try nodes(in: result, xpath: "//*[local-name()='p']/*[local-name()='r']")
            #expect(runs.count == 2)
            #expect(runs[0].xmlString.contains(marker))
            #expect(runs[1].elements(forLocalName: "rPr", uri: wmlURI).first?.elements(forLocalName: "b", uri: wmlURI).count == 1)
        }
    }

    @Test("A different WordprocessingML prefix produces correctly namespaced formatting")
    func prefixIndependence() throws {
        let source = try package(body: """
        <x:p xmlns:x="\(wmlURI)"><x:r><x:t>ABC</x:t></x:r></x:p>
        """)
        let initial = NSAttributedString(string: "ABC\n", attributes: [.font: regular])
        let edited = NSMutableAttributedString(attributedString: initial)
        edited.addAttribute(.font, value: bold, range: NSRange(location: 1, length: 1))
        let result = try save(source, original: initial, edited: edited)
        let runs = try nodes(in: result, xpath: "//*[local-name()='p']/*[local-name()='r']")
        #expect(runs.map { $0.elements(forLocalName: "t", uri: wmlURI).first?.stringValue } == ["A", "B", "C"])
        let props = try #require(runs[1].elements(forLocalName: "rPr", uri: wmlURI).first)
        let bold = try #require(props.elements(forLocalName: "b", uri: wmlURI).first)
        #expect(bold.attribute(forLocalName: "val", uri: wmlURI)?.stringValue == "1")
    }

    @Test("Splitting out preserved spaces reopens with the same text")
    func whitespaceOnlyFragments() throws {
        let value = " слово "
        let initial = NSAttributedString(string: value + "\n", attributes: [.font: regular])
        let source = try package(body: """
        <w:p><w:r><w:t xml:space="preserve">\(value)</w:t></w:r></w:p>
        """)
        let edited = NSMutableAttributedString(attributedString: initial)
        edited.addAttribute(.font, value: bold, range: (value as NSString).range(of: "слово"))
        let result = try save(source, original: initial, edited: edited)
        let xml = try #require(result.parts[OOXMLPackage.mainDocumentPath])
        #expect(try OOXMLDocumentXML(data: xml).plainParagraphTexts == [value])
        let imported = try NSAttributedString(
            data: result.originalData,
            options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
            documentAttributes: nil
        )
        let reopened = try result.editorProjection(from: imported).attributedString
        #expect(OOXMLDocumentXML.editorParagraphTexts(reopened.string) == [value])
    }


    @Test("An authored page break keeps its XML attributes and original style while both text slots format")
    func pageBreakInsideRun() throws {
        let left = "До & e\u{301} "
        let right = "😀 после "
        let value = left + "\u{000C}" + right
        let source = try package(body: """
        <x:p xmlns:x="\(wmlURI)" xmlns:other="\(wmlURI)">
          <x:bookmarkStart x:id="7" x:name="near"/>
          <x:r x:rsidR="000A000B"><!--before-rpr--><x:rPr><x:i/><x:sz x:val="24"/></x:rPr><x:t xml:space="preserve">До &amp; e\u{301} </x:t><!--near-break--><x:br other:type="page" x:clear="all" ext:opaque="retained"/><x:t xml:space="preserve">\(right)</x:t></x:r>
          <x:bookmarkEnd x:id="7"/>
        </x:p>
        <w:p><w:r><w:rPr><ext:keep/></w:rPr><w:t>Neighbor</w:t></w:r></w:p>
        """)
        let initial = NSAttributedString(string: value + "\nNeighbor\n", attributes: [.font: regular])
        let snapshot = OOXMLEditorSnapshot(attributedString: initial)
        #expect(try source.applying(original: snapshot, edited: snapshot) == source.originalData)
        for selection in ["До", "после", "e\u{301} \u{000C}😀", value] {
            let range = (value as NSString).range(of: selection)
            #expect(range.location != NSNotFound)
            let edited = NSMutableAttributedString(attributedString: initial)
            edited.addAttribute(.font, value: bold, range: range)
            let result = try save(source, original: initial, edited: edited)
            let xml = try #require(result.parts[OOXMLPackage.mainDocumentPath])
            let paragraphs = try nodes(in: result, xpath: "//*[local-name()='body']/*[local-name()='p']")
            let first = try #require(paragraphs.first)
            let runs = first.elements(forLocalName: "r", uri: wmlURI)
            let breaks = runs.flatMap { $0.elements(forLocalName: "br", uri: wmlURI) }
            let pageBreak = try #require(breaks.first)
            #expect(breaks.count == 1)
            #expect(pageBreak.attribute(forLocalName: "type", uri: wmlURI)?.stringValue == "page")
            #expect(pageBreak.attribute(forLocalName: "clear", uri: wmlURI)?.stringValue == "all")
            #expect(pageBreak.attribute(forLocalName: "opaque", uri: "urn:lawmatic:test:unknown")?.stringValue == "retained")
            #expect(first.xmlString.components(separatedBy: "<!--near-break-->").count == 2)
            #expect(first.xmlString.components(separatedBy: "<!--before-rpr-->").count == 2)
            #expect(runs.first?.children?.first?.kind == .comment)
            let breakRun = try #require(pageBreak.parent as? XMLElement)
            let breakProperties = try #require(breakRun.elements(forLocalName: "rPr", uri: wmlURI).first)
            #expect(breakProperties.elements(forLocalName: "b", uri: wmlURI).isEmpty)
            #expect(breakProperties.elements(forLocalName: "i", uri: wmlURI).count == 1)
            #expect(breakProperties.elements(forLocalName: "sz", uri: wmlURI).first?
                .attribute(forLocalName: "val", uri: wmlURI)?.stringValue == "24")
            #expect(runs.allSatisfy { $0.attribute(forLocalName: "rsidR", uri: wmlURI)?.stringValue == "000A000B" })
            #expect(first.elements(forLocalName: "bookmarkStart", uri: wmlURI).count == 1)
            #expect(first.elements(forLocalName: "bookmarkEnd", uri: wmlURI).count == 1)
            let expected = OOXMLDocumentXML.removingSpecialCharacters(from: selection)
            let styled = runs.filter { run in
                run.elements(forLocalName: "rPr", uri: wmlURI).first?
                    .elements(forLocalName: "b", uri: wmlURI).first?
                    .attribute(forLocalName: "val", uri: wmlURI)?.stringValue == "1"
            }.flatMap { $0.elements(forLocalName: "t", uri: wmlURI) }
            #expect(styled.compactMap(\.stringValue).joined().utf16.elementsEqual(expected.utf16))
            #expect(styled.allSatisfy { $0.attribute(forName: "xml:space")?.stringValue == "preserve" })
            #expect(try OOXMLDocumentXML(data: xml).paragraphTexts.joined(separator: "\n")
                .utf16.elementsEqual((value + "\nNeighbor").utf16))
            #expect(paragraphs.last?.xmlString.contains("<ext:keep") == true)
            #expect(result.parts.filter { $0.key != OOXMLPackage.mainDocumentPath }
                == source.parts.filter { $0.key != OOXMLPackage.mainDocumentPath })
        }
    }

    @Test("A hard break at the end of a text run stays last and keeps inherited bold")
    func pageBreakAtRunEnd() throws {
        let source = try package(body: """
        <w:p><w:r><w:rPr><w:rStyle w:val="InheritedBold"/></w:rPr><w:t>AB</w:t><w:t>CD</w:t><w:br w:type="page"/></w:r></w:p>
        """)
        let initial = NSAttributedString(string: "ABCD\u{000C}\n", attributes: [.font: bold])
        let edited = NSMutableAttributedString(attributedString: initial)
        edited.addAttribute(.font, value: regular, range: NSRange(location: 0, length: 5))
        let result = try save(source, original: initial, edited: edited)
        let runs = try nodes(in: result, xpath: "//*[local-name()='p']/*[local-name()='r']")
        #expect(runs.count == 2)
        let styled = try #require(runs.first)
        #expect(styled.elements(forLocalName: "t", uri: wmlURI).compactMap(\.stringValue) == ["AB", "CD"])
        #expect(styled.elements(forLocalName: "rPr", uri: wmlURI).first?.elements(forLocalName: "b", uri: wmlURI)
            .first?.attribute(forLocalName: "val", uri: wmlURI)?.stringValue == "0")
        let untouched = try #require(runs.last)
        #expect(untouched.elements(forLocalName: "br", uri: wmlURI).count == 1)
        #expect(untouched.elements(forLocalName: "rPr", uri: wmlURI).first?.elements(forLocalName: "b", uri: wmlURI).isEmpty == true)
    }

    @Test("A hard break cannot legalize other protected content or a text change in its run")
    func mixedPageBreakGuards() throws {
        for extra in ["<w:tab/>", "<w:br/>", "<w:br w:type=\"column\"/>", "<w:fldChar w:fldCharType=\"begin\"/>",
                      "<ext:keep ext:id=\"2\"/>", "<w:lastRenderedPageBreak/>", "<w:drawing/>"] {
            let source = try package(body: """
            <w:p><w:r><w:t>AB</w:t>\(extra)<w:br w:type="page"/><w:t>CD</w:t></w:r></w:p>
            """)
            let xml = try #require(source.parts[OOXMLPackage.mainDocumentPath])
            let value = try #require(OOXMLDocumentXML(data: xml).paragraphTexts.first)
            let initial = NSAttributedString(string: value + "\n", attributes: [.font: regular])
            let edited = NSMutableAttributedString(attributedString: initial)
            edited.addAttribute(.font, value: bold, range: (value as NSString).range(of: "CD"))
            #expect(throws: OOXMLPackageError.unsafeRunFormatting) {
                try save(source, original: initial, edited: edited)
            }
        }
        for rPr in ["<w:rPr><w:rPrChange w:id=\"2\" w:author=\"test\"><w:rPr/></w:rPrChange></w:rPr>",
                    "<w:rPr><ext:keep ext:id=\"2\"/></w:rPr>",
                    "<w:rPr><w:b xmlns:w=\"urn:foreign\">opaque</w:b></w:rPr>",
                    "<w:rPr xmlns:w=\"urn:foreign\"/>"] {
            let source = try package(body: """
            <w:p><w:r>\(rPr)<w:t>AB</w:t><w:br w:type="page"/><w:t>CD</w:t></w:r></w:p>
            """)
            let initial = NSAttributedString(string: "AB\u{000C}CD\n", attributes: [.font: regular])
            let edited = NSMutableAttributedString(attributedString: initial)
            edited.addAttribute(.font, value: bold, range: NSRange(location: 3, length: 2))
            #expect(throws: OOXMLPackageError.unsafeRunFormatting) {
                try save(source, original: initial, edited: edited)
            }
        }
        let source = try package(body: """
        <w:p><w:r><w:t>AB</w:t><w:br w:type="page"/><w:t>CD</w:t></w:r></w:p>
        """)
        let initial = NSAttributedString(string: "AB\u{000C}CD\n", attributes: [.font: regular])
        let edited = NSMutableAttributedString(string: "AB-\u{000C}CD\n", attributes: [.font: regular])
        edited.addAttribute(.font, value: bold, range: NSRange(location: 4, length: 2))
        #expect(throws: OOXMLPackageError.unsafeRunFormatting) {
            try save(source, original: initial, edited: edited)
        }
    }

    @Test("Formatting cannot split a grapheme across two text slots of a break run")
    func mixedPageBreakGraphemeBoundary() throws {
        let source = try package(body: """
        <w:p><w:r><w:br w:type="page"/><w:t>e</w:t><w:t>&#x301;😀</w:t></w:r></w:p>
        """)
        let initial = NSAttributedString(string: "\u{000C}e\u{301}😀\n", attributes: [.font: regular])
        for badRange in [NSRange(location: 1, length: 1), NSRange(location: 4, length: 1)] {
            let altered = NSMutableAttributedString(attributedString: initial)
            altered.addAttribute(.font, value: bold, range: badRange)
            #expect(throws: OOXMLPackageError.unsafeRunFormatting) {
                try save(source, original: initial, edited: altered)
            }
        }
        let safe = NSMutableAttributedString(attributedString: initial)
        safe.addAttribute(.font, value: bold, range: NSRange(location: 1, length: 2))
        let result = try save(source, original: initial, edited: safe)
        let xml = try #require(result.parts[OOXMLPackage.mainDocumentPath])
        #expect(try OOXMLDocumentXML(data: xml).paragraphTexts.first?.utf16.elementsEqual("\u{000C}e\u{301}😀".utf16) == true)
    }

    @Test("An alignment-only edit does not write implicit spacing, indentation, or tabs")
    func pureAlignmentCreatesOnlyJc() throws {
        let source = try package(body: "<w:p><w:r><w:t>Picture paragraph</w:t></w:r></w:p>")
        let initial = NSAttributedString(string: "Picture paragraph\n", attributes: [.font: regular, .paragraphStyle: NSParagraphStyle.default])
        for (alignment, xml) in [(NSTextAlignment.center, "center"), (.right, "right"), (.justified, "both")] {
            let edited = NSMutableAttributedString(attributedString: initial)
            let style = NSParagraphStyle.default.mutableCopy() as! NSMutableParagraphStyle
            style.alignment = alignment
            edited.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: edited.length))
            let result = try save(source, original: initial, edited: edited)
            let p = try #require(try nodes(in: result, xpath: "//*[local-name()='pPr']").first)
            #expect(p.children?.compactMap(\.localName) == ["jc"])
            let jc = try #require(p.elements(forLocalName: "jc", uri: wmlURI).first)
            #expect(jc.attribute(forLocalName: "val", uri: wmlURI)?.stringValue == xml)
            #expect(result.parts.filter { $0.key != OOXMLPackage.mainDocumentPath }
                == source.parts.filter { $0.key != OOXMLPackage.mainDocumentPath })
        }
    }

    @Test("Existing and inherited paragraph XML survives alignment, including a nonstandard namespace prefix")
    func pureAlignmentPreservesParagraphProperties() throws {
        let before = """
        <x:pPr><x:pStyle x:val="Inherited"/><x:keepNext/><x:tabs><x:tab x:val="decimal" x:pos="1440"/></x:tabs><x:spacing x:beforeAutospacing="1" x:afterLines="100"/><x:ind x:start="450"/><x:rPr><x:b/></x:rPr></x:pPr>
        """
        for existing in [false, true] {
            let properties = existing ? before.replacingOccurrences(of: "<x:rPr>",
                with: "<x:jc x:val=\"left\"/><x:rPr>") : before
            let source = try package(body: """
            <x:p xmlns:x="\(wmlURI)">\(properties)<x:r><x:t>Alpha</x:t></x:r></x:p>
            """)
            let initial = NSAttributedString(string: "Alpha\n", attributes: [.font: regular, .paragraphStyle: NSParagraphStyle.default])
            let edited = NSMutableAttributedString(attributedString: initial)
            let style = NSParagraphStyle.default.mutableCopy() as! NSMutableParagraphStyle
            style.alignment = .right
            edited.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: edited.length))
            let result = try save(source, original: initial, edited: edited)
            let p = try #require(try nodes(in: result, xpath: "//*[local-name()='pPr']").first)
            let jc = try #require(p.elements(forLocalName: "jc", uri: wmlURI).first)
            #expect(jc.attribute(forLocalName: "val", uri: wmlURI)?.stringValue == "right")
            #expect(p.children?.compactMap(\.localName) == ["pStyle", "keepNext", "tabs", "spacing", "ind", "jc", "rPr"])
            let originalProperties = try #require(try nodes(in: source, xpath: "//*[local-name()='pPr']").first)
            func preserved(_ element: XMLElement) -> [String] {
                (element.children ?? []).filter { $0.localName != "jc" }.map(\.xmlString)
            }
            #expect(preserved(p) == preserved(originalProperties))
        }
    }

    private func save(
        _ source: OOXMLPackage, original: NSAttributedString, edited: NSAttributedString
    ) throws -> OOXMLPackage {
        try OOXMLPackage(data: source.applying(
            original: OOXMLEditorSnapshot(attributedString: original),
            edited: OOXMLEditorSnapshot(attributedString: edited)
        ))
    }

    private func nodes(in package: OOXMLPackage, xpath: String) throws -> [XMLElement] {
        let xml = try #require(package.parts[OOXMLPackage.mainDocumentPath])
        return try XMLDocument(data: xml, options: [.nodePreserveAll])
            .nodes(forXPath: xpath).compactMap { $0 as? XMLElement }
    }

    private let wmlURI = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"

    private func package(body: String) throws -> OOXMLPackage {
        let xml = """
        <w:document xmlns:w="\(wmlURI)" xmlns:ext="urn:lawmatic:test:unknown">
        <w:body>\(body)<w:sectPr/></w:body></w:document>
        """
        let parts = [
            "[Content_Types].xml": Data("""
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
              <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
              <Default Extension="xml" ContentType="application/xml"/>
              <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
            </Types>
            """.utf8),
            "_rels/.rels": Data("""
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
              <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
            </Relationships>
            """.utf8),
            "word/document.xml": Data(xml.utf8),
            "customXml/test.xml": Data("<opaque>Сохранить без изменений</opaque>".utf8)
        ]
        return try OOXMLPackage(data: OOXMLPackage.createArchive(parts: parts))
    }
}
#endif
