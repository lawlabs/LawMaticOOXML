#if os(macOS)
import AppKit
import Foundation
import LawMaticOOXMLCore

public struct OOXMLPackage: @unchecked Sendable {
    public static let mainDocumentPath = DOCXArchive.mainDocumentPath

    public let originalData: Data
    public private(set) var parts: [String: Data]

    public init(data: Data) throws {
        do {
            let archive = try DOCXArchive(data: data)
            originalData = archive.originalData
            parts = archive.parts
        } catch DOCXArchive.ArchiveError.invalidArchive {
            throw OOXMLPackageError.invalidPackage
        } catch DOCXArchive.ArchiveError.missingMainDocument {
            throw OOXMLPackageError.missingMainDocument
        }
    }

    public func compatibilityReport(editorText: String) -> OOXMLCompatibilityReport {
        guard let mainData = parts[Self.mainDocumentPath],
              let document = try? OOXMLDocumentXML(data: mainData) else {
            return OOXMLCompatibilityReport(
                mode: .preserveOnly,
                issues: [
                    OOXMLCompatibilityIssue(
                        id: "document-xml",
                        severity: .warning,
                        title: "Не удалось разобрать основной документ",
                        detail: "Исходный пакет можно сохранить, но точечное редактирование отключено."
                    )
                ]
            )
        }

        let mode: OOXMLCompatibilityReport.EditingMode =
            document.paragraphTexts == OOXMLDocumentXML.editorParagraphTexts(editorText)
            ? .lossless
            : .preserveOnly

        return OOXMLCompatibilityReport(mode: mode, issues: detectedFeatures())
    }

    public func compatibilityReport(editorContent: NSAttributedString) -> OOXMLCompatibilityReport {
        compatibilityReport(
            editorText: OOXMLEditorSnapshot(attributedString: editorContent).text
        )
    }

    public func imageCatalog() throws -> [OOXMLImageDescriptor] {
        try OOXMLImageCatalog.read(parts: parts)
    }

