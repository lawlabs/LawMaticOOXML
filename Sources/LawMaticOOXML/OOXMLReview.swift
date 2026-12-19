#if os(macOS)
import Foundation

public struct OOXMLReviewCatalog: Equatable, Sendable {
    public let items: [OOXMLReviewItem]
}

public struct OOXMLReviewItem: Equatable, Sendable, Identifiable {
    public enum Kind: String, Equatable, Sendable {
        case comment, insertion, deletion, moveFrom, moveTo, formatChange, other
    }

    /// Stable within the source document, even when equal snippets recur.
    public let id: String
    public let kind: Kind
    public let author: String?
    public let date: String?
    public let text: String
    /// Global main body paragraph order, as used by the editor projection.
    public let paragraphIndex: Int?
    /// A verified same-paragraph span in the final-visible UTF-16 text.
    public let paragraphOffset: Int?
    public let paragraphLength: Int?
    /// A visible-text witness for navigation. Compare its UTF-16 units with
    /// the editor paragraph before using either the span or paragraph index.
    public let paragraphText: String?
    /// Includes exact text and OOXML identity for otherwise writable inline
    /// revisions. The sidebar excerpt alone cannot distinguish stale tails.
    let editableRevisionWitness: [UInt8]?
}

extension OOXMLPackage {
    /// Reads main-story review markup. Classic comments are resolved from
    /// the main document part's internal OPC relationship only. Nothing is
    /// edited, serialized, downloaded, or inferred from a missing relationship.
    public func reviewCatalog() throws -> OOXMLReviewCatalog {
        guard let data = parts[Self.mainDocumentPath] else { throw OOXMLPackageError.missingMainDocument }
        return try ReviewReader(parts: parts, mainPath: Self.mainDocumentPath).read(data)
    }
}

private struct ReviewReader {
    private static let words: Set<String> = [
        "http://schemas.openxmlformats.org/wordprocessingml/2006/main",
        "http://purl.oclc.org/ooxml/wordprocessingml/main"
    ]
    private static let packageRelationships = "http://schemas.openxmlformats.org/package/2006/relationships"
    private static let revisionUTCNamespace = "http://schemas.microsoft.com/office/word/2023/wordml/word16du"
    private static let commentRelations: Set<String> = [
        "http://schemas.openxmlformats.org/officeDocument/2006/relationships/comments",
        "http://purl.oclc.org/ooxml/officeDocument/relationships/comments"
    ]
    private static let maxPart = 12 * 1_024 * 1_024
    private static let maxMarkers = 6_000
    private static let maxItems = 2_000
    private static let maxDepth = 96
    private static let maxElements = 300_000
    private static let markElements: Set<String> = ["commentRangeStart", "commentRangeEnd", "commentReference"]
    private static let safeBodyContainers: Set<String> = ["body", "tbl", "tr", "tc", "p"]
    private static let skipStories: Set<String> = ["drawing", "pict", "object", "txbxContent", "altChunk", "AlternateContent"]
    private static let snapshots: Set<String> = ["pPrChange", "rPrChange", "tblPrChange", "tblGridChange", "trPrChange", "tcPrChange", "sectPrChange"]
    private static let simpleProperties: Set<String> = ["pPr", "rPr"]
    private static let nonprinting: Set<String> = [
        "proofErr", "bookmarkStart", "bookmarkEnd", "permStart", "permEnd",
        "moveFromRangeStart", "moveFromRangeEnd", "moveToRangeStart", "moveToRangeEnd",
        "lastRenderedPageBreak"
    ]

    let parts: [String: Data]
    let mainPath: String

    private struct Paragraph {
        let index: Int
        let text: String
        let spans: [ObjectIdentifier: NSRange]
        let graphemeBoundaries: Set<Int>
    }

    private struct Pending {
        let node: XMLElement
        let ordinal: Int
        let kind: OOXMLReviewItem.Kind
        let paragraph: ObjectIdentifier?
        let exact: Bool
    }

