#if os(macOS)
import AppKit
import Foundation

public struct OOXMLPenaltyCalculation: Identifiable, Equatable, Sendable {
    public struct Field: Identifiable, Equatable, Sendable {
        public let key: String
        public let label: String
        public let text: String
        public let copiesDiffer: Bool
        public var id: String { key }
    }

    public let group: String
    public let fields: [Field]
    public var id: String { group }
    public var title: String { fields.first?.text.nonEmpty ?? "Расчёт пеней" }
}

public enum OOXMLPenaltyCalculationError: LocalizedError {
    case unsupportedDocument, protectedDestination, noSupportedCalculation, unsupportedCalculation
    case invalidValue, stale
    public var errorDescription: String? {
        switch self {
        case .unsupportedDocument: "Для прототипа нужен редактируемый одноколоночный DOCX."
        case .protectedDestination: "Поставьте курсор в обычный абзац вне таблицы и существующего расчёта."
        case .noSupportedCalculation: "В документе нет поддерживаемых блоков расчёта пеней."
        case .unsupportedCalculation: "Структура выбранного расчёта не подтверждена. Документ не изменён."
        case .invalidValue: "Допустимы однострочные значения длиной до 200 символов."
        case .stale: "Документ изменился. Откройте «Значения расчёта» заново."
        }
    }
}

public extension NSAttributedString.Key {
    /// This paragraph owns protected calculation content; link updates go
    /// through the specialized atomic writer, not through TextKit formatting.
    static let ooxmlPenaltyParagraph = NSAttributedString.Key("ooxmlPenaltyParagraph")

    /// Exact authored plain-run text adjacent to a calculation, not inside
    /// any content control. This marker grants inline styling only; it
    /// must never bypass the containing paragraph's text/structure guard.
    static let ooxmlPenaltyInlineStyleSafe = NSAttributedString.Key("ooxmlPenaltyInlineStyleSafe")
}

public extension OOXMLPackage {
    func penaltyCalculations() throws -> [OOXMLPenaltyCalculation] {
        let inventory = try PenaltyML.Inventory(parts: parts)
        return inventory.groups.map { $0.descriptor }
    }

    /// Sets only explicitly supplied fields on the exact, recognized group.
    /// Even a divergent pair is never unified by reading or opening a panel.
    func settingPenaltyCalculation(group: String, values: [String: String]) throws -> Data {
        guard !values.isEmpty else { return originalData }
        guard values.allSatisfy({ PenaltyML.slots[$0.key] != nil && PenaltyML.allowedValue($0.value) })
        else { throw OOXMLPenaltyCalculationError.invalidValue }
        let inventory = try PenaltyML.Inventory(parts: parts)
        guard let chosen = inventory.groups.first(where: { $0.descriptor.group == group }) else {
            throw OOXMLPenaltyCalculationError.unsupportedCalculation
        }
        let desired = values.mapValues(PenaltyML.visibleValue)
        let changed = chosen.items.filter { item in
            desired[item.key].map { !PenaltyML.same($0, item.text) || item.placeholder != nil } ?? false
        }
        guard !changed.isEmpty else { return originalData }
        try OOXMLDocumentXML.materializeLiteralSpaceNodes(in: inventory.xml)
        // Space-only leaves may have been reified. Resolve the one run's leaf
        // again inside its unchanged owner instead of reusing stale DOM nodes.
        for item in changed {
            guard let property = PenaltyML.child(item.node, "sdtPr"),
                  let content = PenaltyML.child(item.node, "sdtContent"),
                  let run = PenaltyML.child(content, "r"),
                  let leaf = PenaltyML.child(run, "t"),
                  let value = desired[item.key]
            else { throw OOXMLPenaltyCalculationError.unsupportedCalculation }
            let replacement = PenaltyML.text(value)
            run.replaceChild(at: leaf.index, with: replacement)
            if let placeholder = item.placeholder, placeholder.parent === property { placeholder.detach() }
        }

        let data = try dataByUpdatingParts(updating: [Self.mainDocumentPath: inventory.xml.xmlData(options: [.nodePreserveAll])])
        let package = try OOXMLPackage(data: data)
        let rewritten = try PenaltyML.Inventory(parts: package.parts)
        guard let updated = rewritten.groups.first(where: { $0.descriptor.group == group }),
              rewritten.groups.count == inventory.groups.count,
              updated.items.map(\.id) == chosen.items.map(\.id),
              rewritten.otherControlSignature(excluding: group) == inventory.otherControlSignature(excluding: group),
              zip(updated.items, chosen.items).allSatisfy({ current, original in
                  if let value = desired[current.key] { return PenaltyML.same(current.text, value) && current.placeholder == nil }
                  return PenaltyML.same(current.text, original.text)
              }) else { throw OOXMLPenaltyCalculationError.unsupportedCalculation }
        return data
    }

