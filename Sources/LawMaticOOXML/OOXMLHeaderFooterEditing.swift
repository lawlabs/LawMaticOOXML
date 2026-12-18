#if os(macOS)
import AppKit
import Foundation
import LawMaticOOXMLCore

public enum OOXMLSimpleHeaderFooterError: LocalizedError, Equatable {
    case requiresSingleSection
    case complexOrShared
    case inactiveFirstPage
    case invalidText
    case doesNotFit

    public var errorDescription: String? {
        switch self {
        case .requiresSingleSection:
            "Редактирование колонтитулов пока доступно в DOCX с одним разделом и одной колонкой."
        case .complexOrShared:
            "Этот колонтитул связан с другой страницей или содержит сложную разметку. Он оставлен без изменений."
        case .inactiveFirstPage:
            "Сначала включите «Особая первая страница» в настройках колонтитулов."
        case .invalidText:
            "Введите обычный текст без управляющих символов."
        case .doesNotFit:
            "Колонтитулы не помещаются на листе вместе с основным текстом. Сократите колонтитул."
        }
    }
}

extension OOXMLPackage {
    public func simpleHeaderFooterText(
        for region: OOXMLHeaderFooterContent.Region,
        variant: OOXMLHeaderFooterContent.Variant = .default
    ) throws -> String {
        let target = try SimpleStoryTarget(package: self, region: region, variant: variant)
        guard let story = target.story else { return "" }
        return try PlainStory(data: story.data, region: region, namespace: target.word).text
    }

    /// A page-band gesture must resolve the actual slot, including a
    /// genuinely blank first-page story, never a fallback to ordinary.
    public func headerFooterVariant(onPhysicalPage pageIndex: Int) throws -> OOXMLHeaderFooterContent.Variant? {
        guard pageIndex >= 0 else { return nil }
        let source = try SimpleStoryTarget.Main(package: self)
        if pageIndex == 0, try source.firstPageSetting().enabled { return .first }
        let start = source.section.flatMap(Self.headerFooterPageStart) ?? 1
        let isEven = start.isMultiple(of: 2) == pageIndex.isMultiple(of: 2)
        if isEven, try headerFooterEvenAndOddEnabled(requireUnambiguous: true) { return .even }
        return .default
    }

    public func isDefaultHeaderFooterPage(_ pageIndex: Int) throws -> Bool {
        try headerFooterVariant(onPhysicalPage: pageIndex) == .default
    }

    public func differentFirstPageEnabled() throws -> Bool {
        try SimpleStoryTarget.Main(package: self).firstPageSetting().enabled
    }

    /// The switch owns only w:titlePg. Even/ordinary references, latent
    /// first-page relationships, the PAGE fields and their caches remain.
    public func settingDifferentFirstPage(_ enabled: Bool) throws -> Data {
        let source = try SimpleStoryTarget.Main(package: self)
        let current = try source.firstPageSetting()
        guard current.enabled != enabled else { return originalData }
        let section = try source.section ?? XMLElement(xmlString: "<w:sectPr xmlns:w=\"\(source.word)\"/>")
        if section.parent == nil { source.body.addChild(section) }
        let title = try XMLElement(xmlString: "<w:titlePg xmlns:w=\"\(source.word)\" w:val=\"\(enabled ? 1 : 0)\"/>")
        if let existing = current.node {
            section.replaceChild(at: existing.index, with: title)
        } else {
            // CT_SectPr has titlePg after noEndnote and immediately before
            // the text-direction/grid/printer settings tail.
            let afterTitle: Set<String> = ["textDirection", "bidi", "rtlGutter", "docGrid",
                                           "printerSettings", "sectPrChange"]
            let allowedEarlier: Set<String> = ["headerReference", "footerReference", "footnotePr", "endnotePr",
                "type", "pgSz", "pgMar", "paperSrc", "pgBorders", "lnNumType", "pgNumType",
                "cols", "formProt", "vAlign", "noEndnote"]
            let children = (section.children ?? []).compactMap { $0 as? XMLElement }
            guard children.allSatisfy({ child in
                child.uri == source.word && (allowedEarlier.contains(child.localName ?? "")
                                             || afterTitle.contains(child.localName ?? ""))
            }) else { throw OOXMLSimpleHeaderFooterError.complexOrShared }
            let index = children.first(where: { afterTitle.contains($0.localName ?? "") })?.index ?? section.childCount
            section.insertChild(title, at: index)
        }
        let updated = try source.serializedPreservingBody(of: self)
        return try dataByUpdatingParts(updating: [Self.mainDocumentPath: updated])
    }