    private struct Mark {
        let node: XMLElement
        let ordinal: Int
        let paragraph: ObjectIdentifier?
    }

    private struct Marks {
        var starts: [Mark] = []
        var ends: [Mark] = []
        var references: [Mark] = []

        var firstOrdinal: Int {
            [starts.first, ends.first, references.first].compactMap { $0?.ordinal }.min() ?? Int.max
        }

        mutating func record(_ mark: Mark, name: String) {
            switch name {
            case "commentRangeStart": if starts.count < 2 { starts.append(mark) }
            case "commentRangeEnd": if ends.count < 2 { ends.append(mark) }
            default: if references.count < 2 { references.append(mark) }
            }
        }
    }

    func read(_ data: Data) throws -> OOXMLReviewCatalog {
        let document = try Self.parse(data)
        guard let root = document.rootElement(), let word = root.uri,
              Self.words.contains(word), root.localName == "document" else {
            throw OOXMLPackageError.invalidPackage
        }
        let bodies = Self.children(root).filter { $0.uri == word && $0.localName == "body" }
        guard bodies.count == 1, let body = bodies.first else { throw OOXMLPackageError.invalidPackage }

        var pending: [Pending] = []
        var comments: [Int64: Marks] = [:]
        var paragraphNodes: [ObjectIdentifier: (Int, XMLElement)] = [:]
        var paragraphCount = 0
        var ordinal = 0

        // Walk even through unsupported branches for paragraph numbering, in
        // the same descendant document order as the existing OOXML editor.
        // Never collect review metadata out of nested object/alternate stories.
        func walk(_ node: XMLElement, depth: Int, paragraph: ObjectIdentifier?,
                  permitted: Bool, plainBody: Bool, inline: Bool, hidden: Bool) throws {
            ordinal += 1
            guard ordinal <= Self.maxElements, depth <= Self.maxDepth else {
                throw OOXMLPackageError.invalidPackage
            }
            let name = node.localName ?? ""
            let own = node.uri == word
            let metadataAllowed = permitted && own && !Self.skipStories.contains(name)
            var current = paragraph
            if name == "p" {
                let index = paragraphCount
                paragraphCount += 1
                current = nil
                if own && plainBody && !hidden {
                    let identifier = ObjectIdentifier(node)
                    paragraphNodes[identifier] = (index, node)
                    current = identifier
                }
            }

            if metadataAllowed {
                if Self.markElements.contains(name), let id = Self.identifier(node, word: word),
                   comments[id] != nil || comments.count < Self.maxMarkers {
                    let parentName = (node.parent as? XMLElement)?.localName
                    let inlinePlacement = name == "commentReference" ? parentName == "r" : parentName != "r"
                    let mark = Mark(node: node, ordinal: ordinal,
                                    paragraph: inline && inlinePlacement && !hidden ? current : nil)
                    comments[id, default: Marks()].record(mark, name: name)
                } else if pending.count < Self.maxItems, let kind = Self.revisionKind(name) {
                    let parentName = (node.parent as? XMLElement)?.localName
                    let structural = current == nil
                        || ["trPr", "tcPr", "sectPr", "pPr"].contains(parentName ?? "") && kind != .formatChange
                    let exact = !hidden && !structural && inline && (kind == .insertion || kind == .moveTo)
                    pending.append(Pending(node: node, ordinal: ordinal, kind: kind,
                                           paragraph: structural || hidden ? nil : current, exact: exact))
                }
            }

            let hiddenChild = hidden || (own && (name == "del" || name == "moveFrom"))
            let plainChild = plainBody && own && Self.safeBodyContainers.contains(name)
            let inlineChild = !hiddenChild && own && (
                (name == "p" && current != nil)
                || (inline && ["r", "ins", "moveTo", "hyperlink"].contains(name))
            )
            for child in Self.children(node) {
                try walk(child, depth: depth + 1, paragraph: current,
                         permitted: metadataAllowed && !Self.snapshots.contains(name),
                         plainBody: plainChild, inline: inlineChild, hidden: hiddenChild)
            }
        }
        try walk(body, depth: 0, paragraph: nil, permitted: true, plainBody: true, inline: false, hidden: false)

        // Project only paragraphs needed by a card, once per paragraph.
        var cache: [ObjectIdentifier: Paragraph] = [:]
        var unsupported: Set<ObjectIdentifier> = []
        func location(_ identifier: ObjectIdentifier?) -> Paragraph? {
            guard let identifier, let (index, node) = paragraphNodes[identifier],
                  !unsupported.contains(identifier) else { return nil }
            if let cached = cache[identifier] { return cached }
            guard let projection = Self.paragraph(node, index: index, word: word) else {
                unsupported.insert(identifier)
                return nil
            }
            cache[identifier] = projection
            return projection
        }

        var items: [(Int, OOXMLReviewItem)] = pending.map { review in
            let para = location(review.paragraph)
            let span = review.exact ? para?.spans[ObjectIdentifier(review.node)] : nil
            let preview = Self.excerpt(review.node, word: word, includeDeleted: review.kind == .deletion || review.kind == .moveFrom)
            return (review.ordinal, Self.item(id: "revision-\(review.ordinal)", kind: review.kind, node: review.node,
                     word: word, text: preview, paragraph: para, span: span))
        }

        if !comments.isEmpty, let definitions = commentDefinitions(word: word, wanted: Set(comments.keys)) {
            for (id, marks) in comments {
                guard let node = definitions.nodes[id] else { continue }
                var para: Paragraph?
                var span: NSRange?
                if marks.references.count == 1, let reference = marks.references.first {
                    if marks.starts.isEmpty && marks.ends.isEmpty {
                        para = location(reference.paragraph)
                        span = para?.spans[ObjectIdentifier(reference.node)]
                    } else if marks.starts.count + marks.ends.count == 1,
                              let point = marks.starts.first ?? marks.ends.first, point.ordinal < reference.ordinal,
                              reference.paragraph != nil {
                        // OOXML defines a lone range boundary as a point,
                        // provided a unique commentReference still exists.
                        para = location(point.paragraph)
                        span = para?.spans[ObjectIdentifier(point.node)]
                    } else if marks.starts.count == 1, marks.ends.count == 1,
                              let start = marks.starts.first, let end = marks.ends.first,
                              start.ordinal < end.ordinal, end.ordinal < reference.ordinal,
                              start.paragraph != nil, end.paragraph != nil, reference.paragraph != nil {
                        para = location(start.paragraph)
                        if start.paragraph == end.paragraph,
                           let a = para?.spans[ObjectIdentifier(start.node)]?.location,
                           let b = para?.spans[ObjectIdentifier(end.node)]?.location, b >= a {
                            span = NSRange(location: a, length: b - a)
                        }
                    }
                }
                items.append((marks.firstOrdinal, Self.item(id: "comment-\(id)", kind: .comment, node: node,
                    word: word, text: Self.commentExcerpt(node, word: word), paragraph: para, span: span)))
            }
            // Foundation nodes belong to their parsed document.
            withExtendedLifetime(definitions.document) {}
        }

        return OOXMLReviewCatalog(items: items.sorted { $0.0 < $1.0 }.prefix(Self.maxItems).map(\.1))
    }

