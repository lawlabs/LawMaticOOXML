#if os(macOS)
import Foundation
import AppKit

struct OOXMLDocumentXML {
    private struct TextSlot {
        let element: XMLElement
        let run: XMLElement?
        let originalText: String
        let logicalOffsetUTF16: Int
        let segmentIndex: Int
    }

    private struct Paragraph {
        let element: XMLElement
        let slots: [TextSlot]
        let logicalText: String
        let appKitPlainText: String
        let boundaryCharacters: [Character]

        var text: String { logicalText }
        var plainText: String {
            logicalText.replacingOccurrences(of: OOXMLImageCatalog.objectCharacter, with: "")
        }

        var isStructurallySimple: Bool {
            for child in element.children?.compactMap({ $0 as? XMLElement }) ?? [] {
                switch child.localElementName {
                case "pPr", "proofErr":
                    continue
                case "r":
                    let allowedRunChildren: Set<String> = ["rPr", "t", "tab", "br", "cr"]
                    let names = child.children?.compactMap { ($0 as? XMLElement)?.localElementName } ?? []
                    if names.contains(where: { !allowedRunChildren.contains($0) }) { return false }
                default:
                    return false
                }
            }
            return true
        }
    }

    private let document: XMLDocument
    private let paragraphs: [Paragraph]

    static func appendClipboardText(_ value: String, style: OOXMLEditorTextStyle, to paragraph: XMLElement) {
        paragraph.addTextRun(value: value, style: style)
    }

    static func literalWordText(in element: XMLElement) -> String {
        element.wordTextPreservingLiteralSpaces
    }

    /// Foundation can parse a whitespace-only preserved Word text leaf
    /// into a latent raw XML value. Once a nearby run or table mutates, the
    /// document serializer may discard that value despite xml:space.
    /// Before edits only, make these known literal-space leaves explicit.
    static func materializeLiteralSpaceNodes(in document: XMLDocument) throws {
        for node in try document.nodes(forXPath: "//*[local-name()='body']//*[local-name()='t' and not(*)]") {
            guard let source = node as? XMLElement, source.childCount == 0,
                  let namespace = source.uri,
                  namespace == "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
                    || namespace == "http://purl.oclc.org/ooxml/wordprocessingml/main",
                  let name = source.name, let parent = source.parent as? XMLElement,
                  let index = parent.indexOfChildIdentical(to: source) else { continue }
            let value = source.wordTextPreservingLiteralSpaces
            guard !value.isEmpty else { continue }
            // Assigning stringValue on the parsed element can append a second
            // copy of the latent literal. Replace this leaf, not its run.
            let explicit = XMLElement(name: name, stringValue: value)
            explicit.namespaces = source.namespaces?.compactMap { $0.copy() as? XMLNode }
            explicit.attributes = source.attributes?.compactMap { $0.copy() as? XMLNode }
            parent.replaceChild(at: index, with: explicit)
        }
    }

    init(data: Data, preparingForEdit: Bool = false) throws {
        document = try XMLDocument(data: data, options: [.nodePreserveAll])
        if preparingForEdit { try Self.materializeLiteralSpaceNodes(in: document) }
        let nodes = try document.nodes(forXPath: "//*[local-name()='body']//*[local-name()='p']")
        paragraphs = nodes.compactMap { node in
            guard let paragraphElement = node as? XMLElement else { return nil }
            // Foundation's relative XPath evaluation may escape the context node
            // when the paragraph is nested in a table cell and include content
            // from following cells. Walk this paragraph's own subtree instead.
            let contentNodes = Self.contentElements(in: paragraphElement)
            var logicalText = ""
            var appKitPlainText = ""
            var logicalOffset = 0
            var segmentIndex = 0
            var slots: [TextSlot] = []
            var boundaries: [Character] = []
            for element in contentNodes {
                if element.firstAncestor(localName: "pPr") != nil { continue }
                if element.firstAncestor(localName: "drawing") != nil { continue }
                if element.localElementName == "drawing" {
                    logicalText += OOXMLImageCatalog.objectCharacter
                    logicalOffset += 1
                    boundaries.append(Character(OOXMLImageCatalog.objectCharacter))
                    segmentIndex += 1
                    continue
                }
                if let specialCharacter = Self.editorCharacter(for: element) {
                    logicalText.append(specialCharacter)
                    appKitPlainText.append(specialCharacter)
                    logicalOffset += (String(specialCharacter) as NSString).length
                    boundaries.append(specialCharacter)
                    segmentIndex += 1
                    continue
                }
                let value = element.wordTextPreservingLiteralSpaces
                // AppKit turns an empty preserved `w:t` into one visible space.
                // Keep that importer-specific view solely for safe recognition;
                // the canonical editor projection still uses the real empty text.
                if value.isEmpty, element.xmlSpaceIsPreserved {
                    appKitPlainText.append(" ")
                } else {
                    appKitPlainText += value
                }
                slots.append(
                    TextSlot(
                        element: element,
                        run: element.firstAncestor(localName: "r"),
                        originalText: value,
                        logicalOffsetUTF16: logicalOffset,
                        segmentIndex: segmentIndex
                    )
                )
                logicalText += value
                logicalOffset += (value as NSString).length
            }
            return Paragraph(
                element: paragraphElement,
                slots: slots,
                logicalText: logicalText,
                appKitPlainText: appKitPlainText,
                boundaryCharacters: boundaries
            )
        }
    }

    var paragraphTexts: [String] { paragraphs.map(\.text) }
    var plainParagraphTexts: [String] { paragraphs.map(\.plainText) }
    var appKitPlainParagraphTexts: [String] { paragraphs.map(\.appKitPlainText) }

    var protectedPenaltyParagraphs: Set<Int> {
        Set(paragraphs.indices.filter { PenaltyML.protectsSeam(paragraphs[$0].element) })
    }

    /// Relative UTF-16 spans come from the same authoritative slots as the
    /// save writer. Only simple, direct authored prose is eligible; linked
    /// text/structure and even an unrelated SDT enclosing a paragraph are not.
    func penaltyInlineStyleSpans(at index: Int) -> [NSRange] {
        let paragraph = paragraphs[index]
        return paragraph.slots.compactMap { slot in
            guard Self.isPenaltyInlineStyleSlot(slot, in: paragraph), !slot.originalText.isEmpty else { return nil }
            return NSRange(location: slot.logicalOffsetUTF16, length: slot.originalText.utf16.count)
        }
    }

    private static func isPenaltyInlineStyleSlot(_ slot: TextSlot, in paragraph: Paragraph) -> Bool {
        guard let run = slot.run, run.parent === paragraph.element, slot.element.parent === run,
              slot.element.firstAncestor(localName: "sdt") == nil,
              run.uri == PenaltyML.word || run.uri == PenaltyML.strict else { return false }
        let children = (run.children ?? []).compactMap { $0 as? XMLElement }
        guard children.count == 1 || children.count == 2,
              children.filter({ $0.localElementName == "t" }).count == 1,
              children.allSatisfy({ $0.uri == run.uri && ["rPr", "t"].contains($0.localElementName) }) else { return false }
        if let props = children.first(where: { $0.localElementName == "rPr" }) {
            guard let prefix = run.prefix, let namespace = run.uri, (props.attributes ?? []).isEmpty,
                  (props.children ?? []).allSatisfy({ node in
                      if let element = node as? XMLElement {
                          return OOXMLRunStyleChange.canCopyRunProperty(element, prefix: prefix, namespace: namespace)
                      }
                      return node.kind == .text && node.stringValue?.allSatisfy(\.isWhitespace) == true
                  }) else { return false }
        }
        return true
    }

    /// Palette defined by WordprocessingML ST_HighlightColor. Arbitrary
    /// colored run shading is a different operation and is not translated.
    fileprivate static let inlineHighlightColors = [
        "black": "000000", "blue": "0000FF", "cyan": "00FFFF", "green": "00FF00",
        "magenta": "FF00FF", "red": "FF0000", "yellow": "FFFF00", "white": "FFFFFF",
        "darkBlue": "000080", "darkCyan": "008080", "darkGreen": "008000", "darkMagenta": "800080",
        "darkRed": "800000", "darkYellow": "808000", "darkGray": "808080", "lightGray": "C0C0C0"
    ]

    func projectInlinePresentation(into value: NSMutableAttributedString, paragraphTexts: [String]) {
        guard PenaltyML.same(paragraphTexts, self.paragraphTexts) else { return }
        func exactRGB(_ value: String) -> NSColor? {
            guard value.utf8.count == 6, let packed = Int(value, radix: 16) else { return nil }
            return NSColor(srgbRed: CGFloat((packed >> 16) & 255) / 255,
                           green: CGFloat((packed >> 8) & 255) / 255,
                           blue: CGFloat(packed & 255) / 255, alpha: 1)
        }
        var start = 0
        for (index, line) in paragraphTexts.enumerated() {
            for slot in paragraphs[index].slots {
                let length = slot.originalText.utf16.count
                guard length > 0, let run = slot.run,
                      let props = PenaltyML.child(run, "rPr"),
                      start + slot.logicalOffsetUTF16 + length <= value.length else { continue }
                let span = NSRange(location: start + slot.logicalOffsetUTF16, length: length)
                // Apple's import may produce a calibrated-space approximation
                // of Word's fixed RGB. The authored value is already sRGB.
                if let color = PenaltyML.child(props, "color"), PenaltyML.attr(color, "themeColor") == nil,
                   let raw = PenaltyML.attr(color, "val"), let authored = exactRGB(raw) {
                    value.addAttribute(.foregroundColor, value: authored, range: span)
                }
                if let name = PenaltyML.child(props, "highlight").flatMap({ PenaltyML.attr($0, "val") }) {
                    if name == "none" { value.removeAttribute(.backgroundColor, range: span) }
                    else if let rgb = Self.inlineHighlightColors[name], let color = exactRGB(rgb) {
                        value.addAttribute(.backgroundColor, value: color, range: span)
                    }
                }
                if let raw = PenaltyML.child(props, "vertAlign").flatMap({ PenaltyML.attr($0, "val") }),
                   ["subscript", "superscript", "baseline"].contains(raw) {
                    value.removeAttribute(.baselineOffset, range: span)
                    if raw == "baseline" { value.removeAttribute(.superscript, range: span) }
                    else { value.addAttribute(.superscript, value: raw == "subscript" ? -1 : 1, range: span) }
                }
            }
            start += line.utf16.count + 1
        }
    }

