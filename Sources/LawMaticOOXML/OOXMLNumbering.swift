#if os(macOS)
import AppKit
import Foundation

public extension NSAttributedString.Key {
    static let ooxmlNumberingID = NSAttributedString.Key("com.lawmatic.ooxml.numbering-id")
    static let ooxmlNumberingLevel = NSAttributedString.Key("com.lawmatic.ooxml.numbering-level")
}

public struct OOXMLNumberingLevel: Equatable, Sendable {
    public let numID: Int
    public let level: Int
    public let start: Int
    public let numberFormat: String
    public let levelText: String
    public let suffix: String
    public let justification: String
    public let leftIndentPoints: Double
    public let hangingIndentPoints: Double
    public let tabPositionPoints: Double?
    public let restartAfterLevel: Int?
    public let isLegal: Bool
    public let bulletFontName: String?

    public init(
        numID: Int,
        level: Int,
        start: Int = 1,
        numberFormat: String = "decimal",
        levelText: String = "%1.",
        suffix: String = "tab",
        justification: String = "left",
        leftIndentPoints: Double = 36,
        hangingIndentPoints: Double = 18,
        tabPositionPoints: Double? = nil,
        restartAfterLevel: Int? = nil,
        isLegal: Bool = false,
        bulletFontName: String? = nil
    ) {
        self.numID = numID
        self.level = level
        self.start = start
        self.numberFormat = numberFormat
        self.levelText = levelText
        self.suffix = suffix
        self.justification = justification
        self.leftIndentPoints = leftIndentPoints
        self.hangingIndentPoints = hangingIndentPoints
        self.tabPositionPoints = tabPositionPoints
        self.restartAfterLevel = restartAfterLevel
        self.isLegal = isLegal
        self.bulletFontName = bulletFontName
    }
}

public struct OOXMLNumberingReference: Equatable, Sendable {
    public let numID: Int
    public let level: Int

    public init(numID: Int, level: Int) {
        self.numID = numID
        self.level = level
    }
}

public struct OOXMLNumberingCatalog: Equatable, Sendable {
    public let levels: [OOXMLNumberingLevel]

    public init(levels: [OOXMLNumberingLevel] = []) {
        self.levels = levels
    }

    public static let empty = OOXMLNumberingCatalog()

    public func definition(numID: Int, level: Int) -> OOXMLNumberingLevel? {
        levels.first { $0.numID == numID && $0.level == level }
    }

    /// Produces Word-visible labels while retaining independent counters for
    /// each concrete `w:num`. Ordinary paragraphs can be omitted from the input;
    /// the corresponding list continues when the same `numId` resumes.
    public func markers(for references: [OOXMLNumberingReference]) -> [String] {
        var counters: [Int: [Int: Int]] = [:]
        var result: [String] = []
        for reference in references {
            guard let current = definition(numID: reference.numID, level: reference.level) else {
                result.append("")
                continue
            }
            var values = counters[reference.numID] ?? [:]
            if values[reference.level] == nil {
                values[reference.level] = current.start
            } else {
                values[reference.level, default: current.start - 1] += 1
            }
            for deeperLevel in Array(values.keys) where deeperLevel > reference.level {
                let deeper = definition(numID: reference.numID, level: deeperLevel)
                if deeper?.restartAfterLevel != 0 { values.removeValue(forKey: deeperLevel) }
            }
            counters[reference.numID] = values
            result.append(marker(for: current, counters: values))
        }
        return result
    }

    private func marker(for current: OOXMLNumberingLevel, counters: [Int: Int]) -> String {
        var marker = current.levelText
        for levelIndex in 0...8 {
            let placeholder = "%\(levelIndex + 1)"
            guard marker.contains(placeholder) else { continue }
            let definition = definition(numID: current.numID, level: levelIndex)
            let number = counters[levelIndex] ?? definition?.start ?? 1
            let format = current.isLegal && levelIndex < current.level
                ? "decimal"
                : definition?.numberFormat ?? current.numberFormat
            marker = marker.replacingOccurrences(
                of: placeholder,
                with: Self.formatted(number, format: format)
            )
        }
        switch current.suffix {
        case "space": return marker + " "
        case "nothing": return marker
        default: return marker
        }
    }