    private static func item(id: String, kind: OOXMLReviewItem.Kind, node: XMLElement, word: String,
                             text: String, paragraph: Paragraph?, span: NSRange?) -> OOXMLReviewItem {
        let author = attribute(node, "author", word: word).map { clean($0, limit: 240, multiline: false) }
        let aux = kind == .comment ? nil
            : node.attribute(forLocalName: "dateUtc", uri: revisionUTCNamespace)?.stringValue
        let date = (aux.flatMap(validUTC) ?? attribute(node, "date", word: word))
            .map { clean($0, limit: 80, multiline: false) }
        let safeSpan = span.flatMap { range in
            paragraph.flatMap {
                $0.graphemeBoundaries.contains(range.location) && $0.graphemeBoundaries.contains(NSMaxRange(range))
                    ? range : nil
            }
        }
        let editableRevisionWitness: [UInt8]?
        if kind == .insertion || kind == .deletion,
           let parent = node.parent as? XMLElement, parent.uri == word, parent.localName == "p",
           let body = parent.parent as? XMLElement, body.uri == word, body.localName == "body",
           InlineReviewRevisions.simpleRevisionWrapper(node, word: word) {
            // UTF-8 bytes compare exactly, including different Unicode
            // normalizations that Swift String considers equivalent.
            editableRevisionWitness = Array(node.xmlString(options: [.nodePreserveAll]).utf8)
        } else {
            editableRevisionWitness = nil
        }
        return OOXMLReviewItem(id: id, kind: kind, author: author.flatMap { $0.isEmpty ? nil : $0 },
            date: date.flatMap { $0.isEmpty ? nil : $0 }, text: text,
            paragraphIndex: paragraph?.index, paragraphOffset: safeSpan?.location, paragraphLength: safeSpan?.length,
            paragraphText: paragraph?.text, editableRevisionWitness: editableRevisionWitness)
    }