    private struct PenaltyFormattingWitness: Equatable {
        let controlSignatures: [String]
        let groups: [OOXMLPenaltyCalculation]

        init(document: XMLDocument) throws {
            controlSignatures = try PenaltyML.controls(in: document).map(PenaltyML.signature)
            let data = document.xmlData(options: [.nodePreserveAll])
            groups = try PenaltyML.Inventory(parts: [OOXMLPackage.mainDocumentPath: data]).groups.map(\.descriptor)
        }
    }

    private static func contentElements(in paragraph: XMLElement, includingCommentMarkers: Bool = false) -> [XMLElement] {
        let supported: Set<String> = ["t", "drawing", "tab", "br", "cr"]
        let wanted = includingCommentMarkers ? supported.union(CommentPoint.markerNames) : supported
        var result: [XMLElement] = []

        func visit(_ element: XMLElement) {
            guard let name = element.localElementName else { return }
            if name == "pPr" { return }
            if wanted.contains(name) {
                result.append(element)
                // DrawingML can itself contain text-like elements. The drawing
                // is one protected object in the editor, not editable body text.
                if name == "drawing" { return }
            }
            for child in element.children?.compactMap({ $0 as? XMLElement }) ?? [] {
                visit(child)
            }
        }

        for child in paragraph.children?.compactMap({ $0 as? XMLElement }) ?? [] {
            visit(child)
        }
        return result
    }

    private struct CommentPoint: Equatable {
        static let markerNames: Set<String> = ["commentRangeStart", "commentRangeEnd", "commentReference"]
        let kind: String
        let id: String
        let offset: Int
    }

    private struct CommentTextEdit {
        let start: Int
        let end: Int
        let delta: Int
        let mayBeInsertion: Bool

        func intersects(_ lower: Int, _ upper: Int) -> Bool {
            // Insertion at a comment boundary cannot be assigned to either side
            // from snapshots alone. The ambiguity window includes both ends.
            if mayBeInsertion { return start <= upper && lower <= end }
            if lower == upper { return start < lower && lower < end }
            return start < upper && lower < end
        }
    }

    private func commentPoints() throws -> [CommentPoint] {
        let supported = ["http://schemas.openxmlformats.org/wordprocessingml/2006/main",
                         "http://purl.oclc.org/ooxml/wordprocessingml/main"]
        let names = CommentPoint.markerNames
        let allMarkers = try document.nodes(forXPath: "//*[local-name()='body']//*"
            + "[local-name()='commentRangeStart' or local-name()='commentRangeEnd' or local-name()='commentReference']")
            .compactMap { $0 as? XMLElement }
            .filter { $0.uri.map(supported.contains) == true }
        guard !allMarkers.isEmpty else { return [] }
        var result: [CommentPoint] = []
        var reached: Set<ObjectIdentifier> = []
        var base = 0
        for paragraph in paragraphs {
            var offset = base
            for element in Self.contentElements(in: paragraph.element, includingCommentMarkers: true) {
                guard element.firstAncestor(localName: "pPr") == nil,
                      element.firstAncestor(localName: "drawing") == nil else { continue }
                if let name = element.localElementName, names.contains(name) {
                    guard let namespace = element.uri, supported.contains(namespace) else { continue }
                    guard reached.insert(ObjectIdentifier(element)).inserted,
                          let id = element.attribute(forLocalName: "id", uri: namespace)?.stringValue, !id.isEmpty
                    else { throw OOXMLPackageError.unsafeCommentAnchorEdit }
                    result.append(.init(kind: name, id: id, offset: offset))
                } else if element.localElementName == "drawing" {
                    offset += OOXMLImageCatalog.objectCharacter.utf16.count
                } else if let value = Self.editorCharacter(for: element) {
                    offset += String(value).utf16.count
                } else {
                    offset += element.wordTextPreservingLiteralSpaces.utf16.count
                }
            }
            guard offset == base + paragraph.text.utf16.count else {
                throw OOXMLPackageError.unsafeCommentAnchorEdit
            }
            base = offset + 1
        }
        guard reached == Set(allMarkers.map(ObjectIdentifier.init)) else {
            throw OOXMLPackageError.unsafeCommentAnchorEdit
        }
        return result
    }

    private static func commentTextEdit(old: String, new: String, base: Int) -> CommentTextEdit? {
        guard !sameUTF16(old, new) else { return nil }
        // Every smallest single edit is considered, not just the first
        // longest-prefix match. A deleted repeated character could belong
        // to either side of the marker, even with identical final snapshots.
        let oldCode = old.utf16, newCode = new.utf16
        let prefix = zip(oldCode, newCode).prefix { $0.0 == $0.1 }.count
        let suffix = zip(oldCode.reversed(), newCode.reversed()).prefix { $0.0 == $0.1 }.count
        let shortest = min(oldCode.count, newCode.count)
        let kept = min(shortest, prefix + suffix)
        return .init(start: base + kept - suffix, end: base + oldCode.count - kept + prefix,
                     delta: newCode.count - oldCode.count, mayBeInsertion: kept == oldCode.count)
    }

    private func expectedCommentPoints(original: [String], edited: [String]) throws -> [CommentPoint] {
        let points = try commentPoints()
        guard !points.isEmpty else { return [] }
        let edits: [CommentTextEdit]
        if original.count == edited.count {
            var base = 0
            edits = zip(original, edited).compactMap { old, new in
                defer { base += old.utf16.count + 1 }
                return Self.commentTextEdit(old: old, new: new, base: base)
            }
        } else {
            edits = [Self.commentTextEdit(old: original.joined(separator: "\n"),
                                          new: edited.joined(separator: "\n"), base: 0)].compactMap { $0 }
        }
        guard !edits.isEmpty else { return points }
        // Points from the same comment can span multiple paragraphs; protect
        // the whole interval and do not infer missing/duplicate endpoints.
        for group in Dictionary(grouping: points, by: \.id).values {
            let refs = group.filter { $0.kind == "commentReference" }
            let starts = group.filter { $0.kind == "commentRangeStart" }
            let ends = group.filter { $0.kind == "commentRangeEnd" }
            guard refs.count == 1, starts.count == ends.count, starts.count <= 1,
                  (starts.first?.offset ?? 0) <= (ends.first?.offset ?? 0) else {
                throw OOXMLPackageError.unsafeCommentAnchorEdit
            }
            let reference = refs[0].offset
            guard !edits.contains(where: { edit in
                edit.intersects(reference, reference)
                    || (starts.first.map { edit.intersects($0.offset, ends[0].offset) } ?? false)
            }) else { throw OOXMLPackageError.unsafeCommentAnchorEdit }
        }
        return points.map { point in
            let shift = edits.lazy.filter { $0.end <= point.offset }.reduce(0) { $0 + $1.delta }
            return CommentPoint(kind: point.kind, id: point.id, offset: point.offset + shift)
        }
    }

    private static func validateCommentPoints(_ points: [CommentPoint], paragraphs: [String], in data: Data) throws {
        guard !points.isEmpty else { return }
        let reopened = try Self(data: data)
        guard try reopened.commentPoints() == points,
              reopened.paragraphTexts.elementsEqual(paragraphs, by: Self.sameUTF16)
        else { throw OOXMLPackageError.unsafeCommentAnchorEdit }
    }