    /// Inserts real inline WordprocessingML content controls and a native table
    /// as one validated edit, splitting only an ordinary, verified paragraph.
    func insertingPenaltyCalculation(at location: Int, editorText: String)
        throws -> (data: Data, group: String, caret: Int) {
        let failure = OOXMLPenaltyCalculationError.protectedDestination
        let layout = try documentLayout()
        guard layout.sections.count == 1, layout.primaryPageLayout.resolvedColumns.count == 1,
              let width = layout.primaryPageLayout.resolvedColumns.first?.widthPoints,
              width.isFinite, (130...1000).contains(width) else {
            throw OOXMLPenaltyCalculationError.unsupportedDocument
        }
        let inventory = try PenaltyML.Inventory(parts: parts)
        let current = OOXMLDocumentXML.editorParagraphTexts(editorText)
        let baseline = try OOXMLDocumentXML(data: inventory.main).paragraphTexts
        guard current.count == inventory.paragraphs.count, PenaltyML.same(current, baseline),
              let last = current.last, location >= 0 else { throw failure }
        let end = current.dropLast().reduce(last.utf16.count) { $0 + $1.utf16.count + 1 }
        guard location <= end || (location == end + 1 && editorText.utf16.last == 10) else { throw failure }
        let cut = min(location, end)
        var head = 0
        guard let index = current.firstIndex(where: { value in
            if cut <= head + value.utf16.count { return true }
            head += value.utf16.count + 1
            return false
        }) else { throw failure }
        let anchor = inventory.paragraphs[index]
        let literal = current[index] as NSString
        let offset = cut - head
        guard anchor.parent === inventory.body, anchor.uri == PenaltyML.word,
              offset == literal.length || literal.rangeOfComposedCharacterSequence(at: offset).location == offset,
              PenaltyML.outsideCrossParagraphFields(anchor, in: inventory.body) else { throw failure }

        var number = 1
        while inventory.usedGroups.contains("p\(number)") { number += 1 }
        let group = "p\(number)"
        var ids = inventory.usedIDs
        var next = 1_000_001
        func newID() -> Int {
            while ids.contains(next) { next += 1 }
            defer { next += 1 }
            ids.insert(next)
            return next
        }
        let new = PenaltyML.template(group: group, width: Int((width * 20).rounded()), newID: newID)
        try OOXMLDocumentXML.materializeLiteralSpaceNodes(in: inventory.xml)
        guard let split = try? SectionBreakXML.split(anchor, at: offset, literal: literal, word: PenaltyML.word)
        else { throw failure }
        let insertAt = split.right.index
        for (i, element) in new.nodes.enumerated() { inventory.body.insertChild(element, at: insertAt + i) }
        var projection: [String] = []
        if offset == 0 { split.left.detach() }
        else { projection.append(literal.substring(to: offset)) }
        let caret = head + projection.reduce(0) { $0 + $1.utf16.count + 1 }
        projection += new.paragraphs

        let after = (inventory.body.children ?? []).dropFirst(split.right.index + 1).compactMap { $0 as? XMLElement }
        let nextBlock = after.first(where: { $0.localName != "sectPr" || $0.uri != PenaltyML.word })
        // Keep a following paragraph when terminal or bordering another table
        // (Word may otherwise merge two consecutive default-style tables).
        if offset < literal.length || literal.length == 0 || nextBlock?.localName != "p" {
            projection.append(literal.substring(from: offset))
        } else { split.right.detach() }
        var expected = baseline
        expected.replaceSubrange(index...index, with: projection)
        let main = inventory.xml.xmlData(options: [.nodePreserveAll])
        guard PenaltyML.same(try OOXMLDocumentXML(data: main).paragraphTexts, expected) else { throw failure }
        let data = try dataByUpdatingParts(updating: [Self.mainDocumentPath: main])
        let package = try OOXMLPackage(data: data)
        let witness = try PenaltyML.Inventory(parts: package.parts)
        let oldTableCount = try tableCatalog().tables.count
        let newTables = try package.tableCatalog().tables
        guard witness.groups.count == inventory.groups.count + 1,
              witness.groups.contains(where: { $0.descriptor.group == group }),
              witness.otherControlSignature(excluding: group) == inventory.otherControlSignature(excluding: group),
              newTables.count == oldTableCount + 1 else { throw failure }
        return (data, group, caret)
    }
}

