#if os(macOS)
import AppKit
import Foundation

public extension NSAttributedString.Key {
    static let ooxmlDrawingID = NSAttributedString.Key("com.lawmatic.ooxml.drawing-id")
    static let ooxmlFloatingAnchor = NSAttributedString.Key("com.lawmatic.ooxml.floating-anchor")
}

public struct OOXMLImageAxisPosition: Equatable, Sendable {
    public let relativeFrom: String
    public let offsetPoints: Double?
    public let alignment: String?

    public init(relativeFrom: String, offsetPoints: Double?, alignment: String?) {
        self.relativeFrom = relativeFrom
        self.offsetPoints = offsetPoints
        self.alignment = alignment
    }
}

public struct OOXMLImageDescriptor: Identifiable, Equatable, @unchecked Sendable {
    public enum Placement: String, Sendable {
        case inline
        case floating
        case headerInline
        case headerFloating
        case footerInline
        case footerFloating
    }

    public enum WrapMode: String, Sendable {
        case none
        case square
        case tight
        case through
        case topAndBottom
    }

    public let id: String
    public let sourcePartPath: String
    public let relationshipID: String
    public let mediaPath: String?
    public let contentType: String?
    public let imageData: Data?
    public let placement: Placement
    public let paragraphIndex: Int?
    public let offsetInParagraphUTF16: Int
    public let editorUTF16Location: Int?
    public let widthPoints: Double
    public let heightPoints: Double
    public let horizontalPosition: OOXMLImageAxisPosition?
    public let verticalPosition: OOXMLImageAxisPosition?
    public let wrapMode: WrapMode
    public let distanceTopPoints: Double
    public let distanceRightPoints: Double
    public let distanceBottomPoints: Double
    public let distanceLeftPoints: Double
    public let isBehindText: Bool
    public let name: String?
    public let alternativeText: String?
    public let floatingImport: OOXMLFloatingImport?
    public let canEditPagePosition: Bool
    public let crop: OOXMLPictureCrop?
    public let hasUnsupportedInlineCrop: Bool

    public var canEditCrop: Bool { crop != nil }

    var editorInlineImage: NSImage? {
        if hasUnsupportedInlineCrop { return nil }
        guard let crop, crop != .zero else { return image }
        guard let imageData, let source = OOXMLPictureCrop.raster(from: imageData),
              let cropped = crop.croppedRaster(source) else { return nil }
        return NSImage(cgImage: cropped, size: NSSize(width: widthPoints, height: heightPoints))
    }

    public var image: NSImage? {
        imageData.flatMap(NSImage.init(data:))
    }

    func withEditorLocation(_ location: Int) -> Self {
        Self(
            id: id,
            sourcePartPath: sourcePartPath,
            relationshipID: relationshipID,
            mediaPath: mediaPath,
            contentType: contentType,
            imageData: imageData,
            placement: placement,
            paragraphIndex: paragraphIndex,
            offsetInParagraphUTF16: offsetInParagraphUTF16,
            editorUTF16Location: location,
            widthPoints: widthPoints,
            heightPoints: heightPoints,
            horizontalPosition: horizontalPosition,
            verticalPosition: verticalPosition,
            wrapMode: wrapMode,
            distanceTopPoints: distanceTopPoints,
            distanceRightPoints: distanceRightPoints,
            distanceBottomPoints: distanceBottomPoints,
            distanceLeftPoints: distanceLeftPoints,
            isBehindText: isBehindText,
            name: name,
            alternativeText: alternativeText,
            floatingImport: floatingImport,
            canEditPagePosition: canEditPagePosition,
            crop: crop,
            hasUnsupportedInlineCrop: hasUnsupportedInlineCrop
        )
    }
}

public struct OOXMLEditorProjection: @unchecked Sendable {
    public let attributedString: NSAttributedString
    public let images: [OOXMLImageDescriptor]

    public init(attributedString: NSAttributedString, images: [OOXMLImageDescriptor]) {
        self.attributedString = attributedString
        self.images = images
    }
}

enum OOXMLImageCatalog {
    static let objectCharacter = "\u{FFFC}"
    private static let emuPerPoint = 12_700.0