    func applying(original: OOXMLEditorSnapshot, edited: OOXMLEditorSnapshot) throws -> Data {
        let originalParagraphs = Self.editorParagraphTexts(original.text)
        let editedParagraphs = Self.editorParagraphTexts(edited.text)

        guard originalParagraphs.count == paragraphTexts.count,
              zip(originalParagraphs, paragraphTexts).allSatisfy({ Self.sameUTF16($0.0, $0.1) }) else {
            throw OOXMLPackageError.unsafeTextMapping
        }

        let expectedComments = try expectedCommentPoints(original: originalParagraphs, edited: editedParagraphs)

        if originalParagraphs.count != editedParagraphs.count {
            let protectedBefore = try PenaltyML.controls(in: document).filter {
                PenaltyML.rawTag($0)?.hasPrefix(PenaltyML.prefix) == true
            }.map(PenaltyML.signature)
            let knownBefore: [OOXMLPenaltyCalculation] = protectedBefore.isEmpty ? [] :
                try PenaltyML.Inventory(parts: [OOXMLPackage.mainDocumentPath: document.xmlData(options: [.nodePreserveAll])])
                    .groups.map(\.descriptor)
            let rebuilt = try applyingStructuralParagraphChange(
                originalParagraphs: originalParagraphs,
                editedParagraphs: editedParagraphs,
                originalSnapshot: original, editedSnapshot: edited
            )
            if !protectedBefore.isEmpty {
                let after = try PenaltyML.controls(in: PenaltyML.parse(rebuilt)).filter {
                    PenaltyML.rawTag($0)?.hasPrefix(PenaltyML.prefix) == true
                }.map(PenaltyML.signature)
                let knownAfter = try PenaltyML.Inventory(parts: [OOXMLPackage.mainDocumentPath: rebuilt])
                    .groups.map(\.descriptor)
                guard after == protectedBefore, knownAfter == knownBefore else {
                    throw OOXMLPenaltyCalculationError.unsupportedCalculation
                }
            }
            try Self.validateCommentPoints(expectedComments, paragraphs: editedParagraphs, in: rebuilt)
            return rebuilt
        }

        let protectedCalculations = protectedPenaltyParagraphs
        var penaltyFormattingWitness: PenaltyFormattingWitness?
        var originalGlobalUTF16Offset = 0
        var editedGlobalUTF16Offset = 0
        for index in paragraphs.indices {
            let paragraph = paragraphs[index]
            let newText = editedParagraphs[index]
            if protectedCalculations.contains(index),
               !Self.sameUTF16(paragraph.text, newText) || original.paragraphStyle(at: index) != edited.paragraphStyle(at: index) {
                throw OOXMLPenaltyCalculationError.unsupportedCalculation
            }
            guard Self.objectCharacters(in: paragraph.text) == Self.objectCharacters(in: newText) else {
                throw OOXMLPackageError.unsafeDrawingEdit
            }
            let newBoundaries = Self.boundaryCharacters(in: newText)
            let newSegments = Self.textSegments(in: newText, boundaries: newBoundaries)
            let needsNewTextSlot = newSegments.indices.contains { segmentIndex in
                !newSegments[segmentIndex].isEmpty
                    && !paragraph.slots.contains { $0.segmentIndex == segmentIndex }
            }
            if newBoundaries != paragraph.boundaryCharacters || needsNewTextSlot {
                guard !newText.contains(OOXMLImageCatalog.objectCharacter),
                      paragraph.isStructurallySimple else {
                    throw OOXMLPackageError.unsafeStructuralParagraphEdit
                }
                replaceSimpleContent(
                    of: paragraph,
                    with: newText,
                    paragraphIndex: index,
                    snapshot: edited
                )
                originalGlobalUTF16Offset += (paragraph.text as NSString).length
                editedGlobalUTF16Offset += (newText as NSString).length
                if index < paragraphs.count - 1 {
                    originalGlobalUTF16Offset += 1
                    editedGlobalUTF16Offset += 1
                }
                continue
            }

            var slotTexts = paragraph.slots.map(\.originalText)
            var slotOffsets = paragraph.slots.map(\.logicalOffsetUTF16)
            if !Self.sameUTF16(paragraph.text, newText) {
                var segmentStart = 0
                for segmentIndex in newSegments.indices {
                    let indices = paragraph.slots.indices.filter { paragraph.slots[$0].segmentIndex == segmentIndex }
                    if !indices.isEmpty {
                        let redistributed = Self.redistribute(
                            oldSlotTexts: indices.map { paragraph.slots[$0].originalText },
                            newText: newSegments[segmentIndex]
                        )
                        var offset = segmentStart
                        for (position, slotIndex) in indices.enumerated() {
                            slotTexts[slotIndex] = redistributed[position]
                            slotOffsets[slotIndex] = offset
                            offset += redistributed[position].utf16.count
                        }
                    }
                    segmentStart += newSegments[segmentIndex].utf16.count
                    if segmentIndex < newBoundaries.count {
                        segmentStart += String(newBoundaries[segmentIndex]).utf16.count
                    }
                }
            }

            let updates = try paragraph.slots.enumerated().map { slotIndex, slot in
                let value = slotTexts[slotIndex]
                let unchanged = Self.sameUTF16(slot.originalText, value)
                let pieces = try Self.formattingPieces(
                    oldText: slot.originalText,
                    newText: value,
                    originalOffset: originalGlobalUTF16Offset + slot.logicalOffsetUTF16,
                    editedOffset: editedGlobalUTF16Offset + slotOffsets[slotIndex],
                    original: original,
                    edited: edited,
                    unchanged: unchanged
                )
                return SlotUpdate(slot: slot, text: value, unchanged: unchanged, pieces: pieces)
            }
            if protectedCalculations.contains(index), updates.contains(where: \.changesFormatting) {
                guard updates.allSatisfy({
                    !$0.changesFormatting || ($0.unchanged && Self.isPenaltyInlineStyleSlot($0.slot, in: paragraph))
                }) else { throw OOXMLPenaltyCalculationError.unsupportedCalculation }
                if penaltyFormattingWitness == nil {
                    penaltyFormattingWitness = try PenaltyFormattingWitness(document: document)
                }
            }
            // All text slots of a mixed run must be mapped before any of its
            // original DOM nodes move. A per-slot split can detach later slots.
            let mixedRunIDs = Set(updates.compactMap { update -> ObjectIdentifier? in
                guard update.changesFormatting, let run = update.slot.run,
                      run.children?.contains(where: { node in
                          (node as? XMLElement).map(Self.isAuthoredPageBreak) ?? false
                      }) == true else { return nil }
                return ObjectIdentifier(run)
            })
            var mixedUpdates: [ObjectIdentifier: [SlotUpdate]] = [:]
            for update in updates {
                let slot = update.slot
                if let run = slot.run, mixedRunIDs.contains(ObjectIdentifier(run)) {
                    mixedUpdates[ObjectIdentifier(run), default: []].append(update)
                } else if update.changesFormatting {
                    try Self.applyFormatting(update.pieces, text: update.text, to: slot, in: paragraph)
                } else if !update.unchanged {
                    slot.element.stringValue = update.text
                    slot.element.setXMLSpacePreserveIfNeeded(for: update.text)
                }
            }
            for group in mixedUpdates.values {
                try Self.applyFormattingAroundPageBreak(group, in: paragraph)
            }

            if let editedStyle = edited.paragraphStyle(at: index),
               original.paragraphStyle(at: index) != editedStyle {
                let preservesTabs = original.paragraphs[safe:index]?.tabParagraphOrigin != nil
                let addsExplicitTabs = !preservesTabs
                    && original.paragraphStyle(at:index)?.tabStops != editedStyle.tabStops
                if var originalStyle = original.paragraphStyle(at: index),
                   originalStyle.alignment != editedStyle.alignment {
                    originalStyle.alignment = editedStyle.alignment
                    if originalStyle == editedStyle {
                        try Self.applyParagraphAlignment(editedStyle.alignment, to: paragraph.element)
                    } else {
                        paragraph.element.apply(style: editedStyle, writesNewTabs: addsExplicitTabs)
                    }
                } else if let originalStyle = original.paragraphStyle(at: index),
                          Self.differsOnlyByNumbering(originalStyle, editedStyle) {
                    paragraph.element.applyNumbering(
                        numID: editedStyle.numberingID,
                        level: editedStyle.numberingLevel
                    )
                } else {
                    paragraph.element.apply(style: editedStyle, writesNewTabs: addsExplicitTabs)
                }
            }

            originalGlobalUTF16Offset += (paragraph.text as NSString).length
            editedGlobalUTF16Offset += (newText as NSString).length
            if index < paragraphs.count - 1 {
                originalGlobalUTF16Offset += 1
                editedGlobalUTF16Offset += 1
            }
        }

        let data = document.xmlData(options: [.nodePreserveAll])
        if let before = penaltyFormattingWitness {
            let reopened = try PenaltyML.parse(data)
            guard try PenaltyFormattingWitness(document: reopened) == before,
                  try Self(data: data).paragraphTexts.elementsEqual(editedParagraphs, by: Self.sameUTF16)
            else { throw OOXMLPenaltyCalculationError.unsupportedCalculation }
        }
        try Self.validateCommentPoints(expectedComments, paragraphs: editedParagraphs, in: data)
        return data
    }

    private static func sameUTF16(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf16.elementsEqual(rhs.utf16)
    }

    /// Edit one literal text leaf without translating the layout engine's
    /// font-fallback projection back into Word run formatting.
    func replacingPlainText(range: NSRange, with replacement: String, editorText: String) throws -> Data {
        let refusal = OOXMLPackageError.unsafeTextMapping
        guard document.dtd == nil, !replacement.isEmpty, replacement.utf16.count <= 100_000,
              replacement.unicodeScalars.allSatisfy({
                  $0.value >= 32 && ![0x2028, 0x2029, 0xFFFC, 0xFFFE, 0xFFFF].contains($0.value)
              }),
              range.location >= 0, range.location != NSNotFound, range.length >= 0,
              range.location <= editorText.utf16.count,
              range.length <= editorText.utf16.count - range.location,
              Range(range, in: editorText) != nil else { throw refusal }
        func atBoundary(_ offset: Int, of value: NSString) -> Bool {
            offset == value.length || value.rangeOfComposedCharacterSequence(at: offset).location == offset
        }
        let editorUTF16 = editorText as NSString
        guard atBoundary(range.location, of: editorUTF16),
              atBoundary(NSMaxRange(range), of: editorUTF16) else { throw refusal }
        let editorParagraphs = Self.editorParagraphTexts(editorText)
        let baseline = paragraphTexts
        func same(_ lhs: [String], _ rhs: [String]) -> Bool {
            lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { Self.sameUTF16($0.0, $0.1) }
        }
        guard same(baseline, editorParagraphs) else { throw refusal }

        var offset = 0
        guard let index = baseline.firstIndex(where: { value in
            if range.location <= offset + value.utf16.count { return true }
            offset += value.utf16.count + 1
            return false
        }) else { throw refusal }
        let paragraph = paragraphs[index]
        let relative = range.location - offset
        let text = baseline[index] as NSString
        let word = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
        guard range.length <= text.length - relative,
              paragraph.isStructurallySimple,
              paragraph.element.uri == word,
              let root = document.rootElement(), root.uri == word,
              let body = root.elements(forLocalName: "body", uri: word).first,
              paragraph.element.parent === body,
              paragraph.element.elements(forLocalName: "pPr", uri: word).allSatisfy({
                  $0.elements(forLocalName: "sectPr", uri: word).isEmpty
                  && $0.elements(forLocalName: "numPr", uri: word).isEmpty
              })
        else { throw OOXMLPackageError.unsafeStructuralParagraphEdit }

        var fieldDepth = 0
        for node in try document.nodes(forXPath: "//*[local-name()='body']//*[local-name()='p' or local-name()='fldChar']") {
            if node === paragraph.element { break }
            guard let element = node as? XMLElement, element.uri == word, element.localElementName == "fldChar" else {
                continue
            }
            switch element.attribute(forLocalName: "fldCharType", uri: word)?.stringValue {
            case "begin": fieldDepth += 1
            case "end":
                guard fieldDepth > 0 else { throw OOXMLPackageError.unsafeStructuralParagraphEdit }
                fieldDepth -= 1
            default: break
            }
        }
        guard fieldDepth == 0 else { throw OOXMLPackageError.unsafeStructuralParagraphEdit }

        let possible = paragraph.slots.filter {
            $0.logicalOffsetUTF16 <= relative
                 && relative + range.length <= $0.logicalOffsetUTF16 + $0.originalText.utf16.count
        }
        // At a run seam there is no unique original style. For a caret,
        // refuse the seam rather than choose a run arbitrarily.
        guard possible.count == 1, let slot = possible.first, let run = slot.run,
              run.parent === paragraph.element, run.uri == word, slot.element.parent === run,
              slot.element.localElementName == "t", slot.element.uri == word,
              slot.element.children?.allSatisfy({ $0.kind == .text }) != false,
              (run.children ?? []).allSatisfy({
                  guard let element = $0 as? XMLElement else { return $0.kind == .text && $0.stringValue?.allSatisfy(\.isWhitespace) == true }
                  return element.uri == word && (element.localElementName == "rPr" || element.localElementName == "t")
              })
        else { throw OOXMLPackageError.unsafeStructuralParagraphEdit }

        let tokenRange = NSRange(location: relative - slot.logicalOffsetUTF16, length: range.length)
        let token = slot.originalText as NSString
        guard atBoundary(tokenRange.location, of: token),
              atBoundary(NSMaxRange(tokenRange), of: token),
              Range(tokenRange, in: slot.originalText) != nil else { throw refusal }
        let copied = token.replacingCharacters(in: tokenRange, with: replacement)
        slot.element.stringValue = copied
        if !slot.element.xmlSpaceIsPreserved { slot.element.setXMLSpacePreserveIfNeeded(for: copied) }

        let result = document.xmlData(options: [.nodePreserveAll])
        var expected = baseline
        expected[index] = text.replacingCharacters(in: NSRange(location: relative, length: range.length),
                                                   with: replacement)
        guard same(try Self(data: result).paragraphTexts, expected) else { throw refusal }
        return result
    }

