import Foundation

/// Условие из шаблона. Набор операций взят по факту: во всех 84 рабочих шаблонах
/// встречаются только `=`, `!=`, `&&`, скобки, числа, строки и `EOF(набор)`.
public indirect enum Expression: Sendable, Equatable {
    case path(String)
    case number(Double)
    case string(String)
    case equal(Expression, Expression)
    case notEqual(Expression, Expression)
    case less(Expression, Expression)
    case lessOrEqual(Expression, Expression)
    case greater(Expression, Expression)
    case greaterOrEqual(Expression, Expression)
    case and(Expression, Expression)
    case or(Expression, Expression)
    case not(Expression)
    /// `EOF(набор)` — набор пуст.
    case isEmptySet(String)
}

public enum ExpressionError: Error, CustomStringConvertible, Equatable {
    case unexpectedEnd
    case unexpected(String)

    public var description: String {
        switch self {
        case .unexpectedEnd: return "условие оборвано"
        case .unexpected(let token): return "не ожидалось «\(token)»"
        }
    }
}

enum ExpressionParser {
    static func parse(_ text: String) throws -> Expression {
        var tokens = try Lexer.tokens(of: text)
        var index = 0
        let result = try parseOr(&tokens, &index)
        guard index == tokens.count else { throw ExpressionError.unexpected(tokens[index].text) }
        return result
    }

    // MARK: разбор

    private static func parseOr(_ t: inout [Token], _ i: inout Int) throws -> Expression {
        var left = try parseAnd(&t, &i)
        while match(t, i, .or) {
            i += 1
            left = .or(left, try parseAnd(&t, &i))
        }
        return left
    }

    private static func parseAnd(_ t: inout [Token], _ i: inout Int) throws -> Expression {
        var left = try parseComparison(&t, &i)
        while match(t, i, .and) {
            i += 1
            left = .and(left, try parseComparison(&t, &i))
        }
        return left
    }

    private static func parseComparison(_ t: inout [Token], _ i: inout Int) throws -> Expression {
        let left = try parsePrimary(&t, &i)
        guard i < t.count else { return left }
        let kind = t[i].kind
        let comparisons: [TokenKind: (Expression, Expression) -> Expression] = [
            .equal: Expression.equal,
            .notEqual: Expression.notEqual,
            .less: Expression.less,
            .lessOrEqual: Expression.lessOrEqual,
            .greater: Expression.greater,
            .greaterOrEqual: Expression.greaterOrEqual
        ]
        guard let make = comparisons[kind] else { return left }
        i += 1
        return make(left, try parsePrimary(&t, &i))
    }

    private static func parsePrimary(_ t: inout [Token], _ i: inout Int) throws -> Expression {
        guard i < t.count else { throw ExpressionError.unexpectedEnd }
        let token = t[i]
        switch token.kind {
        case .not:
            i += 1
            return .not(try parsePrimary(&t, &i))
        case .leftParen:
            i += 1
            let inner = try parseOr(&t, &i)
            guard i < t.count, t[i].kind == .rightParen else { throw ExpressionError.unexpectedEnd }
            i += 1
            return inner
        case .number:
            i += 1
            return .number(Double(token.text) ?? 0)
        case .string:
            i += 1
            return .string(token.text)
        case .identifier:
            i += 1
            // Вызов функции: сейчас нужна одна — EOF(набор).
            if i < t.count, t[i].kind == .leftParen {
                i += 1
                var argument = ""
                if i < t.count, t[i].kind != .rightParen {
                    argument = t[i].text
                    i += 1
                }
                guard i < t.count, t[i].kind == .rightParen else { throw ExpressionError.unexpectedEnd }
                i += 1
                if token.text.lowercased() == "eof" { return .isEmptySet(argument) }
                throw ExpressionError.unexpected(token.text)
            }
            return .path(token.text)
        default:
            throw ExpressionError.unexpected(token.text)
        }
    }

    private static func match(_ t: [Token], _ i: Int, _ kind: TokenKind) -> Bool {
        i < t.count && t[i].kind == kind
    }

    // MARK: лексер

    enum TokenKind: Hashable {
        case identifier, number, string
        case equal, notEqual, less, lessOrEqual, greater, greaterOrEqual
        case and, or, not
        case leftParen, rightParen
    }

    struct Token {
        let kind: TokenKind
        let text: String
    }

    enum Lexer {
        /// Кавычки бывают и прямые, и типографские: Word подставляет вторые сам,
        /// и в шаблонах встречаются оба вида.
        private static let quotes: Set<Character> = ["'", "\u{2018}", "\u{2019}", "\"", "\u{201C}", "\u{201D}"]

        static func tokens(of text: String) throws -> [Token] {
            var result: [Token] = []
            var index = text.startIndex
            while index < text.endIndex {
                let character = text[index]
                if character.isWhitespace { index = text.index(after: index); continue }

                if quotes.contains(character) {
                    var value = ""
                    index = text.index(after: index)
                    while index < text.endIndex, !quotes.contains(text[index]) {
                        value.append(text[index])
                        index = text.index(after: index)
                    }
                    if index < text.endIndex { index = text.index(after: index) }
                    result.append(Token(kind: .string, text: value))
                    continue
                }

                if character.isNumber {
                    var value = ""
                    while index < text.endIndex, text[index].isNumber || text[index] == "." {
                        value.append(text[index])
                        index = text.index(after: index)
                    }
                    result.append(Token(kind: .number, text: value))
                    continue
                }

                if character.isLetter || character == "_" {
                    var value = ""
                    while index < text.endIndex,
                          text[index].isLetter || text[index].isNumber || text[index] == "_" || text[index] == "." {
                        value.append(text[index])
                        index = text.index(after: index)
                    }
                    result.append(Token(kind: .identifier, text: value))
                    continue
                }

                let rest = text[index...]
                let operators: [(String, TokenKind)] = [
                    ("&&", .and), ("||", .or), ("!=", .notEqual), ("<>", .notEqual),
                    ("<=", .lessOrEqual), (">=", .greaterOrEqual), ("==", .equal),
                    ("=", .equal), ("<", .less), (">", .greater), ("!", .not),
                    ("(", .leftParen), (")", .rightParen)
                ]
                guard let match = operators.first(where: { rest.hasPrefix($0.0) }) else {
                    throw ExpressionError.unexpected(String(character))
                }
                result.append(Token(kind: match.1, text: match.0))
                index = text.index(index, offsetBy: match.0.count)
            }
            return result
        }
    }
}
