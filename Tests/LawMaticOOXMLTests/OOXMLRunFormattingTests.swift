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
