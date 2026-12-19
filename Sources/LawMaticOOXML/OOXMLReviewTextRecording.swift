#if os(macOS)
import Foundation

public extension OOXMLPackage {
    /// Reads the Word document tracking setting, without enabling or changing it.
    /// Throws for ambiguous or unrecognized settings; callers must fail closed.
    func reviewTrackingIsEnabled() throws -> Bool {
        let (_, word, _) = try TrackedTextEdit.main(self)
        let settings = try InlineReviewRevisions.settingsRoots(parts, word: word)
        var enabled = false
        for root in settings {
            let entries = InlineReviewRevisions.elements(root).filter {
                $0.uri == word && $0.localName == "trackRevisions"
            }
            guard entries.count <= 1 else { throw TrackedTextEdit.bad }
            if let entry = entries.first {
                switch InlineReviewRevisions.attribute(entry, "val", word: word) {
                case nil, "true", "1", "on": enabled = true
                case "false", "0", "off": break
                default: throw TrackedTextEdit.bad
                }
            }
        }
        return enabled
    }

    /// Records a single explicit insertion, deletion, or replacement in a plain
    /// top-level main-story paragraph, using the editor's XML paragraph index and
    /// paragraph-local UTF-16 range. Existing independent inline marks stay
    /// immutable; a supported edit must remain in one plain-text interval.
    /// Does not enable or change the global Track Changes setting.
    func recordingReviewTextChange(paragraphIndex: Int, range: NSRange,
                                   expectedParagraph: String, replacement: String,
                                   author: String, date: Date) throws -> Data {
        guard try reviewPackageAllowsMutation() else { throw TrackedTextEdit.bad }
        let xml = try TrackedTextEdit.record(self, paragraphIndex, range, expectedParagraph,
                                             replacement, author, date)
        let candidate = try dataByUpdatingParts(updating: [Self.mainDocumentPath: xml])
        let reopened = try OOXMLPackage(data: candidate)
        guard reopened.parts[Self.mainDocumentPath] == xml,
              reopened.parts.filter({ $0.key != Self.mainDocumentPath })
                == parts.filter({ $0.key != Self.mainDocumentPath }) else { throw TrackedTextEdit.bad }
        return candidate
    }
}

private enum TrackedTextEdit {
    static let bad = OOXMLReviewRevisionEditingError.unsupportedOrStale
    typealias XML = InlineReviewRevisions

    private struct PlainRegion {
        let start: Int
        let end: Int
        let runs: [XMLElement]
        /// First immutable following sibling, if this interval has no runs.
        let followingRevision: XMLElement?
        /// Continue the previous insertion style at an empty final interval.
        let previousInsertionRun: XMLElement?
    }

    static func main(_ package: OOXMLPackage) throws -> (XMLDocument, String, XMLElement) {
        guard let data = package.parts[OOXMLPackage.mainDocumentPath] else { throw bad }
        let doc = try XML.parse(data)
        guard let root = doc.rootElement(), let word = root.uri,
              XML.words.contains(word), root.localName == "document" else { throw bad }
        let bodies = XML.elements(root).filter { $0.uri == word && $0.localName == "body" }
        guard bodies.count == 1, let body = bodies.first else { throw bad }
        return (doc, word, body)
    }

