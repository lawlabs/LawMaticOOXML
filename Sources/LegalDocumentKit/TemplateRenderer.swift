import Foundation
import LawMaticOOXML

/// Сборка документа по шаблону DOCX.
///
/// Шаблон — обычный файл Word: юрист правит его в Word со всеми полями, шрифтами,
/// колонтитулами и таблицами, а в нужных местах ставит `{{…}}`. Движок трогает только
/// текст внутри `w:t` и структуру блоков; остальные части пакета переносятся как есть.
public struct TemplateRenderer: Sendable {
    public init() {}

    /// Части пакета, в которых ищем теги. Тело документа плюс колонтитулы.
    private static func isRenderable(part path: String) -> Bool {
        path == "word/document.xml"
            || path.range(of: #"^word/(header|footer)\d*\.xml$"#, options: .regularExpression) != nil
    }

    public func render(templateData: Data, source: DocumentDataSource) throws -> RenderResult {
        let package: OOXMLPackage
        do {
            package = try OOXMLPackage(data: templateData)
        } catch {
            throw TemplateError.notADocxPackage
        }

        var report = RenderReport()
        var updated: [String: Data] = [:]

        for (path, data) in package.parts where Self.isRenderable(part: path) {
            let document: XMLDocument
            do {
                document = try XMLDocument(data: data, options: [.nodePreserveAll])
            } catch {
                throw TemplateError.brokenPart(path)
            }
            guard let root = document.rootElement() else { continue }
            var scope = RenderScope(source: source)
            render(node: root, scope: &scope, report: &report)
            updated[path] = document.xmlData(options: [.nodePreserveAll])
        }

        return RenderResult(data: try package.dataByUpdatingParts(updating: updated), report: report)
    }

    // MARK: обход дерева

    /// Куда имеет смысл спускаться в поисках абзацев.
    private static let containers: Set<String> = [
        "document", "body", "tbl", "tr", "tc", "sdt", "sdtContent", "txbxContent", "hdr", "ftr"
    ]

    private func render(node: XMLElement, scope: inout RenderScope, report: inout RenderReport) {
        if node.localName == "p" {
            renderParagraph(node, scope: scope, report: &report)
            return
        }
        guard let name = node.localName, Self.containers.contains(name) else { return }
        renderChildren(of: node, scope: scope, report: &report)
    }

    /// Блочные конструкции живут на уровне соседних абзацев одного родителя —
    /// так устроены все блоки в рабочих шаблонах.
    private func renderChildren(of container: XMLElement, scope: RenderScope, report: inout RenderReport) {
        let children = (container.children ?? []).compactMap { $0 }
        var output: [XMLNode] = []
        var index = 0

        while index < children.count {
            guard let element = children[index] as? XMLElement else {
                output.append(children[index])
                index += 1
                continue
            }

            switch blockRole(of: element, report: &report) {
            case .eachStart(let setName):
                guard let end = matchingEnd(in: children, from: index, opening: .each, report: &report) else {
                    report.problems.append("не закрыт блок {{#каждый \(setName)}}")
                    index += 1
                    continue
                }
                let body = Array(children[(index + 1)..<end])
                output.append(contentsOf: repeated(body: body, setName: setName, scope: scope, report: &report))
                index = end + 1

            case .ifStart(let expression):
                guard let parts = ifParts(in: children, from: index, report: &report) else {
                    report.problems.append("не закрыт блок {{#если}}")
                    index += 1
                    continue
                }
                let taken = scope.evaluate(expression, report: &report)
                    ? Array(children[(index + 1)..<(parts.elseIndex ?? parts.endIndex)])
                    : parts.elseIndex.map { Array(children[($0 + 1)..<parts.endIndex]) } ?? []
                for node in taken {
                    if let child = node as? XMLElement {
                        var inner = scope
                        render(node: child, scope: &inner, report: &report)
                    }
                    output.append(node)
                }
                index = parts.endIndex + 1

            case .content:
                var inner = scope
                render(node: element, scope: &inner, report: &report)
                output.append(element)
                index += 1

            case .strayClose, .strayElse:
                index += 1
            }
        }

        for child in children { child.detach() }
        for node in output {
            node.detach()
            container.addChild(node)
        }
    }

    private func repeated(
        body: [XMLNode],
        setName: String,
        scope: RenderScope,
        report: inout RenderReport
    ) -> [XMLNode] {
        guard let rows = scope.source.rows(for: setName) else {
            report.missingRowSets.insert(setName)
            return []
        }
        if rows.isEmpty {
            report.emptyRowSets.insert(setName)
            return []
        }
        var output: [XMLNode] = []
        for (offset, row) in rows.enumerated() {
            var rowScope = scope.pushing(set: setName, row: row, number: offset + 1)
            for node in body {
                guard let copy = node.copy() as? XMLNode else { continue }
                if let element = copy as? XMLElement {
                    render(node: element, scope: &rowScope, report: &report)
                }
                output.append(copy)
            }
        }
        return output
    }

    // MARK: роли абзацев

    private enum BlockRole {
        case content
        case eachStart(String)
        case ifStart(Expression)
        case strayClose
        case strayElse
    }

    private enum Opening { case each, ifBlock }

    /// Тег, оставшийся в абзаце непарным, делает абзац маркером блока. Если все теги
    /// абзаца парны внутри него самого — это обычный абзац со строчными конструкциями.
    private func blockRole(of element: XMLElement, report: inout RenderReport) -> BlockRole {
        guard element.localName == "p" else { return .content }
        let slots = TextSlots(paragraph: element)
        guard slots.joined.contains("{{") else { return .content }
        var problems: [String] = []
        let tags = TemplateLexer.tags(in: slots.joined, problems: &problems).map(\.tag)
        report.problems.append(contentsOf: problems)

        var eachDepth = 0
        var ifDepth = 0
        for tag in tags {
            switch tag {
            case .eachStart(let name):
                if eachDepth == 0, isLastUnmatched(tags, opening: .each) { return .eachStart(name) }
                eachDepth += 1
            case .eachEnd:
                if eachDepth == 0 { return .strayClose }
                eachDepth -= 1
            case .ifStart(let expression):
                if ifDepth == 0, isLastUnmatched(tags, opening: .ifBlock) { return .ifStart(expression) }
                ifDepth += 1
            case .ifEnd:
                if ifDepth == 0 { return .strayClose }
                ifDepth -= 1
            case .elseBranch:
                if ifDepth == 0 { return .strayElse }
            case .value, .first:
                continue
            }
        }
        return .content
    }

    /// Открывающий тег считается блочным, если внутри этого же абзаца он не закрыт.
    private func isLastUnmatched(_ tags: [TemplateTag], opening: Opening) -> Bool {
        var depth = 0
        for tag in tags {
            switch (tag, opening) {
            case (.eachStart, .each), (.ifStart, .ifBlock): depth += 1
            case (.eachEnd, .each), (.ifEnd, .ifBlock): depth -= 1
            default: continue
            }
        }
        return depth > 0
    }

    private func matchingEnd(
        in children: [XMLNode],
        from start: Int,
        opening: Opening,
        report: inout RenderReport
    ) -> Int? {
        var depth = 0
        for index in (start + 1)..<children.count {
            guard let element = children[index] as? XMLElement else { continue }
            var ignored = RenderReport()
            switch blockRole(of: element, report: &ignored) {
            case .eachStart where opening == .each: depth += 1
            case .ifStart where opening == .ifBlock: depth += 1
            case .strayClose:
                if closes(element, opening: opening) {
                    if depth == 0 { return index }
                    depth -= 1
                }
            default: continue
            }
        }
        return nil
    }

    private func closes(_ element: XMLElement, opening: Opening) -> Bool {
        var problems: [String] = []
        let tags = TemplateLexer.tags(in: TextSlots(paragraph: element).joined, problems: &problems).map(\.tag)
        return tags.contains { tag in
            switch (tag, opening) {
            case (.eachEnd, .each), (.ifEnd, .ifBlock): return true
            default: return false
            }
        }
    }

    private func ifParts(
        in children: [XMLNode],
        from start: Int,
        report: inout RenderReport
    ) -> (elseIndex: Int?, endIndex: Int)? {
        guard let end = matchingEnd(in: children, from: start, opening: .ifBlock, report: &report) else { return nil }
        var elseIndex: Int?
        var depth = 0
        for index in (start + 1)..<end {
            guard let element = children[index] as? XMLElement else { continue }
            var ignored = RenderReport()
            switch blockRole(of: element, report: &ignored) {
            case .ifStart: depth += 1
            case .strayClose where closes(element, opening: .ifBlock): depth -= 1
            case .strayElse where depth == 0: if elseIndex == nil { elseIndex = index }
            default: continue
            }
        }
        return (elseIndex, end)
    }

    // MARK: абзац

    /// Подстановка значений и строчные `{{#если}}` внутри одного абзаца.
    private func renderParagraph(_ paragraph: XMLElement, scope: RenderScope, report: inout RenderReport) {
        var slots = TextSlots(paragraph: paragraph)
        guard slots.joined.contains("{{") else { return }

        var problems: [String] = []
        let matches = TemplateLexer.tags(in: slots.joined, problems: &problems)
        report.problems.append(contentsOf: problems)
        guard !matches.isEmpty else { return }

        var edits: [TextSlots.Edit] = []
        var index = 0
        while index < matches.count {
            let match = matches[index]
            switch match.tag {
            case .value(let path, let filters):
                var value = scope.value(for: path, report: &report) ?? .empty
                for filter in filters {
                    value = Filters.apply(filter, to: value, report: &report)
                }
                edits.append(slots.edit(match.range, with: value.plainText))
                index += 1

            case .first:
                edits.append(slots.edit(match.range, with: ""))
                index += 1

            case .ifStart(let expression):
                let inline = inlineIf(matches, from: index)
                guard let inline else {
                    edits.append(slots.edit(match.range, with: ""))
                    index += 1
                    continue
                }
                if scope.evaluate(expression, report: &report) {
                    edits.append(slots.edit(match.range, with: ""))
                    if let elseIndex = inline.elseIndex {
                        // Ветка «иначе» вырезается целиком, вместе со своим маркером.
                        edits.append(slots.edit(
                            matches[elseIndex].range.lowerBound..<matches[inline.endIndex].range.upperBound,
                            with: ""
                        ))
                        index += 1
                        continue
                    }
                    edits.append(slots.edit(matches[inline.endIndex].range, with: ""))
                    index += 1
                } else {
                    let bodyEnd = inline.elseIndex ?? inline.endIndex
                    edits.append(slots.edit(
                        match.range.lowerBound..<matches[bodyEnd].range.upperBound,
                        with: ""
                    ))
                    if inline.elseIndex != nil {
                        edits.append(slots.edit(matches[inline.endIndex].range, with: ""))
                    }
                    index = bodyEnd + 1
                    continue
                }

            case .elseBranch, .ifEnd, .eachStart, .eachEnd:
                edits.append(slots.edit(match.range, with: ""))
                index += 1
            }
        }

        slots.apply(edits)
    }

    /// Возвращает границы строчного `{{#если}}`, если он закрыт в этом же абзаце.
    private func inlineIf(_ matches: [TagMatch], from start: Int) -> (elseIndex: Int?, endIndex: Int)? {
        var depth = 0
        var elseIndex: Int?
        for index in (start + 1)..<matches.count {
            switch matches[index].tag {
            case .ifStart: depth += 1
            case .ifEnd:
                if depth == 0 { return (elseIndex, index) }
                depth -= 1
            case .elseBranch:
                if depth == 0, elseIndex == nil { elseIndex = index }
            default: continue
            }
        }
        return nil
    }
}