    private static func formatted(_ number: Int, format: String) -> String {
        switch format {
        case "lowerLetter": return letters(number).lowercased()
        case "upperLetter": return letters(number).uppercased()
        case "lowerRoman": return roman(number).lowercased()
        case "upperRoman": return roman(number)
        case "decimalZero": return number < 10 ? "0\(number)" : String(number)
        case "bullet", "none": return ""
        default: return String(number)
        }
    }

    private static func letters(_ value: Int) -> String {
        var value = max(1, value)
        var result = ""
        while value > 0 {
            value -= 1
            result = String(UnicodeScalar(65 + value % 26)!) + result
            value /= 26
        }
        return result
    }

    private static func roman(_ value: Int) -> String {
        let pairs = [
            (1000, "M"), (900, "CM"), (500, "D"), (400, "CD"),
            (100, "C"), (90, "XC"), (50, "L"), (40, "XL"),
            (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")
        ]
        var remainder = max(1, value)
        var result = ""
        for (amount, symbol) in pairs {
            while remainder >= amount {
                result += symbol
                remainder -= amount
            }
        }
        return result
    }
}

extension OOXMLPackage {
    public func numberingCatalog() throws -> OOXMLNumberingCatalog {
        guard let data = parts["word/numbering.xml"] else {
            return OOXMLNumberingCatalog(
                levels: Self.defaultNumberingLevels(numID: 1, bullet: false)
                    + Self.defaultNumberingLevels(numID: 2, bullet: true)
            )
        }
        let document = try XMLDocument(data: data, options: [.nodePreserveAll])
        var abstractLevels: [Int: [Int: OOXMLNumberingLevel]] = [:]
        for node in try document.nodes(forXPath: "//*[local-name()='abstractNum']") {
            guard let abstract = node as? XMLElement,
                  let abstractID = abstract.lmNumIntAttribute("abstractNumId") else { continue }
            var levels: [Int: OOXMLNumberingLevel] = [:]
            for child in abstract.children?.compactMap({ $0 as? XMLElement }) ?? []
                where child.lmNumLocalName == "lvl" {
                guard let level = child.lmNumIntAttribute("ilvl") else { continue }
                levels[level] = Self.readNumberingLevel(child, numID: -1, level: level)
            }
            abstractLevels[abstractID] = levels
        }

        var result: [OOXMLNumberingLevel] = []
        for node in try document.nodes(forXPath: "//*[local-name()='num']") {
            guard let instance = node as? XMLElement,
                  let numID = instance.lmNumIntAttribute("numId"),
                  let abstractID = instance.lmNumChild("abstractNumId")?.lmNumIntValue,
                  var levels = abstractLevels[abstractID] else { continue }
            for override in instance.children?.compactMap({ $0 as? XMLElement }) ?? []
                where override.lmNumLocalName == "lvlOverride" {
                guard let level = override.lmNumIntAttribute("ilvl") else { continue }
                if let replacement = override.lmNumChild("lvl") {
                    levels[level] = Self.readNumberingLevel(replacement, numID: numID, level: level)
                } else if let start = override.lmNumChild("startOverride")?.lmNumIntValue,
                          let source = levels[level] {
                    levels[level] = Self.copy(source, numID: numID, start: start)
                }
            }
            for level in levels.keys.sorted() {
                guard let source = levels[level] else { continue }
                result.append(Self.copy(source, numID: numID, start: source.start))
            }
        }
        var usedIDs = Set(result.map(\.numID))
        var nextID = (usedIDs.max() ?? 0) + 1
        let grouped = Dictionary(grouping: result, by: \.numID)
        let hasMultilevelNumbering = grouped.values.contains { levels in
            levels.filter { $0.numberFormat != "bullet" && $0.numberFormat != "none" }.count > 1
        }
        if !hasMultilevelNumbering {
            while usedIDs.contains(nextID) { nextID += 1 }
            result += Self.defaultNumberingLevels(numID: nextID, bullet: false)
            usedIDs.insert(nextID)
            nextID += 1
        }
        let hasBullets = result.contains { $0.numberFormat == "bullet" }
        if !hasBullets {
            while usedIDs.contains(nextID) { nextID += 1 }
            result += Self.defaultNumberingLevels(numID: nextID, bullet: true)
        }
        return OOXMLNumberingCatalog(levels: result)
    }

