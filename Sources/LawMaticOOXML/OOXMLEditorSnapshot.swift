#if os(macOS)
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
    public var highlightRGB: String?
    /// -1 subscript, 0 baseline, 1 superscript.
    public var verticalPosition: Int

    public init(
        isBold: Bool = false,
        isItalic: Bool = false,
        isUnderlined: Bool = false,
        isStruckThrough: Bool = false,
        fontName: String? = nil,
        fontSize: Double? = nil,
        foregroundRGB: String? = nil, highlightRGB: String? = nil, verticalPosition: Int = 0
    ) {
        self.isBold = isBold
        self.isItalic = isItalic
        self.isUnderlined = isUnderlined
        self.isStruckThrough = isStruckThrough
        self.fontName = fontName
        self.fontSize = fontSize
        self.foregroundRGB = foregroundRGB
        self.highlightRGB = highlightRGB
        self.verticalPosition = verticalPosition
    }
}

public struct OOXMLEditorParagraphStyle: Equatable, Sendable {
    public enum Alignment: String, Sendable {
        case left
        case center
        case right
        case both
    }

    public struct TabStop: Equatable, Sendable {
        public var alignment: Alignment
        public var locationPoints: Double

        public init(alignment: Alignment = .left, locationPoints: Double) {
            self.alignment = alignment
            self.locationPoints = locationPoints
        }
    }

    public var alignment: Alignment
    public var leftIndentPoints: Double
    public var rightIndentPoints: Double
    public var firstLineIndentPoints: Double
    public var spacingBeforePoints: Double
    public var spacingAfterPoints: Double
    public var lineHeightMultiple: Double
    public var minimumLineHeightPoints: Double
    public var maximumLineHeightPoints: Double
    public var defaultTabIntervalPoints: Double
    public var tabStops: [TabStop]
    public var numberingID: Int?
    public var numberingLevel: Int?

    public init(
        alignment: Alignment = .left,
        leftIndentPoints: Double = 0,
        rightIndentPoints: Double = 0,
        firstLineIndentPoints: Double = 0,
        spacingBeforePoints: Double = 0,
        spacingAfterPoints: Double = 0,
        lineHeightMultiple: Double = 0,
        minimumLineHeightPoints: Double = 0,
        maximumLineHeightPoints: Double = 0,
        defaultTabIntervalPoints: Double = 0,
        tabStops: [TabStop] = [],
        numberingID: Int? = nil,
        numberingLevel: Int? = nil
    ) {
        self.alignment = alignment
        self.leftIndentPoints = leftIndentPoints
        self.rightIndentPoints = rightIndentPoints
        self.firstLineIndentPoints = firstLineIndentPoints
        self.spacingBeforePoints = spacingBeforePoints
        self.spacingAfterPoints = spacingAfterPoints
        self.lineHeightMultiple = lineHeightMultiple
        self.minimumLineHeightPoints = minimumLineHeightPoints
        self.maximumLineHeightPoints = maximumLineHeightPoints
        self.defaultTabIntervalPoints = defaultTabIntervalPoints
        self.tabStops = tabStops
        self.numberingID = numberingID
        self.numberingLevel = numberingLevel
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
        // Structural ownership, not visible styling. The DOCX projection
        // assigns this stable ID to every paragraph and terminator in a cell.
        let tableCellID: String?
        // The real projected paragraph mark (LF), never the synthetic page break.
        // Its outgoing section ID distinguishes Enter before the mark from Enter after it.
        let sectionEndID: Int?
        // The first retained run witnesses the source pPr. Word for Mac's
        // ordinary Backspace join keeps the leading paragraph's tab format;
        // the mark is a fallback for an empty paragraph.
        let tabParagraphOrigin: Int?
    }

    public let text: String
    public let textRuns: [TextRun]
    public let paragraphs: [Paragraph]