    /// Enriches Apple's text projection with stable OOXML drawing markers. Inline
    /// images become real NSTextAttachments; floating/header/footer images keep
    /// their geometry in descriptors and are rendered by the page view layer.
    public func editorProjection(from base: NSAttributedString) throws -> OOXMLEditorProjection {
        guard let mainData = parts[Self.mainDocumentPath] else {
            throw OOXMLPackageError.missingMainDocument
        }
        let document = try OOXMLDocumentXML(data: mainData)
        let baseParagraphs = OOXMLDocumentXML.editorParagraphTexts(base.string)
        let strippedBaseParagraphs = baseParagraphs.map {
            OOXMLDocumentXML.removingSpecialCharacters(from: $0)
        }
        let strippedDocumentParagraphs = document.plainParagraphTexts.map {
            OOXMLDocumentXML.removingSpecialCharacters(from: $0)
        }
        let strippedAppKitParagraphs = document.appKitPlainParagraphTexts.map {
            OOXMLDocumentXML.removingSpecialCharacters(from: $0)
        }
        guard baseParagraphs == document.plainParagraphTexts
                || baseParagraphs == document.paragraphTexts
                || strippedBaseParagraphs == strippedDocumentParagraphs
                || baseParagraphs == document.appKitPlainParagraphTexts
                || strippedBaseParagraphs == strippedAppKitParagraphs else {
            throw OOXMLPackageError.unsafeTextMapping
        }

        let mutable = NSMutableAttributedString(attributedString: base)
        Self.normalizeSpecialCharacters(
            in: mutable,
            expectedParagraphs: document.plainParagraphTexts
        )
        Self.removeAppKitPhantomSpaces(
            in: mutable,
            importedParagraphs: document.appKitPlainParagraphTexts,
            expectedParagraphs: document.plainParagraphTexts
        )
        try OOXMLParagraphFormatting.apply(
            parts: parts,
            to: mutable,
            expectedParagraphs: document.plainParagraphTexts
        )
        let numbering = try numberingCatalog()
        try OOXMLNumberingProjection.apply(
            catalog: numbering,
            parts: parts,
            to: mutable,
            expectedParagraphs: document.plainParagraphTexts
        )
        OOXMLTableProjection.apply(try tableCatalog(), to: mutable)
        let documentLayout = try documentLayout()
        OOXMLSectionProjection.applySectionAttributes(documentLayout, to: mutable)
        // Some OS versions import inline drawings while others discard them. We
        // normalize both paths and install our own stable attachments.
        // Bridge the complete UTF-16 projection once, not once per code unit.
        // Object markers are literal single UTF-16 units. Search only the
        // remaining suffix and then remove the ranges from right to left.
        let projectedText = mutable.string as NSString
        var existingObjectRanges: [NSRange] = []
        var cursorBeforeAttachments = 0
        while cursorBeforeAttachments < projectedText.length {
            let remaining = NSRange(location: cursorBeforeAttachments,
                                    length: projectedText.length - cursorBeforeAttachments)
            let marker = projectedText.range(of: "\u{FFFC}", options: .literal, range: remaining)
            guard marker.location != NSNotFound else { break }
            existingObjectRanges.append(marker)
            cursorBeforeAttachments = NSMaxRange(marker)
        }
        for range in existingObjectRanges.reversed() {
            mutable.deleteCharacters(in: range)
        }

        var images = try imageCatalog()
        let mainIndices = images.indices.filter {
            images[$0].sourcePartPath == Self.mainDocumentPath
                && images[$0].paragraphIndex != nil
        }
            .sorted {
                let lhs = images[$0]
                let rhs = images[$1]
                if lhs.paragraphIndex != rhs.paragraphIndex {
                    return (lhs.paragraphIndex ?? 0) < (rhs.paragraphIndex ?? 0)
                }
                if lhs.offsetInParagraphUTF16 != rhs.offsetInParagraphUTF16 {
                    return lhs.offsetInParagraphUTF16 < rhs.offsetInParagraphUTF16
                }
                return $0 < $1
            }

        let plainParagraphs = document.plainParagraphTexts
        var paragraphStarts: [Int] = []
        var cursor = 0
        for (index, paragraph) in plainParagraphs.enumerated() {
            paragraphStarts.append(cursor)
            cursor += (paragraph as NSString).length
            if index < plainParagraphs.count - 1 { cursor += 1 }
        }

        var insertions: [(imageIndex: Int, baseLocation: Int, finalLocation: Int)] = []
        for (ordinal, imageIndex) in mainIndices.enumerated() {
            let image = images[imageIndex]
            guard let paragraphIndex = image.paragraphIndex,
                  paragraphStarts.indices.contains(paragraphIndex) else { continue }
            let baseLocation = paragraphStarts[paragraphIndex] + image.offsetInParagraphUTF16
            insertions.append((imageIndex, baseLocation, baseLocation + ordinal))
            images[imageIndex] = image.withEditorLocation(baseLocation + ordinal)
        }

        for insertion in insertions.reversed() {
            let image = images[insertion.imageIndex]
            let value: NSMutableAttributedString
            if image.placement == .inline {
                let attachment = NSTextAttachment()
                attachment.image = image.editorInlineImage ?? Self.imagePlaceholder(for: image)
                attachment.bounds = CGRect(
                    x: 0, y: 0, width: max(1, image.widthPoints), height: max(1, image.heightPoints)
                )
                value = NSMutableAttributedString(attachment: attachment)
            } else {
                // AppKit reserves a minimum width for even an empty attachment.
                // A plain U+FFFC has zero advance and still preserves the
                // canonical character and identity used for OOXML mapping.
                value = NSMutableAttributedString(string: OOXMLImageCatalog.objectCharacter)
            }
            // AppKit omits the drawing but retains the paragraph terminator and
            // its style. An image-only paragraph therefore needs to inherit the
            // attributes at its insertion point; otherwise TextKit lays a right-
            // or center-aligned Word image out as a default left-aligned object.
            if mutable.length > 0 {
                let attributeLocation = min(insertion.baseLocation, mutable.length - 1)
                var attributes = mutable.attributes(at: attributeLocation, effectiveRange: nil)
                // Two drawings can share the same logical text location.
                // Neither the neighboring attachment nor its private anchor
                // flag may replace this attachment's own identity or image.
                attributes.removeValue(forKey: .attachment)
                attributes.removeValue(forKey: .ooxmlDrawingID)
                attributes.removeValue(forKey: .ooxmlFloatingAnchor)
                value.addAttributes(attributes, range: NSRange(location: 0, length: value.length))
            }
            value.addAttribute(
                .ooxmlDrawingID,
                value: image.id,
                range: NSRange(location: 0, length: value.length)
            )
            if image.placement == .floating {
                value.addAttribute(.ooxmlFloatingAnchor, value: true, range: NSRange(location: 0, length: value.length))
            }
            mutable.insert(value, at: min(insertion.baseLocation, mutable.length))
        }


        document.projectInlinePresentation(into: mutable, paragraphTexts: OOXMLDocumentXML.editorParagraphTexts(mutable.string))
        let protectedPenalty = document.protectedPenaltyParagraphs
        if !protectedPenalty.isEmpty {
            let normalized = OOXMLDocumentXML.editorParagraphTexts(mutable.string)
            guard PenaltyML.same(normalized, document.paragraphTexts) else { throw OOXMLPackageError.unsafeTextMapping }
            var start = 0
            for (index, line) in normalized.enumerated() {
                let length = min(line.utf16.count + 1, mutable.length - start)
                if length > 0, protectedPenalty.contains(index) {
                    mutable.addAttribute(.ooxmlPenaltyParagraph, value: true,
                                         range: NSRange(location: start, length: length))
                    for span in document.penaltyInlineStyleSpans(at: index) where NSMaxRange(span) <= line.utf16.count {
                        mutable.addAttribute(.ooxmlPenaltyInlineStyleSafe, value: true,
                                             range: NSRange(location: start + span.location, length: span.length))
                    }
                }
                start += length
            }
        }

        let syntheticPageBreakLocations = OOXMLSectionProjection.insertPageBreakControls(
            documentLayout,
            into: mutable
        )
        if !syntheticPageBreakLocations.isEmpty {
            for index in images.indices {
                guard let location = images[index].editorUTF16Location else { continue }
                let shift = syntheticPageBreakLocations.filter { $0 <= location }.count
                if shift > 0 { images[index] = images[index].withEditorLocation(location + shift) }
            }
        }

        return OOXMLEditorProjection(attributedString: mutable, images: images)
    }

