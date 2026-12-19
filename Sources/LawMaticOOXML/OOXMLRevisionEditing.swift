#if os(macOS)
import Foundation

/// Unsupported, invalid, or no longer current inline review selection.
public enum OOXMLReviewRevisionEditingError: LocalizedError, Equatable {
    case unsupportedOrStale

    public var errorDescription: String? {
        "Это исправление нельзя безопасно принять или отклонить. Документ не изменён."
    }
}

/// The complete XML text of an explicitly selected pair. No inference is
/// made about whether neighboring marks were authored as one change.
public struct OOXMLReviewReplacementPreview: Equatable, Sendable {
    public let oldText: String
    public let newText: String
}

public extension OOXMLPackage {
    /// Returns IDs eligible for both individual review commands in one scan.
    func resolvableReviewRevisionIDs() -> Set<String> {
        (try? InlineReviewRevisions(package: self).items.map(\.id)).map(Set.init) ?? []
    }

    /// Requires the same item from this package's review catalog.
    func canResolveReviewRevision(_ item: OOXMLReviewItem) -> Bool {
        guard let source = try? InlineReviewRevisions(package: self) else { return false }
        return source.items.contains(item)
    }

    /// Makes one atomic package candidate, without changing settings, other
    /// revisions, or parts unrelated to the selected main-story wrapper.
    func resolvingReviewRevision(_ item: OOXMLReviewItem, accept: Bool) throws -> Data {
        guard let source = try? InlineReviewRevisions(package: self),
              source.items.contains(item), let target = source.targets[item.id] else {
            throw OOXMLReviewRevisionEditingError.unsupportedOrStale
        }
        return try reviewCandidate(mainXML: source.resolving(target, accept: accept))
    }

    /// Requires two independently resolvable selections in the exact source:
    /// one deletion and one insertion, both adjacent in the same paragraph.
    func reviewReplacementPreview(_ first: OOXMLReviewItem, _ second: OOXMLReviewItem) throws -> OOXMLReviewReplacementPreview {
        try InlineReviewRevisions(package: self).replacement(first, second).preview
    }

    /// Resolves only the two marks explicitly chosen by the caller in one
    /// verified XML transformation and one new package candidate.
    func resolvingReviewReplacement(_ first: OOXMLReviewItem, _ second: OOXMLReviewItem, accept: Bool) throws -> Data {
        let source = try InlineReviewRevisions(package: self)
        let pair = try source.replacement(first, second)
        return try reviewCandidate(mainXML: source.resolving(pair, accept: accept))
    }

    private func reviewCandidate(mainXML xml: Data) throws -> Data {
        let candidate = try dataByUpdatingParts(updating: [Self.mainDocumentPath: xml])
        let reopened = try OOXMLPackage(data: candidate)
        guard reopened.parts.filter({ $0.key != Self.mainDocumentPath })
                == parts.filter({ $0.key != Self.mainDocumentPath }),
              reopened.parts[Self.mainDocumentPath] == xml else {
            throw OOXMLReviewRevisionEditingError.unsupportedOrStale
        }
        return candidate
    }
}

extension OOXMLPackage {
    /// Shared fail-closed write gate for review features. Read operations do
    /// not require it. A reviewed candidate must never invalidate a signature.
    func reviewPackageAllowsMutation() throws -> Bool {
        guard let main = parts[Self.mainDocumentPath] else {
            throw OOXMLReviewRevisionEditingError.unsupportedOrStale
        }
        let source = try InlineReviewRevisions.parse(main)
        guard let root = source.rootElement(), let word = root.uri,
              InlineReviewRevisions.words.contains(word), root.localName == "document" else { return false }
        return try InlineReviewRevisions.packageAllowsEdits(parts, word: word)
    }
}

