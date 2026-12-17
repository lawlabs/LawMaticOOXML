#if os(macOS)
import Foundation

/// Ruler values in twentieths of a point. First line is relative to body left.
public struct OOXMLParagraphIndent: Equatable, Sendable {
    public var left: Int
    public var firstLine: Int
    public var right: Int

    public init(left: Int, firstLine: Int, right: Int) {
        self.left = left
        self.firstLine = firstLine
        self.right = right
    }

    var hasSafeNumbers: Bool {
        (0...200_000).contains(left) && (0...200_000).contains(right)
            && (-200_000...200_000).contains(firstLine) && left + firstLine >= 0
    }
}

/// One paragraph's exact before/after values in an atomic ruler operation.
public struct OOXMLRulerIndentChange: Equatable, Sendable {
    public let paragraphIndex: Int
    public let expectedText: String
    public let before: OOXMLParagraphIndent
    public let after: OOXMLParagraphIndent

    public init(paragraphIndex: Int, expectedText: String, before: OOXMLParagraphIndent, after: OOXMLParagraphIndent) {
        self.paragraphIndex = paragraphIndex
        self.expectedText = expectedText
        self.before = before
        self.after = after
    }
}

public extension OOXMLPackage {
    /// Compatibility entry for a set of paragraphs with identical values.
    func changingRulerIndents(
        paragraphs: [Int], expectedText: [String],
        from before: OOXMLParagraphIndent, to after: OOXMLParagraphIndent
    ) throws -> Data {
        guard paragraphs.count == expectedText.count else { throw OOXMLPackageError.unsafeStructuralParagraphEdit }
        return try changingRulerIndents(zip(paragraphs, expectedText).map {
            .init(paragraphIndex: $0.0, expectedText: $0.1, before: before, after: after)
        })
    }

    /// Edit only affected axes. Validate the entire selection, including any
    /// unchanged targets, before altering a single XML node.
    func changingRulerIndents(_ changes: [OOXMLRulerIndentChange]) throws -> Data {
        guard !changes.isEmpty, changes.count <= 200,
              Set(changes.map(\.paragraphIndex)).count == changes.count,
              changes.allSatisfy({ $0.before.hasSafeNumbers && $0.after.hasSafeNumbers }),
              let source = parts[Self.mainDocumentPath], source.count <= 8 * 1024 * 1024
        else { throw OOXMLPackageError.unsafeStructuralParagraphEdit }
        let xml = try XMLDocument(data: source, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
        let w = RulerIndentXML.word
        guard let root = xml.rootElement(), root.uri == w, let body = root.rulerChild("body") else {
            throw OOXMLPackageError.unsafeStructuralParagraphEdit
        }
        let nodes = try xml.nodes(forXPath: "//*[local-name()='body']//*[local-name()='p']")
            .compactMap { $0 as? XMLElement }
        let oldContent = try OOXMLDocumentXML(data: source).paragraphTexts
        let styles = try RulerIndentXML.styles(parts["word/styles.xml"])
        var checked = [(XMLElement, OOXMLRulerIndentChange)]()
        for change in changes {
            let index = change.paragraphIndex
            guard nodes.indices.contains(index), oldContent.indices.contains(index),
                  oldContent[index].utf16.elementsEqual(change.expectedText.utf16),
                  nodes[index].uri == w, nodes[index].parent === body,
                  RulerIndentXML.canEdit(nodes[index], styles: styles),
                  RulerIndentXML.effectiveIndent(of: nodes[index], styles: styles) == change.before
            else { throw OOXMLPackageError.unsafeStructuralParagraphEdit }
            if change.before != change.after { checked.append((nodes[index], change)) }
        }
        guard !checked.isEmpty else { return originalData }
        try OOXMLDocumentXML.materializeLiteralSpaceNodes(in: xml)
        for (node, change) in checked {
            try RulerIndentXML.write(before: change.before, after: change.after, paragraph: node)
        }
        let result = xml.xmlData(options: [.nodePreserveAll])
        let rewritten = try OOXMLDocumentXML(data: result).paragraphTexts
        guard rewritten.count == oldContent.count,
              zip(rewritten, oldContent).allSatisfy({ $0.utf16.elementsEqual($1.utf16) })
        else { throw OOXMLPackageError.unsafeTextMapping }
        return try dataByUpdatingParts(updating: [Self.mainDocumentPath: result])
    }
}

/// WordprocessingML CT_PPrBase child order for regenerated properties
/// and for insertion of a new indent. Existing unknown XML is left in place.
enum OOXMLParagraphPropertyOrder {
    static let names = [
        "pStyle","keepNext","keepLines","pageBreakBefore","framePr","widowControl","numPr","suppressLineNumbers",
        "pBdr","shd","tabs","suppressAutoHyphens","kinsoku","wordWrap","overflowPunct","topLinePunct","autoSpaceDE",
        "autoSpaceDN","bidi","adjustRightInd","snapToGrid","spacing","ind","contextualSpacing","mirrorIndents",
        "suppressOverlap","jc","textDirection","textAlignment","textboxTightWrap","outlineLvl","divId","cnfStyle",
        "rPr","sectPr","pPrChange"
    ]
}

private enum RulerIndentXML {
    static let word = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    private static let order = OOXMLParagraphPropertyOrder.names
    private static let incompatible = Set(["bidi","mirrorIndents","adjustRightInd","textDirection","numPr",
                                           "sectPr","pPrChange","framePr","divId","cnfStyle"])
    struct Styles {
        let document: XMLDocument?
        let defaults: XMLElement?
        let defaultID: String?
        let definitions: [String: XMLElement]
    }