    static func read(parts: [String: Data]) throws -> [OOXMLImageDescriptor] {
        var sourceParts = [OOXMLPackage.mainDocumentPath]
        sourceParts += parts.keys.filter {
            ($0.hasPrefix("word/header") || $0.hasPrefix("word/footer")) && $0.hasSuffix(".xml")
        }.sorted()

        return try sourceParts.flatMap { sourcePath -> [OOXMLImageDescriptor] in
            guard let data = parts[sourcePath] else { return [] }
            let relationships = try relationshipMap(for: sourcePath, parts: parts)
            let document = try XMLDocument(data: data, options: [.nodePreserveAll])
            let paragraphNodes = try document.nodes(forXPath: "//*[local-name()='p']")
                .compactMap { $0 as? XMLElement }

            var result: [OOXMLImageDescriptor] = []
            for (paragraphIndex, paragraph) in paragraphNodes.enumerated() {
                // Relative XPath can escape a table/header paragraph context in
                // FoundationXML and repeat drawings from later paragraphs.
                let contentNodes = contentElements(in: paragraph)
                var textOffset = 0
                for element in contentNodes {
                    if element.lmFirstAncestor(localName: "pPr") != nil { continue }
                    if element.lmLocalName == "t" {
                        if element.lmFirstAncestor(localName: "drawing") != nil { continue }
                        textOffset += (OOXMLDocumentXML.literalWordText(in: element) as NSString).length
                        continue
                    }
                    if let localName = element.lmLocalName,
                       ["tab", "br", "cr"].contains(localName),
                       element.lmFirstAncestor(localName: "drawing") == nil {
                        textOffset += 1
                        continue
                    }

                    guard let descriptor = try descriptor(
                        drawing: element,
                        sourcePath: sourcePath,
                        relationshipMap: relationships,
                        parts: parts,
                        paragraphIndex: paragraphIndex,
                        textOffset: textOffset,
                        ordinal: result.count
                    ) else { continue }
                    result.append(descriptor)
                }
            }
            return result
        }
    }

    private static func contentElements(in paragraph: XMLElement) -> [XMLElement] {
        let supported: Set<String> = ["t", "drawing", "tab", "br", "cr"]
        var result: [XMLElement] = []
        func visit(_ element: XMLElement) {
            guard let name = element.lmLocalName else { return }
            if name == "pPr" { return }
            if supported.contains(name) {
                result.append(element)
                if name == "drawing" { return }
            }
            for child in element.children?.compactMap({ $0 as? XMLElement }) ?? [] {
                visit(child)
            }
        }
        for child in paragraph.children?.compactMap({ $0 as? XMLElement }) ?? [] {
            visit(child)
        }
        return result
    }

    private struct Relationship {
        let target: String
        let isExternal: Bool
        let type: String?
    }

    private static func relationshipMap(
        for sourcePath: String,
        parts: [String: Data]
    ) throws -> [String: Relationship] {
        let source = sourcePath as NSString
        let directory = source.deletingLastPathComponent
        let filename = source.lastPathComponent
        let relationshipPath = (directory as NSString)
            .appendingPathComponent("_rels/\(filename).rels")
        guard let data = parts[relationshipPath] else { return [:] }

        let document = try XMLDocument(data: data, options: [.nodePreserveAll])
        let nodes = try document.nodes(forXPath: "//*[local-name()='Relationship']")
        let opc = "http://schemas.openxmlformats.org/package/2006/relationships"
        guard document.rootElement()?.uri == opc else { return [:] }
        var result: [String: Relationship] = [:]
        var ambiguous = Set<String>()
        for node in nodes {
            guard let element = node as? XMLElement, element.uri == opc,
                  let identifier = element.attributeValue(localName: "Id"),
                  let target = element.attributeValue(localName: "Target") else { continue }
            if ambiguous.contains(identifier) { continue }
            if result.removeValue(forKey: identifier) != nil {
                ambiguous.insert(identifier)
                continue
            }
            result[identifier] = Relationship(
                target: target,
                isExternal: element.attributeValue(localName: "TargetMode") == "External",
                type: element.attributeValue(localName: "Type")
            )
        }
        return result
    }

