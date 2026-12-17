#if os(macOS)
import AppKit
import Foundation

extension OOXMLPackage {
    /// Materialize an ordinary, native untitled draft for its first structural
    /// OOXML edit. This does not open or write a file and is never applied to
    /// an existing DOCX, RTF, or plain-text package.
    public static func tableDraft(
        from content: NSAttributedString, pageLayout: OOXMLPageLayout
    ) throws -> OOXMLPackage {
        let textRange = NSRange(location: 0, length: content.length)
        var unsupported = false
        content.enumerateAttributes(in: textRange) { attrs, _, stop in
            let paragraph = attrs[.paragraphStyle] as? NSParagraphStyle
            if attrs[.attachment] != nil || attrs[.link] != nil || attrs[.backgroundColor] != nil
                || attrs[.shadow] != nil || attrs[.textEffect] != nil
                || attrs[.ooxmlTableCellID] != nil || attrs[.ooxmlDrawingID] != nil
                || attrs[.ooxmlSyntheticSectionBreak] != nil
                || paragraph?.textBlocks.isEmpty == false || paragraph?.textLists.isEmpty == false {
                unsupported = true
                stop.pointee = true
            }
        }
        guard !unsupported, !content.string.contains(OOXMLImageCatalog.objectCharacter),
              pageLayout.columnCount == 1, pageLayout.customColumns.isEmpty else {
            throw OOXMLPackageError.unsafeStructuralParagraphEdit
        }

        let exported = try content.data(
            from: textRange, documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML]
        )
        let base = try OOXMLPackage(data: exported)
        guard let main = base.parts[mainDocumentPath] else { throw OOXMLPackageError.missingMainDocument }
        let xml = try XMLDocument(data: main, options: [.nodePreserveAll])
        try OOXMLDocumentXML.materializeLiteralSpaceNodes(in: xml)
        guard let root = xml.rootElement(), let body = root.elements(forName: "w:body").first else {
            throw OOXMLPackageError.unsafeStructuralParagraphEdit
        }
        let bodyElements = (body.children ?? []).compactMap { $0 as? XMLElement }
        guard bodyElements.allSatisfy({ ["w:p", "w:sectPr"].contains($0.name ?? "") }),
              body.elements(forName: "w:sectPr").count <= 1 else {
            throw OOXMLPackageError.unsafeStructuralParagraphEdit
        }