    public func settingSimpleHeaderFooterText(
        _ text: String, for region: OOXMLHeaderFooterContent.Region,
        variant: OOXMLHeaderFooterContent.Variant = .default
    ) throws -> Data {
        guard text.utf16.count <= 65_536,
              text.unicodeScalars.allSatisfy({ scalar in
                  switch scalar.value {
                  case 0x0A: return true
                  case 0x20...0xD7FF, 0xE000...0xFFFD, 0x10000...0x10FFFF:
                      return scalar.value != 0xFFFC && !CharacterSet.newlines.contains(scalar)
                          && !(0x7f...0x9f).contains(scalar.value)
                  default: return false
                  }
              }) else { throw OOXMLSimpleHeaderFooterError.invalidText }

        let target = try SimpleStoryTarget(package: self, region: region, variant: variant)
        if let source = target.story {
            let story = try PlainStory(data: source.data, region: region, namespace: target.word)
            if story.text.utf16.elementsEqual(text.utf16) { return originalData }
            let updated = try story.replacingText(with: text)
            return try dataByUpdatingParts(updating: [source.path: updated])
        }
        guard !text.isEmpty else { return originalData }
        return try dataByUpdatingParts(updating: target.creatingStory(text))
    }
}

public enum OOXMLPageNumberEditError: LocalizedError, Equatable {
    case unsupportedNumbering
    case unsupportedFooter

    public var errorDescription: String? {
        switch self {
        case .unsupportedNumbering:
            "Номер страницы можно добавить в документ с обычной арабской нумерацией."
        case .unsupportedFooter:
            "Этот нижний колонтитул содержит поля или сложную разметку. Он оставлен без изменений."
        }
    }
}

extension OOXMLPackage {
    /// Insert or remove only the canonical standalone PAGE paragraph. A
    /// preceding simple footer paragraph remains verbatim in the story.
    public func settingStandardPageNumber(_ enabled: Bool) throws -> Data {
        let target = try SimpleStoryTarget(package: self, region: .footer)
        if let section = target.main.section, !Self.supportsPlainArabicPageNumber(section) {
            throw OOXMLPageNumberEditError.unsupportedNumbering
        }

        let start = target.main.section.flatMap(Self.headerFooterPageStart) ?? 1
        let first = target.main.section.map { Self.headerFooterOnOff($0, child: "titlePg") } ?? false
        let even = try headerFooterEvenAndOddEnabled(requireUnambiguous: true)
        guard let offset = (0...2).first(where: {
            !($0 == 0 && first) && (!even || start.isMultiple(of: 2) != $0.isMultiple(of: 2))
        }) else { throw OOXMLPageNumberEditError.unsupportedNumbering }
        let cached = start.addingReportingOverflow(offset)
        guard !cached.overflow else { throw OOXMLPageNumberEditError.unsupportedNumbering }

        guard let source = target.story else {
            guard enabled else { return originalData }
            let paragraph = PageNumberFooter.paragraphXML(namespace: target.word, cache: cached.partialValue)
            let data = Data("<w:ftr xmlns:w=\"\(target.word)\">\(paragraph)</w:ftr>".utf8)
            return try dataByUpdatingParts(updating: target.creatingStory(data: data))
        }
        let editor = try PageNumberFooter(data: source.data, word: target.word)
        if editor.hasNumber == enabled { return originalData }
        let data = try editor.settingNumber(enabled, cache: cached.partialValue)
        return try dataByUpdatingParts(updating: [source.path: data])
    }
}

private struct SimpleStoryTarget {
    static let relationshipPath = "word/_rels/document.xml.rels"
    static let manifestPath = "[Content_Types].xml"
    static let xmlNamespace = "http://www.w3.org/XML/1998/namespace"
    static let packageRelationships = "http://schemas.openxmlformats.org/package/2006/relationships"
    static let contentTypes = "http://schemas.openxmlformats.org/package/2006/content-types"
    static let transitionalRelationships = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    static let strictRelationships = "http://purl.oclc.org/ooxml/officeDocument/relationships"

    struct Main {
        let document: XMLDocument
        let body: XMLElement
        let word: String
        let section: XMLElement?

        init(package: OOXMLPackage) throws {
            guard let data = package.parts[OOXMLPackage.mainDocumentPath] else {
                throw OOXMLPackageError.missingMainDocument
            }
            document = try SimpleStoryTarget.xml(data)
            guard let root = document.rootElement(), root.localName == "document",
                  let namespace = root.uri,
                  [WordprocessingML.namespace, WordprocessingML.strictNamespace].contains(namespace),
                  let body = root.elements(forLocalName: "body", uri: namespace).only else {
                throw OOXMLSimpleHeaderFooterError.complexOrShared
            }
            self.body = body
            word = namespace
            let sections = try document.nodes(forXPath: "//*[local-name()='sectPr']")
                .compactMap { $0 as? XMLElement }.filter { $0.uri == namespace }
            let columns = sections.first?.elements(forLocalName: "cols", uri: namespace).first
            guard sections.count <= 1, sections.first.map({ $0.parent === body }) != false,
                  columns.flatMap({ OOXMLPackage.headerFooterWordAttribute($0, "num") })
                    .map({ $0 == "1" }) != false,
                  columns?.elements(forLocalName: "col", uri: namespace).count ?? 0 <= 1 else {
                throw OOXMLSimpleHeaderFooterError.requiresSingleSection
            }
            section = sections.first
        }

