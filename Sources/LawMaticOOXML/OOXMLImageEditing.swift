#if os(macOS)
import Foundation

public extension OOXMLPackage {
    func updatingImage(
        id: String,
        widthPoints: Double,
        heightPoints: Double,
        replacementData: Data? = nil
    ) throws -> Data {
        guard let descriptor = try imageCatalog().first(where: { $0.id == id }),
              let sourceData = parts[descriptor.sourcePartPath] else {
            throw OOXMLPackageError.unsafeDrawingEdit
        }
        let document = try XMLDocument(data: sourceData, options: [.nodePreserveAll])
        guard let drawing = try Self.findDrawing(
            relationshipID: descriptor.relationshipID,
            stableID: descriptor.id,
            in: document
        ) else { throw OOXMLPackageError.unsafeDrawingEdit }

        let cx = String(Int64((max(1, widthPoints) * 12_700).rounded()))
        let cy = String(Int64((max(1, heightPoints) * 12_700).rounded()))
        let extentNodes = try drawing.nodes(forXPath: ".//*[local-name()='extent' or local-name()='ext']")
            .compactMap { $0 as? XMLElement }
        for extent in extentNodes where extent.imageEditAttribute(localName: "cx") != nil {
            extent.imageEditSetAttribute(localName: "cx", value: cx)
            extent.imageEditSetAttribute(localName: "cy", value: cy)
        }

        var updatedParts = parts
        updatedParts[descriptor.sourcePartPath] = document.xmlData(options: [.nodePreserveAll])
        if let replacementData, let mediaPath = descriptor.mediaPath {
            updatedParts[mediaPath] = replacementData
        }
        return try Self.createArchive(parts: updatedParts)
    }

    func removingImage(id: String) throws -> Data {
        let catalog = try imageCatalog()
        guard let descriptor = catalog.first(where: { $0.id == id }),
              let sourceData = parts[descriptor.sourcePartPath] else {
            throw OOXMLPackageError.unsafeDrawingEdit
        }
        let document = try XMLDocument(data: sourceData, options: [.nodePreserveAll])
        guard let drawing = try Self.findDrawing(
            relationshipID: descriptor.relationshipID,
            stableID: descriptor.id,
            in: document
        ) else { throw OOXMLPackageError.unsafeDrawingEdit }

        if let run = drawing.imageEditAncestor(localName: "r") {
            let meaningfulChildren = run.children?.compactMap { $0 as? XMLElement }.filter {
                $0.imageEditLocalName != "rPr"
            } ?? []
            if meaningfulChildren.count == 1 {
                run.detach()
            } else {
                drawing.detach()
            }
        } else {
            drawing.detach()
        }

        var updatedParts = parts
        updatedParts[descriptor.sourcePartPath] = document.xmlData(options: [.nodePreserveAll])

        let relationshipPath = Self.relationshipPath(for: descriptor.sourcePartPath)
        if let relationshipData = updatedParts[relationshipPath] {
            let relationships = try XMLDocument(data: relationshipData, options: [.nodePreserveAll])
            let nodes = try relationships.nodes(forXPath: "//*[local-name()='Relationship']")
                .compactMap { $0 as? XMLElement }
            nodes.first {
                $0.imageEditAttribute(localName: "Id") == descriptor.relationshipID
            }?.detach()
            updatedParts[relationshipPath] = relationships.xmlData(options: [.nodePreserveAll])
        }

        if let mediaPath = descriptor.mediaPath,
           !catalog.contains(where: { $0.id != id && $0.mediaPath == mediaPath }) {
            updatedParts.removeValue(forKey: mediaPath)
        }
        return try Self.createArchive(parts: updatedParts)
    }

    func movingFloatingImage(id: String, pageXPoints: Double, pageYPoints: Double) throws -> Data {
        guard let descriptor = try imageCatalog().first(where: { $0.id == id }),
              descriptor.placement == .floating
                || descriptor.placement == .headerFloating
                || descriptor.placement == .footerFloating,
              let sourceData = parts[descriptor.sourcePartPath] else {
            throw OOXMLPackageError.unsafeDrawingEdit
        }
        let document = try XMLDocument(data: sourceData, options: [.nodePreserveAll])
        guard let drawing = try Self.findDrawing(
            relationshipID: descriptor.relationshipID,
            stableID: descriptor.id,
            in: document
        ),
        let anchor = try drawing.nodes(forXPath: ".//*[local-name()='anchor']").first as? XMLElement else {
            throw OOXMLPackageError.unsafeDrawingEdit
        }
        try Self.setAxisPosition(
            name: "positionH",
            points: pageXPoints,
            in: anchor
        )
        try Self.setAxisPosition(
            name: "positionV",
            points: pageYPoints,
            in: anchor
        )

        var updatedParts = parts
        updatedParts[descriptor.sourcePartPath] = document.xmlData(options: [.nodePreserveAll])
        return try Self.createArchive(parts: updatedParts)
    }

