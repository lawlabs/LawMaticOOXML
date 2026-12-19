#if os(macOS)
import Foundation

public enum OOXMLCommentEditingError: LocalizedError {
    case unsupported, unsafeSelection, stale, invalidText, incompleteNote, notPreserved

    public var errorDescription: String? {
        switch self {
        case .unsupported: "Здесь доступны только простые классические примечания в основном тексте DOCX."
        case .unsafeSelection: "Выберите обычный текст в пределах одного абзаца."
        case .stale: "Примечание или его положение изменилось. Откройте панель заново."
        case .invalidText: "Введите текст и имя автора. Длина примечания не должна превышать 1900 знаков."
        case .incompleteNote: "Полный текст этого примечания не помещается в редактор или не может быть показан без потерь. Примечание не изменено."
        case .notPreserved: "Не удалось безопасно сохранить примечание. Документ не изменён."
        }
    }
}

/// Whether one verified comment can be edited without losing any original
/// text. Explicit deletion still has its own verified-anchor requirements.
public enum OOXMLReviewCommentAccess: Equatable, Sendable {
    case readOnly
    case editAndDelete
    case deleteOnlyIncompleteText
}

extension OOXMLPackage {
    /// Adds one classic range or point comment in a verified plain body
    /// paragraph. Returns candidate bytes only; it does not write a file.
    public func addingReviewComment(paragraphIndex: Int, range: NSRange,
                                    expectedParagraph: String, text: String,
                                    author: String, date: Date) throws -> Data {
        let value = try CommentEdit.normalizedNote(text)
        let author = try CommentEdit.validatedAuthor(author)
        guard date.timeIntervalSinceReferenceDate.isFinite else { throw OOXMLCommentEditingError.invalidText }
        let editor = try CommentEdit(self, allowCreate: true)
        let paragraph = try editor.plainParagraph(at: paragraphIndex, expected: expectedParagraph, selection: range)
        let id = try editor.nextID()
        try OOXMLDocumentXML.materializeLiteralSpaceNodes(in: editor.body.document)

        // Materialization may replace previously latent text leaves. Re-read
        // the witnesses before moving or splitting any direct runs.
        let refreshed = try editor.plainParagraph(at: paragraphIndex, expected: expectedParagraph, selection: range)
        guard refreshed.node === paragraph.node else { throw OOXMLCommentEditingError.notPreserved }
        try editor.insertAnchors(id: id, selection: range, in: refreshed)
        try editor.appendDefinition(id: id, text: value, author: author, date: date)
        let candidate = try editor.finish(bodyChanged: true)
        let item = try CommentEdit.uniqueComment("comment-\(id)", in: candidate)
        guard item.paragraphIndex == paragraphIndex, item.paragraphOffset == range.location,
              item.paragraphLength == range.length, item.paragraphText?.utf16.elementsEqual(expectedParagraph.utf16) == true,
              item.text.utf16.elementsEqual(value.utf16), item.author == author
        else { throw OOXMLCommentEditingError.notPreserved }
        return candidate.originalData
    }

    /// Edits only the plain note text of one verified classic comment.
    public func editingReviewComment(_ item: OOXMLReviewItem, text: String) throws -> Data {
        let value = try CommentEdit.normalizedNote(text)
        let editor = try CommentEdit(self, allowCreate: false)
        let target = try editor.existing(item, in: self)
        try editor.requireCompleteNote(item, definition: target.definition)
        guard !item.text.utf16.elementsEqual(value.utf16) else { return originalData }
        try editor.replaceDefinitionText(target.definition, with: value)
        let candidate = try editor.finish(bodyChanged: false)
        let changed = try CommentEdit.uniqueComment(item.id, in: candidate)
        guard CommentEdit.sameAnchor(changed, item), changed.text.utf16.elementsEqual(value.utf16)
        else { throw OOXMLCommentEditingError.notPreserved }
        return candidate.originalData
    }

    /// Deletes the comment and its unique main-body anchors together.
    public func deletingReviewComment(_ item: OOXMLReviewItem) throws -> Data {
        let editor = try CommentEdit(self, allowCreate: false)
        let target = try editor.existing(item, in: self)
        try OOXMLDocumentXML.materializeLiteralSpaceNodes(in: editor.body.document)
        target.anchorRun.detach()
        target.starts.forEach { $0.detach() }
        target.ends.forEach { $0.detach() }
        target.definition.detach()
        let candidate = try editor.finish(bodyChanged: true)
        guard try !candidate.reviewCatalog().items.contains(where: { $0.id == item.id })
        else { throw OOXMLCommentEditingError.notPreserved }
        return candidate.originalData
    }

