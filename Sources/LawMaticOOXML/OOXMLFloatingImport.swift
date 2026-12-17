#if os(macOS)
import Foundation
import ImageIO

/// A display-only subset of the Word floating drawing model. Unsupported
/// drawings deliberately keep their source XML and are never re-authored.
public enum OOXMLFloatingImport: Equatable, Sendable {
    case fixed(Geometry)
    case preserved(Reason)
    case hidden

    public enum Reason: String, Equatable, Sendable {
        case story
        case image
        case position
        case shape
        case wrapping
    }

    public enum Reference: String, Equatable, Sendable { case page, margin, column, paragraph }
    public enum Side: String, Equatable, Sendable { case bothSides, left, right }
    public enum Wrapping: Equatable, Sendable {
        case none
        case square(Side)
        case topAndBottom
    }

    public struct Offset: Equatable, Sendable {
        public let reference: Reference
        public let points: Double
    }

    public struct Insets: Equatable, Sendable {
        public let top: Double
        public let right: Double
        public let bottom: Double
        public let left: Double

        static let zero = Self(top: 0, right: 0, bottom: 0, left: 0)
    }

    public struct Geometry: Equatable, Sendable {
        public let horizontal: Offset
        public let vertical: Offset
        public let widthPoints: Double
        public let heightPoints: Double
        public let wrapping: Wrapping
        public let distances: Insets
        /// Additional wrapping bounds; these do not resize the raster.
        public let effectExtents: Insets
        /// Includes inactive anchor metadata overridden by a child extent.
        public let hasNonzeroEffectMetadata: Bool
        public let behindText: Bool
        public let stackOrder: UInt32
        public let allowsOverlap: Bool
        public var followsParagraph: Bool {
            horizontal.reference == .column && vertical.reference == .paragraph
        }
    }
}

enum OOXMLFloatingPictureReader {
    private static let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    private static let wp = "http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
    private static let wp14 = "http://schemas.microsoft.com/office/word/2010/wordprocessingDrawing"
    private static let a = "http://schemas.openxmlformats.org/drawingml/2006/main"
    private static let pic = "http://schemas.openxmlformats.org/drawingml/2006/picture"
    private static let r = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"

