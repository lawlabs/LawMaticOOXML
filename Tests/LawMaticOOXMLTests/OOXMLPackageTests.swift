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

    @Test("Multiple sections retain independent page geometry and force the next TextKit container")
    func multipleSectionPageLayouts() throws {
        let source = try fixtureDOCXMultipleSections(breakType: "nextPage")
        let package = try OOXMLPackage(data: source)
        let layout = try package.documentLayout()

        #expect(layout.sections.count == 2)
        #expect(layout.sections[0].pageLayout.orientation == .landscape)
        #expect(layout.sections[0].breakKind == .nextPage)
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
        #expect(try package.documentLayout().sections[0].breakKind == .continuous)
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
            <w:p><w:pPr><w:sectPr><w:type w:val="\(breakType)"/><w:pgSz w:w="15840" w:h="12240" w:orient="landscape"/><w:pgMar w:left="1440" w:right="720" w:top="720" w:bottom="720"/></w:sectPr></w:pPr><w:r><w:t>First section</w:t></w:r></w:p>
            <w:p><w:r><w:t>Second section</w:t></w:r></w:p>
            <w:sectPr><w:pgSz w:w="11900" w:h="16840"/><w:pgMar w:left="1440" w:right="1440" w:top="1440" w:bottom="1440"/><w:cols w:equalWidth="0"><w:col w:w="3000" w:space="360"/><w:col w:w="5000"/></w:cols></w:sectPr>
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