struct InlineReviewRevisions {
    static let words: Set<String> = [
        "http://schemas.openxmlformats.org/wordprocessingml/2006/main",
        "http://purl.oclc.org/ooxml/wordprocessingml/main"
    ]
    private static let maxPart = 4 * 1_024 * 1_024
    private static let settingsRelations: Set<String> = [
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/settings",
        "http://purl.oclc.org/ooxml/officeDocument/relationships/settings"
    ]
    private static let relationNS = "http://schemas.openxmlformats.org/package/2006/relationships"
    static let rangeFamilies: Set<String> = [
        "bookmark", "commentRange", "perm", "moveFromRange", "moveToRange",
        "customXmlInsRange", "customXmlDelRange", "customXmlMoveFromRange", "customXmlMoveToRange"
    ]
    static let allRevisionIDs: Set<String> = [
        "ins", "del", "moveFrom", "moveTo", "pPrChange", "rPrChange",
        "tblPrChange", "tblGridChange", "trPrChange", "tcPrChange", "sectPrChange",
        "cellIns", "cellDel", "cellMerge", "numberingChange"
    ]
    private static let runProperties: Set<String> = [
        "rStyle", "rFonts", "b", "bCs", "i", "iCs", "caps", "smallCaps", "strike", "dstrike",
        "outline", "shadow", "emboss", "imprint", "noProof", "snapToGrid", "vanish", "webHidden",
        "color", "spacing", "w", "kern", "position", "sz", "szCs", "highlight", "u", "effect",
        "bdr", "shd", "fitText", "vertAlign", "rtl", "cs", "em", "lang", "eastAsianLayout",
        "specVanish", "oMath"
    ]
    private static let bad = OOXMLReviewRevisionEditingError.unsupportedOrStale

    struct Target {
        let node: XMLElement
        let isInsertion: Bool
    }

    struct Replacement {
        let parent: XMLElement
        let deletion: Target
        let insertion: Target
        let prefix: String
        let suffix: String
        let preview: OOXMLReviewReplacementPreview
    }

    let document: XMLDocument
    let word: String
    let items: [OOXMLReviewItem]
    let targets: [String: Target]

    init(package: OOXMLPackage) throws {
        guard let data = package.parts[OOXMLPackage.mainDocumentPath] else { throw Self.bad }
        let document = try Self.parse(data)
        guard let root = document.rootElement(), let word = root.uri,
              Self.words.contains(word), root.localName == "document" else { throw Self.bad }
        let bodies = Self.elements(root).filter { $0.uri == word && $0.localName == "body" }
        guard bodies.count == 1, let body = bodies.first,
              try Self.packageAllowsEdits(package.parts, word: word) else { throw Self.bad }

        let catalog = try package.reviewCatalog()
        var idCounts: [Int64: Int] = [:]
        var activeRanges: Set<String> = []
        var candidates: [String: (Target, Int64)] = [:]
        var ordinal = 0

        // Body-inclusive depth-first XML element ordinal is the review
        // reader's source key. Unknown nodes still count; they never qualify.
        func walk(_ node: XMLElement, depth: Int, forbiddenStory: Bool) throws {
            ordinal += 1
            guard ordinal <= 80_000, depth <= 96 else { throw Self.bad }
            let name = node.localName ?? ""
            let own = node.uri == word
            let hiddenStory = forbiddenStory || !own ||
                ["drawing", "pict", "object", "txbxContent", "AlternateContent", "altChunk"].contains(name)
            if own && Self.allRevisionIDs.contains(name), let id = Self.identifier(node, word: word) {
                idCounts[id, default: 0] += 1
            }
            if !hiddenStory {
                for (suffix, opens) in [("Start", true), ("End", false)] where name.hasSuffix(suffix) {
                    let family = String(name.dropLast(suffix.count))
                    guard Self.rangeFamilies.contains(family) else { continue }
                    guard let id = Self.identifier(node, word: word) else { throw Self.bad }
                    let key = family + ":" + String(id)
                    if opens {
                        guard activeRanges.insert(key).inserted else { throw Self.bad }
                    } else {
                        guard activeRanges.remove(key) != nil else { throw Self.bad }
                    }
                }
                if activeRanges.isEmpty, (name == "ins" || name == "del"),
                   let id = Self.identifier(node, word: word),
                   let paragraph = node.parent as? XMLElement,
                   paragraph.uri == word, paragraph.localName == "p", paragraph.parent === body,
                   Self.simpleParagraph(paragraph, word: word) {
                    candidates["revision-\(ordinal)"] = (Target(node: node, isInsertion: name == "ins"), id)
                }
            }
            for child in Self.elements(node) {
                try walk(child, depth: depth + 1, forbiddenStory: hiddenStory)
            }
        }
        try walk(body, depth: 0, forbiddenStory: false)
        guard activeRanges.isEmpty else { throw Self.bad }

        var targets: [String: Target] = [:]
        let items = catalog.items.filter { item in
            guard let (target, id) = candidates[item.id], idCounts[id] == 1,
                  item.paragraphIndex != nil, item.paragraphText != nil, !item.text.isEmpty,
                  target.isInsertion ? (item.kind == .insertion && (item.paragraphLength ?? 0) > 0) : item.kind == .deletion
            else { return false }
            targets[item.id] = target
            return true
        }
        self.document = document
        self.word = word
        self.items = items
        self.targets = targets
    }