    static func classify(
        anchor: XMLElement, drawing: XMLElement, sourcePart: String,
        mediaData: Data?, relationshipType: String?
    ) -> OOXMLFloatingImport {
        if enabled(anchor.attribute(forName: "hidden")?.stringValue) { return .hidden }
        guard sourcePart == OOXMLPackage.mainDocumentPath,
              drawing.parent?.localName == "r", drawing.parent?.uri == w,
              drawing.parent?.parent?.localName == "p", drawing.parent?.parent?.uri == w,
              drawing.parent?.parent?.parent?.localName == "body", drawing.parent?.parent?.parent?.uri == w
        else { return .preserved(.story) }

        switch pictureShapeError(container: anchor, drawing: drawing, mediaData: mediaData, relationshipType: relationshipType) {
        case let reason?: return .preserved(reason)
        case nil: break
        }

        guard let extent = anchor.child("extent", wp),
              let width = points(extent.attribute(forName: "cx")?.stringValue),
              let height = points(extent.attribute(forName: "cy")?.stringValue)
        else { return .preserved(.shape) }

        guard anchor.elementsOnly.filter({ $0.uri == wp14 && ["sizeRelH", "sizeRelV"].contains($0.localName ?? "") })
                .allSatisfy({ $0.elementsOnly.count == 1 && $0.elementsOnly.first?.stringValue == "0" }) else {
            return .preserved(.position)
        }

        let x: OOXMLFloatingImport.Offset
        let y: OOXMLFloatingImport.Offset
        if enabled(anchor.attribute(forName: "simplePos")?.stringValue) {
            guard let simple = anchor.child("simplePos", wp),
                  let px = points(simple.attribute(forName: "x")?.stringValue),
                  let py = points(simple.attribute(forName: "y")?.stringValue) else { return .preserved(.position) }
            x = .init(reference: .page, points: px)
            y = .init(reference: .page, points: py)
        } else {
            guard let px = axis("positionH", anchor), let py = axis("positionV", anchor) else {
                return .preserved(.position)
            }
            x = px
            y = py
        }

        let relative = x.reference == .column && y.reference == .paragraph
        let absolute = [.page, .margin].contains(x.reference) && [.page, .margin].contains(y.reference)
        guard relative || absolute else { return .preserved(.position) }

        let nodes = anchor.elementsOnly.filter { $0.uri == wp && $0.localName?.hasPrefix("wrap") == true }
        guard nodes.count == 1, let wrap = nodes.first else { return .preserved(.wrapping) }
        let behind = enabled(anchor.attribute(forName: "behindDoc")?.stringValue)
        let wrapping: OOXMLFloatingImport.Wrapping
        switch wrap.localName {
        case "wrapNone":
            wrapping = .none
        case "wrapSquare":
            guard !behind, let raw = wrap.attribute(forName: "wrapText")?.stringValue,
                  let side = OOXMLFloatingImport.Side(rawValue: raw) else { return .preserved(.wrapping) }
            wrapping = .square(side)
        case "wrapTopAndBottom":
            guard !behind else { return .preserved(.wrapping) }
            wrapping = .topAndBottom
        default:
            return .preserved(.wrapping)
        }
        // This is the native Word "Square" default pair. No other relative
        // flow is guessed while pagination can still move the anchor.
        if relative && wrapping != .square(.bothSides) {
            return .preserved(.wrapping)
        }
        let anchorExtent = anchor.child("effectExtent", wp)
        let childExtent = wrap.child("effectExtent", wp)
        let anchorInsets: OOXMLFloatingImport.Insets
        let childInsets: OOXMLFloatingImport.Insets
        if wrapping == .topAndBottom {
            guard anchor.elementsOnly.filter({ $0.uri == wp && $0.localName == "effectExtent" }).count <= 1,
                  wrap.elementsOnly.filter({ $0.uri == wp && $0.localName == "effectExtent" }).count <= 1,
                  let a = knownEffectInsets(anchorExtent), let b = knownEffectInsets(childExtent)
            else { return .preserved(.wrapping) }
            anchorInsets = a
            childInsets = b
        } else {
            // Nonzero extent metadata was not supported for these modes.
            // Keep their established rendering and eligibility unchanged.
            guard anchorExtent.map(allZero) != false else { return .preserved(.shape) }
            guard childExtent.map(allZero) != false else { return .preserved(.wrapping) }
            anchorInsets = .zero
            childInsets = .zero
        }
        let effectiveExtent = childExtent == nil ? anchorInsets : childInsets
        func distance(_ name: String) -> Double? {
            guard wrapping != .none else { return 0 }
            let acceptsChildDistance = wrapping != .topAndBottom || ["distT", "distB"].contains(name)
            let raw = (acceptsChildDistance ? wrap.attribute(forName: name)?.stringValue : nil)
                ?? anchor.attribute(forName: name)?.stringValue
            guard let raw else { return 0 }
            guard let n = points(raw), n >= 0 else { return nil }
            return n
        }
        guard let top = distance("distT"), let right = distance("distR"),
              let bottom = distance("distB"), let left = distance("distL") else { return .preserved(.wrapping) }

        return .fixed(.init(horizontal: x, vertical: y, widthPoints: width, heightPoints: height,
                            wrapping: wrapping, distances: .init(top: top, right: right, bottom: bottom, left: left),
                            effectExtents: effectiveExtent,
                            hasNonzeroEffectMetadata: anchorInsets != .zero || childInsets != .zero,
                            behindText: behind,
                            stackOrder: UInt32(anchor.attribute(forName: "relativeHeight")?.stringValue ?? "") ?? 0,
                            allowsOverlap: enabled(anchor.attribute(forName: "allowOverlap")?.stringValue)))
    }