    private struct FormattingPiece {
        var length: Int
        let change: OOXMLRunStyleChange
    }

    private struct SlotUpdate {
        let slot: TextSlot
        let text: String
        let unchanged: Bool
        let pieces: [FormattingPiece]

        var changesFormatting: Bool { pieces.contains { !$0.change.isEmpty } }
    }

    /// The imported projection can split a single Word run many times. A
    /// comparison at just the first offset changes the whole run or misses an
    /// inner selection. Compare spans; coalesce equal deltas (including no-op
    /// spans caused by non-formatting AppKit attributes).
    private static func formattingPieces(
        oldText: String, newText: String, originalOffset: Int, editedOffset: Int,
        original: OOXMLEditorSnapshot, edited: OOXMLEditorSnapshot, unchanged: Bool
    ) throws -> [FormattingPiece] {
        let length = newText.utf16.count
        guard length > 0 else { return [] }
        let first = original.textRun(atUTF16Offset: originalOffset)
        if !unchanged, let first, NSMaxRange(first.range) < originalOffset + oldText.utf16.count {
            // A text edit within a run that the importer projected with mixed
            // styling needs an explicit text+style mapping. Do not guess which
            // original character styles the new positions should override.
            throw OOXMLPackageError.unsafeRunFormatting
        }
        var pieces: [FormattingPiece] = []
        var cursor = 0
        while cursor < length {
            let from = unchanged ? original.textRun(atUTF16Offset: originalOffset + cursor) : first
            guard let to = edited.textRun(atUTF16Offset: editedOffset + cursor) else {
                throw OOXMLPackageError.unsafeTextMapping
            }
            let oldEnd = unchanged ? from.map { NSMaxRange($0.range) - originalOffset } ?? length : length
            let end = min(length, oldEnd, NSMaxRange(to.range) - editedOffset)
            guard end > cursor, from != nil || oldText.isEmpty else {
                throw OOXMLPackageError.unsafeTextMapping
            }
            let change = OOXMLRunStyleChange(from: from?.style ?? .init(), to: to.style)
            guard change.hasRepresentableHighlight else { throw OOXMLPackageError.unsafeRunFormatting }
            if pieces.last?.change == change {
                pieces[pieces.count - 1].length += end - cursor
            } else {
                pieces.append(FormattingPiece(length: end - cursor, change: change))
            }
            cursor = end
        }
        return pieces
    }

    private static func applyFormatting(
        _ pieces: [FormattingPiece], text: String, to slot: TextSlot, in paragraph: Paragraph
    ) throws {
        guard let run = slot.run,
              run.parent === paragraph.element,
              slot.element.parent === run,
              let name = run.name, let colon = name.firstIndex(of: ":") else {
            throw OOXMLPackageError.unsafeRunFormatting
        }
        let prefix = String(name[..<colon])
        let namespace = run.uri ?? run.resolveNamespace(forName: name)?.stringValue
        guard namespace == "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
                || namespace == "http://purl.oclc.org/ooxml/wordprocessingml/main" else {
            throw OOXMLPackageError.unsafeRunFormatting
        }
        let children = (run.children ?? []).compactMap { $0 as? XMLElement }
        let properties = children.first { $0.name == "\(prefix):rPr" }
        // Only a plain, single-text run can be cloned. Do not duplicate run-
        // level foreign identifiers, revisions, field tokens, or DrawingML.
        // Leave the surrounding links, bookmarks, formulas and XML parts alone.
        let safeRunAttributes: Set<String> = ["\(prefix):rsidR", "\(prefix):rsidRPr", "\(prefix):rsidDel"]
        guard slot.element.name == "\(prefix):t",
              children.count == (properties == nil ? 1 : 2),
              children.contains(where: { $0 === slot.element }),
              (run.children ?? []).allSatisfy({ node in
                  node.kind == .element || (node.kind == .text && node.stringValue?.allSatisfy(\.isWhitespace) == true)
              }),
              (pieces.count == 1 || ((run.attributes ?? []).allSatisfy { safeRunAttributes.contains($0.name ?? "") }
                  && (slot.element.attributes ?? []).allSatisfy { $0.name == "xml:space" }
                  && (slot.element.children ?? []).allSatisfy { $0.kind == .text }
                  && (properties?.attributes ?? []).isEmpty
                  && (properties?.children ?? []).allSatisfy { node in
                      if node.kind == .text { return node.stringValue?.allSatisfy(\.isWhitespace) == true }
                      return node.kind == .element && node.name?.hasPrefix("\(prefix):") == true
                          && node.localElementName != "rPrChange"
                  })) else { throw OOXMLPackageError.unsafeRunFormatting }

        if pieces.count == 1, let piece = pieces.first {
            if !sameUTF16(slot.originalText, text) {
                slot.element.stringValue = text
                slot.element.setXMLSpacePreserveIfNeeded(for: text)
            }
            piece.change.apply(to: run, prefix: prefix)
            return
        }

        guard let index = paragraph.element.indexOfChildIdentical(to: run) else {
            throw OOXMLPackageError.unsafeRunFormatting
        }
        let nsText = text as NSString
        var replacements: [XMLElement] = []
        var cursor = 0
        for piece in pieces {
            let end = cursor + piece.length
            // A split between a UTF-16 surrogate pair would introduce U+FFFD.
            if end < nsText.length && (0xDC00...0xDFFF).contains(nsText.character(at: end)) {
                throw OOXMLPackageError.unsafeRunFormatting
            }
            guard let clone = run.copy() as? XMLElement,
                  let cloneText = clone.children?.compactMap({ $0 as? XMLElement }).first(where: {
                      $0.name == "\(prefix):t"
                  }) else { throw OOXMLPackageError.unsafeRunFormatting }
            let value = nsText.substring(with: NSRange(location: cursor, length: piece.length))
            cloneText.stringValue = value
            // Keep an explicit preserve rule already on the source. Add the
            // rule if whitespace is exposed at one of the new split edges.
            if !cloneText.xmlSpaceIsPreserved {
                cloneText.setXMLSpacePreserveIfNeeded(for: value)
            }
            piece.change.apply(to: clone, prefix: prefix)
            replacements.append(clone)
            cursor = end
        }
        run.detach()
        for (offset, replacement) in replacements.enumerated() {
            paragraph.element.insertChild(replacement, at: index + offset)
        }
    }