    private static func descriptor(
        drawing: XMLElement,
        sourcePath: String,
        relationshipMap: [String: Relationship],
        parts: [String: Data],
        paragraphIndex: Int?,
        textOffset: Int,
        ordinal: Int
    ) throws -> OOXMLImageDescriptor? {
        guard let blip = drawing.lmImageDescendants(named: "blip").first,
              let relationshipID = blip.attributeValue(localName: "embed")
                ?? blip.attributeValue(localName: "link") else { return nil }

        let inline = drawing.lmImageChildren.first { $0.lmLocalName == "inline" }
        let anchor = drawing.lmImageChildren.first { $0.lmLocalName == "anchor" }
        guard inline != nil || anchor != nil else { return nil }
        let container = inline ?? anchor!

        let extent = container.lmImageChildren.first { $0.lmLocalName == "extent" }
        let transformExtent = container.lmImageDescendants(named: "xfrm")
            .lazy.compactMap { $0.lmImageChildren.first { $0.lmLocalName == "ext" } }.first
        let widthEMU = Double(extent?.attributeValue(localName: "cx") ?? "")
            ?? Double(transformExtent?.attributeValue(localName: "cx") ?? "")
            ?? 1_270_000
        let heightEMU = Double(extent?.attributeValue(localName: "cy") ?? "")
            ?? Double(transformExtent?.attributeValue(localName: "cy") ?? "")
            ?? 1_270_000

        let relationship = relationshipMap[relationshipID]
        let mediaPath = relationship.flatMap {
            $0.isExternal ? nil : resolvedPath(target: $0.target, relativeTo: sourcePath)
        }
        let mediaData = mediaPath.flatMap { parts[$0] }
        let contentType = mediaPath.flatMap { ($0 as NSString).pathExtension.lowercased() }

        let isHeader = sourcePath.hasPrefix("word/header")
        let isFooter = sourcePath.hasPrefix("word/footer")
        let placement: OOXMLImageDescriptor.Placement
        if isHeader {
            placement = inline != nil ? .headerInline : .headerFloating
        } else if isFooter {
            placement = inline != nil ? .footerInline : .footerFloating
        } else {
            placement = inline != nil ? .inline : .floating
        }

        let docProperties = container.lmImageChildren.first { $0.lmLocalName == "docPr" }
        let docID = docProperties?.attributeValue(localName: "id") ?? String(ordinal + 1)
        let stableID = "\(sourcePath)#\(docID)#\(relationshipID)"

        let floating = anchor.map {
            OOXMLFloatingPictureReader.classify(anchor: $0, drawing: drawing, sourcePart: sourcePath,
                                                mediaData: mediaData, relationshipType: relationship?.type)
        }
        let canEditPosition = OOXMLFloatingPictureReader.canEditPagePosition(
            inline: inline, anchor: anchor, drawing: drawing, sourcePart: sourcePath,
            mediaData: mediaData, relationshipType: relationship?.type, floating: floating
        )
        var crop: OOXMLPictureCrop?
        var unsupportedInlineCrop = false
        if let inline, placement == .inline, let fill = OOXMLPictureCrop.fill(in: inline) {
            let read = OOXMLPictureCrop.read(from: fill)
            if let read, canEditPosition || OOXMLFloatingPictureReader.canEditPagePosition(
                inline: inline, anchor: nil, drawing: drawing, sourcePart: sourcePath,
                mediaData: mediaData, relationshipType: relationship?.type, floating: nil, permitsInlineCrop: true
            ) {
                crop = read
            }
            unsupportedInlineCrop = crop == nil && (fill.children ?? []).contains {
                ($0 as? XMLElement)?.localName == "srcRect"
            } && read != .zero
        }
        return OOXMLImageDescriptor(
            id: stableID,
            sourcePartPath: sourcePath,
            relationshipID: relationshipID,
            mediaPath: mediaPath,
            contentType: contentType,
            imageData: mediaData,
            placement: placement,
            paragraphIndex: paragraphIndex,
            offsetInParagraphUTF16: textOffset,
            editorUTF16Location: nil,
            widthPoints: widthEMU / emuPerPoint,
            heightPoints: heightEMU / emuPerPoint,
            horizontalPosition: axisPosition(name: "positionH", in: container),
            verticalPosition: axisPosition(name: "positionV", in: container),
            wrapMode: wrapMode(in: container),
            distanceTopPoints: emuAttribute("distT", element: container),
            distanceRightPoints: emuAttribute("distR", element: container),
            distanceBottomPoints: emuAttribute("distB", element: container),
            distanceLeftPoints: emuAttribute("distL", element: container),
            isBehindText: ["1", "true", "on"].contains(container.attributeValue(localName: "behindDoc") ?? ""),
            name: docProperties?.attributeValue(localName: "name"),
            alternativeText: docProperties?.attributeValue(localName: "descr"),
            floatingImport: floating,
            canEditPagePosition: canEditPosition,
            crop: crop,
            hasUnsupportedInlineCrop: unsupportedInlineCrop
        )
    }