        // TextKit's untitled contents do not have a final paragraph terminator.
        // AppKit's DOCX writer treats the final Return as one, eliding a real
        // empty paragraph. Add only that exact missing anchor, never a guess.
        let expected = content.string.components(separatedBy: "\n")
        let generated = try OOXMLDocumentXML(data: main).paragraphTexts
        func sameText(_ lhs: [String], _ rhs: [String]) -> Bool {
            lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.utf16.elementsEqual($1.utf16) }
        }
        let existing = body.elements(forName: "w:p")
        let section = body.elements(forName: "w:sectPr").first ?? XMLElement(name: "w:sectPr")
        if section.parent == nil { body.addChild(section) }
        if !sameText(generated, expected) {
            guard expected.last == "", sameText(generated, Array(expected.dropLast())),
                  let index = body.children?.firstIndex(where: { $0 === section }) else {
                throw OOXMLPackageError.unsafeTextMapping
            }
            let trailing = XMLElement(name: "w:p")
            if let properties = existing.last?.elements(forName: "w:pPr").first?.copy() as? XMLElement {
                trailing.addChild(properties)
            }
            body.insertChild(trailing, at: index)
        }

        let style = OOXMLEditorSnapshot(attributedString: content)
        for (index, paragraph) in body.elements(forName: "w:p").enumerated() {
            let paragraphStyle = style.paragraphs.indices.contains(index)
                ? style.paragraphs[index].style : style.paragraphs.last?.style
            try normalizeDraftParagraph(paragraph, style: paragraphStyle)
        }
        try setDraftSection(section, layout: pageLayout)
        let updatedMain = xml.xmlData(options: [.nodePreserveAll])
        guard sameText(try OOXMLDocumentXML(data: updatedMain).paragraphTexts, expected) else {
            throw OOXMLPackageError.unsafeTextMapping
        }
        return try OOXMLPackage(data: base.dataByUpdatingParts(updating: [mainDocumentPath: updatedMain]))
    }

    private static let draftRunOrder = [
        "rFonts", "b", "bCs", "i", "iCs", "caps", "smallCaps", "strike", "dstrike",
        "outline", "shadow", "emboss", "imprint", "noProof", "snapToGrid", "vanish", "webHidden",
        "color", "spacing", "w", "kern", "position", "sz", "szCs", "highlight", "u",
        "effect", "bdr", "shd", "fitText", "vertAlign", "rtl", "cs", "em", "lang"
    ]

    private static func normalizeDraftParagraph(
        _ paragraph: XMLElement, style: OOXMLEditorParagraphStyle?
    ) throws {
        for node in (paragraph.children ?? []).compactMap({ $0 as? XMLElement }) {
            switch node.name {
            case "w:pPr":
                // These common AppKit-produced properties have malformed
                // attribute names/order (e.g. w:first-line) and incomplete
                // line spacing. Recreate the supported subset from the source.
                guard (node.children ?? []).allSatisfy({ child in
                    child.kind == .text && child.stringValue?.allSatisfy(\.isWhitespace) == true
                        || ["w:tabs", "w:spacing", "w:ind", "w:jc"].contains(child.name ?? "")
                }) else { throw OOXMLPackageError.unsafeStructuralParagraphEdit }
                node.detach()
            case "w:r":
                let elements = (node.children ?? []).compactMap { $0 as? XMLElement }
                guard elements.allSatisfy({ ["w:rPr", "w:t", "w:tab", "w:br", "w:cr"].contains($0.name ?? "") }),
                      node.elements(forName: "w:rPr").count <= 1 else {
                    throw OOXMLPackageError.unsafeStructuralParagraphEdit
                }
                if let properties = node.elements(forName: "w:rPr").first {
                    var reordered: [(Int, XMLElement)] = []
                    for property in (properties.children ?? []).compactMap({ $0 as? XMLElement }) {
                        if property.name == "w:sz-cs" { property.name = "w:szCs" }
                        guard let name = property.name, name.hasPrefix("w:"),
                              let position = draftRunOrder.firstIndex(of: String(name.dropFirst(2))) else {
                            throw OOXMLPackageError.unsafeStructuralParagraphEdit
                        }
                        reordered.append((position, property))
                    }
                    guard Set(reordered.map { $0.0 }).count == reordered.count else {
                        throw OOXMLPackageError.unsafeStructuralParagraphEdit
                    }
                    for node in properties.children ?? [] { node.detach() }
                    for (_, property) in reordered.sorted(by: { $0.0 < $1.0 }) { properties.addChild(property) }
                }
            default:
                throw OOXMLPackageError.unsafeStructuralParagraphEdit
            }
        }
        guard let style, style != .init(), style.numberingID == nil, style.numberingLevel == nil else {
            if style?.numberingID != nil || style?.numberingLevel != nil { throw OOXMLPackageError.unsafeStructuralParagraphEdit }
            return
        }
        let properties = XMLElement(name: "w:pPr")
        if !style.tabStops.isEmpty {
            let tabs = XMLElement(name: "w:tabs")
            for stop in style.tabStops.sorted(by: { $0.locationPoints < $1.locationPoints }) {
                tabs.addChild(draftElement("tab", attributes: [
                    "val": stop.alignment == .both ? "left" : stop.alignment.rawValue,
                    "pos": try draftTwips(stop.locationPoints)
                ]))
            }
            properties.addChild(tabs)
        }
        var spacing = [
            "before": try draftTwips(max(0, style.spacingBeforePoints)),
            "after": try draftTwips(max(0, style.spacingAfterPoints))
        ]
        if style.minimumLineHeightPoints > 0 {
            spacing["line"] = try draftTwips(style.minimumLineHeightPoints)
            spacing["lineRule"] = abs(style.maximumLineHeightPoints - style.minimumLineHeightPoints) < 0.001 ? "exact" : "atLeast"
        } else if style.lineHeightMultiple > 0 {
            spacing["line"] = try draftTwips(style.lineHeightMultiple * 12)
            spacing["lineRule"] = "auto"
        }
        properties.addChild(draftElement("spacing", attributes: spacing))
        properties.addChild(draftElement("ind", attributes: [
            "left": try draftTwips(style.leftIndentPoints),
            "right": try draftTwips(style.rightIndentPoints),
            style.firstLineIndentPoints < 0 ? "hanging" : "firstLine": try draftTwips(abs(style.firstLineIndentPoints))
        ]))
        properties.addChild(draftElement("jc", attributes: ["val": style.alignment.rawValue]))
        paragraph.insertChild(properties, at: 0)
    }

    private static func setDraftSection(_ section: XMLElement, layout: OOXMLPageLayout) throws {
        guard (section.children ?? []).compactMap({ $0 as? XMLElement }).allSatisfy({
            ["w:pgSz", "w:pgMar", "w:cols", "w:docGrid"].contains($0.name ?? "")
        }) else { throw OOXMLPackageError.unsafeStructuralParagraphEdit }
        for child in section.children ?? [] { child.detach() }
        section.addChild(draftElement("pgSz", attributes: [
            "w": try draftTwips(layout.widthPoints), "h": try draftTwips(layout.heightPoints),
            "orient": layout.orientation.rawValue
        ]))
        section.addChild(draftElement("pgMar", attributes: [
            "top": try draftTwips(layout.marginTopPoints), "right": try draftTwips(layout.marginRightPoints),
            "bottom": try draftTwips(layout.marginBottomPoints), "left": try draftTwips(layout.marginLeftPoints),
            "header": try draftTwips(layout.headerDistancePoints), "footer": try draftTwips(layout.footerDistancePoints),
            "gutter": try draftTwips(layout.gutterPoints)
        ]))
        if let pitch = layout.documentGridLinePitchPoints {
            section.addChild(draftElement("docGrid", attributes: ["linePitch": try draftTwips(pitch)]))
        }
    }

    private static func draftElement(_ name: String, attributes: [String: String]) -> XMLElement {
        let element = XMLElement(name: "w:" + name)
        for (key, value) in attributes.sorted(by: { $0.key < $1.key }) {
            if let attribute = XMLNode.attribute(withName: "w:" + key, stringValue: value) as? XMLNode {
                element.addAttribute(attribute)
            }
        }
        return element
    }

    private static func draftTwips(_ points: Double) throws -> String {
        guard points.isFinite, abs(points) <= 10_000 else { throw OOXMLPackageError.unsafeStructuralParagraphEdit }
        return String(Int((points * 20).rounded()))
    }
}
#endif