    /// Eligibility for the currently selected item; not intended to scan all
    /// rows of a large comments sidebar simultaneously.
    public func reviewCommentAccess(_ item: OOXMLReviewItem) -> OOXMLReviewCommentAccess {
        guard item.kind == .comment, let editor = try? CommentEdit(self, allowCreate: false),
              let target = try? editor.existing(item, in: self) else { return .readOnly }
        do {
            try editor.requireCompleteNote(item, definition: target.definition)
            return .editAndDelete
        } catch OOXMLCommentEditingError.incompleteNote {
            return .deleteOnlyIncompleteText
        } catch { return .readOnly }
    }

    public func canEditReviewComment(_ item: OOXMLReviewItem) -> Bool {
        reviewCommentAccess(item) == .editAndDelete
    }
}

private struct CommentEdit {
    private static let transitional = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    private static let strict = "http://purl.oclc.org/ooxml/wordprocessingml/main"
    private static let opc = "http://schemas.openxmlformats.org/package/2006/relationships"
    private static let types = "http://schemas.openxmlformats.org/package/2006/content-types"
    private static let relationPath = "word/_rels/document.xml.rels"
    private static let manifestPath = "[Content_Types].xml"
    private static let defaultPath = "word/comments.xml"
    private static let mime = "application/vnd.openxmlformats-officedocument.wordprocessingml.comments+xml"
    private static let transitionalType = "http://schemas.openxmlformats.org/officeDocument/2006/relationships/comments"
    private static let strictType = "http://purl.oclc.org/ooxml/officeDocument/relationships/comments"
    private static let noteUTF16Limit = 1_900
    private static let markerNames: Set<String> = ["commentRangeStart", "commentRangeEnd", "commentReference"]

    struct Part {
        let document: XMLDocument
        let root: XMLElement
    }

    struct Plain {
        let node: XMLElement
        let runs: [(node: XMLElement, leaf: XMLElement, text: String, start: Int)]
    }

    struct Target {
        let definition: XMLElement
        let anchorRun: XMLElement
        let starts: [XMLElement]
        let ends: [XMLElement]
    }

    let original: OOXMLPackage
    let body: Part
    let word: String
    let relationships: Part
    let manifest: Part
    let comments: Part
    let path: String
    let newPart: Bool

