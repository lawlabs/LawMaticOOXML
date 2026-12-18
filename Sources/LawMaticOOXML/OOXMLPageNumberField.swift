#if os(macOS)
import AppKit
import Foundation

/// A display-only range for a recognized PAGE field's cached result.
enum OOXMLPageNumberField {
    static func isArabicInstruction(_ value: String) -> Bool {
        let tokens = value.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" })
        guard tokens.first?.uppercased() == "PAGE", (tokens.count - 1).isMultiple(of: 2) else { return false }
        var switches = Set<String>()
        for index in stride(from: 1, to: tokens.count, by: 2) {
            let item = tokens[index + 1].uppercased()
            guard tokens[index] == "\\*", ["ARABIC", "MERGEFORMAT", "CHARFORMAT"].contains(item),
                  switches.insert(item).inserted else { return false }
        }
        return !(switches.contains("MERGEFORMAT") && switches.contains("CHARFORMAT"))
    }

    static func isLocked(_ field: XMLElement) -> Bool {
        guard let value = OOXMLPackage.headerFooterWordAttribute(field, "fldLock") else { return false }
        return !["false", "0", "off"].contains(value)
    }

    static func paragraphContainsOnlyClosedFields(_ paragraph: XMLElement) throws -> Bool {
        let controls = try paragraph.nodes(forXPath: ".//*[local-name()='fldChar']")
            .compactMap { $0 as? XMLElement }.filter { $0.uri == paragraph.uri }
        var depth = 0
        for control in controls {
            switch OOXMLPackage.headerFooterWordAttribute(control, "fldCharType") {
            case "begin": depth += 1
            case "end":
                guard depth > 0 else { return false }
                depth -= 1
            case "separate": if depth == 0 { return false }
            default: return false
            }
        }
        return depth == 0
    }

    /// The supported shape is one direct story paragraph, with no fields
    /// inside revisions, drawings, hyperlinks, or other fields. All other
    /// content is displayed using the existing cached-text projection.
    static func cachedResultGroups(in paragraph: XMLElement) -> [[XMLElement]] {
        guard let word = paragraph.uri else { return [] }
        func kids(_ element: XMLElement) -> [XMLElement] {
            (element.children ?? []).compactMap { $0 as? XMLElement }
        }
        func runItems(_ run: XMLElement) -> [XMLElement]? {
            guard run.uri == word, run.localName == "r" else { return nil }
            let children = kids(run)
            guard children.allSatisfy({ $0.uri == word }),
                  children.filter({ $0.localName == "rPr" }).count <= 1 else { return nil }
            return children.filter { $0.localName != "rPr" }
        }
        func fieldControl(_ unit: XMLElement) -> String? {
            guard unit.localName == "fldChar", unit.uri == word else { return nil }
            return OOXMLPackage.headerFooterWordAttribute(unit, "fldCharType")
        }
        func literalText(_ leaf: XMLElement) -> Bool {
            leaf.localName == "t" && leaf.uri == word && kids(leaf).isEmpty
        }
        func complex(_ elements: [XMLElement]) -> [XMLElement]? {
            let runs = elements.compactMap(runItems)
            guard runs.count == elements.count, runs.allSatisfy({ $0.count == 1 }) else { return nil }
            let units = runs.flatMap { $0 }
            guard units.count >= 5, let begin = units.first, let end = units.last,
                  fieldControl(begin) == "begin", !isLocked(begin),
                  fieldControl(end) == "end",
                  let split = units.firstIndex(where: { fieldControl($0) == "separate" }),
                  split > 1, split < units.count - 2 else { return nil }
            let instruction = units[1..<split]
            let cache = Array(units[(split + 1)..<(units.count - 1)])
            guard instruction.allSatisfy({ $0.localName == "instrText" && kids($0).isEmpty }),
                  isArabicInstruction(instruction.compactMap(\.stringValue).joined()),
                  cache.allSatisfy(literalText) else { return nil }
            return cache
        }

        var groups: [[XMLElement]] = []
        var complexElements: [XMLElement] = []
        var depth = 0
        for child in kids(paragraph) {
            let controls = kids(child).compactMap(fieldControl)
            if depth > 0 || !controls.isEmpty {
                if depth == 0 { complexElements.removeAll(keepingCapacity: true) }
                complexElements.append(child)
                for control in controls {
                    if control == "begin" { depth += 1 }
                    if control == "end" { depth = max(0, depth - 1) }
                }
                if depth == 0, let cache = complex(complexElements) { groups.append(cache) }
                continue
            }
            guard child.uri == word, child.localName == "fldSimple", !isLocked(child),
                  let instruction = OOXMLPackage.headerFooterWordAttribute(child, "instr"),
                  isArabicInstruction(instruction) else { continue }
            let runs = kids(child)
            let leaves = runs.compactMap(runItems)
            let cache = leaves.flatMap { $0 }
            guard !cache.isEmpty, leaves.count == runs.count, cache.allSatisfy(literalText) else { continue }
            groups.append(cache)
        }
        return groups
    }
}
#endif
