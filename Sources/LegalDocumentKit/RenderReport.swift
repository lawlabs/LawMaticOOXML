import Foundation

/// Что движок не смог найти или понять. Отдаётся вместе с документом: пользователю
/// показывается «невозможно создать документ: не указан адрес ответчика», а не пустое место.
public struct RenderReport: Sendable, Equatable {
    /// Скалярные переменные, которых нет в источнике.
    public var missingValues: Set<String> = []
    /// Наборы строк, которых нет в источнике.
    public var missingRowSets: Set<String> = []
    /// Наборы, которые есть, но пусты.
    public var emptyRowSets: Set<String> = []
    /// Фильтры, которых движок пока не умеет.
    public var unsupportedFilters: Set<String> = []
    /// Всё остальное: неразобранные условия, непарные блоки.
    public var problems: [String] = []

    public var isClean: Bool {
        missingValues.isEmpty && missingRowSets.isEmpty
            && unsupportedFilters.isEmpty && problems.isEmpty
    }

    public init() {}

    mutating func merge(_ other: RenderReport) {
        missingValues.formUnion(other.missingValues)
        missingRowSets.formUnion(other.missingRowSets)
        emptyRowSets.formUnion(other.emptyRowSets)
        unsupportedFilters.formUnion(other.unsupportedFilters)
        problems.append(contentsOf: other.problems)
    }
}

public struct RenderResult: Sendable {
    public let data: Data
    public let report: RenderReport
}

public enum TemplateError: Error, CustomStringConvertible {
    case notADocxPackage
    case brokenPart(String)

    public var description: String {
        switch self {
        case .notADocxPackage: return "файл не похож на пакет DOCX"
        case .brokenPart(let path): return "не удалось разобрать часть пакета: \(path)"
        }
    }
}