enum PenaltyML {
    static let word = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    static let strict = "http://purl.oclc.org/ooxml/wordprocessingml/main"
    static let prefix = "lawmatic.penalty."
    static let orderedKeys = ["title", "debt", "rate", "from", "to", "days", "penalty"]
    static let slots = [
        "title": "Заголовок", "debt": "Сумма долга", "rate": "Ставка",
        "from": "Дата начала", "to": "Дата окончания", "days": "Дней просрочки", "penalty": "Сумма пеней",
    ]

    struct Item {
        let node: XMLElement
        let paragraph: XMLElement
        let id: Int
        let key: String
        let text: String
        let placeholder: XMLElement?
        var value: String { placeholder == nil ? text : "" }
    }

    struct Group {
        let descriptor: OOXMLPenaltyCalculation
        let items: [Item]
    }

    struct Inventory {
        let main: Data
        let xml: XMLDocument
        let body: XMLElement
        let paragraphs: [XMLElement]
        let usedGroups: Set<String>
        let usedIDs: Set<Int>
        let groups: [Group]
        private let signatures: [(group: String?, xml: String)]

        init(parts: [String: Data]) throws {
            let failure = OOXMLPenaltyCalculationError.unsupportedDocument
            guard let main = parts[OOXMLPackage.mainDocumentPath], main.count <= 8 * 1024 * 1024 else { throw failure }
            self.main = main
            let xml = try PenaltyML.parse(main)
            guard let root = xml.rootElement(), root.uri == word,
                  root.resolveNamespace(forName: "w:p")?.stringValue == word,
                  let body = child(root, "body") else { throw failure }
            self.xml = xml
            self.body = body
            paragraphs = try body.nodes(forXPath: ".//*[local-name()='p']").compactMap { $0 as? XMLElement }

            let own = try PenaltyML.controls(in: xml)
            var otherStoryGroups = Set<String>()
            var ids: [Int: Int] = [:]
            var groupsByName: [String: [(node: XMLElement, key: String)]] = [:]
            var used = Set<String>()
            var signatures: [(String?, String)] = []
            for control in own {
                if let id = controlID(control) { ids[id, default: 0] += 1 }
                let raw = rawTag(control)
                let tag = raw.flatMap(parseTag)
                signatures.append((tag?.group, signature(control)))
                if let tag {
                    used.insert(tag.group)
                    groupsByName[tag.group, default: []].append((control, tag.key))
                }
            }

            // The Word ID namespace and group-name convention span stories.
            // Resolve no external relationships; these are only local OPC XML.
            for (path, data) in parts where isOtherStory(path) {
                guard data.count <= 8 * 1024 * 1024 else { throw failure }
                let story = try PenaltyML.parse(data)
                for control in try PenaltyML.controls(in: story) {
                    if let id = controlID(control) { ids[id, default: 0] += 1 }
                    if let tag = rawTag(control).flatMap(parseTag) {
                        used.insert(tag.group)
                        otherStoryGroups.insert(tag.group)
                    }
                }
            }
            usedIDs = Set(ids.keys)
            usedGroups = used
            self.signatures = signatures
            let order = elements(body)
            let supported = groupsByName.compactMap { name, raw -> (Int, Group)? in
                guard !otherStoryGroups.contains(name), raw.count == 13 else { return nil }
                let items = raw.compactMap { readItem($0.node, key: $0.key) }
                guard items.count == raw.count, items.allSatisfy({ ids[$0.id] == 1 }),
                      let position = validateScope(items, body: body, order: order) else { return nil }
                let fields = orderedKeys.compactMap { key -> OOXMLPenaltyCalculation.Field? in
                    let matches = items.filter { $0.key == key }
                    guard let first = matches.first, let label = slots[key] else { return nil }
                    let divergent = matches.dropFirst().contains { !same(first.value, $0.value) }
                    return .init(key: key, label: label, text: first.value, copiesDiffer: divergent)
                }
                return (position, Group(descriptor: OOXMLPenaltyCalculation(group: name, fields: fields), items: items))
            }
            groups = supported.sorted { $0.0 < $1.0 }.map { $0.1 }
        }