    init(_ package: OOXMLPackage, allowCreate: Bool) throws {
        original = package
        guard (try? package.reviewPackageAllowsMutation()) == true else { throw OOXMLCommentEditingError.unsupported }
        guard let main = package.parts[OOXMLPackage.mainDocumentPath], let manifestData = package.parts[Self.manifestPath],
              Set(package.parts.keys.map({ $0.lowercased() })).count == package.parts.count else {
            throw OOXMLCommentEditingError.unsupported
        }
        let document = try Self.parse(main)
        guard document.root.localName == "document", document.root.prefix == "w",
              let namespace = document.root.uri, [Self.transitional, Self.strict].contains(namespace),
              document.root.elements(forLocalName: "body", uri: namespace).count == 1
        else { throw OOXMLCommentEditingError.unsupported }
        body = document
        word = namespace
        manifest = try Self.parse(manifestData)
        guard manifest.root.uri == Self.types, manifest.root.localName == "Types",
              !package.parts.keys.contains(where: Self.modernReviewPart) else {
            throw OOXMLCommentEditingError.unsupported
        }

        if let relationshipData = package.parts[Self.relationPath] {
            relationships = try Self.parse(relationshipData)
        } else {
            guard allowCreate else { throw OOXMLCommentEditingError.unsupported }
            relationships = try Self.parse(Data("<Relationships xmlns=\"\(Self.opc)\"/>".utf8))
        }
        guard relationships.root.uri == Self.opc, relationships.root.localName == "Relationships" else {
            throw OOXMLCommentEditingError.unsupported
        }
        let nodes = Self.children(relationships.root)
        let ids = nodes.compactMap { Self.raw($0, "Id") }
        guard nodes.allSatisfy({ $0.uri == Self.opc && $0.localName == "Relationship" }),
              nodes.count == ids.count, !ids.contains(""), Set(ids).count == ids.count,
              !nodes.contains(where: {
                  let type = Self.raw($0, "Type") ?? ""
                  return (type.lowercased().contains("comments") && ![Self.transitionalType, Self.strictType].contains(type))
                      || type.lowercased().hasSuffix("/people")
              }) else { throw OOXMLCommentEditingError.unsupported }

        let candidates = nodes.filter { [Self.transitionalType, Self.strictType].contains(Self.raw($0, "Type") ?? "") }
        let expectedType = namespace == Self.strict ? Self.strictType : Self.transitionalType
        let overrides = Self.children(manifest.root).filter { $0.uri == Self.types && $0.localName == "Override" }
        if candidates.isEmpty {
            guard allowCreate,
                  !package.parts.keys.contains(where: { $0.lowercased() == Self.defaultPath.lowercased() }),
                  !overrides.contains(where: {
                      Self.raw($0, "PartName")?.lowercased() == "/" + Self.defaultPath.lowercased()
                          || Self.raw($0, "ContentType") == Self.mime
                  }),
                  try Self.marks(in: document.document, word: namespace).isEmpty
            else { throw OOXMLCommentEditingError.unsupported }
            path = Self.defaultPath
            comments = try Self.parse(Data("<w:comments xmlns:w=\"\(namespace)\"/>".utf8))
            newPart = true
            let relationship = Self.element("Relationship", in: relationships.root)
            let next = (1...(ids.count + 1)).first { !ids.contains("rId\($0)") }!
            Self.set(relationship, "Id", "rId\(next)")
            Self.set(relationship, "Type", expectedType)
            Self.set(relationship, "Target", "comments.xml")
            relationships.root.addChild(relationship)
            let override = Self.element("Override", in: manifest.root)
            Self.set(override, "PartName", "/" + path)
            Self.set(override, "ContentType", Self.mime)
            manifest.root.addChild(override)
        } else {
            guard candidates.count == 1, let relation = candidates.first, Self.raw(relation, "Type") == expectedType,
                  [nil, "Internal"].contains(Self.raw(relation, "TargetMode")),
                  let target = Self.raw(relation, "Target"), let resolved = Self.resolve(target, from: ["word"]),
                  resolved != OOXMLPackage.mainDocumentPath, let data = package.parts[resolved] else {
                throw OOXMLCommentEditingError.unsupported
            }
            path = resolved
            let matches = overrides.filter { Self.raw($0, "PartName")?.lowercased() == "/" + resolved.lowercased() }
            guard matches.count == 1, Self.raw(matches[0], "PartName") == "/" + resolved,
                  Self.raw(matches[0], "ContentType") == Self.mime else { throw OOXMLCommentEditingError.unsupported }
            comments = try Self.parse(data)
            newPart = false
        }
        guard comments.root.localName == "comments", comments.root.uri == namespace, comments.root.prefix == "w",
              Self.children(comments.root).allSatisfy({ $0.uri == namespace && $0.prefix == "w" && $0.localName == "comment" })
        else { throw OOXMLCommentEditingError.unsupported }
        let commentNodes = Self.children(comments.root)
        let definitionIDs = commentNodes.compactMap { Self.id($0, word: namespace) }
        guard commentNodes.count <= 512, definitionIDs.count == commentNodes.count,
              Set(definitionIDs).count == definitionIDs.count else { throw OOXMLCommentEditingError.unsupported }
    }

    static func normalizedNote(_ text: String) throws -> String {
        let value = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = value.split(separator: "\n", omittingEmptySubsequences: false)
        guard value.utf16.count <= noteUTF16Limit, (1...24).contains(lines.count),
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              validPlain(value, multiline: true) else { throw OOXMLCommentEditingError.invalidText }
        return value
    }

