#if os(macOS)
import AppKit
import Foundation
import Testing
import ZIPFoundation
@testable import LawMaticOOXML

@Suite("Lossless DOCX round trip")
struct OOXMLPackageTests {
    @Test("An untouched document returns its original bytes")
    func untouchedDocumentIsByteIdentical() throws {
        let source = try fixtureDOCX(textRuns: ["Hello", " world"])
        let package = try OOXMLPackage(data: source)
        let attributed = NSAttributedString(string: "Hello world\n")
        let snapshot = OOXMLEditorSnapshot(attributedString: attributed)

        let result = try package.applying(original: snapshot, edited: snapshot)

        #expect(result == source)
    }

    @Test("Text changes retain unrelated package parts")
    func textEditPreservesUnrelatedParts() throws {
        let source = try fixtureDOCX(
            textRuns: ["Hello", " world"],
            runProperties: "<w:rPr><w:rStyle w:val=\"LegalBody\"/></w:rPr>"
        )
        let package = try OOXMLPackage(data: source)
        let original = OOXMLEditorSnapshot(attributedString: NSAttributedString(string: "Hello world\n"))
        let edited = OOXMLEditorSnapshot(attributedString: NSAttributedString(string: "Hello legal world\n"))

        let result = try package.applying(original: original, edited: edited)
        let updated = try OOXMLPackage(data: result)

        #expect(updated.parts["customXml/item1.xml"] == Data("<private>mapping</private>".utf8))
        let documentXML = try #require(updated.parts[OOXMLPackage.mainDocumentPath])
        let xml = String(decoding: documentXML, as: UTF8.self)
        #expect(xml.contains("legal"))
        #expect(xml.contains("LegalBody"))
    }

    @Test("A real formatting edit is written to run properties")
    func formattingEditUpdatesRunProperties() throws {
        let source = try fixtureDOCX(textRuns: ["Hello"])
        let package = try OOXMLPackage(data: source)
        let originalValue = NSAttributedString(string: "Hello\n")
        let editedValue = NSMutableAttributedString(attributedString: originalValue)
        editedValue.addAttribute(.font, value: NSFont.boldSystemFont(ofSize: 13), range: NSRange(location: 0, length: 5))

        let result = try package.applying(
            original: OOXMLEditorSnapshot(attributedString: originalValue),
            edited: OOXMLEditorSnapshot(attributedString: editedValue)
        )
        let updated = try OOXMLPackage(data: result)
        let documentXML = try #require(updated.parts[OOXMLPackage.mainDocumentPath])

        #expect(String(decoding: documentXML, as: UTF8.self).contains("<w:b"))
    }

    @Test("Complex elements are reported but retained")
    func compatibilityReport() throws {
        let source = try fixtureDOCX(textRuns: ["Hello"], extraBody: "<m:oMath><m:r/></m:oMath>")
        let package = try OOXMLPackage(data: source)

        let report = package.compatibilityReport(editorText: "Hello\n")

        #expect(report.mode == .lossless)
        #expect(report.issues.contains { $0.id == "math" })
    }

    @Test("Enter splits a paragraph and retains paragraph properties")
    func splitParagraph() throws {
        let source = try fixtureDOCXParagraphs(
            ["AlphaBeta"],
            paragraphProperties: "<w:pPr><w:pStyle w:val=\"LegalBody\"/></w:pPr>"
        )
        let package = try OOXMLPackage(data: source)
        let original = OOXMLEditorSnapshot(attributedString: NSAttributedString(string: "AlphaBeta\n"))
        let edited = OOXMLEditorSnapshot(attributedString: NSAttributedString(string: "Alpha\nBeta\n"))

        let result = try package.applying(original: original, edited: edited)
        let updated = try OOXMLPackage(data: result)
        let xml = String(decoding: try #require(updated.parts[OOXMLPackage.mainDocumentPath]), as: UTF8.self)

        #expect(updated.compatibilityReport(editorText: "Alpha\nBeta\n").mode == .lossless)
        #expect(xml.components(separatedBy: "LegalBody").count - 1 == 2)
        #expect(updated.parts["customXml/item1.xml"] == Data("<private>mapping</private>".utf8))
    }

    @Test("Enter inserts an empty paragraph between existing paragraphs")
    func insertEmptyParagraph() throws {
        let source = try fixtureDOCXParagraphs(["First", "Second"])
        let package = try OOXMLPackage(data: source)
        let original = OOXMLEditorSnapshot(attributedString: NSAttributedString(string: "First\nSecond\n"))
        let edited = OOXMLEditorSnapshot(attributedString: NSAttributedString(string: "First\n\nSecond\n"))

        let result = try package.applying(original: original, edited: edited)
        let updated = try OOXMLPackage(data: result)

        #expect(updated.compatibilityReport(editorText: "First\n\nSecond\n").mode == .lossless)
    }

    @Test("Backspace merges adjacent simple paragraphs")
    func mergeParagraphs() throws {
        let source = try fixtureDOCXParagraphs(["First", "Second"])
        let package = try OOXMLPackage(data: source)
        let original = OOXMLEditorSnapshot(attributedString: NSAttributedString(string: "First\nSecond\n"))
        let edited = OOXMLEditorSnapshot(attributedString: NSAttributedString(string: "FirstSecond\n"))

        let result = try package.applying(original: original, edited: edited)
        let updated = try OOXMLPackage(data: result)

        #expect(updated.compatibilityReport(editorText: "FirstSecond\n").mode == .lossless)
    }

    @Test("A paragraph with a formula is not structurally rebuilt")
    func complexParagraphSplitIsBlocked() throws {
        let source = try fixtureDOCXParagraphs(["Formula"], extraInFirst: "<m:oMath><m:r/></m:oMath>")
        let package = try OOXMLPackage(data: source)
        let original = OOXMLEditorSnapshot(attributedString: NSAttributedString(string: "Formula\n"))
        let edited = OOXMLEditorSnapshot(attributedString: NSAttributedString(string: "For\nmula\n"))

        do {
            _ = try package.applying(original: original, edited: edited)
            Issue.record("A complex paragraph was rebuilt instead of being protected")
        } catch let error as OOXMLPackageError {
            #expect(error == .unsafeStructuralParagraphEdit)
        }
    }

    @Test("Word tabs and manual line breaks are projected exactly")
    func specialCharactersAreProjected() throws {
        let source = try fixtureDOCX(
            textRuns: ["A"],
            extraBody: "<w:r><w:tab/><w:t>B</w:t><w:br/><w:t>C</w:t><w:cr/><w:t>D</w:t></w:r>"
        )
        let imported = try NSAttributedString(
            data: source,
            options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
            documentAttributes: nil
        )
        let package = try OOXMLPackage(data: source)

        // AppKit currently omits w:cr; the OOXML projection restores it.
        #expect(imported.string == "A\tB\u{2028}CD\n")
        let projection = try package.editorProjection(from: imported)
        #expect(projection.attributedString.string == "A\tB\u{2028}C\u{2028}D\n")
        #expect(
            package.compatibilityReport(editorText: projection.attributedString.string).mode
                == .lossless
        )
    }

    @Test("Text edited after a tab stays after the OOXML tab element")
    func editAfterTabPreservesBoundary() throws {
        let source = try fixtureDOCX(
            textRuns: ["A"],
            extraBody: "<w:r><w:tab/><w:t>B</w:t></w:r>"
        )
        let package = try OOXMLPackage(data: source)
        let original = OOXMLEditorSnapshot(
            attributedString: NSAttributedString(string: "A\tB\n")
        )
        let edited = OOXMLEditorSnapshot(
            attributedString: NSAttributedString(string: "A\tXB\n")
        )

        let result = try package.applying(original: original, edited: edited)
        let updated = try OOXMLPackage(data: result)
        let xml = String(
            decoding: try #require(updated.parts[OOXMLPackage.mainDocumentPath]),
            as: UTF8.self
        )

        #expect(xml.range(of: "<w:tab")!.lowerBound < xml.range(of: "XB")!.lowerBound)
        #expect(!xml.contains("AX<w:tab"))
        #expect(updated.compatibilityReport(editorText: "A\tXB\n").mode == .lossless)
    }

    @Test("Text can be inserted before a leading OOXML tab")
    func editBeforeLeadingTabCreatesTextSlot() throws {
        let source = try fixtureDOCX(
            textRuns: [],
            extraBody: "<w:r><w:tab/><w:t>Body</w:t></w:r>"
        )
        let package = try OOXMLPackage(data: source)
        let original = OOXMLEditorSnapshot(
            attributedString: NSAttributedString(string: "\tBody\n")
        )
        let edited = OOXMLEditorSnapshot(
            attributedString: NSAttributedString(string: "Lead\tBody\n")
        )

        let result = try package.applying(original: original, edited: edited)
        let updated = try OOXMLPackage(data: result)
        let xml = String(
            decoding: try #require(updated.parts[OOXMLPackage.mainDocumentPath]),
            as: UTF8.self
        )

        #expect(xml.range(of: "Lead")!.lowerBound < xml.range(of: "<w:tab")!.lowerBound)
        #expect(updated.compatibilityReport(editorText: "Lead\tBody\n").mode == .lossless)
    }

    @Test("An existing carriage return element survives ordinary text edits")
    func carriageReturnIsPreserved() throws {
        let source = try fixtureDOCX(
            textRuns: ["Before"],
            extraBody: "<w:r><w:cr/><w:t>After</w:t></w:r>"
        )
        let package = try OOXMLPackage(data: source)
        let original = OOXMLEditorSnapshot(
            attributedString: NSAttributedString(string: "Before\u{2028}After\n")
        )
        let edited = OOXMLEditorSnapshot(
            attributedString: NSAttributedString(string: "Before\u{2028}Updated after\n")
        )

        let result = try package.applying(original: original, edited: edited)
        let updated = try OOXMLPackage(data: result)
        let xml = String(
            decoding: try #require(updated.parts[OOXMLPackage.mainDocumentPath]),
            as: UTF8.self
        )

        #expect(xml.contains("<w:cr"))
        #expect(xml.contains("Updated after"))
        #expect(updated.compatibilityReport(editorText: "Before\u{2028}Updated after\n").mode == .lossless)
    }

    @Test("Inserted and deleted editor separators become real OOXML elements")
    func insertAndDeleteSpecialCharacters() throws {
        let source = try fixtureDOCX(textRuns: ["Hello"])
        let package = try OOXMLPackage(data: source)
        let original = OOXMLEditorSnapshot(
            attributedString: NSAttributedString(string: "Hello\n")
        )
        let withSeparators = OOXMLEditorSnapshot(
            attributedString: NSAttributedString(string: "He\tllo\u{2028}Next\n")
        )

        let insertedData = try package.applying(original: original, edited: withSeparators)
        let inserted = try OOXMLPackage(data: insertedData)
        let insertedXML = String(
            decoding: try #require(inserted.parts[OOXMLPackage.mainDocumentPath]),
            as: UTF8.self
        )
        #expect(insertedXML.contains("<w:tab"))
        #expect(insertedXML.contains("<w:br"))
        #expect(inserted.compatibilityReport(editorText: "He\tllo\u{2028}Next\n").mode == .lossless)

        let deleted = OOXMLEditorSnapshot(
            attributedString: NSAttributedString(string: "HelloNext\n")
        )
        let deletedData = try inserted.applying(original: withSeparators, edited: deleted)
        let finalPackage = try OOXMLPackage(data: deletedData)
        let finalXML = String(
            decoding: try #require(finalPackage.parts[OOXMLPackage.mainDocumentPath]),
            as: UTF8.self
        )
        #expect(!finalXML.contains("<w:tab"))
        #expect(!finalXML.contains("<w:br"))
        #expect(finalPackage.compatibilityReport(editorText: "HelloNext\n").mode == .lossless)
    }

    @Test("Drawing relationships, media, size and position are projected")
    func imageCatalogAndProjection() throws {
        let source = try fixtureDOCXWithImages()
        let package = try OOXMLPackage(data: source)

        let projection = try package.editorProjection(
            from: NSAttributedString(string: "BeforeAfter\n")
        )

        #expect(projection.images.count == 2)
        let floating = try #require(projection.images.first { $0.placement == .floating })
        #expect(floating.mediaPath == "word/media/image1.png")
        #expect(abs(floating.widthPoints - 200) < 0.01)
        #expect(abs(floating.heightPoints - 100) < 0.01)
        #expect(floating.horizontalPosition?.relativeFrom == "page")
        #expect(floating.horizontalPosition?.offsetPoints == 100)
        #expect(floating.wrapMode == .square)
        #expect(floating.imageData != nil)
        #expect(projection.attributedString.string == "Before\u{FFFC}After\n")
        #expect(
            projection.attributedString.attribute(
                .ooxmlDrawingID,
                at: 6,
                effectiveRange: nil
            ) as? String == floating.id
        )