    private static func revisionKind(_ name: String) -> OOXMLReviewItem.Kind? {
        switch name {
        case "ins": .insertion
        case "del": .deletion
        case "moveFrom": .moveFrom
        case "moveTo": .moveTo
        case "pPrChange", "rPrChange", "tblPrChange", "tblGridChange", "trPrChange", "tcPrChange", "sectPrChange": .formatChange
        case "cellIns", "cellDel", "cellMerge", "numberingChange",
             "customXmlInsRangeStart", "customXmlDelRangeStart", "customXmlMoveFromRangeStart",
             "customXmlMoveToRangeStart": .other
        default: nil
        }
    }

    private static func paragraph(_ paragraph: XMLElement, index: Int, word: String) -> Paragraph? {
        var text = ""
        var length = 0
        var spans: [ObjectIdentifier: NSRange] = [:]
        var visits = 0
        func append(_ value: String) -> Bool {
            let count = value.utf16.count
            guard count <= 16_384 - length else { return false }
            text.append(value)
            length += count
            return true
        }
        func scan(_ node: XMLElement, depth: Int) -> Bool {
            visits += 1
            guard visits <= 16_384, depth <= maxDepth, node.uri == word, let name = node.localName else { return false }
            if markElements.contains(name) {
                spans[ObjectIdentifier(node)] = NSRange(location: length, length: 0)
                return true
            }
            if nonprinting.contains(name) || simpleProperties.contains(name) { return true }
            switch name {
            case "del", "moveFrom":
                // Final view excludes them. A table/paragraph/drawing hidden
                // inside a revision can change editor topology; don't navigate.
                return children(node).allSatisfy { deleted in
                    deleted.uri == word && deleted.localName == "r" && children(deleted).allSatisfy {
                        $0.uri == word && ["rPr", "delText", "t", "tab", "cr", "br"].contains($0.localName ?? "")
                    }
                }
            case "t": return children(node).isEmpty && append(OOXMLDocumentXML.literalWordText(in: node))
            case "tab": return append("\t")
            case "cr": return append("\u{2028}")
            case "br":
                guard [nil, "textWrapping"].contains(attribute(node, "type", word: word)) else { return false }
                return append("\u{2028}")
            case "r", "ins", "moveTo", "hyperlink":
                let begin = length
                guard children(node).allSatisfy({ scan($0, depth: depth + 1) }) else { return false }
                if name == "ins" || name == "moveTo" {
                    spans[ObjectIdentifier(node)] = NSRange(location: begin, length: length - begin)
                }
                return true
            default: return false
            }
        }
        guard children(paragraph).allSatisfy({ scan($0, depth: 0) }) else { return nil }
        var boundary = 0
        var graphemes: Set<Int> = [0]
        for character in text {
            boundary += String(character).utf16.count
            graphemes.insert(boundary)
        }
        return Paragraph(index: index, text: text, spans: spans, graphemeBoundaries: graphemes)
    }