    /// One conservative exception to the plain-run writer: an authored page
    /// break can stay with the original properties while adjacent text gets
    /// independently formatted. Never restructure tabs, other controls,
    /// fields, revisions, or drawing runs through this path.
    private static func applyFormattingAroundPageBreak(
        _ updates: [SlotUpdate], in paragraph: Paragraph
    ) throws {
        guard let first = updates.first, let run = first.slot.run,
              run.parent === paragraph.element,
              let name = run.name, let colon = name.firstIndex(of: ":"),
              let namespace = wordNamespace(of: run),
              updates.allSatisfy(\.unchanged),
              let index = paragraph.element.indexOfChildIdentical(to: run) else {
            throw OOXMLPackageError.unsafeRunFormatting
        }
        let prefix = String(name[..<colon])
        let children = (run.children ?? []).compactMap { $0 as? XMLElement }
        let properties = children.first { $0.localElementName == "rPr" }
        let safeRunAttributes: Set<String> = ["\(prefix):rsidR", "\(prefix):rsidRPr", "\(prefix):rsidDel"]
        guard (run.attributes ?? []).allSatisfy({
                  safeRunAttributes.contains($0.name ?? "") && namespaceURI(of: $0, in: run) == namespace
              }),
              (run.children ?? []).allSatisfy({ node in
                  node.kind == .element || node.kind == .comment
                      || (node.kind == .text && node.stringValue?.allSatisfy(\.isWhitespace) == true)
              }),
              properties.map({
                  children.first === $0 && $0.name == "\(prefix):rPr" && wordNamespace(of: $0) == namespace
              }) ?? true,
              (properties?.attributes ?? []).isEmpty,
              (properties?.children ?? []).allSatisfy({ node in
                  if node.kind == .text { return node.stringValue?.allSatisfy(\.isWhitespace) == true }
                  return (node as? XMLElement).map {
                      OOXMLRunStyleChange.canCopyRunProperty($0, prefix: prefix, namespace: namespace)
                  } ?? false
              }) else { throw OOXMLPackageError.unsafeRunFormatting }

        let byElement = Dictionary(uniqueKeysWithValues: updates.map { (ObjectIdentifier($0.slot.element), $0) })
        let content = children.filter { $0 !== properties }
        guard content.allSatisfy({ node in
            guard wordNamespace(of: node) == namespace else { return false }
            if isAuthoredPageBreak(node) { return true }
            return node.localElementName == "t" && byElement[ObjectIdentifier(node)] != nil
                && (node.attributes ?? []).allSatisfy { $0.name == "xml:space" }
                && (node.children ?? []).allSatisfy { $0.kind == .text }
        }), content.contains(where: isAuthoredPageBreak) else {
            throw OOXMLPackageError.unsafeRunFormatting
        }

        let plain = paragraph.text as NSString
        let leadingBreaks = content.prefix(while: isAuthoredPageBreak).count
        var position = first.slot.logicalOffsetUTF16 - leadingBreaks
        let unchanged = OOXMLRunStyleChange(from: .init(), to: .init())
        var fragments: [(change: OOXMLRunStyleChange, nodes: [XMLNode])] = []
        var interstitial: [XMLNode] = []
        var beforeProperties: [XMLNode] = []
        func isComposedBoundary(_ offset: Int) -> Bool {
            offset == plain.length || (offset >= 0 && offset < plain.length
                && plain.rangeOfComposedCharacterSequence(at: offset).location == offset)
        }
        func appendFragment(_ node: XMLNode, change: OOXMLRunStyleChange, length: Int) throws {
            if (fragments.last?.change ?? unchanged) != change && !isComposedBoundary(position) {
                throw OOXMLPackageError.unsafeRunFormatting
            }
            if fragments.last?.change != change {
                fragments.append((change, []))
            }
            fragments[fragments.count - 1].nodes.append(contentsOf: interstitial)
            interstitial.removeAll(keepingCapacity: true)
            fragments[fragments.count - 1].nodes.append(node)
            position += length
        }

        for node in run.children ?? [] {
            if node === properties {
                beforeProperties = interstitial
                interstitial.removeAll(keepingCapacity: true)
                continue
            }
            guard let element = node as? XMLElement else {
                // Preserve comments and indentation, without manufacturing a
                // separate text run for XML-only whitespace.
                interstitial.append(node)
                continue
            }
            if isAuthoredPageBreak(element) {
                try appendFragment(element, change: unchanged, length: 1)
                continue
            }
            guard let update = byElement[ObjectIdentifier(element)],
                  update.slot.logicalOffsetUTF16 == position else {
                throw OOXMLPackageError.unsafeRunFormatting
            }
            let value = update.text as NSString
            if !update.changesFormatting || update.pieces.count == 1 {
                try appendFragment(element, change: update.pieces.first?.change ?? unchanged, length: value.length)
                continue
            }
            var cursor = 0
            for piece in update.pieces {
                let end = cursor + piece.length
                guard end <= value.length, (end == value.length || isComposedBoundary(position + piece.length)),
                      let copy = element.copy() as? XMLElement else {
                    throw OOXMLPackageError.unsafeRunFormatting
                }
                let text = value.substring(with: NSRange(location: cursor, length: piece.length))
                copy.stringValue = text
                if !copy.xmlSpaceIsPreserved { copy.setXMLSpacePreserveIfNeeded(for: text) }
                try appendFragment(copy, change: piece.change, length: piece.length)
                cursor = end
            }
            guard cursor == value.length else { throw OOXMLPackageError.unsafeRunFormatting }
        }
        guard !fragments.isEmpty, (fragments.last?.change == unchanged || isComposedBoundary(position)),
              let shell = run.copy() as? XMLElement else { throw OOXMLPackageError.unsafeRunFormatting }
        fragments[fragments.count - 1].nodes.append(contentsOf: interstitial)
        for child in shell.children ?? [] where child.name != "\(prefix):rPr" { child.detach() }

        let replacements = try fragments.map { fragment -> XMLElement in
            guard let replacement = shell.copy() as? XMLElement else { throw OOXMLPackageError.unsafeRunFormatting }
            fragment.change.apply(to: replacement, prefix: prefix)
            return replacement
        }
        // Move each original marker exactly once. Its position, attributes and
        // run properties remain intact, even when both neighbouring spans vary.
        for (replacement, fragment) in zip(replacements, fragments) {
            for node in fragment.nodes {
                node.detach()
                replacement.addChild(node)
            }
        }
        for node in beforeProperties.reversed() {
            node.detach()
            replacements[0].insertChild(node, at: 0)
        }
        run.detach()
        for (offset, replacement) in replacements.enumerated() {
            paragraph.element.insertChild(replacement, at: index + offset)
        }
    }

    fileprivate static func namespaceURI(of node: XMLNode, in element: XMLElement) -> String? {
        node.uri ?? element.resolveNamespace(forName: node.name ?? "")?.stringValue
    }

    private static func wordNamespace(of element: XMLElement) -> String? {
        let namespace = namespaceURI(of: element, in: element)
        return namespace == "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
            || namespace == "http://purl.oclc.org/ooxml/wordprocessingml/main" ? namespace : nil
    }

    private static func isAuthoredPageBreak(_ element: XMLElement) -> Bool {
        guard element.localElementName == "br", let namespace = wordNamespace(of: element) else { return false }
        return element.attribute(forLocalName: "type", uri: namespace)?.stringValue == "page"
    }

    /// Do not materialize projected defaults or override inherited spacing,
    /// indentation, numbering, or tabs for a pure alignment change.
    private static func applyParagraphAlignment(
        _ alignment: OOXMLEditorParagraphStyle.Alignment, to paragraph: XMLElement
    ) throws {
        let refusal = OOXMLPackageError.unsafeStructuralParagraphEdit
        guard let namespace = wordNamespace(of: paragraph) else { throw refusal }
        func qualified(_ name: String, like element: XMLElement) -> String {
            guard let prefix = element.prefix, !prefix.isEmpty else { return name }
            return "\(prefix):\(name)"
        }

        let direct = paragraph.elements(forLocalName: "pPr", uri: namespace)
        guard direct.count <= 1 else { throw refusal }
        let properties: XMLElement
        if let existing = direct.first {
            properties = existing
        } else {
            properties = XMLElement(name: qualified("pPr", like: paragraph), uri: namespace)
            paragraph.insertChild(properties, at: 0)
        }

        let entries = properties.elements(forLocalName: "jc", uri: namespace)
        guard entries.count <= 1 else { throw refusal }
        let jc: XMLElement
        let needsInsertion = entries.isEmpty
        if let existing = entries.first {
            jc = existing
        } else {
            jc = XMLElement(name: qualified("jc", like: properties), uri: namespace)
        }
        if let attribute = jc.attribute(forLocalName: "val", uri: namespace) {
            attribute.stringValue = alignment.rawValue
        } else {
            let prefix: String
            if let originalPrefix = jc.prefix, !originalPrefix.isEmpty {
                prefix = originalPrefix
            } else {
                // Default XML namespaces never apply to attributes.
                prefix = "lmWord"
                guard let declaration = XMLNode.namespace(withName: prefix, stringValue: namespace)
                        as? XMLNode else { throw refusal }
                jc.addNamespace(declaration)
            }
            guard let attribute = XMLNode.attribute(withName: "\(prefix):val", uri: namespace,
                                                    stringValue: alignment.rawValue) as? XMLNode
            else { throw refusal }
            jc.addAttribute(attribute)
        }
        guard needsInsertion else { return }
        let order = OOXMLParagraphPropertyOrder.names
        let rank = order.firstIndex(of: "jc")!
        if let next = (properties.children ?? []).compactMap({ $0 as? XMLElement }).first(where: {
            namespaceURI(of: $0, in: $0) == namespace &&
                (order.firstIndex(of: $0.localElementName ?? "") ?? 0) > rank
        }) {
            properties.insertChild(jc, at: next.index)
        } else {
            properties.addChild(jc)
        }
    }

    private static func differsOnlyByNumbering(
        _ lhs: OOXMLEditorParagraphStyle,
        _ rhs: OOXMLEditorParagraphStyle
    ) -> Bool {
        var lhs = lhs
        var rhs = rhs
        lhs.numberingID = nil
        lhs.numberingLevel = nil
        rhs.numberingID = nil
        rhs.numberingLevel = nil
        return lhs == rhs
    }

