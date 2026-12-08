import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import LawMaticOOXMLCore

/// The editable XML tree used by the template engine. Qualified names and xmlns
/// declarations are retained because attributes such as mc:Ignorable refer to prefixes.
enum TemplateXMLNode {
    case element(TemplateXMLElement)
    case text(String)
    case comment(String)
    case cdata(String)
    case processingInstruction(String, String?)

    var element: TemplateXMLElement? {
        if case .element(let element) = self { return element }
        return nil
    }

    var text: String {
        switch self {
        case .text(let value), .cdata(let value): value
        case .element(let element): element.text
        default: ""
        }
    }

    func copied() -> Self {
        guard let element else { return self }
        return .element(TemplateXMLElement(
            name: element.name,
            namespace: element.namespace,
            attributes: element.attributes,
            children: element.children.map { $0.copied() }
        ))
    }

    func appendXML(to output: inout String) {
        switch self {
        case .element(let element):
            element.appendXML(to: &output)
        case .text(let text):
            output.append(WordprocessingML.escape(text))
        case .comment(let text):
            output.append("<!--\(text)-->")
        case .cdata(let text):
            output.append("<![CDATA[\(text)]]>")
        case .processingInstruction(let target, let data):
            output.append(data.map { "<?\(target) \($0)?>" } ?? "<?\(target)?>")
        }
    }
}

final class TemplateXMLElement {
    let name: String
    let namespace: String?
    var attributes: [String: String]
    var children: [TemplateXMLNode]

    init(
        name: String,
        namespace: String?,
        attributes: [String: String],
        children: [TemplateXMLNode] = []
    ) {
        self.name = name
        self.namespace = namespace
        self.attributes = attributes
        self.children = children
    }

    var wordName: String? {
        guard namespace == WordprocessingML.namespace else {
            return namespace == WordprocessingML.strictNamespace ? localName : nil
        }
        return localName
    }

    private var localName: String {
        name.firstIndex(of: ":").map { String(name[name.index(after: $0)...]) } ?? name
    }

    var text: String { children.map(\.text).joined() }

    fileprivate func appendXML(to output: inout String) {
        output.append("<\(name)")
        for (key, value) in attributes.sorted(by: { $0.key < $1.key }) {
            output.append(" \(key)=\"\(WordprocessingML.escape(value, attribute: true))\"")
        }
        if children.isEmpty {
            output.append("/>")
        } else {
            output.append(">")
            for child in children { child.appendXML(to: &output) }
            output.append("</\(name)>")
        }
    }
}

final class TemplateXMLDocument: NSObject, XMLParserDelegate {
    private struct Frame {
        let element: TemplateXMLElement
        let namespaces: [String: String]
    }

    private enum ParseError: Error { case invalidXML }

    private var frames: [Frame] = []
    private var nodes: [TemplateXMLNode] = []
    private(set) var root: TemplateXMLElement?

    init(data: Data) throws {
        super.init()
        let parser = XMLParser(data: data)
        // With namespace processing disabled, the parser supplies both qualified
        // names and xmlns attributes. Resolve the URI without rewriting prefixes.
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = self
        guard parser.parse(), parser.parserError == nil, root != nil else {
            throw parser.parserError ?? ParseError.invalidXML
        }
    }

    func xmlString() -> String {
        var output = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
        for node in nodes { node.appendXML(to: &output) }
        return output
    }

    func parser(
        _ parser: XMLParser,
        didStartElement name: String,
        namespaceURI: String?,
        qualifiedName: String?,
        attributes: [String: String]
    ) {
        var namespaces = frames.last?.namespaces ?? [:]
        for (key, value) in attributes {
            if key == "xmlns" {
                namespaces[""] = value
            } else if key.hasPrefix("xmlns:") {
                namespaces[String(key.dropFirst(6))] = value
            }
        }
        let prefix = name.firstIndex(of: ":").map { String(name[..<$0]) } ?? ""
        let element = TemplateXMLElement(name: name, namespace: namespaces[prefix], attributes: attributes)
        if frames.isEmpty { root = element }
        append(.element(element))
        frames.append(Frame(element: element, namespaces: namespaces))
    }

    func parser(
        _ parser: XMLParser,
        didEndElement name: String,
        namespaceURI: String?,
        qualifiedName: String?
    ) {
        frames.removeLast()
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        append(.text(string))
    }

    func parser(_ parser: XMLParser, foundIgnorableWhitespace whitespace: String) {
        append(.text(whitespace))
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        append(.cdata(String(decoding: data, as: UTF8.self)))
    }

    func parser(_ parser: XMLParser, foundComment comment: String) {
        append(.comment(comment))
    }

    func parser(_ parser: XMLParser, foundProcessingInstructionWithTarget target: String, data: String?) {
        append(.processingInstruction(target, data))
    }

    // Package parts never need custom entities.
    func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
        parser.abortParsing()
    }

    func parser(
        _ parser: XMLParser,
        foundExternalEntityDeclarationWithName name: String,
        publicID: String?,
        systemID: String?
    ) {
        parser.abortParsing()
    }

    private func append(_ node: TemplateXMLNode) {
        if let frame = frames.last {
            frame.element.children.append(node)
        } else {
            nodes.append(node)
        }
    }
}
