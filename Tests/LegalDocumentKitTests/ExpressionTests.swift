import Testing
@testable import LegalDocumentKit

@Suite("Условия")
struct ExpressionTests {
    private func evaluate(_ text: String, source: DocumentDataSource, row: DocumentRow? = nil) throws -> Bool {
        var scope = RenderScope(source: source)
        if let row { scope = scope.pushing(set: "Attendees", row: row, number: 1) }
        var report = RenderReport()
        return scope.evaluate(try ExpressionParser.parse(text), report: &report)
    }

    private let empty = StaticDataSource()

    @Test("Сравнение с пустой строкой различает заполненное и пустое поле")
    func emptyComparison() throws {
        let filled = DocumentRow(["Inn": .text("770912345678")])
        let blank = DocumentRow(["Inn": .empty])
        #expect(try evaluate("Attendees.Inn != ''", source: empty, row: filled))
        #expect(try !evaluate("Attendees.Inn != ''", source: empty, row: blank))
    }

    @Test("Типографские кавычки работают наравне с прямыми — так их ставит Word")
    func typographicQuotes() throws {
        let blank = DocumentRow(["Inn": .empty])
        #expect(try !evaluate("Attendees.Inn != \u{2018}\u{2019}", source: empty, row: blank))
    }

    @Test("Число сравнивается как число, даже если источник отдал строку")
    func numericComparison() throws {
        #expect(try evaluate("Attendees.TypeNum = 0", source: empty, row: DocumentRow(["TypeNum": .text("0")])))
        #expect(try !evaluate("Attendees.TypeNum = 0", source: empty, row: DocumentRow(["TypeNum": .number(1)])))
    }

    @Test("Связка && и скобки")
    func conjunction() throws {
        let row = DocumentRow(["TypeNum": .number(0), "Ogrn": .text("1027700000001")])
        #expect(try evaluate("Attendees.TypeNum = 0 && Attendees.Ogrn != ''", source: empty, row: row))
        #expect(try !evaluate("(Attendees.TypeNum = 1) && (Attendees.Ogrn != '')", source: empty, row: row))
    }

    @Test("Сравнение строк с литералом из шаблона")
    func stringComparison() throws {
        let source = StaticDataSource(values: ["кворумСтатус": .text("имеется")])
        #expect(try evaluate("кворумСтатус = 'имеется'", source: source))
        #expect(try !evaluate("кворумСтатус = 'отсутствует'", source: source))
    }

    @Test("EOF: набор пуст")
    func emptySet() throws {
        let source = StaticDataSource(rows: ["Invited": []])
        #expect(try evaluate("EOF(Invited)", source: source))
        let filled = StaticDataSource(rows: ["Invited": [DocumentRow(["FullName": .text("Кто-то")])]])
        #expect(try !evaluate("EOF(Invited)", source: filled))
    }

    @Test("Оборванное условие — ошибка, а не тихое «ложь»")
    func brokenExpression() {
        #expect(throws: ExpressionError.self) { try ExpressionParser.parse("Attendees.Inn !=") }
    }
}