    func insertingInlineImage(
        data: Data,
        fileExtension: String,
        widthPoints: Double,
        heightPoints: Double,
        atEditorUTF16Location location: Int,
        editorText: String,
        name: String = "LawMatic image"
    ) throws -> Data {
        guard var documentData = parts[Self.mainDocumentPath] else {
            throw OOXMLPackageError.missingMainDocument
        }

        var updatedParts = parts
        let normalizedExtension = Self.normalizedImageExtension(fileExtension)
        let mediaPath = Self.nextMediaPath(extension: normalizedExtension, parts: updatedParts)
        let relationshipPath = "word/_rels/document.xml.rels"
        let relationshipResult = try Self.addImageRelationship(
            to: updatedParts[relationshipPath],
            target: "media/\((mediaPath as NSString).lastPathComponent)"
        )
        updatedParts[relationshipPath] = relationshipResult.data
        updatedParts[mediaPath] = data
        updatedParts["[Content_Types].xml"] = try Self.addImageContentType(
            to: updatedParts["[Content_Types].xml"],
            extension: normalizedExtension
        )

        documentData = try Self.insertDrawing(
            into: documentData,
            relationshipID: relationshipResult.identifier,
            widthPoints: widthPoints,
            heightPoints: heightPoints,
            atEditorUTF16Location: location,
            editorText: editorText,
            name: name
        )
        updatedParts[Self.mainDocumentPath] = documentData
        return try Self.createArchive(parts: updatedParts)
    }

    private static func insertDrawing(
        into data: Data,
        relationshipID: String,
        widthPoints: Double,
        heightPoints: Double,
        atEditorUTF16Location location: Int,
        editorText: String,
        name: String
    ) throws -> Data {
        let document = try XMLDocument(data: data, options: [.nodePreserveAll])
        let paragraphs = try document.nodes(forXPath: "//*[local-name()='body']//*[local-name()='p']")
            .compactMap { $0 as? XMLElement }
        let editorParagraphs = OOXMLDocumentXML.editorParagraphTexts(editorText)
        guard paragraphs.count == editorParagraphs.count else {
            throw OOXMLPackageError.unsafeTextMapping
        }

        var cursor = 0
        var targetParagraphIndex = max(0, paragraphs.count - 1)
        var localOffset = 0
        for (index, paragraphText) in editorParagraphs.enumerated() {
            let length = (paragraphText as NSString).length
            if location <= cursor + length {
                targetParagraphIndex = index
                localOffset = max(0, location - cursor)
                break
            }
            cursor += length + 1
        }
        guard paragraphs.indices.contains(targetParagraphIndex) else {
            throw OOXMLPackageError.unsafeTextMapping
        }

        let paragraph = paragraphs[targetParagraphIndex]
        let drawing = try drawingElement(
            relationshipID: relationshipID,
            widthPoints: widthPoints,
            heightPoints: heightPoints,
            document: document,
            name: name
        )
        let content = try paragraph.nodes(forXPath: ".//*[local-name()='t' or local-name()='drawing']")
        var logicalOffset = 0
        var inserted = false

        for node in content {
            guard let element = node as? XMLElement else { continue }
            if element.imageEditLocalName == "drawing" {
                if logicalOffset >= localOffset {
                    insertDrawingRun(drawing, before: element, paragraph: paragraph)
                    inserted = true
                    break
                }
                logicalOffset += 1
                continue
            }

            let value = element.stringValue ?? ""
            let length = (value as NSString).length
            if localOffset <= logicalOffset + length {
                let split = max(0, min(length, localOffset - logicalOffset))
                let nsValue = value as NSString
                let before = nsValue.substring(with: NSRange(location: 0, length: split))
                let after = nsValue.substring(
                    with: NSRange(location: split, length: length - split)
                )
                element.stringValue = before
                element.imageEditSetXMLSpace(for: before)

                guard let run = element.imageEditAncestor(localName: "r"),
                      let textIndex = run.children?.firstIndex(where: { $0 === element }) else {
                    throw OOXMLPackageError.unsafeTextMapping
                }
                run.insertChild(drawing, at: textIndex + 1)
                if !after.isEmpty {
                    let trailingText = XMLElement(name: element.name ?? "w:t", stringValue: after)
                    trailingText.imageEditSetXMLSpace(for: after)
                    run.insertChild(trailingText, at: textIndex + 2)
                }
                inserted = true
                break
            }
            logicalOffset += length
        }

        if !inserted {
            let run = XMLElement(name: "w:r")
            run.addChild(drawing)
            paragraph.addChild(run)
        }
        return document.xmlData(options: [.nodePreserveAll])
    }

