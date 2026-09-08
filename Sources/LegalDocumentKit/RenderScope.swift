import Foundation

/// Что видно в текущей точке шаблона: источник, открытые наборы строк и номер строки.
struct RenderScope {
    let source: DocumentDataSource
    var rows: [String: DocumentRow] = [:]
    var rowNumber: Int?

    func pushing(set name: String, row: DocumentRow, number: Int) -> RenderScope {
        var copy = self
        copy.rows[name] = row
        copy.rowNumber = number
        return copy
    }

    /// `Attendees.Inn` — поле текущей строки набора; `кворум` — скаляр источника;
    /// `номерСтроки` — счётчик внутреннего цикла.
    func value(for path: String, report: inout RenderReport) -> DocumentValue? {
        if path.caseInsensitiveCompare("номерСтроки") == .orderedSame
            || path.caseInsensitiveCompare("rowCnt") == .orderedSame {
            return rowNumber.map { .number(Double($0)) }
        }

        if let dot = path.firstIndex(of: ".") {
            let setName = String(path[path.startIndex..<dot])
            let field = String(path[path.index(after: dot)...])
            guard let row = rows[setName] else {
                report.missingRowSets.insert(setName)
                return nil
            }
            guard let value = row[field] else {
                report.missingValues.insert(path)
                return nil
            }
            return value
        }

        guard let value = source.value(for: path) else {
            report.missingValues.insert(path)
            return nil
        }
        return value
    }

    func evaluate(_ expression: Expression, report: inout RenderReport) -> Bool {
        truth(of: resolve(expression, report: &report), report: &report)
    }

    // MARK: вычисление

    private enum Operand {
        case value(DocumentValue)
        case flag(Bool)
    }

    private func resolve(_ expression: Expression, report: inout RenderReport) -> Operand {
        switch expression {
        case .path(let path):
            return .value(value(for: path, report: &report) ?? .empty)
        case .number(let number):
            return .value(.number(number))
        case .string(let text):
            return .value(.text(text))
        case .isEmptySet(let name):
            return .flag((source.rows(for: name) ?? []).isEmpty)
        case .not(let inner):
            return .flag(!evaluate(inner, report: &report))
        case .and(let lhs, let rhs):
            return .flag(evaluate(lhs, report: &report) && evaluate(rhs, report: &report))
        case .or(let lhs, let rhs):
            return .flag(evaluate(lhs, report: &report) || evaluate(rhs, report: &report))
        case .equal(let lhs, let rhs):
            return .flag(compare(lhs, rhs, report: &report) == .orderedSame)
        case .notEqual(let lhs, let rhs):
            return .flag(compare(lhs, rhs, report: &report) != .orderedSame)
        case .less(let lhs, let rhs):
            return .flag(compare(lhs, rhs, report: &report) == .orderedAscending)
        case .lessOrEqual(let lhs, let rhs):
            return .flag(compare(lhs, rhs, report: &report) != .orderedDescending)
        case .greater(let lhs, let rhs):
            return .flag(compare(lhs, rhs, report: &report) == .orderedDescending)
        case .greaterOrEqual(let lhs, let rhs):
            return .flag(compare(lhs, rhs, report: &report) != .orderedAscending)
        }
    }

    private func truth(of operand: Operand, report: inout RenderReport) -> Bool {
        switch operand {
        case .flag(let flag): return flag
        case .value(let value):
            if let number = value.numeric { return number != 0 }
            return !value.isEmpty
        }
    }

    /// Числа сравниваются как числа, всё остальное — как текст. SQLite отдаёт
    /// `TypeNum` то числом, то строкой, поэтому решает не тип, а содержимое.
    private func compare(_ lhs: Expression, _ rhs: Expression, report: inout RenderReport) -> ComparisonResult {
        let left = documentValue(of: resolve(lhs, report: &report))
        let right = documentValue(of: resolve(rhs, report: &report))
        if let a = left.numeric, let b = right.numeric {
            if a == b { return .orderedSame }
            return a < b ? .orderedAscending : .orderedDescending
        }
        let a = left.plainText.trimmingCharacters(in: .whitespaces)
        let b = right.plainText.trimmingCharacters(in: .whitespaces)
        if a == b { return .orderedSame }
        return a < b ? .orderedAscending : .orderedDescending
    }

    private func documentValue(of operand: Operand) -> DocumentValue {
        switch operand {
        case .value(let value): return value
        case .flag(let flag): return .boolean(flag)
        }
    }
}