    /// Replaces only the smallest changed paragraph interval. Unchanged prefix and
    /// suffix paragraphs keep their exact XML. The affected interval must contain
    /// plain paragraph/run/text structure; hyperlinks, fields, drawings, content
    /// controls and math are therefore never discarded by a structural edit.
    private func applyingStructuralParagraphChange(
        originalParagraphs: [String],
        editedParagraphs: [String],
        originalSnapshot: OOXMLEditorSnapshot,
        editedSnapshot: OOXMLEditorSnapshot
    ) throws -> Data {
        let hasOwnership = originalSnapshot.paragraphs.count == originalParagraphs.count
            && editedSnapshot.paragraphs.count == editedParagraphs.count
        let hasTabProvenance = originalSnapshot.paragraphs.contains { $0.tabParagraphOrigin != nil }
        func sameParagraph(_ old: Int, _ new: Int) -> Bool {
            Self.sameUTF16(originalParagraphs[old], editedParagraphs[new])
                && (!hasOwnership || (originalSnapshot.paragraphs[old].tableCellID
                    == editedSnapshot.paragraphs[new].tableCellID
                    && originalSnapshot.paragraphs[old].sectionEndID == editedSnapshot.paragraphs[new].sectionEndID))
        }
        let prefixCount = (0..<min(originalParagraphs.count, editedParagraphs.count))
            .prefix { sameParagraph($0, $0) }.count

        let maximumSuffix = min(
            originalParagraphs.count - prefixCount,
            editedParagraphs.count - prefixCount
        )
        var suffixCount = 0
        while suffixCount < maximumSuffix,
              sameParagraph(originalParagraphs.count - suffixCount - 1,
                            editedParagraphs.count - suffixCount - 1) {
            suffixCount += 1
        }

        let oldEnd = originalParagraphs.count - suffixCount
        let newEnd = editedParagraphs.count - suffixCount
        let affected = Array(paragraphs[prefixCount..<oldEnd])

        guard affected.allSatisfy({ $0.isStructurallySimple && !PenaltyML.protectsSeam($0.element) }) else {
            throw OOXMLPackageError.unsafeStructuralParagraphEdit
        }

        // A paragraph-level sectPr terminates a section: unlike ordinary pPr it
        // belongs only to its surviving paragraph mark. Never propagate it as a style.
        func sectionEnd(in paragraph: Paragraph) throws -> XMLElement? {
            guard let pr = paragraph.element.directChild(localName: "pPr") else { return nil }
            let ends = (pr.children ?? []).compactMap { $0 as? XMLElement }.filter { $0.localElementName == "sectPr" }
            guard ends.count <= 1,
                  ends.allSatisfy({ Self.wordNamespace(of: $0) != nil }),
                  pr.directChild(localName: "pPrChange") == nil ||
                    (try? pr.nodes(forXPath: ".//*[local-name()='pPrChange']//*[local-name()='sectPr']").isEmpty) == true
            else { throw OOXMLPackageError.unsafeStructuralParagraphEdit }
            return ends.first
        }
        let sourceEnds = try affected.enumerated().compactMap { (offset, p) -> (Int, XMLElement)? in
            try sectionEnd(in: p).map { (prefixCount + offset, $0) }
        }
        let marked = hasOwnership ? (prefixCount..<newEnd).compactMap { i in
            editedSnapshot.paragraphs[i].sectionEndID.map { (i, $0) }
        } : []
        var retainedEnd: XMLElement?
        if let source = sourceEnds.first {
            // Support splitting and joining plain paragraphs within one section.
            // A missing/duplicated boundary or an edit spanning the break must not save.
            guard sourceEnds.count == 1, source.0 == oldEnd - 1,
                  paragraphs[source.0].element.parent?.localName == "body",
                  hasOwnership, let id = originalSnapshot.paragraphs[source.0].sectionEndID,
                  marked.count == 1, marked[0].0 == newEnd - 1, marked[0].1 == id
            else { throw OOXMLPackageError.unsafeStructuralParagraphEdit }
            retainedEnd = source.1
        } else if !marked.isEmpty {
            throw OOXMLPackageError.unsafeStructuralParagraphEdit
        }

        let previous = prefixCount > 0 ? paragraphs[prefixCount - 1] : nil
        let next = oldEnd < paragraphs.count ? paragraphs[oldEnd] : nil
        var witnessedAnchor: Paragraph?
        var insertionAfterAnchor = false
        // Pressing Enter at a cell edge creates a new editor paragraph
        // without changing either neighbor's text. Only a matching cell
        // marker attached to each inserted paragraph can resolve that seam.
        if hasOwnership, affected.isEmpty, prefixCount < newEnd {
            let insertedOwners = editedSnapshot.paragraphs[prefixCount..<newEnd].map(\.tableCellID)
            if let owner = insertedOwners.first ?? nil {
                guard insertedOwners.allSatisfy({ $0 == owner }) else {
                    throw OOXMLPackageError.unsupportedParagraphStructureChange
                }
                if let previous, originalSnapshot.paragraphs[prefixCount - 1].tableCellID == owner {
                    witnessedAnchor = previous
                    insertionAfterAnchor = true
                } else if let next, originalSnapshot.paragraphs[oldEnd].tableCellID == owner {
                    witnessedAnchor = next
                }
                guard let anchor = witnessedAnchor,
                      anchor.isStructurallySimple, !PenaltyML.protectsSeam(anchor.element),
                      try sectionEnd(in: anchor) == nil,
                      let cell = anchor.element.parent as? XMLElement, cell.localElementName == "tc",
                      cell.firstAncestor(localName: "tbl")?.firstAncestor(localName: "tbl") == nil,
                      cell.directChild(localName: "tcPr")?.directChild(localName: "vMerge") == nil,
                      let index = cell.indexOfChildIdentical(to: anchor.element) else {
                    throw OOXMLPackageError.unsupportedParagraphStructureChange
                }
                let contextIndex = index + (insertionAfterAnchor ? 1 : 0)
                for entry in prefixCount..<newEnd {
                    cell.insertChild(Self.makeParagraph(text: editedParagraphs[entry],
                        paragraphIndex: entry, snapshot: editedSnapshot, template: anchor,
                        retainsAuthoredTabs:hasTabProvenance),
                        at: contextIndex + entry - prefixCount)
                }
                return document.xmlData(options: [.nodePreserveAll])
            }
            guard insertedOwners.allSatisfy({ $0 == nil }) else {
                throw OOXMLPackageError.unsupportedParagraphStructureChange
            }
        }
        let context = try structuralContext(affected: affected, previous: previous, next: next)

        let newTexts = Array(editedParagraphs[prefixCount..<newEnd])
        var replacements: [XMLElement] = []
        for (offset, text) in newTexts.enumerated() {
            let index = prefixCount + offset
            let template: Paragraph?
            if hasOwnership, let origin = editedSnapshot.paragraphs[index].tabParagraphOrigin,
               originalSnapshot.paragraphs.indices.contains(origin),
               originalSnapshot.paragraphs[origin].tabParagraphOrigin == origin,
               (!affected.isEmpty && (prefixCount..<oldEnd).contains(origin)
                || affected.isEmpty && (origin == prefixCount - 1 || origin == oldEnd)) {
                // In one Save there can be multiple splits and joins. Do
                // not assign a generated paragraph the next pPr by index: the
                // source mark or retained text gives the actual provenance.
                template = paragraphs[origin]
            } else if !affected.isEmpty {
                template = affected[min(offset, affected.count - 1)]
            } else {
                template = previous ?? next
            }
            let replacement = Self.makeParagraph(text: text, paragraphIndex: index,
                                                 snapshot: editedSnapshot, template: template,
                                                 retainsAuthoredTabs:hasTabProvenance)
            if let template, try sectionEnd(in: template) != nil {
                if affected.isEmpty {
                    // A plain snapshot cannot tell on which side of a section
                    // separator a newly inserted empty paragraph belongs.
                    let anchorIndex = previous != nil ? prefixCount - 1 : oldEnd
                    guard hasOwnership, originalSnapshot.paragraphs[anchorIndex].sectionEndID != nil
                    else { throw OOXMLPackageError.unsafeStructuralParagraphEdit }
                }
                replacement.directChild(localName: "pPr")?.directChild(localName: "sectPr")?.detach()
            }
            if index == newEnd - 1, let retainedEnd {
                guard let copy = retainedEnd.copy() as? XMLElement else {
                    throw OOXMLPackageError.unsafeStructuralParagraphEdit
                }
                let pr = replacement.ensureChild(qualifiedName: "w:pPr", beforeOtherChildren: true)
                // CT_PPr: sectPr follows ordinary properties and precedes pPrChange.
                if let change = pr.directChild(localName: "pPrChange") { pr.insertChild(copy, at: change.index) }
                else { pr.addChild(copy) }
            }
            replacements.append(replacement)
        }

        for paragraph in affected {
            paragraph.element.detach()
        }
        for (offset, replacement) in replacements.enumerated() {
            context.parent.insertChild(replacement, at: context.insertionIndex + offset)
        }

        return document.xmlData(options: [.nodePreserveAll])
    }

    private func structuralContext(
        affected: [Paragraph],
        previous: Paragraph?,
        next: Paragraph?
    ) throws -> (parent: XMLElement, insertionIndex: Int) {
        if let first = affected.first,
           let parent = first.element.parent as? XMLElement,
           let index = parent.indexOfChildIdentical(to: first.element) {
            guard affected.allSatisfy({ $0.element.parent === parent }) else {
                throw OOXMLPackageError.unsupportedParagraphStructureChange
            }
            return (parent, index)
        }

        // Inserting a paragraph between different structural containers (for
        // example body text and a table cell) is ambiguous and remains blocked.
        if let previousParent = previous?.element.parent as? XMLElement,
           let nextParent = next?.element.parent as? XMLElement,
           previousParent !== nextParent {
            throw OOXMLPackageError.unsupportedParagraphStructureChange
        }

        if let next,
           let parent = next.element.parent as? XMLElement,
           let index = parent.indexOfChildIdentical(to: next.element) {
            return (parent, index)
        }
        if let previous,
           let parent = previous.element.parent as? XMLElement,
           let index = parent.indexOfChildIdentical(to: previous.element) {
            return (parent, index + 1)
        }
        throw OOXMLPackageError.unsupportedParagraphStructureChange
    }

    private static func makeParagraph(
        text: String,
        paragraphIndex: Int,
        snapshot: OOXMLEditorSnapshot,
        template: Paragraph?,
        retainsAuthoredTabs: Bool = true
    ) -> XMLElement {
        let paragraph = XMLElement(name: "w:p")
        if let properties = template?.element.directChild(localName: "pPr")?.copy() as? XMLElement {
            paragraph.addChild(properties)
        }

        if let paragraphStyle = snapshot.paragraphStyle(at: paragraphIndex) {
            paragraph.apply(style: paragraphStyle, writesNewTabs: !retainsAuthoredTabs)
        }

        let paragraphRange = snapshot.paragraphs.indices.contains(paragraphIndex)
            ? snapshot.paragraphs[paragraphIndex].range
            : NSRange(location: 0, length: 0)
        let textLength = (text as NSString).length
        let contentRange = NSRange(location: paragraphRange.location, length: textLength)
        let source = snapshot.text as NSString

        var appendedRun = false
        for editorRun in snapshot.textRuns {
            let intersection = NSIntersectionRange(editorRun.range, contentRange)
            guard intersection.length > 0 else { continue }
            let value = source.substring(with: intersection)
            paragraph.addTextRun(value: value, style: editorRun.style)
            appendedRun = true
        }

        if !appendedRun {
            let style = snapshot.textStyle(atUTF16Offset: paragraphRange.location)
                ?? OOXMLEditorTextStyle()
            paragraph.addTextRun(value: text, style: style)
        }
        return paragraph
    }