    /// AppKit imports tabs and line breaks differently across macOS releases and
    /// currently drops `w:cr` entirely. Normalize those characters from the OOXML
    /// source while retaining the attributes of all ordinary text.
    private static func normalizeSpecialCharacters(
        in value: NSMutableAttributedString,
        expectedParagraphs: [String]
    ) {
        let currentParagraphs = OOXMLDocumentXML.editorParagraphTexts(value.string)
        guard currentParagraphs.count == expectedParagraphs.count else { return }

        var paragraphRanges: [NSRange] = []
        var location = 0
        for (index, paragraph) in currentParagraphs.enumerated() {
            let length = (paragraph as NSString).length
            paragraphRanges.append(NSRange(location: location, length: length))
            location += length
            if index < currentParagraphs.count - 1 { location += 1 }
        }

        for index in expectedParagraphs.indices.reversed() {
            let range = paragraphRanges[index]
            let existing = value.string as NSString
            let specialRanges = (0..<range.length).compactMap { offset -> NSRange? in
                let character = existing.character(at: range.location + offset)
                return character == 0x0009 || character == 0x000C || character == 0x2028
                    ? NSRange(location: range.location + offset, length: 1)
                    : nil
            }
            for specialRange in specialRanges.reversed() {
                value.deleteCharacters(in: specialRange)
            }

            var plainOffset = 0
            var insertedCount = 0
            for character in expectedParagraphs[index] {
                if character == "\t" || character == "\u{2028}" || character == "\u{000C}" {
                    let insertionLocation = range.location + plainOffset + insertedCount
                    let attributes: [NSAttributedString.Key: Any]
                    if value.length > 0 {
                        let probe = min(insertionLocation, value.length - 1)
                        attributes = value.attributes(at: probe, effectiveRange: nil)
                    } else {
                        attributes = [:]
                    }
                    value.insert(
                        NSAttributedString(string: String(character), attributes: attributes),
                        at: insertionLocation
                    )
                    insertedCount += (String(character) as NSString).length
                } else {
                    plainOffset += (String(character) as NSString).length
                }
            }
        }
    }

