#if os(macOS)
import Foundation

/// A fixed placement with no wrapping, a two-sided rectangle, or a full-width text band.
/// Distances are in unscaled document points.
public struct OOXMLPicturePosition: Equatable, Sendable {
    public enum Layer: String, CaseIterable, Sendable { case inFrontOfText, behindText, aroundFrame, topAndBottom }
    public enum Reference: String, CaseIterable, Sendable { case page, margin }

    public let layer: Layer
    public let reference: Reference
    public let xPoints: Double
    public let yPoints: Double
    /// The side on which text is allowed, when the layer is aroundFrame.
    public let squareSide: OOXMLFloatingImport.Side

    public init(layer: Layer, reference: Reference, xPoints: Double, yPoints: Double,
                squareSide: OOXMLFloatingImport.Side = .bothSides) {
        self.layer = layer
        self.reference = reference
        self.xPoints = xPoints
        self.yPoints = yPoints
        self.squareSide = squareSide
    }
}

/// A verified ordinary predecessor in the main document story. The exact
/// UTF-16 text is checked again by the editing transaction.
public struct OOXMLPictureReattachmentTarget: Equatable, Sendable {
    public let paragraphIndex: Int
    public let text: String

    public init(paragraphIndex: Int, text: String) {
        self.paragraphIndex = paragraphIndex
        self.text = text
    }
}

public enum OOXMLCompoundPasteLimits {
    public static let pictures = 512
    public static let clipboardItems = 2 * pictures + 1
    public static let encodedBytes = 25 * 1024 * 1024
    public static let rasterPixels = 128_000_000
    public static let singleBitmapPixels = 64_000_000
    public static let textUTF16Units = 100_000
    public static let insertedParagraphs = 2048
}

/// In-band clipboard fragments, already decoded by the native editor.
public enum OOXMLCompoundPastePiece {
    case text(String, OOXMLEditorTextStyle)
    case image(Data, fileExtension: String, widthPoints: Double, heightPoints: Double)
}

public enum OOXMLCompoundPasteError: LocalizedError {
    case fixedLineSpacing
    case payloadTooLarge

    public var errorDescription: String? {
        switch self {
        case .fixedLineSpacing:
            "Рисунок не вставлен: у абзаца фиксированный межстрочный интервал. Выберите обычный интервал или вставьте фрагмент в другой абзац."
        case .payloadTooLarge:
            "Фрагмент слишком большой. Скопируйте его по частям. Документ не изменён."
        }
    }
}

public struct OOXMLCompoundPasteResult {
    public let data: Data
    public let expectedParagraphs: [String]
    public let normalizedCaret: Int
    public let addedMediaPaths: [String]
}

public extension OOXMLPackage {
    /// Replace text in one ordinary body paragraph and insert text/drawings in
    /// their exact clipboard order. No existing passage is rebuilt wholesale.
    func insertingCompoundClipboard(_ pieces: [OOXMLCompoundPastePiece],
                                    replacing range: NSRange, editorText: String) throws -> OOXMLCompoundPasteResult {
        guard let source = parts[Self.mainDocumentPath], source.count <= 8 * 1024 * 1024,
              !pieces.isEmpty, pieces.count <= 4096,
              range.location >= 0, range.location != NSNotFound, range.length >= 0,
              range.length <= OOXMLCompoundPasteLimits.textUTF16Units else { throw OOXMLPackageError.unsafeTextMapping }
        let baseline = try OOXMLDocumentXML(data: source).paragraphTexts
        let editorParagraphs = OOXMLDocumentXML.editorParagraphTexts(editorText)
        func same(_ lhs: [String], _ rhs: [String]) -> Bool {
            lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.0.utf16.elementsEqual($0.1.utf16) }
        }
        guard same(baseline, editorParagraphs) else { throw OOXMLPackageError.unsafeTextMapping }
        let xml = try XMLDocument(data: source, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
        let w = Self.imageWordNamespace
        guard xml.dtd == nil, let root = xml.rootElement(), root.uri == w,
              let body = root.elements(forLocalName: "body", uri: w).first,
              // The existing text-run/drawing writers use the standard w
              // prefix. Refuse unusual documents instead of binding wrong XML.
              root.resolveNamespace(forName: "w:p")?.stringValue == w
        else { throw OOXMLPackageError.unsafeDrawingEdit }
        let paragraphs = try xml.nodes(forXPath: "//*[local-name()='body']//*[local-name()='p']")
            .compactMap { $0 as? XMLElement }
        guard paragraphs.count == baseline.count else { throw OOXMLPackageError.unsafeTextMapping }
        var start = 0
        guard let index = baseline.firstIndex(where: { value in
            let length = value.utf16.count
            if range.location <= start + length { return true }
            start += length + 1
            return false
        }), paragraphs.indices.contains(index) else { throw OOXMLPackageError.unsafeTextMapping }
        let original = baseline[index] as NSString, target = paragraphs[index], lo = range.location - start
        guard range.length <= original.length - lo, target.parent === body, target.uri == w,
              Self.compoundPasteTargetIsOutsideComplexField(target, in: body),
              !target.elements(forLocalName: "pPr", uri: w).contains(where: {
                  !$0.elements(forLocalName: "sectPr", uri: w).isEmpty
                      || !$0.elements(forLocalName: "numPr", uri: w).isEmpty
              }) else { throw OOXMLPackageError.unsafeStructuralParagraphEdit }
        if target.elements(forLocalName: "pPr", uri: w).contains(where: { properties in
            properties.elements(forLocalName: "spacing", uri: w).contains {
                Self.headerFooterWordAttribute($0, "lineRule") == "exact"
            }
        }) {
            // Inline pictures are clipped when Microsoft Word must keep an
            // exactly fixed line height. Do not silently alter that setting.
            throw OOXMLCompoundPasteError.fixedLineSpacing
        }
        let hi = lo + range.length
        func isBoundary(_ offset: Int) -> Bool {
            offset == original.length || original.rangeOfComposedCharacterSequence(at: offset).location == offset
        }
        guard isBoundary(lo), isBoundary(hi),
              !original.substring(with: NSRange(location: lo, length: range.length))
                    .contains(OOXMLImageCatalog.objectCharacter)
        else { throw OOXMLPackageError.unsafeTextMapping }

        try OOXMLDocumentXML.materializeLiteralSpaceNodes(in: xml)
        let metadata = target.attributes?.compactMap { $0.copy() as? XMLNode }
        let prefix: XMLElement, suffix: XMLElement
        if lo == hi {
            (prefix, suffix) = try SectionBreakXML.split(target, at: lo, literal: original, word: w,
                                                          acceptingToken: Self.compoundPasteExistingToken)
        } else {
            let halves = try SectionBreakXML.split(target, at: hi, literal: original, word: w,
                                                  acceptingToken: Self.compoundPasteExistingToken)
            let startHalves = try SectionBreakXML.split(halves.left, at: lo,
                literal: original.substring(to: hi) as NSString, word: w,
                acceptingToken: Self.compoundPasteExistingToken)
            prefix = startHalves.left
            suffix = halves.right
            startHalves.right.detach()
        }
        // All introduced paragraphs are new. Keep the old paragraph's metadata
        // once, on its first surviving paragraph, never duplicate w14 IDs.
        if prefix !== target { prefix.attributes = metadata }
        if suffix === target, prefix !== target { suffix.attributes = nil }
        let properties = prefix.elements(forLocalName: "pPr", uri: w).first
        var current = prefix
        var media = try ClipboardMediaBatch(parts:parts,document:xml)
        var insertedParagraphs = [original.substring(to: lo)]
        var length = 0
        for piece in pieces {
            switch piece {
            case .text(let value, let style):
                guard value.utf16.count <= OOXMLCompoundPasteLimits.textUTF16Units, value.unicodeScalars.allSatisfy({
                    $0.value == 9 || $0.value == 10 || $0.value == 0x2028
                        || ($0.value >= 32 && ![0x2029, 0xFFFC, 0xFFFE, 0xFFFF].contains($0.value))
                }) else { throw OOXMLPackageError.unsafeTextMapping }
                length += value.utf16.count
                for (index, text) in value.components(separatedBy: "\n").enumerated() {
                    if index > 0 {
                        let next = try SectionBreakXML.element("p", word: w)
                        if let copy = properties?.copy() as? XMLElement { next.addChild(copy) }
                        body.insertChild(next, at: suffix.index)
                        current = next
                        insertedParagraphs.append("")
                    }
                    if !text.isEmpty {
                        OOXMLDocumentXML.appendClipboardText(text, style: style, to: current)
                        insertedParagraphs[insertedParagraphs.count - 1] += text
                    }
                }
            case .image(let data, let fileExtension, let width, let height):
                current.addChild(try media.makeInlineRun(.init(data:data,fileExtension:fileExtension,widthPoints:width,heightPoints:height)))
                insertedParagraphs[insertedParagraphs.count - 1].append(OOXMLImageCatalog.objectCharacter)
                length += 1
            }
            guard length <= OOXMLCompoundPasteLimits.textUTF16Units + OOXMLCompoundPasteLimits.pictures,
                  insertedParagraphs.count <= OOXMLCompoundPasteLimits.insertedParagraphs
            else { throw OOXMLCompoundPasteError.payloadTooLarge }
        }
        guard !media.added.isEmpty else { throw OOXMLPackageError.unsafeDrawingEdit }
        for child in suffix.imageEditElements where child.imageEditLocalName == "r" {
            child.detach()
            current.addChild(child)
        }
        suffix.detach()
        insertedParagraphs[insertedParagraphs.count - 1] += original.substring(from: hi)
        var expected = baseline
        expected.replaceSubrange(index...index, with: insertedParagraphs)
        let changed = xml.xmlData(options: [.nodePreserveAll])
        guard same(try OOXMLDocumentXML(data: changed).paragraphTexts, expected) else {
            throw OOXMLPackageError.unsafeTextMapping
        }
        return .init(data:try media.archive(main:changed),expectedParagraphs:expected,
                     normalizedCaret:range.location + length,addedMediaPaths:media.added)
    }