    public init(attributedString: NSAttributedString) {
        let source = Self.removingSyntheticSectionBreaks(from: attributedString)
        text = source.string
        let fullRange = NSRange(location: 0, length: source.length)

        var runs: [TextRun] = []
        source.enumerateAttributes(in: fullRange) { attributes, range, _ in
            let font = attributes[.font] as? NSFont
            let traits = font.map { NSFontManager.shared.traits(of: $0) } ?? []
            func rgb(_ key: NSAttributedString.Key) -> String? {
                guard let color = (attributes[key] as? NSColor)?.usingColorSpace(.sRGB) else { return nil }
                func component(_ scalar: CGFloat) -> Int { Int((min(1, max(0, scalar)) * 255).rounded()) }
                return String(format: "%02X%02X%02X", component(color.redComponent),
                              component(color.greenComponent), component(color.blueComponent))
            }
            let vertical = attributes[.superscript] as? Int ?? 0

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
                        foregroundRGB: rgb(.foregroundColor),
                        highlightRGB: rgb(.backgroundColor),
                        verticalPosition: vertical < 0 ? -1 : vertical > 0 ? 1 : 0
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
            let attributes = source.length > 0
                ? source.attributes(at: min(probe, source.length - 1), effectiveRange: nil)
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
                        spacingAfterPoints: Double(style?.paragraphSpacing ?? 0),
                        lineHeightMultiple: Double(style?.lineHeightMultiple ?? 0),
                        minimumLineHeightPoints: Double(style?.minimumLineHeight ?? 0),
                        maximumLineHeightPoints: Double(style?.maximumLineHeight ?? 0),
                        defaultTabIntervalPoints: Double(style?.defaultTabInterval ?? 0),
                        tabStops: (style?.tabStops ?? []).map {
                            OOXMLEditorParagraphStyle.TabStop(
                                alignment: Self.editorAlignment(from: $0.alignment),
                                locationPoints: Double($0.location)
                            )
                        },
                        numberingID: attributes[.ooxmlNumberingID] as? Int,
                        numberingLevel: attributes[.ooxmlNumberingLevel] as? Int
                    ),
                    tableCellID: attributes[.ooxmlTableCellID] as? String,
                    sectionEndID: {
                        let end = NSMaxRange(range) - 1
                        guard end >= 0, end < source.length, nsText.character(at: end) == 10,
                              source.attribute(.ooxmlSectionBoundary, at: end, effectiveRange: nil) as? Bool == true
                        else { return nil }
                        return source.attribute(.ooxmlSectionIndex, at: end, effectiveRange: nil) as? Int
                    }(),
                    tabParagraphOrigin: {
                        if let origin = attributes[.ooxmlTabParagraphOrigin] as? Int { return origin }
                        let end = NSMaxRange(range) - 1
                        guard end >= 0, end < source.length else { return nil }
                        return source.attribute(.ooxmlTabParagraphOrigin, at: end, effectiveRange: nil) as? Int
                    }()
                )
            )

            let next = NSMaxRange(range)
            if next <= cursor || next >= nsText.length { break }
            cursor = next
        }
        paragraphs = paragraphValues
    }

    public static func normalizedUTF16Location(
        _ editorLocation: Int,
        in attributedString: NSAttributedString
    ) -> Int {
        guard attributedString.length > 0 else { return 0 }
        let upperBound = min(max(0, editorLocation), attributedString.length)
        var removed = 0
        attributedString.enumerateAttribute(
            .ooxmlSyntheticSectionBreak,
            in: NSRange(location: 0, length: upperBound)
        ) { value, range, _ in
            if value as? Bool == true { removed += range.length }
        }
        return upperBound - removed
    }

    public func textStyle(atUTF16Offset offset: Int) -> OOXMLEditorTextStyle? {
        textRun(atUTF16Offset: offset)?.style
    }

    /// NSAttributedString enumerates disjoint, ordered ranges; seeking by
    /// their end avoids rescanning every previous run for each style boundary.
    func textRun(atUTF16Offset offset: Int) -> TextRun? {
        var lower = 0
        var upper = textRuns.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if NSMaxRange(textRuns[middle].range) <= offset { lower = middle + 1 }
            else { upper = middle }
        }
        guard lower < textRuns.count, NSLocationInRange(offset, textRuns[lower].range) else { return nil }
        return textRuns[lower]
    }

    public func paragraphStyle(at index: Int) -> OOXMLEditorParagraphStyle? {
        paragraphs.indices.contains(index) ? paragraphs[index].style : nil
    }

    private static func editorAlignment(
        from alignment: NSTextAlignment
    ) -> OOXMLEditorParagraphStyle.Alignment {
        switch alignment {
        case .center: return .center
        case .right: return .right
        case .justified: return .both
        default: return .left
        }
    }

    private static func removingSyntheticSectionBreaks(
        from attributedString: NSAttributedString
    ) -> NSAttributedString {
        let mutable = NSMutableAttributedString(attributedString: attributedString)
        guard mutable.length > 0 else { return mutable }
        var ranges: [NSRange] = []
        mutable.enumerateAttribute(
            .ooxmlSyntheticSectionBreak,
            in: NSRange(location: 0, length: mutable.length)
        ) { value, range, _ in
            if value as? Bool == true { ranges.append(range) }
        }
        for range in ranges.reversed() { mutable.deleteCharacters(in: range) }
        return mutable
    }
}
#endif