    func replacement(_ first: OOXMLReviewItem, _ second: OOXMLReviewItem) throws -> Replacement {
        guard first.id != second.id, first.editableRevisionWitness != nil, second.editableRevisionWitness != nil,
              items.contains(first), items.contains(second),
              let one = targets[first.id], let two = targets[second.id], one.isInsertion != two.isInsertion,
              let parent = one.node.parent as? XMLElement, two.node.parent === parent,
              let siblings = parent.children,
              let a = siblings.firstIndex(where: { $0 === one.node }),
              let b = siblings.firstIndex(where: { $0 === two.node }),
              siblings[(min(a,b) + 1)..<max(a,b)].allSatisfy({
                  $0.kind == .text && $0.stringValue?.allSatisfy(\.isWhitespace) == true
              }) else { throw Self.bad }
        let deletion = one.isInsertion ? two : one
        let insertion = one.isInsertion ? one : two
        let prefix = siblings.prefix(min(a,b)).compactMap { $0 as? XMLElement }
            .map(visibleText).joined()
        let suffix = siblings.suffix(from: max(a,b) + 1).compactMap { $0 as? XMLElement }
            .map(visibleText).joined()
        let oldText = revisionText(deletion), newText = revisionText(insertion)
        let rendered = prefix + newText + suffix
        let insertItem = one.isInsertion ? first : second
        guard !oldText.isEmpty, !newText.isEmpty,
              let firstParagraph = first.paragraphText, let secondParagraph = second.paragraphText,
              firstParagraph.utf16.elementsEqual(rendered.utf16), secondParagraph.utf16.elementsEqual(rendered.utf16),
              insertItem.paragraphOffset == prefix.utf16.count, insertItem.paragraphLength == newText.utf16.count
        else { throw Self.bad }
        return Replacement(parent: parent, deletion: deletion, insertion: insertion, prefix: prefix, suffix: suffix,
                           preview: .init(oldText: oldText, newText: newText))
    }

    private func revisionText(_ target: Target) -> String {
        Self.elements(target.node).map { runText($0, name: target.isInsertion ? "t" : "delText") }.joined()
    }

    private func runText(_ run: XMLElement, name: String) -> String {
        Self.elements(run).filter { $0.uri == word && $0.localName == name }
            .map(OOXMLDocumentXML.literalWordText).joined()
    }

    private func visibleText(_ child: XMLElement) -> String {
        switch child.localName {
        case "r": return runText(child, name: "t")
        case "ins": return Self.elements(child).map { runText($0, name: "t") }.joined()
        default: return ""
        }
    }