    /// One OPC-media transaction shared by both inline edits and ordered
    /// clipboard block insertion. No relationship or binary is published alone.
    internal struct ClipboardMediaBatch {
        private var updated: [String:Data]
        private var relationships: ImageRelationshipBatch
        private var drawingIDs: Set<UInt32>
        private var extensions: Set<String> = []
        private var occupiedMedia: Set<String>
        private var nextMediaIndices: [String:Int] = [:]
        private var mediaBytes = 0
        private static let relationshipPath = "word/_rels/document.xml.rels"
        private(set) var added: [String] = []

        init(parts:[String:Data], document:XMLDocument) throws {
            updated = parts
            drawingIDs = try OOXMLPackage.drawingPropertyIDs(in:parts)
            let reserved = Set(try document.nodes(forXPath:"//@*").filter {
                $0.uri == OOXMLPackage.imageRelationshipNamespace
            }.compactMap(\.stringValue))
            relationships = try ImageRelationshipBatch(parts[Self.relationshipPath],reserving:reserved)
            occupiedMedia = Set(parts.keys.map { $0.lowercased() })
        }

        mutating func makeInlineRun(_ image:OOXMLClipboardImage) throws -> XMLElement {
            let width=image.widthPoints, height=image.heightPoints, data=image.data
            guard added.count < OOXMLCompoundPasteLimits.pictures,
                  data.count <= OOXMLCompoundPasteLimits.encodedBytes - mediaBytes,
                  width.isFinite,height.isFinite,(0.1...10_000).contains(width),(0.1...10_000).contains(height),
                  let ext=OOXMLPackage.normalizedImageExtension(image.fileExtension),
                  OOXMLPackage.hasImageSignature(data,extension:ext)
            else { throw OOXMLPackageError.unsafeDrawingEdit }
            mediaBytes += data.count
            var index=nextMediaIndices[ext] ?? 1
            var path="word/media/image\(index).\(ext)"
            while !occupiedMedia.insert(path).inserted {
                index += 1
                path="word/media/image\(index).\(ext)"
            }
            nextMediaIndices[ext]=index+1
            let rid=relationships.add(target:"media/\((path as NSString).lastPathComponent)")
            let drawing=try OOXMLPackage.drawingElement(relationshipID:rid,widthPoints:width,
                heightPoints:height,name:"Рисунок из буфера обмена",reservedDrawingIDs:drawingIDs)
            guard let docPr=drawing.imageEditDirect("inline",uri:OOXMLPackage.wordDrawingNamespace)?
                    .imageEditDirect("docPr",uri:OOXMLPackage.wordDrawingNamespace),
                  let id=UInt32(docPr.attribute(forName:"id")?.stringValue ?? ""),
                  drawingIDs.insert(id).inserted
            else { throw OOXMLPackageError.unsafeDrawingEdit }
            let run=try SectionBreakXML.element("r",word:OOXMLPackage.imageWordNamespace)
            run.addChild(drawing)
            updated[path]=data
            extensions.insert(ext)
            added.append(path)
            return run
        }

        func archive(main:Data) throws -> Data {
            var final=updated
            if !added.isEmpty {
                final[Self.relationshipPath]=relationships.data
                final["[Content_Types].xml"]=try OOXMLPackage.addImageContentTypes(to:final["[Content_Types].xml"],extensions:extensions)
            }
            final[OOXMLPackage.mainDocumentPath]=main
            return try OOXMLPackage.createArchive(parts:final)
        }
    }

    private static func compoundPasteExistingToken(_ node: XMLElement) -> String? {
        switch node.imageEditLocalName {
        case "drawing":
            // Move the complete existing inline drawing node, never clone its
            // relationship, media or ID. Floating and non-picture drawings aren't safe seams.
            return safeInlinePicture(in: node) != nil ? String(OOXMLImageCatalog.objectCharacter) : nil
        case "tab":
            return node.childCount == 0 && (node.attributes ?? []).isEmpty ? "\t" : nil
        case "cr":
            return node.childCount == 0 && (node.attributes ?? []).isEmpty ? "\u{2028}" : nil
        case "br":
            guard node.childCount == 0,
                  (node.attributes ?? []).allSatisfy({ $0.uri == imageWordNamespace && $0.localName == "type" }),
                  [nil, "textWrapping"].contains(headerFooterWordAttribute(node, "type")) else { return nil }
            return "\u{2028}"
        default: return nil
        }
    }

    static func compoundPasteTargetIsOutsideComplexField(_ target: XMLElement, in body: XMLElement) -> Bool {
        var depth = 0
        for child in body.imageEditElements {
            if child === target { return depth == 0 }
            for node in child.imageEditDescendants("fldChar", uri: imageWordNamespace) {
                switch headerFooterWordAttribute(node, "fldCharType") {
                case "begin": depth += 1
                case "end":
                    guard depth > 0 else { return false }
                    depth -= 1
                case "separate":
                    guard depth > 0 else { return false }
                default: return false
                }
            }
        }
        return false
    }

