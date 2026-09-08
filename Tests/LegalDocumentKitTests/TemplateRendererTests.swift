import Foundation
import Testing
import ZIPFoundation
@testable import LegalDocumentKit

/// Текст готового документа: всё, что попало в `w:t`, склеенное по абзацам.
///
/// Обход поддерева руками, а не относительным XPath: в Foundation он убегает за пределы
/// контекстного узла, когда абзац лежит в ячейке таблицы, и подмешивает соседние ячейки.
private func joinedText(of element: XMLElement) -> String {
    var out = ""
    for child in element.children ?? [] {
        guard let child = child as? XMLElement else { continue }
        if child.localName == "t" { out += child.stringValue ?? "" } else { out += joinedText(of: child) }
    }
    return out
}

private func documentText(_ data: Data) throws -> String {
    let archive = try Archive(data: data, accessMode: .read, pathEncoding: nil)
    guard let entry = archive["word/document.xml"] else { return "" }
    var xml = Data()
    _ = try archive.extract(entry) { xml.append($0) }
    let document = try XMLDocument(data: xml, options: [.nodePreserveAll])
    let paragraphs = try document.nodes(forXPath: "//*[local-name()='p']")
    return paragraphs.compactMap { ($0 as? XMLElement).map(joinedText(of:)) }.joined(separator: "\n")
}

private func countTables(_ data: Data) throws -> Int {
    let archive = try Archive(data: data, accessMode: .read, pathEncoding: nil)
    guard let entry = archive["word/document.xml"] else { return 0 }
    var xml = Data()
    _ = try archive.extract(entry) { xml.append($0) }
    let document = try XMLDocument(data: xml, options: [.nodePreserveAll])
    return (try document.nodes(forXPath: "//*[local-name()='tbl']")).count
}

private func template(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: "Templates/\(name)", withExtension: "docx"))
    return try Data(contentsOf: url)
}

@Suite("Сборка документа по шаблону")
struct TemplateRendererTests {

    private var attendees: [DocumentRow] {
        [
            DocumentRow([
                "FullName": .text("Иванов Иван Иванович"),
                "TypeNum": .number(1), "Inn": .text("770912345678"),
                "Ogrn": .empty, "PensNum": .text("123-456-789 00"),
                "SpaceName": .text("кв. 12"), "RegDoc": .text("77:01:1234 от 12.03.2019"),
                "Square": .number(54.3)
            ]),
            DocumentRow([
                "FullName": .text("ООО «Ромашка»"),
                "TypeNum": .number(0), "Inn": .text("7709000001"),
                "Ogrn": .text("1027700000001"), "PensNum": .empty,
                "SpaceName": .text("пом. 1Н"), "RegDoc": .text("77:01:9999 от 01.02.2020"),
                "Square": .number(120)
            ]),
            DocumentRow([
                "FullName": .text("Петров Пётр Петрович"),
                "TypeNum": .number(1), "Inn": .empty,
                "Ogrn": .empty, "PensNum": .empty,
                "SpaceName": .text("кв. 30"), "RegDoc": .text("77:01:5555 от 05.05.2021"),
                "Square": .number(41.8)
            ])
        ]
    }

    private var source: StaticDataSource {
        StaticDataSource(
            values: [
                "регистрационныйНомер": .text("1/2026"),
                "датаПротокола": .text("08.09.2026"),
                "адрес": .text("г. Москва, ул. Кахо, д. 37")
            ],
            rows: ["Attendees": attendees]
        )
    }

    @Test("Реестр: строка повторяется по числу участников, значения подставлены")
    func registerRepeatsRows() throws {
        let result = try TemplateRenderer().render(templateData: try template("Реестр-принявших-участие"), source: source)
        let text = try documentText(result.data)

        #expect(!text.contains("{{"), "в готовом документе не осталось тегов")
        #expect(text.contains("Иванов Иван Иванович"))
        #expect(text.contains("ООО «Ромашка»"))
        #expect(text.contains("Петров Пётр Петрович"))
        #expect(text.contains("г. Москва, ул. Кахо, д. 37"))
        #expect(text.contains("1/2026"))
    }

    @Test("Реестр: условия внутри строки показывают только заполненные реквизиты")
    func registerHonoursConditions() throws {
        let result = try TemplateRenderer().render(templateData: try template("Реестр-принявших-участие"), source: source)
        let text = try documentText(result.data)

        // У физлица с ИНН — строка ИНН и СНИЛС, ОГРН нет; у юрлица наоборот.
        #expect(text.contains("ИНН: 770912345678"))
        #expect(text.contains("ОГРН: 1027700000001"))
        #expect(text.contains("СНИЛС: 123-456-789 00"))
        // У Петрова ни ИНН, ни СНИЛС не заполнены — пустых подписей быть не должно.
        // У Петрова ни ИНН, ни СНИЛС не заполнены — подписи без значения выводиться не должны.
        #expect(text.components(separatedBy: "ИНН: ").count == 3, "ИНН выведен дважды: у физлица и у юрлица")
        #expect(text.components(separatedBy: "СНИЛС: ").count == 2, "СНИЛС выведен один раз")
        #expect(text.components(separatedBy: "ОГРН: ").count == 2, "ОГРН выведен один раз")
    }

    @Test("Реестр: тело цикла размножено по числу строк")
    func registerClonesBody() throws {
        let before = try countTables(try template("Реестр-принявших-участие"))
        let result = try TemplateRenderer().render(templateData: try template("Реестр-принявших-участие"), source: source)
        let after = try countTables(result.data)

        // В шаблоне две таблицы: шапка и одна строка-образец внутри {{#каждый}}.
        // На троих участников образец повторяется трижды.
        #expect(before == 2)
        #expect(after == 1 + attendees.count)
    }

    @Test("Пустой набор строк не выводит ничего и попадает в отчёт")
    func emptyRowSet() throws {
        let empty = StaticDataSource(values: ["адрес": .text("—")], rows: ["Attendees": []])
        let result = try TemplateRenderer().render(templateData: try template("Реестр-принявших-участие"), source: empty)

        #expect(try countTables(result.data) == 1)
        #expect(result.report.emptyRowSets.contains("Attendees"))
    }

    @Test("Недостающие данные названы поимённо, а не подставлены пустотой")
    func reportsMissing() throws {
        let result = try TemplateRenderer().render(
            templateData: try template("Реестр-принявших-участие"),
            source: StaticDataSource(rows: ["Attendees": attendees])
        )
        #expect(result.report.missingValues.contains("адрес"))
        #expect(result.report.missingValues.contains("датаПротокола"))
        #expect(!result.report.isClean)
    }

    @Test("Пакет остаётся пакетом: части на месте, меняется только тело")
    func packageStaysIntact() throws {
        let original = try template("Реестр-принявших-участие")
        let result = try TemplateRenderer().render(templateData: original, source: source)

        let before = try Archive(data: original, accessMode: .read, pathEncoding: nil).map(\.path).sorted()
        let after = try Archive(data: result.data, accessMode: .read, pathEncoding: nil).map(\.path).sorted()
        #expect(before == after)
    }
}