    private static func insertDrawingRun(
        _ drawing: XMLElement,
        before existingDrawing: XMLElement,
        paragraph: XMLElement
    ) {
        let run = XMLElement(name: "w:r")
        run.addChild(drawing)
        if let existingRun = existingDrawing.imageEditAncestor(localName: "r"),
           let parent = existingRun.parent as? XMLElement,
           let index = parent.children?.firstIndex(where: { $0 === existingRun }) {
            parent.insertChild(run, at: index)
        } else {
            paragraph.addChild(run)
        }
    }

    private static func drawingElement(
        relationshipID: String,
        widthPoints: Double,
        heightPoints: Double,
        document: XMLDocument,
        name: String
    ) throws -> XMLElement {
        let cx = Int64((widthPoints * 12_700).rounded())
        let cy = Int64((heightPoints * 12_700).rounded())
        let existingIDs = try document.nodes(forXPath: "//*[local-name()='docPr']/@id")
            .compactMap { Int($0.stringValue ?? "") }
        let docPropertyID = (existingIDs.max() ?? 0) + 1
        let escapedName = name
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
        let fragment = """
        <w:drawing xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
                   xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
                   xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
                   xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture"
                   xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <wp:inline distT="0" distB="0" distL="0" distR="0">
            <wp:extent cx="\(cx)" cy="\(cy)"/>
            <wp:effectExtent l="0" t="0" r="0" b="0"/>
            <wp:docPr id="\(docPropertyID)" name="\(escapedName)"/>
            <wp:cNvGraphicFramePr><a:graphicFrameLocks noChangeAspect="1"/></wp:cNvGraphicFramePr>
            <a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">
              <pic:pic><pic:nvPicPr><pic:cNvPr id="0" name="\(escapedName)"/><pic:cNvPicPr/></pic:nvPicPr>
                <pic:blipFill><a:blip r:embed="\(relationshipID)"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>
                <pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="\(cx)" cy="\(cy)"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr>
              </pic:pic>
            </a:graphicData></a:graphic>
          </wp:inline>
        </w:drawing>
        """
        let fragmentDocument = try XMLDocument(xmlString: fragment, options: [.nodePreserveAll])
        guard let root = fragmentDocument.rootElement()?.copy() as? XMLElement else {
            throw OOXMLPackageError.invalidPackage
        }
        return root
    }

    private static func addImageRelationship(
        to existingData: Data?,
        target: String
    ) throws -> (data: Data, identifier: String) {
        let document: XMLDocument
        if let existingData {
            document = try XMLDocument(data: existingData, options: [.nodePreserveAll])
        } else {
            document = try XMLDocument(
                xmlString: "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"/>",
                options: [.nodePreserveAll]
            )
        }
        guard let root = document.rootElement() else { throw OOXMLPackageError.invalidPackage }
        let identifiers = (try? document.nodes(forXPath: "//*[local-name()='Relationship']/@Id"))?
            .compactMap { $0.stringValue } ?? []
        let numericIDs = identifiers.compactMap { value -> Int? in
            guard value.hasPrefix("rId") else { return nil }
            return Int(value.dropFirst(3))
        }
        var number = (numericIDs.max() ?? 0) + 1
        var identifier = "rId\(number)"
        while identifiers.contains(identifier) {
            number += 1
            identifier = "rId\(number)"
        }

        let relationship = XMLElement(name: "Relationship")
        relationship.addAttribute(XMLNode.attribute(withName: "Id", stringValue: identifier) as! XMLNode)
        relationship.addAttribute(
            XMLNode.attribute(
                withName: "Type",
                stringValue: "http://schemas.openxmlformats.org/officeDocument/2006/relationships/image"
            ) as! XMLNode
        )
        relationship.addAttribute(XMLNode.attribute(withName: "Target", stringValue: target) as! XMLNode)
        root.addChild(relationship)
        return (document.xmlData(options: [.nodePreserveAll]), identifier)
    }

