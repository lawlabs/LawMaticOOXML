#if os(macOS)
import AppKit
import Foundation

public struct OOXMLHeaderFooterContent: @unchecked Sendable, Equatable, Identifiable {
    public enum Region: String, Sendable { case header, footer }
    public enum Variant: String, Sendable { case `default`, first, even }

    public let sectionID: Int
    public let region: Region
    public let variant: Variant
    public let sourcePartPath: String
    public let attributedString: NSAttributedString
    public let titlePageEnabled: Bool
    public let evenAndOddPagesEnabled: Bool

    public var id: String { "\(sectionID):\(region.rawValue):\(variant.rawValue)" }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sectionID == rhs.sectionID
            && lhs.region == rhs.region
            && lhs.variant == rhs.variant
            && lhs.sourcePartPath == rhs.sourcePartPath
            && lhs.titlePageEnabled == rhs.titlePageEnabled
            && lhs.evenAndOddPagesEnabled == rhs.evenAndOddPagesEnabled
            && lhs.attributedString.isEqual(to: rhs.attributedString)
    }
}

extension OOXMLPackage {
    /// Resolves section header/footer references and imports their visible text
    /// into an independent page-layer projection. The OOXML parts themselves
    /// remain untouched and therefore stay lossless on save.
    public func headerFooterCatalog() throws -> [OOXMLHeaderFooterContent] {
        guard let mainData = parts[Self.mainDocumentPath] else {
            throw OOXMLPackageError.missingMainDocument
        }
        let relationships = try Self.headerFooterRelationships(
            sourcePath: Self.mainDocumentPath,
            parts: parts
        )
        let document = try XMLDocument(data: mainData, options: [.nodePreserveAll])
        let paragraphSections = try document.nodes(
            forXPath: "//*[local-name()='body']//*[local-name()='p']/*[local-name()='pPr']/*[local-name()='sectPr']"
        ).compactMap { $0 as? XMLElement }
        let finalSection = try document.nodes(
            forXPath: "/*[local-name()='document']/*[local-name()='body']/*[local-name()='sectPr']"
        ).last as? XMLElement
        let sections = paragraphSections + (finalSection.map { [$0] } ?? [])
        let evenAndOddPagesEnabled: Bool = try parts["word/settings.xml"].map { data in
            let settings = try XMLDocument(data: data, options: [.nodePreserveAll])
            return try !settings.nodes(forXPath: "//*[local-name()='evenAndOddHeaders']").isEmpty
        } ?? false

        var inherited: [String: String] = [:]
        var result: [OOXMLHeaderFooterContent] = []
        for (sectionID, section) in sections.enumerated() {
            for child in section.children?.compactMap({ $0 as? XMLElement }) ?? [] {
                guard child.lmHFLocalName == "headerReference"
                        || child.lmHFLocalName == "footerReference",
                      let relationshipID = child.lmHFAttribute("id"),
                      let sourcePath = relationships[relationshipID] else { continue }
                let region: OOXMLHeaderFooterContent.Region = child.lmHFLocalName == "headerReference"
                    ? .header : .footer
                let variant = OOXMLHeaderFooterContent.Variant(
                    rawValue: child.lmHFAttribute("type") ?? "default"
                ) ?? .default
                inherited["\(region.rawValue):\(variant.rawValue)"] = sourcePath
            }

            for (key, sourcePath) in inherited.sorted(by: { $0.key < $1.key }) {
                let components = key.split(separator: ":")
                guard components.count == 2,
                      let region = OOXMLHeaderFooterContent.Region(rawValue: String(components[0])),
                      let variant = OOXMLHeaderFooterContent.Variant(rawValue: String(components[1])),
                      let data = parts[sourcePath] else { continue }
                result.append(OOXMLHeaderFooterContent(
                    sectionID: sectionID,
                    region: region,
                    variant: variant,
                    sourcePartPath: sourcePath,
                    attributedString: try Self.headerFooterAttributedString(data),
                    titlePageEnabled: section.lmHFChild("titlePg") != nil,
                    evenAndOddPagesEnabled: evenAndOddPagesEnabled
                ))
            }
        }
        return result
    }