    /// Removes only characters that occur in AppKit's known import view but not
    /// in the canonical OOXML paragraph. This is deliberately enabled only when
    /// the complete paragraph matches that importer view.
    private static func removeAppKitPhantomSpaces(
        in value: NSMutableAttributedString,
        importedParagraphs: [String],
        expectedParagraphs: [String]
    ) {
        let current = OOXMLDocumentXML.editorParagraphTexts(value.string)
        guard current.count == importedParagraphs.count,
              importedParagraphs.count == expectedParagraphs.count else { return }

        var starts: [Int] = []
        var location = 0
        for (index, paragraph) in current.enumerated() {
            starts.append(location)
            location += (paragraph as NSString).length
            if index < current.count - 1 { location += 1 }
        }

        for index in current.indices.reversed() {
            guard current[index] == importedParagraphs[index],
                  importedParagraphs[index] != expectedParagraphs[index] else { continue }
            let imported = importedParagraphs[index] as NSString
            let expected = expectedParagraphs[index] as NSString
            var importedOffset = 0
            var expectedOffset = 0
            var deletions: [Int] = []
            while importedOffset < imported.length {
                if expectedOffset < expected.length,
                   imported.character(at: importedOffset) == expected.character(at: expectedOffset) {
                    importedOffset += 1
                    expectedOffset += 1
                } else {
                    deletions.append(importedOffset)
                    importedOffset += 1
                }
            }
            guard expectedOffset == expected.length else { continue }
            for offset in deletions.reversed() {
                value.deleteCharacters(in: NSRange(location: starts[index] + offset, length: 1))
            }
        }
    }

    public func applying(
        original: OOXMLEditorSnapshot,
        edited: OOXMLEditorSnapshot
    ) throws -> Data {
        guard original != edited else { return originalData }
        guard let mainData = parts[Self.mainDocumentPath] else {
            throw OOXMLPackageError.missingMainDocument
        }

        let document = try OOXMLDocumentXML(data: mainData, preparingForEdit: true)
        var updatedParts = parts
        updatedParts[Self.mainDocumentPath] = try document.applying(original: original, edited: edited)
        try Self.materializeNumberingDefinitions(
            in: &updatedParts,
            edited: edited,
            catalog: numberingCatalog()
        )
        return try Self.createArchive(parts: updatedParts)
    }

    /// Runs the XML mapping and structural safety checks without rebuilding the
    /// complete ZIP. Intended for a debounced editor preflight.
    public func validate(
        original: OOXMLEditorSnapshot,
        edited: OOXMLEditorSnapshot
    ) throws {
        guard original != edited else { return }
        guard let mainData = parts[Self.mainDocumentPath] else {
            throw OOXMLPackageError.missingMainDocument
        }
        let document = try OOXMLDocumentXML(data: mainData, preparingForEdit: true)
        _ = try document.applying(original: original, edited: edited)
    }

    /// A lossless, narrow text transaction for callers with an explicit
    /// UTF-16 target. Preserves Word run properties and unrelated OPC parts.
    public func replacingPlainText(in range: NSRange, with replacement: String, editorText: String) throws -> Data {
        guard let main = parts[Self.mainDocumentPath], main.count <= 8 * 1024 * 1024 else {
            throw OOXMLPackageError.unsafeTextMapping
        }
        let document = try OOXMLDocumentXML(data: main, preparingForEdit: true)
        let changed = try document.replacingPlainText(range: range, with: replacement, editorText: editorText)
        return try dataByUpdatingParts(updating: [Self.mainDocumentPath: changed])
    }

