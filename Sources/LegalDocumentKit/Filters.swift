import Foundation

/// Форматирование значения перед подстановкой: `{{кворум | число(2)}}`.
/// Имена русские — шаблон правит юрист в Word, а не программист.
public enum Filters {
    static func apply(_ call: FilterCall, to value: DocumentValue, report: inout RenderReport) -> DocumentValue {
        switch call.name {
        case "число", "number":
            let digits = call.argument.flatMap(Int.init)
            guard let number = value.numeric else { return value }
            return .text(decimal(number, digits: digits, grouping: false))
        case "деньги", "money":
            guard let number = value.numeric else { return value }
            return .text(decimal(number, digits: call.argument.flatMap(Int.init) ?? 2, grouping: true))
        case "дата", "date":
            guard case .date(let date) = value else { return value }
            return .text(shortDate.string(from: date))
        case "датарус", "longdate":
            guard case .date(let date) = value else { return value }
            return .text(longDate.string(from: date))
        case "верх", "upper":
            return .text(value.plainText.uppercased())
        case "низ", "lower":
            return .text(value.plainText.lowercased())
        default:
            report.unsupportedFilters.insert(call.name)
            return value
        }
    }

    private static func decimal(_ value: Double, digits: Int?, grouping: Bool) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = grouping
        formatter.groupingSeparator = "\u{00A0}"
        formatter.decimalSeparator = ","
        if let digits {
            formatter.minimumFractionDigits = digits
            formatter.maximumFractionDigits = digits
        } else {
            formatter.minimumFractionDigits = 0
            formatter.maximumFractionDigits = 2
        }
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    private static let shortDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "dd.MM.yyyy"
        return f
    }()

    /// «05» декабря 2025 г. — так пишут даты в протоколах.
    private static let longDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "«dd» MMMM yyyy 'г.'"
        return f
    }()
}
