import AppKit
import Foundation

public struct OOXMLEditorTextStyle: Equatable, Sendable {
    public var isBold: Bool
    public var isItalic: Bool
    public var isUnderlined: Bool
    public var isStruckThrough: Bool
    public var fontName: String?
    public var fontSize: Double?
    public var foregroundRGB: String?

    public init(
        isBold: Bool = false,
        isItalic: Bool = false,
        isUnderlined: Bool = false,
        isStruckThrough: Bool = false,
        fontName: String? = nil,
        fontSize: Double? = nil,
        foregroundRGB: String? = nil
    ) {
        self.isBold = isBold
        self.isItalic = isItalic
        self.isUnderlined = isUnderlined
        self.isStruckThrough = isStruckThrough
        self.fontName = fontName
        self.fontSize = fontSize
        self.foregroundRGB = foregroundRGB
    }
}

public struct OOXMLEditorParagraphStyle: Equatable, Sendable {
    public enum Alignment: String, Sendable {
        case left
        case center
        case right
        case both
    }

    public var alignment: Alignment
    public var leftIndentPoints: Double
    public var rightIndentPoints: Double
    public var firstLineIndentPoints: Double
    public var spacingBeforePoints: Double
    public var spacingAfterPoints: Double

    public init(
        alignment: Alignment = .left,
        leftIndentPoints: Double = 0,
        rightIndentPoints: Double = 0,
        firstLineIndentPoints: Double = 0,
        spacingBeforePoints: Double = 0,
        spacingAfterPoints: Double = 0
    ) {
        self.alignment = alignment
        self.leftIndentPoints = leftIndentPoints
        self.rightIndentPoints = rightIndentPoints
        self.firstLineIndentPoints = firstLineIndentPoints
        self.spacingBeforePoints = spacingBeforePoints
        self.spacingAfterPoints = spacingAfterPoints
    }
}

public struct OOXMLEditorSnapshot: Equatable, @unchecked Sendable {
    public struct TextRun: Equatable, Sendable {
        public let range: NSRange
        public let style: OOXMLEditorTextStyle
    }

    public struct Paragraph: Equatable, Sendable {
        public let range: NSRange
        public let style: OOXMLEditorParagraphStyle
    }

    public let text: String
    public let textRuns: [TextRun]
    public let paragraphs: [Paragraph]

    public init(attributedString: NSAttributedString) {
        text = attributedString.string
        let fullRange = NSRange(location: 0, length: attributedString.length)

        var runs: [TextRun] = []
        attributedString.enumerateAttributes(in: fullRange) { attributes, range, _ in
            let font = attributes[.font] as? NSFont
            let traits = font.map { NSFontManager.shared.traits(of: $0) } ?? []
            let color = (attributes[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB)
            let rgb = color.map {
                String(
                    format: "%02X%02X%02X",
                    Int(($0.redComponent * 255).rounded()),
                    Int(($0.greenComponent * 255).rounded()),
                    Int(($0.blueComponent * 255).rounded())
                )
            }

            runs.append(
                TextRun(
                    range: range,
                    style: OOXMLEditorTextStyle(
                        isBold: traits.contains(.boldFontMask),
                        isItalic: traits.contains(.italicFontMask),
                        isUnderlined: (attributes[.underlineStyle] as? Int ?? 0) != 0,
                        isStruckThrough: (attributes[.strikethroughStyle] as? Int ?? 0) != 0,
                        fontName: font?.familyName,
                        fontSize: font.map { Double($0.pointSize) },
                        foregroundRGB: rgb
                    )
                )
            )
        }
        textRuns = runs

        let nsText = text as NSString
        var paragraphValues: [Paragraph] = []
        var cursor = 0
        while cursor < max(1, nsText.length) {
            let probe = min(cursor, max(0, nsText.length - 1))
            let range = nsText.paragraphRange(for: NSRange(location: probe, length: 0))
            let attributes = attributedString.length > 0
                ? attributedString.attributes(at: min(probe, attributedString.length - 1), effectiveRange: nil)
                : [:]
            let style = attributes[.paragraphStyle] as? NSParagraphStyle

            let alignment: OOXMLEditorParagraphStyle.Alignment
            switch style?.alignment ?? .left {
            case .center: alignment = .center
            case .right: alignment = .right
            case .justified: alignment = .both
            default: alignment = .left
            }

            paragraphValues.append(
                Paragraph(
                    range: range,
                    style: OOXMLEditorParagraphStyle(
                        alignment: alignment,
                        leftIndentPoints: Double(style?.headIndent ?? 0),
                        rightIndentPoints: Double(-(style?.tailIndent ?? 0)),
                        firstLineIndentPoints: Double((style?.firstLineHeadIndent ?? 0) - (style?.headIndent ?? 0)),
                        spacingBeforePoints: Double(style?.paragraphSpacingBefore ?? 0),
                        spacingAfterPoints: Double(style?.paragraphSpacing ?? 0)
                    )
                )
            )

            let next = NSMaxRange(range)
            if next <= cursor || next >= nsText.length { break }
            cursor = next
        }
        paragraphs = paragraphValues
    }

    public func textStyle(atUTF16Offset offset: Int) -> OOXMLEditorTextStyle? {
        textRuns.first { NSLocationInRange(offset, $0.range) }?.style
    }

    public func paragraphStyle(at index: Int) -> OOXMLEditorParagraphStyle? {
        paragraphs.indices.contains(index) ? paragraphs[index].style : nil
    }
}