    static func canEditPagePosition(
        inline: XMLElement?, anchor: XMLElement?, drawing: XMLElement, sourcePart: String,
        mediaData: Data?, relationshipType: String?, floating: OOXMLFloatingImport?,
        permitsInlineCrop: Bool = false
    ) -> Bool {
        guard sourcePart == OOXMLPackage.mainDocumentPath,
              drawing.elementsOnly.count == 1, drawing.uri == w,
              drawing.parent?.localName == "r", drawing.parent?.uri == w,
              drawing.parent?.parent?.localName == "p", drawing.parent?.parent?.uri == w,
              drawing.parent?.parent?.parent?.localName == "body", drawing.parent?.parent?.parent?.uri == w,
              let container = inline ?? anchor, container.uri == wp,
              let docPr = container.child("docPr", wp),
              UInt32(docPr.attribute(forName: "id")?.stringValue ?? "") != nil,
              !enabled(docPr.attribute(forName: "hidden")?.stringValue),
              let imageGraphic = container.child("graphic", a)?.child("graphicData", a)?.child("pic", pic),
              let blip = imageGraphic.child("blipFill", pic)?.child("blip", a),
              blip.elementsOnly.filter({ $0.uri == a && $0.localName == "extLst" }).allSatisfy({ list in
                  list.elementsOnly.allSatisfy { ext in
                      ext.uri == a && ext.localName == "ext" && ext.elementsOnly.allSatisfy { flag in
                          flag.localName == "useLocalDpi" && flag.uri == "http://schemas.microsoft.com/office/drawing/2010/main"
                      }
                  }
              })
        else { return false }

        if let inline {
            // Conversion adds only the standard anchor properties/children.
            // Do not turn unknown inline markup into an unsupported anchor.
            let expected = ["extent", "effectExtent", "docPr", "cNvGraphicFramePr"]
            let wpElements = inline.elementsOnly.filter { $0.uri == wp }
            let wpNames = wpElements.compactMap(\.localName)
            guard wpNames == expected.filter(wpNames.contains), Set(wpNames).count == wpNames.count,
                  inline.elementsOnly.count == wpElements.count + 1,
                  inline.elementsOnly.last?.uri == a, inline.elementsOnly.last?.localName == "graphic",
                  (inline.attributes ?? []).allSatisfy({ attribute in
                      if (attribute.uri ?? "").isEmpty {
                          return ["distT", "distB", "distL", "distR"].contains(attribute.name ?? "")
                      }
                      return attribute.uri == wp14 && ["anchorId", "editId"].contains(attribute.localName ?? "")
                  }) else { return false }
            return inline.child("effectExtent", wp).map(allZero) != false
                && pictureShapeError(container: inline, drawing: drawing, mediaData: mediaData,
                                     relationshipType: relationshipType, permitsCrop: permitsInlineCrop) == nil
        }

        guard let anchor, case let .fixed(geometry) = floating,
              geometry.horizontal.reference == geometry.vertical.reference,
              [.page, .margin].contains(geometry.horizontal.reference),
              ["0", "false", "off"].contains(anchor.attribute(forName: "simplePos")?.stringValue ?? "0"),
              anchor.elementsOnly.filter({ $0.uri == wp && $0.localName == "positionH" }).count == 1,
              anchor.elementsOnly.filter({ $0.uri == wp && $0.localName == "positionV" }).count == 1
        else { return false }
        if case .square = geometry.wrapping {
            guard let wrap = anchor.child("wrapSquare", wp), isSimpleSquare(wrap) else { return false }
        }
        if geometry.wrapping == .topAndBottom {
            guard let wrap = anchor.child("wrapTopAndBottom", wp), isSimpleTopAndBottom(wrap) else { return false }
        }
        // Do not change relative Column/Paragraph or ambiguous anchors into
        // a different placement just by opening the position dialog.
        return true
    }

    static let distanceAttributes = ["distT", "distR", "distB", "distL"]

    static func isSimpleSquare(_ wrap: XMLElement) -> Bool {
        guard wrap.uri == wp, wrap.localName == "wrapSquare",
              let side = wrap.attribute(forName: "wrapText")?.stringValue,
              OOXMLFloatingImport.Side(rawValue: side) != nil,
              (wrap.attributes ?? []).allSatisfy({
                  ($0.uri ?? "").isEmpty && (["wrapText"] + distanceAttributes).contains($0.name ?? "")
              }),
              wrap.elementsOnly.count <= 1 else { return false }
        return wrap.elementsOnly.allSatisfy {
            $0.uri == wp && $0.localName == "effectExtent" && $0.elementsOnly.isEmpty
                && ($0.attributes ?? []).allSatisfy { a in
                    (a.uri ?? "").isEmpty && ["l", "t", "r", "b"].contains(a.name ?? "")
                        && Int64(a.stringValue ?? "") == 0
                }
        }
    }

    static func isSimpleTopAndBottom(_ wrap: XMLElement) -> Bool {
        guard wrap.uri == wp, wrap.localName == "wrapTopAndBottom",
              (wrap.attributes ?? []).allSatisfy({
                  ($0.uri ?? "").isEmpty && ["distT", "distB"].contains($0.name ?? "")
              }), wrap.elementsOnly.count <= 1 else { return false }
        return wrap.elementsOnly.allSatisfy { knownEffectInsets($0) != nil }
    }

    static func knownEffectInsets(_ extent: XMLElement?) -> OOXMLFloatingImport.Insets? {
        guard let extent else { return .zero }
        // Support a rectangular, nonnegative extension of the wrapping area,
        // not an arbitrary effect graph, signed clipping, or alternate shape.
        guard extent.uri == wp, extent.localName == "effectExtent",
              extent.elementsOnly.isEmpty, (extent.attributes ?? []).count == 4,
              (extent.attributes ?? []).allSatisfy({ ($0.uri ?? "").isEmpty }),
              let t = points(extent.attribute(forName: "t")?.stringValue), t >= 0,
              let b = points(extent.attribute(forName: "b")?.stringValue), b >= 0,
              let l = points(extent.attribute(forName: "l")?.stringValue), l >= 0,
              let r = points(extent.attribute(forName: "r")?.stringValue), r >= 0 else { return nil }
        return .init(top: t, right: r, bottom: b, left: l)
    }