    private func replaceSimpleContent(
        of paragraph: Paragraph,
        with text: String,
        paragraphIndex: Int,
        snapshot: OOXMLEditorSnapshot
    ) {
        let replacement = Self.makeParagraph(
            text: text,
            paragraphIndex: paragraphIndex,
            snapshot: snapshot,
            template: paragraph
        )
        let oldContent = (paragraph.element.children ?? []).filter {
            ($0 as? XMLElement)?.localElementName != "pPr"
        }
        oldContent.forEach { $0.detach() }
        for child in (replacement.children ?? []).filter({
            ($0 as? XMLElement)?.localElementName != "pPr"
        }) {
            child.detach()
            paragraph.element.addChild(child)
        }
    }

    static func editorParagraphTexts(_ text: String) -> [String] {
        var values = text.components(separatedBy: "\n")
        if values.last == "" { values.removeLast() }
        return values.isEmpty ? [""] : values
    }

    static func removingSpecialCharacters(from value: String) -> String {
        String(value.filter {
            $0 != "\t" && $0 != "\u{2028}" && $0 != "\u{000C}"
        })
    }

    private static func objectCharacters(in value: String) -> [unichar] {
        let string = value as NSString
        return (0..<string.length)
            .map { string.character(at: $0) }
            .filter { $0 == 0xFFFC }
    }

    private static func editorCharacter(for element: XMLElement) -> Character? {
        switch element.localElementName {
        case "tab":
            return "\t"
        case "br":
            return isAuthoredPageBreak(element) ? "\u{000C}" : "\u{2028}"
        case "cr":
            return "\u{2028}"
        default:
            return nil
        }
    }

    private static func boundaryCharacters(in value: String) -> [Character] {
        value.filter {
            $0 == Character(OOXMLImageCatalog.objectCharacter)
                || $0 == "\t"
                || $0 == "\u{2028}"
                || $0 == "\u{000C}"
        }
    }

    private static func textSegments(in value: String, boundaries: [Character]) -> [String] {
        var result = [""]
        var boundaryIndex = 0
        for character in value {
            if boundaryIndex < boundaries.count, character == boundaries[boundaryIndex] {
                result.append("")
                boundaryIndex += 1
            } else {
                result[result.count - 1].append(character)
            }
        }
        return result
    }

    /// Keeps the original run assignment for surviving characters and assigns inserted
    /// characters to the nearest run. This preserves formatting around ordinary edits.
    private static func redistribute(oldSlotTexts: [String], newText: String) -> [String] {
        guard !oldSlotTexts.isEmpty else { return [] }

        let oldCharacters = oldSlotTexts.flatMap(Array.init)
        let newCharacters = Array(newText)
        var oldSlots: [Int] = []
        for (slot, text) in oldSlotTexts.enumerated() {
            oldSlots.append(contentsOf: repeatElement(slot, count: text.count))
        }

        let difference = newCharacters.difference(from: oldCharacters)
        let removed = Set(difference.removals.compactMap { change -> Int? in
            guard case let .remove(offset, _, _) = change else { return nil }
            return offset
        })
        let inserted = Set(difference.insertions.compactMap { change -> Int? in
            guard case let .insert(offset, _, _) = change else { return nil }
            return offset
        })
        let survivingOld = oldCharacters.indices.filter { !removed.contains($0) }

        var assignments = Array<Int?>(repeating: nil, count: newCharacters.count)
        var survivorIndex = 0
        for newIndex in newCharacters.indices where !inserted.contains(newIndex) {
            if survivorIndex < survivingOld.count {
                assignments[newIndex] = oldSlots[survivingOld[survivorIndex]]
                survivorIndex += 1
            }
        }

        var lastKnown: Int?
        for index in assignments.indices {
            if let value = assignments[index] {
                lastKnown = value
            } else if let lastKnown {
                assignments[index] = lastKnown
            }
        }
        var nextKnown: Int?
        for index in assignments.indices.reversed() {
            if let value = assignments[index] {
                nextKnown = value
            } else if let nextKnown {
                assignments[index] = nextKnown
            }
        }

        var result = Array(repeating: "", count: oldSlotTexts.count)
        for (index, character) in newCharacters.enumerated() {
            result[assignments[index] ?? 0].append(character)
        }
        return result
    }
}

/// A projection does not know which styles come from rPr, defaults or named
/// styles. Serialize only properties the user actually changed. Explicit
/// false is essential: removing the element would re-inherit a true value.
private struct OOXMLRunStyleChange: Equatable {
    private static let propertyOrder = [
        "rStyle", "rFonts", "b", "bCs", "i", "iCs", "caps", "smallCaps", "strike", "dstrike", "outline", "shadow",
        "emboss", "imprint", "noProof", "snapToGrid", "vanish", "webHidden", "color", "spacing", "w", "kern",
        "position", "sz", "szCs", "highlight", "u", "effect", "bdr", "shd", "fitText", "vertAlign", "rtl", "cs",
        "em", "lang", "eastAsianLayout", "specVanish", "oMath", "rPrChange"
    ]

    fileprivate static func canCopyRunProperty(
        _ property: XMLElement, prefix: String, namespace: String
    ) -> Bool {
        guard let local = property.localElementName, local != "rPrChange",
              property.name == "\(prefix):\(local)", propertyOrder.contains(local),
              OOXMLDocumentXML.namespaceURI(of: property, in: property) == namespace else { return false }
        // An ordinary run property is a leaf. Unknown markup inside rPr
        // might have an identity or revision relationship: never duplicate it.
        return (property.children ?? []).allSatisfy {
            $0.kind == .text && $0.stringValue?.allSatisfy(\.isWhitespace) == true
        } && (property.attributes ?? []).allSatisfy {
            $0.name?.hasPrefix("\(prefix):") == true
                && OOXMLDocumentXML.namespaceURI(of: $0, in: property) == namespace
        }
    }

    let bold: Bool?
    let italic: Bool?
    let underline: Bool?
    let strike: Bool?
    let color: String??
    let highlight: String??
    let vertical: Int?
    let size: Double??
    let font: String??

    init(from old: OOXMLEditorTextStyle, to new: OOXMLEditorTextStyle) {
        bold = old.isBold == new.isBold ? nil : new.isBold
        italic = old.isItalic == new.isItalic ? nil : new.isItalic
        underline = old.isUnderlined == new.isUnderlined ? nil : new.isUnderlined
        strike = old.isStruckThrough == new.isStruckThrough ? nil : new.isStruckThrough
        color = old.foregroundRGB == new.foregroundRGB ? nil : .some(new.foregroundRGB)
        highlight = old.highlightRGB == new.highlightRGB ? nil : .some(new.highlightRGB)
        vertical = old.verticalPosition == new.verticalPosition ? nil : new.verticalPosition
        size = old.fontSize == new.fontSize ? nil : .some(new.fontSize)
        font = old.fontName == new.fontName ? nil : .some(new.fontName)
    }

    private static let highlightNames = Dictionary(uniqueKeysWithValues:
        OOXMLDocumentXML.inlineHighlightColors.map { ($0.value, $0.key) })

    var hasRepresentableHighlight: Bool {
        guard let value = highlight, let value else { return true }
        return Self.highlightNames[value] != nil
    }

    var isEmpty: Bool {
        bold == nil && italic == nil && underline == nil && strike == nil && color == nil
            && size == nil && font == nil && highlight == nil && vertical == nil
    }

    func apply(to run: XMLElement, prefix: String) {
        guard !isEmpty else { return }
        let properties = run.ensureChild(qualifiedName: "\(prefix):rPr", beforeOtherChildren: true)
        func property(_ localName: String) -> XMLElement {
            let name = "\(prefix):\(localName)"
            let children = properties.children?.compactMap { $0 as? XMLElement } ?? []
            if let existing = children.first(where: { $0.name == name }) { return existing }
            let node = XMLElement(name: name)
            let rank = Self.propertyOrder.firstIndex(of: localName) ?? Self.propertyOrder.count
            if let successor = children.first(where: { child in
                guard let local = child.localElementName,
                      let otherRank = Self.propertyOrder.firstIndex(of: local) else { return false }
                return child.name == "\(prefix):\(local)" && otherRank > rank
            }), let index = properties.indexOfChildIdentical(to: successor) {
                properties.insertChild(node, at: index)
            } else {
                properties.addChild(node)
            }
            return node
        }
        func set(_ node: XMLElement, _ attribute: String, _ value: String) {
            let qualified = "\(prefix):\(attribute)"
            if let existing = node.attribute(forName: qualified) { existing.stringValue = value }
            else if let attr = XMLNode.attribute(withName: qualified, stringValue: value) as? XMLNode { node.addAttribute(attr) }
        }
        func remove(_ node: XMLElement, _ attributes: [String]) {
            for attribute in attributes { node.removeAttribute(forName: "\(prefix):\(attribute)") }
        }
        func removeProperty(_ localName: String) {
            let name = "\(prefix):\(localName)"
            for child in properties.children ?? [] where child.name == name { child.detach() }
        }

        if let bold { set(property("b"), "val", bold ? "1" : "0") }
        if let italic { set(property("i"), "val", italic ? "1" : "0") }
        if let strike { set(property("strike"), "val", strike ? "1" : "0") }
        if let underline { set(property("u"), "val", underline ? "single" : "none") }
        if let highlight { set(property("highlight"), "val", highlight.flatMap { Self.highlightNames[$0] } ?? "none") }
        if let vertical {
            set(property("vertAlign"), "val", vertical < 0 ? "subscript" : vertical > 0 ? "superscript" : "baseline")
        }
        if let color {
            if let color {
                let node = property("color")
                // Theme attributes supersede the fixed RGB in Word.
                remove(node, ["themeColor", "themeTint", "themeShade"])
                set(node, "val", color)
            } else {
                removeProperty("color")
            }
        }
        if let size {
            if let size { set(property("sz"), "val", String(Int((size * 2).rounded()))) }
            else { removeProperty("sz") }
        }
        if let font {
            let node = property("rFonts")
            remove(node, ["asciiTheme", "hAnsiTheme"])
            if let font {
                set(node, "ascii", font)
                set(node, "hAnsi", font)
            } else {
                remove(node, ["ascii", "hAnsi"])
                if (node.attributes ?? []).isEmpty { node.detach() }
            }
        }
    }
}