    static func record(_ package: OOXMLPackage, _ index: Int, _ range: NSRange,
                       _ expected: String, _ replacement: String, _ author: String, _ date: Date) throws -> Data {
        func allowed(_ s: String) -> Bool {
            !s.unicodeScalars.contains {
                $0.value < 32 || (0x7f...0x9f).contains($0.value) || $0.value == 0xfffe || $0.value == 0xffff
            }
        }
        func boundaries(_ text: String) -> Set<Int> {
            var result: Set<Int> = [0]
            var offset = 0
            for character in text {
                offset += String(character).utf16.count
                result.insert(offset)
            }
            return result
        }
        let limit = 16_384
        let dateInterval = date.timeIntervalSince1970
        guard index >= 0, range.location >= 0, range.length >= 0,
              expected.utf16.count <= limit, replacement.utf16.count <= limit,
              !author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              author.utf16.count <= 255, allowed(author), allowed(replacement),
              dateInterval.isFinite, (-62_135_596_800..<253_402_300_800).contains(dateInterval),
              range.location <= expected.utf16.count,
              range.length <= expected.utf16.count - range.location,
              let selected = Range(range, in: expected),
              !expected[selected].utf8.elementsEqual(replacement.utf8) else { throw bad }
        let originalSeams = boundaries(expected)
        guard originalSeams.contains(range.location),
              originalSeams.contains(range.location + range.length) else { throw bad }
        let left = String(expected[..<selected.lowerBound]), right = String(expected[selected.upperBound...])
        let after = left + replacement + right
        let editedSeams = boundaries(after)
        guard after.utf16.count <= limit, editedSeams.contains(left.utf16.count),
              editedSeams.contains(left.utf16.count + replacement.utf16.count)
              else { throw bad }

        let (doc, word, body) = try main(package)
        var target: XMLElement?
        var count = 0, visits = 0, fieldDepth = 0
        var liveRanges = Set<String>(), ids = Set<Int64>()
        var revisionIDCounts: [Int64: Int] = [:]
        func walk(_ node: XMLElement, depth: Int, hidden: Bool) throws {
            visits += 1
            guard visits <= 80_000, depth <= 96 else { throw bad }
            let name = node.localName ?? "", own = node.uri == word
            let hidden = hidden || !own ||
                ["drawing", "pict", "object", "txbxContent", "AlternateContent", "altChunk"].contains(name)
            if let id = XML.identifier(node, word: word) {
                ids.insert(id)
                if own && XML.allRevisionIDs.contains(name) { revisionIDCounts[id, default: 0] += 1 }
            }
            if !hidden {
                if name == "fldChar" {
                    switch XML.attribute(node, "fldCharType", word: word) {
                    case "begin": fieldDepth += 1
                    case "end": guard fieldDepth > 0 else { throw bad }; fieldDepth -= 1
                    case "separate": guard fieldDepth > 0 else { throw bad }
                    default: throw bad
                    }
                }
                for (suffix, opens) in [("Start", true), ("End", false)] where name.hasSuffix(suffix) {
                    let family = String(name.dropLast(suffix.count))
                    guard XML.rangeFamilies.contains(family) else { continue }
                    guard let id = XML.identifier(node, word: word) else { throw bad }
                    let key = family + ":" + String(id)
                    if opens { guard liveRanges.insert(key).inserted else { throw bad } }
                    else { guard liveRanges.remove(key) != nil else { throw bad } }
                }
            }
            if name == "p" {
                if count == index, own, !hidden, node.parent === body, liveRanges.isEmpty, fieldDepth == 0 { target = node }
                count += 1
            }
            for child in XML.elements(node) { try walk(child, depth: depth + 1, hidden: hidden) }
        }
        try walk(body, depth: 0, hidden: false)
        guard liveRanges.isEmpty, fieldDepth == 0, let p = target, XML.simpleParagraph(p, word: word),
              let pName = p.name, let colon = pName.lastIndex(of: ":") else { throw bad }
        let prefix = String(pName[...colon])
        let children = XML.elements(p)
        // Treat primitive existing inline wrappers as opaque siblings, not
        // text runs to redistribute. Other paragraph markup remains out of scope.
        guard children.allSatisfy({ ["pPr", "r", "ins", "del"].contains($0.localName ?? "") }),
              (p.children ?? []).allSatisfy({ $0 is XMLElement || ($0.kind == .text && ($0.stringValue ?? "").allSatisfy(\.isWhitespace)) })
              else { throw bad }

        let original = try XML.witness(doc, word: word)
        try OOXMLDocumentXML.materializeLiteralSpaceNodes(in: doc)
        guard try XML.witness(doc, word: word) == original else { throw bad }

        func plainRunText(_ run: XMLElement, elementName: String) throws -> String {
            guard (run.namespaces ?? []).isEmpty,
                  (run.children ?? []).allSatisfy({ $0 is XMLElement || ($0.kind == .text && ($0.stringValue ?? "").allSatisfy(\.isWhitespace)) })
            else { throw bad }
            let texts = XML.elements(run).filter { $0.localName == elementName }
            guard !texts.isEmpty else { throw bad }
            return try texts.map { text in
                guard (text.namespaces ?? []).isEmpty,
                      (text.children ?? []).allSatisfy({ $0.kind == .text }) else { throw bad }
                return OOXMLDocumentXML.literalWordText(in: text)
            }.joined()
        }

        let start = range.location, end = start + range.length
        var actual = ""
        var displayOffset = 0, plainStart = 0
        var plainRuns: [XMLElement] = []
        var previousInsertionRun: XMLElement?
        var regions: [PlainRegion] = []
        var previousInsertions: [Range<Int>] = []
        var previousDeletions = Set<Int>()
        for child in children {
            switch child.localName {
            case "pPr":
                continue
            case "r":
                let value = try plainRunText(child, elementName: "t")
                actual += value
                displayOffset += value.utf16.count
                plainRuns.append(child)
            case "ins", "del":
                guard let revisionID = XML.identifier(child, word: word),
                      revisionIDCounts[revisionID] == 1,
                      XML.simpleRevisionWrapper(child, word: word) else { throw bad }
                regions.append(.init(start: plainStart, end: displayOffset, runs: plainRuns,
                                     followingRevision: child, previousInsertionRun: previousInsertionRun))
                plainRuns = []
                let runs = XML.elements(child)
                let insertion = child.localName == "ins"
                let value = try runs.map { try plainRunText($0, elementName: insertion ? "t" : "delText") }.joined()
                guard !value.isEmpty else { throw bad }
                if insertion {
                    previousInsertions.append(displayOffset..<(displayOffset + value.utf16.count))
                    actual += value
                    displayOffset += value.utf16.count
                    previousInsertionRun = runs.last
                } else {
                    previousDeletions.insert(displayOffset)
                    previousInsertionRun = nil
                }
                plainStart = displayOffset
            default: throw bad
            }
        }
        regions.append(.init(start: plainStart, end: displayOffset, runs: plainRuns,
                             followingRevision: nil, previousInsertionRun: previousInsertionRun))
        guard actual.utf8.elementsEqual(expected.utf8),
              !previousDeletions.contains(where: { start <= $0 && $0 <= end }) else { throw bad }
        if range.length == 0 {
            // At the validated end of an insertion, place a new sibling to
            // its right. Otherwise a caret at an insertion's start is unsafe.
            let continuesPrevious = previousInsertions.contains { $0.upperBound == start }
            guard !previousInsertions.contains(where: {
                ($0.lowerBound < start && start < $0.upperBound)
                    || ($0.lowerBound == start && !continuesPrevious)
            }) else { throw bad }
        } else {
            guard !previousInsertions.contains(where: { $0.lowerBound < end && start < $0.upperBound })
            else { throw bad }
        }
        guard let region = regions.first(where: { $0.start <= start && end <= $0.end }) else { throw bad }
        let runs = region.runs

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        var next: Int64 = 0
        func wrapper(_ name: String) -> XMLElement {
            while ids.contains(next) { next += 1 }
            defer { next += 1 }
            let node = XMLElement(name: prefix + name)
            for (key, value) in [("id", String(next)), ("author", author),
                                 ("date", formatter.string(from: date))] {
                node.addAttribute(XMLNode.attribute(withName: prefix + key, stringValue: value) as! XMLNode)
            }
            return node
        }
        func copiedRun(_ run: XMLElement?, with nodes: [XMLElement]) throws -> XMLElement {
            if let run {
                guard let copy = run.copy() as? XMLElement else { throw bad }
                for child in (copy.children ?? []) where (child as? XMLElement)?.localName != "rPr" { child.detach() }
                for node in nodes { copy.addChild(node) }
                return copy
            }
            let node = XMLElement(name: prefix + "r")
            nodes.forEach { node.addChild($0) }
            return node
        }
        func textNode(_ name: String, _ value: String) -> XMLElement {
            let node = XMLElement(name: prefix + name, stringValue: value)
            node.addAttribute(XMLNode.attribute(withName: "xml:space", stringValue: "preserve") as! XMLNode)
            return node
        }
        var before: [XMLElement] = [], removed: [XMLElement] = [], tail: [XMLElement] = []
        var insertionStyle: XMLElement?
        var offset = region.start
        for run in runs {
            var a: [XMLElement] = [], b: [XMLElement] = [], c: [XMLElement] = []
            let beginning = offset
            for node in XML.elements(run) where node.localName == "t" {
                let t = OOXMLDocumentXML.literalWordText(in: node)
                let n = t.utf16.count
                let l = min(n, max(0, start - offset)), r = min(n, max(l, end - offset))
                func part(_ from: Int, _ to: Int) throws -> String {
                    let u = t.utf16
                    guard from < to else { return "" }
                    // Slices may share a global grapheme with an adjacent run,
                    // but must not split a Unicode scalar in this run.
                    let slice = Array(u.dropFirst(from).prefix(to - from))
                    let value = String(decoding: slice, as: UTF16.self)
                    guard value.utf16.elementsEqual(slice) else { throw bad }
                    return value
                }
                if l == n, (n != 0 || offset <= start) {
                    guard let clone = node.copy() as? XMLElement else { throw bad }; a.append(clone)
                } else if r == 0 {
                    guard let clone = node.copy() as? XMLElement else { throw bad }; c.append(clone)
                } else {
                    if l > 0 { a.append(textNode("t", try part(0, l))) }
                    if r > l { b.append(textNode("delText", try part(l, r))) }
                    if r < n { c.append(textNode("t", try part(r, n))) }
                }
                offset += n
            }
            if beginning < start && start <= offset { insertionStyle = run }
            if insertionStyle == nil && beginning == start { insertionStyle = run }
            if !a.isEmpty { before.append(try copiedRun(run, with: a)) }
            if !b.isEmpty { removed.append(try copiedRun(run, with: b)) }
            if !c.isEmpty { tail.append(try copiedRun(run, with: c)) }
        }
        guard (range.length == 0) == removed.isEmpty else { throw bad }
        let following: Int
        if let sourceSibling = runs.first ?? region.followingRevision {
            guard let index = p.children?.firstIndex(where: { $0 === sourceSibling }) else { throw bad }
            following = index
        } else {
            following = p.children?.count ?? 0
        }
        runs.forEach { $0.detach() }
        var candidate = before
        if !removed.isEmpty {
            let deletion = wrapper("del")
            for run in removed { deletion.addChild(run) }
            candidate.append(deletion)
        }
        if !replacement.isEmpty {
            let insertion = wrapper("ins")
            insertion.addChild(try copiedRun(insertionStyle ?? region.previousInsertionRun,
                                               with: [textNode("t", replacement)]))
            candidate.append(insertion)
        }
        candidate += tail
        for (i, node) in candidate.enumerated() { p.insertChild(node, at: following + i) }
        // The approved plain interval alone was replaced; all other source
        // siblings (including every preexisting revision) remain untouched.
        func visibleText(of paragraph: XMLElement) throws -> String {
            try XML.elements(paragraph).map { node in
                switch node.localName {
                case "r": return try plainRunText(node, elementName: "t")
                case "ins": return try XML.elements(node).map { try plainRunText($0, elementName: "t") }.joined()
                default: return ""
                }
            }.joined()
        }
        guard try visibleText(of: p).utf8.elementsEqual(after.utf8) else { throw bad }
        let witness = try XML.witness(doc, word: word)
        let result = doc.xmlData(options: [.nodePreserveAll])
        guard try XML.witness(XML.parse(result), word: word) == witness else { throw bad }
        return result
    }
}
#endif