    private static func headerFooterRelationships(
        sourcePath: String,
        parts: [String: Data]
    ) throws -> [String: String] {
        let source = sourcePath as NSString
        let directory = source.deletingLastPathComponent
        let filename = source.lastPathComponent
        let path = (directory as NSString).appendingPathComponent("_rels/\(filename).rels")
        guard let data = parts[path] else { return [:] }
        let document = try XMLDocument(data: data, options: [.nodePreserveAll])
        var result: [String: String] = [:]
        for node in try document.nodes(forXPath: "//*[local-name()='Relationship']") {
            guard let element = node as? XMLElement,
                  element.lmHFAttribute("TargetMode") != "External",
                  let identifier = element.lmHFAttribute("Id"),
                  let target = element.lmHFAttribute("Target") else { continue }
            result[identifier] = resolvedHeaderFooterPath(target: target, relativeTo: sourcePath)
        }
        return result
    }

    private static func resolvedHeaderFooterPath(target: String, relativeTo sourcePath: String) -> String {
        if target.hasPrefix("/") { return String(target.dropFirst()) }
        let directory = (sourcePath as NSString).deletingLastPathComponent
        return ((directory as NSString).appendingPathComponent(target) as NSString).standardizingPath
    }

    private static func headerFooterAttributedString(_ data: Data) throws -> NSAttributedString {
        let document = try XMLDocument(data: data, options: [.nodePreserveAll])
        let paragraphs = try document.nodes(forXPath: "//*[local-name()='p']")
            .compactMap { $0 as? XMLElement }
        let result = NSMutableAttributedString()
        for (paragraphIndex, paragraph) in paragraphs.enumerated() {
            let paragraphStyle = NSMutableParagraphStyle()
            switch paragraph.lmHFChild("pPr")?.lmHFChild("jc")?.lmHFAttribute("val") {
            case "center": paragraphStyle.alignment = .center
            case "right", "end": paragraphStyle.alignment = .right
            case "both", "distribute": paragraphStyle.alignment = .justified
            default: paragraphStyle.alignment = .left
            }
            let nodes = try paragraph.nodes(
                forXPath: ".//*[local-name()='t' or local-name()='tab' or local-name()='br' or local-name()='cr']"
            )
            let paragraphResult = NSMutableAttributedString()
            for node in nodes {
                guard let element = node as? XMLElement,
                      element.lmHFFirstAncestor("pPr") == nil,
                      element.lmHFFirstAncestor("drawing") == nil else { continue }
                let text: String
                switch element.lmHFLocalName {
                case "tab": text = "\t"
                case "br", "cr": text = "\n"
                default: text = element.stringValue ?? ""
                }
                let run = element.lmHFFirstAncestor("r")
                let properties = run?.lmHFChild("rPr")
                let size = Double(properties?.lmHFChild("sz")?.lmHFAttribute("val") ?? "")
                    .map { $0 / 2 } ?? 12
                var traits: NSFontTraitMask = []
                if properties?.lmHFChild("b") != nil { traits.insert(.boldFontMask) }
                if properties?.lmHFChild("i") != nil { traits.insert(.italicFontMask) }
                let family = properties?.lmHFChild("rFonts")?.lmHFAttribute("ascii")
                    ?? properties?.lmHFChild("rFonts")?.lmHFAttribute("hAnsi")
                    ?? "Times New Roman"
                let base = NSFont(name: family, size: size) ?? NSFont.systemFont(ofSize: size)
                let font = NSFontManager.shared.convert(base, toHaveTrait: traits)
                paragraphResult.append(NSAttributedString(string: text, attributes: [
                    .font: font,
                    .paragraphStyle: paragraphStyle,
                    .foregroundColor: NSColor.textColor
                ]))
            }
            if paragraphResult.length == 0 {
                paragraphResult.append(NSAttributedString(string: "", attributes: [
                    .font: NSFont.systemFont(ofSize: 12),
                    .paragraphStyle: paragraphStyle
                ]))
            }
            result.append(paragraphResult)
            if paragraphIndex < paragraphs.count - 1 {
                result.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: paragraphStyle]))
            }
        }
        return result
    }
}

private extension XMLNode {
    var lmHFLocalName: String? { localName ?? name?.split(separator: ":").last.map(String.init) }

    func lmHFFirstAncestor(_ localName: String) -> XMLElement? {
        var candidate = parent
        while let node = candidate {
            if node.lmHFLocalName == localName { return node as? XMLElement }
            candidate = node.parent
        }
        return nil
    }
}

private extension XMLElement {
    func lmHFChild(_ localName: String) -> XMLElement? {
        children?.compactMap { $0 as? XMLElement }.first { $0.lmHFLocalName == localName }
    }

    func lmHFAttribute(_ localName: String) -> String? {
        attributes?.first { $0.lmHFLocalName == localName }?.stringValue
    }
}
#endif