    static func styles(_ data: Data?) throws -> Styles {
        guard let data else { return .init(document: nil, defaults: nil, defaultID: nil, definitions: [:]) }
        let doc = try XMLDocument(data: data, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
        guard let root = doc.rootElement(), root.uri == word else { throw OOXMLPackageError.unsafeStructuralParagraphEdit }
        var definitions = [String: XMLElement]()
        var defaultID: String?
        for style in root.rulerChildren("style") where style.rulerAttribute("type") == "paragraph" {
            guard let id = style.rulerAttribute("styleId"), definitions[id] == nil
            else { throw OOXMLPackageError.unsafeStructuralParagraphEdit }
            definitions[id] = style
            if ["1", "true", "on"].contains(style.rulerAttribute("default") ?? "") {
                guard defaultID == nil else { throw OOXMLPackageError.unsafeStructuralParagraphEdit }
                defaultID = id
            }
        }
        return .init(document: doc, defaults: root.rulerChild("docDefaults")?.rulerChild("pPrDefault")?.rulerChild("pPr"),
                     defaultID: defaultID, definitions: definitions)
    }

    private static func propertyLayers(of paragraph: XMLElement, styles: Styles) -> [XMLElement]? {
        let direct = paragraph.rulerChildren("pPr")
        guard direct.count <= 1 else { return nil }
        var seen = Set<String>()
        var identifier = direct.first?.rulerChild("pStyle")?.rulerAttribute("val") ?? styles.defaultID
        var inherited = [XMLElement]()
        while let id = identifier {
            guard seen.insert(id).inserted, seen.count <= 64,
                  let style = styles.definitions[id] else { return nil }
            if let pPr = style.rulerChild("pPr") { inherited.append(pPr) }
            identifier = style.rulerChild("basedOn")?.rulerAttribute("val")
        }
        return [styles.defaults].compactMap { $0 } + inherited.reversed() + direct
    }

    static func canEdit(_ p: XMLElement, styles: Styles) -> Bool {
        // This only gates ruler editing; the preservation layer still opens
        // unsupported structures without flattening their formatting.
        guard let layers = propertyLayers(of: p, styles: styles),
              p.rulerElements.allSatisfy({ element in
                  guard element.uri == word else { return false }
                  if ["pPr", "proofErr"].contains(element.localName ?? "") { return true }
                  return element.localName == "r" && element.rulerElements.allSatisfy({
                      $0.uri == word && ["rPr","t","tab","br","cr"].contains($0.localName ?? "")
                          && ($0.localName != "br" || !["page","column"].contains($0.rulerAttribute("type") ?? ""))
                          && ($0.localName != "rPr" || !$0.rulerElements.contains(where: {
                              ["rPrChange","rtl","cs"].contains($0.localName ?? "")
                          }))
                  })
              }) else { return false }
        let direct = p.rulerChild("pPr")
        for layer in layers {
            let children = layer.rulerElements
            guard children.allSatisfy({
                $0.uri == word && order.contains($0.localName ?? "") && !incompatible.contains($0.localName ?? "")
            }), layer.rulerChildren("ind").count <= 1 else { return false }
            if let ind = layer.rulerChild("ind") {
                guard (ind.attributes ?? []).allSatisfy({
                    $0.uri == word && ["left","right","firstLine","hanging"].contains($0.localName ?? "")
                        && Int($0.stringValue ?? "").map { (0...200_000).contains($0) } == true
                }), ind.rulerElements.isEmpty,
                      ind.rulerAttribute("firstLine") == nil || ind.rulerAttribute("hanging") == nil else { return false }
                // Do not guess Word's cross-layer firstLine/hanging override.
                if layer !== direct, ind.rulerAttribute("firstLine") != nil || ind.rulerAttribute("hanging") != nil {
                    return false
                }
            }
        }
        return true
    }

    static func effectiveIndent(of p: XMLElement, styles: Styles) -> OOXMLParagraphIndent? {
        guard let layers = propertyLayers(of: p, styles: styles) else { return nil }
        var result = OOXMLParagraphIndent(left: 0, firstLine: 0, right: 0)
        for ind in layers.compactMap({ $0.rulerChild("ind") }) {
            if let v = ind.rulerAttribute("left").flatMap(Int.init) { result.left = v }
            if let v = ind.rulerAttribute("right").flatMap(Int.init) { result.right = v }
            if let v = ind.rulerAttribute("firstLine").flatMap(Int.init) { result.firstLine = v }
            if let v = ind.rulerAttribute("hanging").flatMap(Int.init) { result.firstLine = -v }
        }
        return result
    }

    static func write(before: OOXMLParagraphIndent, after: OOXMLParagraphIndent, paragraph: XMLElement) throws {
        let properties: XMLElement
        if let existing = paragraph.rulerChild("pPr") { properties = existing }
        else {
            properties = .init(name: paragraph.rulerQualified("pPr"), uri: word)
            paragraph.insertChild(properties, at: 0)
        }
        let ind: XMLElement
        if let existing = properties.rulerChild("ind") { ind = existing }
        else {
            ind = .init(name: properties.rulerQualified("ind"), uri: word)
            let rank = order.firstIndex(of: "ind")!
            if let next = properties.rulerElements.first(where: { (order.firstIndex(of: $0.localName ?? "") ?? 0) > rank }) {
                properties.insertChild(ind, at: next.index)
            } else {
                properties.addChild(ind)
            }
        }
        if before.left != after.left { ind.setRulerAttribute("left", after.left) }
        if before.right != after.right { ind.setRulerAttribute("right", after.right) }
        if before.firstLine != after.firstLine {
            let changed = after.firstLine < 0 ? "hanging" : "firstLine"
            let removed = after.firstLine < 0 ? "firstLine" : "hanging"
            ind.attribute(forLocalName: removed, uri: word)?.detach()
            ind.setRulerAttribute(changed, abs(after.firstLine))
        }
    }
}

private extension XMLElement {
    var rulerElements: [XMLElement] { (children ?? []).compactMap { $0 as? XMLElement } }
    func rulerChildren(_ name: String) -> [XMLElement] { elements(forLocalName: name, uri: RulerIndentXML.word) }
    func rulerChild(_ name: String) -> XMLElement? { rulerChildren(name).first }
    func rulerAttribute(_ name: String) -> String? { attribute(forLocalName: name, uri: RulerIndentXML.word)?.stringValue }
    func rulerQualified(_ name: String) -> String {
        if let prefix, !prefix.isEmpty { return prefix + ":" + name }
        return name
    }
    func setRulerAttribute(_ name: String, _ value: Int) {
        if let attr = attribute(forLocalName: name, uri: RulerIndentXML.word) { attr.stringValue = String(value); return }
        // Word attributes are namespaced, including on an unprefixed element.
        if prefix == nil || prefix == "" {
            addNamespace(XMLNode.namespace(withName: "w", stringValue: RulerIndentXML.word) as! XMLNode)
        }
        addAttribute(XMLNode.attribute(withName: (prefix ?? "").isEmpty ? "w:" + name : rulerQualified(name),
                                      uri: RulerIndentXML.word, stringValue: String(value)) as! XMLNode)
    }
}
#endif