    private static func validUTC(_ value: String) -> String? {
        guard value.utf8.count <= 40, value.hasSuffix("Z"),
              (try? Date(value, strategy: .iso8601)) != nil else { return nil }
        return value
    }

    private static func commentExcerpt(_ node: XMLElement, word: String) -> String {
        let paragraphs = children(node)
        guard paragraphs.allSatisfy({ $0.uri == word && $0.localName == "p" }) else {
            return excerpt(node, word: word, includeDeleted: false)
        }
        // Classic note paragraphs are actual lines. In particular do not
        // collapse an empty paragraph added intentionally by Ctrl+Enter or
        // pasted with adjacent line breaks.
        var text = ""
        for (index, paragraph) in paragraphs.prefix(256).enumerated() {
            if index != 0 { text.append("\n") }
            let remaining = 2_000 - text.utf16.count
            if remaining <= 0 { break }
            let value = excerpt(paragraph, word: word, includeDeleted: false)
            text.append(clean(value, limit: remaining, multiline: true))
            if text.utf16.count >= 2_000 { break }
        }
        return text
    }

    private static func excerpt(_ node: XMLElement, word: String, includeDeleted: Bool) -> String {
        var value = ""
        var separator = false
        var visits = 0
        let limit = 2_000
        func append(_ text: String) {
            guard !text.isEmpty else { return }
            if separator && !value.isEmpty && value.utf16.count < limit { value.append("\n") }
            separator = false
            value.append(clean(text, limit: max(0, limit - value.utf16.count), multiline: true))
        }
        func collect(_ child: XMLElement, depth: Int) {
            visits += 1
            guard child.uri == word, let name = child.localName, depth <= maxDepth,
                  visits <= 4_096, value.utf16.count < limit,
                  !skipStories.contains(name), !snapshots.contains(name), !simpleProperties.contains(name) else { return }
            if !includeDeleted && (name == "del" || name == "moveFrom") { return }
            switch name {
            case "t", "delText": if name == "t" || includeDeleted { append(OOXMLDocumentXML.literalWordText(in: child)) }
            case "tab": append("\t")
            case "br", "cr": append("\n")
            default:
                if name == "p" { separator = true }
                for grandchild in children(child) {
                    if visits >= 4_096 || value.utf16.count >= limit { break }
                    collect(grandchild, depth: depth + 1)
                }
                if name == "p" { separator = true }
            }
        }
        collect(node, depth: 0)
        return value
    }

    private func commentDefinitions(word: String, wanted: Set<Int64>)
        -> (document: XMLDocument, nodes: [Int64: XMLElement])? {
        let source = mainPath.split(separator: "/").map(String.init)
        guard let file = source.last else { return nil }
        let directory = Array(source.dropLast())
        let relPath = (directory + ["_rels", file + ".rels"]).joined(separator: "/")
        guard let data = parts[relPath], let xml = try? Self.parse(data), let root = xml.rootElement(),
              root.uri == Self.packageRelationships, root.localName == "Relationships" else { return nil }
        let relations = Self.children(root).filter { $0.uri == Self.packageRelationships && $0.localName == "Relationship" }
        let candidates = relations.filter { Self.commentRelations.contains(Self.unqualified($0, "Type") ?? "") }
        guard candidates.count == 1, let relation = candidates.first,
              let id = Self.unqualified(relation, "Id"), !id.isEmpty,
              relations.filter({ Self.unqualified($0, "Id") == id }).count == 1,
              [nil, "Internal"].contains(Self.unqualified(relation, "TargetMode")),
              let target = Self.unqualified(relation, "Target"),
              let path = Self.resolve(target, relativeTo: directory), path != mainPath,
              let comments = parts[path], let document = try? Self.parse(comments),
              let body = document.rootElement(), body.uri == word, body.localName == "comments" else { return nil }
        var definitions: [Int64: XMLElement] = [:]
        var duplicates: Set<Int64> = []
        for definition in Self.children(body) where definition.uri == word && definition.localName == "comment" {
            guard let key = Self.identifier(definition, word: word), wanted.contains(key), !duplicates.contains(key)
            else { continue }
            if definitions.updateValue(definition, forKey: key) != nil {
                definitions.removeValue(forKey: key)
                duplicates.insert(key)
            }
        }
        return (document, definitions)
    }

