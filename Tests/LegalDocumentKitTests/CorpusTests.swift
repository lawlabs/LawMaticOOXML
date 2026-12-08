import Foundation
import Testing
import LawMaticOOXMLCore
@testable import LegalDocumentKit

/// Прогон по всей библиотеке рабочих шаблонов. Папка задаётся переменной окружения,
/// потому что шаблоны — рабочие документы фирмы и в репозитории пакета их нет:
///
///     LMPM_TEMPLATES="/Users/sergey/LawMatic Share/Шаблоны/LMPM" swift test
@Suite("Библиотека шаблонов", .enabled(if: ProcessInfo.processInfo.environment["LMPM_TEMPLATES"] != nil))
struct CorpusTests {
    private var templates: [URL] {
        guard let path = ProcessInfo.processInfo.environment["LMPM_TEMPLATES"] else { return [] }
        let root = URL(fileURLWithPath: path)
        let all = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL } ?? []
        return all.filter { $0.pathExtension == "docx" && !$0.lastPathComponent.hasPrefix("~$") }
            .sorted { $0.path < $1.path }
    }

    /// Единственный шаблон, про который известно, что он не переведён до конца:
    /// в нём остался агрегат `ctn(...)` старого движка, поэтому блок не закрыт.
    /// Файл демонстрационный, а не клиентский; см. «СПРАВКА — переменные и блоки».
    private let knownIncomplete: Set<String> = ["УН-Примеры_переменных_ПротоколыШаблон.docx"]

    @Test("Каждый шаблон собирается и остаётся правильным пакетом DOCX")
    func rendersWholeLibrary() throws {
        let source = StaticDataSource()
        var failures: [String] = []
        var problematic: Set<String> = []
        for url in templates {
            do {
                let result = try TemplateRenderer().render(templateData: try Data(contentsOf: url), source: source)
                _ = try DOCXArchive(data: result.data)
                if !result.report.problems.isEmpty {
                    problematic.insert(url.lastPathComponent)
                    if !knownIncomplete.contains(url.lastPathComponent) {
                        failures.append("\(url.lastPathComponent): \(result.report.problems.joined(separator: "; "))")
                    }
                }
            } catch {
                failures.append("\(url.lastPathComponent): \(error)")
            }
        }
        let summary = "\(failures.count) шаблонов с замечаниями:\n" + failures.prefix(10).joined(separator: "\n")
        #expect(failures.isEmpty, Comment(rawValue: summary))
        #expect(problematic == knownIncomplete, "список незакрытых вопросов не должен расти молча")
        #expect(templates.count >= 80, "библиотека шаблонов найдена")
    }
}
