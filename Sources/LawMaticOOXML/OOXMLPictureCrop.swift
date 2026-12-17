#if os(macOS)
import AppKit
import ImageIO

/// Positive insets into the original raster, in 1/1000 of a percent.
/// They alter the source rectangle, not the picture's page frame.
public struct OOXMLPictureCrop: Equatable, Sendable {
    public static let zero = Self(left: 0, top: 0, right: 0, bottom: 0)
    public let left: Int
    public let top: Int
    public let right: Int
    public let bottom: Int

    public init(left: Int, top: Int, right: Int, bottom: Int) {
        self.left = left
        self.top = top
        self.right = right
        self.bottom = bottom
    }

    public var isValid: Bool {
        [left, top, right, bottom].allSatisfy { (0..<100_000).contains($0) }
            && left + right < 100_000 && top + bottom < 100_000
    }

    /// The crop is specified in image pixel coordinates starting at the top
    /// left, which is also the coordinate origin of CGImage.cropping(to:).
    public func croppedRaster(_ source: CGImage) -> CGImage? {
        guard isValid else { return nil }
        if self == .zero { return source }
        let w = CGFloat(source.width), h = CGFloat(source.height)
        let x = w * CGFloat(left) / 100_000, y = h * CGFloat(top) / 100_000
        let maxX = w * CGFloat(100_000 - right) / 100_000
        let maxY = h * CGFloat(100_000 - bottom) / 100_000
        let rect = CGRect(x: x, y: y, width: maxX - x, height: maxY - y)
        return source.cropping(to: rect)
    }

    /// Optional max dimension is for small interactive previews. The document
    /// attachment uses original raster pixels, without recompressing the asset.
    public static func raster(from data: Data, maximumDimension: Int? = nil) -> CGImage? {
        guard OOXMLFloatingPictureReader.rasterFileExtension(data) != nil,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        if let maximumDimension {
            guard (1...4096).contains(maximumDimension) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumDimension
            ] as CFDictionary)
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    static let drawingNamespace = "http://schemas.openxmlformats.org/drawingml/2006/main"
    static let pictureNamespace = "http://schemas.openxmlformats.org/drawingml/2006/picture"

    static func fill(in inline: XMLElement) -> XMLElement? {
        let a = drawingNamespace, p = pictureNamespace
        return inline.elements(forLocalName: "graphic", uri: a).first?
            .elements(forLocalName: "graphicData", uri: a).first?
            .elements(forLocalName: "pic", uri: p).first?
            .elements(forLocalName: "blipFill", uri: p).first
    }

    static func read(from fill: XMLElement) -> Self? {
        let a = drawingNamespace
        guard let picture = fill.parent as? XMLElement, let graphicData = picture.parent as? XMLElement,
              let graphic = graphicData.parent as? XMLElement,
              graphic.elements(forLocalName: "graphicData", uri: a).count == 1,
              (graphic.children ?? []).compactMap({ $0 as? XMLElement }).count == 1,
              (graphicData.children ?? []).compactMap({ $0 as? XMLElement }).count == 1,
              (picture.children ?? []).compactMap({ $0 as? XMLElement }).map({
                  $0.uri == pictureNamespace ? $0.localName : nil
              }) == ["nvPicPr","blipFill","spPr"],
              let shape = picture.elements(forLocalName: "spPr", uri: pictureNamespace).first,
              (shape.children ?? []).compactMap({ $0 as? XMLElement }).allSatisfy({
                  guard $0.uri == a else { return false }
                  if $0.localName == "extLst" { return knownShapeExtensions($0) }
                  return ["xfrm","prstGeom","effectLst","ln"].contains($0.localName ?? "")
              }),
              (fill.attributes ?? []).allSatisfy({
                  ($0.uri ?? "").isEmpty && ["dpi","rotWithShape"].contains($0.name ?? "")
              }) else { return nil }
        let children = (fill.children ?? []).compactMap { $0 as? XMLElement }
        let names = children.compactMap(\.localName)
        // Do not turn a tile, alternate fill, unsafe duplicate or shape
        // extension into an ordinary rectangular crop.
        guard children.allSatisfy({ $0.uri == a }),
              names == ["blip","stretch"] || names == ["blip","srcRect","stretch"],
              let stretch = children.last,
              let fillRect = stretch.elements(forLocalName: "fillRect", uri: a).first,
              (stretch.children ?? []).compactMap({ $0 as? XMLElement }).count == 1,
              (stretch.attributes ?? []).isEmpty,
              (fillRect.children ?? []).isEmpty,
              (fillRect.attributes ?? []).allSatisfy({
                  ($0.uri ?? "").isEmpty && ["l","t","r","b"].contains($0.name ?? "")
                      && parse($0.stringValue) == 0
              }) else { return nil }
        guard names.count == 3 else { return .zero }
        let rect = children[1]
        guard (rect.children ?? []).isEmpty,
              (rect.attributes ?? []).allSatisfy({
                  ($0.uri ?? "").isEmpty && ["l","t","r","b"].contains($0.name ?? "")
              }),
              let l = readAxis("l", from: rect), let t = readAxis("t", from: rect),
              let r = readAxis("r", from: rect), let b = readAxis("b", from: rect) else { return nil }
        let value = Self(left: l, top: t, right: r, bottom: b)
        return value.isValid ? value : nil
    }

    private static func knownShapeExtensions(_ list: XMLElement) -> Bool {
        let extensions = (list.children ?? []).compactMap { $0 as? XMLElement }
        // Word writes this marker even for the rect/no-fill specimen when it
        // changes its crop handles. It does not create an effect by itself.
        return extensions.allSatisfy { ext in
            guard ext.uri == drawingNamespace, ext.localName == "ext",
                  ext.attribute(forName: "uri")?.stringValue == "{53640926-AAD7-44D8-BBD7-CCE9431645EC}"
            else { return false }
            let flags = (ext.children ?? []).compactMap { $0 as? XMLElement }
            return flags.count == 1 && flags[0].localName == "shadowObscured"
                && flags[0].uri == "http://schemas.microsoft.com/office/drawing/2010/main"
                && (flags[0].attributes ?? []).isEmpty && (flags[0].children ?? []).isEmpty
        }
    }

    private static func readAxis(_ name: String, from rect: XMLElement) -> Int? {
        guard let attribute = rect.attribute(forName: name) else { return 0 }
        return parse(attribute.stringValue)
    }

    /// Transitional thousandths and exact percentage lexical forms. Values
    /// with additional nonzero precision are retained in XML, not rounded.
    private static func parse(_ raw: String?) -> Int? {
        guard let raw else { return nil }
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.hasSuffix("%") {
            guard !token.isEmpty, token.utf8.count <= 16 else { return nil }
            return Int(token)
        }
        var number = String(token.dropLast())
        if number.hasPrefix("+") { number.removeFirst() }
        let digits = number.split(separator: ".", omittingEmptySubsequences: false)
        guard !digits.isEmpty, digits.count <= 2, !digits[0].isEmpty,
              digits.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let whole = Int(digits[0]), (0...100).contains(whole) else { return nil }
        let fraction = digits.count == 2 ? String(digits[1]) : ""
        guard fraction.dropFirst(3).allSatisfy({ $0 == "0" }) else { return nil }
        let milli = Int((fraction + "000").prefix(3)) ?? 0
        return whole * 1000 + milli
    }
}
#endif