        let header = try #require(projection.images.first { $0.placement == .headerInline })
        #expect(header.editorUTF16Location == nil)
        #expect(header.paragraphIndex == 1)
        #expect(header.mediaPath == "word/media/image2.png")
    }

    @Test("Text edits around a drawing preserve DrawingML and media")
    func textEditAroundImage() throws {
        let source = try fixtureDOCXWithImages()
        let package = try OOXMLPackage(data: source)
        let projection = try package.editorProjection(from: NSAttributedString(string: "BeforeAfter\n"))
        let edited = NSMutableAttributedString(attributedString: projection.attributedString)
        edited.insert(NSAttributedString(string: "X"), at: 0)

        let result = try package.applying(
            original: OOXMLEditorSnapshot(attributedString: projection.attributedString),
            edited: OOXMLEditorSnapshot(attributedString: edited)
        )
        let updated = try OOXMLPackage(data: result)
        let xml = String(decoding: try #require(updated.parts[OOXMLPackage.mainDocumentPath]), as: UTF8.self)

        #expect(xml.contains("<w:drawing"))
        #expect(xml.contains("XBefore"))
        #expect(!xml.contains("\u{FFFC}"))
        #expect(updated.parts["word/media/image1.png"] != nil)
        #expect(updated.parts["word/header1.xml"] == package.parts["word/header1.xml"])
    }

    @Test("An inline image inherits right alignment from its Word paragraph")
    func rightAlignedInlineImage() throws {
        let source = try fixtureDOCXWithImages(includeRightAlignedInline: true)
        let imported = try NSAttributedString(
            data: source,
            options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
            documentAttributes: nil
        )
        let package = try OOXMLPackage(data: source)
        let projection = try package.editorProjection(from: imported)
        let image = try #require(projection.images.first { $0.name == "Right aligned image" })
        let location = try #require(image.editorUTF16Location)
        let paragraphStyle = projection.attributedString.attribute(
            .paragraphStyle,
            at: location,
            effectiveRange: nil
        ) as? NSParagraphStyle

        #expect(paragraphStyle?.alignment == .right)

        let storage = NSTextStorage(attributedString: projection.attributedString)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 500, height: 500))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(container)
        layoutManager.ensureLayout(for: container)
        let glyph = layoutManager.glyphIndexForCharacter(at: location)
        let frame = layoutManager.boundingRect(
            forGlyphRange: NSRange(location: glyph, length: 1),
            in: container
        )
        #expect(frame.minX > 290)
    }

    @Test("Section page size, margins, columns and document grid are read from OOXML")
    func sectionPageLayout() throws {
        let source = try fixtureDOCXWithLayoutAndStyles()
        let layout = try OOXMLPackage(data: source).pageLayout()

        #expect(abs(layout.widthPoints - 792) < 0.001)
        #expect(abs(layout.heightPoints - 612) < 0.001)
        #expect(abs(layout.marginLeftPoints - 72) < 0.001)
        #expect(abs(layout.marginRightPoints - 36) < 0.001)
        #expect(abs(layout.marginTopPoints - 54) < 0.001)
        #expect(abs(layout.marginBottomPoints - 45) < 0.001)
        #expect(layout.orientation == .landscape)
        #expect(layout.columnCount == 2)
        #expect(abs(layout.columnSpacingPoints - 18) < 0.001)
        #expect(layout.documentGridLinePitchPoints == 18)
    }

    @Test("Paragraph defaults, based-on styles and direct properties form one TextKit style")
    func paragraphStyleCascade() throws {
        let source = try fixtureDOCXWithLayoutAndStyles()
        let package = try OOXMLPackage(data: source)
        let projection = try package.editorProjection(
            from: NSAttributedString(string: "Styled paragraph\n")
        )
        let style = try #require(
            projection.attributedString.attribute(
                .paragraphStyle,
                at: 0,
                effectiveRange: nil
            ) as? NSParagraphStyle
        )

        #expect(style.alignment == .justified)
        #expect(abs(style.headIndent - 36) < 0.001)
        #expect(abs(style.firstLineHeadIndent - 64.35) < 0.001)
        #expect(abs(style.paragraphSpacingBefore - 6) < 0.001)
        #expect(abs(style.paragraphSpacing - 8) < 0.001)
        #expect(abs(style.lineHeightMultiple - (259.0 / 240.0)) < 0.001)
        #expect(abs(style.defaultTabInterval - 36) < 0.001)
        #expect(style.tabStops.map(\.location) == [72, 216])
        #expect(
            projection.attributedString.attribute(
                .ooxmlKeepNext,
                at: 0,
                effectiveRange: nil
            ) as? Bool == true
        )
        #expect(
            projection.attributedString.attribute(
                .ooxmlPageBreakBefore,
                at: 0,
                effectiveRange: nil
            ) as? Bool == true
        )
    }

    @Test("Splitting a paragraph serializes line height and custom tab stops")
    func splitParagraphPreservesAdvancedLayout() throws {
        let source = try fixtureDOCXParagraphs(
            ["AlphaBeta"],
            paragraphProperties: "<w:pPr><w:spacing w:before=\"120\" w:after=\"160\" w:line=\"360\" w:lineRule=\"auto\"/><w:tabs><w:tab w:val=\"right\" w:pos=\"2880\"/></w:tabs></w:pPr>"
        )
        let package = try OOXMLPackage(data: source)
        let projection = try package.editorProjection(
            from: NSAttributedString(string: "AlphaBeta\n")
        )
        let editedValue = NSMutableAttributedString(attributedString: projection.attributedString)
        editedValue.insert(NSAttributedString(string: "\n"), at: 5)

        let result = try package.applying(
            original: OOXMLEditorSnapshot(attributedString: projection.attributedString),
            edited: OOXMLEditorSnapshot(attributedString: editedValue)
        )
        let updated = try OOXMLPackage(data: result)
        let xml = String(
            decoding: try #require(updated.parts[OOXMLPackage.mainDocumentPath]),
            as: UTF8.self
        )
        let xmlDocument = try XMLDocument(xmlString: xml)
        #expect(try xmlDocument.nodes(forXPath: "//*[local-name()='spacing' and @*[local-name()='line']='360']").count == 2)
        #expect(try xmlDocument.nodes(forXPath: "//*[local-name()='tab' and @*[local-name()='pos']='2880']").count == 2)
        #expect(updated.compatibilityReport(editorText: "Alpha\nBeta\n").mode == .lossless)
    }

    @Test("Implicit spacing and paragraph keep flags inherit the declared default style without rewriting DOCX")
    func implicitParagraphSpacingCascade() throws {
        let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let xml = """
        <w:document xmlns:w="\(w)"><w:body>
        <w:p><w:r><w:t>Implicit</w:t></w:r></w:p>
        <w:p><w:pPr><w:keepNext w:val="0"/><w:keepLines w:val="0"/><w:spacing w:after="0"/></w:pPr><w:r><w:t>ZeroAfter</w:t></w:r></w:p>
        <w:p><w:pPr><w:spacing w:before="0" w:line="360" w:lineRule="auto"/></w:pPr><w:r><w:t>DirectLine</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="BodyDefault"/></w:pPr><w:r><w:t>NamedDefault</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="Separate"/></w:pPr><w:r><w:t>SeparateStyle</w:t></w:r></w:p>
        <w:sectPr/></w:body></w:document>
        """
        let styles = """
        <w:styles xmlns:w="\(w)">
          <w:docDefaults><w:pPrDefault><w:pPr><w:spacing w:before="40" w:after="40" w:line="260" w:lineRule="exact"/></w:pPr></w:pPrDefault></w:docDefaults>
          <w:style w:type="paragraph" w:styleId="Base"><w:pPr><w:spacing w:before="120" w:line="320" w:lineRule="exact"/></w:pPr></w:style>
          <w:style w:type="paragraph" w:default="1" w:styleId="BodyDefault"><w:basedOn w:val="Base"/>
            <w:pPr><w:keepNext/><w:keepLines/><w:spacing w:after="200"/><w:jc w:val="right"/></w:pPr></w:style>
          <w:style w:type="paragraph" w:styleId="Separate"/>
        </w:styles>
        """
        let value = "Implicit\nZeroAfter\nDirectLine\nNamedDefault\nSeparateStyle\n"
        let base = NSMutableParagraphStyle()
        base.alignment = .left
        let input = NSAttributedString(string: value, attributes: [.paragraphStyle: base])
        let package = try OOXMLPackage(data: OOXMLPackage.createArchive(parts: [
            "word/document.xml": Data(xml.utf8), "word/styles.xml": Data(styles.utf8)
        ]))
        let projected = try package.editorProjection(from: input).attributedString
        let starts = ["Implicit", "ZeroAfter", "DirectLine", "NamedDefault", "SeparateStyle"].map {
            (value as NSString).range(of: $0).location
        }
        let formats = try starts.map {
            try #require(projected.attribute(.paragraphStyle, at: $0, effectiveRange: nil) as? NSParagraphStyle)
        }
        #expect(formats.map(\.paragraphSpacingBefore) == [6, 6, 0, 6, 2])
        #expect(formats.map(\.paragraphSpacing) == [10, 0, 10, 10, 2])
        #expect(formats.map(\.minimumLineHeight) == [16, 16, 0, 16, 13])
        #expect(formats.map(\.maximumLineHeight) == [16, 16, 0, 16, 13])
        #expect(formats[2].lineHeightMultiple == 1.5)
        #expect(formats[0].alignment == .left)
        #expect(starts.map {
            projected.attribute(.ooxmlKeepNext, at: $0, effectiveRange: nil) as? Bool
        } == [true, false, true, true, nil])
        #expect(starts.map {
            projected.attribute(.ooxmlKeepLines, at: $0, effectiveRange: nil) as? Bool
        } == [true, false, true, true, nil])

        let original = OOXMLEditorSnapshot(attributedString: projected)
        #expect(try package.applying(original: original, edited: original) == package.originalData)
        let edited = NSMutableAttributedString(attributedString: projected)
        edited.replaceCharacters(in: NSRange(location: starts[0], length: 1), with: "i")
        let updated = try OOXMLPackage(data: package.applying(
            original: original, edited: OOXMLEditorSnapshot(attributedString: edited)
        ))
        #expect(updated.parts["word/styles.xml"] == package.parts["word/styles.xml"])
        let body = try XMLDocument(data: try #require(updated.parts["word/document.xml"]))
        #expect(try body.nodes(forXPath: "//*[local-name()='body']/*[local-name()='p'][1]/*[local-name()='pPr']").count == 0)
    }

    @Test("Widow control follows the default paragraph style only without an explicit pStyle")
    func widowControlDefaultParagraphStyleCascade() throws {
        let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let xml = """
        <w:document xmlns:w="\(w)"><w:body>
        <w:p><w:r><w:t>Implicit</w:t></w:r></w:p>
        <w:p><w:pPr><w:widowControl/></w:pPr><w:r><w:t>Direct</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="ExplicitBasedOn"/></w:pPr><w:r><w:t>BasedOn</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="ExplicitPlain"/></w:pPr><w:r><w:t>DocDefault</w:t></w:r></w:p>
        <w:sectPr/></w:body></w:document>
        """
        let styles = """
        <w:styles xmlns:w="\(w)">
          <w:docDefaults><w:pPrDefault><w:pPr><w:widowControl/></w:pPr></w:pPrDefault></w:docDefaults>
          <w:style w:type="paragraph" w:default="true" w:styleId="FirstDefault">
            <w:pPr><w:widowControl/></w:pPr>
          </w:style>
          <w:style w:type="paragraph" w:styleId="WidowOff">
            <w:pPr><w:widowControl w:val="off"/></w:pPr>
          </w:style>
          <w:style w:type="paragraph" w:default="1" w:styleId="LastDefault">
            <w:basedOn w:val="WidowOff"/><w:pPr><w:keepNext/><w:jc w:val="right"/></w:pPr>
          </w:style>
          <w:style w:type="paragraph" w:default="false" w:styleId="ExplicitBasedOn">
            <w:basedOn w:val="WidowOff"/>
          </w:style>
          <w:style w:type="paragraph" w:default="0" w:styleId="ExplicitPlain"/>
          <w:style w:type="character" w:default="1" w:styleId="CharacterDefault"/>
        </w:styles>
        """
        let source = try OOXMLPackage(data: OOXMLPackage.createArchive(parts: [
            "word/document.xml": Data(xml.utf8), "word/styles.xml": Data(styles.utf8)
        ]))
        let left = NSMutableParagraphStyle()
        left.alignment = .left
        let base = NSAttributedString(
            string: "Implicit\nDirect\nBasedOn\nDocDefault\n", attributes: [.paragraphStyle: left]
        )
        let projected = try source.editorProjection(from: base).attributedString
        let text = projected.string as NSString
        let starts = ["Implicit", "Direct", "BasedOn", "DocDefault"].map { text.range(of: $0).location }
        #expect(starts.map {
            projected.attribute(.ooxmlWidowControl, at: $0, effectiveRange: nil) as? Bool
        } == [false, true, false, true])
        // The narrow implicit overlay must not change unrelated formatting.
        #expect((projected.attribute(.paragraphStyle, at: starts[0], effectiveRange: nil) as? NSParagraphStyle)?.alignment == .left)
        #expect(starts.map {
            projected.attribute(.ooxmlKeepNext, at: $0, effectiveRange: nil) as? Bool
        } == [true, true, nil, nil])

        let original = OOXMLEditorSnapshot(attributedString: projected)
        #expect(try source.applying(original: original, edited: original) == source.originalData)
        let edited = NSMutableAttributedString(attributedString: projected)
        edited.replaceCharacters(in: NSRange(location: starts[0], length: 1), with: "i")
        let updated = try OOXMLPackage(data: source.applying(
            original: original, edited: OOXMLEditorSnapshot(attributedString: edited)
        ))
        #expect(updated.parts["word/styles.xml"] == source.parts["word/styles.xml"])
        let saved = try #require(updated.parts[OOXMLPackage.mainDocumentPath])
        let savedXML = try XMLDocument(data: saved, options: [.nodePreserveAll])
        #expect(try savedXML.nodes(forXPath: "//*[local-name()='p']/*[local-name()='pPr']/*[local-name()='widowControl']").count == 1)
        #expect(try savedXML.nodes(forXPath: "//*[local-name()='p']/*[local-name()='pPr']/*[local-name()='keepNext']").isEmpty)
    }

    @Test("Custom tabs cascade by exact twip position while clear and automatic spacing stay distinct")
    func inheritedCustomTabsCascade() throws {
        let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let body = """
        <w:document xmlns:w="\(w)"><w:body>
        <w:p><w:pPr><w:pStyle w:val="Child"/></w:pPr><w:r><w:t>Child</w:t><w:tab/><w:t>A</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="Grandchild"/></w:pPr><w:r><w:t>Grandchild</w:t><w:tab/><w:t>B</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="Grandchild"/><w:tabs>
          <w:tab w:val="clear" w:pos="1440"/><w:tab w:val="clear" w:pos="2880"/>
          <w:tab w:val="clear" w:pos="2881"/><w:tab w:val="clear" w:pos="4320"/>
        </w:tabs></w:pPr><w:r><w:t>Cleared</w:t><w:tab/><w:t>C</w:t></w:r></w:p>
        <w:p><w:r><w:t>Implicit</w:t><w:tab/><w:t>D</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="Separate"/></w:pPr><w:r><w:t>Separate</w:t><w:tab/><w:t>E</w:t></w:r></w:p>
        <w:sectPr/></w:body></w:document>
        """
        let styles = """
        <w:styles xmlns:w="\(w)">
          <w:docDefaults><w:pPrDefault><w:pPr><w:tabs>
            <w:tab w:val="left" w:pos="1200"/><w:tab w:val="right" w:pos="4320"/>
          </w:tabs></w:pPr></w:pPrDefault></w:docDefaults>
          <w:style w:type="paragraph" w:styleId="Base"><w:pPr><w:tabs>
            <w:tab w:val="left" w:pos="1440"/><w:tab w:val="center" w:pos="2880"/>
          </w:tabs></w:pPr></w:style>
          <w:style w:type="paragraph" w:styleId="Child"><w:basedOn w:val="Base"/><w:pPr><w:tabs>
            <w:tab w:val="clear" w:pos="1200"/><w:tab w:val="right" w:pos="2880"/>
            <w:tab w:val="left" w:pos="2881"/><w:tab w:val="clear" w:pos="4320"/>
          </w:tabs></w:pPr></w:style>
          <w:style w:type="paragraph" w:styleId="Grandchild"><w:basedOn w:val="Child"/><w:pPr><w:tabs>
            <w:tab w:val="center" w:pos="4320"/>
          </w:tabs></w:pPr></w:style>
          <w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:basedOn w:val="Child"/></w:style>
          <w:style w:type="paragraph" w:styleId="Separate"/>
        </w:styles>
        """
        let settings = "<w:settings xmlns:w=\"\(w)\"><w:defaultTabStop w:val=\"360\"/></w:settings>"
        let main = OOXMLPackage.mainDocumentPath
        let package = try OOXMLPackage(data: OOXMLPackage.createArchive(parts: [
            main: Data(body.utf8), "word/styles.xml": Data(styles.utf8), "word/settings.xml": Data(settings.utf8)
        ]))
        let plain = "Child\tA\nGrandchild\tB\nCleared\tC\nImplicit\tD\nSeparate\tE\n"
        let projected = try package.editorProjection(from: NSAttributedString(string: plain)).attributedString
        let formats = try ["Child", "Grandchild", "Cleared", "Implicit", "Separate"].map { marker in
            let at = (plain as NSString).range(of: marker).location
            return try #require(projected.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle)
        }
        let positions = formats.map { $0.tabStops.map { Int(($0.location * 20).rounded()) } }
        let alignments = formats.map { $0.tabStops.map(\.alignment) }
        #expect(positions == [[1440, 2880, 2881], [1440, 2880, 2881, 4320], [], [1440, 2880, 2881], [1200, 4320]])
        #expect(alignments == [[.left, .right, .left], [.left, .right, .left, .center], [],
                               [.left, .right, .left], [.left, .right]])
        #expect(formats.allSatisfy { $0.defaultTabInterval == 18 })
        let sources = try package.paragraphTabSources(at: 0...4)
        #expect(sources.map { $0.effective.keys.sorted().map(Int.init) } == positions)
        #expect(sources[0].inherited[1200]?.isClear == true && sources[0].direct.isEmpty)
        #expect(sources[2].direct[4320]?.isClear == true && sources[2].inherited[4320]?.alignment == "center")
        #expect(sources[3].effective == sources[0].effective && sources[4].effective != sources[0].effective)
        #expect(try package.paragraphTabSources(at: 5...5).isEmpty)
        let before = OOXMLEditorSnapshot(attributedString: projected)
        #expect(before.text == plain)
        #expect(try package.applying(original: before, edited: before) == package.originalData)
        let edited = NSMutableAttributedString(attributedString: projected)
        edited.replaceCharacters(in: NSRange(location: 0, length: 1), with: "c")
        let current = try OOXMLPackage(data: package.applying(original: before,
            edited: OOXMLEditorSnapshot(attributedString: edited)))
        let tabs = "//*[local-name()='pPr']/*[local-name()='tabs']"
        let oldBody = try XMLDocument(data: try #require(package.parts[main]))
        let newBody = try XMLDocument(data: try #require(current.parts[main]))
        #expect(try oldBody.nodes(forXPath: tabs).map(\.xmlString) == newBody.nodes(forXPath: tabs).map(\.xmlString))
        #expect(current.parts["word/styles.xml"] == package.parts["word/styles.xml"])
        #expect(current.parts["word/settings.xml"] == package.parts["word/settings.xml"])
    }

    @Test("Decimal positions stay exact and distinguishable from right stops without editing the package")
    func decimalBodyTabPositions() throws {
        let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let body = """
        <w:document xmlns:w="\(w)"><w:body>
        <w:p><w:pPr><w:tabs><w:tab w:val="decimal" w:pos="3599"/></w:tabs></w:pPr><w:r><w:tab/><w:t>12 ₽</w:t></w:r></w:p>
        <w:p><w:pPr><w:tabs><w:tab w:val="right" w:pos="3599"/></w:tabs></w:pPr><w:r><w:tab/><w:t>34 ₽</w:t></w:r></w:p>
        <w:p><w:pPr><w:tabs><w:tab w:val="decimal" w:pos="3599" w:leader="dot"/></w:tabs></w:pPr><w:r><w:tab/><w:t>56 ₽</w:t></w:r></w:p>
        <w:sectPr/></w:body></w:document>
        """
        let data = try OOXMLPackage.createArchive(parts: [OOXMLPackage.mainDocumentPath: Data(body.utf8)])
        let package = try OOXMLPackage(data:data)
        let plain = "\t12 ₽\n\t34 ₽\n\t56 ₽\n"
        let projection = try package.editorProjection(from:NSAttributedString(string:plain)).attributedString
        let ns = projection.string as NSString
        let exact = projection.attribute(.ooxmlDecimalTabStops, at:ns.range(of:"12").location, effectiveRange:nil) as? [Int]
        #expect(exact == [3599])
        #expect(projection.attribute(.ooxmlDecimalTabStops,at:ns.range(of:"34").location,effectiveRange:nil) == nil)
        let dotted = ns.range(of:"56").location
        #expect(projection.attribute(.ooxmlDecimalTabStops,at:dotted,effectiveRange:nil) as? [Int] == [3599])
        #expect(projection.attribute(.ooxmlDottedTabStops,at:dotted,effectiveRange:nil) as? [Int] == [3599])
        #expect(projection.attribute(.ooxmlDottedTabStops,at:ns.range(of:"12").location,effectiveRange:nil) == nil)
        let snapshot = OOXMLEditorSnapshot(attributedString:projection)
        #expect(snapshot.text == plain)
        #expect(try package.applying(original:snapshot,edited:snapshot) == data)
    }

    @Test("Page break before inherits from the implicit style without forcing a blank first page")
    func implicitParagraphPageBreakCascade() throws {
        let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let body = """
        <w:document xmlns:w="\(w)"><w:body>
        <w:p><w:r><w:t>Start</w:t></w:r></w:p>
        <w:p><w:pPr><w:pageBreakBefore w:val="0"/></w:pPr><w:r><w:t>Off</w:t></w:r></w:p>
        <w:p><w:r><w:t>Inherited</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="NoBreak"/></w:pPr><w:r><w:t>OtherStyle</w:t></w:r></w:p>
        <w:sectPr/></w:body></w:document>
        """
        let styles = """
        <w:styles xmlns:w="\(w)">
          <w:style w:type="paragraph" w:default="true" w:styleId="Normal"><w:pPr><w:pageBreakBefore/></w:pPr></w:style>
          <w:style w:type="paragraph" w:styleId="NoBreak"/>
        </w:styles>
        """
        let package = try OOXMLPackage(data: OOXMLPackage.createArchive(parts: [
            "word/document.xml": Data(body.utf8), "word/styles.xml": Data(styles.utf8)
        ]))
        let plain = "Start\nOff\nInherited\nOtherStyle\n"
        let projected = try package.editorProjection(from: NSAttributedString(string: plain)).attributedString
        #expect(projected.string == "Start\nOff\n\u{000C}Inherited\nOtherStyle\n")
        let snapshot = OOXMLEditorSnapshot(attributedString: projected)
        #expect(snapshot.text == plain)
        #expect(try package.applying(original: snapshot, edited: snapshot) == package.originalData)
    }

    @Test("Multiple sections retain independent page geometry and force the next TextKit container")
    func multipleSectionPageLayouts() throws {
        let source = try fixtureDOCXMultipleSections(breakType: "nextPage")
        let package = try OOXMLPackage(data: source)
        let layout = try package.documentLayout()

        #expect(layout.sections.count == 2)
        #expect(layout.sections[0].pageLayout.orientation == .landscape)
        #expect(layout.sections[1].breakKind == .nextPage)
        #expect(layout.sections[1].pageLayout.orientation == .portrait)
        #expect(layout.sections[1].pageLayout.marginLeftPoints == 72)
        #expect(layout.sections[1].pageLayout.resolvedColumns.count == 2)
        #expect(layout.sections[1].pageLayout.resolvedColumns[0].widthPoints == 150)
        #expect(layout.sections[1].pageLayout.resolvedColumns[0].spacingAfterPoints == 18)
        #expect(layout.sections[1].pageLayout.resolvedColumns[1].widthPoints == 250)

        let projection = try package.editorProjection(
            from: NSAttributedString(string: "First section\nSecond section\n")
        )
        #expect(projection.attributedString.string == "First section\n\u{000C}Second section\n")
        #expect(OOXMLEditorSnapshot(attributedString: projection.attributedString).text == "First section\nSecond section\n")
        #expect(package.compatibilityReport(editorContent: projection.attributedString).mode == .lossless)

        let storage = NSTextStorage(attributedString: projection.attributedString)
        let manager = NSLayoutManager()
        storage.addLayoutManager(manager)
        let firstContainer = NSTextContainer(size: NSSize(width: 700, height: 500))
        let secondContainer = NSTextContainer(size: NSSize(width: 400, height: 700))
        manager.addTextContainer(firstContainer)
        manager.addTextContainer(secondContainer)
        manager.ensureLayout(for: firstContainer)
        manager.ensureLayout(for: secondContainer)
        let firstCharacters = manager.characterRange(
            forGlyphRange: manager.glyphRange(for: firstContainer),
            actualGlyphRange: nil
        )
        #expect(firstCharacters == NSRange(location: 0, length: 15))
        let secondStart = NSMaxRange(firstCharacters)
        #expect(
            projection.attributedString.attribute(
                .ooxmlSectionIndex,
                at: secondStart,
                effectiveRange: nil
            ) as? Int == 1
        )
    }

    @Test("A continuous column change injects a protected container transition")
    func continuousSectionChangesColumnsInSamePageRegion() throws {
        let source = try fixtureDOCXMultipleSections(breakType: "continuous")
        let package = try OOXMLPackage(data: source)
        let imported = NSAttributedString(string: "First section\nSecond section\n")
        let projection = try package.editorProjection(from: imported)

        #expect(projection.attributedString.string == "First section\n\u{000C}Second section\n")
        #expect(OOXMLEditorSnapshot(attributedString: projection.attributedString).text == imported.string)
        #expect(try package.documentLayout().sections[1].breakKind == .continuous)
        let marker = (projection.attributedString.string as NSString).range(of: "\u{000C}").location
        #expect(projection.attributedString.attribute(.ooxmlSectionBreakKind, at: marker, effectiveRange: nil) as? String == "continuous")
        #expect(projection.attributedString.attribute(.ooxmlSectionIndex, at: marker, effectiveRange: nil) as? Int == 1)
    }

    @Test("Section controls follow incoming continuous, parity, and column types")
    func incomingSectionBoundaries() throws {
        let sections: [(text: String, kind: String, columns: Int)] = [
            ("First", "oddPage", 1),
            ("Same columns", "continuous", 1),
            ("Two columns", "continuous", 2),
            ("Even start", "evenPage", 1),
            ("Odd start", "oddPage", 2),
            ("Next column", "nextColumn", 2)
        ]
        let imported = sections.map(\.text).joined(separator: "\n") + "\n"
        let package = try generatedSectionPackage(sections)
        let layout = try package.documentLayout()
        #expect(layout.sections.map { $0.breakKind.rawValue } == sections.map(\.kind))
        let projection = try package.editorProjection(from: NSAttributedString(string: imported))
        let projected = projection.attributedString
        #expect(projected.string == "First\nSame columns\n\u{000C}Two columns\n\u{000C}Even start\n\u{000C}Odd start\n\u{000C}Next column\n")
        #expect(OOXMLEditorSnapshot(attributedString: projected).text == imported)

        let nsText = projected.string as NSString
        for (index, label) in sections.enumerated() {
            let start = nsText.range(of: label.text).location
            #expect(projected.attribute(.ooxmlSectionIndex, at: start, effectiveRange: nil) as? Int == index)
            if index >= 2 {
                #expect(nsText.character(at: start - 1) == 0x000C)
                #expect(projected.attribute(.ooxmlSyntheticSectionBreak, at: start - 1, effectiveRange: nil) as? Bool == true)
                #expect(projected.attribute(.ooxmlSectionBreakKind, at: start - 1, effectiveRange: nil) as? String == label.kind)
                #expect(projected.attribute(.ooxmlSectionIndex, at: start - 1, effectiveRange: nil) as? Int == index)
            }
        }
        let untouched = OOXMLEditorSnapshot(attributedString: projected)
        #expect(try package.applying(original: untouched, edited: untouched) == package.originalData)
    }

    @Test("An incoming nextColumn advances TextKit into the second container")
    func incomingNextColumnFlowsToNextTextContainer() throws {
        let package = try generatedSectionPackage([
            ("Start", "nextPage", 2), ("Continue", "nextColumn", 2)
        ])
        let imported = NSAttributedString(string: "Start\nContinue\n", attributes: [.font: NSFont.systemFont(ofSize: 12)])
        let projected = try package.editorProjection(from: imported).attributedString
        let storage = NSTextStorage(attributedString: projected)
        let manager = NSLayoutManager()
        storage.addLayoutManager(manager)
        let columns = (0..<2).map { _ in NSTextContainer(size: NSSize(width: 223, height: 714)) }
        columns.forEach { manager.addTextContainer($0); manager.ensureLayout(for: $0) }
        let first = manager.characterRange(forGlyphRange: manager.glyphRange(for: columns[0]), actualGlyphRange: nil)
        let second = manager.characterRange(forGlyphRange: manager.glyphRange(for: columns[1]), actualGlyphRange: nil)
        #expect((projected.string as NSString).substring(with: first) == "Start\n\u{000C}")
        #expect((projected.string as NSString).substring(with: second) == "Continue\n")
    }

    private func generatedSectionPackage(_ sections: [(text: String, kind: String, columns: Int)]) throws -> OOXMLPackage {
        let properties = sections.map {
            """
            <w:sectPr><w:type w:val="\($0.kind)"/><w:pgSz w:w="11906" w:h="16838"/>
            <w:pgMar w:top="1080" w:right="1080" w:bottom="1080" w:left="1080"/>
            <w:cols w:num="\($0.columns)" w:space="720"/></w:sectPr>
            """
        }
        let paragraphs = sections.indices.map { index in
            let paragraphProperties = index == sections.count - 1 ? "" : "<w:pPr>\(properties[index])</w:pPr>"
            return "<w:p>\(paragraphProperties)<w:r><w:t>\(sections[index].text)</w:t></w:r></w:p>"
        }
        let xml = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:body>\(paragraphs.joined())\(properties.last ?? "")</w:body>
        </w:document>
        """
        return try OOXMLPackage(data: OOXMLPackage.createArchive(parts: ["word/document.xml": Data(xml.utf8)]))
    }

    @Test("Page-break-before starts a page without duplicating explicit or section breaks")
    func pageBreakBeforeDeduplicatesAndSurvivesSaving() throws {
        let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let xml = """
        <w:document xmlns:w="\(w)"><w:body>
        <w:p><w:pPr><w:pageBreakBefore/></w:pPr><w:r><w:t>First</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="Forced"/><w:pageBreakBefore w:val="0"/></w:pPr><w:r><w:t>Disabled</w:t></w:r></w:p>
        <w:p><w:pPr><w:pStyle w:val="Forced"/></w:pPr><w:r><w:t>Inherited</w:t></w:r></w:p>
        <w:p><w:r><w:t>End</w:t><w:br w:type="page"/></w:r></w:p>
        <w:p><w:pPr><w:pageBreakBefore/></w:pPr><w:r><w:t>Already ended</w:t></w:r></w:p>
        <w:p><w:pPr><w:pageBreakBefore/></w:pPr><w:r><w:br w:type="page"/><w:t>Already started</w:t></w:r></w:p>
        <w:p><w:pPr><w:sectPr/></w:pPr><w:r><w:t>Section end</w:t></w:r></w:p>
        <w:p><w:pPr><w:pageBreakBefore/></w:pPr><w:r><w:t>Even</w:t></w:r></w:p>
        <w:sectPr><w:type w:val="evenPage"/><w:cols w:num="2"/></w:sectPr>
        </w:body></w:document>
        """
        let styles = """
        <w:styles xmlns:w="\(w)"><w:style w:type="paragraph" w:styleId="Forced">
        <w:pPr><w:pageBreakBefore/></w:pPr></w:style></w:styles>
        """
        let package = try OOXMLPackage(data: OOXMLPackage.createArchive(parts: [
            "word/document.xml": Data(xml.utf8), "word/styles.xml": Data(styles.utf8)
        ]))
        let imported = "First\nDisabled\nInherited\nEnd\u{000C}\nAlready ended\n\u{000C}Already started\nSection end\nEven\n"
        let projected = try package.editorProjection(from: NSAttributedString(string: imported)).attributedString
        #expect(projected.string == "First\nDisabled\n\u{000C}Inherited\nEnd\u{000C}\nAlready ended\n\u{000C}Already started\nSection end\n\u{000C}Even\n")
        let controls = (0..<projected.length).filter { (projected.string as NSString).character(at: $0) == 0x000C }
        #expect(controls.map { projected.attribute(.ooxmlSectionBreakKind, at: $0, effectiveRange: nil) as? String }
            == ["nextPage", "nextPage", "nextPage", "evenPage"])
        #expect(controls.map { projected.attribute(.ooxmlSyntheticSectionBreak, at: $0, effectiveRange: nil) as? Bool ?? false }
            == [true, false, false, true])
        let original = OOXMLEditorSnapshot(attributedString: projected)
        #expect(original.text == imported)
        let edited = NSMutableAttributedString(attributedString: projected)
        edited.replaceCharacters(in: NSRange(location: 0, length: 1), with: "f")
        let saved = try OOXMLPackage(data: package.applying(
            original: original, edited: OOXMLEditorSnapshot(attributedString: edited)
        ))
        let savedXML = try #require(saved.parts[OOXMLPackage.mainDocumentPath])
        let document = try XMLDocument(data: savedXML, options: [.nodePreserveAll])
        #expect(try document.nodes(forXPath: "//*[local-name()='br' and @*[local-name()='type']='page']").count == 2)
        #expect(try document.nodes(forXPath: "//*[local-name()='pageBreakBefore']").count == 5)
    }

    @Test("Page-break-before flows to a fresh one-column TextKit page")
    func pageBreakBeforeMovesToNextTextContainer() throws {
        let xml = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>
        <w:p><w:r><w:t>Before</w:t></w:r></w:p>
        <w:p><w:pPr><w:pageBreakBefore/></w:pPr><w:r><w:t>After</w:t></w:r></w:p>
        <w:sectPr/></w:body></w:document>
        """
        let package = try OOXMLPackage(data: OOXMLPackage.createArchive(parts: ["word/document.xml": Data(xml.utf8)]))
        let base = NSAttributedString(string: "Before\nAfter\n", attributes: [.font: NSFont.systemFont(ofSize: 12)])
        let projected = try package.editorProjection(from: base).attributedString
        let storage = NSTextStorage(attributedString: projected)
        let manager = NSLayoutManager()
        storage.addLayoutManager(manager)
        let containers = (0..<2).map { _ in NSTextContainer(size: NSSize(width: 350, height: 650)) }
        containers.forEach { manager.addTextContainer($0); manager.ensureLayout(for: $0) }
        let first = manager.characterRange(forGlyphRange: manager.glyphRange(for: containers[0]), actualGlyphRange: nil)
        let second = manager.characterRange(forGlyphRange: manager.glyphRange(for: containers[1]), actualGlyphRange: nil)
        #expect((projected.string as NSString).substring(with: first) == "Before\n\u{000C}")
        #expect((projected.string as NSString).substring(with: second) == "After\n")
    }

    @Test("A paragraph page break shifts an inline image marker without cloning its attachment")
    func pageBreakBeforePreservesImageLocation() throws {
        let source = try OOXMLPackage(data: fixtureDOCXWithImages(includeRightAlignedInline: true))
        let main = String(decoding: try #require(source.parts[OOXMLPackage.mainDocumentPath]), as: UTF8.self)
        let modified = main.replacingOccurrences(
            of: "<w:pPr><w:jc w:val=\"right\"/></w:pPr>",
            with: "<w:pPr><w:pageBreakBefore/><w:jc w:val=\"right\"/></w:pPr>"
        )
        let data = try source.dataByUpdatingParts(updating: [OOXMLPackage.mainDocumentPath: Data(modified.utf8)])
        let imported = try NSAttributedString(
            data: data, options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil
        )
        let package = try OOXMLPackage(data: data)
        let projection = try package.editorProjection(from: imported)
        let image = try #require(projection.images.first { $0.name == "Right aligned image" })
        let position = try #require(image.editorUTF16Location)
        #expect(position > 0)
        #expect((projection.attributedString.string as NSString).character(at: position) == 0xFFFC)
        #expect((projection.attributedString.string as NSString).character(at: position - 1) == 0x000C)
        #expect(projection.attributedString.attribute(.ooxmlDrawingID, at: position, effectiveRange: nil) as? String == image.id)
        #expect(projection.attributedString.attribute(.ooxmlDrawingID, at: position - 1, effectiveRange: nil) == nil)
        #expect(projection.attributedString.attribute(.attachment, at: position - 1, effectiveRange: nil) == nil)
        let snapshot = OOXMLEditorSnapshot(attributedString: projection.attributedString)
        #expect(!snapshot.text.contains("\u{000C}"))
        #expect(try package.applying(original: snapshot, edited: snapshot) == data)
    }

    @Test("Table row flags read on, off, and empty values; only leading marked rows repeat")
    func tableRowFlagsAndLeadingHeaderPrefix() throws {
        let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let tables: [[(header: String?, split: String?)]] = [
            [("", ""), ("on", "on"), ("off", "off"), ("on", nil)],
            [("off", "on"), ("on", "off")],
            [("on", "off"), ("off", "on"), ("on", nil)],
            [(nil, nil)]
        ]
        let rows = tables.enumerated().map { tableIndex, flags in
            flags.enumerated().map { rowIndex, flags in
                let header = optionalTableFlag("tblHeader", value: flags.header)
                let split = optionalTableFlag("cantSplit", value: flags.split)
                return """
                <w:tr><w:trPr>\(split)\(header)</w:trPr>
                <w:tc><w:p><w:r><w:t>T\(tableIndex)-R\(rowIndex)</w:t></w:r></w:p></w:tc></w:tr>
                """
            }.joined()
        }
        let xml = """
        <w:document xmlns:w="\(w)"><w:body><w:p><w:r><w:t>Intro</w:t></w:r></w:p>
        \(rows.map { "<w:tbl><w:tblGrid><w:gridCol w:w=\"9000\"/></w:tblGrid>\($0)</w:tbl>" }.joined())
        <w:sectPr/></w:body></w:document>
        """
        let package = try rowFlagPackage(xml: xml)
        let catalog = try package.tableCatalog()
        #expect(catalog.tables.map(\.repeatingHeaderRowCount) == [2, 0, 1, 0])
        #expect(catalog.tables.map { $0.rows.map(\.repeatsAsHeader) } == [[true, true, false, true], [false, true], [true, false, true], [false]])
        #expect(catalog.tables.map { $0.rows.map(\.preventsPageBreak) } == [[true, true, false, false], [true, false], [false, true, false], [false]])
        #expect(catalog.tables[0].rows.map(\.index) == [0, 1, 2, 3])
    }

    private func insertionHeaderFixture(_ headerFlags: [String?]) throws -> OOXMLPackage {
        let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let rows = headerFlags.enumerated().map { index, flag in
            """
            <w:tr><w:trPr>\(optionalTableFlag("tblHeader", value: flag))</w:trPr>
            <w:tc><w:p><w:r><w:t>row-\(index + 1)-a</w:t></w:r></w:p></w:tc>
            <w:tc><w:p><w:r><w:t>row-\(index + 1)-b</w:t></w:r></w:p></w:tc></w:tr>
            """
        }.joined()
        return try rowFlagPackage(xml: """
        <w:document xmlns:w="\(w)"><w:body>
        <w:p><w:r><w:t>Before table</w:t></w:r></w:p>
        <w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w="2500"/><w:gridCol w:w="6500"/></w:tblGrid>
        \(rows)</w:tbl><w:p><w:r><w:t>After table</w:t></w:r></w:p>
        <w:sectPr/></w:body></w:document>
        """)
    }

    private func lexicalHeaderFlags(_ main: Data) throws -> [String] {
        let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let doc = try XMLDocument(data: main, options: [.nodeLoadExternalEntitiesNever])
        return try doc.nodes(forXPath: "//*[local-name()='body']/*[local-name()='tbl']/*[local-name()='tr']")
            .compactMap { $0 as? XMLElement }
            .map { row in
                guard let flag = row.elements(forLocalName: "trPr", uri: w).first?
                    .elements(forLocalName: "tblHeader", uri: w).first else { return "absent" }
                return flag.attribute(forLocalName: "val", uri: w)?.stringValue ?? "bare"
            }
    }

    @Test("Word extends the repeating prefix when inserting above or below a repeating header")
    func rowInsertedInsideRepeatingHeaders() throws {
        let original = try insertionHeaderFixture(["", "on", "off", "on"])
        let tableID = try #require(original.tableCatalog().tables.first?.id)
        let before = try #require(original.parts[OOXMLPackage.mainDocumentPath])
        let beforeText = try OOXMLDocumentXML(data: before).paragraphTexts
        let beforeFlags = try lexicalHeaderFlags(before)
        #expect(beforeFlags == ["bare", "on", "off", "on"])
        let examples: [(row: Int, edit: OOXMLTableStructureEdit, insertion: Int)] = [
            (0, .insertRowBefore, 0), (0, .insertRowAfter, 1),
            (1, .insertRowBefore, 1), (1, .insertRowAfter, 2)
        ]
        for item in examples {
            let data = try original.editingTableStructure(
                tableID: tableID, row: item.row, column: 0, edit: item.edit
            )
            let updated = try OOXMLPackage(data: data)
            let table = try #require(updated.tableCatalog().tables.first)
            #expect(table.rows.map(\.repeatsAsHeader) == [true, true, true, false, true])
            #expect(table.repeatingHeaderRowCount == 3)
            #expect(table.rowCount == 5)
            #expect(table.cells.count == 10)
            #expect(updated.parts.filter { $0.key != OOXMLPackage.mainDocumentPath }
                == original.parts.filter { $0.key != OOXMLPackage.mainDocumentPath })
            let after = try #require(updated.parts[OOXMLPackage.mainDocumentPath])
            var expectedFlags = beforeFlags
            expectedFlags.insert(beforeFlags[item.row], at: item.insertion)
            #expect(try lexicalHeaderFlags(after) == expectedFlags)
            var expected = beforeText
            expected.insert(contentsOf: ["", ""], at: 1 + 2 * item.insertion)
            #expect(try OOXMLDocumentXML(data: after).paragraphTexts == expected)
        }
    }

    @Test("Inserting above a body row at the header boundary stays in the body")
    func rowInsertedAboveFirstBodyIsNotHeader() throws {
        let original = try insertionHeaderFixture(["", "on", "off", "on"])
        let tableID = try #require(original.tableCatalog().tables.first?.id)
        let updated = try OOXMLPackage(data: original.editingTableStructure(
            tableID: tableID, row: 2, column: 0, edit: .insertRowBefore
        ))
        let table = try #require(updated.tableCatalog().tables.first)
        #expect(table.repeatingHeaderRowCount == 2)
        #expect(table.rows.map(\.repeatsAsHeader) == [true, true, false, false, true])
        let main = try #require(updated.parts[OOXMLPackage.mainDocumentPath])
        #expect(try lexicalHeaderFlags(main) == ["bare", "on", "absent", "off", "on"])
    }

    @Test("The Word row flag uses its namespace, not a local name or specific prefix")
    func repeatingHeaderIgnoresForeignTableFlag() throws {
        let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let x = "urn:fixture:extension"
        let package = try rowFlagPackage(xml: """
        <w:document xmlns:w="\(w)" xmlns:q="\(w)" xmlns:x="\(x)"
          xmlns:mc="http://schemas.openxmlformats.org/markup-compatibility/2006" mc:Ignorable="x">
        <w:body><w:tbl><w:tblGrid><w:gridCol w:w="9000"/></w:tblGrid>
        <w:tr><w:trPr><q:tblHeader q:val="on"/></w:trPr><w:tc><w:p/></w:tc></w:tr>
        <w:tr><w:trPr><x:tblHeader/></w:trPr><w:tc><w:p/></w:tc></w:tr>
        <w:tr><w:trPr><w:tblHeader/><x:tblHeader/></w:trPr><w:tc><w:p/></w:tc></w:tr>
        </w:tbl><w:sectPr/></w:body></w:document>
        """)
        let initial = try #require(package.tableCatalog().tables.first)
        #expect(initial.rows.map(\.repeatsAsHeader) == [true, false, true])
        #expect(initial.repeatingHeaderRowCount == 1)
        let added = try OOXMLPackage(data: package.editingTableStructure(
            tableID: initial.id, row: 2, column: 0, edit: .insertRowAfter
        ))
        let table = try #require(added.tableCatalog().tables.first)
        #expect(table.rows.map(\.repeatsAsHeader) == [true, false, true, false])
        #expect(table.repeatingHeaderRowCount == 1)
        let main = try #require(added.parts[OOXMLPackage.mainDocumentPath])
        let doc = try XMLDocument(data: main, options: [.nodeLoadExternalEntitiesNever])
        let addedProperties = try #require(doc.nodes(forXPath: "//*[local-name()='tr'][last()]/*[local-name()='trPr']").last as? XMLElement)
        #expect(addedProperties.elements(forLocalName: "tblHeader", uri: w).isEmpty)
        #expect(addedProperties.elements(forLocalName: "tblHeader", uri: x).count == 1)
    }

    @Test("A stray header marker after a gap does not propagate or activate an empty prefix")
    func rowInsertedNearDormantHeader() throws {
        for flags: [String?] in [["off", "on", nil], ["", "off", "on"]] {
            let original = try insertionHeaderFixture(flags)
            let originalTable = try #require(original.tableCatalog().tables.first)
            let selected = flags[0] == "off" ? 1 : 2
            let data = try original.editingTableStructure(
                tableID: originalTable.id, row: selected, column: 1, edit: .insertRowBefore
            )
            let table = try #require(try OOXMLPackage(data: data).tableCatalog().tables.first)
            var retained = originalTable.rows.map(\.repeatsAsHeader)
            retained.insert(false, at: selected)
            #expect(table.rows.map(\.repeatsAsHeader) == retained)
            #expect(table.repeatingHeaderRowCount == originalTable.repeatingHeaderRowCount)
        }
    }

    @Test("Editing text outside the table preserves direct and inherited-source row flag XML")
    func tableRowFlagsPreservedAfterSave() throws {
        let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let xml = """
        <w:document xmlns:w="\(w)"><w:body>
        <w:p><w:r><w:t>Intro</w:t></w:r></w:p>
        <w:tbl><w:tblPr><w:tblStyle w:val="Custom"/></w:tblPr><w:tblGrid><w:gridCol w:w="9000"/></w:tblGrid>
        <w:tr><w:trPr><w:cantSplit/><w:tblHeader w:val="on"/></w:trPr><w:tc><w:p><w:r><w:t>Header</w:t></w:r></w:p></w:tc></w:tr>
        <w:tr><w:trPr><w:cantSplit w:val="off"/><w:tblHeader w:val="off"/></w:trPr><w:tc><w:p><w:r><w:t>Body</w:t></w:r></w:p></w:tc></w:tr>
        <w:tr><w:tc><w:p><w:r><w:t>Final</w:t></w:r></w:p></w:tc></w:tr>
        </w:tbl><w:sectPr/></w:body></w:document>
        """
        let styles = """
        <w:styles xmlns:w="\(w)"><w:style w:type="table" w:styleId="Custom">
        <w:trPr><w:cantSplit w:val="on"/></w:trPr>
        <w:tblStylePr w:type="firstRow"><w:trPr><w:tblHeader/></w:trPr></w:tblStylePr>
        </w:style></w:styles>
        """
        let package = try rowFlagPackage(xml: xml, styles: styles)
        let imported = NSAttributedString(string: "Intro\nHeader\nBody\nFinal\n")
        let projection = try package.editorProjection(from: imported).attributedString
        let original = OOXMLEditorSnapshot(attributedString: projection)
        #expect(try package.applying(original: original, edited: original) == package.originalData)
        let edited = NSMutableAttributedString(attributedString: projection)
        edited.replaceCharacters(in: NSRange(location: 0, length: 5), with: "New introduction")
        let updated = try OOXMLPackage(data: package.applying(original: original, edited: OOXMLEditorSnapshot(attributedString: edited)))
        let xmlAfter = try #require(updated.parts[OOXMLPackage.mainDocumentPath])
        let parsed = try XMLDocument(data: xmlAfter, options: [.nodePreserveAll])
        let flags = try parsed.nodes(forXPath: "//*[local-name()='trPr']/*").compactMap { $0 as? XMLElement }
        #expect(flags.compactMap(\.localName) == ["cantSplit", "tblHeader", "cantSplit", "tblHeader"])
        #expect(flags.map { $0.attribute(forLocalName: "val", uri: w)?.stringValue } == [nil, "on", "off", "off"])
        #expect(try parsed.nodes(forXPath: "//*[local-name()='tr']").count == 3)
        #expect(parsed.rootElement()?.stringValue?.contains("New introduction") == true)
        #expect(updated.parts.filter { $0.key != OOXMLPackage.mainDocumentPath }
            == package.parts.filter { $0.key != OOXMLPackage.mainDocumentPath })
        let table = try #require(try updated.tableCatalog().tables.first)
        #expect(table.repeatingHeaderRowCount == 1)
        #expect(table.rows.map(\.preventsPageBreak) == [true, false, false])
    }

    @Test("Legacy lexical table toggles are tolerated without rewriting them")
    func tableRowFlagsLegacyRead() throws {
        let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let rows = ["1", "true", "0", "false"].enumerated().map { index, value in
            """
            <w:tr><w:trPr><w:cantSplit w:val="\(value)"/><w:tblHeader w:val="\(value)"/></w:trPr>
            <w:tc><w:p><w:r><w:t>Row \(index)</w:t></w:r></w:p></w:tc></w:tr>
            """
        }.joined()
        let package = try rowFlagPackage(xml: """
        <w:document xmlns:w="\(w)"><w:body><w:tbl><w:tblGrid><w:gridCol w:w="9000"/></w:tblGrid>
        \(rows)</w:tbl><w:sectPr/></w:body></w:document>
        """)
        let table = try #require(try package.tableCatalog().tables.first)
        #expect(table.repeatingHeaderRowCount == 2)
        #expect(table.rows.map(\.repeatsAsHeader) == [true, true, false, false])
        #expect(table.rows.map(\.preventsPageBreak) == [true, true, false, false])
    }

    @Test("Nested Word tables are flagged only on their outer table and survive text saves")
    func tableCatalogDistinguishesNestedAndSiblingTables() throws {
        let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let xml = """
        <w:document xmlns:w="\(w)" xmlns:q="\(w)"><w:body>
        <w:p><w:r><w:t>Intro</w:t></w:r></w:p>
        <w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w="9000"/></w:tblGrid>
        <w:tr><w:trPr><w:tblHeader/></w:trPr><w:tc>
        <w:p><w:r><w:t>Outer</w:t></w:r></w:p>
        <q:tbl><q:tblPr/><q:tblGrid><q:gridCol q:w="4000"/></q:tblGrid>
        <q:tr><q:tc><q:p><q:r><q:t>Inner</q:t></q:r></q:p></q:tc></q:tr>
        </q:tbl><w:p><w:r><w:t>Outer tail</w:t></w:r></w:p>
        </w:tc></w:tr>
        <w:tr><w:tc><w:p><w:r><w:t>Body</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
        <w:tbl><w:tblPr/><w:tblGrid><w:gridCol w:w="9000"/></w:tblGrid>
        <w:tr><w:tc><w:p><w:r><w:t>Sibling</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
        <w:sectPr/></w:body></w:document>
        """
        let package = try rowFlagPackage(xml: xml)
        let catalog = try package.tableCatalog()
        #expect(catalog.tables.map(\.containsNestedTables) == [true, false])
        #expect(catalog.tables.map(\.repeatingHeaderRowCount) == [1, 0])
        #expect(!OOXMLTableDescriptor(id: "created", columnWidthsPoints: [], rowCount: 0, cells: []).containsNestedTables)

        let projected = try package.editorProjection(from: NSAttributedString(
            string: "Intro\nOuter\nInner\nOuter tail\nBody\nSibling\n"
        )).attributedString
        let original = OOXMLEditorSnapshot(attributedString: projected)
        #expect(try package.applying(original: original, edited: original) == package.originalData)
        let edited = NSMutableAttributedString(attributedString: projected)
        edited.replaceCharacters(in: NSRange(location: 0, length: 5), with: "Start")
        let updated = try OOXMLPackage(data: package.applying(
            original: original, edited: OOXMLEditorSnapshot(attributedString: edited)
        ))
        #expect(try updated.tableCatalog() == catalog)

        let before = try XMLDocument(xmlString: xml, options: [.nodePreserveAll])
        let after = try XMLDocument(
            data: #require(updated.parts[OOXMLPackage.mainDocumentPath]), options: [.nodePreserveAll]
        )
        let tablePath = "//*[local-name()='body']/*[local-name()='tbl']"
        #expect(try before.nodes(forXPath: tablePath).map(\.xmlString) == after.nodes(forXPath: tablePath).map(\.xmlString))
        #expect(after.rootElement()?.stringValue?.hasPrefix("Start") == true)
        #expect(updated.parts.filter { $0.key != OOXMLPackage.mainDocumentPath }
            == package.parts.filter { $0.key != OOXMLPackage.mainDocumentPath })
    }

    private func autoFitFixture(
        tableWidth: String, grid: [String], widths: [String], layout: String = "",
        secondRow: [String]? = nil, firstCellProperties: String = "", secondRowProperties: String = ""
    ) throws -> (OOXMLPackage, String) {
        let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let cols = grid.map { "<w:gridCol w:w=\"\($0)\"/>" }.joined()
        let rows = [widths, secondRow ?? widths].enumerated().map { row, values in
            let cells = values.enumerated().map { column, value in
                "<w:tc><w:tcPr>\(value)\(row == 0 && column == 0 ? firstCellProperties : "")</w:tcPr>" +
                    "<w:p><w:r><w:t>R\(row)C\(column)</w:t></w:r></w:p></w:tc>"
            }.joined()
            return "<w:tr>\(row == 1 ? secondRowProperties : "")\(cells)</w:tr>"
        }.joined()
        let body = "<w:tbl><w:tblPr>\(tableWidth)\(layout)</w:tblPr><w:tblGrid>\(cols)</w:tblGrid>\(rows)</w:tbl>"
        let xml = """
        <w:document xmlns:w="\(w)"><w:body><w:p><w:r><w:t>Intro</w:t></w:r></w:p>
        \(body)<w:p><w:r><w:t>Tail</w:t></w:r></w:p>
        <w:sectPr><w:pgSz w:w="11906" w:h="16838"/><w:pgMar w:left="1701" w:right="850" w:top="1134" w:bottom="1134" w:header="708" w:footer="708" w:gutter="0"/></w:sectPr>
        </w:body></w:document>
        """
        return (try rowFlagPackage(xml: xml), body)
    }

    @Test("Word AutoFit contents and page examples use saved widths without rewriting the layout")
    func recordedAutoFitGridSurvivesRenderingAndTextEdits() throws {
        let auto = #"<w:tcW w:w="0" w:type="auto"/>"#
        let pct = [726, 2852, 1422].map { #"<w:tcW w:w="\#($0)" w:type="pct"/>"# }
        let cases: [(String, [Int], [String])] = [
            (#"<w:tblW w:w="0" w:type="auto"/>"#, [473, 1858, 926], [auto, auto, auto]),
            (#"<w:tblW w:w="5000" w:type="pct"/>"#, [1357, 5330, 2658], pct)
        ]
        for (preferred, grid, values) in cases {
            let (package, authoredTable) = try autoFitFixture(tableWidth: preferred, grid: grid.map(String.init), widths: values)
            let catalog = try package.tableCatalog()
            let table = try #require(catalog.tables.first)
            let points = grid.map { Double($0) / 20 }
            #expect(table.layoutMode == .automatic)
            #expect(table.usesRecordedAutoFitGrid)
            #expect(table.columnWidthsPoints == points)
            #expect(table.cells.map(\.widthPoints) == points + points)
            #expect(table.cells.map { $0.segments[0].widthPoints } == points + points)
            #expect(table.widthPoints == points.reduce(0, +))
            let projection = try package.editorProjection(from: NSAttributedString(string:
                "Intro\nR0C0\nR0C1\nR0C2\nR1C0\nR1C1\nR1C2\nTail\n")).attributedString
            let raw = projection.string as NSString
            for index in values.indices {
                let at = raw.range(of: "R0C\(index)").location
                let style = try #require(projection.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle)
                let block = try #require(style.textBlocks.first as? NSTextTableBlock)
                #expect(block.table.layoutAlgorithm == .fixedLayoutAlgorithm)
                #expect(abs(block.contentWidth - points[index]) < 0.001)
            }
            let original = OOXMLEditorSnapshot(attributedString: projection)
            #expect(try package.applying(original: original, edited: original) == package.originalData)
            let editing = NSMutableAttributedString(attributedString: projection)
            editing.replaceCharacters(in: NSRange(location: 0, length: 5), with: "Begin")
            let edited = try OOXMLPackage(data: package.applying(original: original, edited: .init(attributedString: editing)))
            let main = try #require(edited.parts[OOXMLPackage.mainDocumentPath])
            #expect(String(decoding: main, as: UTF8.self).contains(authoredTable))
            #expect(try edited.tableCatalog() == catalog)
            #expect(edited.parts.filter { $0.key != OOXMLPackage.mainDocumentPath }
                == package.parts.filter { $0.key != OOXMLPackage.mainDocumentPath })
        }
    }

    @Test("Invalid recorded grids and irregular AutoFit do not become fixed native projections")
    func irregularAutoFitGridFailsClosedAndDoesNotUsePercentAsTwips() throws {
        let pct = [726, 2852, 1422].map { #"<w:tcW w:w="\#($0)" w:type="pct"/>"# }
        let preferred = #"<w:tblW w:w="5000" w:type="pct"/>"#
        let grid = ["1357", "5330", "2658"]
        let damaged = try autoFitFixture(tableWidth: preferred, grid: ["1357", "oops", "2658"], widths: pct).0
        let absent = try autoFitFixture(tableWidth: preferred, grid: [], widths: pct).0
        let ragged = try autoFitFixture(tableWidth: preferred, grid: grid, widths: pct, secondRow: Array(pct.prefix(2))).0
        let merged = try autoFitFixture(tableWidth: preferred, grid: grid, widths: pct,
            firstCellProperties: #"<w:gridSpan w:val="2"/>"#).0
        let exception = try autoFitFixture(tableWidth: preferred, grid: grid, widths: pct,
            secondRowProperties: "<w:tblPrEx/>").0
        let impostorWidth = #"<w:tcW xmlns:x="urn:untrusted" x:w="726" w:type="pct"/>"#
        let impostor = try autoFitFixture(tableWidth: preferred, grid: grid, widths: [impostorWidth] + Array(pct.dropFirst())).0
        let reversedRatios = try autoFitFixture(tableWidth: preferred, grid: grid, widths: Array(pct.reversed())).0
        let nonFinite = try autoFitFixture(tableWidth: preferred, grid: ["NaN", "INF", "-1"], widths: pct).0
        let fixedWithPercent = try autoFitFixture(tableWidth: preferred, grid: grid, widths: pct,
            layout: #"<w:tblLayout w:type="fixed"/>"#).0
        for untrusted in [damaged, absent, ragged, merged, exception, impostor, reversedRatios, nonFinite, fixedWithPercent] {
            let untrustedTable = try #require(untrusted.tableCatalog().tables.first)
            #expect(!untrustedTable.usesRecordedAutoFitGrid)
            #expect(untrustedTable.cells.allSatisfy { $0.widthPoints.isFinite && $0.widthPoints > 0 })
            #expect(untrustedTable.cells.first?.widthPoints != Double(726) / 20)
        }
        let dxa = [1700, 2200, 3100].map { #"<w:tcW w:w="\#($0)" w:type="dxa"/>"# }
        let fixed = try autoFitFixture(tableWidth: #"<w:tblW w:w="7000" w:type="dxa"/>"#,
            grid: grid, widths: dxa, layout: #"<w:tblLayout w:type="fixed"/>"#).0
        let table = try #require(fixed.tableCatalog().tables.first)
        #expect(table.layoutMode == .fixed)
        #expect(!table.usesRecordedAutoFitGrid)
        #expect(table.cells.map(\.widthPoints) == [85, 110, 155, 85, 110, 155])
    }

    private func optionalTableFlag(_ name: String, value: String?) -> String {
        guard let value else { return "" }
        return value.isEmpty ? "<w:\(name)/>" : "<w:\(name) w:val=\"\(value)\"/>"
    }

    private func rowFlagPackage(xml: String, styles: String? = nil) throws -> OOXMLPackage {
        var parts = ["word/document.xml": Data(xml.utf8), "customXml/synthetic.xml": Data("<marker>test</marker>".utf8)]
        if let styles { parts["word/styles.xml"] = Data(styles.utf8) }
        return try OOXMLPackage(data: OOXMLPackage.createArchive(parts: parts))
    }

    @Test("Header text is resolved through the section relationship")
    func headerFooterCatalogImportsVisibleText() throws {
        let package = try OOXMLPackage(data: fixtureDOCXWithImages())
        let catalog = try package.headerFooterCatalog()
        let header = try #require(catalog.first)
        #expect(header.sectionID == 0)
        #expect(header.region == .header)
        #expect(header.variant == .default)
        #expect(header.sourcePartPath == "word/header1.xml")
        #expect(header.attributedString.string == "КОЛОНТИТУЛЫ\n")
    }

    @Test("TextKit flows text through all columns before another physical page is needed")
    func textFlowsAcrossColumns() throws {
        let layout = OOXMLPageLayout(
            widthPoints: 500,
            heightPoints: 300,
            marginTopPoints: 20,
            marginRightPoints: 20,
            marginBottomPoints: 20,
            marginLeftPoints: 20,
            columnCount: 2,
            columnSpacingPoints: 20
        )
        let columns = layout.resolvedColumns
        #expect(columns.map(\.widthPoints) == [220, 220])

        let value = Array(repeating: "Legal paragraph with enough words to wrap.", count: 80)
            .joined(separator: " ")
        let storage = NSTextStorage(
            string: value,
            attributes: [.font: NSFont.systemFont(ofSize: 12)]
        )
        let manager = NSLayoutManager()
        storage.addLayoutManager(manager)
        let containers = columns.map {
            NSTextContainer(size: NSSize(width: $0.widthPoints, height: 260))
        }
        containers.forEach(manager.addTextContainer)
        containers.forEach { manager.ensureLayout(for: $0) }
        let first = manager.characterRange(
            forGlyphRange: manager.glyphRange(for: containers[0]),
            actualGlyphRange: nil
        )
        let second = manager.characterRange(
            forGlyphRange: manager.glyphRange(for: containers[1]),
            actualGlyphRange: nil
        )

        #expect(first.length > 0)
        #expect(second.length > 0)
        #expect(second.location == NSMaxRange(first))
    }

    @Test("numbering.xml projects multilevel counters, overrides, bullets and list indents")
    func numberingProjection() throws {
        let source = try fixtureDOCXWithNumbering()
        let package = try OOXMLPackage(data: source)
        let catalog = try package.numberingCatalog()
        #expect(catalog.levels.count == 3)

        let references = [
            OOXMLNumberingReference(numID: 42, level: 0),
            OOXMLNumberingReference(numID: 42, level: 1),
            OOXMLNumberingReference(numID: 42, level: 1),
            OOXMLNumberingReference(numID: 42, level: 0),
            OOXMLNumberingReference(numID: 42, level: 1),
            OOXMLNumberingReference(numID: 43, level: 0)
        ]
        #expect(catalog.markers(for: references) == ["5.", "5.a)", "5.b)", "6.", "6.a)", "•"])

        let text = "Alpha\nBeta\nGap\nGamma\nDelta\nEpsilon\nBullet\n"
        let projection = try package.editorProjection(from: NSAttributedString(string: text))
        #expect(projection.attributedString.string == text)
        #expect(projection.attributedString.attribute(.ooxmlNumberingID, at: 0, effectiveRange: nil) as? Int == 42)
        #expect(projection.attributedString.attribute(.ooxmlNumberingLevel, at: 6, effectiveRange: nil) as? Int == 1)
        #expect(projection.attributedString.attribute(.ooxmlNumberingID, at: 11, effectiveRange: nil) == nil)
        let firstStyle = try #require(
            projection.attributedString.attribute(.paragraphStyle, at: 0, effectiveRange: nil)
                as? NSParagraphStyle
        )
        #expect(firstStyle.headIndent == 36)
        #expect(firstStyle.firstLineHeadIndent == 36)
        #expect(firstStyle.tabStops.contains { $0.location == 36 })

        let edited = NSMutableAttributedString(attributedString: projection.attributedString)
        edited.replaceCharacters(in: NSRange(location: 0, length: 5), with: "Changed")
        let saved = try package.applying(
            original: OOXMLEditorSnapshot(attributedString: projection.attributedString),
            edited: OOXMLEditorSnapshot(attributedString: edited)
        )
        let updated = try OOXMLPackage(data: saved)
        #expect(updated.parts["word/numbering.xml"] == package.parts["word/numbering.xml"])
        let xml = String(decoding: try #require(updated.parts[OOXMLPackage.mainDocumentPath]), as: UTF8.self)
        #expect(xml.contains("<w:numId w:val=\"42\""))

        let disabled = NSMutableAttributedString(attributedString: projection.attributedString)
        disabled.addAttribute(.ooxmlNumberingID, value: 0, range: NSRange(location: 0, length: 6))
        disabled.addAttribute(.ooxmlNumberingLevel, value: 0, range: NSRange(location: 0, length: 6))
        let disabledData = try package.applying(
            original: OOXMLEditorSnapshot(attributedString: projection.attributedString),
            edited: OOXMLEditorSnapshot(attributedString: disabled)
        )
        let disabledPackage = try OOXMLPackage(data: disabledData)
        let disabledXML = String(
            decoding: try #require(disabledPackage.parts[OOXMLPackage.mainDocumentPath]),
            as: UTF8.self
        )
        let disabledDocument = try XMLDocument(xmlString: disabledXML)
        #expect(try disabledDocument.nodes(
            forXPath: "//*[local-name()='p'][1]/*[local-name()='pPr']/*[local-name()='numPr']/*[local-name()='numId' and @*[local-name()='val']='0']"
        ).count == 1)
    }

    @Test("Applying a list to a document without numbering creates a native numbering part")
    func createsNumberingPartOnDemand() throws {
        let source = try fixtureDOCXParagraphs(["First", "Second"])
        let package = try OOXMLPackage(data: source)
        let catalog = try package.numberingCatalog()
        let bullet = try #require(catalog.levels.first { $0.level == 0 && $0.numberFormat == "bullet" })
        let projection = try package.editorProjection(
            from: NSAttributedString(string: "First\nSecond\n")
        )
        let edited = NSMutableAttributedString(attributedString: projection.attributedString)
        edited.addAttribute(.ooxmlNumberingID, value: bullet.numID, range: NSRange(location: 0, length: 6))
        edited.addAttribute(.ooxmlNumberingLevel, value: 0, range: NSRange(location: 0, length: 6))

        let data = try package.applying(
            original: OOXMLEditorSnapshot(attributedString: projection.attributedString),
            edited: OOXMLEditorSnapshot(attributedString: edited)
        )
        let updated = try OOXMLPackage(data: data)
        let numbering = try XMLDocument(
            data: try #require(updated.parts["word/numbering.xml"]),
            options: [.nodePreserveAll]
        )
        #expect(try numbering.nodes(
            forXPath: "//*[local-name()='num' and @*[local-name()='numId']='\(bullet.numID)']"
        ).count == 1)
        let relationships = String(
            decoding: try #require(updated.parts["word/_rels/document.xml.rels"]),
            as: UTF8.self
        )
        let contentTypes = String(
            decoding: try #require(updated.parts["[Content_Types].xml"]),
            as: UTF8.self
        )
        #expect(relationships.contains("/numbering"))
        #expect(contentTypes.contains("/word/numbering.xml"))
        #expect(updated.compatibilityReport(editorText: "First\nSecond\n").mode == .lossless)
    }

    @Test("OOXML tables project native cells, spans, borders, fill and editable text")
    func tableProjectionAndCellEdit() throws {
        let source = try fixtureDOCXWithTable()
        let package = try OOXMLPackage(data: source)
        let catalog = try package.tableCatalog()
        let table = try #require(catalog.tables.first)
        #expect(table.columnWidthsPoints == [50, 100])
        #expect(table.rowCount == 3)
        #expect(table.cells.count == 4)
        #expect(table.layoutMode == .fixed)
        #expect(table.alignment == .center)
        #expect(abs(table.widthPoints - table.availableWidthPoints * 0.8) < 0.01)
        #expect(table.rows.first?.heightPoints == 30)
        #expect(table.rows.first?.heightRule == .exact)
        #expect(table.rows.first?.preventsPageBreak == true)
        #expect(table.rows.first?.repeatsAsHeader == true)
        let horizontal = try #require(table.cells.first { $0.row == 0 })
        #expect(horizontal.columnSpan == 2)
        #expect(horizontal.widthPoints == 150)
        #expect(horizontal.fillRGB == "D9EAF7")
        #expect(horizontal.borders.compactMap { $0 }.allSatisfy { $0.widthPoints == 0.5 })
        #expect(horizontal.marginsPoints == [5.4, 0, 5.4, 0])
        #expect(horizontal.verticalAlignment == .center)
        let vertical = try #require(table.cells.first { $0.row == 1 && $0.column == 0 })
        #expect(vertical.rowSpan == 2)
        #expect(vertical.paragraphIndices == [2, 4])
        #expect(vertical.segments.count == 2)
        #expect(vertical.segments.map(\.row) == [1, 2])
        #expect(vertical.segments.map(\.paragraphIndices) == [[2], [4]])

        let text = "Before\nA1\nB1\nB2\n\nC2\nAfter\n"
        let projection = try package.editorProjection(from: NSAttributedString(string: text))
        let cellStyle = try #require(
            projection.attributedString.attribute(.paragraphStyle, at: 7, effectiveRange: nil)
                as? NSParagraphStyle
        )
        let cellBlock = try #require(cellStyle.textBlocks.first as? NSTextTableBlock)
        #expect(projection.attributedString.attribute(.ooxmlTableID, at: 7, effectiveRange: nil) as? String == table.id)

        let verticalTopStyle = try #require(
            projection.attributedString.attribute(.paragraphStyle, at: 10, effectiveRange: nil)
                as? NSParagraphStyle
        )
        let verticalContinuationStyle = try #require(
            projection.attributedString.attribute(.paragraphStyle, at: 16, effectiveRange: nil)
                as? NSParagraphStyle
        )
        let verticalTopBlock = try #require(
            verticalTopStyle.textBlocks.first as? NSTextTableBlock
        )
        let verticalContinuationBlock = try #require(
            verticalContinuationStyle.textBlocks.first as? NSTextTableBlock
        )
        #expect(verticalTopBlock !== verticalContinuationBlock)
        #expect(verticalTopBlock.startingRow == 1)
        #expect(verticalContinuationBlock.startingRow == 2)
        #expect(verticalTopBlock.rowSpan == 1)
        #expect(verticalContinuationBlock.rowSpan == 1)

        // Selection overlays must use the table block bounds, not the glyph
        // bounds: an exact-height row can be much taller than its text.
        let storage = NSTextStorage(attributedString: projection.attributedString)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 500, height: 1_000))
        storage.addLayoutManager(layoutManager)
        layoutManager.addTextContainer(container)
        layoutManager.ensureLayout(for: container)
        let glyphRange = layoutManager.glyphRange(
            forCharacterRange: NSRange(location: 7, length: 2),
            actualCharacterRange: nil
        )
        var effectiveRange = NSRange()
        let cellBounds = layoutManager.boundsRect(
            for: cellBlock,
            at: glyphRange.location,
            effectiveRange: &effectiveRange
        )
        let textBounds = layoutManager.boundingRect(forGlyphRange: glyphRange, in: container)
        #expect(cellBounds.height >= 30)
        #expect(cellBounds.height > textBounds.height)

        let edited = NSMutableAttributedString(attributedString: projection.attributedString)
        let b2Range = (edited.string as NSString).range(of: "B2")
        edited.replaceCharacters(in: b2Range, with: "B2 edited")
        let saved = try package.applying(
            original: OOXMLEditorSnapshot(attributedString: projection.attributedString),
            edited: OOXMLEditorSnapshot(attributedString: edited)
        )
        let updated = try OOXMLPackage(data: saved)
        let xml = String(decoding: try #require(updated.parts[OOXMLPackage.mainDocumentPath]), as: UTF8.self)
        #expect(xml.contains("B2 edited"))
        #expect(xml.contains("<w:gridSpan w:val=\"2\""))
        #expect(xml.contains("<w:vMerge w:val=\"restart\""))
        #expect(updated.compatibilityReport(editorText: edited.string).mode == .lossless)

        let imported = try NSAttributedString(
            data: source,
            options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
            documentAttributes: nil
        )
        let normalized = try package.editorProjection(from: imported)
        #expect(!normalized.attributedString.string.contains("A 1"))
        #expect(package.compatibilityReport(editorContent: normalized.attributedString).mode == .lossless)
    }

    @Test("Table insertion creates native WordprocessingML rows and cells")
    func insertsNativeTable() throws {
        let package = try OOXMLPackage(data: fixtureDOCX(textRuns: ["Hello"]))
        let data = try package.insertingTable(
            rows: 2,
            columns: 3,
            atEditorUTF16Location: 5,
            editorText: "Hello\n"
        )
        let updated = try OOXMLPackage(data: data)
        let table = try #require(updated.tableCatalog().tables.first)
        #expect(table.rowCount == 2)
        #expect(table.columnWidthsPoints.count == 3)
        #expect(table.cells.count == 6)

        let xml = try XMLDocument(
            data: #require(updated.parts[OOXMLPackage.mainDocumentPath]),
            options: [.nodePreserveAll]
        )
        #expect(try xml.nodes(forXPath: "//*[local-name()='tbl']").count == 1)
        #expect(try xml.nodes(forXPath: "//*[local-name()='tr']").count == 2)
        #expect(try xml.nodes(forXPath: "//*[local-name()='tc']").count == 6)
        #expect(updated.compatibilityReport(editorText: "Hello\n\n\n\n\n\n\n").mode == .lossless)

        let imported = try NSAttributedString(
            data: data,
            options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
            documentAttributes: nil
        )
        let projection = try updated.editorProjection(from: imported)
        #expect(projection.attributedString.string.contains("Hello"))
    }

    @Test("Rectangular OOXML tables support safe row and column edits")
    func editsNativeTableStructure() throws {
        let original = try OOXMLPackage(data: fixtureDOCX(textRuns: ["Hello"]))
        var data = try original.insertingTable(
            rows: 2,
            columns: 3,
            atEditorUTF16Location: 5,
            editorText: "Hello\n"
        )
        var package = try OOXMLPackage(data: data)
        let initial = try #require(package.tableCatalog().tables.first)
        let initialWidth = initial.columnWidthsPoints.reduce(0, +)

        data = try package.resizingTableColumn(
            tableID: initial.id,
            boundaryAfterColumn: 0,
            deltaPoints: 12
        )
        package = try OOXMLPackage(data: data)
        let resized = try #require(package.tableCatalog().tables.first)
        #expect(abs(resized.columnWidthsPoints[0] - initial.columnWidthsPoints[0] - 12) < 0.01)
        #expect(abs(resized.columnWidthsPoints[1] - initial.columnWidthsPoints[1] + 12) < 0.01)
        #expect(abs(resized.columnWidthsPoints.reduce(0, +) - initialWidth) < 0.01)

        data = try package.editingTableStructure(
            tableID: initial.id,
            row: 0,
            column: 1,
            edit: .insertRowAfter
        )
        package = try OOXMLPackage(data: data)
        var table = try #require(package.tableCatalog().tables.first)
        #expect(table.rowCount == 3)
        #expect(table.cells.count == 9)

        data = try package.editingTableStructure(
            tableID: table.id,
            row: 1,
            column: 1,
            edit: .insertColumnBefore
        )
        package = try OOXMLPackage(data: data)
        table = try #require(package.tableCatalog().tables.first)
        #expect(table.columnWidthsPoints.count == 4)
        #expect(table.cells.count == 12)
        #expect(abs(table.columnWidthsPoints.reduce(0, +) - initialWidth) < 0.01)

        data = try package.editingTableStructure(
            tableID: table.id,
            row: 1,
            column: 1,
            edit: .deleteRow
        )
        package = try OOXMLPackage(data: data)
        table = try #require(package.tableCatalog().tables.first)
        #expect(table.rowCount == 2)

        data = try package.editingTableStructure(
            tableID: table.id,
            row: 0,
            column: 1,
            edit: .deleteColumn
        )
        package = try OOXMLPackage(data: data)
        table = try #require(package.tableCatalog().tables.first)
        #expect(table.columnWidthsPoints.count == 3)
        #expect(table.cells.count == 6)
        #expect(abs(table.columnWidthsPoints.reduce(0, +) - initialWidth) < 0.01)
    }

    @Test("Row and column edits preserve horizontal gridSpan merges")
    func editsTableWithHorizontalMerge() throws {
        let original = try OOXMLPackage(data: fixtureDOCX(textRuns: ["Hello"]))
        var data = try original.insertingTable(
            rows: 2,
            columns: 3,
            atEditorUTF16Location: 5,
            editorText: "Hello\n"
        )
        var package = try OOXMLPackage(data: data)
        let xml = try XMLDocument(
            data: #require(package.parts[OOXMLPackage.mainDocumentPath]),
            options: [.nodePreserveAll]
        )
        let rows = try xml.nodes(forXPath: "//*[local-name()='tbl']/*[local-name()='tr']")
            .compactMap { $0 as? XMLElement }
        let secondRowCells = try rows[1].nodes(forXPath: "./*[local-name()='tc']")
            .compactMap { $0 as? XMLElement }
        let properties = try #require(secondRowCells[1].children?.compactMap { $0 as? XMLElement }
            .first { $0.localName == "tcPr" || $0.name?.hasSuffix(":tcPr") == true })
        let span = XMLElement(name: "w:gridSpan")
        span.addAttribute(XMLNode.attribute(withName: "w:val", stringValue: "2") as! XMLNode)
        properties.addChild(span)
        secondRowCells[2].detach()
        data = try package.dataByUpdatingParts(updating: [
            OOXMLPackage.mainDocumentPath: xml.xmlData(options: [.nodePreserveAll])
        ])
        package = try OOXMLPackage(data: data)
        var table = try #require(package.tableCatalog().tables.first)
        #expect(table.cells.first { $0.row == 1 && $0.column == 1 }?.columnSpan == 2)

        data = try package.editingTableStructure(
            tableID: table.id,
            row: 1,
            column: 1,
            edit: .insertRowAfter
        )
        package = try OOXMLPackage(data: data)
        table = try #require(package.tableCatalog().tables.first)
        #expect(table.rowCount == 3)
        #expect(table.cells.first { $0.row == 2 && $0.column == 1 }?.columnSpan == 2)

        data = try package.editingTableStructure(
            tableID: table.id,
            row: 1,
            column: 1,
            edit: .insertColumnBefore
        )
        package = try OOXMLPackage(data: data)
        table = try #require(package.tableCatalog().tables.first)
        #expect(table.columnWidthsPoints.count == 4)
        #expect(table.cells.first { $0.row == 1 && $0.column == 2 }?.columnSpan == 2)
        #expect(table.cells.first { $0.row == 2 && $0.column == 2 }?.columnSpan == 2)

        data = try package.editingTableStructure(
            tableID: table.id,
            row: 1,
            column: 1,
            edit: .deleteColumn
        )
        package = try OOXMLPackage(data: data)
        table = try #require(package.tableCatalog().tables.first)
        #expect(table.columnWidthsPoints.count == 3)
        #expect(table.cells.first { $0.row == 1 && $0.column == 1 }?.columnSpan == 2)
    }

    @Test("Structural table edits reject vertical merges instead of guessing")
    func rejectsUnsafeVerticalMergeStructureEdit() throws {
        let package = try OOXMLPackage(data: fixtureDOCXWithTable())
        #expect(throws: OOXMLPackageError.unsupportedTableStructureEdit) {
            try package.editingTableStructure(
                tableID: "table-0",
                row: 0,
                column: 0,
                edit: .insertRowAfter
            )
        }
    }

    @Test("Rectangular cells merge and split through native gridSpan and vMerge")
    func mergesAndSplitsTableCells() throws {
        let original = try OOXMLPackage(data: fixtureDOCX(textRuns: ["Hello"]))
        var data = try original.insertingTable(
            rows: 2,
            columns: 3,
            atEditorUTF16Location: 5,
            editorText: "Hello\n"
        )
        var package = try OOXMLPackage(data: data)
        let sourceXML = try XMLDocument(
            data: #require(package.parts[OOXMLPackage.mainDocumentPath]),
            options: [.nodePreserveAll]
        )
        let cells = try sourceXML.nodes(forXPath: "//*[local-name()='tbl']/*[local-name()='tr']/*[local-name()='tc']")
            .compactMap { $0 as? XMLElement }
        for (index, cell) in cells.enumerated() {
            let paragraph = try #require(try cell.nodes(forXPath: "./*[local-name()='p']").first as? XMLElement)
            let run = XMLElement(name: "w:r")
            let text = XMLElement(name: "w:t", stringValue: "C\(index)")
            run.addChild(text)
            paragraph.addChild(run)
        }
        data = try package.dataByUpdatingParts(updating: [
            OOXMLPackage.mainDocumentPath: sourceXML.xmlData(options: [.nodePreserveAll])
        ])
        package = try OOXMLPackage(data: data)

        data = try package.mergingTableCells(
            tableID: "table-0",
            topRow: 0,
            leftColumn: 0,
            bottomRow: 1,
            rightColumn: 1
        )
        package = try OOXMLPackage(data: data)
        var table = try #require(package.tableCatalog().tables.first)
        let merged = try #require(table.cells.first { $0.row == 0 && $0.column == 0 })
        #expect(merged.columnSpan == 2)
        #expect(merged.rowSpan == 2)
        #expect(merged.segments.count == 2)
        #expect(merged.segments.map(\.row) == [0, 1])
        #expect(table.cells.count == 3)
        var xmlText = String(
            decoding: try #require(package.parts[OOXMLPackage.mainDocumentPath]),
            as: UTF8.self
        )
        #expect(xmlText.contains("<w:gridSpan"))
        #expect(xmlText.contains("<w:vMerge"))
        #expect(xmlText.contains("C0"))
        #expect(xmlText.contains("C1"))
        #expect(xmlText.contains("C3"))
        #expect(xmlText.contains("C4"))
        let importedMerged = try NSAttributedString(
            data: data,
            options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
            documentAttributes: nil
        )
        let mergedProjection = try package.editorProjection(from: importedMerged)
        #expect(mergedProjection.attributedString.string.contains("C0"))
        #expect(mergedProjection.attributedString.string.contains("C4"))

        data = try package.splittingTableCell(tableID: "table-0", row: 0, column: 0)
        package = try OOXMLPackage(data: data)
        table = try #require(package.tableCatalog().tables.first)
        #expect(table.cells.count == 6)
        #expect(table.cells.allSatisfy { $0.columnSpan == 1 && $0.rowSpan == 1 })
        xmlText = String(
            decoding: try #require(package.parts[OOXMLPackage.mainDocumentPath]),
            as: UTF8.self
        )
        #expect(!xmlText.contains("<w:gridSpan"))
        #expect(!xmlText.contains("<w:vMerge"))
        #expect(xmlText.contains("C0"))
        #expect(xmlText.contains("C1"))
        #expect(xmlText.contains("C3"))
        #expect(xmlText.contains("C4"))
    }

    @Test("Inserting an image creates media, relationship, content type and inline DrawingML")
    func insertInlineImage() throws {
        let source = try fixtureDOCX(textRuns: ["Hello"])
        let package = try OOXMLPackage(data: source)
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Y9Z1KkAAAAASUVORK5CYII=")!

        let result = try package.insertingInlineImage(
            data: png,
            fileExtension: "png",
            widthPoints: 120,
            heightPoints: 60,
            atEditorUTF16Location: 2,
            editorText: "Hello\n",
            name: "Evidence"
        )
        let updated = try OOXMLPackage(data: result)
        let images = try updated.imageCatalog()
        let xml = String(decoding: try #require(updated.parts[OOXMLPackage.mainDocumentPath]), as: UTF8.self)
        let rels = String(decoding: try #require(updated.parts["word/_rels/document.xml.rels"]), as: UTF8.self)
        let types = String(decoding: try #require(updated.parts["[Content_Types].xml"]), as: UTF8.self)

        #expect(images.count == 1)
        #expect(images[0].placement == .inline)
        #expect(abs(images[0].widthPoints - 120) < 0.01)
        #expect(updated.parts["word/media/image1.png"] == png)
        #expect(xml.contains("<wp:inline"))
        #expect(xml.contains("Evidence"))
        #expect(rels.contains("relationships/image"))
        #expect(types.contains("image/png"))
        let projection = try updated.editorProjection(from: NSAttributedString(string: "Hello\n"))
        #expect(projection.attributedString.string == "He\u{FFFC}llo\n")
    }

    @Test("Ruler writes only targeted indent axes, preserves XML order and refuses unsupported paragraph geometry")
    func strictRulerIndentDelta() throws {
        let baseline = try OOXMLPackage(data: fixtureDOCX(textRuns: ["Базовый текст"]))
        let key = OOXMLPackage.mainDocumentPath
        let ns = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let authored = """
        <w:document xmlns:w="\(ns)">
          <w:body>
            <w:p><w:pPr><w:spacing w:beforeLines="30" w:after="80" w:line="240" w:lineRule="auto"/><w:ind w:left="600" w:right="280" w:hanging="240"/><w:contextualSpacing/><w:jc w:val="left"/></w:pPr><w:r><w:t>Первый 👩🏽‍💻</w:t></w:r><w:r><w:t xml:space="preserve"> </w:t></w:r><w:r><w:t>абзац</w:t></w:r></w:p>
            <w:p><w:pPr><w:pStyle w:val="Body"/><w:spacing w:after="50"/><w:jc w:val="both"/></w:pPr><w:r><w:t>Стили</w:t></w:r></w:p>
          </w:body>
        </w:document>
        """
        let styles = """
        <w:styles xmlns:w="\(ns)">
          <w:style w:type="paragraph" w:styleId="Base"><w:pPr><w:ind w:left="160" w:right="130"/></w:pPr></w:style>
          <w:style w:type="paragraph" w:styleId="Body"><w:basedOn w:val="Base"/></w:style>
        </w:styles>
        """
        func package(_ main: String, rules: String = styles) throws -> OOXMLPackage {
            try OOXMLPackage(data: baseline.dataByUpdatingParts(updating: [
                key: Data(main.utf8), "word/styles.xml": Data(rules.utf8)
            ]))
        }
        let source = try package(authored)
        let old = OOXMLParagraphIndent(left: 600, firstLine: -240, right: 280)
        let new = OOXMLParagraphIndent(left: 600, firstLine: 160, right: 280)
        let changed = try OOXMLPackage(data: source.changingRulerIndents(
            paragraphs: [0], expectedText: ["Первый 👩🏽‍💻 абзац"], from: old, to: new))
        let main = try #require(changed.parts[key])
        let doc = try XMLDocument(data: main, options: [.nodeLoadExternalEntitiesNever])
        let ind = try #require(try doc.nodes(forXPath: "//*[local-name()='ind']").first as? XMLElement)
        #expect(ind.attribute(forLocalName: "left", uri: ns)?.stringValue == "600")
        #expect(ind.attribute(forLocalName: "right", uri: ns)?.stringValue == "280")
        #expect(ind.attribute(forLocalName: "firstLine", uri: ns)?.stringValue == "160")
        #expect(ind.attribute(forLocalName: "hanging", uri: ns) == nil)
        #expect(try OOXMLDocumentXML(data: main).paragraphTexts == ["Первый 👩🏽‍💻 абзац", "Стили"])
        let spacing = try #require(try doc.nodes(forXPath: "//*[local-name()='spacing']").first as? XMLElement)
        #expect(spacing.attribute(forLocalName: "beforeLines", uri: ns)?.stringValue == "30")
        #expect(changed.parts.filter { $0.key != key } == source.parts.filter { $0.key != key })
        #expect(try changed.changingRulerIndents(paragraphs: [0], expectedText: ["Первый 👩🏽‍💻 абзац"],
                                                 from: new, to: new) == changed.originalData)

        let inherited = try OOXMLPackage(data: source.changingRulerIndents(
            paragraphs: [1], expectedText: ["Стили"], from: .init(left: 160, firstLine: 0, right: 130),
            to: .init(left: 160, firstLine: 0, right: 260)))
        let xml = try XMLDocument(data: #require(inherited.parts[key]), options: [.nodeLoadExternalEntitiesNever])
        let properties = try #require(try xml.nodes(forXPath: "//*[local-name()='pPr']").last as? XMLElement)
        #expect(properties.children?.compactMap { ($0 as? XMLElement)?.localName } == ["pStyle","spacing","ind","jc"])
        let inheritedInd = try #require(properties.elements(forLocalName: "ind", uri: ns).first)
        #expect(inheritedInd.attributes?.compactMap(\.localName) == ["right"])
        #expect(inherited.parts["word/styles.xml"] == source.parts["word/styles.xml"])

        let blocked = [
            authored.replacingOccurrences(of: #"w:left="600""#, with: #"w:left="600" w:leftChars="900""#),
            authored.replacingOccurrences(of: "<w:contextualSpacing/>", with: "<w:mirrorIndents/>"),
            authored.replacingOccurrences(of: "<w:r><w:t>Первый", with: #"<w:r><w:fldChar w:fldCharType="begin"/><w:t>Первый"#),
        ]
        for body in blocked {
            let item = try package(body)
            #expect(throws: OOXMLPackageError.unsafeStructuralParagraphEdit) {
                try item.changingRulerIndents(paragraphs: [0], expectedText: ["Первый 👩🏽‍💻 абзац"], from: old, to: new)
            }
        }
        #expect(throws: OOXMLPackageError.unsafeStructuralParagraphEdit) {
            try source.changingRulerIndents(paragraphs: [1], expectedText: ["stale"], from: old, to: new)
        }
    }

    @Test("One ruler batch checks distinct baselines atomically and leaves opaque rows untouched")
    func mixedRulerBatchUsesPerParagraphBaselines() throws {
        let baseline = try OOXMLPackage(data: fixtureDOCX(textRuns: ["ALFA"]))
        let main = OOXMLPackage.mainDocumentPath
        let ns = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let authored = """
        <w:document xmlns:w="\(ns)"><w:body>
        <w:p><w:pPr><w:spacing w:beforeLines="30"/><w:ind w:left="100" w:right="200" w:firstLine="80"/></w:pPr><w:r><w:t>ALFA</w:t></w:r></w:p>
        <w:p><w:pPr><w:ind w:left="430" w:right="200" w:hanging="160"/></w:pPr><w:r><w:t>BETA 👩🏽‍💻</w:t></w:r></w:p>
        <w:p><w:bookmarkStart w:id="0" w:name="opaque"/><w:r><w:t>PROTECTED</w:t></w:r><w:bookmarkEnd w:id="0"/></w:p>
        </w:body></w:document>
        """
        let source = try OOXMLPackage(data: baseline.dataByUpdatingParts(updating: [main: Data(authored.utf8)]))
        let first = OOXMLRulerIndentChange(paragraphIndex: 0, expectedText: "ALFA",
            before: .init(left: 100, firstLine: 80, right: 200), after: .init(left: 100, firstLine: 120, right: 200))
        let second = OOXMLRulerIndentChange(paragraphIndex: 1, expectedText: "BETA 👩🏽‍💻",
            before: .init(left: 430, firstLine: -160, right: 200), after: .init(left: 430, firstLine: -120, right: 200))
        let edited = try OOXMLPackage(data: source.changingRulerIndents([first, second]))
        let xml = try #require(edited.parts[main])
        #expect(try OOXMLDocumentXML(data: xml).paragraphTexts == ["ALFA", "BETA 👩🏽‍💻", "PROTECTED"])
        let doc = try XMLDocument(data: xml)
        let exact = try doc.nodes(forXPath: "//*[local-name()='ind']").compactMap { $0 as? XMLElement }
        #expect(exact[0].attribute(forLocalName: "firstLine", uri: ns)?.stringValue == "120")
        #expect(exact[1].attribute(forLocalName: "hanging", uri: ns)?.stringValue == "120")
        #expect(exact.allSatisfy { $0.attribute(forLocalName: "right", uri: ns)?.stringValue == "200" })
        let untouched = try #require(doc.nodes(forXPath: "//*[local-name()='bookmarkStart']").first?.parent)
        let before = try XMLDocument(data: Data(authored.utf8))
        let opaque = try #require(before.nodes(forXPath: "//*[local-name()='bookmarkStart']").first?.parent)
        #expect(untouched.xmlString == opaque.xmlString)
        #expect(edited.parts.filter { $0.key != main } == source.parts.filter { $0.key != main })

        let zero = OOXMLParagraphIndent(left: 0, firstLine: 0, right: 0)
        let blocked = OOXMLRulerIndentChange(paragraphIndex: 2, expectedText: "PROTECTED", before: zero, after: zero)
        let stale = OOXMLRulerIndentChange(paragraphIndex: 1, expectedText: "BETA 👩🏽‍💻", before: zero, after: second.after)
        #expect(throws: OOXMLPackageError.unsafeStructuralParagraphEdit) { try source.changingRulerIndents([first, second, blocked]) }
        #expect(throws: OOXMLPackageError.unsafeStructuralParagraphEdit) { try source.changingRulerIndents([first, stale]) }
        #expect(throws: OOXMLPackageError.unsafeStructuralParagraphEdit) { try source.changingRulerIndents([first, first]) }
        #expect(source.parts[main] == Data(authored.utf8))
    }

    @Test("Regenerated paragraph properties follow Word schema order without disturbing an unchanged paragraph")
    func generatedParagraphPropertiesHaveWordOrder() throws {
        let baseline = try OOXMLPackage(data: fixtureDOCX(textRuns: ["ALFA"]))
        let main = OOXMLPackage.mainDocumentPath
        let ns = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        let authored = """
        <w:document xmlns:w="\(ns)"><w:body>
        <w:p><w:pPr><w:keepNext/><w:spacing w:beforeLines="30"/></w:pPr><w:r><w:t>ALFA</w:t></w:r></w:p>
        </w:body></w:document>
        """
        let source = try OOXMLPackage(data: baseline.dataByUpdatingParts(updating: [main: Data(authored.utf8)]))
        let original = OOXMLEditorSnapshot(attributedString: NSAttributedString(string: "ALFA\n"))
        let text = NSMutableAttributedString(string: "ALFA\n\nBETA 👩🏽‍💻")
        let style = NSMutableParagraphStyle()
        style.tabStops = [NSTextTab(textAlignment: .left, location: 28, options: [:])]
        style.paragraphSpacingBefore = 4
        style.headIndent = 20
        style.firstLineHeadIndent = 23
        style.alignment = .right
        text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 5, length: text.length - 5))
        let changed = try OOXMLPackage(data: source.applying(original: original, edited: .init(attributedString: text)))
        let xml = try #require(changed.parts[main])
        #expect(try OOXMLDocumentXML(data: xml).paragraphTexts == ["ALFA", "", "BETA 👩🏽‍💻"])
        let document = try XMLDocument(data: xml)
        let props = try document.nodes(forXPath: "//*[local-name()='pPr']").compactMap { $0 as? XMLElement }
        let orders = props.map { $0.children?.compactMap { ($0 as? XMLElement)?.localName } ?? [] }
        #expect(orders == [["keepNext", "spacing"], ["keepNext", "tabs", "spacing", "ind", "jc"],
                           ["keepNext", "tabs", "spacing", "ind", "jc"]])
        #expect(props.first?.elements(forLocalName: "spacing", uri: ns).first?
            .attribute(forLocalName: "beforeLines", uri: ns)?.stringValue == "30")
        #expect(changed.parts.filter { $0.key != main } == source.parts.filter { $0.key != main })
    }

    @Test("Inline asymmetric crop and reset preserve source bytes, shared drawing, geometry and text")
    func inlinePictureCropAndReset() throws {
        let start = try OOXMLPackage(data: fixtureDOCX(textRuns: ["Слева", " ", "Справа"]))
        // A genuine 8×8 RGB PNG: red/green upper quadrants; blue/yellow
        // lower quadrants. Read actual cropped raster pixels, not XML alone.
        let png = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAHElEQVR4nGP4z8AARwz/cSAKJZB5//8zwBEVJQC2jU+xpR5PuwAAAABJRU5ErkJggg=="))
        let a = try OOXMLPackage(data: start.insertingInlineImage(data: png, fileExtension: "png",
            widthPoints: 80, heightPoints: 40, atEditorUTF16Location: 6, editorText: "Слева Справа\n", name: "Alpha"))
        let b = try OOXMLPackage(data: a.insertingInlineImage(data: png, fileExtension: "png",
            widthPoints: 50, heightPoints: 28, atEditorUTF16Location: 13, editorText: "Слева \u{FFFC}Справа\n", name: "Beta"))
        let key = OOXMLPackage.mainDocumentPath
        let text = String(decoding: try #require(b.parts[key]), as: UTF8.self)
        let items = try b.imageCatalog()
        let main = text.replacingOccurrences(of: #"embed="\#(items[1].relationshipID)""#,
                                             with: #"embed="\#(items[0].relationshipID)""#)
        func package(_ xml: String) throws -> OOXMLPackage {
            try OOXMLPackage(data: b.dataByUpdatingParts(updating: [key: Data(xml.utf8)]))
        }
        let source = try package(main)
        let originals = try source.imageCatalog()
        let original = originals[0]
        #expect(original.crop == .zero && originals[1].crop == .zero)
        #expect(original.mediaPath == originals[1].mediaPath)
        let crop = OOXMLPictureCrop(left: 50000, top: 50000, right: 0, bottom: 0)
        let updated = try OOXMLPackage(data: source.croppingInlineImage(id: original.id, crop: crop))
        let cropped = try updated.imageCatalog()
        #expect(cropped[0].crop == crop && cropped[0].canEditCrop)
        #expect(!cropped[0].canEditPagePosition)
        #expect(cropped[1] == originals[1])
        #expect(cropped[0].widthPoints == 80 && cropped[0].heightPoints == 40)
        #expect(cropped[0].imageData == png && cropped[0].id == original.id)
        #expect(updated.parts.filter { $0.key != key } == source.parts.filter { $0.key != key })
        #expect(try updated.croppingInlineImage(id: original.id, crop: crop) == updated.originalData)

        let raster = try #require(OOXMLPictureCrop.raster(from: png))
        let roi = try #require(crop.croppedRaster(raster))
        #expect(roi.width == 4 && roi.height == 4)
        let measured = try #require(NSBitmapImageRep(cgImage: roi).colorAt(x: 2, y: 2)?.usingColorSpace(.deviceRGB))
        #expect(measured.redComponent > 0.9 && measured.greenComponent > 0.9 && measured.blueComponent < 0.1)

        let reset = try OOXMLPackage(data: updated.croppingInlineImage(id: original.id, crop: .zero))
        #expect(try reset.imageCatalog() == originals)
        #expect(reset.parts.filter { $0.key != key } == source.parts.filter { $0.key != key })
        #expect(!String(decoding: try #require(reset.parts[key]), as: UTF8.self).contains("srcRect"))

        let preciseXML = String(decoding: try #require(updated.parts[key]), as: UTF8.self)
            .replacingOccurrences(of: "'", with: "\"")
            .replacingOccurrences(of: #"l="50000""#, with: #"l="50.0000%""#)
        try #require(preciseXML.contains("50.0000%"))
        let precise = try package(preciseXML)
        #expect(try precise.imageCatalog().first?.crop == crop)
        #expect(try precise.croppingInlineImage(id: original.id, crop: crop) == precise.originalData)
        let changed = try OOXMLPackage(data: precise.croppingInlineImage(
            id: original.id, crop: .init(left: 50000, top: 0, right: 12500, bottom: 0)))
        let changedXML = try XMLDocument(data: #require(changed.parts[key]), options: [.nodeLoadExternalEntitiesNever])
        let rect = try #require(try changedXML.nodes(forXPath: "//*[local-name()='srcRect']").first as? XMLElement)
        #expect(rect.attribute(forName: "l")?.stringValue == "50.0000%")


        for malformed in [
            preciseXML.replacingOccurrences(of: "50.0000%", with: "-1000"),
            preciseXML.replacingOccurrences(of: "50.0000%", with: "50.0001%"),
            preciseXML.replacingOccurrences(of: #"l="50.0000%""#, with: #"l="50000" r="50000""#),
            preciseXML.replacingOccurrences(of: #"l="50.0000%""#, with: #"l="50000" bogus="1""#),
            preciseXML.replacingOccurrences(of: "<a:xfrm>", with: #"<a:xfrm rot="60000">"#)
        ] {
            let item = try package(malformed)
            let descriptor = try #require(try item.imageCatalog().first)
            #expect(descriptor.crop == nil && descriptor.hasUnsupportedInlineCrop)
            #expect(throws: OOXMLPackageError.unsafeDrawingEdit) {
                try item.croppingInlineImage(id: original.id, crop: .zero)
            }
        }
        #expect(throws: OOXMLPackageError.unsafeDrawingEdit) {
            try source.croppingInlineImage(id: original.id, crop: .init(left: Int.max, top: 0, right: 1, bottom: 0))
        }
    }

    @Test("Inline image position counts authored breaks, tabs, graphemes and split-run spaces")
    func inlineImageCaretIsExact() throws {
        let input = try fixtureDOCX(
            textRuns: ["ВВОДНАЯ 👩🏽‍💻", " ", "Before"],
            extraBody: """
            <w:r><w:rPr><w:b/></w:rPr><w:br w:type="page"/><w:t>LEFT</w:t><w:tab/><w:t>RIGHT</w:t></w:r>
            """
        )
        let package = try OOXMLPackage(data: input)
        let text = "ВВОДНАЯ 👩🏽‍💻 Before\u{000C}LEFT\tRIGHT"
        let offset = (text as NSString).range(of: "RIGHT").location
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Y9Z1KkAAAAASUVORK5CYII=")!
        let data = try package.insertingInlineImage(
            data: png, fileExtension: "png", widthPoints: 64, heightPoints: 32, atEditorUTF16Location: offset,
            editorText: text + "\n", name: "Synthetic proof"
        )
        let updated = try OOXMLPackage(data: data)
        let marker = "\u{FFFC}"
        let expected = (text as NSString).replacingCharacters(in: NSRange(location: offset, length: 0), with: marker)
        let main = try #require(updated.parts[OOXMLPackage.mainDocumentPath])
        #expect(try OOXMLDocumentXML(data: main).paragraphTexts.first?.utf16.elementsEqual(expected.utf16) == true)
        let projection = try updated.editorProjection(from: NSAttributedString(string: text + "\n"))
        #expect(projection.attributedString.string.utf16.elementsEqual((expected + "\n").utf16))
        #expect(projection.images.first?.editorUTF16Location == offset)
        #expect(projection.images.first?.imageData == png)
        let xml = try XMLDocument(data: main)
        #expect(try xml.nodes(forXPath: "//*[local-name()='br']/@*[local-name()='type']").first?.stringValue == "page")
        #expect(try xml.nodes(forXPath: "//*[local-name()='r'][./*[local-name()='t']='RIGHT']/*[local-name()='rPr']/*[local-name()='b']").count == 1)
        let interior = (text as NSString).range(of: "👩🏽‍💻").location + 1
        #expect(throws: OOXMLPackageError.unsafeStructuralParagraphEdit) {
            _ = try package.insertingInlineImage(
                data: png, fileExtension: "png", widthPoints: 64, heightPoints: 32,
                atEditorUTF16Location: interior, editorText: text + "\n"
            )
        }
    }

    @Test("Adjacent text edits and resizing do not touch the other image; shared media survives deletion")
    func inlineImageOperationsAreScoped() throws {
        let source = try OOXMLPackage(data: fixtureDOCX(textRuns: ["Before", " ", "middle", " ", "After"]))
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Y9Z1KkAAAAASUVORK5CYII=")!
        let text = "Before middle After"
        let first = try OOXMLPackage(data: source.insertingInlineImage(
            data: png, fileExtension: "png", widthPoints: 80, heightPoints: 40,
            atEditorUTF16Location: 7, editorText: text + "\n"
        ))
        let firstText = "Before \u{FFFC}middle After"
        let second = try OOXMLPackage(data: first.insertingInlineImage(
            data: png, fileExtension: "png", widthPoints: 54, heightPoints: 54,
            atEditorUTF16Location: (firstText as NSString).range(of: "After").location, editorText: firstText + "\n"
        ))
        let images = try second.imageCatalog()
        #expect(images.count == 2)
        let rescaled = try OOXMLPackage(data: second.updatingImage(id: images[0].id, widthPoints: 100, heightPoints: 50))
        let scaledImages = try rescaled.imageCatalog()
        #expect(scaledImages[0].widthPoints == 100)
        #expect(scaledImages[0].heightPoints == 50)
        #expect(scaledImages[1] == images[1])
        let projected = try rescaled.editorProjection(from: NSAttributedString(string: text + "\n")).attributedString
        let edit = NSMutableAttributedString(attributedString: projected)
        edit.replaceCharacters(in: (edit.string as NSString).range(of: "middle"), with: "edited")
        let updated = try OOXMLPackage(data: rescaled.applying(
            original: OOXMLEditorSnapshot(attributedString: projected),
            edited: OOXMLEditorSnapshot(attributedString: edit)
        ))
        let main = try #require(updated.parts[OOXMLPackage.mainDocumentPath])
        #expect(try OOXMLDocumentXML(data: main).paragraphTexts == ["Before \u{FFFC}edited \u{FFFC}After"])
        for path in ["word/_rels/document.xml.rels", "[Content_Types].xml", "word/media/image1.png", "word/media/image2.png"] {
            #expect(updated.parts[path] == rescaled.parts[path])
        }
        let sharedXML = String(decoding: main, as: UTF8.self)
            .replacingOccurrences(of: images[1].relationshipID, with: images[0].relationshipID)
        let shared = try OOXMLPackage(data: updated.dataByUpdatingParts(
            updating: [OOXMLPackage.mainDocumentPath: Data(sharedXML.utf8)]
        ))
        let ids = try shared.imageCatalog()
        #expect(ids.allSatisfy { $0.relationshipID == images[0].relationshipID })
        let removed = try OOXMLPackage(data: shared.removingImage(id: ids[0].id))
        let remaining = try #require(try removed.imageCatalog().first)
        #expect(remaining.id == ids[1].id)
        #expect(remaining.imageData == png)
        #expect(removed.parts["word/_rels/document.xml.rels"] == shared.parts["word/_rels/document.xml.rels"])
    }

    @Test("Inline insertion reserves DrawingML IDs already used by another story")
    func inlineImageIDsDoNotCollideWithHeader() throws {
        let baseline = try OOXMLPackage(data: fixtureDOCXWithImages())
        let oldMain = try #require(baseline.parts[OOXMLPackage.mainDocumentPath])
        let appended = String(decoding: oldMain, as: UTF8.self)
            .replacingOccurrences(of: "<w:sectPr>", with: "<w:p><w:r><w:t>Simple</w:t></w:r></w:p><w:sectPr>")
        let modified = try OOXMLPackage(data: baseline.dataByUpdatingParts(updating: [
            OOXMLPackage.mainDocumentPath: Data(appended.utf8)
        ]))
        let png = try #require(baseline.parts["word/media/image1.png"])
        let text = "Before\u{FFFC}After\nSimple\n"
        let offset = (text as NSString).range(of: "Simple").location
        let updated = try OOXMLPackage(data: modified.insertingInlineImage(
            data: png, fileExtension: "png", widthPoints: 64, heightPoints: 32,
            atEditorUTF16Location: offset, editorText: text
        ))
        let catalog = try updated.imageCatalog()
        #expect(catalog.count == 3)
        #expect(catalog.first(where: { $0.placement == .inline })?.id.split(separator: "#")[1] == "3")
        #expect(updated.parts["word/header1.xml"] == modified.parts["word/header1.xml"])
        #expect(updated.parts["word/_rels/header1.xml.rels"] == modified.parts["word/_rels/header1.xml.rels"])
    }

    @Test("Inline insertion refuses protected structures and a mismatched media format")
    func inlineImageRejectsUnsafeInput() throws {
        let initial = try OOXMLPackage(data: fixtureDOCX(
            textRuns: ["Before"], extraBody: "<w:fldSimple w:instr=\"DATE\"><w:r><w:t>Field</w:t></w:r></w:fldSimple>"
        ))
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Y9Z1KkAAAAASUVORK5CYII=")!
        #expect(throws: OOXMLPackageError.unsafeStructuralParagraphEdit) {
            _ = try initial.insertingInlineImage(
                data: png, fileExtension: "png", widthPoints: 80, heightPoints: 40,
                atEditorUTF16Location: 3, editorText: "BeforeField\n"
            )
        }
        #expect(throws: OOXMLPackageError.unsafeDrawingEdit) {
            _ = try initial.insertingInlineImage(
                data: png, fileExtension: "jpeg", widthPoints: 80, heightPoints: 40,
                atEditorUTF16Location: 3, editorText: "BeforeField\n"
            )
        }
    }

    @Test("Resize and move update DrawingML; replacement refuses corrupt or unsupported source")
    func updateFloatingImage() throws {
        let source = try fixtureDOCXWithImages()
        let package = try OOXMLPackage(data: source)
        let descriptor = try #require(try package.imageCatalog().first { $0.placement == .floating })
        let brokenPNG = Data([0x89, 0x50, 0x4E, 0x47])
        #expect(throws: OOXMLPackageError.unsafeDrawingEdit) {
            try package.updatingImage(id: descriptor.id, widthPoints: 300, heightPoints: 150,
                                      replacementData: brokenPNG)
        }
        let resized = try OOXMLPackage(data: package.updatingImage(
            id: descriptor.id, widthPoints: 300, heightPoints: 150
        ))
        let resizedDescriptor = try #require(try resized.imageCatalog().first { $0.id == descriptor.id })
        #expect(abs(resizedDescriptor.widthPoints - 300) < 0.01)
        #expect(abs(resizedDescriptor.heightPoints - 150) < 0.01)
        #expect(resized.parts["word/media/image1.png"] == package.parts["word/media/image1.png"])

        let movedData = try resized.movingFloatingImage(
            id: descriptor.id,
            pageXPoints: 50,
            pageYPoints: 70
        )
        let moved = try OOXMLPackage(data: movedData)
        let movedDescriptor = try #require(try moved.imageCatalog().first { $0.id == descriptor.id })
        #expect(abs((movedDescriptor.horizontalPosition?.offsetPoints ?? 0) - 50) < 0.01)
        #expect(abs((movedDescriptor.verticalPosition?.offsetPoints ?? 0) - 70) < 0.01)
        #expect(movedDescriptor.horizontalPosition?.relativeFrom == "page")
    }

    @Test("Replacing only one of two shared pictures preserves metadata, packed JPEG bytes and old relations")
    func replaceSharedPictureCopyOnWrite() throws {
        let start = try OOXMLPackage(data: fixtureDOCX(textRuns: ["ΑБ"]))
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Y9Z1KkAAAAASUVORK5CYII=")!
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 1,
            bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.setColor(.red, atX: 0, y: 0)
        bitmap.setColor(.green, atX: 1, y: 0)
        let jpeg = try #require(bitmap.representation(using: .jpeg, properties: [:]))
        let a = try OOXMLPackage(data: start.insertingInlineImage(data: png, fileExtension: "png",
            widthPoints: 60, heightPoints: 30, atEditorUTF16Location: 1, editorText: "ΑБ\n", name: "Alpha"))
        let original = try OOXMLPackage(data: a.insertingInlineImage(data: png, fileExtension: "png",
            widthPoints: 90, heightPoints: 45, atEditorUTF16Location: 3, editorText: "Α\u{FFFC}Б\n", name: "Beta"))
        let originalImages = try original.imageCatalog()
        #expect(originalImages.count == 2)
        let storyPath = OOXMLPackage.mainDocumentPath
        let relPath = "word/_rels/document.xml.rels"
        let story = String(decoding: try #require(original.parts[storyPath]), as: UTF8.self)
        let rels = String(decoding: try #require(original.parts[relPath]), as: UTF8.self)
        let targetA = originalImages[0].relationshipID
        let targetB = originalImages[1].relationshipID
        for sameID in [true, false] {
            var edits: [String: Data] = [:]
            if sameID {
                edits[storyPath] = Data(story.replacingOccurrences(of: "embed=\"\(targetB)\"", with: "embed=\"\(targetA)\"").utf8)
            } else {
                edits[relPath] = Data(rels.replacingOccurrences(of: "media/image2.png", with: "media/image1.png").utf8)
            }
            let source = try OOXMLPackage(data: original.dataByUpdatingParts(updating: edits))
            let items = try source.imageCatalog()
            let first = items[0], second = items[1]
            #expect(first.mediaPath == second.mediaPath)
            #expect((first.relationshipID == second.relationshipID) == sameID)
            let result = try OOXMLPackage(data: source.updatingImage(
                id: first.id, widthPoints: 60, heightPoints: 30, replacementData: jpeg
            ))
            let out = try result.imageCatalog()
            #expect(out.count == 2 && out[1] == second)
            #expect(out[0].name == "Alpha" && out[0].id.split(separator: "#")[1] == first.id.split(separator: "#")[1])
            #expect(out[0].relationshipID != first.relationshipID && out[0].relationshipID != second.relationshipID)
            #expect(out[0].widthPoints == 60 && out[0].heightPoints == 30)
            let replacementPath = try #require(out[0].mediaPath)
            #expect(replacementPath.hasSuffix(".jpeg"))
            #expect(out[0].imageData == jpeg && result.parts[replacementPath] == jpeg)
            #expect(result.parts["word/media/image1.png"] == png && result.parts["word/media/image2.png"] == png)
            let changes = Set([storyPath, relPath, "[Content_Types].xml"])
            let untouchedBefore = source.parts.filter { !changes.contains($0.key) }
            let untouchedAfter = result.parts.filter { !changes.contains($0.key) && $0.key != replacementPath }
            #expect(untouchedBefore == untouchedAfter)
            let manifest = try XMLDocument(data: #require(result.parts["[Content_Types].xml"]),
                                          options: [.nodeLoadExternalEntitiesNever])
            let entries = manifest.rootElement()?.children?.compactMap { $0 as? XMLElement } ?? []
            let override = entries.first { $0.localName == "Override"
                && $0.attribute(forName: "PartName")?.stringValue == "/" + replacementPath }
            let defaultEntry = entries.first { $0.localName == "Default"
                && $0.attribute(forName: "Extension")?.stringValue?.lowercased() == "jpeg" }
            #expect((override ?? defaultEntry)?.attribute(forName: "ContentType")?.stringValue == "image/jpeg")
            #expect(try result.updatingImage(id: out[0].id, widthPoints: 60, heightPoints: 30, replacementData: jpeg) == result.originalData)
            let dropped = try OOXMLPackage(data: source.removingImage(id: first.id))
            #expect(try dropped.imageCatalog().first?.imageData == png)
        }
    }

    @Test("Deleting a drawing removes only its unused relationship and media")
    func deleteImage() throws {
        let source = try fixtureDOCXWithImages()
        let package = try OOXMLPackage(data: source)
        let bodyImage = try #require(try package.imageCatalog().first { $0.placement == .floating })

        let result = try package.removingImage(id: bodyImage.id)
        let updated = try OOXMLPackage(data: result)
        let catalog = try updated.imageCatalog()
        let documentXML = String(decoding: try #require(updated.parts[OOXMLPackage.mainDocumentPath]), as: UTF8.self)
        let rels = String(decoding: try #require(updated.parts["word/_rels/document.xml.rels"]), as: UTF8.self)

        #expect(!catalog.contains { $0.id == bodyImage.id })
        #expect(catalog.contains { $0.placement == .headerInline })
        #expect(updated.parts["word/media/image1.png"] == nil)
        #expect(updated.parts["word/media/image2.png"] != nil)
        #expect(!documentXML.contains("Body image"))
        #expect(!rels.contains("rId5"))
    }

    private func floatingPreviewFixture(
        wrapXML: String, behind: String = "0", position: String = "page",
        verticalPosition: String = "page", rotation: String = "", hidden: Bool = false, mediaTarget: String? = nil
    ) throws -> OOXMLPackage {
        let baseline = try OOXMLPackage(data: fixtureDOCXWithImages())
        let source = try #require(baseline.parts[OOXMLPackage.mainDocumentPath])
        let shape = """
        <pic:spPr><a:xfrm\(rotation)><a:off x="0" y="0"/><a:ext cx="2540000" cy="1270000"/></a:xfrm>
        <a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr>
        """
        let start = """
        <wp:anchor distT="101600" distB="76200" distL="114300" distR="139700"
          simplePos="0" relativeHeight="91" behindDoc="\(behind)" hidden="\(hidden ? "1" : "0")"
          locked="0" layoutInCell="1" allowOverlap="1"><wp:simplePos x="0" y="0"/>
        """
        let xml = String(decoding: source, as: UTF8.self)
            .replacingOccurrences(of: "<wp:anchor distT=\"0\" distR=\"0\" distB=\"0\" distL=\"0\" behindDoc=\"0\">", with: start)
            .replacingOccurrences(of: "<wp:positionH relativeFrom=\"page\">", with: "<wp:positionH relativeFrom=\"\(position)\">")
            .replacingOccurrences(of: "<wp:positionV relativeFrom=\"page\">", with: "<wp:positionV relativeFrom=\"\(verticalPosition)\">")
            .replacingOccurrences(of: "<wp:wrapSquare wrapText=\"bothSides\"/>", with: wrapXML)
            .replacingOccurrences(of: "<a:graphicData>", with: "<a:graphicData uri=\"http://schemas.openxmlformats.org/drawingml/2006/picture\">")
            .replacingOccurrences(of: "</pic:blipFill></pic:pic>", with: "<a:stretch><a:fillRect/></a:stretch></pic:blipFill>\(shape)</pic:pic>")
        var parts = [OOXMLPackage.mainDocumentPath: Data(xml.utf8)]
        if let mediaTarget {
            let path = "word/_rels/document.xml.rels"
            let rels = String(decoding: try #require(baseline.parts[path]), as: UTF8.self)
            parts[path] = Data(rels.replacingOccurrences(of: "media/image1.png", with: mediaTarget).utf8)
        }
        return try OOXMLPackage(data: baseline.dataByUpdatingParts(updating: parts))
    }

    @Test("Floating import distinguishes explicit offsets, lexical behindDoc and child wrap distances")
    func fixedFloatingPreviewReadsWordGeometry() throws {
        let behind = try floatingPreviewFixture(wrapXML: "<wp:wrapNone/>", behind: "true", position: "margin")
        let image = try #require(try behind.imageCatalog().first { $0.placement == .floating })
        if case let .fixed(layout) = image.floatingImport {
            #expect(layout.horizontal.reference == .margin)
            #expect(layout.horizontal.points == 100)
            #expect(layout.vertical.reference == .page)
            #expect(layout.vertical.points == 200)
            #expect(layout.widthPoints == 200 && layout.heightPoints == 100)
            #expect(layout.stackOrder == 91 && layout.behindText && layout.allowsOverlap)
            #expect(layout.wrapping == .none)
        } else { Issue.record("Expected explicit geometry, got \(String(describing: image.floatingImport))") }

        let right = try floatingPreviewFixture(wrapXML: """
        <wp:wrapSquare wrapText="right" distT="76200" distB="127000" distL="76200" distR="304800"/>
        """)
        if case let .fixed(layout) = try right.imageCatalog().first?.floatingImport {
            #expect(layout.wrapping == .square(.right))
            #expect(layout.distances.top == 6 && layout.distances.bottom == 10)
            #expect(layout.distances.left == 6 && layout.distances.right == 24)
        } else { Issue.record("Expected right-side square wrapping") }

        let topBottom = try floatingPreviewFixture(wrapXML: "<wp:wrapTopAndBottom distT=\"76200\"/>")
        if case let .fixed(layout) = try topBottom.imageCatalog().first?.floatingImport {
            #expect(layout.wrapping == .topAndBottom)
            #expect(layout.distances.top == 6 && layout.distances.bottom == 6)
        } else { Issue.record("Expected top-and-bottom wrapping") }
    }

    @Test("The native Word default Square keeps its independent column/paragraph references")
    func floatingSquareUsesActualColumnAndParagraphReferences() throws {
        let doc = try floatingPreviewFixture(
            wrapXML: "<wp:wrapSquare wrapText=\"bothSides\" distL=\"114300\" distR=\"114300\"/>",
            position: "column", verticalPosition: "paragraph"
        )
        let item = try #require(try doc.imageCatalog().first)
        if case let .fixed(layout) = item.floatingImport {
            #expect(layout.followsParagraph)
            #expect(layout.horizontal.reference == .column)
            #expect(layout.vertical.reference == .paragraph)
            #expect(layout.horizontal.points == 100)
            #expect(layout.vertical.points == 200)
            #expect(layout.wrapping == .square(.bothSides))
            #expect(layout.distances.left == 9 && layout.distances.right == 9)
        } else { Issue.record("Expected recognized column/paragraph Square") }
        let text = try doc.editorProjection(from: NSAttributedString(string: "BeforeAfter\n")).attributedString
        let baseline = OOXMLEditorSnapshot(attributedString: text)
        #expect(try doc.applying(original: baseline, edited: baseline) == doc.originalData)
    }

    @Test("Mixed or unproven relative positions are never displayed as fixed geometry")
    func leavesOtherRelativeWrappingAlone() throws {
        let square = "<wp:wrapSquare wrapText=\"bothSides\"/>"
        let mixed = try floatingPreviewFixture(wrapXML: square, position: "margin", verticalPosition: "paragraph")
        let front = try floatingPreviewFixture(wrapXML: "<wp:wrapNone/>", position: "column", verticalPosition: "paragraph")
        let oneSided = try floatingPreviewFixture(
            wrapXML: "<wp:wrapSquare wrapText=\"right\"/>", position: "column", verticalPosition: "paragraph"
        )
        #expect(try mixed.imageCatalog().first?.floatingImport == .preserved(.position))
        #expect(try front.imageCatalog().first?.floatingImport == .preserved(.wrapping))
        #expect(try oneSided.imageCatalog().first?.floatingImport == .preserved(.wrapping))
    }

    @Test("Unshown floating drawing modes and hidden drawings preserve their source package")
    func unsupportedFloatingPreviewsPreserveSourceArchive() throws {
        let relative = try floatingPreviewFixture(wrapXML: "<wp:wrapNone/>", position: "character")
        let rotated = try floatingPreviewFixture(wrapXML: "<wp:wrapNone/>", rotation: " rot=\"5400000\"")
        let opaqueWrap = try floatingPreviewFixture(wrapXML: "<wp:wrapTight wrapText=\"bothSides\"/>")
        let missing = try floatingPreviewFixture(wrapXML: "<wp:wrapNone/>", mediaTarget: "../../../outside.png")
        let hidden = try floatingPreviewFixture(wrapXML: "<wp:wrapNone/>", hidden: true)
        let absolute = try floatingPreviewFixture(wrapXML: "<wp:wrapNone/>", mediaTarget: "/word/media/%69mage1.png")
        let cases: [(OOXMLPackage, OOXMLFloatingImport)] = [
            (relative, .preserved(.position)), (rotated, .preserved(.shape)),
            (opaqueWrap, .preserved(.wrapping)), (missing, .preserved(.image)), (hidden, .hidden)
        ]
        for (package, expected) in cases {
            let object = try #require(try package.imageCatalog().first { $0.placement == .floating })
            #expect(object.floatingImport == expected)
            let live = try package.editorProjection(from: NSAttributedString(string: "BeforeAfter\n")).attributedString
            let snapshot = OOXMLEditorSnapshot(attributedString: live)
            #expect(live.string == "Before\u{FFFC}After\n")
            #expect(try package.applying(original: snapshot, edited: snapshot) == package.originalData)
            #expect(live.attribute(.attachment, at: 6, effectiveRange: nil) == nil)
            #expect(live.attribute(.ooxmlFloatingAnchor, at: 6, effectiveRange: nil) as? Bool == true)
        }
        #expect(try absolute.imageCatalog().first?.mediaPath == "word/media/image1.png")
    }

    @Test("Moving an embedded image into no-wrap layers preserves all other parts and authored text")
    func inlinePicturePositionPreservesArchive() throws {
        let start = try OOXMLPackage(data: fixtureDOCX(textRuns: ["До ", " ", "👩🏽‍💻 После"]))
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Y9Z1KkAAAAASUVORK5CYII=")!
        let text = try OOXMLDocumentXML(data: #require(start.parts[OOXMLPackage.mainDocumentPath]))
            .paragraphTexts.joined(separator: "\n") + "\n"
        let first = try OOXMLPackage(data: start.insertingInlineImage(
            data: png, fileExtension: "png", widthPoints: 64, heightPoints: 32,
            atEditorUTF16Location: 2, editorText: text, name: "Original ‹Picture›"
        ))
        let firstImage = try #require(try first.imageCatalog().first)
        #expect(firstImage.canEditPagePosition)
        let front = OOXMLPicturePosition(layer: .inFrontOfText, reference: .page, xPoints: 128.25, yPoints: 95.15)
        let after = try OOXMLPackage(data: first.changingImagePosition(id: firstImage.id, to: front))
        let floating = try #require(try after.imageCatalog().first)
        #expect(floating.id == firstImage.id)
        #expect(floating.canEditPagePosition)
        #expect(floating.placement == .floating)
        #expect(floating.name == firstImage.name)
        #expect(floating.offsetInParagraphUTF16 == firstImage.offsetInParagraphUTF16)
        #expect(floating.widthPoints == firstImage.widthPoints && floating.heightPoints == firstImage.heightPoints)
        let beforeXML = try #require(first.parts[OOXMLPackage.mainDocumentPath])
        let afterXML = try #require(after.parts[OOXMLPackage.mainDocumentPath])
        #expect(try OOXMLDocumentXML(data: beforeXML).paragraphTexts == OOXMLDocumentXML(data: afterXML).paragraphTexts)
        #expect(after.parts.filter { $0.key != OOXMLPackage.mainDocumentPath }
                == first.parts.filter { $0.key != OOXMLPackage.mainDocumentPath })
        let xml = try XMLDocument(data: afterXML, options: [.nodeLoadExternalEntitiesNever])
        let newAnchor = try #require(try xml.nodes(forXPath: "//*[local-name()='anchor']").first as? XMLElement)
        #expect(newAnchor.children?.compactMap { ($0 as? XMLElement)?.localName }
                == ["simplePos", "positionH", "positionV", "extent", "effectExtent", "wrapNone",
                    "docPr", "cNvGraphicFramePr", "graphic"])
        #expect(try after.changingImagePosition(id: floating.id, to: front) == after.originalData)
        let behind = OOXMLPicturePosition(layer: .behindText, reference: .margin, xPoints: -5.05, yPoints: 22.25)
        let behindDoc = try OOXMLPackage(data: after.changingImagePosition(id: floating.id, to: behind))
        let changed = try #require(try behindDoc.imageCatalog().first)
        #expect(changed.id == floating.id)
        #expect(changed.isBehindText && changed.canEditPagePosition)
        #expect(changed.horizontalPosition?.relativeFrom == "margin" && changed.verticalPosition?.relativeFrom == "margin")
        #expect(changed.horizontalPosition?.offsetPoints == -5.05 && changed.verticalPosition?.offsetPoints == 22.25)
        #expect(behindDoc.parts.filter { $0.key != OOXMLPackage.mainDocumentPath }
                == first.parts.filter { $0.key != OOXMLPackage.mainDocumentPath })
    }

    @Test("Fixed Square round trips no-op and effective author-specified gaps")
    func fixedSquarePositionRoundTrip() throws {
        let start = try floatingPreviewFixture(
            wrapXML: "<wp:wrapSquare wrapText=\"bothSides\" distL=\"0\" distR=\"304800\" distT=\"76200\"/>"
        )
        let item = try #require(try start.imageCatalog().first)
        #expect(item.canEditPagePosition)
        guard case let .fixed(original) = item.floatingImport else { Issue.record("Missing source geometry"); return }
        let current = OOXMLPicturePosition(layer: .aroundFrame, reference: .page,
                                           xPoints: original.horizontal.points, yPoints: original.vertical.points)
        #expect(try start.changingImagePosition(id: item.id, to: current) == start.originalData)
        let marginSquare = OOXMLPicturePosition(layer: .aroundFrame, reference: .margin, xPoints: 45.25, yPoints: 128.65)
        let moved = try OOXMLPackage(data: start.changingImagePosition(id: item.id, to: marginSquare))
        let movedItem = try #require(try moved.imageCatalog().first)
        #expect(movedItem.canEditPagePosition && movedItem.id == item.id)
        let square = try #require(moved.parts[OOXMLPackage.mainDocumentPath])
        let squareTree = try XMLDocument(data: square, options: [.nodeLoadExternalEntitiesNever])
        let wrap = try #require(try squareTree.nodes(forXPath: "//*[local-name()='wrapSquare']").first as? XMLElement)
        #expect(wrap.attribute(forName: "distL")?.stringValue == "0")
        #expect(wrap.attribute(forName: "distR")?.stringValue == "304800")
        #expect(wrap.attribute(forName: "distT")?.stringValue == "76200")
        let behind = OOXMLPicturePosition(layer: .behindText, reference: .margin, xPoints: 45.25, yPoints: 128.65)
        let none = try OOXMLPackage(data: moved.changingImagePosition(id: item.id, to: behind))
        let noWrap = try #require(try none.imageCatalog().first)
        #expect(noWrap.wrapMode == .none && noWrap.isBehindText && noWrap.canEditPagePosition)
        let after = try OOXMLPackage(data: none.changingImagePosition(id: item.id, to: marginSquare))
        let afterItem = try #require(try after.imageCatalog().first)
        guard case let .fixed(geometry) = afterItem.floatingImport else { Issue.record("Missing Square geometry"); return }
        #expect(geometry.wrapping == .square(.bothSides) && !geometry.behindText)
        #expect(geometry.distances == original.distances)
        #expect(geometry.horizontal.reference == .margin && geometry.vertical.reference == .margin)
        #expect(geometry.horizontal.points == 45.25 && geometry.vertical.points == 128.65)
        #expect(after.parts.filter { $0.key != OOXMLPackage.mainDocumentPath }
                == start.parts.filter { $0.key != OOXMLPackage.mainDocumentPath })
        let automatic = try floatingPreviewFixture(wrapXML: "<wp:wrapSquare wrapText=\"largest\" distL=\"0\"/>")
        let unsupported = try #require(try automatic.imageCatalog().first)
        #expect(!unsupported.canEditPagePosition)
        #expect(throws: OOXMLPackageError.unsafeDrawingEdit) {
            try automatic.changingImagePosition(id: unsupported.id, to: marginSquare)
        }
    }

    @Test("An exact Square side no-op and move retain the authored side and child distances")
    func fixedSquareSidePosition() throws {
        let start = try floatingPreviewFixture(wrapXML: """
        <wp:wrapSquare wrapText="right" distL="0" distR="304800" distT="76200" distB="127000"><wp:effectExtent t="0" b="0" l="0" r="0"/></wp:wrapSquare>
        """)
        let item = try #require(try start.imageCatalog().first)
        #expect(item.canEditPagePosition)
        let current = OOXMLPicturePosition(layer: .aroundFrame, reference: .page,
                                           xPoints: 100, yPoints: 200, squareSide: .right)
        #expect(try start.changingImagePosition(id: item.id, to: current) == start.originalData)
        let shifted = try OOXMLPackage(data: start.changingImagePosition(id: item.id, to: .init(
            layer: .aroundFrame, reference: .margin, xPoints: 48, yPoints: 150, squareSide: .right
        )))
        let explicitLeft = try OOXMLPackage(data: shifted.changingImagePosition(id: item.id, to: .init(
            layer: .aroundFrame, reference: .margin, xPoints: 48, yPoints: 150, squareSide: .left
        )))
        for (pack, side) in [(shifted, OOXMLFloatingImport.Side.right), (explicitLeft, .left)] {
            if case let .fixed(read) = try pack.imageCatalog().first?.floatingImport {
                #expect(read.wrapping == .square(side))
                #expect(read.distances.left == 0 && read.distances.right == 24)
                #expect(read.distances.top == 6 && read.distances.bottom == 10)
            } else { Issue.record("Expected to keep the specified Square side"); continue }
            let key = OOXMLPackage.mainDocumentPath
            let main = try XMLDocument(data: #require(pack.parts[key]), options: [.nodeLoadExternalEntitiesNever])
            let rule = try #require(try main.nodes(forXPath: "//*[local-name()='wrapSquare']").first as? XMLElement)
            #expect(rule.attribute(forName: "wrapText")?.stringValue == side.rawValue)
            #expect(rule.attribute(forName: "distL")?.stringValue == "0")
            #expect(rule.attribute(forName: "distR")?.stringValue == "304800")
            #expect(rule.children?.compactMap { ($0 as? XMLElement)?.localName } == ["effectExtent"])
            #expect(pack.parts.filter { $0.key != key } == start.parts.filter { $0.key != key })
        }
    }

    @Test("Top/Bottom takes child distances and effect bounds and preserves them on same-mode edits")
    func topAndBottomChildWrapPrecedence() throws {
        let baseline = try floatingPreviewFixture(wrapXML: """
        <wp:wrapTopAndBottom distT="0" distB="127000"><wp:effectExtent t="38100" b="50800" l="12700" r="25400"/></wp:wrapTopAndBottom>
        """)
        let key = OOXMLPackage.mainDocumentPath
        let text = String(decoding: try #require(baseline.parts[key]), as: UTF8.self)
        let anchorExtent = "<wp:effectExtent t=\"152400\" b=\"177800\" l=\"63500\" r=\"76200\"/>"
        let source = try OOXMLPackage(data: baseline.dataByUpdatingParts(updating: [
            key: Data(text.replacingOccurrences(of: "<wp:wrapTopAndBottom", with: anchorExtent + "<wp:wrapTopAndBottom").utf8)
        ]))
        let item = try #require(try source.imageCatalog().first)
        #expect(item.canEditPagePosition)
        guard case let .fixed(read) = item.floatingImport else { Issue.record("Missing Top/Bottom geometry"); return }
        #expect(read.wrapping == .topAndBottom)
        #expect(read.distances.top == 0 && read.distances.bottom == 10)
        #expect(read.effectExtents.top == 3 && read.effectExtents.bottom == 4)
        #expect(read.effectExtents.left == 1 && read.effectExtents.right == 2)
        #expect(read.hasNonzeroEffectMetadata)
        let exact = OOXMLPicturePosition(layer: .topAndBottom, reference: .page, xPoints: 100, yPoints: 200)
        #expect(try source.changingImagePosition(id: item.id, to: exact) == source.originalData)
        let moved = try OOXMLPackage(data: source.changingImagePosition(id: item.id, to: .init(
            layer: .topAndBottom, reference: .margin, xPoints: 42, yPoints: 56
        )))
        let movedItem = try #require(try moved.imageCatalog().first)
        guard case let .fixed(after) = movedItem.floatingImport else { Issue.record("Missing moved geometry"); return }
        #expect(after.effectExtents == read.effectExtents && after.distances == read.distances)
        #expect(after.horizontal.reference == .margin && after.vertical.reference == .margin)
        #expect(moved.parts.filter { $0.key != key } == source.parts.filter { $0.key != key })
        #expect(throws: OOXMLPackageError.unsafeDrawingEdit) {
            try source.changingImagePosition(id: item.id, to: .init(
                layer: .behindText, reference: .page, xPoints: 100, yPoints: 200
            ))
        }

        let noChild = text.replacingOccurrences(
            of: "<wp:effectExtent t=\"38100\" b=\"50800\" l=\"12700\" r=\"25400\"/>", with: ""
        )
        let parent = try OOXMLPackage(data: baseline.dataByUpdatingParts(updating: [
            key: Data(noChild.replacingOccurrences(of: "<wp:wrapTopAndBottom", with: anchorExtent + "<wp:wrapTopAndBottom").utf8)
        ]))
        if case let .fixed(withParent) = try parent.imageCatalog().first?.floatingImport {
            #expect(withParent.distances.top == 0 && withParent.distances.bottom == 10)
            #expect(withParent.effectExtents.top == 12 && withParent.effectExtents.bottom == 14)
        } else { Issue.record("Missing anchor fallback for a bare Top/Bottom wrap") }
    }

    @Test("Top/Bottom reattachment moves a single original drawing run and keeps untouched DOCX parts")
    func reattachFixedTopBottomToOrdinaryPredecessor() throws {
        let baseline = try floatingPreviewFixture(wrapXML: #"<wp:wrapTopAndBottom distT="76200" distB="127000"/>"#)
        let key = OOXMLPackage.mainDocumentPath
        let predecessor = #"<w:p><w:r><w:rPr><w:i/></w:rPr><w:t>Обычный 👩🏽‍💻</w:t></w:r><w:r><w:t xml:space="preserve"> </w:t></w:r><w:r><w:t>абзац</w:t></w:r></w:p>"#
        let unrelated = #"<w:p><w:proofErr w:type="spellStart"/><w:r><w:t>Другой</w:t></w:r><w:proofErr w:type="spellEnd"/></w:p>"#
        let text = String(decoding: try #require(baseline.parts[key]), as: UTF8.self)
            .replacingOccurrences(of: "<w:body>", with: "<w:body>" + predecessor)
            .replacingOccurrences(of: "<w:sectPr>", with: unrelated + "<w:sectPr>")
        func package(_ xml: String) throws -> OOXMLPackage {
            try OOXMLPackage(data: baseline.dataByUpdatingParts(updating: [key: Data(xml.utf8)]))
        }
        let source = try package(text)
        let image = try #require(try source.imageCatalog().first)
        let expected = OOXMLPictureReattachmentTarget(paragraphIndex: 0, text: "Обычный 👩🏽‍💻 абзац")
        #expect(try source.pictureReattachmentTargets(id: image.id) == [expected])
        let target = OOXMLPicturePosition(layer: .topAndBottom, reference: .page, xPoints: 90, yPoints: 150)
        let revised = try OOXMLPackage(data: source.changingImagePosition(id: image.id, to: target, reattachingTo: expected))
        let moved = try #require(try revised.imageCatalog().first)
        #expect(moved.id == image.id && moved.paragraphIndex == 0)
        #expect(moved.offsetInParagraphUTF16 == expected.text.utf16.count)
        #expect(moved.imageData == image.imageData && moved.mediaPath == image.mediaPath)
        #expect(revised.parts.filter { $0.key != key } == source.parts.filter { $0.key != key })
        let main = try #require(revised.parts[key])
        #expect(try OOXMLDocumentXML(data: main).paragraphTexts == [expected.text + "\u{FFFC}", "BeforeAfter", "Другой"])
        #expect(String(decoding: main, as: UTF8.self).contains(#"w:type="spellEnd""#))

        let rejected = [
            text.replacingOccurrences(of: #"locked="0""#, with: #"locked="1""#),
            text.replacingOccurrences(of: "<w:body>", with: #"<w:body><w:bookmarkStart w:id="0" w:name="onBoth"/>"#)
                .replacingOccurrences(of: "<w:sectPr>", with: #"<w:bookmarkEnd w:id="0"/><w:sectPr>"#),
            text.replacingOccurrences(of: predecessor, with: predecessor + #"<w:p><w:r><w:br w:type="page"/></w:r></w:p>"#),
            text.replacingOccurrences(of: "<w:t>Before</w:t></w:r><w:r><w:drawing>",
                                     with: "<w:t>Before</w:t><w:drawing>")
                .replacingOccurrences(of: "</w:drawing></w:r><w:r><w:t>After</w:t>",
                                     with: "</w:drawing><w:t>After</w:t>"),
            text.replacingOccurrences(of: "<w:t>Before</w:t>", with: #"<w:fldChar w:fldCharType="begin"/><w:t>Before</w:t>"#),
            text.replacingOccurrences(of: "<w:body>", with: #"<w:body><w:p><w:r><w:fldChar w:fldCharType="begin"/></w:r></w:p>"#)
                .replacingOccurrences(of: unrelated, with: #"<w:p><w:r><w:fldChar w:fldCharType="end"/></w:r></w:p>"# + unrelated),
            text.replacingOccurrences(of: predecessor, with: predecessor.replacingOccurrences(
                of: "<w:p>", with: "<w:p><w:pPr><w:sectPr/></w:pPr>")),
        ]
        for xml in rejected {
            let item = try package(xml)
            #expect(try item.pictureReattachmentTargets(id: image.id).isEmpty)
            #expect(throws: OOXMLPackageError.unsafeDrawingEdit) {
                try item.changingImagePosition(id: image.id, to: target, reattachingTo: expected)
            }
        }
        #expect(throws: OOXMLPackageError.unsafeDrawingEdit) {
            try source.changingImagePosition(id: image.id, to: target,
                reattachingTo: .init(paragraphIndex: 0, text: "stale"))
        }
        #expect(throws: OOXMLPackageError.unsafeDrawingEdit) {
            try source.changingImagePosition(id: image.id,
                to: .init(layer: .topAndBottom, reference: .page, xPoints: 100, yPoints: 200), reattachingTo: expected)
        }
    }

    @Test("Ordinary Top/Bottom switches without losing the Square side spacing or zero-effect metadata")
    func switchFixedWrapModesKeepsEffectiveGaps() throws {
        let source = try floatingPreviewFixture(wrapXML: """
        <wp:wrapSquare wrapText="bothSides" distL="0" distR="304800" distT="76200" distB="127000"><wp:effectExtent t="0" b="0" l="0" r="0"/></wp:wrapSquare>
        """)
        let first = try #require(try source.imageCatalog().first)
        let id = first.id
        guard case let .fixed(original) = first.floatingImport else { Issue.record("Missing Square geometry"); return }
        func changed(_ data: OOXMLPackage, _ layer: OOXMLPicturePosition.Layer) throws -> OOXMLPackage {
            try OOXMLPackage(data: data.changingImagePosition(id: id, to: .init(
                layer: layer, reference: .page, xPoints: 100, yPoints: 200
            )))
        }
        let top = try changed(source, .topAndBottom)
        let key = OOXMLPackage.mainDocumentPath
        let main = try XMLDocument(data: #require(top.parts[key]), options: [.nodeLoadExternalEntitiesNever])
        let node = try #require(try main.nodes(forXPath: "//*[local-name()='wrapTopAndBottom']").first as? XMLElement)
        #expect(node.attribute(forName: "distL") == nil && node.attribute(forName: "distR") == nil)
        #expect(node.children?.compactMap { ($0 as? XMLElement)?.localName } == ["effectExtent"])
        if case let .fixed(geometry) = try top.imageCatalog().first?.floatingImport {
            #expect(geometry.wrapping == .topAndBottom)
            #expect(geometry.distances.top == original.distances.top && geometry.distances.bottom == original.distances.bottom)
            #expect(!geometry.hasNonzeroEffectMetadata)
        } else { Issue.record("Missing Top/Bottom") }

        let restored = try changed(try changed(top, .behindText), .aroundFrame)
        guard case let .fixed(last) = try restored.imageCatalog().first?.floatingImport
        else { Issue.record("Missing restored Square"); return }
        #expect(last.wrapping == .square(.bothSides))
        #expect(last.distances == original.distances && last.effectExtents == original.effectExtents)
        #expect(restored.parts.filter { $0.key != key } == source.parts.filter { $0.key != key })
    }

    @Test("The position command rejects every drawing outside the fixed ordinary body subset")
    func imagePositionRefusesUnsupportedSource() throws {
        let requested = OOXMLPicturePosition(layer: .behindText, reference: .page, xPoints: 100, yPoints: 100)
        let ordinary = try floatingPreviewFixture(wrapXML: "<wp:wrapNone/>")
        let current = try #require(try ordinary.imageCatalog().first)
        #expect(current.canEditPagePosition)
        #expect(throws: OOXMLPackageError.unsafeDrawingEdit) {
            try ordinary.changingImagePosition(id: current.id,
                to: .init(layer: .behindText, reference: .page, xPoints: .infinity, yPoints: 42))
        }
        let unsupported = try [
            floatingPreviewFixture(wrapXML: "<wp:wrapNone/>", position: "page", verticalPosition: "margin"),
            floatingPreviewFixture(wrapXML: "<wp:wrapSquare wrapText=\"bothSides\"/>",
                                   position: "column", verticalPosition: "paragraph"),
            floatingPreviewFixture(wrapXML: "<wp:wrapNone/>", rotation: " rot=\"5400000\""),
            floatingPreviewFixture(wrapXML: "<wp:wrapNone/>", hidden: true)
        ]
        for package in unsupported {
            let item = try #require(try package.imageCatalog().first)
            #expect(!item.canEditPagePosition)
            #expect(throws: OOXMLPackageError.unsafeDrawingEdit) {
                try package.changingImagePosition(id: item.id, to: requested)
            }
        }
        let header = try #require(try ordinary.imageCatalog().first { $0.placement == .headerInline })
        #expect(!header.canEditPagePosition)
    }

    @Test("The image fixture remains importable by AppKit")
    func imageFixtureIsARealDOCX() throws {
        let source = try fixtureDOCXWithImages()
        let attributed = try NSAttributedString(
            data: source,
            options: [.documentType: NSAttributedString.DocumentType.officeOpenXML],
            documentAttributes: nil
        )
        #expect(attributed.string.contains("Before"))
        #expect(attributed.string.contains("After"))
    }

    private func fixtureDOCX(
        textRuns: [String],
        extraBody: String = "",
        runProperties: String = ""
    ) throws -> Data {
        let archive = try Archive(accessMode: .create)
        let document = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:m="http://schemas.openxmlformats.org/officeDocument/2006/math">
          <w:body><w:p>\(textRuns.map { "<w:r>\(runProperties)<w:t xml:space=\"preserve\">\($0)</w:t></w:r>" }.joined())\(extraBody)</w:p><w:sectPr/></w:body>
        </w:document>
        """
        let parts: [String: Data] = [
            "[Content_Types].xml": Data("<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"/>".utf8),
            "word/document.xml": Data(document.utf8),
            "customXml/item1.xml": Data("<private>mapping</private>".utf8)
        ]
        for (path, data) in parts {
            try archive.addEntry(
                with: path,
                type: .file,
                uncompressedSize: Int64(data.count),
                provider: { position, size in
                    let start = Int(position)
                    return data.subdata(in: start..<min(start + size, data.count))
                }
            )
        }
        return try #require(archive.data)
    }

    private func fixtureDOCXParagraphs(
        _ paragraphs: [String],
        paragraphProperties: String = "",
        extraInFirst: String = ""
    ) throws -> Data {
        let archive = try Archive(accessMode: .create)
        let body = paragraphs.enumerated().map { index, text in
            "<w:p>\(paragraphProperties)<w:r><w:t>\(text)</w:t></w:r>\(index == 0 ? extraInFirst : "")</w:p>"
        }.joined()
        let document = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:m="http://schemas.openxmlformats.org/officeDocument/2006/math">
          <w:body>\(body)<w:sectPr/></w:body>
        </w:document>
        """
        let parts: [String: Data] = [
            "[Content_Types].xml": Data("<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"/>".utf8),
            "word/document.xml": Data(document.utf8),
            "customXml/item1.xml": Data("<private>mapping</private>".utf8)
        ]
        for (path, data) in parts {
            try archive.addEntry(
                with: path,
                type: .file,
                uncompressedSize: Int64(data.count),
                provider: { position, size in
                    let start = Int(position)
                    return data.subdata(in: start..<min(start + size, data.count))
                }
            )
        }
        return try #require(archive.data)
    }

    private func fixtureDOCXWithImages(includeRightAlignedInline: Bool = false) throws -> Data {
        let archive = try Archive(accessMode: .create)
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAusB9Y9Z1KkAAAAASUVORK5CYII=")!
        let drawing = """
        <w:r><w:drawing><wp:anchor distT="0" distR="0" distB="0" distL="0" behindDoc="0">
          <wp:positionH relativeFrom="page"><wp:posOffset>1270000</wp:posOffset></wp:positionH>
          <wp:positionV relativeFrom="page"><wp:posOffset>2540000</wp:posOffset></wp:positionV>
          <wp:extent cx="2540000" cy="1270000"/><wp:wrapSquare wrapText="bothSides"/>
          <wp:docPr id="1" name="Body image" descr="Body alternative text"/>
          <a:graphic><a:graphicData><pic:pic><pic:blipFill><a:blip r:embed="rId5"/></pic:blipFill></pic:pic></a:graphicData></a:graphic>
        </wp:anchor></w:drawing></w:r>
        """
        let rightAlignedInline = includeRightAlignedInline ? """
        <w:p><w:pPr><w:jc w:val="right"/></w:pPr><w:r><w:drawing><wp:inline>
          <wp:extent cx="2540000" cy="1270000"/>
          <wp:docPr id="3" name="Right aligned image"/>
          <a:graphic><a:graphicData><pic:pic><pic:blipFill><a:blip r:embed="rId5"/></pic:blipFill></pic:pic></a:graphicData></a:graphic>
        </wp:inline></w:drawing></w:r></w:p>
        """ : ""
        let document = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <w:body><w:p><w:r><w:t>Before</w:t></w:r>\(drawing)<w:r><w:t>After</w:t></w:r></w:p>\(rightAlignedInline)<w:sectPr><w:headerReference w:type="default" r:id="rId6"/></w:sectPr></w:body>
        </w:document>
        """
        let header = """
        <w:hdr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main" xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <w:p><w:r><w:t>КОЛОНТИТУЛЫ</w:t></w:r></w:p>
          <w:p><w:r><w:drawing><wp:inline><wp:extent cx="1270000" cy="635000"/><wp:docPr id="2" name="Header image"/><a:graphic><a:graphicData><pic:pic><pic:blipFill><a:blip r:embed="rId1"/></pic:blipFill></pic:pic></a:graphicData></a:graphic></wp:inline></w:drawing></w:r></w:p>
        </w:hdr>
        """
        let documentRels = """
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId5" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/image1.png"/>
          <Relationship Id="rId6" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/header" Target="header1.xml"/>
        </Relationships>
        """
        let headerRels = """
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/image2.png"/>
        </Relationships>
        """
        let parts: [String: Data] = [
            "[Content_Types].xml": Data("<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Default Extension=\"png\" ContentType=\"image/png\"/><Override PartName=\"/word/document.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\"/><Override PartName=\"/word/header1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml\"/></Types>".utf8),
            "_rels/.rels": Data("<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"word/document.xml\"/></Relationships>".utf8),
            "word/document.xml": Data(document.utf8),
            "word/_rels/document.xml.rels": Data(documentRels.utf8),
            "word/header1.xml": Data(header.utf8),
            "word/_rels/header1.xml.rels": Data(headerRels.utf8),
            "word/media/image1.png": png,
            "word/media/image2.png": png
        ]
        for (path, data) in parts {
            try archive.addEntry(
                with: path,
                type: .file,
                uncompressedSize: Int64(data.count),
                provider: { position, size in
                    let start = Int(position)
                    return data.subdata(in: start..<min(start + size, data.count))
                }
            )
        }
        return try #require(archive.data)
    }

    private func fixtureDOCXWithNumbering() throws -> Data {
        let archive = try Archive(accessMode: .create)
        let listProperty: (Int, Int) -> String = { numID, level in
            "<w:pPr><w:numPr><w:ilvl w:val=\"\(level)\"/><w:numId w:val=\"\(numID)\"/></w:numPr></w:pPr>"
        }
        let document = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>
          <w:p>\(listProperty(42, 0))<w:r><w:t>Alpha</w:t></w:r></w:p>
          <w:p><w:pPr><w:pStyle w:val="ListChild"/></w:pPr><w:r><w:t>Beta</w:t></w:r></w:p>
          <w:p><w:r><w:t>Gap</w:t></w:r></w:p>
          <w:p>\(listProperty(42, 1))<w:r><w:t>Gamma</w:t></w:r></w:p>
          <w:p>\(listProperty(42, 0))<w:r><w:t>Delta</w:t></w:r></w:p>
          <w:p>\(listProperty(42, 1))<w:r><w:t>Epsilon</w:t></w:r></w:p>
          <w:p>\(listProperty(43, 0))<w:r><w:t>Bullet</w:t></w:r></w:p>
          <w:sectPr/>
        </w:body></w:document>
        """
        let numbering = """
        <w:numbering xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:abstractNum w:abstractNumId="10">
            <w:lvl w:ilvl="0"><w:start w:val="3"/><w:numFmt w:val="decimal"/><w:lvlText w:val="%1."/><w:suff w:val="tab"/><w:lvlJc w:val="right"/><w:pPr><w:tabs><w:tab w:val="num" w:pos="720"/></w:tabs><w:ind w:left="720" w:hanging="360"/></w:pPr></w:lvl>
            <w:lvl w:ilvl="1"><w:start w:val="1"/><w:numFmt w:val="lowerLetter"/><w:lvlText w:val="%1.%2)"/><w:lvlRestart w:val="1"/><w:pPr><w:ind w:left="1440" w:hanging="360"/></w:pPr></w:lvl>
          </w:abstractNum>
          <w:abstractNum w:abstractNumId="11"><w:lvl w:ilvl="0"><w:numFmt w:val="bullet"/><w:lvlText w:val="•"/><w:rPr><w:rFonts w:ascii="Symbol"/></w:rPr><w:pPr><w:ind w:left="720" w:hanging="360"/></w:pPr></w:lvl></w:abstractNum>
          <w:num w:numId="42"><w:abstractNumId w:val="10"/><w:lvlOverride w:ilvl="0"><w:startOverride w:val="5"/></w:lvlOverride></w:num>
          <w:num w:numId="43"><w:abstractNumId w:val="11"/></w:num>
        </w:numbering>
        """
        let styles = """
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:style w:type="paragraph" w:styleId="ListBase"><w:pPr><w:numPr><w:ilvl w:val="1"/><w:numId w:val="42"/></w:numPr></w:pPr></w:style><w:style w:type="paragraph" w:styleId="ListChild"><w:basedOn w:val="ListBase"/></w:style></w:styles>
        """
        let parts: [String: Data] = [
            "[Content_Types].xml": Data("<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"/>".utf8),
            "word/document.xml": Data(document.utf8),
            "word/numbering.xml": Data(numbering.utf8),
            "word/styles.xml": Data(styles.utf8)
        ]
        for (path, data) in parts {
            try archive.addEntry(
                with: path,
                type: .file,
                uncompressedSize: Int64(data.count),
                provider: { position, size in
                    let start = Int(position)
                    return data.subdata(in: start..<min(start + size, data.count))
                }
            )
        }
        return try #require(archive.data)
    }

    private func fixtureDOCXWithTable() throws -> Data {
        let archive = try Archive(accessMode: .create)
        let document = """
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>
          <w:p><w:r><w:t>Before</w:t></w:r></w:p>
          <w:tbl>
            <w:tblPr><w:tblStyle w:val="TableGrid"/><w:tblW w:w="4000" w:type="pct"/><w:tblLayout w:type="fixed"/><w:jc w:val="center"/></w:tblPr>
            <w:tblGrid><w:gridCol w:w="1000"/><w:gridCol w:w="2000"/></w:tblGrid>
            <w:tr><w:trPr><w:trHeight w:val="600" w:hRule="exact"/><w:cantSplit/><w:tblHeader/></w:trPr><w:tc><w:tcPr><w:tcW w:w="3000"/><w:gridSpan w:val="2"/><w:shd w:fill="D9EAF7"/><w:vAlign w:val="center"/></w:tcPr><w:p><w:r><w:t>A</w:t></w:r><w:r><w:t xml:space="preserve"></w:t></w:r><w:r><w:t>1</w:t></w:r></w:p></w:tc></w:tr>
            <w:tr><w:tc><w:tcPr><w:tcW w:w="1000"/><w:vMerge w:val="restart"/></w:tcPr><w:p><w:r><w:t>B1</w:t></w:r></w:p></w:tc><w:tc><w:tcPr><w:tcW w:w="2000"/></w:tcPr><w:p><w:r><w:t>B2</w:t></w:r></w:p></w:tc></w:tr>
            <w:tr><w:tc><w:tcPr><w:tcW w:w="1000"/><w:vMerge/></w:tcPr><w:p/></w:tc><w:tc><w:tcPr><w:tcW w:w="2000"/></w:tcPr><w:p><w:r><w:t>C2</w:t></w:r></w:p></w:tc></w:tr>
          </w:tbl>
          <w:p><w:r><w:t>After</w:t></w:r></w:p><w:sectPr/>
        </w:body></w:document>
        """
        let parts: [String: Data] = [
            "[Content_Types].xml": Data("<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"/>".utf8),
            "word/document.xml": Data(document.utf8),
            "word/styles.xml": Data("""
            <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
              <w:style w:type="table" w:styleId="NormalTable"><w:tblPr><w:tblCellMar><w:top w:w="0"/><w:left w:w="108"/><w:bottom w:w="0"/><w:right w:w="108"/></w:tblCellMar></w:tblPr></w:style>
              <w:style w:type="table" w:styleId="TableGrid"><w:basedOn w:val="NormalTable"/><w:tblPr><w:tblBorders><w:top w:val="single" w:sz="4" w:color="auto"/><w:left w:val="single" w:sz="4" w:color="auto"/><w:bottom w:val="single" w:sz="4" w:color="auto"/><w:right w:val="single" w:sz="4" w:color="auto"/><w:insideH w:val="single" w:sz="4" w:color="auto"/><w:insideV w:val="single" w:sz="4" w:color="auto"/></w:tblBorders></w:tblPr></w:style>
            </w:styles>
            """.utf8)
        ]
        for (path, data) in parts {
            try archive.addEntry(
                with: path,
                type: .file,
                uncompressedSize: Int64(data.count),
                provider: { position, size in
                    let start = Int(position)
                    return data.subdata(in: start..<min(start + size, data.count))
                }
            )
        }
        return try #require(archive.data)
    }

    private func fixtureDOCXWithLayoutAndStyles() throws -> Data {
        let archive = try Archive(accessMode: .create)
        let document = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:body>
            <w:p><w:pPr><w:pStyle w:val="LegalBody"/><w:ind w:firstLine="567"/><w:jc w:val="both"/><w:pageBreakBefore/></w:pPr><w:r><w:t>Styled paragraph</w:t></w:r></w:p>
            <w:sectPr><w:pgSz w:w="15840" w:h="12240" w:orient="landscape"/><w:pgMar w:top="1080" w:right="720" w:bottom="900" w:left="1440" w:header="360" w:footer="480" w:gutter="120"/><w:cols w:num="2" w:space="360"/><w:docGrid w:linePitch="360"/></w:sectPr>
          </w:body>
        </w:document>
        """
        let styles = """
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:docDefaults><w:pPrDefault><w:pPr><w:spacing w:after="160" w:line="259" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults>
          <w:style w:type="paragraph" w:styleId="Base"><w:pPr><w:ind w:left="720"/><w:keepNext/></w:pPr></w:style>
          <w:style w:type="paragraph" w:styleId="LegalBody"><w:basedOn w:val="Base"/><w:pPr><w:spacing w:before="120"/><w:tabs><w:tab w:val="left" w:pos="1440"/><w:tab w:val="right" w:pos="4320"/></w:tabs></w:pPr></w:style>
        </w:styles>
        """
        let settings = """
        <w:settings xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:defaultTabStop w:val="720"/></w:settings>
        """
        let parts: [String: Data] = [
            "[Content_Types].xml": Data("<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"/>".utf8),
            "word/document.xml": Data(document.utf8),
            "word/styles.xml": Data(styles.utf8),
            "word/settings.xml": Data(settings.utf8)
        ]
        for (path, data) in parts {
            try archive.addEntry(
                with: path,
                type: .file,
                uncompressedSize: Int64(data.count),
                provider: { position, size in
                    let start = Int(position)
                    return data.subdata(in: start..<min(start + size, data.count))
                }
            )
        }
        return try #require(archive.data)
    }

    private func fixtureDOCXMultipleSections(breakType: String) throws -> Data {
        let archive = try Archive(accessMode: .create)
        let document = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:body>
            <w:p><w:pPr><w:sectPr><w:type w:val="nextPage"/><w:pgSz w:w="15840" w:h="12240" w:orient="landscape"/><w:pgMar w:left="1440" w:right="720" w:top="720" w:bottom="720"/></w:sectPr></w:pPr><w:r><w:t>First section</w:t></w:r></w:p>
            <w:p><w:r><w:t>Second section</w:t></w:r></w:p>
            <w:sectPr><w:type w:val="\(breakType)"/><w:pgSz w:w="11900" w:h="16840"/><w:pgMar w:left="1440" w:right="1440" w:top="1440" w:bottom="1440"/><w:cols w:equalWidth="0"><w:col w:w="3000" w:space="360"/><w:col w:w="5000"/></w:cols></w:sectPr>
          </w:body>
        </w:document>
        """
        let parts: [String: Data] = [
            "[Content_Types].xml": Data("<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"/>".utf8),
            "word/document.xml": Data(document.utf8)
        ]
        for (path, data) in parts {
            try archive.addEntry(
                with: path,
                type: .file,
                uncompressedSize: Int64(data.count),
                provider: { position, size in
                    let start = Int(position)
                    return data.subdata(in: start..<min(start + size, data.count))
                }
            )
        }
        return try #require(archive.data)
    }
}
#endif