    private static func readNumberingLevel(
        _ element: XMLElement,
        numID: Int,
        level: Int
    ) -> OOXMLNumberingLevel {
        let properties = element.lmNumChild("pPr")
        let indentation = properties?.lmNumChild("ind")
        let tabs = properties?.lmNumChild("tabs")
        let tab = tabs?.children?.compactMap { $0 as? XMLElement }.first {
            $0.lmNumLocalName == "tab" && $0.lmNumAttribute("val") != "clear"
        }
        let runProperties = element.lmNumChild("rPr")
        let fonts = runProperties?.lmNumChild("rFonts")
        return OOXMLNumberingLevel(
            numID: numID,
            level: level,
            start: element.lmNumChild("start")?.lmNumIntValue ?? 1,
            numberFormat: element.lmNumChild("numFmt")?.lmNumAttribute("val") ?? "decimal",
            levelText: element.lmNumChild("lvlText")?.lmNumAttribute("val") ?? "%\(level + 1).",
            suffix: element.lmNumChild("suff")?.lmNumAttribute("val") ?? "tab",
            justification: element.lmNumChild("lvlJc")?.lmNumAttribute("val") ?? "left",
            leftIndentPoints: indentation?.lmNumTwips("left")
                ?? indentation?.lmNumTwips("start")
                ?? Double(level + 1) * 36,
            hangingIndentPoints: indentation?.lmNumTwips("hanging") ?? 18,
            tabPositionPoints: tab?.lmNumTwips("pos"),
            restartAfterLevel: element.lmNumChild("lvlRestart")?.lmNumIntValue,
            isLegal: element.lmNumChild("isLgl") != nil,
            bulletFontName: fonts?.lmNumAttribute("ascii")
                ?? fonts?.lmNumAttribute("hAnsi")
                ?? fonts?.lmNumAttribute("hint")
        )
    }

    private static func copy(
        _ source: OOXMLNumberingLevel,
        numID: Int,
        start: Int
    ) -> OOXMLNumberingLevel {
        OOXMLNumberingLevel(
            numID: numID,
            level: source.level,
            start: start,
            numberFormat: source.numberFormat,
            levelText: source.levelText,
            suffix: source.suffix,
            justification: source.justification,
            leftIndentPoints: source.leftIndentPoints,
            hangingIndentPoints: source.hangingIndentPoints,
            tabPositionPoints: source.tabPositionPoints,
            restartAfterLevel: source.restartAfterLevel,
            isLegal: source.isLegal,
            bulletFontName: source.bulletFontName
        )
    }

