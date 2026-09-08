import Foundation

/// Значение поля шаблона. Строка, число, дата и логическое — всё, что встречается
/// в шаблонах LMPM; форматирование прикладывается фильтрами, а не источником данных.
public enum DocumentValue: Sendable, Equatable {
    case text(String)
    case number(Double)
    case date(Date)
    case boolean(Bool)
    case empty

    public init(_ value: String?) {
        guard let value, !value.isEmpty else { self = .empty; return }
        self = .text(value)
    }

    public init(_ value: Double?) {
        guard let value else { self = .empty; return }
        self = .number(value)
    }

    public init(_ value: Int?) {
        guard let value else { self = .empty; return }
        self = .number(Double(value))
    }

    public init(_ value: Date?) {
        guard let value else { self = .empty; return }
        self = .date(value)
    }

    public var isEmpty: Bool {
        switch self {
        case .empty: return true
        case .text(let s): return s.isEmpty
        default: return false
        }
    }

    /// Число, если значение можно им считать. Нужно для сравнений вида `TypeNum = 0`,
    /// где источник мог отдать и число, и строку из SQLite.
    public var numeric: Double? {
        switch self {
        case .number(let d): return d
        case .boolean(let b): return b ? 1 : 0
        case .text(let s):
            let normalized = s.replacingOccurrences(of: ",", with: ".")
                .trimmingCharacters(in: .whitespaces)
            return Double(normalized)
        case .date, .empty: return nil
        }
    }

    /// Представление по умолчанию — то, что попадёт в документ без фильтров.
    public var plainText: String {
        switch self {
        case .text(let s): return s
        case .number(let d):
            if d == d.rounded(), abs(d) < 1e15 { return String(Int(d)) }
            return Self.decimalFormatter.string(from: NSNumber(value: d)) ?? String(d)
        case .date(let d): return Self.dateFormatter.string(from: d)
        case .boolean(let b): return b ? "да" : "нет"
        case .empty: return ""
        }
    }

    private static let decimalFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.numberStyle = .decimal
        f.usesGroupingSeparator = false
        f.maximumFractionDigits = 2
        return f
    }()

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "dd.MM.yyyy"
        return f
    }()
}

/// Строка набора: плоский словарь полей. Имена полей — те же, что в SQL делфийной
/// версии (`FullName`, `Square`, `TypeNum`), поэтому шаблоны переносятся без правок.
public struct DocumentRow: Sendable, Equatable {
    public var fields: [String: DocumentValue]

    public init(_ fields: [String: DocumentValue] = [:]) {
        self.fields = fields
    }

    public subscript(field: String) -> DocumentValue? {
        get { fields[field] }
        set { fields[field] = newValue }
    }
}
