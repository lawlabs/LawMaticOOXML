import Foundation

/// Откуда движок берёт данные. Приложение реализует это поверх своей базы:
/// в LMPM — запросами GRDB, перенесёнными из делфийных `.dfm`.
///
/// Имена — те же, что в шаблонах: скаляр `кворум`, набор `Attendees`.
public protocol DocumentDataSource: Sendable {
    /// Скалярная переменная: `адрес`, `кворум`, `датаПротокола`.
    func value(for name: String) -> DocumentValue?
    /// Набор строк: `Attendees`, `Questions`, `Spaces`.
    func rows(for name: String) -> [DocumentRow]?
}

/// Готовый источник для тестов и простых случаев.
public struct StaticDataSource: DocumentDataSource {
    private let values: [String: DocumentValue]
    private let sets: [String: [DocumentRow]]

    public init(values: [String: DocumentValue] = [:], rows: [String: [DocumentRow]] = [:]) {
        self.values = values
        self.sets = rows
    }

    public func value(for name: String) -> DocumentValue? { values[name] }
    public func rows(for name: String) -> [DocumentRow]? { sets[name] }
}
