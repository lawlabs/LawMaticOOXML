import Foundation

/// Разобранный тег `{{…}}`.
public enum TemplateTag: Sendable, Equatable {
    /// `{{Attendees.FullName}}`, `{{кворум | число(2)}}`
    case value(path: String, filters: [FilterCall])
    /// `{{#если …}}`
    case ifStart(Expression)
    /// `{{#иначе}}`
    case elseBranch
    /// `{{/если}}`
    case ifEnd
    /// `{{#каждый Attendees}}`
    case eachStart(String)
    /// `{{/каждый}}`
    case eachEnd
    /// `{{#первый Invited}}` — в старом движке переводил набор на первую запись;
    /// здесь наборы и так приходят целиком, поэтому тег просто убирается.
    case first(String)
}

public struct FilterCall: Sendable, Equatable {
    public let name: String
    public let argument: String?

    public init(name: String, argument: String? = nil) {
        self.name = name
        self.argument = argument
    }
}

/// Найденный в тексте тег вместе с его местом.
struct TagMatch {
    let range: Range<String.Index>
    let tag: TemplateTag
}

enum TemplateLexer {
    /// Разбирает все `{{…}}` в тексте. Нераспознанное сообщается через `problems`
    /// и остаётся в документе как есть — молча пустое место не подставляем.
    static func tags(in text: String, problems: inout [String]) -> [TagMatch] {
        var result: [TagMatch] = []
        var cursor = text.startIndex
        while let open = text.range(of: "{{", range: cursor..<text.endIndex) {
            guard let close = text.range(of: "}}", range: open.upperBound..<text.endIndex) else { break }
            let body = String(text[open.upperBound..<close.lowerBound])
            if let tag = parse(body: body, problems: &problems) {
                result.append(TagMatch(range: open.lowerBound..<close.upperBound, tag: tag))
            }
            cursor = close.upperBound
        }
        return result
    }

    private static func parse(body raw: String, problems: inout [String]) -> TemplateTag? {
        let body = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return nil }

        if body.hasPrefix("/") {
            switch keyword(body.dropFirst()) {
            case "если", "if": return .ifEnd
            case "каждый", "each": return .eachEnd
            default:
                problems.append("неизвестный закрывающий тег {{\(body)}}")
                return nil
            }
        }

        if body.hasPrefix("#") {
            let rest = body.dropFirst()
            let name = keyword(rest.prefix(while: { !$0.isWhitespace }))
            let argument = rest.drop(while: { !$0.isWhitespace })
                .trimmingCharacters(in: .whitespaces)
            switch name {
            case "если", "if":
                do {
                    return .ifStart(try ExpressionParser.parse(argument))
                } catch {
                    problems.append("не разобрано условие {{\(body)}}: \(error)")
                    return nil
                }
            case "иначе", "else":
                return .elseBranch
            case "каждый", "each":
                guard let set = setName(from: argument) else {
                    problems.append("в {{\(body)}} не указан набор строк")
                    return nil
                }
                return .eachStart(set)
            case "первый", "first":
                guard let set = setName(from: argument) else { return nil }
                return .first(set)
            default:
                problems.append("неизвестный блок {{\(body)}}")
                return nil
            }
        }

        let parts = body.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let path = parts.first, !path.isEmpty else { return nil }
        let filters = parts.dropFirst().compactMap(filter(from:))
        return .value(path: path, filters: filters)
    }

    /// `Attendees` из `Attendees` или `из Attendees` — конвертер оставляет только имя,
    /// но шаблон, написанный человеком, может содержать и предлог.
    private static func setName(from argument: String) -> String? {
        let words = argument.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard let last = words.last, !last.isEmpty else { return nil }
        return last
    }

    private static func filter(from text: String) -> FilterCall? {
        guard !text.isEmpty else { return nil }
        guard let open = text.firstIndex(of: "("), text.hasSuffix(")") else {
            return FilterCall(name: keyword(text))
        }
        let name = keyword(text[text.startIndex..<open])
        let argument = String(text[text.index(after: open)..<text.index(before: text.endIndex)])
            .trimmingCharacters(in: .whitespaces)
        return FilterCall(name: name, argument: argument)
    }

    private static func keyword(_ value: some StringProtocol) -> String {
        value.trimmingCharacters(in: .whitespaces).lowercased()
    }
}
