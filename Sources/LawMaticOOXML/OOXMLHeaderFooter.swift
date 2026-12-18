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
    /// The section's restart drives both variant parity and supported PAGE fields.
    public let sectionStartPageNumber: Int?
    /// Common numbering across a verified two-section next-page layout;
    /// absent for all other multi-section combinations.
    public let linkedDocumentPageStart: Int?
    public let linkedRestartsInSecondSection: Bool
    public let pageNumberRanges: [NSRange]
    /// Whether this story's projected text covers its vertical layout inputs.
    /// Opaque or inherited formatting keeps its existing preview without
    /// pretending that its full Word height is known.
    public let canMeasureBodyReservation: Bool

    /// TextKit needs a glyph-free layout witness for a terminal empty
    /// paragraph. It is not part of the editable text, field ranges or DOCX.
    fileprivate let terminalBlankLine: NSAttributedString?

    public func textForLayout(pageNumber: Int? = nil) -> NSAttributedString {
        let visible = pageNumber.map(replacingPageNumberFields(with:)) ?? attributedString
        guard let terminalBlankLine else { return visible }
        let result = NSMutableAttributedString(attributedString: visible)
        result.append(terminalBlankLine)
        return result
    }

    /// Screen and print display the current physical page's logical number;
    /// the package keeps the original story and its cache unchanged.
    public func replacingPageNumberFields(with number: Int) -> NSAttributedString {
        guard !pageNumberRanges.isEmpty else { return attributedString }
        let result = NSMutableAttributedString(attributedString: attributedString)
        for range in pageNumberRanges.reversed() {
            let attrs = result.attributes(at: range.location, effectiveRange: nil)
            result.replaceCharacters(in: range, with: NSAttributedString(string: String(number), attributes: attrs))
        }
        return result
    }

    public var id: String { "\(sectionID):\(region.rawValue):\(variant.rawValue)" }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sectionID == rhs.sectionID
            && lhs.region == rhs.region
            && lhs.variant == rhs.variant
            && lhs.sourcePartPath == rhs.sourcePartPath
            && lhs.titlePageEnabled == rhs.titlePageEnabled
            && lhs.evenAndOddPagesEnabled == rhs.evenAndOddPagesEnabled
            && lhs.sectionStartPageNumber == rhs.sectionStartPageNumber
            && lhs.linkedDocumentPageStart == rhs.linkedDocumentPageStart
            && lhs.linkedRestartsInSecondSection == rhs.linkedRestartsInSecondSection
            && lhs.pageNumberRanges == rhs.pageNumberRanges
            && lhs.canMeasureBodyReservation == rhs.canMeasureBodyReservation
            && lhs.attributedString.isEqual(to: rhs.attributedString)
            && lhs.terminalBlankLine == rhs.terminalBlankLine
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
        let document = try XMLDocument(data: mainData, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
        let paragraphSections = try document.nodes(
            forXPath: "//*[local-name()='body']//*[local-name()='p']/*[local-name()='pPr']/*[local-name()='sectPr']"
        ).compactMap { $0 as? XMLElement }
        let finalSection = try document.nodes(
            forXPath: "/*[local-name()='document']/*[local-name()='body']/*[local-name()='sectPr']"
        ).last as? XMLElement
        let sections = paragraphSections + (finalSection.map { [$0] } ?? [])
        let evenAndOddPagesEnabled = try headerFooterEvenAndOddEnabled()

        let numberingLayout = try documentLayout()
        let linkedNumbering = sections.count == 2 ? try? linkedDefaultHeaderFooterNumbering() : nil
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
                let project = try Self.headerFooterAttributedString(
                    data,
                    resolvePageFields: sections.count == numberingLayout.sections.count
                        && numberingLayout.pageNumberOrigin(forSection: sectionID) != nil,
                    hasStyles: parts["word/styles.xml"] != nil
                )
                result.append(OOXMLHeaderFooterContent(
                    sectionID: sectionID,
                    region: region,
                    variant: variant,
                    sourcePartPath: sourcePath,
                    attributedString: project.text,
                    titlePageEnabled: Self.headerFooterOnOff(section, child: "titlePg"),
                    evenAndOddPagesEnabled: evenAndOddPagesEnabled,
                    sectionStartPageNumber: Self.headerFooterPageStart(section),
                    linkedDocumentPageStart: linkedNumbering?.start,
                    linkedRestartsInSecondSection: linkedNumbering?.restarts ?? false,
                    pageNumberRanges: project.ranges,
                    canMeasureBodyReservation: project.canMeasure,
                    terminalBlankLine: project.terminalBlankLine
                ))
            }
        }
        return result
    }

    func headerFooterEvenAndOddEnabled(requireUnambiguous: Bool = false) throws -> Bool {
        let packageNamespace = "http://schemas.openxmlformats.org/package/2006/relationships"
        let settingTypes = [
            "http://schemas.openxmlformats.org/officeDocument/2006/relationships/settings",
            "http://purl.oclc.org/ooxml/officeDocument/relationships/settings"
        ]
        let knownWordNamespaces = [
            "http://schemas.openxmlformats.org/wordprocessingml/2006/main",
            "http://purl.oclc.org/ooxml/wordprocessingml/main"
        ]
        var file = "word/settings.xml"
        if let relationshipData = parts["word/_rels/document.xml.rels"] {
            let relationships = try XMLDocument(data: relationshipData, options: [.nodeLoadExternalEntitiesNever])
            let declared = relationships.rootElement()?.elements(forLocalName: "Relationship", uri: packageNamespace)
                .filter { settingTypes.contains($0.attribute(forName: "Type")?.stringValue ?? "") } ?? []
            if !declared.isEmpty {
                guard declared.count == 1, let relation = declared.first,
                      (relation.attribute(forName: "TargetMode")?.stringValue).map({ $0 == "Internal" }) != false,
                      let target = relation.attribute(forName: "Target")?.stringValue?.removingPercentEncoding,
                      !target.isEmpty, !target.contains(":"), !target.contains("?"), !target.contains("#") else {
                    if requireUnambiguous { throw OOXMLSimpleHeaderFooterError.complexOrShared }
                    return false
                }
                file = Self.resolvedHeaderFooterPath(target: target, relativeTo: Self.mainDocumentPath)
            }
        }
        let paths = parts.keys.filter { $0.lowercased() == file.lowercased() }
        guard paths.count <= 1 else {
            if requireUnambiguous { throw OOXMLSimpleHeaderFooterError.complexOrShared }
            return false
        }
        guard let path = paths.first, let data = parts[path] else { return false }
        let doc = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
        guard let root = doc.rootElement(), root.localName == "settings",
              let uri = root.uri, knownWordNamespaces.contains(uri) else { return false }
        return Self.headerFooterOnOff(root, child: "evenAndOddHeaders")
    }

    static func headerFooterWordAttribute(_ element: XMLElement, _ name: String) -> String? {
        guard let namespace = element.uri,
              namespace == "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
                || namespace == "http://purl.oclc.org/ooxml/wordprocessingml/main" else { return nil }
        return element.attributes?.first { $0.localName == name && $0.uri == namespace }?.stringValue
    }

    static func headerFooterOnOff(_ parent: XMLElement, child: String) -> Bool {
        guard let namespace = parent.uri,
              let element = parent.elements(forLocalName: child, uri: namespace).first else { return false }
        switch headerFooterWordAttribute(element, "val") {
        case nil, "true", "1", "on": return true
        default: return false
        }
    }

    static func headerFooterPageStart(_ section: XMLElement) -> Int? {
        guard let namespace = section.uri,
              let node = section.elements(forLocalName: "pgNumType", uri: namespace).first,
              let value = headerFooterWordAttribute(node, "start").flatMap(Int.init),
              value >= 0 else { return nil }
        return value
    }

    static func supportsPlainArabicPageNumber(_ section: XMLElement) -> Bool {
        guard let namespace = section.uri else { return false }
        let settings = section.elements(forLocalName: "pgNumType", uri: namespace)
        guard settings.count <= 1 else { return false }
        guard let number = settings.first else { return true }
        return (headerFooterWordAttribute(number, "fmt") ?? "decimal") == "decimal"
            && headerFooterWordAttribute(number, "chapStyle") == nil
            && headerFooterWordAttribute(number, "chapSep") == nil
            && (headerFooterWordAttribute(number, "start") == nil || headerFooterPageStart(section) != nil)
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
        let document = try XMLDocument(data: data, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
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

    private static func headerFooterAttributedString(_ data: Data, resolvePageFields: Bool, hasStyles: Bool) throws
        -> (text: NSAttributedString, ranges: [NSRange], canMeasure: Bool, terminalBlankLine: NSAttributedString?) {
        let document = try XMLDocument(data: data, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
        let paragraphs = try document.nodes(forXPath: "//*[local-name()='p']")
            .compactMap { $0 as? XMLElement }
        let result = NSMutableAttributedString()
        // An outer field may span several paragraphs in Word. Do not assign
        // live semantics to anything in that story unless every complex
        // field closes within its own paragraph.
        let safePageFields = try resolvePageFields && paragraphs.allSatisfy(OOXMLPageNumberField.paragraphContainsOnlyClosedFields)
        var ranges: [NSRange] = []
        var terminalBlankLine: NSAttributedString?
        for (paragraphIndex, paragraph) in paragraphs.enumerated() {
            let paragraphStyle = NSMutableParagraphStyle()
            let properties = paragraph.lmHFChild("pPr")
            if let spacing = properties?.lmHFChild("spacing") {
                func spacingValue(_ name: String) -> Double? {
                    guard let raw = headerFooterWordAttribute(spacing, name),
                          let twips = Double(raw), twips.isFinite, twips >= 0, twips < 144_000 else { return nil }
                    return twips
                }
                // Direct spacing used by the same preview/fit check. The
                // simple edit path refuses contextual/automatic spacing.
                paragraphStyle.paragraphSpacingBefore = (spacingValue("before") ?? 0) / 20
                paragraphStyle.paragraphSpacing = (spacingValue("after") ?? 0) / 20
                if let line = spacingValue("line"), line > 0 {
                    switch headerFooterWordAttribute(spacing, "lineRule") {
                    case "exact":
                        paragraphStyle.minimumLineHeight = line / 20
                        paragraphStyle.maximumLineHeight = line / 20
                    case "atLeast": paragraphStyle.minimumLineHeight = line / 20
                    default: paragraphStyle.lineHeightMultiple = line / 240
                    }
                }
            }
            switch properties?.lmHFChild("jc")?.lmHFAttribute("val") {
            case "center": paragraphStyle.alignment = .center
            case "right", "end": paragraphStyle.alignment = .right
            case "both", "distribute": paragraphStyle.alignment = .justified
            default: paragraphStyle.alignment = .left
            }
            let nodes = try paragraph.nodes(
                forXPath: ".//*[local-name()='t' or local-name()='tab' or local-name()='br' or local-name()='cr']"
            )
            let paragraphResult = NSMutableAttributedString()
            let groups = safePageFields && paragraph.parent === document.rootElement()
                ? OOXMLPageNumberField.cachedResultGroups(in: paragraph) : []
            var cacheSlots: [ObjectIdentifier: String] = [:]
            for group in groups {
                guard let first = group.first else { continue }
                let cached = group.map(OOXMLDocumentXML.literalWordText(in:)).joined()
                cacheSlots[ObjectIdentifier(first)] = cached.isEmpty ? "0" : cached
                for leaf in group.dropFirst() { cacheSlots[ObjectIdentifier(leaf)] = "" }
            }
            func attributes(for run: XMLElement?) -> [NSAttributedString.Key: Any] {
                let properties = run?.lmHFChild("rPr")
                let halfPoints = Double(properties?.lmHFChild("sz")?.lmHFAttribute("val") ?? "")
                let size = halfPoints.flatMap { $0.isFinite && (4...400).contains($0) ? $0 / 2 : nil } ?? 12
                var traits: NSFontTraitMask = []
                if let properties, headerFooterOnOff(properties, child: "b") { traits.insert(.boldFontMask) }
                if let properties, headerFooterOnOff(properties, child: "i") { traits.insert(.italicFontMask) }
                let family = properties?.lmHFChild("rFonts")?.lmHFAttribute("ascii")
                    ?? properties?.lmHFChild("rFonts")?.lmHFAttribute("hAnsi")
                    ?? "Times New Roman"
                let base = NSFont(name: family, size: size) ?? NSFont.systemFont(ofSize: size)
                let font = NSFontManager.shared.convert(base, toHaveTrait: traits)
                return [.font: font, .paragraphStyle: paragraphStyle, .foregroundColor: NSColor.textColor]
            }
            let paragraphAttributes = attributes(for: paragraph.lmHFChild("r"))
            for node in nodes {
                guard let element = node as? XMLElement,
                      element.lmHFFirstAncestor("pPr") == nil,
                      element.lmHFFirstAncestor("drawing") == nil else { continue }
                let cached = cacheSlots[ObjectIdentifier(element)]
                if cached?.isEmpty == true { continue }
                let text: String
                switch element.lmHFLocalName {
                case "tab": text = "\t"
                case "br", "cr": text = "\n"
                default: text = cached ?? OOXMLDocumentXML.literalWordText(in: element)
                }
                if cached != nil {
                    ranges.append(NSRange(location: result.length + paragraphResult.length,
                                          length: (text as NSString).length))
                }
                paragraphResult.append(NSAttributedString(string: text,
                    attributes: attributes(for: element.lmHFFirstAncestor("r"))))
            }
            result.append(paragraphResult)
            if paragraphIndex < paragraphs.count - 1 {
                result.append(NSAttributedString(string: "\n", attributes: paragraphAttributes))
            } else if paragraphResult.length == 0,
                      paragraph.parent === document.rootElement(),
                      paragraph.lmHFChild("r")?.lmHFChild("drawing") == nil {
                terminalBlankLine = NSAttributedString(string: " ", attributes: paragraphAttributes)
            }
        }
        let canMeasure = try supportsStoryBodyReservation(document, livePageFields: ranges.count, hasStyles: hasStyles)
        return (result, ranges, canMeasure, terminalBlankLine)
    }

    private static func supportsStoryBodyReservation(
        _ document: XMLDocument, livePageFields: Int, hasStyles: Bool
    ) throws -> Bool {
        guard let root = document.rootElement(), let namespace = root.uri,
              namespace == "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
                  || namespace == "http://purl.oclc.org/ooxml/wordprocessingml/main",
              root.localName == "hdr" || root.localName == "ftr" else { return false }
        let paragraphs = (root.children ?? []).compactMap { $0 as? XMLElement }
        guard !paragraphs.isEmpty, paragraphs.allSatisfy({ $0.localName == "p" && $0.uri == namespace }) else {
            return false
        }
        if hasStyles {
            // The preview does not apply docDefaults. Require the story to
            // supply its own exact line geometry and fonts before trusting
            // that geometry to move the body in a styled DOCX.
            guard paragraphs.allSatisfy({ paragraph in
                guard let spacing = paragraph.lmHFChild("pPr")?.lmHFChild("spacing"),
                      headerFooterWordAttribute(spacing, "lineRule") == "exact",
                      let raw = headerFooterWordAttribute(spacing, "line"), let line = Int(raw), line > 0
                else { return false }
                return headerFooterWordAttribute(spacing, "before") != nil
                    && headerFooterWordAttribute(spacing, "after") != nil
            }) else { return false }
            let leaves = try root.nodes(forXPath: ".//*[local-name()='t']").compactMap { $0 as? XMLElement }
            guard leaves.allSatisfy({ leaf in
                guard let run = leaf.lmHFFirstAncestor("r"), let props = run.lmHFChild("rPr"),
                      let fonts = props.lmHFChild("rFonts") else { return false }
                return headerFooterWordAttribute(fonts, "ascii") != nil
                    && headerFooterWordAttribute(fonts, "hAnsi") != nil
                    && props.lmHFChild("sz") != nil
            }) else { return false }
        }
        let allowed: Set<String> = [
            "p", "pPr", "spacing", "jc", "widowControl", "r", "rPr",
            "rFonts", "sz", "szCs", "b", "bCs", "i", "iCs", "color", "lang", "u", "strike", "noProof",
            "t", "br", "cr", "proofErr", "lastRenderedPageBreak", "fldSimple", "fldChar", "instrText"
        ]
        let spacingAttributes: Set<String> = ["before", "after", "line", "lineRule"]
        let elements = try root.nodes(forXPath: ".//*").compactMap { $0 as? XMLElement }
        var fieldCount = 0
        for element in elements {
            guard element.uri == namespace, let name = element.localName, allowed.contains(name) else { return false }
            switch name {
            case "spacing":
                guard (element.attributes ?? []).allSatisfy({ attribute in
                    guard attribute.uri == namespace, let key = attribute.localName,
                          spacingAttributes.contains(key) else { return false }
                    if key == "lineRule" { return ["auto", "exact", "atLeast"].contains(attribute.stringValue ?? "") }
                    guard let raw = attribute.stringValue, let value = Int(raw) else { return false }
                    return (0...28_800).contains(value)
                }) else { return false }
            case "rFonts":
                guard (element.attributes ?? []).allSatisfy({ ["ascii", "hAnsi"].contains($0.localName ?? "") })
                else { return false }
            case "jc":
                guard let value = headerFooterWordAttribute(element, "val"),
                      ["start", "end", "left", "center", "right", "both", "distribute"].contains(value)
                else { return false }
            case "sz":
                guard let raw = headerFooterWordAttribute(element, "val"), let size = Int(raw),
                      (4...400).contains(size) else { return false }
            case "br":
                guard (element.attributes ?? []).allSatisfy({
                    $0.localName == "type" && $0.stringValue == "textWrapping"
                }) else { return false }
            case "fldSimple": fieldCount += 1
            case "fldChar":
                if headerFooterWordAttribute(element, "fldCharType") == "begin" { fieldCount += 1 }
            default: break
            }
        }
        return fieldCount == livePageFields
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
