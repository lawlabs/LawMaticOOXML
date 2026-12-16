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
        // This change detects the effective widow setting only. It must not
        // change unrelated implicit style formatting or reinterpret keepNext.
        #expect((projected.attribute(.paragraphStyle, at: starts[0], effectiveRange: nil) as? NSParagraphStyle)?.alignment == .left)
        #expect(projected.attribute(.ooxmlKeepNext, at: starts[0], effectiveRange: nil) == nil)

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

    @Test("Resize, move and replace update the existing DrawingML object")
    func updateFloatingImage() throws {
        let source = try fixtureDOCXWithImages()
        let package = try OOXMLPackage(data: source)
        let descriptor = try #require(try package.imageCatalog().first { $0.placement == .floating })
        let replacement = Data([0x89, 0x50, 0x4E, 0x47])

        let resizedData = try package.updatingImage(
            id: descriptor.id,
            widthPoints: 300,
            heightPoints: 150,
            replacementData: replacement
        )
        let resized = try OOXMLPackage(data: resizedData)
        let resizedDescriptor = try #require(try resized.imageCatalog().first { $0.id == descriptor.id })
        #expect(abs(resizedDescriptor.widthPoints - 300) < 0.01)
        #expect(abs(resizedDescriptor.heightPoints - 150) < 0.01)
        #expect(resized.parts["word/media/image1.png"] == replacement)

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