    private static func findDrawing(
        relationshipID: String,
        stableID: String,
        in document: XMLDocument
    ) throws -> XMLElement? {
        let expectedDocID = stableID.split(separator: "#").dropFirst().first.map(String.init)
        let drawings = try document.nodes(forXPath: "//*[local-name()='drawing']")
            .compactMap { $0 as? XMLElement }
        return try drawings.first { drawing in
            let blip = try drawing.nodes(forXPath: ".//*[local-name()='blip']").first as? XMLElement
            guard blip?.imageEditAttribute(localName: "embed") == relationshipID
                    || blip?.imageEditAttribute(localName: "link") == relationshipID else { return false }
            guard let expectedDocID else { return true }
            let properties = try drawing.nodes(forXPath: ".//*[local-name()='docPr']").first as? XMLElement
            return properties?.imageEditAttribute(localName: "id") == expectedDocID
        }
    }

    private static func setAxisPosition(name: String, points: Double, in anchor: XMLElement) throws {
        guard let position = try anchor.nodes(forXPath: "./*[local-name()='\(name)']").first as? XMLElement else {
            throw OOXMLPackageError.unsafeDrawingEdit
        }
        position.imageEditSetAttribute(localName: "relativeFrom", value: "page")
        let alignments = try position.nodes(forXPath: "./*[local-name()='align']")
        for alignment in alignments { alignment.detach() }
        let offset: XMLElement
        if let existing = try position.nodes(forXPath: "./*[local-name()='posOffset']").first as? XMLElement {
            offset = existing
        } else {
            offset = XMLElement(name: "wp:posOffset")
            position.addChild(offset)
        }
        offset.stringValue = String(Int64((points * 12_700).rounded()))
    }

    private static func relationshipPath(for sourcePart: String) -> String {
        let path = sourcePart as NSString
        return (path.deletingLastPathComponent as NSString)
            .appendingPathComponent("_rels/\(path.lastPathComponent).rels")
    }

    private static func addImageContentType(to data: Data?, extension: String) throws -> Data {
        guard let data else { throw OOXMLPackageError.invalidPackage }
        let document = try XMLDocument(data: data, options: [.nodePreserveAll])
        guard let root = document.rootElement() else { throw OOXMLPackageError.invalidPackage }
        let defaults = try document.nodes(forXPath: "//*[local-name()='Default']")
            .compactMap { $0 as? XMLElement }
        if defaults.contains(where: {
            $0.attributes?.contains(where: {
                $0.name == "Extension" && $0.stringValue?.lowercased() == `extension`
            }) == true
        }) {
            return data
        }

        let element = XMLElement(name: "Default")
        element.addAttribute(XMLNode.attribute(withName: "Extension", stringValue: `extension`) as! XMLNode)
        element.addAttribute(
            XMLNode.attribute(
                withName: "ContentType",
                stringValue: imageMIMEType(for: `extension`)
            ) as! XMLNode
        )
        root.addChild(element)
        return document.xmlData(options: [.nodePreserveAll])
    }

    private static func nextMediaPath(extension: String, parts: [String: Data]) -> String {
        var index = 1
        while parts["word/media/image\(index).\(`extension`)"] != nil { index += 1 }
        return "word/media/image\(index).\(`extension`)"
    }

    private static func normalizedImageExtension(_ value: String) -> String {
        switch value.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) {
        case "jpg", "jpeg": return "jpeg"
        case "tif", "tiff": return "tiff"
        case "gif": return "gif"
        default: return "png"
        }
    }

    private static func imageMIMEType(for extension: String) -> String {
        switch `extension` {
        case "jpeg": return "image/jpeg"
        case "tiff": return "image/tiff"
        case "gif": return "image/gif"
        default: return "image/png"
        }
    }
}

private extension XMLNode {
    var imageEditLocalName: String? {
        localName ?? name?.split(separator: ":").last.map(String.init)
    }

    func imageEditAncestor(localName: String) -> XMLElement? {
        var node = parent
        while let current = node {
            if current.imageEditLocalName == localName { return current as? XMLElement }
            node = current.parent
        }
        return nil
    }
}

private extension XMLElement {
    func imageEditSetXMLSpace(for value: String) {
        removeAttribute(forName: "xml:space")
        if value.first?.isWhitespace == true || value.last?.isWhitespace == true {
            addAttribute(XMLNode.attribute(withName: "xml:space", stringValue: "preserve") as! XMLNode)
        }
    }

    func imageEditAttribute(localName: String) -> String? {
        attributes?.first {
            ($0.localName ?? $0.name?.split(separator: ":").last.map(String.init)) == localName
        }?.stringValue
    }

    func imageEditSetAttribute(localName: String, value: String) {
        if let attribute = attributes?.first(where: {
            ($0.localName ?? $0.name?.split(separator: ":").last.map(String.init)) == localName
        }) {
            attribute.stringValue = value
        } else {
            addAttribute(XMLNode.attribute(withName: localName, stringValue: value) as! XMLNode)
        }
    }
}
#endif