    private static func axisPosition(name: String, in container: XMLElement) -> OOXMLImageAxisPosition? {
        guard let element = container.lmImageChildren.first(where: { $0.lmLocalName == name }) else { return nil }
        let offsetText = element.lmImageChildren.first { $0.lmLocalName == "posOffset" }?.stringValue
        let alignment = element.lmImageChildren.first { $0.lmLocalName == "align" }?.stringValue
        return OOXMLImageAxisPosition(
            relativeFrom: element.attributeValue(localName: "relativeFrom") ?? "paragraph",
            offsetPoints: Double(offsetText ?? "").map { $0 / emuPerPoint },
            alignment: alignment
        )
    }

    private static func wrapMode(in container: XMLElement) -> OOXMLImageDescriptor.WrapMode {
        let names = container.lmImageChildren.compactMap(\.lmLocalName)
        if names.contains("wrapSquare") { return .square }
        if names.contains("wrapTight") { return .tight }
        if names.contains("wrapThrough") { return .through }
        if names.contains("wrapTopAndBottom") { return .topAndBottom }
        return .none
    }

    private static func emuAttribute(_ name: String, element: XMLElement) -> Double {
        (Double(element.attributeValue(localName: name) ?? "") ?? 0) / emuPerPoint
    }

    private static func resolvedPath(target: String, relativeTo sourcePath: String) -> String? {
        guard !target.hasPrefix("//"), !target.contains(":"), !target.contains("?"), !target.contains("#"),
              let decoded = target.removingPercentEncoding, !decoded.hasPrefix("//"),
              !decoded.contains("\\"), !decoded.contains(":"), !decoded.contains("?"), !decoded.contains("#") else {
            return nil
        }
        let directory = (sourcePath as NSString).deletingLastPathComponent
        let combined = decoded.hasPrefix("/") ? decoded : directory + "/" + decoded
        var normalized: [Substring] = []
        for component in combined.split(separator: "/") {
            if component == ".." {
                guard !normalized.isEmpty else { return nil }
                normalized.removeLast()
            } else if component != "." {
                normalized.append(component)
            }
        }
        return normalized.isEmpty ? nil : normalized.joined(separator: "/")
    }
}

private extension XMLNode {
    var lmLocalName: String? {
        localName ?? name?.split(separator: ":").last.map(String.init)
    }


    func lmFirstAncestor(localName: String) -> XMLNode? {
        var node = parent
        while let current = node {
            if current.lmLocalName == localName { return current }
            node = current.parent
        }
        return nil
    }
}

private extension XMLElement {
    var lmImageChildren: [XMLElement] { (children ?? []).compactMap { $0 as? XMLElement } }

    func lmImageDescendants(named name: String) -> [XMLElement] {
        lmImageChildren.flatMap { child in
            (child.lmLocalName == name ? [child] : []) + child.lmImageDescendants(named: name)
        }
    }

    func attributeValue(localName: String) -> String? {
        attributes?.first {
            ($0.localName ?? $0.name?.split(separator: ":").last.map(String.init)) == localName
        }?.stringValue
    }
}
#endif