        func otherControlSignature(excluding group: String) -> [String] {
            signatures.compactMap { $0.group == group ? nil : $0.xml }
        }
    }

    static func parse(_ data: Data) throws -> XMLDocument {
        let xml = try XMLDocument(data: data, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
        guard xml.dtd == nil else { throw OOXMLPenaltyCalculationError.unsupportedDocument }
        return xml
    }

    static func controls(in xml: XMLDocument) throws -> [XMLElement] {
        try xml.nodes(forXPath: "//*[local-name()='sdt']").compactMap { node in
            guard let node = node as? XMLElement, node.uri == word || node.uri == strict else { return nil }
            return node
        }
    }

    static func signature(_ node: XMLElement) -> String {
        // Foundation XML serialization can omit a latent whitespace-only
        // leaf; spell it explicitly in the control signature before comparison.
        func walk(_ item: XMLNode) -> String {
            guard let element = item as? XMLElement else { return item.xmlString }
            let attributes = (element.attributes ?? []).map { ($0.name ?? "") + "=" + ($0.stringValue ?? "") }.sorted()
            let content = element.localName == "t" ? OOXMLDocumentXML.literalWordText(in: element)
                : (element.children ?? []).map(walk).joined()
            return "\(element.name ?? ""){\(attributes.joined(separator: "|"))}:\(content)\u{001f}"
        }
        return walk(node)
    }

    static func isOtherStory(_ path: String) -> Bool {
        guard path.hasPrefix("word/"), path.hasSuffix(".xml") else { return false }
        let filename = String(path.dropFirst(5))
        guard !filename.contains("/") else { return false }
        return ["header", "footer", "comments", "footnotes", "endnotes"].contains { filename.hasPrefix($0) }
    }

    static func parseTag(_ raw: String) -> (group: String, key: String)? {
        guard raw.hasPrefix(prefix) else { return nil }
        let parts = raw.dropFirst(prefix.count).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ field in
            (1...32).contains(field.utf8.count) && field.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
            }
        }) else { return nil }
        return (String(parts[0]), String(parts[1]))
    }

    static func rawTag(_ sdt: XMLElement) -> String? { child(sdt, "sdtPr").flatMap { child($0, "tag") }.flatMap { attr($0, "val") } }
    static func controlID(_ sdt: XMLElement) -> Int? {
        guard let raw = child(sdt, "sdtPr").flatMap({ child($0, "id") }).flatMap({ attr($0, "val") }),
              let id = Int32(raw) else { return nil }
        return Int(id)
    }

    static func containsTag(_ node: XMLElement) -> Bool {
        if node.localName == "sdt", rawTag(node)?.hasPrefix(prefix) == true { return true }
        return elements(node).contains(where: containsTag)
    }

    /// The optional note lies inside the top-level Wordcraft block. Do not
    /// turn its seam into a new table/section and detach the group topology.
    static func protectsSeam(_ paragraph: XMLElement) -> Bool {
        if protects(paragraph) { return true }
        guard let body = paragraph.parent as? XMLElement, body.localName == "body" else { return false }
        let siblings = elements(body)
        guard let index = siblings.firstIndex(where: { $0 === paragraph }), index > 0, index + 1 < siblings.count,
              siblings[index - 1].localName == "p", siblings[index + 1].localName == "tbl",
              containsTag(siblings[index - 1]), containsTag(siblings[index + 1]) else { return false }
        let leading = Set(elements(siblings[index - 1]).compactMap { rawTag($0).flatMap(parseTag)?.group })
        guard !leading.isEmpty else { return false }
        func hasGroup(_ node: XMLElement) -> Bool {
            if let group = rawTag(node).flatMap(parseTag)?.group, leading.contains(group) { return true }
            return elements(node).contains(where: hasGroup)
        }
        return hasGroup(siblings[index + 1])
    }

    static func protects(_ paragraph: XMLElement) -> Bool {
        var ancestor = paragraph.parent as? XMLElement
        while let node = ancestor {
            if node.localName == "sdt", rawTag(node)?.hasPrefix(prefix) == true { return true }
            if node.localName == "body" { break }
            ancestor = node.parent as? XMLElement
        }
        return containsTag(paragraph)
    }

    static func readItem(_ sdt: XMLElement, key: String) -> Item? {
        guard slots[key] != nil, sdt.uri == word, (sdt.attributes ?? []).isEmpty,
              let p = sdt.parent as? XMLElement, p.uri == word, p.localName == "p",
              let id = controlID(sdt), let properties = child(sdt, "sdtPr"), let content = child(sdt, "sdtContent"),
              let sdtChildren = try? SectionBreakXML.nodes(sdt, word: word, allowed: ["sdtPr", "sdtEndPr", "sdtContent"]),
              Set(sdtChildren.compactMap(\.localName)).count == sdtChildren.count,
              let props = try? SectionBreakXML.nodes(properties, word: word, allowed: ["alias", "id", "tag", "text", "rPr", "placeholder", "showingPlcHdr"]),
              Set(props.compactMap(\.localName)).count == props.count,
              let type = child(properties, "text"), ["0","false","off",""].contains(attr(type, "multiLine") ?? ""),
              let runs = try? SectionBreakXML.nodes(content, word: word, allowed: ["r"]), runs.count == 1,
              let children = try? SectionBreakXML.nodes(runs[0], word: word, allowed: ["rPr","t"]),
              let leaf = children.last, leaf.localName == "t",
              children.count == 1 || (children.count == 2 && children[0].localName == "rPr"),
              (leaf.children ?? []).allSatisfy({ $0.kind == .text }),
              (leaf.attributes ?? []).allSatisfy({ $0.name == "xml:space" }) else { return nil }
        let plain = OOXMLDocumentXML.literalWordText(in: leaf)
        guard allowedValue(plain) else { return nil }
        let placeholder = child(properties, "showingPlcHdr").flatMap {
            ["0", "false", "off"].contains(attr($0, "val") ?? "") ? nil : $0
        }
        return Item(node: sdt, paragraph: p, id: id, key: key, text: plain, placeholder: placeholder)
    }

    static func validateScope(_ group: [Item], body: XMLElement, order: [XMLElement]) -> Int? {
        guard let title = group.first(where: { $0.key == "title" }), group.filter({ $0.key == "title" }).count == 1,
              title.paragraph.parent === body, let heading = order.firstIndex(where: { $0 === title.paragraph }) else { return nil }
        var prose: XMLElement?
        var table: XMLElement?
        for (index, key) in orderedKeys.dropFirst().enumerated() {
            let owners = group.filter { $0.key == key }
            guard owners.count == 2,
                  let inProse = owners.first(where: { $0.paragraph.parent === body }),
                  let inCell = owners.first(where: { $0.paragraph.parent !== body }),
                  child(inProse.paragraph, "pPr").map({ child($0, "sectPr") == nil }) ?? true,
                  let tc = inCell.paragraph.parent as? XMLElement, tc.uri == word, tc.localName == "tc",
                  let tr = tc.parent as? XMLElement, tr.uri == word, tr.localName == "tr",
                  let tbl = tr.parent as? XMLElement, tbl.uri == word, tbl.localName == "tbl", tbl.parent === body,
                  let grid = child(tbl, "tblGrid"), children(grid, "gridCol").count == 2 else { return nil }
            let rows = children(tbl, "tr"), cells = children(tr, "tc")
            guard rows.count == 7, rows[index + 1] === tr, cells.count == 2, cells[1] === tc,
                  children(tc, "p").count == 1 else { return nil }
            if let prose, prose !== inProse.paragraph { return nil }
            if let table, table !== tbl { return nil }
            prose = inProse.paragraph
            table = tbl
        }
        guard let prose, let table, let pIndex = order.firstIndex(where: { $0 === prose }),
              let tIndex = order.firstIndex(where: { $0 === table }),
              pIndex == heading + 1, (pIndex + 1...pIndex + 2).contains(tIndex) else { return nil }
        if tIndex == pIndex + 2 {
            let note = order[pIndex + 1]
            guard note.uri == word, note.localName == "p",
                  child(note, "pPr").map({ child($0, "sectPr") == nil }) ?? true else { return nil }
        }
        guard child(title.paragraph, "pPr").map({ child($0, "sectPr") == nil }) ?? true,
              [title.paragraph, prose, table].allSatisfy({ block in
                  outsideCrossParagraphFields(block, in: body) && !containsForeignFlow(block)
              }),
              children(title.paragraph, "sdt").count == 1, children(prose, "sdt").count == 6,
              children(table, "tr").allSatisfy({ row in
            children(row, "tc").count == 2 && children(row, "tc").allSatisfy { cell in
                let forbidden = ["gridSpan", "vMerge", "hMerge"]
                return child(cell, "tbl") == nil && (child(cell, "tcPr").map { pr in
                    forbidden.allSatisfy { child(pr, $0) == nil }
                } ?? true)
            }
        }) else { return nil }
        return heading
    }

    private static func containsForeignFlow(_ node: XMLElement) -> Bool {
        if node.uri == word,
           ["fldChar", "fldSimple", "instrText", "ins", "del", "moveFrom", "moveTo", "sectPr"].contains(node.localName ?? "") {
            return true
        }
        return elements(node).contains(where: containsForeignFlow)
    }

    static func outsideCrossParagraphFields(_ anchor: XMLElement, in body: XMLElement) -> Bool {
        var depth = 0, invalid = false
        func scan(_ node: XMLElement) {
            if node.uri == word, node.localName == "fldChar" {
                switch attr(node, "fldCharType") {
                case "begin": depth += 1
                case "end":
                    if depth == 0 { invalid = true } else { depth -= 1 }
                case "separate": if depth == 0 { invalid = true }
                default: invalid = true
                }
            }
            for child in elements(node) { scan(child) }
        }
        for element in elements(body) {
            if element === anchor { return depth == 0 && !invalid }
            scan(element)
        }
        return false
    }

    static func template(group: String, width: Int, newID: () -> Int) -> (nodes: [XMLElement], paragraphs: [String]) {
        func p(_ value: String, bold: Bool = false) -> XMLElement {
            let result = node("p")
            result.addChild(run(value, bold: bold))
            return result
        }
        func field(_ key: String, _ value: String = "—", bold: Bool = false) -> XMLElement {
            let control = node("sdt"), properties = node("sdtPr"), content = node("sdtContent")
            properties.addChild(node("alias", ["val": slots[key]!]))
            properties.addChild(node("id", ["val": String(newID())]))
            properties.addChild(node("tag", ["val": "\(prefix)\(group).\(key)"]))
            properties.addChild(node("text"))
            control.addChild(properties)
            content.addChild(run(value, bold: bold))
            control.addChild(content)
            return control
        }
        let title = "Расчёт пеней"
        let heading = node("p")
        heading.addChild(field("title", title, bold: true))
        let prose = node("p")
        let tokens = ["Задолженность: ", ". Ставка: ", ". Период с ", " по ", ", дней: ", ". Пени: "]
        for (key, prefix) in zip(orderedKeys.dropFirst(), tokens) {
            prose.addChild(run(prefix))
            prose.addChild(field(key))
        }
        prose.addChild(run("."))
        let note = "Значения вводятся вручную. Формула не применяется."
        let table = node("tbl"), properties = node("tblPr"), borders = node("tblBorders"), grid = node("tblGrid")
        properties.addChild(node("tblW", ["w": String(width), "type": "dxa"]))
        for edge in ["top","left","bottom","right","insideH","insideV"] {
            borders.addChild(node(edge, ["val": "single", "sz": "4", "color": "CCD8E4"]))
        }
        properties.addChild(borders)
        properties.addChild(node("tblLayout", ["type": "fixed"]))
        table.addChild(properties)
        let widths = [width * 46 / 100, width - width * 46 / 100]
        for column in widths { grid.addChild(node("gridCol", ["w": String(column)])) }
        table.addChild(grid)
        func addRow(_ first: XMLElement, _ last: XMLElement, header: Bool = false) {
            let row = node("tr")
            for (index, entry) in [first, last].enumerated() {
                let cell = node("tc"), pr = node("tcPr")
                pr.addChild(node("tcW", ["w": String(widths[index]), "type": "dxa"]))
                if header { pr.addChild(node("shd", ["val": "clear", "color": "auto", "fill": "ECF3FA"])) }
                cell.addChild(pr); cell.addChild(entry); row.addChild(cell)
            }
            table.addChild(row)
        }
        addRow(p("Показатель", bold: true), p("Значение", bold: true), header: true)
        var lines = [title, tokens.map { $0 + "—" }.joined() + ".", note, "Показатель", "Значение"]
        for key in orderedKeys.dropFirst() {
            let right = node("p")
            right.addChild(field(key))
            addRow(p(slots[key]!), right)
            lines += [slots[key]!, "—"]
        }
        return ([heading, prose, p(note), table], lines)
    }

    static func allowedValue(_ value: String) -> Bool {
        value.unicodeScalars.count <= 200 && !value.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
                || [0xfffc, 0xfffe, 0xffff].contains($0.value)
        }
    }
    static func visibleValue(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "—" : value }
    static func same(_ lhs: String, _ rhs: String) -> Bool { lhs.utf16.elementsEqual(rhs.utf16) }
    static func same(_ lhs: [String], _ rhs: [String]) -> Bool {
        lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { same($0.0, $0.1) }
    }
    static func elements(_ node: XMLElement) -> [XMLElement] { (node.children ?? []).compactMap { $0 as? XMLElement } }
    static func children(_ node: XMLElement, _ name: String) -> [XMLElement] {
        elements(node).filter { $0.localName == name && $0.uri == node.uri }
    }
    static func child(_ node: XMLElement, _ name: String) -> XMLElement? { children(node, name).first }
    static func attr(_ node: XMLElement, _ name: String) -> String? {
        (node.attributes ?? []).first { $0.localName == name && $0.uri == node.uri }?.stringValue
    }
    static func node(_ name: String, _ attributes: [String: String] = [:]) -> XMLElement {
        let value = XMLElement(name: "w:\(name)", uri: word)
        for key in attributes.keys.sorted() {
            value.addAttribute(XMLNode.attribute(withName: "w:\(key)", uri: word, stringValue: attributes[key]!) as! XMLNode)
        }
        return value
    }
    static func text(_ literal: String) -> XMLElement {
        let value = node("t")
        value.stringValue = literal
        if literal.first?.isWhitespace == true || literal.last?.isWhitespace == true {
            value.addAttribute(XMLNode.attribute(withName: "xml:space", stringValue: "preserve") as! XMLNode)
        }
        return value
    }
    static func run(_ value: String, bold: Bool) -> XMLElement {
        let r = node("r")
        if bold { let props = node("rPr"); props.addChild(node("b")); r.addChild(props) }
        r.addChild(text(value))
        return r
    }
    static func run(_ value: String) -> XMLElement { run(value, bold: false) }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
#endif