    /// This is a read-only lexical gate. The host must additionally prove that
    /// the paragraph and the new exclusion both stay on the original sheet.
    func pictureReattachmentTargets(id: String) throws -> [OOXMLPictureReattachmentTarget] {
        guard let data = parts[Self.mainDocumentPath], data.count <= 2 * 1024 * 1024,
              let image = try imageCatalog().first(where: { $0.id == id })
        else { return [] }
        let document = try XMLDocument(data: data, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
        guard let drawing = try Self.findDrawing(relationshipID: image.relationshipID, stableID: id, in: document)
        else { return [] }
        return try Self.pictureReattachmentPlan(for: image, drawing: drawing, in: document, data: data).targets.map(\.target)
    }

    /// Changes only the selected drawing's source rectangle. The original
    /// media, relationship, drawing run and authored frame remain untouched.
    func croppingInlineImage(id: String, crop: OOXMLPictureCrop) throws -> Data {
        guard crop.isValid, let priorDocument = parts[Self.mainDocumentPath] else {
            throw OOXMLPackageError.unsafeDrawingEdit
        }
        let before = try imageCatalog()
        guard let image = before.first(where: { $0.id == id }), let oldCrop = image.crop,
              image.placement == .inline, image.sourcePartPath == Self.mainDocumentPath
        else { throw OOXMLPackageError.unsafeDrawingEdit }
        if oldCrop == crop { return originalData }
        let xml = try XMLDocument(data: priorDocument, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
        try OOXMLDocumentXML.materializeLiteralSpaceNodes(in: xml)
        guard let drawing = try Self.findDrawing(relationshipID: image.relationshipID, stableID: id, in: xml),
              let inline = drawing.imageEditDirect("inline", uri: Self.wordDrawingNamespace),
              let fill = OOXMLPictureCrop.fill(in: inline), OOXMLPictureCrop.read(from: fill) == oldCrop
        else { throw OOXMLPackageError.unsafeDrawingEdit }
        let a = Self.drawingMainNamespace
        let existing = fill.imageEditDirect("srcRect", uri: a)
        if crop == .zero {
            existing?.detach()
        } else {
            let rect: XMLElement
            if let existing { rect = existing }
            else {
                guard let blip = fill.imageEditDirect("blip", uri: a) else { throw OOXMLPackageError.unsafeDrawingEdit }
                rect = XMLElement(name: blip.imageEditQualified("srcRect"), uri: a)
                fill.insertChild(rect, at: blip.index + 1)
            }
            // Keep the lexical form (e.g. authored 12.5%) of unchanged edges.
            for (key, old, new) in [
                ("l", oldCrop.left, crop.left), ("t", oldCrop.top, crop.top),
                ("r", oldCrop.right, crop.right), ("b", oldCrop.bottom, crop.bottom)
            ] where old != new {
                if new == 0 { rect.attribute(forName: key)?.detach() }
                else if let value = rect.attribute(forName: key) { value.stringValue = String(new) }
                else { rect.addAttribute(XMLNode.attribute(withName: key, stringValue: String(new)) as! XMLNode) }
            }
        }

        let result = xml.xmlData(options: [.nodePreserveAll])
        let oldText = try OOXMLDocumentXML(data: priorDocument).paragraphTexts
        let newText = try OOXMLDocumentXML(data: result).paragraphTexts
        guard oldText.count == newText.count,
              zip(oldText, newText).allSatisfy({ $0.utf16.elementsEqual($1.utf16) })
        else { throw OOXMLPackageError.unsafeTextMapping }
        var updated = parts
        updated[Self.mainDocumentPath] = result
        let after = try OOXMLImageCatalog.read(parts: updated)
        guard before.filter({ $0.id != id }) == after.filter({ $0.id != id }),
              let selected = after.first(where: { $0.id == id }), selected.crop == crop,
              selected.mediaPath == image.mediaPath, selected.relationshipID == image.relationshipID,
              selected.imageData == image.imageData, selected.widthPoints == image.widthPoints,
              selected.heightPoints == image.heightPoints, selected.paragraphIndex == image.paragraphIndex,
              selected.offsetInParagraphUTF16 == image.offsetInParagraphUTF16,
              selected.placement == .inline, selected.name == image.name, selected.alternativeText == image.alternativeText
        else { throw OOXMLPackageError.unsafeDrawingEdit }
        return try Self.createArchive(parts: updated)
    }

    /// Repositions a supported fixed anchor or converts an ordinary embedded
    /// inline picture without rewriting the picture, image relationship or media.
    func changingImagePosition(
        id: String, to position: OOXMLPicturePosition,
        reattachingTo destination: OOXMLPictureReattachmentTarget? = nil
    ) throws -> Data {
        guard position.xPoints.isFinite, position.yPoints.isFinite,
              (-10_000...10_000).contains(position.xPoints), (-10_000...10_000).contains(position.yPoints),
              let priorDocument = parts[Self.mainDocumentPath] else { throw OOXMLPackageError.unsafeDrawingEdit }
        let catalog = try imageCatalog()
        guard let image = catalog.first(where: { $0.id == id }), image.canEditPagePosition,
              image.sourcePartPath == Self.mainDocumentPath else { throw OOXMLPackageError.unsafeDrawingEdit }
        let xEMU = Int64((position.xPoints * 12_700).rounded())
        let yEMU = Int64((position.yPoints * 12_700).rounded())
        let behind = position.layer == .behindText
        let wrapping: OOXMLFloatingImport.Wrapping
        switch position.layer {
        case .aroundFrame: wrapping = .square(position.squareSide)
        case .topAndBottom: wrapping = .topAndBottom
        case .inFrontOfText, .behindText: wrapping = .none
        }
        if case let .fixed(existing) = image.floatingImport, existing.hasNonzeroEffectMetadata,
           existing.wrapping != wrapping {
            // Keep both the child and its latent parent bounds. A different
            // mode cannot represent two distinct or nonzero bounds safely in
            // the current editor subset. Coordinates can still be changed.
            throw OOXMLPackageError.unsafeDrawingEdit
        }
        if destination == nil, case let .fixed(geometry) = image.floatingImport,
           geometry.horizontal.reference.rawValue == position.reference.rawValue,
           geometry.vertical.reference.rawValue == position.reference.rawValue,
           geometry.behindText == behind, geometry.wrapping == wrapping,
           Int64((geometry.horizontal.points * 12_700).rounded()) == xEMU,
           Int64((geometry.vertical.points * 12_700).rounded()) == yEMU {
            return originalData
        }

        let document = try XMLDocument(data: priorDocument, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
        try OOXMLDocumentXML.materializeLiteralSpaceNodes(in: document)
        guard let drawing = try Self.findDrawing(relationshipID: image.relationshipID, stableID: id, in: document)
        else { throw OOXMLPackageError.unsafeDrawingEdit }
        let oldText = try OOXMLDocumentXML(data: priorDocument).paragraphTexts
        var expectedText = oldText
        var expectedParagraph = image.paragraphIndex
        var expectedOffset = image.offsetInParagraphUTF16
        if let destination {
            guard position.layer == .topAndBottom, case let .fixed(prior) = image.floatingImport,
                  prior.horizontal.reference.rawValue == position.reference.rawValue,
                  prior.vertical.reference.rawValue == position.reference.rawValue,
                  Int64((prior.horizontal.points * 12_700).rounded()) != xEMU ||
                    Int64((prior.vertical.points * 12_700).rounded()) != yEMU
            else { throw OOXMLPackageError.unsafeDrawingEdit }
            let plan = try Self.pictureReattachmentPlan(for: image, drawing: drawing, in: document, data: priorDocument)
            guard let run = plan.run, let source = image.paragraphIndex, oldText.indices.contains(source),
                  let chosen = plan.targets.first(where: {
                      $0.target.paragraphIndex == destination.paragraphIndex
                          && $0.target.text.utf16.elementsEqual(destination.text.utf16)
                  }) else { throw OOXMLPackageError.unsafeDrawingEdit }
            let sourceText = oldText[source] as NSString
            let offset = image.offsetInParagraphUTF16
            guard offset < sourceText.length, sourceText.character(at: offset) == 0xFFFC
            else { throw OOXMLPackageError.unsafeTextMapping }
            expectedText[source] = sourceText.replacingCharacters(in: NSRange(location: offset, length: 1), with: "")
            expectedText[destination.paragraphIndex].append(OOXMLImageCatalog.objectCharacter)
            expectedParagraph = destination.paragraphIndex
            expectedOffset = destination.text.utf16.count
            // Move the entire isolated original run; never rebuild the image,
            // copy an ID, or edit the relationship/media in this operation.
            run.detach()
            chosen.paragraph.addChild(run)
        }

        let wp = Self.wordDrawingNamespace
        let target: XMLElement
        if let inline = drawing.imageEditDirect("inline", uri: wp), image.placement == .inline {
            guard let docPr = inline.imageEditDirect("docPr", uri: wp) else { throw OOXMLPackageError.unsafeDrawingEdit }
            inline.name = inline.imageEditQualified("anchor")
            target = inline
            let greatestOrder = try document.nodes(forXPath: "//*[local-name()='anchor']")
                .compactMap { $0 as? XMLElement }
                .filter { $0.uri == wp }
                .compactMap { UInt32($0.attribute(forName: "relativeHeight")?.stringValue ?? "") }
                .max() ?? 0
            let newOrder = greatestOrder == UInt32.max ? greatestOrder : greatestOrder + 1
            for (name, value) in [("simplePos", "0"), ("relativeHeight", String(newOrder)), ("locked", "0"),
                                  ("layoutInCell", "1"), ("allowOverlap", "1")] {
                target.addAttribute(XMLNode.attribute(withName: name, stringValue: value) as! XMLNode)
            }
            func make(_ local: String) -> XMLElement {
                XMLElement(name: target.imageEditQualified(local), uri: wp)
            }
            let simple = make("simplePos")
            for coordinate in ["x", "y"] {
                simple.addAttribute(XMLNode.attribute(withName: coordinate, stringValue: "0") as! XMLNode)
            }
            target.insertChild(simple, at: 0)
            for (index, tag) in ["positionH", "positionV"].enumerated() {
                let axis = make(tag)
                axis.addChild(make("posOffset"))
                target.insertChild(axis, at: index + 1)
            }
            target.insertChild(make("wrapNone"), at: docPr.index)
        } else if let anchor = drawing.imageEditDirect("anchor", uri: wp), image.placement == .floating {
            target = anchor
        } else {
            throw OOXMLPackageError.unsafeDrawingEdit
        }

        func write(_ value: String, attribute: String, of node: XMLElement) {
            if let existing = node.attribute(forName: attribute) { existing.stringValue = value }
            else { node.addAttribute(XMLNode.attribute(withName: attribute, stringValue: value) as! XMLNode) }
        }
        let wasBehind = ["1", "true", "on"].contains(target.attribute(forName: "behindDoc")?.stringValue ?? "")
        if target.attribute(forName: "behindDoc") == nil || wasBehind != behind {
            write(behind ? "1" : "0", attribute: "behindDoc", of: target)
        }
        try Self.applyFixedPictureWrapping(wrapping, to: target)
        for (tag, emu) in [("positionH", xEMU), ("positionV", yEMU)] {
            guard let axis = target.imageEditDirect(tag, uri: wp),
                  let offset = axis.imageEditDirect("posOffset", uri: wp) else { throw OOXMLPackageError.unsafeDrawingEdit }
            if axis.attribute(forName: "relativeFrom")?.stringValue != position.reference.rawValue {
                write(position.reference.rawValue, attribute: "relativeFrom", of: axis)
            }
            if Int64(offset.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "") != emu {
                offset.stringValue = String(emu)
            }
        }

        let result = document.xmlData(options: [.nodePreserveAll])
        let newText = try OOXMLDocumentXML(data: result).paragraphTexts
        guard expectedText.count == newText.count,
              zip(expectedText, newText).allSatisfy({ $0.utf16.elementsEqual($1.utf16) }) else {
            throw OOXMLPackageError.unsafeTextMapping
        }
        var updated = parts
        updated[Self.mainDocumentPath] = result
        let checked = try OOXMLImageCatalog.read(parts: updated)
        guard checked.filter({ $0.id != id }) == catalog.filter({ $0.id != id }),
              let new = checked.first(where: { $0.id == id }), new.canEditPagePosition,
              new.imageData == image.imageData, new.mediaPath == image.mediaPath,
              new.relationshipID == image.relationshipID, new.paragraphIndex == expectedParagraph,
              new.offsetInParagraphUTF16 == expectedOffset, new.name == image.name,
              new.alternativeText == image.alternativeText,
              new.widthPoints == image.widthPoints, new.heightPoints == image.heightPoints,
              case let .fixed(geometry) = new.floatingImport, geometry.wrapping == wrapping,
              geometry.behindText == behind,
              geometry.horizontal.reference.rawValue == position.reference.rawValue,
              geometry.vertical.reference.rawValue == position.reference.rawValue,
              Int64((geometry.horizontal.points * 12_700).rounded()) == xEMU,
              Int64((geometry.vertical.points * 12_700).rounded()) == yEMU
        else { throw OOXMLPackageError.unsafeDrawingEdit }
        return try Self.createArchive(parts: updated)
    }

    private static func pictureReattachmentPlan(
        for image: OOXMLImageDescriptor, drawing: XMLElement, in document: XMLDocument, data: Data
    ) throws -> (run: XMLElement?, targets: [(target: OOXMLPictureReattachmentTarget, paragraph: XMLElement)]) {
        let w = imageWordNamespace
        let wp = wordDrawingNamespace
        guard data.count <= 2 * 1024 * 1024, image.canEditPagePosition, image.placement == .floating,
              image.sourcePartPath == mainDocumentPath, case let .fixed(geometry) = image.floatingImport,
              geometry.wrapping == .topAndBottom,
              let anchor = drawing.imageEditDirect("anchor", uri: wp),
              ["0", "false", "off"].contains(anchor.attribute(forName: "locked")?.stringValue ?? ""),
              let run = drawing.parent as? XMLElement, run.uri == w, run.localName == "r",
              let source = run.parent as? XMLElement, let body = source.parent as? XMLElement,
              body.uri == w, body.localName == "body", body.parent === document.rootElement(),
              let sourceIndex = image.paragraphIndex, sourceIndex > 0 else { return (nil, []) }

        // A paired marker can begin before both candidates and end after them.
        // Reject this narrow operation instead of interpreting range topology.
        let protectedNames: Set<String> = ["bookmarkStart", "bookmarkEnd", "commentReference",
                                            "permStart", "permEnd"]
        let elements = try document.nodes(forXPath: "//*").compactMap { $0 as? XMLElement }
        guard !elements.contains(where: {
            guard $0.uri == w, let name = $0.localName else { return false }
            return protectedNames.contains(name) || name.hasSuffix("RangeStart") || name.hasSuffix("RangeEnd")
        }) else { return (nil, []) }

        let paragraphs = elements.filter { $0.localName == "p" }
        // A complex field may start several paragraphs earlier. Recognize
        // nesting to protect a blank-looking simple paragraph inside its value.
        var fieldDepth = 0
        var fieldParagraphs = Set<ObjectIdentifier>()
        for element in elements where element.uri == w {
            if element.localName == "p", fieldDepth > 0 {
                fieldParagraphs.insert(ObjectIdentifier(element))
            }
            if element.localName == "fldChar" {
                switch element.attribute(forLocalName: "fldCharType", uri: w)?.stringValue {
                case "begin": fieldDepth += 1
                case "separate" where fieldDepth > 0: break
                case "end" where fieldDepth > 0: fieldDepth -= 1
                default: return (nil, [])
                }
            }
        }
        guard fieldDepth == 0 else { return (nil, []) }
        let texts = try OOXMLDocumentXML(data: data).paragraphTexts
        guard texts.count == paragraphs.count, paragraphs.indices.contains(sourceIndex),
              paragraphs[sourceIndex] === source else { return (nil, []) }

        let paragraphProperties: Set<String> = ["spacing", "ind", "jc", "keepNext", "keepLines", "widowControl"]
        let runProperties: Set<String> = ["rFonts", "b", "bCs", "i", "iCs", "u", "strike", "dstrike",
                                          "sz", "szCs", "color", "lang", "noProof", "kern", "spacing"]
        func ordinaryProperties(_ node: XMLElement, allowed: Set<String>) -> Bool {
            node.imageEditElements.allSatisfy {
                $0.uri == w && allowed.contains($0.localName ?? "") && $0.imageEditElements.isEmpty
            }
        }
        func ordinary(_ paragraph: XMLElement, drawingRun: XMLElement?) -> Bool {
            guard paragraph.uri == w, paragraph.localName == "p", paragraph.parent === body,
                  !fieldParagraphs.contains(ObjectIdentifier(paragraph)),
                  (paragraph.namespaces ?? []).isEmpty,
                  paragraph.imageEditElements.filter({ $0.localName == "pPr" }).count <= 1 else { return false }
            return paragraph.imageEditElements.allSatisfy { element in
                guard element.uri == w else { return false }
                if element.localName == "pPr" {
                    return ordinaryProperties(element, allowed: paragraphProperties)
                }
                guard element.localName == "r",
                      element.imageEditElements.filter({ $0.localName == "rPr" }).count <= 1 else { return false }
                let authored = element.imageEditElements.filter { $0.localName != "rPr" }
                if let properties = element.imageEditDirect("rPr", uri: w),
                   !ordinaryProperties(properties, allowed: runProperties) { return false }
                if element === drawingRun { return authored.count == 1 && authored.first === drawing }
                return authored.allSatisfy { $0.uri == w && $0.localName == "t" && $0.imageEditElements.isEmpty }
            }
        }
        guard ordinary(source, drawingRun: run) else { return (nil, []) }
        var result: [(target: OOXMLPictureReattachmentTarget, paragraph: XMLElement)] = []
        var expectedSibling = source.index - 1
        for index in stride(from: sourceIndex - 1, through: max(0, sourceIndex - 8), by: -1) {
            let paragraph = paragraphs[index]
            // Use direct sibling order, not an index that can skip a control,
            // section boundary, or table. Whitespace between XML nodes is not
            // an authored paragraph.
            let siblings = body.children ?? []
            while expectedSibling >= 0, siblings[expectedSibling].kind == .text { expectedSibling -= 1 }
            guard expectedSibling >= 0, siblings[expectedSibling] === paragraph,
                  ordinary(paragraph, drawingRun: nil) else { break }
            expectedSibling -= 1
            if !texts[index].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result.append((.init(paragraphIndex: index, text: texts[index]), paragraph))
            }
        }
        return (run, result)
    }

    private static func applyFixedPictureWrapping(
        _ wrapping: OOXMLFloatingImport.Wrapping, to target: XMLElement
    ) throws {
        let wp = Self.wordDrawingNamespace
        let rules = target.imageEditElements.filter { $0.uri == wp && ($0.localName ?? "").hasPrefix("wrap") }
        guard rules.count == 1, let rule = rules.first else { throw OOXMLPackageError.unsafeDrawingEdit }
        let name: String
        switch wrapping {
        case .square: name = "wrapSquare"
        case .topAndBottom: name = "wrapTopAndBottom"
        case .none: name = "wrapNone"
        }
        // A coordinate or basis edit does not touch the exact original
        // wrapping attributes/child, even where an anchor holds other values.
        if rule.localName == name {
            if case let .square(side) = wrapping {
                guard OOXMLFloatingPictureReader.isSimpleSquare(rule),
                      let existing = rule.attribute(forName: "wrapText") else {
                    throw OOXMLPackageError.unsafeDrawingEdit
                }
                if existing.stringValue != side.rawValue { existing.stringValue = side.rawValue }
            }
            return
        }
        let destination = XMLElement(name: target.imageEditQualified(name), uri: wp)
        if case let .square(side) = wrapping {
            destination.addAttribute(XMLNode.attribute(withName: "wrapText", stringValue: side.rawValue) as! XMLNode)
        }

        switch rule.localName {
        case "wrapNone":
            guard rule.imageEditElements.isEmpty, (rule.attributes ?? []).isEmpty
            else { throw OOXMLPackageError.unsafeDrawingEdit }
        case "wrapSquare":
            guard OOXMLFloatingPictureReader.isSimpleSquare(rule)
            else { throw OOXMLPackageError.unsafeDrawingEdit }
        case "wrapTopAndBottom":
            guard OOXMLFloatingPictureReader.isSimpleTopAndBottom(rule)
            else { throw OOXMLPackageError.unsafeDrawingEdit }
        default:
            throw OOXMLPackageError.unsafeDrawingEdit
        }

        // Put active distances on the anchor, where they remain valid in
        // every mode. A Square's child left/right spacing stays dormant in
        // Top/Bottom, and becomes effective again if switched back to Square.
        for key in OOXMLFloatingPictureReader.distanceAttributes {
            if let distance = rule.attribute(forName: key)?.stringValue {
                if let anchorDistance = target.attribute(forName: key) { anchorDistance.stringValue = distance }
                else { target.addAttribute(XMLNode.attribute(withName: key, stringValue: distance) as! XMLNode) }
            }
        }
        if let effect = rule.imageEditDirect("effectExtent", uri: wp) {
            guard let clone = effect.copy() as? XMLElement else { throw OOXMLPackageError.unsafeDrawingEdit }
            if name != "wrapNone" {
                destination.addChild(clone)
            } else if target.imageEditDirect("effectExtent", uri: wp) == nil {
                // Both modes have a place for a zero extent; wrapNone does
                // not accept a child, so preserve it on the parent instead.
                target.insertChild(clone, at: rule.index)
            }
        }
        target.replaceChild(at: rule.index, with: destination)
    }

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
        let document = try XMLDocument(data: sourceData, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
        try OOXMLDocumentXML.materializeLiteralSpaceNodes(in: document)
        guard let drawing = try Self.findDrawing(
            relationshipID: descriptor.relationshipID,
            stableID: descriptor.id,
            in: document
        ) else { throw OOXMLPackageError.unsafeDrawingEdit }

        guard widthPoints.isFinite, heightPoints.isFinite,
              (1...10_000).contains(widthPoints), (1...10_000).contains(heightPoints),
              let container = drawing.imageEditDirect("inline", uri: Self.wordDrawingNamespace)
                ?? drawing.imageEditDirect("anchor", uri: Self.wordDrawingNamespace),
              let extent = container.imageEditDirect("extent", uri: Self.wordDrawingNamespace) else {
            throw OOXMLPackageError.unsafeDrawingEdit
        }
        let requestedCX = Int64((widthPoints * 12_700).rounded())
        let requestedCY = Int64((heightPoints * 12_700).rounded())
        let cx = String(requestedCX)
        let cy = String(requestedCY)
        let transformExtents = container.imageEditDescendants("xfrm", uri: Self.drawingMainNamespace)
            .compactMap { $0.imageEditDirect("ext", uri: Self.drawingMainNamespace) }
        if descriptor.placement == .inline, Self.safeInlinePicture(in: drawing) == nil || transformExtents.count != 1 {
            throw OOXMLPackageError.unsafeDrawingEdit
        }
        let afterWidth = Double(requestedCX) / 12_700
        let afterHeight = Double(requestedCY) / 12_700
        var updatedParts = parts
        var newID: String?
        if let replacementData {
            guard descriptor.canEditPagePosition, descriptor.sourcePartPath == Self.mainDocumentPath,
                  let format = OOXMLFloatingPictureReader.rasterFileExtension(replacementData),
                  let originalMedia = descriptor.imageData,
                  let docPr = container.imageEditDirect("docPr", uri: Self.wordDrawingNamespace)?
                    .attribute(forName: "id")?.stringValue,
                  let blip = Self.soleBlip(in: container),
                  let target = blip.attribute(forLocalName: "embed", uri: Self.imageRelationshipNamespace),
                  target.stringValue == descriptor.relationshipID,
                  blip.attribute(forLocalName: "link", uri: Self.imageRelationshipNamespace) == nil,
                  transformExtents.count == 1 else { throw OOXMLPackageError.unsafeDrawingEdit }

            if replacementData != originalMedia {
                // A media part may be shared by drawings using either the
                // same relation or several relations (including other stories
                // and opaque content). Never rewrite or remove those parts.
                let knownPathKeys = Set(parts.keys.map { $0.lowercased() })
                var relative: String
                repeat {
                    relative = "media/lawmatic-replacement-\(UUID().uuidString.lowercased()).\(format)"
                } while knownPathKeys.contains("word/\(relative)")
                let mediaPath = "word/\(relative)"
                let relationPath = Self.relationshipPath(for: descriptor.sourcePartPath)
                guard let existingRelations = parts[relationPath] else { throw OOXMLPackageError.invalidPackage }
                // Do not turn a previously unresolved relationship reference
                // inside main-story VML, alternate markup or another drawing
                // into a reference to this picture by accidentally reusing it.
                let referencedIDs = Set(try document.nodes(forXPath: "//@*").filter {
                    $0.uri == Self.imageRelationshipNamespace
                }.compactMap(\.stringValue))
                let relation = try Self.addImageRelationship(to: existingRelations, target: relative,
                                                             reserving: referencedIDs)
                let types = try Self.registerReplacementImageType(
                    part: mediaPath, fileExtension: format, in: parts["[Content_Types].xml"]
                )
                target.stringValue = relation.identifier
                updatedParts[mediaPath] = replacementData
                updatedParts[relationPath] = relation.data
                updatedParts["[Content_Types].xml"] = types
                newID = "\(descriptor.sourcePartPath)#\(docPr)#\(relation.identifier)"
            } else if descriptor.widthPoints == afterWidth, descriptor.heightPoints == afterHeight {
                return originalData
            }
        }

        for geometry in [extent] + transformExtents {
            geometry.imageEditSetAttribute(localName: "cx", value: cx)
            geometry.imageEditSetAttribute(localName: "cy", value: cy)
        }
        let result = document.xmlData(options: [.nodePreserveAll])
        updatedParts[descriptor.sourcePartPath] = result

        if let replacementData {
            let oldText = try OOXMLDocumentXML(data: sourceData).paragraphTexts
            let newText = try OOXMLDocumentXML(data: result).paragraphTexts
            guard oldText.count == newText.count,
                  zip(oldText, newText).allSatisfy({ $0.utf16.elementsEqual($1.utf16) }) else {
                throw OOXMLPackageError.unsafeTextMapping
            }
            let oldImages = try imageCatalog()
            let newImages = try OOXMLImageCatalog.read(parts: updatedParts)
            let resultingID = newID ?? id
            guard oldImages.filter({ $0.id != id }) == newImages.filter({ $0.id != resultingID }),
                  let checked = newImages.first(where: { $0.id == resultingID }),
                  checked.imageData == replacementData, checked.canEditPagePosition,
                  checked.placement == descriptor.placement, checked.paragraphIndex == descriptor.paragraphIndex,
                  checked.offsetInParagraphUTF16 == descriptor.offsetInParagraphUTF16,
                  checked.name == descriptor.name, checked.alternativeText == descriptor.alternativeText,
                  checked.widthPoints == afterWidth, checked.heightPoints == afterHeight
            else { throw OOXMLPackageError.unsafeDrawingEdit }
        }
        return try Self.createArchive(parts: updatedParts)
    }

    func removingImage(id: String) throws -> Data {
        let catalog = try imageCatalog()
        guard let descriptor = catalog.first(where: { $0.id == id }),
              let sourceData = parts[descriptor.sourcePartPath] else {
            throw OOXMLPackageError.unsafeDrawingEdit
        }
        let document = try XMLDocument(data: sourceData, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
        try OOXMLDocumentXML.materializeLiteralSpaceNodes(in: document)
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
        let remainingIDs = try document.nodes(forXPath: "//@*").filter {
            $0.uri == Self.imageRelationshipNamespace
        }.compactMap(\.stringValue)
        if !remainingIDs.contains(descriptor.relationshipID), let relationshipData = updatedParts[relationshipPath] {
            let relationships = try XMLDocument(data: relationshipData, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
            guard let root = relationships.rootElement(), root.uri == Self.packageRelationshipNamespace else {
                throw OOXMLPackageError.invalidPackage
            }
            let matches = root.imageEditElements.filter {
                $0.uri == Self.packageRelationshipNamespace && $0.imageEditLocalName == "Relationship"
                    && $0.attribute(forName: "Id")?.stringValue == descriptor.relationshipID
            }
            guard matches.count == 1 else { throw OOXMLPackageError.unsafeDrawingEdit }
            matches[0].detach()
            updatedParts[relationshipPath] = relationships.xmlData(options: [.nodePreserveAll])
        }

        // Relationships outside the image catalog can still reference a media
        // part (AlternateContent, VML, and other stories). Fail closed on XML
        // we couldn't verify, leaving an unused part rather than losing data.
        if let mediaPath = descriptor.mediaPath,
           Self.canRemoveOrphanImagePart(mediaPath, in: updatedParts) {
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
        let document = try XMLDocument(data: sourceData, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
        try OOXMLDocumentXML.materializeLiteralSpaceNodes(in: document)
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

        guard widthPoints.isFinite, heightPoints.isFinite,
              (1...10_000).contains(widthPoints), (1...10_000).contains(heightPoints),
              let normalizedExtension = Self.normalizedImageExtension(fileExtension),
              Self.hasImageSignature(data, extension: normalizedExtension) else {
            throw OOXMLPackageError.unsafeDrawingEdit
        }
        var updatedParts = parts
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

        let reservedDrawingIDs = try Self.drawingPropertyIDs(in: parts)
        documentData = try Self.insertDrawing(
            into: documentData,
            relationshipID: relationshipResult.identifier,
            widthPoints: widthPoints,
            heightPoints: heightPoints,
            atEditorUTF16Location: location,
            editorText: editorText,
            name: name, reservedDrawingIDs: reservedDrawingIDs
        )
        updatedParts[Self.mainDocumentPath] = documentData
        return try Self.createArchive(parts: updatedParts)
    }

    private static let imageWordNamespace = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    private static let wordDrawingNamespace = "http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
    private static let pictureNamespace = "http://schemas.openxmlformats.org/drawingml/2006/picture"
    private static let drawingMainNamespace = "http://schemas.openxmlformats.org/drawingml/2006/main"
    private static let imageRelationshipNamespace = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
    private static let packageRelationshipNamespace = "http://schemas.openxmlformats.org/package/2006/relationships"
    private static let contentTypeNamespace = "http://schemas.openxmlformats.org/package/2006/content-types"

    private static func insertDrawing(
        into data: Data,
        relationshipID: String,
        widthPoints: Double,
        heightPoints: Double,
        atEditorUTF16Location location: Int,
        editorText: String,
        name: String,
        reservedDrawingIDs: Set<UInt32>
    ) throws -> Data {
        let w = imageWordNamespace
        let baseline = try OOXMLDocumentXML(data: data)
        let editorParagraphs = OOXMLDocumentXML.editorParagraphTexts(editorText)
        guard editorParagraphs.count == baseline.paragraphTexts.count,
              zip(editorParagraphs, baseline.paragraphTexts).allSatisfy({ $0.utf16.elementsEqual($1.utf16) }),
              location >= 0 else { throw OOXMLPackageError.unsafeTextMapping }

        let document = try XMLDocument(data: data, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
        guard document.rootElement()?.uri == w else { throw OOXMLPackageError.unsafeDrawingEdit }
        try OOXMLDocumentXML.materializeLiteralSpaceNodes(in: document)
        let paragraphs = try document.nodes(forXPath: "//*[local-name()='body']//*[local-name()='p']")
            .compactMap { $0 as? XMLElement }
        var start = 0
        guard let index = editorParagraphs.firstIndex(where: { value in
            let end = start + (value as NSString).length
            if location <= end { return true }
            start = end + 1
            return false
        }), paragraphs.indices.contains(index) else { throw OOXMLPackageError.unsafeTextMapping }
        let paragraph = paragraphs[index]
        let offset = location - start
        let nsText = editorParagraphs[index] as NSString
        guard offset <= nsText.length,
              offset == nsText.length || nsText.rangeOfComposedCharacterSequence(at: offset).location == offset,
              paragraph.uri == w,
              paragraph.parent?.uri == w,
              ["body", "tc"].contains(paragraph.parent?.imageEditLocalName ?? "") else {
            throw OOXMLPackageError.unsafeStructuralParagraphEdit
        }

        let runs = paragraph.imageEditElements.filter { $0.imageEditLocalName != "pPr" }
        guard paragraph.imageEditElements.allSatisfy({
            $0.uri == w && ["pPr", "r"].contains($0.imageEditLocalName ?? "")
        }) else { throw OOXMLPackageError.unsafeStructuralParagraphEdit }
        var mapped = [(run: XMLElement, content: [XMLElement], length: Int)]()
        for run in runs {
            var length = 0
            let elements = run.imageEditElements
            let content = elements.filter { $0.imageEditLocalName != "rPr" }
            guard elements.allSatisfy({ $0.uri == w }),
                  elements.filter({ $0.imageEditLocalName == "rPr" }).count <= 1 else {
                throw OOXMLPackageError.unsafeStructuralParagraphEdit
            }
            for child in content {
                switch child.imageEditLocalName {
                case "t":
                    guard child.imageEditElements.isEmpty else { throw OOXMLPackageError.unsafeStructuralParagraphEdit }
                    length += ((child.stringValue ?? "") as NSString).length
                case "br", "cr", "tab":
                    guard child.imageEditElements.isEmpty else { throw OOXMLPackageError.unsafeStructuralParagraphEdit }
                    length += 1
                case "drawing":
                    // Do not move or split around unsupported floating,
                    // chart, grouped, or linked objects in this paragraph.
                    guard safeInlinePicture(in: child) != nil else { throw OOXMLPackageError.unsafeDrawingEdit }
                    length += 1
                default: throw OOXMLPackageError.unsafeStructuralParagraphEdit
                }
            }
            mapped.append((run, content, length))
        }
        guard mapped.reduce(0, { $0 + $1.length }) == nsText.length else {
            throw OOXMLPackageError.unsafeTextMapping
        }

        let drawingRun = XMLElement(name: paragraph.imageEditQualified("r"))
        drawingRun.addChild(try drawingElement(
            relationshipID: relationshipID, widthPoints: widthPoints, heightPoints: heightPoints,
            name: name, reservedDrawingIDs: reservedDrawingIDs
        ))
        var offsetInRuns = 0
        var inserted = false
        for item in mapped {
            let cut = offset - offsetInRuns
            guard let runIndex = paragraph.children?.firstIndex(where: { $0 === item.run }) else {
                throw OOXMLPackageError.unsafeTextMapping
            }
            if cut == 0 {
                paragraph.insertChild(drawingRun, at: runIndex)
                inserted = true
                break
            }
            if cut == item.length {
                paragraph.insertChild(drawingRun, at: runIndex + 1)
                inserted = true
                break
            }
            if 0 < cut && cut < item.length {
                // Both text fragments retain the original simple formatting;
                // the image is in its own run so adjacent edits are independent.
                let suffixRun = XMLElement(name: item.run.name ?? paragraph.imageEditQualified("r"))
                if let original = item.run.imageEditDirect("rPr", uri: w) {
                    guard original.imageEditElements.allSatisfy({
                        $0.uri == w && $0.imageEditElements.isEmpty
                            && $0.imageEditLocalName?.hasSuffix("Change") == false
                    }), let copy = original.copy() as? XMLElement else {
                        throw OOXMLPackageError.unsafeStructuralParagraphEdit
                    }
                    suffixRun.addChild(copy)
                }
                // Refuse to duplicate unknown run metadata while splitting.
                guard (item.run.attributes ?? []).allSatisfy({
                    $0.uri == w && ($0.imageEditLocalName ?? "").hasPrefix("rsid")
                }) else { throw OOXMLPackageError.unsafeStructuralParagraphEdit }
                suffixRun.namespaces = item.run.namespaces?.compactMap { $0.copy() as? XMLNode }
                suffixRun.attributes = item.run.attributes?.compactMap { $0.copy() as? XMLNode }
                var runOffset = 0
                for element in item.content {
                    let isText = element.imageEditLocalName == "t"
                    let value = (element.stringValue ?? "") as NSString
                    let count = isText ? value.length : 1
                    if runOffset >= cut {
                        element.detach()
                        suffixRun.addChild(element)
                    } else if runOffset + count > cut {
                        guard isText, (element.attributes ?? []).allSatisfy({ $0.name == "xml:space" }) else {
                            throw OOXMLPackageError.unsafeStructuralParagraphEdit
                        }
                        let n = cut - runOffset
                        let before = value.substring(to: n)
                        let after = value.substring(from: n)
                        element.stringValue = before
                        element.imageEditSetXMLSpace(for: before)
                        let tail = XMLElement(name: element.name ?? paragraph.imageEditQualified("t"), stringValue: after)
                        tail.namespaces = element.namespaces?.compactMap { $0.copy() as? XMLNode }
                        tail.imageEditSetXMLSpace(for: after)
                        suffixRun.addChild(tail)
                    }
                    runOffset += count
                }
                paragraph.insertChild(drawingRun, at: runIndex + 1)
                paragraph.insertChild(suffixRun, at: runIndex + 2)
                inserted = true
                break
            }
            offsetInRuns += item.length
        }
        if !inserted { paragraph.addChild(drawingRun) }
        let result = document.xmlData(options: [.nodePreserveAll])
        var expected = editorParagraphs
        expected[index] = nsText.replacingCharacters(in: NSRange(location: offset, length: 0), with: OOXMLImageCatalog.objectCharacter)
        let actual = try OOXMLDocumentXML(data: result).paragraphTexts
        guard actual.count == expected.count,
              zip(actual, expected).allSatisfy({ $0.utf16.elementsEqual($1.utf16) }) else {
            throw OOXMLPackageError.unsafeTextMapping
        }
        return result
    }

    private static func soleBlip(in container: XMLElement) -> XMLElement? {
        let blips = container.imageEditDescendants("blip", uri: drawingMainNamespace)
        return blips.count == 1 ? blips[0] : nil
    }

    private static func safeInlinePicture(in drawing: XMLElement) -> (inline: XMLElement, picture: XMLElement)? {
        guard drawing.uri == imageWordNamespace, drawing.imageEditElements.count == 1,
              let inline = drawing.imageEditDirect("inline", uri: wordDrawingNamespace),
              let graphic = inline.imageEditDirect("graphic", uri: drawingMainNamespace),
              let graphicData = graphic.imageEditDirect("graphicData", uri: drawingMainNamespace),
              graphicData.attribute(forName: "uri")?.stringValue == pictureNamespace,
              let picture = graphicData.imageEditDirect("pic", uri: pictureNamespace),
              let fill = picture.imageEditDirect("blipFill", uri: pictureNamespace),
              let blip = fill.imageEditDirect("blip", uri: drawingMainNamespace),
              blip.attribute(forLocalName: "embed", uri: imageRelationshipNamespace) != nil,
              blip.attribute(forLocalName: "link", uri: imageRelationshipNamespace) == nil else { return nil }
        return (inline, picture)
    }

    private static func drawingPropertyIDs(in parts: [String: Data]) throws -> Set<UInt32> {
        var ids = Set<UInt32>()
        for (path, data) in parts where path.hasPrefix("word/") && path.hasSuffix(".xml") {
            let filename = (path as NSString).lastPathComponent
            guard ["document", "header", "footer", "comments", "footnotes", "endnotes"].contains(where: {
                filename.hasPrefix($0)
            }) else { continue }
            let document = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
            for node in try document.nodes(forXPath: "//*[local-name()='docPr']") {
                if let element = node as? XMLElement, element.uri == wordDrawingNamespace,
                   let value = element.attribute(forName: "id")?.stringValue, let id = UInt32(value) {
                    ids.insert(id)
                }
            }
        }
        return ids
    }

    private static func drawingElement(
        relationshipID: String,
        widthPoints: Double,
        heightPoints: Double,
        name: String,
        reservedDrawingIDs: Set<UInt32>
    ) throws -> XMLElement {
        let cx = Int64((widthPoints * 12_700).rounded())
        let cy = Int64((heightPoints * 12_700).rounded())
        var docPropertyID: UInt32 = 1
        while reservedDrawingIDs.contains(docPropertyID) {
            guard docPropertyID < UInt32.max else { throw OOXMLPackageError.invalidPackage }
            docPropertyID += 1
        }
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
        target: String,
        reserving referencedIDs: Set<String> = []
    ) throws -> (data: Data, identifier: String) {
        var batch = try ImageRelationshipBatch(existingData, reserving: referencedIDs)
        let id = batch.add(target: target)
        return (batch.data, id)
    }

    private struct ImageRelationshipBatch {
        private let document: XMLDocument
        private let root: XMLElement
        private var occupied: Set<Int>
        private var next = 1

        init(_ data: Data?, reserving ids: Set<String>) throws {
            if let data {
                document = try XMLDocument(data: data, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
            } else {
                document = try XMLDocument(
                    xmlString: "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"/>",
                    options: [.nodePreserveAll])
            }
            guard document.dtd == nil, let root = document.rootElement(), root.uri == packageRelationshipNamespace,
                  root.imageEditLocalName == "Relationships" else { throw OOXMLPackageError.invalidPackage }
            self.root = root
            let known = ids.union(root.imageEditElements.filter {
                $0.uri == packageRelationshipNamespace && $0.imageEditLocalName == "Relationship"
            }.compactMap { $0.attribute(forName: "Id")?.stringValue })
            occupied = Set(known.compactMap { $0.hasPrefix("rId") ? Int($0.dropFirst(3)) : nil })
        }

        mutating func add(target: String) -> String {
            while !occupied.insert(next).inserted { next += 1 }
            let identifier = "rId\(next)"
            next += 1
            let node = XMLElement(name: root.imageEditQualified("Relationship"), uri: packageRelationshipNamespace)
            node.addAttribute(XMLNode.attribute(withName: "Id", stringValue: identifier) as! XMLNode)
            node.addAttribute(XMLNode.attribute(withName: "Type",
                stringValue: "http://schemas.openxmlformats.org/officeDocument/2006/relationships/image") as! XMLNode)
            node.addAttribute(XMLNode.attribute(withName: "Target", stringValue: target) as! XMLNode)
            root.addChild(node)
            return identifier
        }

        var data: Data { document.xmlData(options: [.nodePreserveAll]) }
    }

    private static func findDrawing(
        relationshipID: String,
        stableID: String,
        in document: XMLDocument
    ) throws -> XMLElement? {
        let expectedDocID = stableID.split(separator: "#").dropFirst().first.map(String.init)
        let drawings = try document.nodes(forXPath: "//*[local-name()='drawing']")
            .compactMap { $0 as? XMLElement }
        let matches = drawings.filter { drawing in
            guard drawing.uri == imageWordNamespace,
                  let container = drawing.imageEditDirect("inline", uri: wordDrawingNamespace)
                    ?? drawing.imageEditDirect("anchor", uri: wordDrawingNamespace) else { return false }
            let blips = container.imageEditDescendants("blip", uri: drawingMainNamespace)
            guard blips.count == 1 else { return false }
            let blip = blips[0]
            guard blip.attribute(forLocalName: "embed", uri: imageRelationshipNamespace)?.stringValue == relationshipID
                || blip.attribute(forLocalName: "link", uri: imageRelationshipNamespace)?.stringValue == relationshipID else {
                return false
            }
            guard let expectedDocID else { return true }
            return container.imageEditDirect("docPr", uri: wordDrawingNamespace)?
                .attribute(forName: "id")?.stringValue == expectedDocID
        }
        return matches.count == 1 ? matches.first : nil
    }

    private static func canRemoveOrphanImagePart(_ path: String, in parts: [String: Data]) -> Bool {
        guard path.hasPrefix("word/media/") else { return false }
        for (name, data) in parts where name.hasSuffix(".rels") {
            guard let root = (try? XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]))?.rootElement(),
                  root.uri == packageRelationshipNamespace else { return false }
            let directory: String
            if name == "_rels/.rels" { directory = "" }
            else {
                let base = (name as NSString).deletingLastPathComponent
                guard (base as NSString).lastPathComponent == "_rels" else { return false }
                directory = (base as NSString).deletingLastPathComponent
            }
            for rel in root.imageEditElements where rel.uri == packageRelationshipNamespace
                && rel.imageEditLocalName == "Relationship"
                && rel.attribute(forName: "TargetMode")?.stringValue != "External" {
                guard let target = rel.attribute(forName: "Target")?.stringValue,
                      let withoutFragment = target.split(separator: "#", maxSplits: 1).first,
                      let decoded = String(withoutFragment).removingPercentEncoding else { return false }
                let candidate = decoded.hasPrefix("/") ? decoded : directory + "/" + decoded
                var components = [Substring]()
                for component in candidate.split(separator: "/") {
                    if component == ".." {
                        guard !components.isEmpty else { return false }
                        components.removeLast()
                    } else if component != "." {
                        components.append(component)
                    }
                }
                if components.joined(separator: "/").lowercased() == path.lowercased() { return false }
            }
        }
        return true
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
        try addImageContentTypes(to: data, extensions: [`extension`])
    }

    private static func addImageContentTypes(to data: Data?, extensions: Set<String>) throws -> Data {
        guard let data else { throw OOXMLPackageError.invalidPackage }
        let document = try XMLDocument(data: data, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
        guard document.dtd == nil, let root = document.rootElement(), root.uri == contentTypeNamespace,
              root.imageEditLocalName == "Types" else { throw OOXMLPackageError.invalidPackage }
        var changed = false
        for ext in extensions.sorted() {
            let defaults = root.imageEditElements.filter {
                $0.imageEditLocalName == "Default" && $0.uri == contentTypeNamespace
                    && $0.attribute(forName: "Extension")?.stringValue?.lowercased() == ext
            }
            if let existing = defaults.first {
                guard defaults.count == 1,
                      existing.attribute(forName: "ContentType")?.stringValue?.lowercased()
                        == imageMIMEType(for: ext) else { throw OOXMLPackageError.invalidPackage }
                continue
            }
            let element = XMLElement(name: root.imageEditQualified("Default"), uri: contentTypeNamespace)
            element.addAttribute(XMLNode.attribute(withName: "Extension", stringValue: ext) as! XMLNode)
            element.addAttribute(XMLNode.attribute(withName: "ContentType", stringValue: imageMIMEType(for: ext)) as! XMLNode)
            root.addChild(element)
            changed = true
        }
        return changed ? document.xmlData(options: [.nodePreserveAll]) : data
    }

    private static func registerReplacementImageType(
        part: String, fileExtension: String, in data: Data?
    ) throws -> Data {
        guard let data else { throw OOXMLPackageError.invalidPackage }
        let document = try XMLDocument(data: data, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
        guard let root = document.rootElement(), root.uri == contentTypeNamespace,
              root.imageEditLocalName == "Types" else { throw OOXMLPackageError.invalidPackage }
        let filename = "/" + part
        let parts = root.imageEditElements.filter { $0.uri == contentTypeNamespace }
        guard !parts.contains(where: {
            $0.imageEditLocalName == "Override"
                && $0.attribute(forName: "PartName")?.stringValue?.lowercased() == filename.lowercased()
        }) else { throw OOXMLPackageError.invalidPackage }
        let defaults = parts.filter {
            $0.imageEditLocalName == "Default"
                && $0.attribute(forName: "Extension")?.stringValue?.lowercased() == fileExtension
        }
        let mime = imageMIMEType(for: fileExtension)
        if defaults.count == 1, defaults[0].attribute(forName: "ContentType")?.stringValue?.lowercased() == mime {
            return data
        }
        // Scope the MIME to the new part, never touch a Default that may
        // cover unrelated or unknown assets already in the document.
        let override = XMLElement(name: root.imageEditQualified("Override"), uri: contentTypeNamespace)
        override.addAttribute(XMLNode.attribute(withName: "PartName", stringValue: filename) as! XMLNode)
        override.addAttribute(XMLNode.attribute(withName: "ContentType", stringValue: mime) as! XMLNode)
        root.addChild(override)
        return document.xmlData(options: [.nodePreserveAll])
    }

    private static func nextMediaPath(extension: String, parts: [String: Data]) -> String {
        var index = 1
        while parts["word/media/image\(index).\(`extension`)"] != nil { index += 1 }
        return "word/media/image\(index).\(`extension`)"
    }

    private static func normalizedImageExtension(_ value: String) -> String? {
        switch value.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) {
        case "png": return "png"
        case "jpg", "jpeg": return "jpeg"
        case "tif", "tiff": return "tiff"
        case "gif": return "gif"
        default: return nil
        }
    }

    private static func hasImageSignature(_ data: Data, extension: String) -> Bool {
        switch `extension` {
        case "png": return data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10])
        case "jpeg": return data.starts(with: [255, 216, 255])
        case "gif": return data.starts(with: Data("GIF87a".utf8)) || data.starts(with: Data("GIF89a".utf8))
        case "tiff": return data.starts(with: [73, 73, 42, 0]) || data.starts(with: [77, 77, 0, 42])
        default: return false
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
    var imageEditElements: [XMLElement] { (children ?? []).compactMap { $0 as? XMLElement } }

    func imageEditDirect(_ name: String, uri: String) -> XMLElement? {
        imageEditElements.first { $0.imageEditLocalName == name && $0.uri == uri }
    }

    func imageEditDescendants(_ name: String, uri: String) -> [XMLElement] {
        imageEditElements.flatMap { child in
            (child.imageEditLocalName == name && child.uri == uri ? [child] : [])
                + child.imageEditDescendants(name, uri: uri)
        }
    }

    func imageEditQualified(_ name: String) -> String {
        guard let prefix, !prefix.isEmpty else { return name }
        return "\(prefix):\(name)"
    }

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