    private static func defaultNumberingLevels(numID: Int, bullet: Bool) -> [OOXMLNumberingLevel] {
        let formats = ["decimal", "lowerLetter", "lowerRoman"]
        let bullets = ["•", "◦", "▪"]
        return (0...8).map { level in
            let left = Double(level + 1) * 36
            let levelText: String
            if bullet {
                levelText = bullets[level % bullets.count]
            } else {
                levelText = (0...level).map { "%\($0 + 1)" }.joined(separator: ".") + "."
            }
            return OOXMLNumberingLevel(
                numID: numID,
                level: level,
                start: 1,
                numberFormat: bullet ? "bullet" : formats[level % formats.count],
                levelText: levelText,
                suffix: "tab",
                justification: "left",
                leftIndentPoints: left,
                hangingIndentPoints: 18,
                tabPositionPoints: left,
                restartAfterLevel: level == 0 ? nil : level,
                bulletFontName: bullet ? "Symbol" : nil
            )
        }
    }
}

extension OOXMLPackage {
    static func materializeNumberingDefinitions(
        in parts: inout [String: Data],
        edited: OOXMLEditorSnapshot,
        catalog: OOXMLNumberingCatalog
    ) throws {
        let referencedIDs = Set(edited.paragraphs.compactMap { paragraph in
            paragraph.style.numberingID.flatMap { $0 > 0 ? $0 : nil }
        })
        guard !referencedIDs.isEmpty else { return }

        let numberingDocument: XMLDocument
        let root: XMLElement
        if let data = parts["word/numbering.xml"] {
            numberingDocument = try XMLDocument(data: data, options: [.nodePreserveAll])
            guard let existingRoot = numberingDocument.rootElement() else { return }
            root = existingRoot
        } else {
            root = XMLElement(name: "w:numbering")
            root.addAttribute(XMLNode.attribute(
                withName: "xmlns:w",
                stringValue: "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
            ) as! XMLNode)
            numberingDocument = XMLDocument(rootElement: root)
        }

        let persistedIDs = Set(try numberingDocument.nodes(forXPath: "//*[local-name()='num']")
            .compactMap { ($0 as? XMLElement)?.lmNumIntAttribute("numId") })
        let missingIDs = referencedIDs.subtracting(persistedIDs).sorted()
        guard !missingIDs.isEmpty else { return }
        var nextAbstractID = (try numberingDocument.nodes(forXPath: "//*[local-name()='abstractNum']")
            .compactMap { ($0 as? XMLElement)?.lmNumIntAttribute("abstractNumId") }
            .max() ?? -1) + 1

        for numID in missingIDs {
            let definitions = catalog.levels.filter { $0.numID == numID }.sorted { $0.level < $1.level }
            guard !definitions.isEmpty else { continue }
            let abstract = XMLElement(name: "w:abstractNum")
            abstract.lmNumSetAttribute("abstractNumId", String(nextAbstractID))
            let multi = XMLElement(name: "w:multiLevelType")
            multi.lmNumSetAttribute("val", "multilevel")
            abstract.addChild(multi)
            for definition in definitions {
                let level = XMLElement(name: "w:lvl")
                level.lmNumSetAttribute("ilvl", String(definition.level))
                level.lmNumAddValueElement("w:start", String(definition.start))
                level.lmNumAddValueElement("w:numFmt", definition.numberFormat)
                level.lmNumAddValueElement("w:lvlText", definition.levelText)
                level.lmNumAddValueElement("w:suff", definition.suffix)
                level.lmNumAddValueElement("w:lvlJc", definition.justification)
                if let restart = definition.restartAfterLevel {
                    level.lmNumAddValueElement("w:lvlRestart", String(restart))
                }
                if definition.isLegal { level.addChild(XMLElement(name: "w:isLgl")) }
                let paragraph = XMLElement(name: "w:pPr")
                if let tabPosition = definition.tabPositionPoints {
                    let tabs = XMLElement(name: "w:tabs")
                    let tab = XMLElement(name: "w:tab")
                    tab.lmNumSetAttribute("val", "num")
                    tab.lmNumSetAttribute("pos", String(Int((tabPosition * 20).rounded())))
                    tabs.addChild(tab)
                    paragraph.addChild(tabs)
                }
                let indentation = XMLElement(name: "w:ind")
                indentation.lmNumSetAttribute("left", String(Int((definition.leftIndentPoints * 20).rounded())))
                indentation.lmNumSetAttribute("hanging", String(Int((definition.hangingIndentPoints * 20).rounded())))
                paragraph.addChild(indentation)
                level.addChild(paragraph)
                if let font = definition.bulletFontName {
                    let run = XMLElement(name: "w:rPr")
                    let fonts = XMLElement(name: "w:rFonts")
                    fonts.lmNumSetAttribute("ascii", font)
                    fonts.lmNumSetAttribute("hAnsi", font)
                    run.addChild(fonts)
                    level.addChild(run)
                }
                abstract.addChild(level)
            }
            root.addChild(abstract)
            let instance = XMLElement(name: "w:num")
            instance.lmNumSetAttribute("numId", String(numID))
            instance.lmNumAddValueElement("w:abstractNumId", String(nextAbstractID))
            root.addChild(instance)
            nextAbstractID += 1
        }
        parts["word/numbering.xml"] = numberingDocument.xmlData(options: [.nodePreserveAll])
        try ensureNumberingRelationship(in: &parts)
        try ensureNumberingContentType(in: &parts)
    }

