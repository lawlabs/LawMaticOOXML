#if os(macOS)
import Foundation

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

    init(data: Data) throws {
        document = try XMLDocument(data: data, options: [.nodePreserveAll])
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
                let value = element.stringValue ?? ""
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

    private static func contentElements(in paragraph: XMLElement) -> [XMLElement] {
        let supported: Set<String> = ["t", "drawing", "tab", "br", "cr"]
        var result: [XMLElement] = []

        func visit(_ element: XMLElement) {
            guard let name = element.localElementName else { return }
            if name == "pPr" { return }
            if supported.contains(name) {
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

    func applying(original: OOXMLEditorSnapshot, edited: OOXMLEditorSnapshot) throws -> Data {
        let originalParagraphs = Self.editorParagraphTexts(original.text)
        let editedParagraphs = Self.editorParagraphTexts(edited.text)

        guard originalParagraphs == paragraphTexts else {
            throw OOXMLPackageError.unsafeTextMapping
        }

        if originalParagraphs.count != editedParagraphs.count {
            return try applyingStructuralParagraphChange(
                originalParagraphs: originalParagraphs,
                editedParagraphs: editedParagraphs,
                editedSnapshot: edited
            )
        }

        var originalGlobalUTF16Offset = 0
        var editedGlobalUTF16Offset = 0
        for index in paragraphs.indices {
            let paragraph = paragraphs[index]
            let newText = editedParagraphs[index]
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

            var slotTexts = Array(repeating: "", count: paragraph.slots.count)
            for segmentIndex in 0...paragraph.boundaryCharacters.count {
                let indices = paragraph.slots.indices.filter {
                    paragraph.slots[$0].segmentIndex == segmentIndex
                }
                guard !indices.isEmpty else {
                    if !(newSegments[safe: segmentIndex] ?? "").isEmpty {
                        throw OOXMLPackageError.unsafeTextMapping
                    }
                    continue
                }
                let redistributed = Self.redistribute(
                    oldSlotTexts: indices.map { paragraph.slots[$0].originalText },
                    newText: newSegments[safe: segmentIndex] ?? ""
                )
                for (offset, slotIndex) in indices.enumerated() {
                    slotTexts[slotIndex] = redistributed[offset]
                }
            }

            for (slotIndex, slot) in paragraph.slots.enumerated() {
                let value = slotTexts[slotIndex]
                slot.element.stringValue = value
                slot.element.setXMLSpacePreserveIfNeeded(for: value)

                if !value.isEmpty,
                   let run = slot.run,
                   let editedStyle = edited.textStyle(
                       atUTF16Offset: editedGlobalUTF16Offset
                            + Self.logicalOffset(
                                forPlainUTF16Offset: Self.utf16Offset(ofSlot: slotIndex, in: slotTexts),
                                in: newText
                            )
                   ) {
                    let originalStyle = original.textStyle(
                        atUTF16Offset: originalGlobalUTF16Offset
                            + slot.logicalOffsetUTF16
                    )
                    if originalStyle != editedStyle {
                        run.apply(style: editedStyle)
                    }
                }
            }

            if let editedStyle = edited.paragraphStyle(at: index),
               original.paragraphStyle(at: index) != editedStyle {
                if let originalStyle = original.paragraphStyle(at: index),
                   Self.differsOnlyByNumbering(originalStyle, editedStyle) {
                    paragraph.element.applyNumbering(
                        numID: editedStyle.numberingID,
                        level: editedStyle.numberingLevel
                    )
                } else {
                    paragraph.element.apply(style: editedStyle)
                }
            }

            originalGlobalUTF16Offset += (paragraph.text as NSString).length
            editedGlobalUTF16Offset += (newText as NSString).length
            if index < paragraphs.count - 1 {
                originalGlobalUTF16Offset += 1
                editedGlobalUTF16Offset += 1
            }
        }

        return document.xmlData(options: [.nodePreserveAll])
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
        editedSnapshot: OOXMLEditorSnapshot
    ) throws -> Data {
        let prefixCount = zip(originalParagraphs, editedParagraphs)
            .prefix { pair in pair.0 == pair.1 }
            .count

        let maximumSuffix = min(
            originalParagraphs.count - prefixCount,
            editedParagraphs.count - prefixCount
        )
        var suffixCount = 0
        while suffixCount < maximumSuffix,
              originalParagraphs[originalParagraphs.count - suffixCount - 1]
                == editedParagraphs[editedParagraphs.count - suffixCount - 1] {
            suffixCount += 1
        }

        let oldEnd = originalParagraphs.count - suffixCount
        let newEnd = editedParagraphs.count - suffixCount
        let affected = Array(paragraphs[prefixCount..<oldEnd])

        guard affected.allSatisfy(\.isStructurallySimple) else {
            throw OOXMLPackageError.unsafeStructuralParagraphEdit
        }

        let previous = prefixCount > 0 ? paragraphs[prefixCount - 1] : nil
        let next = oldEnd < paragraphs.count ? paragraphs[oldEnd] : nil
        let context = try structuralContext(affected: affected, previous: previous, next: next)

        let newTexts = Array(editedParagraphs[prefixCount..<newEnd])
        var replacements: [XMLElement] = []
        for (offset, text) in newTexts.enumerated() {
            let template: Paragraph? = if !affected.isEmpty {
                affected[min(offset, affected.count - 1)]
            } else {
                previous ?? next
            }
            replacements.append(
                Self.makeParagraph(
                    text: text,
                    paragraphIndex: prefixCount + offset,
                    snapshot: editedSnapshot,
                    template: template
                )
            )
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
        template: Paragraph?
    ) -> XMLElement {
        let paragraph = XMLElement(name: "w:p")
        if let properties = template?.element.directChild(localName: "pPr")?.copy() as? XMLElement {
            paragraph.addChild(properties)
        }

        if let paragraphStyle = snapshot.paragraphStyle(at: paragraphIndex) {
            paragraph.apply(style: paragraphStyle)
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

    private static func utf16Offset(ofSlot index: Int, in values: [String]) -> Int {
        values.prefix(index).reduce(0) { $0 + ($1 as NSString).length }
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
            return element.attribute(forName: "w:type")?.stringValue == "page" ? "\u{000C}" : "\u{2028}"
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

    private static func logicalOffset(forPlainUTF16Offset target: Int, in logicalText: String) -> Int {
        let string = logicalText as NSString
        var plainOffset = 0
        for logicalOffset in 0..<string.length {
            if plainOffset >= target { return logicalOffset }
            if string.character(at: logicalOffset) != 0xFFFC { plainOffset += 1 }
        }
        return string.length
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
        let properties = ensureChild(qualifiedName: "w:rPr", beforeOtherChildren: true)
        properties.setToggle("b", enabled: style.isBold)
        properties.setToggle("i", enabled: style.isItalic)
        properties.setToggle("strike", enabled: style.isStruckThrough)

        properties.removeDirectChildren(localName: "u")
        if style.isUnderlined {
            properties.ensureChild(qualifiedName: "w:u").setWordAttribute("val", value: "single")
        }

        properties.removeDirectChildren(localName: "color")
        if let rgb = style.foregroundRGB {
            properties.ensureChild(qualifiedName: "w:color").setWordAttribute("val", value: rgb)
        }

        properties.removeDirectChildren(localName: "sz")
        properties.removeDirectChildren(localName: "szCs")
        if let points = style.fontSize {
            let halfPoints = String(Int((points * 2).rounded()))
            properties.ensureChild(qualifiedName: "w:sz").setWordAttribute("val", value: halfPoints)
            properties.ensureChild(qualifiedName: "w:szCs").setWordAttribute("val", value: halfPoints)
        }

        properties.removeDirectChildren(localName: "rFonts")
        if let name = style.fontName {
            let fonts = properties.ensureChild(qualifiedName: "w:rFonts")
            for attribute in ["ascii", "hAnsi", "cs"] {
                fonts.setWordAttribute(attribute, value: name)
            }
        }
    }

    func setToggle(_ localName: String, enabled: Bool) {
        removeDirectChildren(localName: localName)
        if enabled { addChild(XMLElement(name: "w:\(localName)")) }
    }

    func apply(style: OOXMLEditorParagraphStyle) {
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

        properties.removeDirectChildren(localName: "tabs")
        if !style.tabStops.isEmpty {
            let tabs = properties.ensureChild(qualifiedName: "w:tabs")
            for stop in style.tabStops {
                let tab = XMLElement(name: "w:tab")
                tab.setWordAttribute("val", value: stop.alignment.rawValue)
                tab.setWordAttribute(
                    "pos",
                    value: String(Int((stop.locationPoints * 20).rounded()))
                )
                tabs.addChild(tab)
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