private extension XMLNode {
    var localElementName: String? {
        localName ?? name?.split(separator: ":").last.map(String.init)
    }

    func firstAncestor(localName: String) -> XMLElement? {
        var candidate = parent
        while let node = candidate {
            if node.localElementName == localName { return node as? XMLElement }
            candidate = node.parent
        }
        return nil
    }
}

private extension XMLElement {
    /// With nodePreserveAll, Foundation can keep literal spaces in the XML
    /// serialization while reporting no text node/stringValue. Recover only
    /// that narrow xml:space case, which can occur after splitting a run.
    var wordTextPreservingLiteralSpaces: String {
        let value = stringValue ?? ""
        guard value.isEmpty, childCount == 0, xmlSpaceIsPreserved else { return value }
        let serialized = xmlString
        guard let closing = serialized.range(of: "</", options: .backwards),
              let openingEnd = serialized[..<closing.lowerBound].lastIndex(of: ">") else { return value }
        let spaces = serialized[serialized.index(after: openingEnd)..<closing.lowerBound]
        guard spaces.utf8.allSatisfy({ $0 == 0x20 }) else { return value }
        return String(spaces)
    }

    var xmlSpaceIsPreserved: Bool {
        attributes?.contains {
            ($0.name == "xml:space" || $0.localName == "space")
                && $0.stringValue == "preserve"
        } == true
    }

    func directChild(localName: String) -> XMLElement? {
        children?.compactMap { $0 as? XMLElement }.first { $0.localElementName == localName }
    }

    func indexOfChildIdentical(to target: XMLNode) -> Int? {
        children?.firstIndex { $0 === target }
    }

    func addTextRun(value: String, style: OOXMLEditorTextStyle) {
        let run = XMLElement(name: "w:r")
        run.apply(style: style)
        var bufferedText = ""
        func flushText() {
            guard !bufferedText.isEmpty else { return }
            let text = XMLElement(name: "w:t", stringValue: bufferedText)
            text.setXMLSpacePreserveIfNeeded(for: bufferedText)
            run.addChild(text)
            bufferedText = ""
        }
        for character in value {
            switch character {
            case "\t":
                flushText()
                run.addChild(XMLElement(name: "w:tab"))
            case "\u{2028}":
                flushText()
                run.addChild(XMLElement(name: "w:br"))
            case "\u{000C}":
                flushText()
                let pageBreak = XMLElement(name: "w:br")
                pageBreak.setWordAttribute("type", value: "page")
                run.addChild(pageBreak)
            default:
                bufferedText.append(character)
            }
        }
        flushText()
        addChild(run)
    }

    func ensureChild(qualifiedName: String, beforeOtherChildren: Bool = false) -> XMLElement {
        let local = qualifiedName.split(separator: ":").last.map(String.init) ?? qualifiedName
        if let existing = directChild(localName: local) { return existing }
        let element = XMLElement(name: qualifiedName)
        if beforeOtherChildren, childCount > 0 {
            insertChild(element, at: 0)
        } else {
            addChild(element)
        }
        return element
    }

    func removeDirectChildren(localName: String) {
        let matches = (children ?? []).compactMap { $0 as? XMLElement }.filter { $0.localElementName == localName }
        for child in matches { child.detach() }
    }

    func setWordAttribute(_ localName: String, value: String) {
        let qualified = "w:\(localName)"
        if let attribute = attribute(forLocalName: localName, uri: nil) ?? attribute(forName: qualified) {
            attribute.stringValue = value
        } else if let attribute = XMLNode.attribute(withName: qualified, stringValue: value) as? XMLNode {
            addAttribute(attribute)
        }
    }

    func setXMLSpacePreserveIfNeeded(for text: String) {
        removeAttribute(forName: "xml:space")
        if text.first?.isWhitespace == true || text.last?.isWhitespace == true,
           let attribute = XMLNode.attribute(withName: "xml:space", stringValue: "preserve") as? XMLNode {
            addAttribute(attribute)
        }
    }

    func apply(style: OOXMLEditorTextStyle) {
        // Used for new runs only (for example, first text in an empty table
        // cell). Append in schema order rather than UI property order.
        let properties = ensureChild(qualifiedName: "w:rPr", beforeOtherChildren: true)
        if let name = style.fontName {
            let fonts = properties.ensureChild(qualifiedName: "w:rFonts")
            for attribute in ["ascii", "hAnsi", "cs"] {
                fonts.setWordAttribute(attribute, value: name)
            }
        }
        properties.setToggle("b", enabled: style.isBold)
        properties.setToggle("i", enabled: style.isItalic)
        properties.setToggle("strike", enabled: style.isStruckThrough)

        if let rgb = style.foregroundRGB {
            properties.ensureChild(qualifiedName: "w:color").setWordAttribute("val", value: rgb)
        }
        if let points = style.fontSize {
            let halfPoints = String(Int((points * 2).rounded()))
            properties.ensureChild(qualifiedName: "w:sz").setWordAttribute("val", value: halfPoints)
            properties.ensureChild(qualifiedName: "w:szCs").setWordAttribute("val", value: halfPoints)
        }
        if style.isUnderlined {
            properties.ensureChild(qualifiedName: "w:u").setWordAttribute("val", value: "single")
        }
    }

    func setToggle(_ localName: String, enabled: Bool) {
        removeDirectChildren(localName: localName)
        if enabled { addChild(XMLElement(name: "w:\(localName)")) }
    }

    func apply(style: OOXMLEditorParagraphStyle, writesNewTabs: Bool) {
        let properties = ensureChild(qualifiedName: "w:pPr", beforeOtherChildren: true)

        applyNumbering(numID: style.numberingID, level: style.numberingLevel)

        properties.removeDirectChildren(localName: "jc")
        properties.ensureChild(qualifiedName: "w:jc").setWordAttribute("val", value: style.alignment.rawValue)

        properties.removeDirectChildren(localName: "ind")
        let indentation = properties.ensureChild(qualifiedName: "w:ind")
        indentation.setWordAttribute("left", value: String(Int((style.leftIndentPoints * 20).rounded())))
        indentation.setWordAttribute("right", value: String(Int((max(0, style.rightIndentPoints) * 20).rounded())))
        if style.firstLineIndentPoints >= 0 {
            indentation.setWordAttribute("firstLine", value: String(Int((style.firstLineIndentPoints * 20).rounded())))
        } else {
            indentation.setWordAttribute("hanging", value: String(Int((-style.firstLineIndentPoints * 20).rounded())))
        }

        properties.removeDirectChildren(localName: "spacing")
        let spacing = properties.ensureChild(qualifiedName: "w:spacing")
        spacing.setWordAttribute("before", value: String(Int((style.spacingBeforePoints * 20).rounded())))
        spacing.setWordAttribute("after", value: String(Int((style.spacingAfterPoints * 20).rounded())))
        if style.minimumLineHeightPoints > 0,
           abs(style.minimumLineHeightPoints - style.maximumLineHeightPoints) < 0.001 {
            spacing.setWordAttribute(
                "line",
                value: String(Int((style.minimumLineHeightPoints * 20).rounded()))
            )
            spacing.setWordAttribute("lineRule", value: "exact")
        } else if style.minimumLineHeightPoints > 0 {
            spacing.setWordAttribute(
                "line",
                value: String(Int((style.minimumLineHeightPoints * 20).rounded()))
            )
            spacing.setWordAttribute("lineRule", value: "atLeast")
        } else if style.lineHeightMultiple > 0 {
            spacing.setWordAttribute(
                "line",
                value: String(Int((style.lineHeightMultiple * 240).rounded()))
            )
            spacing.setWordAttribute("lineRule", value: "auto")
        }

        // TextKit's resolved stop list drops leaders and clear and can
        // include inherited positions. An authored subtree (or witnessed
        // absence) stays in place. Without provenance, a *new* explicit
        // attributed-text stop list can still be imported into a new pPr.
        var generatedNames = ["numPr", "spacing", "ind", "jc"]
        if writesNewTabs, properties.directChild(localName: "tabs") == nil, !style.tabStops.isEmpty,
           style.tabStops.map(\.locationPoints) != NSParagraphStyle.default.tabStops.map({ Double($0.location) }) {
            let tabs = properties.ensureChild(qualifiedName: "w:tabs")
            for stop in style.tabStops {
                let tab = XMLElement(name: "w:tab")
                tab.setWordAttribute("val", value: stop.alignment.rawValue)
                tab.setWordAttribute("pos", value: String(Int((stop.locationPoints * 20).rounded())))
                tabs.addChild(tab)
            }
            generatedNames.insert("tabs", at:1)
        }
        let regenerated = generatedNames
            .compactMap { properties.elements(forName: "w:\($0)").first }
        let order = OOXMLParagraphPropertyOrder.names
        for element in regenerated { element.detach() }
        for element in regenerated {
            let rank = order.firstIndex(of: element.localElementName ?? "") ?? order.endIndex
            if let next = properties.children?.compactMap({ $0 as? XMLElement }).first(where: {
                (order.firstIndex(of: $0.localElementName ?? "") ?? order.endIndex) > rank
            }) {
                properties.insertChild(element, at: next.index)
            } else {
                properties.addChild(element)
            }
        }
    }

    func applyNumbering(numID: Int?, level: Int?) {
        let properties = ensureChild(qualifiedName: "w:pPr", beforeOtherChildren: true)
        properties.removeDirectChildren(localName: "numPr")
        if let numID {
            let numbering = properties.ensureChild(qualifiedName: "w:numPr")
            numbering.ensureChild(qualifiedName: "w:ilvl").setWordAttribute(
                "val",
                value: String(max(0, level ?? 0))
            )
            numbering.ensureChild(qualifiedName: "w:numId").setWordAttribute(
                "val",
                value: String(numID)
            )
        }
    }
}

private extension Collection {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
#endif