    func resolving(_ pair: Replacement, accept: Bool) throws -> Data {
        try prepareToRewrite()
        let kept = accept ? pair.insertion : pair.deletion
        let removed = accept ? pair.deletion : pair.insertion
        removed.node.detach()
        try retainRuns(in: kept)
        let expectedVisible = pair.prefix + (accept ? pair.preview.newText : pair.preview.oldText) + pair.suffix
        let actual = Self.elements(pair.parent).map(visibleText).joined()
        guard actual.utf16.elementsEqual(expectedVisible.utf16) else { throw Self.bad }
        return try serializeVerified()
    }

    func resolving(_ target: Target, accept: Bool) throws -> Data {
        try prepareToRewrite()
        if target.isInsertion == accept { try retainRuns(in: target) }
        else { target.node.detach() }
        return try serializeVerified()
    }

    private func prepareToRewrite() throws {
        // Confirm that literal materialization leaves the original XML
        // witness unchanged before changing either selected wrapper.
        let originalWitness = try Self.witness(document, word: word)
        try OOXMLDocumentXML.materializeLiteralSpaceNodes(in: document)
        guard try Self.witness(document, word: word) == originalWitness else { throw Self.bad }
    }

    private func retainRuns(in target: Target) throws {
        guard let parent = target.node.parent as? XMLElement,
              let index = parent.children?.firstIndex(where: { $0 === target.node }) else { throw Self.bad }
        // No imported namespaces are invented except the text name.
        let runs = Self.elements(target.node)
        guard runs.allSatisfy({ Self.relocatable($0, word: word) }) else { throw Self.bad }
        for run in runs {
            for text in Self.elements(run) where text.localName == "delText" {
                let content = OOXMLDocumentXML.literalWordText(in: text)
                // Reconstruct rather than renaming a latent literal.
                guard let oldName = text.name, let textIndex = run.children?.firstIndex(where: { $0 === text })
                else { throw Self.bad }
                let name = oldName.replacingOccurrences(of: "delText", with: "t", options: [.anchored, .backwards])
                let replacement = XMLElement(name: name, stringValue: content)
                replacement.attributes = text.attributes?.compactMap { $0.copy() as? XMLNode }
                run.replaceChild(at: textIndex, with: replacement)
            }
            run.detach()
        }
        target.node.detach()
        for (offset, run) in runs.enumerated() { parent.insertChild(run, at: index + offset) }
    }

    private func serializeVerified() throws -> Data {
        let expectation = try Self.witness(document, word: word)
        let result = document.xmlData(options: [.nodePreserveAll])
        let parsed = try Self.parse(result)
        guard try Self.witness(parsed, word: word) == expectation else { throw Self.bad }
        return result
    }

    static func simpleParagraph(_ p: XMLElement, word: String) -> Bool {
        let children = elements(p)
        guard children.count <= 384, children.allSatisfy({ $0.uri == word }),
              children.filter({ $0.localName == "pPr" }).count <= 1 else { return false }
        return children.allSatisfy { child in
            switch child.localName {
            case "pPr":
                return safeParagraphProperties(child, word: word, depth: 0)
            case "proofErr": return elements(child).isEmpty
            case "r": return simpleRun(child, word: word, deleted: false)
            case "ins", "del":
                return simpleRevisionWrapper(child, word: word)
            default: return false
            }
        }
    }

    static func simpleRevisionWrapper(_ node: XMLElement, word: String) -> Bool {
        guard node.uri == word, node.localName == "ins" || node.localName == "del" else { return false }
        let runs = elements(node)
        return !runs.isEmpty && runs.count <= 128 &&
            runs.allSatisfy { simpleRun($0, word: word, deleted: node.localName == "del")
                && relocatable($0, word: word) }
    }