    private static func resolve(_ target: String, relativeTo directory: [String]) -> String? {
        guard !target.isEmpty, target.utf8.count <= 1_024, !target.hasPrefix("//"),
              !target.unicodeScalars.contains(where: {
                  $0.value < 0x20 || $0.value == 0x7f || ":\\?#%".unicodeScalars.contains($0)
              }) else { return nil }
        var path = target.hasPrefix("/") ? [] : directory
        let relative = target.hasPrefix("/") ? target.dropFirst() : target[...]
        for piece in relative.split(separator: "/", omittingEmptySubsequences: false) {
            switch piece {
            case "": return nil
            case ".": continue
            case "..": guard !path.isEmpty else { return nil }; path.removeLast()
            default: path.append(String(piece))
            }
        }
        return path.isEmpty ? nil : path.joined(separator: "/")
    }

    private static func parse(_ data: Data) throws -> XMLDocument {
        guard !data.isEmpty, data.count <= maxPart else { throw OOXMLPackageError.invalidPackage }
        // Reject DTDs before giving the bytes to the XML parser, including
        // alternate Unicode byte orders understood by Foundation. Keep the
        // parser's external-entity prohibition and post-parse check as well.
        for encoding: String.Encoding in [.utf8, .utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian, .utf32BigEndian] {
            if let marker = "<!DOCTYPE".data(using: encoding), data.range(of: marker) != nil {
                throw OOXMLPackageError.invalidPackage
            }
        }
        let xml = try XMLDocument(data: data, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
        guard xml.dtd == nil else { throw OOXMLPackageError.invalidPackage }
        return xml
    }

    private static func children(_ node: XMLElement) -> [XMLElement] {
        node.children?.compactMap { $0 as? XMLElement } ?? []
    }

    private static func attribute(_ node: XMLElement, _ name: String, word: String) -> String? {
        node.attribute(forLocalName: name, uri: word)?.stringValue
    }

    private static func identifier(_ node: XMLElement, word: String) -> Int64? {
        guard let value = attribute(node, "id", word: word), value.utf8.count <= 32 else { return nil }
        return Int64(value)
    }

    private static func unqualified(_ node: XMLElement, _ name: String) -> String? {
        node.attributes?.first { $0.name == name && ($0.uri ?? "").isEmpty }?.stringValue
    }

    private static func clean(_ input: String, limit: Int, multiline: Bool) -> String {
        guard limit > 0 else { return "" }
        var result = ""
        var remaining = limit
        for scalar in input.unicodeScalars {
            let value = scalar.value
            if value < 32 || (127...159).contains(value) || (0x202A...0x202E).contains(value)
                || (0x2066...0x2069).contains(value) {
                if !(multiline && (value == 9 || value == 10)) { continue }
            }
            let size = value > 0xFFFF ? 2 : 1
            guard size <= remaining else { break }
            result.unicodeScalars.append(scalar)
            remaining -= size
            if remaining == 0 { break }
        }
        return result
    }
}
#endif
