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
        guard Self.isValidPlainHeaderFooterText(text) else { throw OOXMLSimpleHeaderFooterError.invalidText }
        let target = try SimpleStoryTarget(package: self, region: region, variant: variant)
        return try settingPlainStoryText(text, target: target)
    }

    private static func isValidPlainHeaderFooterText(_ text: String) -> Bool {
        text.utf16.count <= 65_536 &&
              text.unicodeScalars.allSatisfy({ scalar in
                  switch scalar.value {
                  case 0x0A: return true
                  case 0x20...0xD7FF, 0xE000...0xFFFD, 0x10000...0x10FFFF:
                      return scalar.value != 0xFFFC && !CharacterSet.newlines.contains(scalar)
                          && !(0x7f...0x9f).contains(scalar.value)
                  default: return false
                  }
              })
    }

    private func settingPlainStoryText(_ text: String, target: SimpleStoryTarget) throws -> Data {
        if let source = target.story {
            let story = try PlainStory(data: source.data, region: target.region, namespace: target.word)
            if story.text.utf16.elementsEqual(text.utf16) { return originalData }
            let updated = try story.replacingText(with: text)
            return try dataByUpdatingParts(updating: [source.path: updated])
        }
        guard !text.isEmpty else { return originalData }
        return try dataByUpdatingParts(updating: target.creatingStory(text))
    }
}

public enum OOXMLSectionStoryLinkError: LocalizedError, Equatable {
    case unsupportedSections
    case detachBeforeEditing

    public var errorDescription: String? {
        switch self {
        case .unsupportedSections:
            "Связь колонтитулов доступна для обычных страниц DOCX с двумя одноколоночными разделами, начинающимися на разных листах."
        case .detachBeforeEditing:
            "Чтобы изменить только этот раздел, сначала отключите связь с предыдущим."
        }
    }
}

public struct OOXMLDefaultSectionStoryState: Equatable, Sendable {
    public let sectionIndex: Int
    public let isLinkedToPrevious: Bool
    /// nil means a genuine supported PAGE story. It can be copied without
    /// flattening the field, but is not an ordinary text editing surface.
    public let text: String?
    public let documentStartPageNumber: Int
    public let restartsInSecondSection: Bool
}

extension OOXMLPackage {
    func linkedDefaultHeaderFooterNumbering() throws -> (start: Int, restarts: Bool) {
        let main = try SimpleStoryTarget.Main(package: self, linkedSectionIndex: 0)
        guard let start = main.linkedDocumentPageStart else { throw OOXMLSectionStoryLinkError.unsupportedSections }
        return (start, main.linkedRestartsInSecondSection)
    }

    public func defaultSectionHeaderFooterState(
        for region: OOXMLHeaderFooterContent.Region, sectionIndex: Int
    ) throws -> OOXMLDefaultSectionStoryState {
        let local = try SimpleStoryTarget(package: self, region: region, linkedSectionIndex: sectionIndex)
        let previous = sectionIndex == 1
            ? try SimpleStoryTarget(package: self, region: region, linkedSectionIndex: 0) : nil
        let isLinked = sectionIndex == 1 && local.reference == nil
        let effective = isLinked ? previous : local
        let text: String?
        if let effective { text = try effective.safeLinkText() }
        else { text = "" }
        if let previous, !isLinked {
            // Expose the link switch only if Word's destination is supported
            // as well. This never borrows a rich or explicitly shared story.
            _ = try previous.safeLinkText()
        }
        guard let start = local.main.linkedDocumentPageStart else { throw OOXMLSectionStoryLinkError.unsupportedSections }
        return .init(sectionIndex: sectionIndex, isLinkedToPrevious: isLinked,
                     text: text, documentStartPageNumber: start,
                     restartsInSecondSection: local.main.linkedRestartsInSecondSection)
    }

    public func settingDefaultSectionHeaderFooterText(
        _ text: String, for region: OOXMLHeaderFooterContent.Region, sectionIndex: Int
    ) throws -> Data {
        guard Self.isValidPlainHeaderFooterText(text) else { throw OOXMLSimpleHeaderFooterError.invalidText }
        let target = try SimpleStoryTarget(package: self, region: region, linkedSectionIndex: sectionIndex)
        guard sectionIndex == 0 || target.reference != nil else { throw OOXMLSectionStoryLinkError.detachBeforeEditing }
        return try settingPlainStoryText(text, target: target)
    }