    private static func safeParagraphProperties(_ node: XMLElement, word: String, depth: Int) -> Bool {
        guard node.uri == word, depth <= 12, elements(node).count <= 128,
              let name = node.localName, !allRevisionIDs.contains(name),
              !["sectPr", "sdt", "fldChar", "fldSimple"].contains(name) else { return false }
        return elements(node).allSatisfy { safeParagraphProperties($0, word: word, depth: depth + 1) }
    }

    private static func simpleRun(_ run: XMLElement, word: String, deleted: Bool) -> Bool {
        guard run.uri == word, run.localName == "r" else { return false }
        let nodes = elements(run)
        guard !nodes.isEmpty, nodes.count <= 128, nodes.allSatisfy({ $0.uri == word }),
              nodes.filter({ $0.localName == "rPr" }).count <= 1 else { return false }
        return nodes.allSatisfy { node in
            if node.localName == "rPr" {
                return elements(node).allSatisfy {
                    $0.uri == word && runProperties.contains($0.localName ?? "") && elements($0).isEmpty
                }
            }
            return node.localName == (deleted ? "delText" : "t") && elements(node).isEmpty &&
                (node.attributes ?? []).allSatisfy { $0.name == "xml:space" } &&
                OOXMLDocumentXML.literalWordText(in: node).utf16.count <= 16_384
        }
    }

    private static func relocatable(_ run: XMLElement, word: String) -> Bool {
        // A wrapper may declare a namespace used only by its children; the
        // first slice does not move such a declaration to an unrelated node.
        guard let wrapper = run.parent as? XMLElement, (wrapper.namespaces ?? []).isEmpty,
              (run.name ?? "").contains(":"), run.uri == word else { return false }
        return true
    }

    static func packageAllowsEdits(_ parts: [String: Data], word: String) throws -> Bool {
        guard !parts.keys.contains(where: { $0.lowercased().hasPrefix("_xmlsignatures/") }) else { return false }
        if let relationshipData = parts["_rels/.rels"] {
            let relationships = try parse(relationshipData)
            guard let root = relationships.rootElement(), root.uri == relationNS,
                  root.localName == "Relationships" else { throw bad }
            let signature = elements(root).contains {
                $0.uri == relationNS && ($0.attribute(forName: "Type")?.stringValue?
                    .contains("/digital-signature/") ?? false)
            }
            guard !signature else { return false }
        }
        if let typeData = parts["[Content_Types].xml"] {
            let types = try parse(typeData)
            guard let root = types.rootElement(), root.localName == "Types",
                  root.uri == "http://schemas.openxmlformats.org/package/2006/content-types" else { throw bad }
            guard !elements(root).contains(where: {
                $0.attribute(forName: "ContentType")?.stringValue?
                    .lowercased().contains("openxmlformats-package.digital-signature") ?? false
            }) else { return false }
        }
        for root in try settingsRoots(parts, word: word) {
            guard !elements(root).contains(where: { $0.uri == word && $0.localName == "writeProtection" })
            else { return false }
            let protection = elements(root).filter { $0.uri == word && $0.localName == "documentProtection" }
            guard protection.count <= 1 else { throw bad }
            if let protection = protection.first {
                // Refuse unknown OnOff values. An absent enforcement
                // attribute defaults to false per the OOXML protection spec.
                guard [nil, "0", "false", "off"].contains(attribute(protection, "enforcement", word: word))
                else { return false }
            }
        }
        return true
    }

