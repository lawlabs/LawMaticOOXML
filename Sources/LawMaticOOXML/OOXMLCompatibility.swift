#if os(macOS)
import Foundation

public struct OOXMLCompatibilityIssue: Identifiable, Equatable, Sendable {
    public enum Severity: String, Sendable {
        case information
        case warning
    }

    public let id: String
    public let severity: Severity
    public let title: String
    public let detail: String

    public init(id: String, severity: Severity, title: String, detail: String) {
        self.id = id
        self.severity = severity
        self.title = title
        self.detail = detail
    }
}

public struct OOXMLCompatibilityReport: Equatable, Sendable {
    public enum EditingMode: String, Sendable {
        /// The editor text maps one-to-one to WordprocessingML paragraphs.
        case lossless
        /// Unknown OOXML is retained, but the visible text cannot be mapped safely.
        case preserveOnly
    }

    public let mode: EditingMode
    public let issues: [OOXMLCompatibilityIssue]

    public init(mode: EditingMode, issues: [OOXMLCompatibilityIssue]) {
        self.mode = mode
        self.issues = issues
    }

    public var title: String {
        switch mode {
        case .lossless:
            return "Форматирование DOCX защищено"
        case .preserveOnly:
            return "Ограниченное редактирование DOCX"
        }
    }

    public var message: String {
        switch mode {
        case .lossless:
            if issues.isEmpty {
                return "Изменения записываются непосредственно в OOXML; остальные части документа сохраняются."
            }
            return "Сложные элементы сохранятся в файле. Некоторые из них показаны в редакторе упрощённо."
        case .preserveOnly:
            return "Исходный DOCX будет сохранён без изменений, но редактирование текста заблокировано, если его нельзя безопасно сопоставить с OOXML."
        }
    }
}

public enum OOXMLPackageError: LocalizedError, Equatable {
    case missingMainDocument
    case invalidPackage
    case unsafeTextMapping
    case unsafeCommentAnchorEdit
    case unsupportedParagraphStructureChange
    case unsafeStructuralParagraphEdit
    case unsafeRunFormatting
    case unsafeDrawingEdit
    case unsupportedTableStructureEdit

    public var errorDescription: String? {
        switch self {
        case .missingMainDocument:
            return "В DOCX отсутствует word/document.xml."
        case .invalidPackage:
            return "Файл не является корректным пакетом DOCX."
        case .unsafeTextMapping:
            return "Изменённый текст нельзя безопасно сопоставить с исходным OOXML. Сохраните документ под новым именем или отмените изменение."
        case .unsafeCommentAnchorEdit:
            return "Не удалось сохранить привязку примечания. Отмените правку в отмеченном фрагменте перед сохранением. Исходный DOCX не изменён."
        case .unsupportedParagraphStructureChange:
            return "Абзац нельзя вставить в этом месте без изменения структуры таблицы или другого контейнера DOCX."
        case .unsafeStructuralParagraphEdit:
            return "Этот абзац содержит поле, ссылку, формулу или другой сложный объект. Его разделение или объединение заблокировано, чтобы не потерять содержимое."
        case .unsafeRunFormatting:
            return "Форматирование нельзя безопасно перенести на выделенный фрагмент DOCX. Исходный документ не изменён."
        case .unsafeDrawingEdit:
            return "Изображение было удалено или перемещено как обычный символ. Используйте команды работы с изображениями, чтобы корректно изменить OOXML."
        case .unsupportedTableStructureEdit:
            return "Эту операцию нельзя безопасно применить к выбранной структуре таблицы. Выделение должно быть прямоугольным и не должно пересекать часть существующего объединения или вложенную таблицу."
        }
    }

    public var failureReason: String? { errorDescription }

    public var recoverySuggestion: String? {
        switch self {
        case .unsafeTextMapping:
            return "Отмените последнее изменение или откройте документ в режиме совместимости."
        case .unsafeCommentAnchorEdit:
            return "Отмените правку в отмеченном фрагменте или измените текст вне него."
        case .unsupportedParagraphStructureChange, .unsafeStructuralParagraphEdit:
            return "Отмените добавление или удаление абзаца. Обычное редактирование текста остаётся доступным."
        case .unsafeRunFormatting:
            return "Отмените изменение форматирования или выделите обычный текст вне поля, ссылки или другого сложного объекта."
        case .unsafeDrawingEdit:
            return "Отмените изменение и выберите изображение мышью для удаления, замены или перемещения."
        case .unsupportedTableStructureEdit:
            return "Выберите целые соседние ячейки. Существующее объединение сначала разделите; вложенные таблицы пока редактируются только как сохранённое содержимое."
        case .missingMainDocument, .invalidPackage:
            return "Проверьте файл в Microsoft Word или восстановите его из резервной копии."
        }
    }
}
#endif