        func firstPageSetting() throws -> (enabled: Bool, node: XMLElement?) {
            let nodes = (section?.children ?? []).compactMap { $0 as? XMLElement }
                .filter { $0.localName == "titlePg" }
            guard nodes.count <= 1 else { throw OOXMLSimpleHeaderFooterError.complexOrShared }
            guard let node = nodes.first else { return (false, nil) }
            guard node.uri == word,
                  (node.children ?? []).allSatisfy({ $0.kind == .text
                      && ($0.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
                  (node.attributes ?? []).allSatisfy({ $0.uri == word && $0.localName == "val" }) else {
                throw OOXMLSimpleHeaderFooterError.complexOrShared
            }
            switch OOXMLPackage.headerFooterWordAttribute(node, "val") {
            case nil, "true", "1", "on": return (true, node)
            case "false", "0", "off": return (false, node)
            default: throw OOXMLSimpleHeaderFooterError.complexOrShared
            }
        }

        func serializedPreservingBody(of package: OOXMLPackage) throws -> Data {
            guard let oldMain = package.parts[OOXMLPackage.mainDocumentPath] else {
                throw OOXMLPackageError.missingMainDocument
            }
            try OOXMLDocumentXML.materializeLiteralSpaceNodes(in: document)
            let data = document.xmlData(options: [.nodePreserveAll])
            let oldBody = try OOXMLDocumentXML(data: oldMain).paragraphTexts
            let newBody = try OOXMLDocumentXML(data: data).paragraphTexts
            guard oldBody.count == newBody.count, zip(oldBody, newBody).allSatisfy({ $0.0.utf16.elementsEqual($0.1.utf16) }) else {
                throw OOXMLSimpleHeaderFooterError.complexOrShared
            }
            return data
        }
    }

    struct Source { let path: String; let data: Data }

    let main: Main
    let package: OOXMLPackage
    let region: OOXMLHeaderFooterContent.Region
    let variant: OOXMLHeaderFooterContent.Variant
    let office: String
    let story: Source?
    var word: String { main.word }

    init(package: OOXMLPackage, region: OOXMLHeaderFooterContent.Region,
         variant: OOXMLHeaderFooterContent.Variant = .default) throws {
        self.package = package
        self.region = region
        self.variant = variant
        let main = try Main(package: package)
        guard variant != .even else { throw OOXMLSimpleHeaderFooterError.complexOrShared }
        if variant == .first, try !main.firstPageSetting().enabled {
            throw OOXMLSimpleHeaderFooterError.inactiveFirstPage
        }
        self.main = main
        let office = main.word == WordprocessingML.strictNamespace ? Self.strictRelationships : Self.transitionalRelationships
        self.office = office
        let references = (main.section?.children ?? []).compactMap { $0 as? XMLElement }.filter {
            $0.uri == main.word && ($0.localName == "headerReference" || $0.localName == "footerReference")
        }
        let candidates = references.filter {
            $0.localName == region.rawValue + "Reference"
                && (OOXMLPackage.headerFooterWordAttribute($0, "type") ?? "default") == variant.rawValue
        }
        guard candidates.count <= 1 else { throw OOXMLSimpleHeaderFooterError.complexOrShared }
        guard let reference = candidates.first else { story = nil; return }

        guard let id = reference.attributes?.first(where: { $0.localName == "id" && $0.uri == office })?.stringValue,
              let data = package.parts[Self.relationshipPath],
              let root = try Self.xml(data).rootElement(),
              root.uri == Self.packageRelationships, root.localName == "Relationships",
              let relation = root.elements(forLocalName: "Relationship", uri: Self.packageRelationships)
                    .filter({ $0.attribute(forName: "Id")?.stringValue == id }).only,
              relation.attribute(forName: "Type")?.stringValue == office + "/" + region.rawValue,
              let target = Self.targetPath(relation, from: Self.relationshipPath),
              Self.partKey(target).hasPrefix("word/"), Self.partKey(target).hasSuffix(".xml"),
              let path = package.parts.keys.filter({ Self.partKey($0) == Self.partKey(target) }).only,
              let sourceData = package.parts[path],
              !package.parts.keys.contains(where: { Self.partKey($0) == Self.partKey(Self.relationshipFile(for: path)) }) else {
            throw OOXMLSimpleHeaderFooterError.complexOrShared
        }
        // Both repeated r:id and separate relationships to the same part count.
        guard references.filter({
            $0.attributes?.first(where: { $0.localName == "id" && $0.uri == office })?.stringValue == id
        }).count == 1, try Self.allRelationshipTargets(in: package).filter({ Self.partKey($0) == Self.partKey(path) }).count == 1 else {
            throw OOXMLSimpleHeaderFooterError.complexOrShared
        }
        story = Source(path: path, data: sourceData)
    }

    static func xml(_ data: Data) throws -> XMLDocument {
        let document = try XMLDocument(data: data, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
        guard document.dtd == nil else { throw OOXMLSimpleHeaderFooterError.complexOrShared }
        return document
    }

    static func partKey(_ path: String) -> String {
        // OPC-equivalent names are ASCII case insensitive; preserve the
        // actual archive spelling, only fold when testing equivalence.
        String(decoding: path.utf8.map { (65...90).contains($0) ? $0 + 32 : $0 }, as: UTF8.self)
    }

    static func relationshipFile(for owner: String) -> String {
        let ns = owner as NSString
        return (ns.deletingLastPathComponent as NSString).appendingPathComponent("_rels/" + ns.lastPathComponent + ".rels")
    }

    static func targetPath(_ relation: XMLElement, from path: String) -> String? {
        if let mode = relation.attribute(forName: "TargetMode")?.stringValue, mode != "Internal" { return nil }
        guard let raw = relation.attribute(forName: "Target")?.stringValue?.removingPercentEncoding,
              !raw.isEmpty, !raw.contains(":"), !raw.contains("#"), !raw.contains("?"), !raw.contains("\\") else { return nil }
        let sourceDirectory = ((path as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
        let local = raw.hasPrefix("/") ? raw : "/" + (sourceDirectory.isEmpty ? "" : sourceDirectory + "/") + raw
        // Standardize only a package path. Never resolve a file or a URL.
        return String((local as NSString).standardizingPath.dropFirst())
    }

    static func allRelationshipTargets(in package: OOXMLPackage) throws -> [String] {
        var result: [String] = []
        for (path, data) in package.parts where partKey(path).hasSuffix(".rels") {
            guard let root = try xml(data).rootElement(),
                  root.uri == packageRelationships, root.localName == "Relationships" else {
                throw OOXMLSimpleHeaderFooterError.complexOrShared
            }
            result += root.elements(forLocalName: "Relationship", uri: packageRelationships)
                .compactMap { targetPath($0, from: path) }
        }
        return result
    }
}

private extension SimpleStoryTarget {
    func creatingStory(_ text: String) throws -> [String: Data] {
        let storyName = region == .header ? "hdr" : "ftr"
        // Give a newly authored story explicit, ordinary line and font
        // geometry independent of the body document's default style.
        let paragraph = """
        <w:p><w:pPr><w:spacing w:before="0" w:after="0" w:line="280" w:lineRule="exact"/></w:pPr>
        <w:r><w:rPr><w:rFonts w:ascii="Times New Roman" w:hAnsi="Times New Roman"/><w:sz w:val="24"/></w:rPr></w:r></w:p>
        """
        let empty = Data("<w:\(storyName) xmlns:w=\"\(word)\">\(paragraph)</w:\(storyName)>".utf8)
        let story = try PlainStory(data: empty, region: region, namespace: word)
        return try creatingStory(data: story.replacingText(with: text))
    }

    func creatingStory(data: Data) throws -> [String: Data] {
        let relationships: XMLDocument
        if let source = package.parts[Self.relationshipPath] {
            relationships = try Self.xml(source)
        } else {
            relationships = try XMLDocument(xmlString: "<Relationships xmlns=\"\(Self.packageRelationships)\"/>")
        }
        guard let rels = relationships.rootElement(), rels.localName == "Relationships",
              rels.uri == Self.packageRelationships,
              let sourceTypes = package.parts[Self.manifestPath] else {
            throw OOXMLSimpleHeaderFooterError.complexOrShared
        }
        let manifest = try Self.xml(sourceTypes)
        guard let types = manifest.rootElement(), types.localName == "Types", types.uri == Self.contentTypes else {
            throw OOXMLSimpleHeaderFooterError.complexOrShared
        }

        let allMainElements = try main.document.nodes(forXPath: "//*").compactMap { $0 as? XMLElement }
        let referencedIDs = allMainElements.flatMap { $0.attributes ?? [] }
            .filter { $0.uri == office }.compactMap(\.stringValue)
        let ids = Set(rels.elements(forLocalName: "Relationship", uri: Self.packageRelationships)
            .compactMap { $0.attribute(forName: "Id")?.stringValue } + referencedIDs)
        guard let suffix = (1...9999).first(where: { !ids.contains("rId\($0)") }) else {
            throw OOXMLSimpleHeaderFooterError.complexOrShared
        }
        let id = "rId\(suffix)"
        let reserved = Set(try Self.allRelationshipTargets(in: package).map(Self.partKey))
        let existing = Set(package.parts.keys.map(Self.partKey))
        let overrides = Set(types.elements(forLocalName: "Override", uri: Self.contentTypes)
            .compactMap { $0.attribute(forName: "PartName")?.stringValue?.removingPercentEncoding }.map(Self.partKey))
        guard let slot = (1...9999).first(where: { index in
            let name = "word/\(region.rawValue)\(index).xml"
            return !existing.contains(name) && !existing.contains(Self.relationshipFile(for: name))
                && !reserved.contains(name) && !overrides.contains("/" + name)
        }) else { throw OOXMLSimpleHeaderFooterError.complexOrShared }
        let leaf = "\(region.rawValue)\(slot).xml"
        let path = "word/" + leaf

        let rel = try XMLElement(xmlString: "<Relationship xmlns=\"\(Self.packageRelationships)\" Id=\"\(id)\" Type=\"\(office)/\(region.rawValue)\" Target=\"\(leaf)\"/>")
        rels.addChild(rel)
        let tipo = "application/vnd.openxmlformats-officedocument.wordprocessingml.\(region.rawValue)+xml"
        let partType = try XMLElement(xmlString: "<Override xmlns=\"\(Self.contentTypes)\" PartName=\"/\(path)\" ContentType=\"\(tipo)\"/>")
        types.addChild(partType)

        let section = try main.section ?? XMLElement(xmlString: "<w:sectPr xmlns:w=\"\(word)\"/>")
        if section.parent == nil { main.body.addChild(section) }
        let reference = try XMLElement(xmlString: "<w:\(region.rawValue)Reference xmlns:w=\"\(word)\" xmlns:r=\"\(office)\" w:type=\"\(variant.rawValue)\" r:id=\"\(id)\"/>")
        // Header/footer references are the first group in CT_SectPr.
        section.insertChild(reference, at: 0)

        let updatedMain = try main.serializedPreservingBody(of: package)

        return [
            path: data,
            OOXMLPackage.mainDocumentPath: updatedMain,
            Self.relationshipPath: relationships.xmlData(options: [.nodePreserveAll]),
            Self.manifestPath: manifest.xmlData(options: [.nodePreserveAll])
        ]
    }
}

/// Plain editable paragraphs only. Existing nodes and their properties
/// are retained; inserted paragraphs inherit the preceding paragraph's
/// paragraph/run properties (the following one when inserted at the start).
private struct PlainStory {
    let document: XMLDocument
    let root: XMLElement
    let paragraphs: [SimpleStory]
    let region: OOXMLHeaderFooterContent.Region
    let namespace: String

    var text: String { paragraphs.map(\.text).joined(separator: "\n") }

    init(data: Data, region: OOXMLHeaderFooterContent.Region, namespace: String) throws {
        self.region = region
        self.namespace = namespace
        let parsed = try SimpleStoryTarget.xml(data)
        document = parsed
        let expected = region == .header ? "hdr" : "ftr"
        guard let root = parsed.rootElement(), root.localName == expected, root.uri == namespace else {
            throw OOXMLSimpleHeaderFooterError.complexOrShared
        }
        self.root = root
        let nodes = try SimpleStory.children(root, names: ["p"], namespace: namespace)
        guard !nodes.isEmpty else { throw OOXMLSimpleHeaderFooterError.complexOrShared }
        paragraphs = try nodes.map {
            try SimpleStory(document: parsed, paragraph: $0, region: region, namespace: namespace)
        }
    }

    func replacingText(with text: String) throws -> Data {
        let lines = text.components(separatedBy: "\n")
        // A physical-page editor never needs thousands of authored lines.
        // Bound the diff cost even for a large plain-text paste.
        guard lines.count <= 2_048, paragraphs.count <= 2_048 else {
            throw OOXMLSimpleHeaderFooterError.doesNotFit
        }
        let old = paragraphs.map(\.text)
        func same(_ a: String, _ b: String) -> Bool { a.utf16.elementsEqual(b.utf16) }

        // Match unchanged paragraphs throughout the story, not just at the
        // ends: a paste may both insert in the middle and add a final line.
        // Data compares encoded scalars literally, without String's canonical
        // equivalence. Pair remaining paragraphs only inside changed spans.
        let difference = lines.map { Data($0.utf8) }.difference(from: old.map { Data($0.utf8) })
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        let oldMatches = old.indices.filter { !removed.contains($0) } + [old.count]
        let newMatches = lines.indices.filter { !inserted.contains($0) } + [lines.count]
        var mapping = [Int?](repeating: nil, count: lines.count)
        var oldStart = 0, newStart = 0
        for (oldMatch, newMatch) in zip(oldMatches, newMatches) {
            for offset in 0..<min(oldMatch - oldStart, newMatch - newStart) {
                mapping[newStart + offset] = oldStart + offset
            }
            if newMatch < lines.count { mapping[newMatch] = oldMatch }
            oldStart = oldMatch + 1
            newStart = newMatch + 1
        }

        let oldOccurrences = Dictionary(grouping: old.indices) { Data(old[$0].utf8) }
        let newOccurrences = Dictionary(grouping: lines.indices) { Data(lines[$0].utf8) }
        for (text, indices) in oldOccurrences where indices.count > 1 {
            let signatures = Set(indices.map { paragraphs[$0].formattingSignature })
            guard signatures.count > 1 else { continue }
            // Two identical lines with different formatting are inherently
            // ambiguous after a plain-text deletion/reorder. Never guess
            // which formatting to remove or move.
            let matches = newOccurrences[text] ?? []
            guard matches.count == indices.count,
                  zip(matches, indices).allSatisfy({ mapping[$0.0] == $0.1 }) else {
                throw OOXMLSimpleHeaderFooterError.complexOrShared
            }
        }

        let retained = Set(mapping.compactMap { $0 })
        let first = mapping.compactMap { $0 }.first ?? 0
        for index in old.indices where !retained.contains(index) { paragraphs[index].paragraph.detach() }
        var previous: SimpleStory?
        for (index, line) in lines.enumerated() {
            if let original = mapping[index] {
                let paragraph = paragraphs[original]
                if same(old[original], line) { paragraph.materializeLiteralText(line) }
                else { try paragraph.replaceText(with: line) }
                previous = paragraph
                continue
            }
            let template = previous ?? paragraphs[first]
            let paragraph = try XMLElement(xmlString: "<w:p xmlns:w=\"\(namespace)\"/>")
            if let pPr = template.paragraph.elements(forLocalName: "pPr", uri: namespace).first,
               let copy = pPr.copy() as? XMLElement { paragraph.addChild(copy) }
            if let rPr = template.run?.elements(forLocalName: "rPr", uri: namespace).first,
               let copy = rPr.copy() as? XMLElement {
                let run = try XMLElement(xmlString: "<w:r xmlns:w=\"\(namespace)\"/>")
                run.addChild(copy)
                paragraph.addChild(run)
            }
            let position = previous.map { $0.paragraph.index + 1 }
                ?? (template.paragraph.parent === root ? template.paragraph.index : root.childCount)
            root.insertChild(paragraph, at: position)
            let added = try SimpleStory(document: document, paragraph: paragraph, region: region, namespace: namespace)
            if !line.isEmpty { try added.replaceText(with: line) }
            previous = added
        }
        let bytes = document.xmlData(options: [.nodePreserveAll])
        guard try PlainStory(data: bytes, region: region, namespace: namespace).text.utf16.elementsEqual(text.utf16)
        else { throw OOXMLSimpleHeaderFooterError.complexOrShared }
        return bytes
    }
}

private struct SimpleStory {
    let document: XMLDocument
    let paragraph: XMLElement
    let run: XMLElement?
    let leaf: XMLElement?
    let namespace: String
    let region: OOXMLHeaderFooterContent.Region

    var formattingSignature: [String] {
        let pPr = paragraph.elements(forLocalName: "pPr", uri: namespace).first
        let rPr = run?.elements(forLocalName: "rPr", uri: namespace).first
        return [pPr?.xmlString ?? "", rPr?.xmlString ?? ""]
    }

    var text: String { leaf.map(OOXMLDocumentXML.literalWordText(in:)) ?? "" }

    init(document: XMLDocument, paragraph: XMLElement,
         region: OOXMLHeaderFooterContent.Region, namespace: String) throws {
        self.document = document
        self.paragraph = paragraph
        self.region = region
        self.namespace = namespace
        let pChildren = try Self.children(paragraph, names: ["pPr", "r"], namespace: namespace)
        let properties = pChildren.filter { $0.localName == "pPr" }
        let runs = pChildren.filter { $0.localName == "r" }
        guard properties.count <= 1, runs.count <= 1 else { throw OOXMLSimpleHeaderFooterError.complexOrShared }
        if let props = properties.first {
            let options = try Self.children(props, names: ["jc", "tabs", "spacing", "widowControl"], namespace: namespace)
            let widow = options.filter { $0.localName == "widowControl" }
            guard widow.count <= 1, widow.allSatisfy({ node in
                node.childCount == 0 && (node.attributes ?? []).allSatisfy {
                    $0.uri == namespace && $0.localName == "val"
                        && ["0", "1", "false", "true", "off", "on"].contains($0.stringValue ?? "")
                }
            }) else { throw OOXMLSimpleHeaderFooterError.complexOrShared }
            if let spacing = options.first(where: { $0.localName == "spacing" }) {
                let allowed = Set(["before", "after", "line", "lineRule"])
                guard (spacing.children ?? []).isEmpty,
                      options.filter({ $0.localName == "spacing" }).count == 1,
                      (spacing.attributes ?? []).allSatisfy({ attribute in
                          guard attribute.uri == namespace, let name = attribute.localName,
                                allowed.contains(name), let value = attribute.stringValue else { return false }
                          if name == "lineRule" { return ["auto", "exact", "atLeast"].contains(value) }
                          guard let count = Int(value), count < 144_000 else { return false }
                          return name == "line" ? count > 0 : count >= 0
                      }) else { throw OOXMLSimpleHeaderFooterError.complexOrShared }
            }
        }
        self.run = runs.first
        if let run = runs.first {
            let children = try Self.children(run, names: ["rPr", "t"], namespace: namespace)
            let formatting = children.filter { $0.localName == "rPr" }
            let texts = children.filter { $0.localName == "t" }
            guard formatting.count <= 1, texts.count <= 1 else { throw OOXMLSimpleHeaderFooterError.complexOrShared }
            if let props = formatting.first {
                let supported = try Self.children(props, names: ["rFonts", "b", "bCs", "i", "iCs", "u", "strike",
                    "color", "sz", "szCs", "lang", "noProof"],
                    namespace: namespace)
                guard supported.allSatisfy({ $0.childCount == 0 }) else {
                    throw OOXMLSimpleHeaderFooterError.complexOrShared
                }
            }
            if let value = texts.first {
                guard (value.children ?? []).allSatisfy({ $0.kind == .text }),
                      (value.attributes ?? []).allSatisfy({
                          $0.localName == "space" && ($0.uri == SimpleStoryTarget.xmlNamespace || $0.name == "xml:space")
                      }) else { throw OOXMLSimpleHeaderFooterError.complexOrShared }
            }
            if let value = texts.first,
               OOXMLDocumentXML.literalWordText(in: value).unicodeScalars.contains(where: {
                   CharacterSet.newlines.contains($0) || $0.value < 0x20 || (0x7f...0x9f).contains($0.value) || $0 == "\u{FFFC}"
               }) { throw OOXMLSimpleHeaderFooterError.complexOrShared }
            leaf = texts.first
        } else {
            leaf = nil
        }
    }

    fileprivate static func children(_ parent: XMLElement, names: Set<String>, namespace: String) throws -> [XMLElement] {
        var result: [XMLElement] = []
        for child in parent.children ?? [] {
            if child.kind == .text, child.stringValue?.allSatisfy(\.isWhitespace) == true { continue }
            guard let element = child as? XMLElement, element.uri == namespace,
                  let name = element.localName, names.contains(name) else {
                throw OOXMLSimpleHeaderFooterError.complexOrShared
            }
            result.append(element)
        }
        return result
    }

    func materializeLiteralText(_ text: String) {
        guard !text.isEmpty, let leaf, leaf.childCount == 0, let name = leaf.name, let run,
              let index = run.children?.firstIndex(where: { $0 === leaf }) else { return }
        let explicit = XMLElement(name: name, stringValue: text)
        explicit.namespaces = leaf.namespaces?.compactMap { $0.copy() as? XMLNode }
        explicit.attributes = leaf.attributes?.compactMap { $0.copy() as? XMLNode }
        run.replaceChild(at: index, with: explicit)
    }

    func replaceText(with text: String) throws {
        // Use an explicit new leaf. Foundation may retain latent whitespace
        // inside a parsed xml:space node when assigning its stringValue.
        let replacement = XMLElement(name: "w:t", stringValue: text)
        if let word = XMLNode.namespace(withName: "w", stringValue: namespace) as? XMLNode {
            replacement.addNamespace(word)
        }
        if let preserve = XMLNode.attribute(withName: "xml:space", stringValue: "preserve") as? XMLNode {
            replacement.addAttribute(preserve)
        }
        if let leaf, let run, let index = run.children?.firstIndex(where: { $0 === leaf }) {
            run.replaceChild(at: index, with: replacement)
        } else if let run {
            run.addChild(replacement)
        } else {
            let newRun = try XMLElement(xmlString: "<w:r xmlns:w=\"\(namespace)\"/>")
            newRun.addChild(replacement)
            paragraph.addChild(newRun)
        }
    }
}

private struct PageNumberFooter {
    let document: XMLDocument
    let root: XMLElement
    let word: String
    let number: XMLElement?
    let plainStory: SimpleStory?
    var hasNumber: Bool { number != nil }

    init(data: Data, word: String) throws {
        self.word = word
        document = try SimpleStoryTarget.xml(data)
        guard let root = document.rootElement(), root.uri == word, root.localName == "ftr",
              let paragraphs = Self.onlyElements(root, word: word, names: ["p"]),
              (1...2).contains(paragraphs.count), let last = paragraphs.last else {
            throw OOXMLPageNumberEditError.unsupportedFooter
        }
        self.root = root
        number = Self.isCanonicalNumber(last, word: word) ? last : nil
        let preceding = number == nil ? paragraphs : Array(paragraphs.dropLast())
        guard preceding.count <= 1 else { throw OOXMLPageNumberEditError.unsupportedFooter }
        if let paragraph = preceding.first {
            do { plainStory = try SimpleStory(document: document, paragraph: paragraph, region: .footer, namespace: word) }
            catch { throw OOXMLPageNumberEditError.unsupportedFooter }
        } else {
            plainStory = nil
        }
    }

    static func paragraphXML(namespace: String, cache: Int) -> String {
        // PAGE is intrinsically recalculated on pagination. Setting dirty on
        // new fields can trigger Word's update-external-links prompt.
        "<w:p xmlns:w=\"\(namespace)\"><w:pPr><w:jc w:val=\"right\"/></w:pPr>"
        + "<w:fldSimple w:instr=\"PAGE\"><w:r><w:t>\(cache)</w:t></w:r></w:fldSimple></w:p>"
    }

    func settingNumber(_ enabled: Bool, cache: Int) throws -> Data {
        // Foundation can retain whitespace-only xml:space content as an
        // unmaterialized text leaf. Snapshot from the original parsed tree
        // and materialize it before either addition or removal.
        let originalText = plainStory?.text ?? ""
        if let leaf = plainStory?.leaf, leaf.childCount == 0, !originalText.isEmpty,
           let run = plainStory?.run, let index = run.children?.firstIndex(where: { $0 === leaf }),
           let name = leaf.name {
            let replacement = XMLElement(name: name, stringValue: originalText)
            replacement.namespaces = leaf.namespaces?.compactMap { $0.copy() as? XMLNode }
            replacement.attributes = leaf.attributes?.compactMap { $0.copy() as? XMLNode }
            run.replaceChild(at: index, with: replacement)
        }
        if enabled {
            // Keep even the original empty paragraph's formatting. Only a
            // completely bare empty paragraph is safe to replace to avoid
            // accumulating blank lines across insertion/removal.
            if let original = plainStory?.paragraph, original.childCount == 0,
               (original.attributes ?? []).isEmpty {
                original.detach()
            }
            root.addChild(try XMLElement(xmlString: Self.paragraphXML(namespace: word, cache: cache)))
        } else if let number {
            if plainStory == nil {
                root.addChild(try XMLElement(xmlString: "<w:p xmlns:w=\"\(word)\"/>"))
            }
            number.detach()
        }
        let data = document.xmlData(options: [.nodePreserveAll])
        let witness = try PageNumberFooter(data: data, word: word)
        guard witness.hasNumber == enabled,
              originalText.utf16.elementsEqual((witness.plainStory?.text ?? "").utf16) else {
            throw OOXMLPageNumberEditError.unsupportedFooter
        }
        return data
    }

    private static func onlyElements(_ node: XMLElement, word: String, names: Set<String>) -> [XMLElement]? {
        var result: [XMLElement] = []
        for child in node.children ?? [] {
            if child.kind == .text, child.stringValue?.allSatisfy(\.isWhitespace) == true { continue }
            guard let element = child as? XMLElement, element.uri == word,
                  let tag = element.localName, names.contains(tag) else { return nil }
            result.append(element)
        }
        return result
    }

    private static func isCanonicalNumber(_ p: XMLElement, word: String) -> Bool {
        guard (p.attributes ?? []).isEmpty,
              let parts = onlyElements(p, word: word, names: ["pPr", "fldSimple"]),
              parts.map(\.localName) == ["pPr", "fldSimple"],
              (parts[0].attributes ?? []).isEmpty,
              let alignment = onlyElements(parts[0], word: word, names: ["jc"])?.only,
              alignment.childCount == 0, alignment.attributes?.count == 1,
              OOXMLPackage.headerFooterWordAttribute(alignment, "val") == "right",
              (parts[1].attributes ?? []).count == 1,
              OOXMLPackage.headerFooterWordAttribute(parts[1], "instr") == "PAGE",
              let run = onlyElements(parts[1], word: word, names: ["r"])?.only,
              (run.attributes ?? []).isEmpty,
              let text = onlyElements(run, word: word, names: ["t"])?.only,
              (text.attributes ?? []).isEmpty, text.children?.allSatisfy({ $0.kind == .text }) != false,
              let cached = text.stringValue, !cached.isEmpty,
              cached.utf8.allSatisfy({ (48...57).contains($0) }) else { return false }
        return true
    }
}

private extension Array {
    var only: Element? { count == 1 ? first : nil }
}
#endif