    static func validatedAuthor(_ name: String) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf16.count <= 120, validPlain(name, multiline: false)
        else { throw OOXMLCommentEditingError.invalidText }
        return name
    }

    private static func validPlain(_ value: String, multiline: Bool) -> Bool {
        value.unicodeScalars.allSatisfy {
            let code = $0.value
            if multiline && (code == 9 || code == 10) { return true }
            return code >= 32 && !(127...159).contains(code) && code != 0xfffe && code != 0xffff
                && !(0x202a...0x202e).contains(code) && !(0x2066...0x2069).contains(code)
        }
    }

    func plainParagraph(at index: Int, expected: String, selection: NSRange) throws -> Plain {
        let paragraphNodes = try body.document.nodes(forXPath: "//*[local-name()='body']//*[local-name()='p']")
            .compactMap { $0 as? XMLElement }
        guard paragraphNodes.indices.contains(index), expected.utf16.count <= 16_384,
              selection.location >= 0, selection.location != NSNotFound, selection.length >= 0,
              selection.location <= expected.utf16.count, selection.length <= expected.utf16.count - selection.location
        else { throw OOXMLCommentEditingError.unsafeSelection }
        var position = 0
        var boundaries: Set<Int> = [0]
        for c in expected { position += String(c).utf16.count; boundaries.insert(position) }
        guard boundaries.contains(selection.location), boundaries.contains(NSMaxRange(selection)) else {
            throw OOXMLCommentEditingError.unsafeSelection
        }
        let paragraph = paragraphNodes[index]
        guard Self.directStoryParagraph(paragraph, root: body.root, word: word) else {
            throw OOXMLCommentEditingError.unsafeSelection
        }
        var full = ""
        var start = 0
        var runs: [(XMLElement, XMLElement, String, Int)] = []
        let pieces = Self.children(paragraph)
        guard pieces.count <= 4_096, pieces.filter({ $0.localName == "pPr" }).count <= 1 else {
            throw OOXMLCommentEditingError.unsafeSelection
        }
        for (index, child) in pieces.enumerated() {
            guard child.uri == word, child.prefix == "w" else { throw OOXMLCommentEditingError.unsafeSelection }
            switch child.localName {
            case "pPr":
                guard index == 0,
                      !Self.children(child).contains(where: { ["sectPr", "pPrChange", "pageBreakBefore"].contains($0.localName ?? "") })
                else { throw OOXMLCommentEditingError.unsafeSelection }
            case "proofErr": continue
            case "r":
                let fragments = Self.children(child)
                let leaves = fragments.filter { $0.localName == "t" }
                guard leaves.count == 1, let leaf = leaves.first, leaf.childCount <= 1,
                      (leaf.attributes ?? []).allSatisfy({ $0.name == "xml:space" }),
                      (child.attributes ?? []).allSatisfy({ $0.uri == word && ["rsidR", "rsidRPr", "rsidDel"].contains($0.localName ?? "") }),
                      fragments.count <= 2, fragments.allSatisfy({ $0.uri == word && $0.prefix == "w" && ["rPr", "t"].contains($0.localName ?? "") }),
                      !Self.children(fragments.first ?? leaf).contains(where: { $0.localName == "rPrChange" })
                else { throw OOXMLCommentEditingError.unsafeSelection }
                let value = OOXMLDocumentXML.literalWordText(in: leaf)
                runs.append((child, leaf, value, start))
                full.append(value)
                start += value.utf16.count
            default: throw OOXMLCommentEditingError.unsafeSelection
            }
        }
        guard full.utf16.elementsEqual(expected.utf16) else { throw OOXMLCommentEditingError.stale }
        return Plain(node: paragraph, runs: runs)
    }

    func nextID() throws -> Int64 {
        let definitions = Set(Self.children(comments.root).compactMap { Self.id($0, word: word) })
        let projected = try Self.marks(in: body.document, word: word)
        let ids = projected.compactMap { Self.id($0, word: word) }
        guard ids.count == projected.count, projected.count <= 1_536,
              Set(ids).isSubset(of: definitions), definitions.count < 512
        else { throw OOXMLCommentEditingError.unsupported }
        let externalIDs = try otherStoryIDs()
        guard externalIDs.isEmpty else { throw OOXMLCommentEditingError.unsupported }
        let next = (0...Int64(definitions.count)).first { !definitions.contains($0) }
        guard let next else { throw OOXMLCommentEditingError.unsupported }
        return next
    }

    func insertAnchors(id: Int64, selection: NSRange, in context: Plain) throws {
        let end = NSMaxRange(selection)
        let chosenCuts = selection.length == 0 ? [selection.location] : [selection.location, end]
        var runPieces: [(node: XMLElement, start: Int, end: Int)] = []
        for run in context.runs {
            let upper = run.start + run.text.utf16.count
            let cuts = chosenCuts.filter { run.start < $0 && $0 < upper }
            if cuts.isEmpty {
                runPieces.append((run.node, run.start, upper))
                continue
            }
            let indices = [run.start] + cuts + [upper]
            guard let insertion = context.node.children?.firstIndex(where: { $0 === run.node })
            else { throw OOXMLCommentEditingError.notPreserved }
            let value = run.text as NSString
            for (offset, endpoints) in zip(indices, indices.dropFirst()).enumerated() {
                let (start, end) = endpoints
                let split = value.substring(with: NSRange(location: start - run.start, length: end - start))
                guard let clone = run.node.copy() as? XMLElement,
                      let leaf = clone.elements(forLocalName: "t", uri: word).first else {
                    throw OOXMLCommentEditingError.notPreserved
                }
                Self.setRunText(leaf, split)
                context.node.insertChild(clone, at: insertion + offset)
                runPieces.append((clone, start, end))
            }
            run.node.detach()
        }
        func childIndex(_ child: XMLElement) throws -> Int {
            guard let index = context.node.children?.firstIndex(where: { $0 === child }) else {
                throw OOXMLCommentEditingError.notPreserved
            }
            return index
        }
        let referenceRun = XMLElement(name: "w:r")
        referenceRun.addChild(Self.marker("commentReference", id: id))
        if selection.length == 0 {
            let target = runPieces.first { $0.start == selection.location && $0.end > $0.start }.map(\.node)
            let index = try target.map(childIndex) ?? context.node.childCount
            context.node.insertChild(referenceRun, at: index)
        } else {
            guard let first = runPieces.first(where: { $0.start == selection.location && $0.end > $0.start }),
                  let last = runPieces.last(where: { $0.end == end && $0.end > $0.start })
            else { throw OOXMLCommentEditingError.notPreserved }
            let left = try childIndex(first.node)
            let right = try childIndex(last.node) + 1
            guard left < right else { throw OOXMLCommentEditingError.notPreserved }
            context.node.insertChild(Self.marker("commentRangeEnd", id: id), at: right)
            context.node.insertChild(referenceRun, at: right + 1)
            context.node.insertChild(Self.marker("commentRangeStart", id: id), at: left)
        }
    }

    func appendDefinition(id: Int64, text: String, author: String, date: Date) throws {
        try materializeCommentSpaces()
        let comment = XMLElement(name: "w:comment")
        Self.set(comment, "w:id", String(id))
        Self.set(comment, "w:author", author)
        Self.set(comment, "w:date", ISO8601DateFormatter().string(from: date))
        for line in text.components(separatedBy: "\n") {
            let paragraph = XMLElement(name: "w:p")
            paragraph.addChild(Self.noteRun(line))
            comment.addChild(paragraph)
        }
        comments.root.addChild(comment)
    }

    func existing(_ item: OOXMLReviewItem, in package: OOXMLPackage) throws -> Target {
        guard item.kind == .comment, item.id.hasPrefix("comment-"),
              let id = Int64(item.id.dropFirst("comment-".count)),
              let paragraphIndex = item.paragraphIndex, item.paragraphOffset != nil,
              item.paragraphLength != nil, item.paragraphText != nil,
              try Self.uniqueComment(item.id, in: package) == item
        else { throw OOXMLCommentEditingError.stale }
        let targets = Self.children(comments.root).filter { Self.id($0, word: word) == id }
        guard targets.count == 1, let definition = targets.first,
              try !otherStoryIDs().contains(id) else { throw OOXMLCommentEditingError.unsupported }
        try validateDefinition(definition)
        let markers = try Self.marks(in: body.document, word: word).filter { Self.id($0, word: word) == id }
        let starts = markers.filter { $0.localName == "commentRangeStart" }
        let ends = markers.filter { $0.localName == "commentRangeEnd" }
        let refs = markers.filter { $0.localName == "commentReference" }
        let paragraphs = try body.document.nodes(forXPath: "//*[local-name()='body']//*[local-name()='p']")
        guard paragraphs.indices.contains(paragraphIndex), let paragraph = paragraphs[paragraphIndex] as? XMLElement,
              Self.directStoryParagraph(paragraph, root: body.root, word: word),
              refs.count == 1, starts.count == ends.count, starts.count <= 1,
              let reference = refs.first, let run = reference.parent as? XMLElement, run.parent === paragraph,
              run.uri == word, run.prefix == "w", run.localName == "r",
              Self.children(run).allSatisfy({ $0 === reference || ($0.uri == word && $0.localName == "rPr") }),
              starts.allSatisfy({ $0.parent === paragraph && $0.prefix == "w" }),
              ends.allSatisfy({ $0.parent === paragraph && $0.prefix == "w" })
        else { throw OOXMLCommentEditingError.unsupported }
        return Target(definition: definition, anchorRun: run, starts: starts, ends: ends)
    }

    private func validateDefinition(_ element: XMLElement) throws {
        let paragraphs = Self.children(element)
        guard (1...24).contains(paragraphs.count),
              (element.attributes ?? []).allSatisfy({ $0.uri == word && ["id", "author", "date", "initials"].contains($0.localName ?? "") })
        else { throw OOXMLCommentEditingError.unsupported }
        for (index, paragraph) in paragraphs.enumerated() {
            guard paragraph.uri == word, paragraph.prefix == "w", paragraph.localName == "p" else {
                throw OOXMLCommentEditingError.unsupported
            }
            var annotationSeen = false
            var contentSeen = false
            for (position, child) in Self.children(paragraph).enumerated() {
                guard child.uri == word, child.prefix == "w" else { throw OOXMLCommentEditingError.unsupported }
                if position == 0, child.localName == "pPr" {
                    // Preserve the note paragraph style. Refuse paragraph
                    // numbering/formatting or revision metadata we cannot keep
                    // when the user replaces a multiline note.
                    guard Self.children(child).allSatisfy({ $0.uri == word && $0.localName == "pStyle" })
                    else { throw OOXMLCommentEditingError.unsupported }
                    continue
                }
                guard child.localName == "r" else { throw OOXMLCommentEditingError.unsupported }
                let content = Self.children(child)
                if content.contains(where: { $0.localName == "annotationRef" }) {
                    guard index == 0, !contentSeen, !annotationSeen,
                          content.allSatisfy({ $0.uri == word && ["rPr", "annotationRef"].contains($0.localName ?? "") })
                    else { throw OOXMLCommentEditingError.unsupported }
                    annotationSeen = true
                } else {
                    guard content.allSatisfy({ $0.uri == word && ["t", "tab"].contains($0.localName ?? "") })
                    else { throw OOXMLCommentEditingError.unsupported }
                    contentSeen = true
                }
            }
        }
    }

    /// The catalog carries a bounded, sanitized preview, not the source
    /// value. Even a seemingly harmless edit replaces every text run, so
    /// require the whole original note to fit and match the dialog exactly.
    func requireCompleteNote(_ item: OOXMLReviewItem, definition: XMLElement) throws {
        var complete = ""
        var remaining = Self.noteUTF16Limit
        func append(_ text: String) throws {
            let count = text.utf16.count
            guard count <= remaining else { throw OOXMLCommentEditingError.incompleteNote }
            complete.append(text)
            remaining -= count
        }

        for (index, paragraph) in Self.children(definition).enumerated() {
            if index != 0 { try append("\n") }
            for run in Self.children(paragraph) where run.localName == "r" {
                for leaf in Self.children(run) {
                    switch leaf.localName {
                    case "t":
                        guard (leaf.children ?? []).allSatisfy({ $0.kind == .text }),
                              (leaf.attributes ?? []).allSatisfy({ $0.name == "xml:space" }) else {
                            throw OOXMLCommentEditingError.incompleteNote
                        }
                        try append(OOXMLDocumentXML.literalWordText(in: leaf))
                    case "tab":
                        guard leaf.childCount == 0, (leaf.attributes ?? []).isEmpty else {
                            throw OOXMLCommentEditingError.incompleteNote
                        }
                        try append("\t")
                    default: break // validated classic annotation marker or its properties
                    }
                }
            }
        }

        guard let editable = try? Self.normalizedNote(complete),
              editable.utf16.elementsEqual(complete.utf16),
              complete.utf16.elementsEqual(item.text.utf16) else {
            throw OOXMLCommentEditingError.incompleteNote
        }
    }

    func replaceDefinitionText(_ element: XMLElement, with text: String) throws {
        try materializeCommentSpaces()
        let old = Self.children(element)
        let lines = text.components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            let paragraph: XMLElement
            if old.indices.contains(index) { paragraph = old[index] }
            else {
                paragraph = XMLElement(name: "w:p")
                if let style = old.last?.elements(forLocalName: "pPr", uri: word).first,
                   let copy = style.copy() as? XMLElement { paragraph.addChild(copy) }
                element.addChild(paragraph)
            }
            for run in Self.children(paragraph) where run.localName == "r"
                && !Self.children(run).contains(where: { $0.localName == "annotationRef" }) { run.detach() }
            paragraph.addChild(Self.noteRun(line))
        }
        old.dropFirst(lines.count).forEach { $0.detach() }
    }

    private func otherStoryIDs() throws -> Set<Int64> {
        var ids: Set<Int64> = []
        for (name, data) in original.parts {
            guard name.lowercased().hasSuffix(".xml"), name != OOXMLPackage.mainDocumentPath, name != path
            else { continue }
            // Only inspect other Word story XML which can contain anchors.
            // Matching lexical names is conservative across namespace prefixes
            // and Unicode XML encodings; files are never looked up externally.
            let possible = Self.markerNames.contains { name in
                [String.Encoding.utf8, .utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian, .utf32BigEndian]
                    .contains { enc in name.data(using: enc).map { data.range(of: $0) != nil } ?? false }
            }
            if possible {
                let document = try Self.parse(data)
                let marks = try Self.marks(in: document.document, word: word)
                let keys = marks.compactMap { Self.id($0, word: word) }
                guard keys.count == marks.count else { throw OOXMLCommentEditingError.unsupported }
                ids.formUnion(keys)
            }
        }
        return ids
    }

    func finish(bodyChanged: Bool) throws -> OOXMLPackage {
        try materializeCommentSpaces()
        var updating = [path: try Self.serialize(comments)]
        if bodyChanged {
            let data = try Self.serialize(body)
            guard let before = original.parts[OOXMLPackage.mainDocumentPath],
                  try OOXMLDocumentXML(data: before).paragraphTexts.map(ArrayUTF16.init)
                    == OOXMLDocumentXML(data: data).paragraphTexts.map(ArrayUTF16.init)
            else { throw OOXMLCommentEditingError.notPreserved }
            updating[OOXMLPackage.mainDocumentPath] = data
        }
        if newPart {
            updating[Self.relationPath] = try Self.serialize(relationships)
            updating[Self.manifestPath] = try Self.serialize(manifest)
        }
        let candidate = try OOXMLPackage(data: original.dataByUpdatingParts(updating: updating))
        guard candidate.parts.filter({ updating[$0.key] == nil }) == original.parts.filter({ updating[$0.key] == nil })
        else { throw OOXMLCommentEditingError.notPreserved }
        return candidate
    }

    static func uniqueComment(_ id: String, in package: OOXMLPackage) throws -> OOXMLReviewItem {
        let matches = try package.reviewCatalog().items.filter { $0.kind == .comment && $0.id == id }
        guard matches.count == 1, let item = matches.first else { throw OOXMLCommentEditingError.stale }
        return item
    }

    static func sameAnchor(_ a: OOXMLReviewItem, _ b: OOXMLReviewItem) -> Bool {
        a.id == b.id && a.author == b.author && a.date == b.date && a.paragraphIndex == b.paragraphIndex
            && a.paragraphOffset == b.paragraphOffset && a.paragraphLength == b.paragraphLength
            && a.paragraphText.map(ArrayUTF16.init) == b.paragraphText.map(ArrayUTF16.init)
    }

    private struct ArrayUTF16: Equatable {
        let units: [UInt16]
        init(_ value: String) { units = Array(value.utf16) }
    }

    private static func directStoryParagraph(_ paragraph: XMLElement, root: XMLElement, word: String) -> Bool {
        var current: XMLElement? = paragraph
        while let node = current, node !== root {
            guard node.uri == word, node.prefix == "w", ["p", "tc", "tr", "tbl", "body"].contains(node.localName ?? "")
            else { return false }
            current = node.parent as? XMLElement
        }
        return current === root
    }

    private static func marker(_ name: String, id: Int64) -> XMLElement {
        let element = XMLElement(name: "w:" + name)
        set(element, "w:id", String(id))
        return element
    }

    private static func noteRun(_ value: String) -> XMLElement {
        let run = XMLElement(name: "w:r")
        for (index, piece) in value.components(separatedBy: "\t").enumerated() {
            if index != 0 { run.addChild(XMLElement(name: "w:tab")) }
            if !piece.isEmpty {
                let t = XMLElement(name: "w:t", stringValue: piece)
                set(t, "xml:space", "preserve")
                run.addChild(t)
            }
        }
        return run
    }

    private static func setRunText(_ node: XMLElement, _ text: String) {
        node.stringValue = text
        set(node, "xml:space", "preserve")
    }

    private func materializeCommentSpaces() throws {
        for node in try comments.document.nodes(forXPath: "//*[local-name()='t' and not(*)]") {
            guard let t = node as? XMLElement, t.uri == word, t.childCount == 0,
                  let name = t.name, let parent = t.parent as? XMLElement,
                  let index = parent.children?.firstIndex(where: { $0 === t }),
                  (t.stringValue ?? "").isEmpty else { continue }
            let literal = OOXMLDocumentXML.literalWordText(in: t)
            if !literal.isEmpty {
                let refreshed = XMLElement(name: name, stringValue: literal)
                refreshed.attributes = t.attributes?.compactMap { $0.copy() as? XMLNode }
                refreshed.namespaces = t.namespaces?.compactMap { $0.copy() as? XMLNode }
                parent.replaceChild(at: index, with: refreshed)
            }
        }
    }

    private static func marks(in document: XMLDocument, word: String) throws -> [XMLElement] {
        let nodes = try document.nodes(forXPath:
            "//*[local-name()='commentRangeStart' or local-name()='commentRangeEnd' or local-name()='commentReference']")
        return nodes.compactMap { $0 as? XMLElement }.filter { $0.uri == word }
    }

    private static func id(_ node: XMLElement, word: String) -> Int64? {
        node.attribute(forLocalName: "id", uri: word)?.stringValue.flatMap(Int64.init)
    }

    private static func modernReviewPart(_ path: String) -> Bool {
        let stem = path.split(separator: "/").last?.lowercased() ?? ""
        return ["commentsextended", "commentsextensible", "commentsids"].contains(where: stem.hasPrefix)
            || stem == "people.xml"
    }

    private static func element(_ name: String, in parent: XMLElement) -> XMLElement {
        let prefix = parent.prefix ?? ""
        return XMLElement(name: prefix.isEmpty ? name : prefix + ":" + name)
    }

    private static func raw(_ node: XMLElement, _ name: String) -> String? {
        node.attributes?.first { $0.name == name && ($0.uri ?? "").isEmpty }?.stringValue
    }

    private static func set(_ element: XMLElement, _ name: String, _ value: String) {
        if let attr = element.attribute(forName: name) { attr.stringValue = value }
        else if let attr = XMLNode.attribute(withName: name, stringValue: value) as? XMLNode { element.addAttribute(attr) }
    }

    private static func children(_ node: XMLElement) -> [XMLElement] {
        node.children?.compactMap { $0 as? XMLElement } ?? []
    }

    private static func parse(_ data: Data) throws -> Part {
        guard !data.isEmpty, data.count <= 12 * 1_024 * 1_024 else { throw OOXMLCommentEditingError.unsupported }
        for encoding: String.Encoding in [.utf8, .utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian, .utf32BigEndian] {
            if let marker = "<!DOCTYPE".data(using: encoding), data.range(of: marker) != nil {
                throw OOXMLCommentEditingError.unsupported
            }
        }
        let document = try XMLDocument(data: data, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
        guard document.dtd == nil, let root = document.rootElement() else { throw OOXMLCommentEditingError.unsupported }
        return Part(document: document, root: root)
    }

    private static func serialize(_ part: Part) throws -> Data {
        let expected = part.document.canonicalXMLStringPreservingComments(true)
        let data = part.document.xmlData(options: [.nodePreserveAll])
        let reparsed = try parse(data)
        guard reparsed.document.canonicalXMLStringPreservingComments(true) == expected
        else { throw OOXMLCommentEditingError.notPreserved }
        return data
    }

    private static func resolve(_ target: String, from directory: [String]) -> String? {
        guard !target.isEmpty, target.utf8.count <= 1_024, !target.hasPrefix("//"),
              !target.unicodeScalars.contains(where: {
                  $0.value < 32 || $0.value == 127 || ":\\?#%".unicodeScalars.contains($0)
              }) else { return nil }
        var path = target.hasPrefix("/") ? [] : directory
        let input = target.hasPrefix("/") ? target.dropFirst() : target[...]
        for piece in input.split(separator: "/", omittingEmptySubsequences: false) {
            switch piece {
            case "": return nil
            case ".": continue
            case "..": guard !path.isEmpty else { return nil }; path.removeLast()
            default: path.append(String(piece))
            }
        }
        return path.isEmpty ? nil : path.joined(separator: "/")
    }
}
#endif