    /// The implicit Word link is absence of the second section's reference.
    /// Detach copies the current previous story into a new owned ZIP part.
    /// Relink removes only the reference; the prior local part is retained
    /// intact as unreferenced package data, rather than silently deleting it.
    public func settingDefaultHeaderFooterLinkedToPrevious(
        _ linked: Bool, for region: OOXMLHeaderFooterContent.Region
    ) throws -> Data {
        let previous = try SimpleStoryTarget(package: self, region: region, linkedSectionIndex: 0)
        let current = try SimpleStoryTarget(package: self, region: region, linkedSectionIndex: 1)
        _ = try previous.safeLinkText()
        _ = try current.safeLinkText()
        guard linked != (current.reference == nil) else { return originalData }
        if linked {
            current.reference?.detach()
            let main = try current.main.serializedPreservingBody(of: self)
            return try dataByUpdatingParts(updating: [Self.mainDocumentPath: main])
        }
        return try dataByUpdatingParts(updating: current.creatingStory(
            data: previous.story?.data ?? current.emptyStoryData()
        ))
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
    /// Insert or remove only the canonical standalone PAGE paragraph.
    /// Preserve all preceding literal footer paragraphs as authored.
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
        let sections: [XMLElement]
        let linkedDocumentPageStart: Int?
        let linkedRestartsInSecondSection: Bool

        init(package: OOXMLPackage, linkedSectionIndex: Int? = nil) throws {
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
            self.sections = sections
            func singleColumn(_ section: XMLElement) -> Bool {
                let declarations = section.elements(forLocalName: "cols", uri: namespace)
                guard declarations.count <= 1, let columns = declarations.first else { return declarations.isEmpty }
                return OOXMLPackage.headerFooterWordAttribute(columns, "num").map { $0 == "1" } != false
                    && columns.elements(forLocalName: "col", uri: namespace).count <= 1
            }
            if let index = linkedSectionIndex {
                guard sections.count == 2, sections.indices.contains(index),
                      sections.allSatisfy(singleColumn),
                      let firstProperties = sections[0].parent as? XMLElement,
                      firstProperties.localName == "pPr", firstProperties.uri == namespace,
                      let boundary = firstProperties.parent as? XMLElement,
                      boundary.localName == "p", boundary.uri == namespace, boundary.parent === body,
                      sections[1].parent === body,
                      (body.children ?? []).compactMap({ $0 as? XMLElement }).last === sections[1],
                      (body.children ?? []).compactMap({ $0 as? XMLElement }).contains(where: {
                          $0.index > boundary.index && $0.index < sections[1].index &&
                              $0.uri == namespace && ["p", "tbl"].contains($0.localName ?? "")
                      }),
                      try !package.headerFooterEvenAndOddEnabled(requireUnambiguous: true),
                      sections.allSatisfy(OOXMLPackage.supportsPlainArabicPageNumber)
                else { throw OOXMLSectionStoryLinkError.unsupportedSections }
                let types = sections[1].elements(forLocalName: "type", uri: namespace)
                guard types.count <= 1,
                      types.first.map({ OOXMLPackage.headerFooterWordAttribute($0, "val") == "nextPage" }) != false,
                      try sections.allSatisfy({ try !Self.firstPageSetting(in: $0, word: namespace).enabled })
                else { throw OOXMLSectionStoryLinkError.unsupportedSections }
                let originalStart = OOXMLPackage.headerFooterPageStart(sections[0])
                let secondStart = OOXMLPackage.headerFooterPageStart(sections[1])
                // Word copies an already authored start to its next-page
                // section. Other restart combinations are still protected.
                guard secondStart == nil || secondStart == originalStart
                else { throw OOXMLSectionStoryLinkError.unsupportedSections }
                section = sections[index]
                linkedDocumentPageStart = originalStart ?? 1
                linkedRestartsInSecondSection = secondStart != nil
            } else {
                guard sections.count <= 1, sections.first.map({ $0.parent === body && singleColumn($0) }) != false else {
                    throw OOXMLSimpleHeaderFooterError.requiresSingleSection
                }
                section = sections.first
                linkedDocumentPageStart = nil
                linkedRestartsInSecondSection = false
            }
        }

        func firstPageSetting() throws -> (enabled: Bool, node: XMLElement?) {
            try Self.firstPageSetting(in: section, word: word)
        }

        static func firstPageSetting(in section: XMLElement?, word: String) throws -> (enabled: Bool, node: XMLElement?) {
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
    let reference: XMLElement?
    var word: String { main.word }

    init(package: OOXMLPackage, region: OOXMLHeaderFooterContent.Region,
         variant: OOXMLHeaderFooterContent.Variant = .default, linkedSectionIndex: Int? = nil) throws {
        self.package = package
        self.region = region
        self.variant = variant
        let main = try Main(package: package, linkedSectionIndex: linkedSectionIndex)
        guard linkedSectionIndex == nil || variant == .default else { throw OOXMLSectionStoryLinkError.unsupportedSections }
        guard variant != .even else { throw OOXMLSimpleHeaderFooterError.complexOrShared }
        if variant == .first, try !main.firstPageSetting().enabled {
            throw OOXMLSimpleHeaderFooterError.inactiveFirstPage
        }
        self.main = main
        let office = main.word == WordprocessingML.strictNamespace ? Self.strictRelationships : Self.transitionalRelationships
        self.office = office
        func storyReferences(in section: XMLElement) -> [XMLElement] {
            (section.children ?? []).compactMap { $0 as? XMLElement }.filter {
                $0.uri == main.word && ($0.localName == "headerReference" || $0.localName == "footerReference")
            }
        }
        let references = main.section.map(storyReferences(in:)) ?? []
        let candidates = references.filter {
            $0.localName == region.rawValue + "Reference"
                && (OOXMLPackage.headerFooterWordAttribute($0, "type") ?? "default") == variant.rawValue
        }
        guard candidates.count <= 1 else { throw OOXMLSimpleHeaderFooterError.complexOrShared }
        reference = candidates.first
        guard let reference else { story = nil; return }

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
        guard main.sections.flatMap(storyReferences(in:)).filter({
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

extension OOXMLPackage {
    func validatedNextPageRemovalStories(in section:XMLElement,word:String)
      throws -> [String:(node:XMLElement,path:String)] {
        let invalid=OOXMLRemoveNextPageSectionBreakError.inconsistentFollowingSection
        let office=word==WordprocessingML.strictNamespace
            ? SimpleStoryTarget.strictRelationships:SimpleStoryTarget.transitionalRelationships
        let refs=(section.children ?? []).compactMap{$0 as? XMLElement}
            .filter{["headerReference","footerReference"].contains($0.localName ?? "")}
        guard !refs.isEmpty else {return [:]}
        guard let data=parts[SimpleStoryTarget.relationshipPath],
              let root=try SimpleStoryTarget.xml(data).rootElement(),
              root.uri==SimpleStoryTarget.packageRelationships,root.localName=="Relationships" else {throw invalid}
        var result:[String:(node:XMLElement,path:String)]=[:]
        let relations=root.elements(forLocalName:"Relationship",uri:SimpleStoryTarget.packageRelationships)
        for ref in refs {
            guard let name=ref.localName,ref.uri==word,
                  let variant=Self.headerFooterWordAttribute(ref,"type"),
                  ["default","first","even"].contains(variant),
                  let id=(ref.attributes ?? []).filter({$0.uri==office && $0.localName=="id"}).only?.stringValue,
                  (ref.attributes ?? []).count==2 else {throw invalid}
            let region=String(name.dropLast("Reference".count))
            let key=name+":"+variant
            guard result[key]==nil,
                  let relation=relations.filter({$0.attribute(forName:"Id")?.stringValue==id}).only,
                  relation.attribute(forName:"Type")?.stringValue==office+"/"+region,
                  let path=SimpleStoryTarget.targetPath(relation,from:SimpleStoryTarget.relationshipPath),
                  path.hasPrefix("word/"),path.hasSuffix(".xml"),
                  let canonical=parts.keys.filter({SimpleStoryTarget.partKey($0)==SimpleStoryTarget.partKey(path)}).only,
                  canonical==path,let story=parts[path],let element=try SimpleStoryTarget.xml(story).rootElement(),
                  element.uri==word,element.localName==(region=="header" ? "hdr":"ftr") else {throw invalid}
            result[key]=(ref,path)
        }
        return result
    }
}

private extension SimpleStoryTarget {
    func emptyStoryData() -> Data {
        let name = region == .header ? "hdr" : "ftr"
        return Data("""
            <w:\(name) xmlns:w="\(word)"><w:p><w:pPr><w:spacing w:before="0" w:after="0" w:line="280" w:lineRule="exact"/></w:pPr>
            <w:r><w:rPr><w:rFonts w:ascii="Times New Roman" w:hAnsi="Times New Roman"/><w:sz w:val="24"/></w:rPr></w:r></w:p></w:\(name)>
            """.utf8)
    }

    func creatingStory(_ text: String) throws -> [String: Data] {
        let story = try PlainStory(data: emptyStoryData(), region: region, namespace: word)
        return try creatingStory(data: story.replacingText(with: text))
    }

    func safeLinkText() throws -> String? {
        guard let story else { return "" }
        if let plain = try? PlainStory(data: story.data, region: region, namespace: word) {
            return plain.text
        }
        // Scoped, relationship-free footer containing one recognized live
        // PAGE field. Copy the full XML part; never replace the cache by text.
        guard region == .footer else { throw OOXMLSimpleHeaderFooterError.complexOrShared }
        let xml = try Self.xml(story.data)
        guard let root = xml.rootElement(), root.uri == word, root.localName == "ftr" else {
            throw OOXMLSimpleHeaderFooterError.complexOrShared
        }
        let paragraphs = try SimpleStory.children(root, names: ["p"], namespace: word)
        let allowed: Set<String> = ["p", "pPr", "spacing", "jc", "widowControl", "r", "rPr",
             "rFonts", "sz", "szCs", "b", "bCs", "i", "iCs", "u", "strike", "noProof", "color", "lang",
             "t", "fldSimple", "fldChar", "instrText"]
        let elements = try root.nodes(forXPath: ".//*").compactMap { $0 as? XMLElement }
        guard elements.allSatisfy({ $0.uri == word && allowed.contains($0.localName ?? "") }),
              try paragraphs.allSatisfy(OOXMLPageNumberField.paragraphContainsOnlyClosedFields),
              paragraphs.flatMap(OOXMLPageNumberField.cachedResultGroups(in:)).count == 1,
              elements.filter({ $0.localName == "fldSimple"
                || ($0.localName == "fldChar" && OOXMLPackage.headerFooterWordAttribute($0, "fldCharType") == "begin")
              }).count == 1 else { throw OOXMLSimpleHeaderFooterError.complexOrShared }
        return nil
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
    let plainParagraphs: [XMLElement]
    let textLeaves: [XMLElement]
    var hasNumber: Bool { number != nil }

    init(data: Data, word: String) throws {
        self.word = word
        let parsed = try SimpleStoryTarget.xml(data)
        document = parsed
        guard let root = parsed.rootElement(), root.uri == word, root.localName == "ftr",
              let paragraphs = Self.onlyElements(root, word: word, names: ["p"]),
              let last = paragraphs.last else { throw OOXMLPageNumberEditError.unsupportedFooter }
        self.root = root
        number = Self.isCanonicalNumber(last, word: word) ? last : nil
        let preceding = number == nil ? paragraphs : Array(paragraphs.dropLast())
        plainParagraphs = preceding
        textLeaves = try preceding.flatMap { try Self.literalLeaves(in: $0, word: word) }
    }

    static func paragraphXML(namespace: String, cache: Int, legacy: Bool = false) -> String {
        // Explicit geometry makes the new paragraph measurable without
        // changing inherited defaults or any previous paragraph properties.
        // Never set dirty: Word PAGE is intrinsically recalculated and dirty
        // can trigger the misleading update-external-links warning on open.
        let spacing = legacy ? "" : #"<w:spacing w:before="0" w:after="0" w:line="280" w:lineRule="exact"/>"#
        let font = legacy ? "" : #"<w:rPr><w:rFonts w:ascii="Times New Roman" w:hAnsi="Times New Roman"/><w:sz w:val="24"/></w:rPr>"#
        return "<w:p xmlns:w=\"\(namespace)\"><w:pPr>\(spacing)<w:jc w:val=\"right\"/></w:pPr>"
            + "<w:fldSimple w:instr=\"PAGE\"><w:r>\(font)<w:t>\(cache)</w:t></w:r></w:fldSimple></w:p>"
    }

    func settingNumber(_ enabled: Bool, cache: Int) throws -> Data {
        // Capture every authored token/attribute before serialization.
        // Foundation can retain whitespace-only w:t as latent raw XML
        // without a child; make that literal explicit before any mutation.
        var originalShape = plainParagraphs.map { Shape($0, word: word) }
        let rootAttributes = Shape.attributes(of: root)
        for leaf in textLeaves where leaf.childCount == 0 {
            let value = OOXMLDocumentXML.literalWordText(in: leaf)
            guard !value.isEmpty, let name = leaf.name, let run = leaf.parent as? XMLElement,
                  let index = run.children?.firstIndex(where: { $0 === leaf }) else { continue }
            let copy = XMLElement(name: name, stringValue: value)
            copy.namespaces = leaf.namespaces?.compactMap { $0.copy() as? XMLNode }
            copy.attributes = leaf.attributes?.compactMap { $0.copy() as? XMLNode }
            run.replaceChild(at: index, with: copy)
        }
        if enabled {
            // Even an otherwise bare w:p is an authored blank line.
            root.addChild(try XMLElement(xmlString: Self.paragraphXML(namespace: word, cache: cache)))
        } else if let number {
            if plainParagraphs.isEmpty {
                // A footer part with no content needs an empty paragraph.
                let blank = try XMLElement(xmlString: "<w:p xmlns:w=\"\(word)\"/>")
                root.addChild(blank)
                originalShape.append(Shape(blank, word: word))
            }
            number.detach()
        }
        let data = document.xmlData(options: [.nodePreserveAll])
        let witness = try PageNumberFooter(data: data, word: word)
        guard witness.hasNumber == enabled, Shape.attributes(of: witness.root) == rootAttributes,
              witness.plainParagraphs.map({ Shape($0, word: word) }) == originalShape
        else { throw OOXMLPageNumberEditError.unsupportedFooter }
        return data
    }

    private struct Shape: Equatable {
        struct Attribute: Equatable {
            let namespace: String
            let name: String
            let value: [UInt16]
        }
        let namespace: String?
        let name: String?
        let attributes: [Attribute]
        let literal: [UInt16]?
        struct Other: Equatable {
            let kind: XMLNode.Kind
            let name: String?
            let value: [UInt16]
        }
        let otherContent: [Other]
        let children: [Shape]

        static func attributes(of element: XMLElement) -> [Attribute] {
            (element.attributes ?? []).map {
                .init(namespace: $0.uri ?? "", name: $0.localName ?? $0.name ?? "",
                      value: Array(($0.stringValue ?? "").utf16))
            }.sorted {
                if $0.namespace != $1.namespace { return $0.namespace < $1.namespace }
                return $0.name < $1.name
            }
        }

        init(_ element: XMLElement, word: String) {
            namespace = element.uri
            name = element.localName
            attributes = Self.attributes(of: element)
            let isLiteral = element.uri == word && element.localName == "t"
            literal = isLiteral ? Array(OOXMLDocumentXML.literalWordText(in: element).utf16) : nil
            otherContent = (element.children ?? []).compactMap { node in
                guard !(node is XMLElement) else { return nil }
                let value = node.stringValue ?? ""
                if node.kind == .text, isLiteral || value.allSatisfy(\.isWhitespace) { return nil }
                return .init(kind: node.kind, name: node.name, value: Array(value.utf16))
            }
            children = (element.children ?? []).compactMap {
                ($0 as? XMLElement).map { Shape($0, word: word) }
            }
        }
    }

    private static func onlyElements(_ node: XMLElement, word: String, names: Set<String>) -> [XMLElement]? {
        try? SimpleStory.children(node, names: names, namespace: word)
    }

    /// The number command never alters text or character formatting, so a
    /// footer may contain several ordinary text runs and explicit line tokens.
    /// There must be no fields (aside from the final canonical PAGE), foreign
    /// markup, links, drawings, tables, or reordered structural properties.
    private static func literalLeaves(in paragraph: XMLElement, word: String) throws -> [XMLElement] {
        let failure = OOXMLPageNumberEditError.unsupportedFooter
        guard let nodes = onlyElements(paragraph, word: word, names: ["pPr", "r", "proofErr"]),
              nodes.dropFirst().allSatisfy({ $0.localName != "pPr" }) else { throw failure }
        var result: [XMLElement] = []
        for child in nodes {
            switch child.localName {
            case "pPr":
                guard let props = onlyElements(child, word: word, names: ["pStyle", "jc", "spacing", "tabs", "widowControl"]),
                      Set(props.compactMap(\.localName)).count == props.count else { throw failure }
                for prop in props {
                    if prop.localName == "tabs" {
                        guard let tabs = onlyElements(prop, word: word, names: ["tab"]),
                              tabs.allSatisfy({ $0.childCount == 0 }) else { throw failure }
                    } else if prop.childCount != 0 { throw failure }
                }
            case "proofErr":
                guard child.childCount == 0 else { throw failure }
            case "r":
                guard let run = onlyElements(child, word: word, names: ["rPr", "t", "br", "cr", "tab"]),
                      run.dropFirst().allSatisfy({ $0.localName != "rPr" }) else { throw failure }
                for token in run {
                    switch token.localName {
                    case "rPr":
                        let simple: Set<String> = ["rFonts", "b", "bCs", "i", "iCs", "u", "strike", "color",
                            "sz", "szCs", "lang", "noProof", "rStyle"]
                        guard let props = onlyElements(token, word: word, names: simple),
                              Set(props.compactMap(\.localName)).count == props.count,
                              props.allSatisfy({ $0.childCount == 0 }) else { throw failure }
                    case "t":
                        guard (token.children ?? []).allSatisfy({ $0.kind == .text }),
                              (token.attributes ?? []).allSatisfy({
                                  $0.localName == "space" &&
                                      ($0.uri == SimpleStoryTarget.xmlNamespace || $0.name == "xml:space")
                              }) else { throw failure }
                        result.append(token)
                    case "br":
                        guard token.childCount == 0, (token.attributes ?? []).allSatisfy({
                            $0.uri == word && $0.localName == "type" && $0.stringValue == "textWrapping"
                        }) else { throw failure }
                    case "cr", "tab":
                        guard token.childCount == 0, (token.attributes ?? []).isEmpty else { throw failure }
                    default: throw failure
                    }
                }
            default: throw failure
            }
        }
        return result
    }

    private static func isCanonicalNumber(_ p: XMLElement, word: String) -> Bool {
        guard let parts = onlyElements(p, word: word, names: ["pPr", "fldSimple"]),
              parts.map(\.localName) == ["pPr", "fldSimple"],
              let run = onlyElements(parts[1], word: word, names: ["r"])?.only,
              let leaves = onlyElements(run, word: word, names: ["rPr", "t"]),
              let text = leaves.last, text.localName == "t",
              (text.children ?? []).allSatisfy({ $0.kind == .text }),
              let digits = text.stringValue, let cache = Int(digits), cache >= 0, digits == String(cache) else {
            return false
        }
        for legacy in [false, true] {
            guard let expected = try? XMLElement(xmlString: paragraphXML(namespace: word, cache: cache, legacy: legacy))
            else { return false }
            if Shape(p, word: word) == Shape(expected, word: word) { return true }
        }
        return false
    }
}

private extension Array {
    var only: Element? { count == 1 ? first : nil }
}
#endif