    private static func pictureShapeError(
        container: XMLElement, drawing: XMLElement, mediaData: Data?, relationshipType: String?,
        permitsCrop: Bool = false
    ) -> OOXMLFloatingImport.Reason? {
        guard container.uri == wp, drawing.uri == w,
              let graphicData = container.child("graphic", a)?.child("graphicData", a),
              graphicData.attribute(forName: "uri")?.stringValue == pic,
              let picture = graphicData.child("pic", pic),
              let fill = picture.child("blipFill", pic),
              let blip = fill.child("blip", a),
              blip.attribute(forLocalName: "embed", uri: r) != nil,
              blip.attribute(forLocalName: "link", uri: r) == nil,
              relationshipType == r + "/image", let mediaData,
              mediaData.count <= 25 * 1024 * 1024,
              boundedRaster(mediaData)
        else { return .image }

        guard let extent = container.child("extent", wp),
              let width = points(extent.attribute(forName: "cx")?.stringValue), width > 0,
              let height = points(extent.attribute(forName: "cy")?.stringValue), height > 0,
              let shape = picture.child("spPr", pic),
              let transform = shape.child("xfrm", a),
              let transformExtent = transform.child("ext", a),
              points(transformExtent.attribute(forName: "cx")?.stringValue) == width,
              points(transformExtent.attribute(forName: "cy")?.stringValue) == height,
              zeroAttribute("rot", in: transform),
              !enabled(transform.attribute(forName: "flipH")?.stringValue),
              !enabled(transform.attribute(forName: "flipV")?.stringValue),
              shape.child("prstGeom", a)?.attribute(forName: "prst")?.stringValue == "rect",
              shape.child("custGeom", a) == nil,
              shape.child("effectLst", a)?.elementsOnly.isEmpty != false, shape.child("effectDag", a) == nil,
              shape.child("ln", a).map({ $0.child("noFill", a) != nil }) != false,
              fill.child("tile", a) == nil,
              permitsCrop || fill.child("srcRect", a).map(allZero) != false,
              fill.child("stretch", a)?.child("fillRect", a).map(allZero) != false,
              blip.elementsOnly.allSatisfy({ $0.uri == a && $0.localName == "extLst" }) else {
            return .shape
        }

        return nil
    }

    private static func boundedRaster(_ data: Data) -> Bool {
        rasterFileExtension(data) != nil
    }

    /// The media format follows verified bytes, never the old target suffix
    /// or the name of the user's file.
    static func rasterFileExtension(_ data: Data) -> String? {
        guard data.count <= 25 * 1024 * 1024,
              data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]) || data.starts(with: [255, 216, 255]),
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              (1...16_000).contains(width), (1...16_000).contains(height),
              width * height <= 64_000_000 else { return nil }
        let orientation = info[kCGImagePropertyOrientation] as? Int ?? 1
        guard orientation == 1, let type = CGImageSourceGetType(source),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else { return nil }
        switch type as String {
        case "public.png": return "png"
        case "public.jpeg": return "jpeg"
        default: return nil
        }
    }

    private static func axis(_ name: String, _ anchor: XMLElement) -> OOXMLFloatingImport.Offset? {
        guard let position = anchor.child(name, wp), position.elementsOnly.count == 1,
              let name = position.attribute(forName: "relativeFrom")?.stringValue,
              let reference = OOXMLFloatingImport.Reference(rawValue: name),
              let offset = points(position.child("posOffset", wp)?.stringValue) else { return nil }
        return .init(reference: reference, points: offset)
    }

    private static func points(_ text: String?) -> Double? {
        guard let text, let emu = Int64(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              (-127_000_000...127_000_000).contains(emu) else { return nil }
        return Double(emu) / 12_700
    }

    private static func enabled(_ value: String?) -> Bool {
        ["1", "true", "on"].contains(value ?? "")
    }

    private static func zeroAttribute(_ name: String, in element: XMLElement) -> Bool {
        guard let value = element.attribute(forName: name)?.stringValue else { return true }
        return Int64(value) == 0
    }

    private static func allZero(_ element: XMLElement) -> Bool {
        (element.attributes ?? []).allSatisfy { Int64($0.stringValue ?? "") == 0 }
    }
}

private extension XMLElement {
    var elementsOnly: [XMLElement] { (children ?? []).compactMap { $0 as? XMLElement } }
    func child(_ name: String, _ uri: String) -> XMLElement? {
        elementsOnly.first { $0.localName == name && $0.uri == uri }
    }
}
#endif
