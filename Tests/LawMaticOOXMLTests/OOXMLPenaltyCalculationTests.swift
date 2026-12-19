#if os(macOS)
import AppKit
import Testing
@testable import LawMaticOOXML

@Suite("OOXML penalty calculation controls")
@MainActor
struct OOXMLPenaltyCalculationTests {
    private func draft(_ text: String = "") throws -> OOXMLPackage {
        try OOXMLPackage.tableDraft(from: NSAttributedString(string: text), pageLayout: .a4)
    }

    private func main(_ package: OOXMLPackage) throws -> Data {
        try #require(package.parts[OOXMLPackage.mainDocumentPath])
    }

    private func texts(_ package: OOXMLPackage) throws -> [String] {
        try OOXMLDocumentXML(data: main(package)).paragraphTexts
    }

    private func insert(_ package: OOXMLPackage, at location: Int = 0) throws -> OOXMLPackage {
        let text = try texts(package).joined(separator: "\n") + "\n"
        return try OOXMLPackage(data: package.insertingPenaltyCalculation(at: location, editorText: text).data)
    }

    @Test("Creates a real table and 13 distinct inline Word controls without example numbers")
    func createsValidCalculation() throws {
        let initial = try draft()
        let package = try insert(initial)
        let groups = try package.penaltyCalculations()
        let group = try #require(groups.first)
        #expect(groups.count == 1)
        #expect(group.group == "p1")
        #expect(group.fields.map(\.key) == ["title","debt","rate","from","to","days","penalty"])
        #expect(group.fields.dropFirst().allSatisfy { $0.text == "—" && !$0.copiesDiffer })
        let table = try #require(package.tableCatalog().tables.first)
        #expect(table.cells.count == 14 && table.rowCount == 7)
        let xml = try PenaltyML.parse(main(package))
        let controls = try PenaltyML.controls(in: xml)
        #expect(controls.count == 13)
        #expect(Set(controls.compactMap(PenaltyML.controlID)).count == 13)
        #expect(controls.allSatisfy { ($0.parent as? XMLElement)?.localName == "p" })
        #expect(initial.parts.filter { $0.key != OOXMLPackage.mainDocumentPath }
                == package.parts.filter { $0.key != OOXMLPackage.mainDocumentPath })
    }

    @Test("Only selected group values change; the title, debt and penalty are separate fields")
    func changesCopiesOnlyInOneGroup() throws {
        let surrounding = "До 👩🏽‍💻 середины\nПосле"
        let base = try draft(surrounding)
        let at = ("До 👩🏽‍💻 " as NSString).length
        let first = try insert(base, at: at)
        let second = try insert(first, at: 0)
        let data = try second.settingPenaltyCalculation(group: "p1", values: [
            "title": "Проверка", "debt": "  2 400 & <руб.>  ", "penalty": "Заполнено вручную",
        ])
        let decoded = try OOXMLPackage(data: data)
        let groups = try decoded.penaltyCalculations()
        #expect(groups.map(\.group) == ["p2","p1"])
        #expect(groups[0] == (try second.penaltyCalculations()).first)
        #expect(groups[1].title == "Проверка")
        #expect(groups[1].fields.first { $0.key == "debt" }?.text == "  2 400 & <руб.>  ")
        #expect(groups[1].fields.first { $0.key == "penalty" }?.text == "Заполнено вручную")
        #expect(groups[1].fields.first { $0.key == "days" }?.text == "—")
        let paragraphs = try texts(decoded)
        #expect(paragraphs.contains("До 👩🏽‍💻 ") && paragraphs.contains("середины") && paragraphs.contains("После"))
        #expect(paragraphs.filter { $0 == "  2 400 & <руб.>  " }.count == 1)
        #expect(paragraphs.filter { $0.contains("2 400 & <руб.>") }.count == 2)
        #expect(try decoded.settingPenaltyCalculation(group: "p1", values: ["title":"Проверка"]) == decoded.originalData)
    }

    @Test("Reading divergent aliases is inert; explicitly applying resolves only that field")
    func handlesDivergentCopies() throws {
        let original = try insert(draft())
        let xml = try PenaltyML.parse(main(original))
        let first = try #require(try PenaltyML.controls(in: xml).first {
            PenaltyML.rawTag($0) == "lawmatic.penalty.p1.debt"
        })
        let run = try #require(PenaltyML.child(first, "sdtContent").flatMap { PenaltyML.child($0, "r") })
        let previous = try #require(PenaltyML.child(run, "t"))
        run.replaceChild(at: previous.index, with: PenaltyML.text("РАСХОЖДЕНИЕ"))
        let divergent = try OOXMLPackage(data: original.dataByUpdatingParts(
            updating: [OOXMLPackage.mainDocumentPath: xml.xmlData(options: [.nodePreserveAll])]))
        #expect(try divergent.penaltyCalculations().first?.fields.first { $0.key == "debt" }?.copiesDiffer == true)
        let separate = try OOXMLPackage(data: divergent.settingPenaltyCalculation(group: "p1", values: ["days":"9"]))
        #expect(try separate.penaltyCalculations().first?.fields.first { $0.key == "debt" }?.copiesDiffer == true)
        let updated = try OOXMLPackage(data: separate.settingPenaltyCalculation(group: "p1", values: ["debt":"ЕДИНО"]))
        #expect(try updated.penaltyCalculations().first?.fields.first { $0.key == "debt" }?.copiesDiffer == false)
        #expect(try texts(updated).filter { $0.contains("ЕДИНО") }.count == 2)
    }

    @Test("Direct edit cannot desynchronize a tagged field, but ordinary body text remains writable")
    func protectsGenericEditsAndProjection() throws {
        let sample = try insert(draft("ОБЫЧНЫЙ ТЕКСТ"))
        let imported = try NSAttributedString(data: sample.originalData,
            options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil)
        let projected = try sample.editorProjection(from: imported).attributedString
        let snapshot = OOXMLEditorSnapshot(attributedString: projected)
        let actual = projected.string as NSString
        let field = actual.range(of: "—")
        #expect(field.location != NSNotFound)
        #expect(projected.attribute(.ooxmlPenaltyParagraph, at: field.location, effectiveRange: nil) as? Bool == true)
        let changed = NSMutableAttributedString(attributedString: projected)
        changed.replaceCharacters(in: field, with: "РЯДОМ")
        #expect(throws: OOXMLPenaltyCalculationError.unsupportedCalculation) {
            _ = try sample.applying(original: snapshot, edited: OOXMLEditorSnapshot(attributedString: changed))
        }
        let ordinary = NSMutableAttributedString(attributedString: projected)
        ordinary.replaceCharacters(in: actual.range(of: "ОБЫЧНЫЙ"), with: "ОСТАЛЬНОЙ")
        let updated = try OOXMLPackage(data: sample.applying(original: snapshot,
                                    edited: OOXMLEditorSnapshot(attributedString: ordinary)))
        #expect(try updated.penaltyCalculations() == sample.penaltyCalculations())
        #expect(try texts(updated).contains("ОСТАЛЬНОЙ ТЕКСТ"))
    }

    @Test("Only direct prose beside a field can be formatted; controls and later paired updates are exact")
    func formatsOnlyAdjacentProse() throws {
        let seeded = try insert(draft("AFTER"))
        let sample = try OOXMLPackage(data: seeded.settingPenaltyCalculation(group: "p1", values: ["debt": "АБВГ"]))
        func project(_ package: OOXMLPackage) throws -> NSAttributedString {
            let imported = try NSAttributedString(data: package.originalData,
                options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil)
            return try package.editorProjection(from: imported).attributedString
        }
        let original = try project(sample)
        var span: NSRange?
        original.enumerateAttribute(.ooxmlPenaltyInlineStyleSafe, in: NSRange(location: 0, length: original.length)) {
            flag, range, stop in
            if flag as? Bool == true, range.length >= 5 { span = range; stop.pointee = true }
        }
        let prose = try #require(span)
        let field = (original.string as NSString).range(of: "АБВГ")
        #expect(field.location != NSNotFound)
        #expect(original.attribute(.ooxmlPenaltyInlineStyleSafe, at: field.location, effectiveRange: nil) == nil)
        #expect(original.attribute(.ooxmlPenaltyParagraph, at: prose.location, effectiveRange: nil) as? Bool == true)

        let style = NSMutableAttributedString(attributedString: original)
        // Force a real split of a plain w:r immediately beside a field.
        let slice = NSRange(location: prose.location + 1, length: 3)
        style.addAttribute(.foregroundColor, value: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), range: slice)
        style.addAttribute(.backgroundColor, value: NSColor.yellow, range: slice)
        style.addAttribute(.superscript, value: 1, range: slice)
        let result = try OOXMLPackage(data: sample.applying(original: .init(attributedString: original),
                                                       edited: .init(attributedString: style)))
        #expect(try texts(result) == texts(sample))
        #expect(try result.penaltyCalculations() == sample.penaltyCalculations())
        let sourceControls = try PenaltyML.controls(in: PenaltyML.parse(main(sample))).map(PenaltyML.signature)
        #expect(try PenaltyML.controls(in: PenaltyML.parse(main(result))).map(PenaltyML.signature) == sourceControls)
        #expect(result.parts.filter { $0.key != OOXMLPackage.mainDocumentPath }
                == sample.parts.filter { $0.key != OOXMLPackage.mainDocumentPath })
        let reopened = OOXMLEditorSnapshot(attributedString: try project(result))
        #expect(reopened.textStyle(atUTF16Offset: slice.location)?.foregroundRGB == "FF0000")
        #expect(reopened.textStyle(atUTF16Offset: slice.location)?.highlightRGB == "FFFF00")
        #expect(reopened.textStyle(atUTF16Offset: slice.location)?.verticalPosition == 1)
        let second = try OOXMLPackage(data: result.settingPenaltyCalculation(group: "p1", values: ["debt": "ЕЖЗИ"]))
        #expect(try texts(second).filter { $0.contains("ЕЖЗИ") }.count == 2)
        #expect(try second.penaltyCalculations().first?.fields.first(where: { $0.key == "debt" })?.copiesDiffer == false)

        style.addAttribute(.foregroundColor, value: NSColor.red, range: field)
        #expect(throws: OOXMLPenaltyCalculationError.unsupportedCalculation) {
            _ = try sample.applying(original: .init(attributedString: original), edited: .init(attributedString: style))
        }
    }

    @Test("An unsupported arbitrary highlight does not masquerade as an editable Word highlight")
    func rejectsNonWordHighlightColor() throws {
        let sample = try insert(draft("AFTER"))
        let imported = try NSAttributedString(data: sample.originalData,
            options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil)
        let original = try sample.editorProjection(from: imported).attributedString
        let copy = NSMutableAttributedString(attributedString: original)
        let range = (original.string as NSString).range(of: "AFTER")
        copy.addAttribute(.backgroundColor, value: NSColor(srgbRed: 0.1, green: 0.2, blue: 0.3, alpha: 1), range: range)
        #expect(throws: OOXMLPackageError.unsafeRunFormatting) {
            try sample.validate(original: .init(attributedString: original), edited: .init(attributedString: copy))
        }
    }

    @Test("Bypass API cannot format a field, erase its group seam, or reshape its linked grid")
    func protectsAllOrdinaryWriters() throws {
        let sample = try insert(draft("BEFORE"))
        let imported = try NSAttributedString(data: sample.originalData,
            options: [.documentType: NSAttributedString.DocumentType.officeOpenXML], documentAttributes: nil)
        let actual = try sample.editorProjection(from: imported).attributedString
        let baseline = OOXMLEditorSnapshot(attributedString: actual)
        let field = (actual.string as NSString).range(of: "—")
        let formatting = NSMutableAttributedString(attributedString: actual)
        formatting.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: field)
        #expect(throws: OOXMLPenaltyCalculationError.unsupportedCalculation) {
            try sample.validate(original: baseline, edited: OOXMLEditorSnapshot(attributedString: formatting))
        }

        let structural = NSMutableAttributedString(attributedString: actual)
        let seam = (actual.string as NSString).range(of: "Показатель")
        structural.insert(NSAttributedString(string: "ПОДМЕНА\n"), at: seam.location)
        #expect(throws: (any Error).self) {
            try sample.validate(original: baseline, edited: OOXMLEditorSnapshot(attributedString: structural))
        }

        let table = try #require(sample.tableCatalog().tables.first)
        #expect(throws: OOXMLPenaltyCalculationError.protectedDestination) {
            _ = try sample.editingTableStructure(tableID: table.id, row: 1, column: 1, edit: .deleteRow)
        }
        #expect(throws: OOXMLPenaltyCalculationError.protectedDestination) {
            _ = try sample.mergingTableCells(tableID: table.id, topRow: 0, leftColumn: 0, bottomRow: 0, rightColumn: 1)
        }
    }

    @Test("Duplicate Word IDs, newlines and absent verified destinations fail closed")
    func refusesUnsafeScope() throws {
        let original = try insert(draft())
        #expect(throws: OOXMLPenaltyCalculationError.invalidValue) {
            _ = try original.settingPenaltyCalculation(group: "p1", values: ["rate":"A\nB"])
        }
        #expect(throws: OOXMLPenaltyCalculationError.unsupportedCalculation) {
            _ = try original.settingPenaltyCalculation(group: "p999", values: ["rate":"A"])
        }
        let xml = try PenaltyML.parse(main(original))
        let controls = try PenaltyML.controls(in: xml)
        let id = try #require(PenaltyML.controlID(controls[0]))
        let value = try #require(PenaltyML.child(controls[1], "sdtPr").flatMap { PenaltyML.child($0, "id") })
        value.removeAttribute(forName: "w:val")
        value.addAttribute(XMLNode.attribute(withName:"w:val",uri:PenaltyML.word,stringValue:String(id)) as! XMLNode)
        let duplicate = try OOXMLPackage(data: original.dataByUpdatingParts(
            updating:[OOXMLPackage.mainDocumentPath:xml.xmlData(options:[.nodePreserveAll])]))
        #expect(try duplicate.penaltyCalculations().isEmpty)
        #expect(throws: OOXMLPenaltyCalculationError.unsupportedCalculation) {
            _ = try duplicate.settingPenaltyCalculation(group: "p1", values: ["rate":"A"])
        }
    }
}
#endif