    private func detectedFeatures() -> [OOXMLCompatibilityIssue] {
        let rules: [(id: String, path: String?, needle: String, title: String, detail: String)] = [
            ("headers", nil, "word/header", "Колонтитулы", "Колонтитулы отображаются отдельным слоем и сохраняются без изменений; редактирование пока отключено."),
            ("footers", nil, "word/footer", "Нижние колонтитулы", "Нижние колонтитулы отображаются отдельным слоем и сохраняются без изменений; редактирование пока отключено."),
            ("footnotes", "word/footnotes.xml", "", "Сноски", "Сноски сохраняются в пакете; их отдельный редактор ещё не подключён."),
            ("comments", "word/comments.xml", "", "Комментарии", "Комментарии сохраняются, но пока не отображаются в интерфейсе."),
            ("drawings", Self.mainDocumentPath, "<w:drawing", "Изображения", "Изображения читаются из DrawingML; неподдерживаемые форматы показываются точными заглушками."),
            ("math", Self.mainDocumentPath, "<m:oMath", "Формулы", "Формулы сохраняются как исходный OOXML и пока не редактируются."),
            ("tracked-changes", Self.mainDocumentPath, "<w:ins", "Исправления", "Существующие исправления сохраняются; принятие и отклонение ещё не подключено."),
            ("content-controls", Self.mainDocumentPath, "<w:sdt", "Поля документа", "Поля сохраняются. Поддерживаемые поля пеней меняются во вкладке «Расчёты»."),
            ("tables", Self.mainDocumentPath, "<w:tbl", "Таблицы", "Таблицы отображаются нативными ячейками и сохраняются через исходный OOXML; вложенные таблицы и часть расширенных свойств пока показываются упрощённо.")
        ]

        return rules.compactMap { rule in
            let found: Bool
            if let path = rule.path {
                if rule.needle.isEmpty {
                    found = parts[path] != nil
                } else {
                    found = parts[path].flatMap { String(data: $0, encoding: .utf8) }?.contains(rule.needle) == true
                }
            } else {
                found = parts.keys.contains { $0.hasPrefix(rule.needle) && $0.hasSuffix(".xml") }
            }
            guard found else { return nil }
            return OOXMLCompatibilityIssue(
                id: rule.id,
                severity: .information,
                title: rule.title,
                detail: rule.detail
            )
        }
    }

    private static func imagePlaceholder(for descriptor: OOXMLImageDescriptor) -> NSImage {
        let size = NSSize(
            width: min(max(descriptor.widthPoints, 60), 360),
            height: min(max(descriptor.heightPoints, 40), 240)
        )
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.controlBackgroundColor.setFill()
        NSBezierPath(rect: NSRect(origin: .zero, size: size)).fill()
        NSColor.separatorColor.setStroke()
        NSBezierPath(rect: NSRect(origin: .zero, size: size)).stroke()
        let title = descriptor.name ?? "Изображение"
        let text = descriptor.hasUnsupportedInlineCrop
            ? "🖼  \(title)\nОбрезка не показана"
            : "🖼  \(title)\n\(Int(descriptor.widthPoints)) × \(Int(descriptor.heightPoints)) pt"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        let textSize = text.size(withAttributes: attributes)
        text.draw(
            at: NSPoint(x: max(8, (size.width - textSize.width) / 2), y: max(8, (size.height - textSize.height) / 2)),
            withAttributes: attributes
        )
        image.unlockFocus()
        return image
    }

    public func dataByUpdatingParts(
        updating: [String: Data] = [:],
        removing: [String] = []
    ) throws -> Data {
        var updatedParts = parts
        for path in removing {
            updatedParts.removeValue(forKey: path)
        }
        for (path, data) in updating {
            updatedParts[path] = data
        }
        return try Self.createArchive(parts: updatedParts)
    }

    static func createArchive(parts: [String: Data]) throws -> Data {
        try DOCXArchive.make(parts: parts)
    }
}
#endif