    private static func ensureNumberingRelationship(in parts: inout [String: Data]) throws {
        let path = "word/_rels/document.xml.rels"
        let document: XMLDocument
        let root: XMLElement
        if let data = parts[path] {
            document = try XMLDocument(data: data, options: [.nodePreserveAll])
            guard let existingRoot = document.rootElement() else { return }
            root = existingRoot
        } else {
            root = XMLElement(name: "Relationships")
            root.addAttribute(XMLNode.attribute(
                withName: "xmlns",
                stringValue: "http://schemas.openxmlformats.org/package/2006/relationships"
            ) as! XMLNode)
            document = XMLDocument(rootElement: root)
        }
        let relationships = try document.nodes(forXPath: "//*[local-name()='Relationship']")
            .compactMap { $0 as? XMLElement }
        if relationships.contains(where: {
            $0.lmNumAttribute("Type")?.hasSuffix("/numbering") == true
        }) { return }
        let usedIDs = Set(relationships.compactMap { $0.lmNumAttribute("Id") })
        var ordinal = 1
        while usedIDs.contains("rId\(ordinal)") { ordinal += 1 }
        let relationship = XMLElement(name: "Relationship")
        relationship.lmNumSetPlainAttribute("Id", "rId\(ordinal)")
        relationship.lmNumSetPlainAttribute(
            "Type",
            "http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering"
        )
        relationship.lmNumSetPlainAttribute("Target", "numbering.xml")
        root.addChild(relationship)
        parts[path] = document.xmlData(options: [.nodePreserveAll])
    }

    private static func ensureNumberingContentType(in parts: inout [String: Data]) throws {
        let path = "[Content_Types].xml"
        let document: XMLDocument
        let root: XMLElement
        if let data = parts[path] {
            document = try XMLDocument(data: data, options: [.nodePreserveAll])
            guard let existingRoot = document.rootElement() else { return }
            root = existingRoot
        } else {
            root = XMLElement(name: "Types")
            root.addAttribute(XMLNode.attribute(
                withName: "xmlns",
                stringValue: "http://schemas.openxmlformats.org/package/2006/content-types"
            ) as! XMLNode)
            document = XMLDocument(rootElement: root)
        }
        let overrides = try document.nodes(forXPath: "//*[local-name()='Override']")
            .compactMap { $0 as? XMLElement }
        if overrides.contains(where: { $0.lmNumAttribute("PartName") == "/word/numbering.xml" }) {
            return
        }
        let override = XMLElement(name: "Override")
        override.lmNumSetPlainAttribute("PartName", "/word/numbering.xml")
        override.lmNumSetPlainAttribute(
            "ContentType",
            "application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml"
        )
        root.addChild(override)
        parts[path] = document.xmlData(options: [.nodePreserveAll])
    }
}

enum OOXMLNumberingProjection {
    private struct StyleReference {
        let basedOn: String?
        let reference: OOXMLNumberingReference?
    }

    static func apply(
        catalog: OOXMLNumberingCatalog,
        parts: [String: Data],
        to value: NSMutableAttributedString,
        expectedParagraphs: [String]
    ) throws {
        guard !catalog.levels.isEmpty,
              let data = parts[OOXMLPackage.mainDocumentPath] else { return }
        let document = try XMLDocument(data: data, options: [.nodePreserveAll])
        let paragraphs = try document.nodes(forXPath: "//*[local-name()='body']//*[local-name()='p']")
            .compactMap { $0 as? XMLElement }
        let ranges = paragraphRanges(in: value.string)
        guard paragraphs.count == expectedParagraphs.count, ranges.count == paragraphs.count else { return }
        let styles = try styleReferences(parts["word/styles.xml"])

        for index in paragraphs.indices {
            let properties = paragraphs[index].lmNumChild("pPr")
            let direct = reference(properties?.lmNumChild("numPr"))
            let styleID = properties?.lmNumChild("pStyle")?.lmNumAttribute("val")
            let inherited = styleID.flatMap { resolvedStyleReference($0, styles: styles, visited: []) }
            guard let reference = direct ?? inherited,
                  ranges[index].length > 0 else { continue }
            let range = ranges[index]
            value.addAttribute(.ooxmlNumberingID, value: reference.numID, range: range)
            value.addAttribute(.ooxmlNumberingLevel, value: reference.level, range: range)
            guard reference.numID != 0,
                  let level = catalog.definition(numID: reference.numID, level: reference.level) else {
                continue
            }

            let existing = value.attribute(.paragraphStyle, at: range.location, effectiveRange: nil)
                as? NSParagraphStyle
            let style = (existing?.mutableCopy() as? NSMutableParagraphStyle)
                ?? NSMutableParagraphStyle()
            if properties?.lmNumChild("ind") == nil {
                style.headIndent = level.leftIndentPoints
                // The marker is drawn outside TextKit. Body text starts at the
                // list tab/head indent instead of occupying the hanging area.
                style.firstLineHeadIndent = level.leftIndentPoints
            }
            if let tab = level.tabPositionPoints,
               !style.tabStops.contains(where: { abs($0.location - tab) < 0.01 }) {
                style.addTabStop(NSTextTab(textAlignment: .left, location: tab, options: [:]))
            }
            value.addAttribute(.paragraphStyle, value: style, range: range)
        }
    }