    static func settingsRoots(_ parts: [String: Data], word: String) throws -> [XMLElement] {
        var candidates = Set(["word/settings.xml"])
        if let relationBytes = parts["word/_rels/document.xml.rels"] {
            let relationships = try parse(relationBytes)
            guard let root = relationships.rootElement(), root.uri == relationNS,
                  root.localName == "Relationships" else { throw bad }
            let entries = elements(root).filter { $0.uri == relationNS && $0.localName == "Relationship" &&
                settingsRelations.contains($0.attribute(forName: "Type")?.stringValue ?? "") }
            guard entries.count <= 1 else { throw bad }
            if let entry = entries.first {
                let mode = entry.attribute(forName: "TargetMode")?.stringValue
                guard mode == nil || mode == "Internal",
                      let target = entry.attribute(forName: "Target")?.stringValue,
                      !target.isEmpty, target.utf8.count <= 1_024,
                      let path = normalSettingsPath(target), parts[path] != nil else { throw bad }
                candidates.insert(path)
            }
        }
        return try candidates.sorted().compactMap { path in
            guard let data = parts[path] else { return nil }
            let settings = try parse(data)
            guard let root = settings.rootElement(), root.localName == "settings", root.uri == word else { throw bad }
            return root
        }
    }

    private static func normalSettingsPath(_ path: String) -> String? {
        guard !path.hasPrefix("//"), !path.unicodeScalars.contains(where: {
            $0.value < 32 || $0.value == 127 || ":\\?#%".unicodeScalars.contains($0)
        }) else { return nil }
        var segments = path.hasPrefix("/") ? [] : ["word"]
        let relative = path.hasPrefix("/") ? path.dropFirst() : path[...]
        for part in relative.split(separator: "/", omittingEmptySubsequences: false) {
            switch part {
            case "": return nil
            case ".": continue
            case "..": guard !segments.isEmpty else { return nil }; segments.removeLast()
            default: segments.append(String(part))
            }
        }
        return segments.isEmpty ? nil : segments.joined(separator: "/")
    }

    /// The post-round-trip witness checks complete logical XML content, not
    /// just the target text. In particular it checks unchanged review data,
    /// other paragraph text, namespaced extension attributes and properties.
    static func witness(_ document: XMLDocument, word: String) throws -> [String] {
        var result: [String] = []
        var visits = 0
        func walk(_ node: XMLNode, depth: Int) throws {
            visits += 1
            guard visits <= 200_000, depth <= 100 else { throw bad }
            if let element = node as? XMLElement {
                result.append("element")
                result.append(element.name ?? "")
                result.append(element.uri ?? "")
                for attribute in (element.attributes ?? []).sorted(by: { ($0.name ?? "") < ($1.name ?? "") }) {
                    result.append("attribute")
                    result.append(attribute.name ?? "")
                    result.append(attribute.uri ?? "")
                    result.append(attribute.stringValue ?? "")
                }
                if element.uri == word, ["t", "delText"].contains(element.localName ?? ""), elements(element).isEmpty {
                    result.append("literal")
                    result.append(OOXMLDocumentXML.literalWordText(in: element))
                } else {
                    for child in element.children ?? [] { try walk(child, depth: depth + 1) }
                }
                result.append("end")
            } else {
                result.append("node")
                result.append(String(node.kind.rawValue))
                result.append(node.name ?? "")
                result.append(node.stringValue ?? "")
            }
        }
        for node in document.children ?? [] { try walk(node, depth: 0) }
        return result
    }

    static func parse(_ data: Data) throws -> XMLDocument {
        guard !data.isEmpty, data.count <= maxPart else { throw bad }
        for coding: String.Encoding in [.utf8, .utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian, .utf32BigEndian] {
            if let dtd = "<!DOCTYPE".data(using: coding), data.range(of: dtd) != nil { throw bad }
        }
        let xml = try XMLDocument(data: data, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
        guard xml.dtd == nil else { throw bad }
        return xml
    }

    static func elements(_ node: XMLElement) -> [XMLElement] {
        node.children?.compactMap { $0 as? XMLElement } ?? []
    }

    static func attribute(_ node: XMLElement, _ name: String, word: String) -> String? {
        node.attribute(forLocalName: name, uri: word)?.stringValue
    }

    static func identifier(_ node: XMLElement, word: String) -> Int64? {
        guard let value = attribute(node, "id", word: word), value.utf8.count <= 32 else { return nil }
        return Int64(value)
    }
}
#endif