    private static func styleReferences(_ data: Data?) throws -> [String: StyleReference] {
        guard let data else { return [:] }
        let document = try XMLDocument(data: data, options: [.nodePreserveAll])
        var result: [String: StyleReference] = [:]
        for node in try document.nodes(forXPath: "//*[local-name()='style']") {
            guard let style = node as? XMLElement,
                  style.lmNumAttribute("type") == "paragraph",
                  let identifier = style.lmNumAttribute("styleId") else { continue }
            result[identifier] = StyleReference(
                basedOn: style.lmNumChild("basedOn")?.lmNumAttribute("val"),
                reference: reference(style.lmNumChild("pPr")?.lmNumChild("numPr"))
            )
        }
        return result
    }

    private static func resolvedStyleReference(
        _ identifier: String,
        styles: [String: StyleReference],
        visited: Set<String>
    ) -> OOXMLNumberingReference? {
        guard !visited.contains(identifier), let style = styles[identifier] else { return nil }
        if let reference = style.reference { return reference }
        var visited = visited
        visited.insert(identifier)
        return style.basedOn.flatMap { resolvedStyleReference($0, styles: styles, visited: visited) }
    }

    private static func reference(_ properties: XMLElement?) -> OOXMLNumberingReference? {
        guard let numID = properties?.lmNumChild("numId")?.lmNumIntValue else { return nil }
        return OOXMLNumberingReference(
            numID: numID,
            level: properties?.lmNumChild("ilvl")?.lmNumIntValue ?? 0
        )
    }

    private static func paragraphRanges(in text: String) -> [NSRange] {
        let source = text as NSString
        guard source.length > 0 else { return [NSRange(location: 0, length: 0)] }
        var result: [NSRange] = []
        var location = 0
        while location < source.length {
            let range = source.paragraphRange(for: NSRange(location: location, length: 0))
            result.append(range)
            location = NSMaxRange(range)
        }
        return result
    }
}

private extension XMLNode {
    var lmNumLocalName: String? { localName ?? name?.split(separator: ":").last.map(String.init) }
}

private extension XMLElement {
    func lmNumChild(_ localName: String) -> XMLElement? {
        children?.compactMap { $0 as? XMLElement }.first { $0.lmNumLocalName == localName }
    }

    func lmNumAttribute(_ localName: String) -> String? {
        attributes?.first { $0.lmNumLocalName == localName }?.stringValue
    }

    func lmNumIntAttribute(_ localName: String) -> Int? { lmNumAttribute(localName).flatMap(Int.init) }
    var lmNumIntValue: Int? { lmNumAttribute("val").flatMap(Int.init) }
    func lmNumTwips(_ localName: String) -> Double? {
        lmNumAttribute(localName).flatMap(Double.init).map { $0 / 20 }
    }

    func lmNumSetAttribute(_ localName: String, _ value: String) {
        if let existing = attributes?.first(where: { $0.lmNumLocalName == localName }) {
            existing.stringValue = value
        } else {
            addAttribute(XMLNode.attribute(withName: "w:\(localName)", stringValue: value) as! XMLNode)
        }
    }

    func lmNumSetPlainAttribute(_ name: String, _ value: String) {
        if let existing = attribute(forName: name) {
            existing.stringValue = value
        } else {
            addAttribute(XMLNode.attribute(withName: name, stringValue: value) as! XMLNode)
        }
    }

    func lmNumAddValueElement(_ qualifiedName: String, _ value: String) {
        let element = XMLElement(name: qualifiedName)
        element.lmNumSetAttribute("val", value)
        addChild(element)
    }
}
#endif
