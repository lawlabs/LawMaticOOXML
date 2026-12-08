#if os(macOS)
import AppKit
import Foundation

public struct OOXMLColumnLayout: Equatable, Sendable {
    public var widthPoints: Double
    public var spacingAfterPoints: Double

    public init(widthPoints: Double, spacingAfterPoints: Double = 0) {
        self.widthPoints = widthPoints
        self.spacingAfterPoints = spacingAfterPoints
    }
}

public struct OOXMLPageLayout: Equatable, Sendable {
    public enum Orientation: String, Sendable {
        case portrait
        case landscape
    }

    public var widthPoints: Double
    public var heightPoints: Double
    public var marginTopPoints: Double
    public var marginRightPoints: Double
    public var marginBottomPoints: Double
    public var marginLeftPoints: Double
    public var headerDistancePoints: Double
    public var footerDistancePoints: Double
    public var gutterPoints: Double
    public var orientation: Orientation
    public var columnCount: Int
    public var columnSpacingPoints: Double
    public var customColumns: [OOXMLColumnLayout]
    public var documentGridLinePitchPoints: Double?

    public init(
        widthPoints: Double = 595,
        heightPoints: Double = 842,
        marginTopPoints: Double = 56.7,
        marginRightPoints: Double = 56.7,
        marginBottomPoints: Double = 56.7,
        marginLeftPoints: Double = 56.7,
        headerDistancePoints: Double = 35.4,
        footerDistancePoints: Double = 35.4,
        gutterPoints: Double = 0,
        orientation: Orientation = .portrait,
        columnCount: Int = 1,
        columnSpacingPoints: Double = 35.4,
        customColumns: [OOXMLColumnLayout] = [],
        documentGridLinePitchPoints: Double? = nil
    ) {
        self.widthPoints = widthPoints
        self.heightPoints = heightPoints
        self.marginTopPoints = marginTopPoints
        self.marginRightPoints = marginRightPoints
        self.marginBottomPoints = marginBottomPoints
        self.marginLeftPoints = marginLeftPoints
        self.headerDistancePoints = headerDistancePoints
        self.footerDistancePoints = footerDistancePoints
        self.gutterPoints = gutterPoints
        self.orientation = orientation
        self.columnCount = columnCount
        self.columnSpacingPoints = columnSpacingPoints
        self.customColumns = customColumns
        self.documentGridLinePitchPoints = documentGridLinePitchPoints
    }

    public static let a4 = OOXMLPageLayout()

    public var contentWidthPoints: Double {
        max(1, widthPoints - marginLeftPoints - marginRightPoints - gutterPoints)
    }

    public var contentHeightPoints: Double {
        max(1, heightPoints - marginTopPoints - marginBottomPoints)
    }

    public var resolvedColumns: [OOXMLColumnLayout] {
        if !customColumns.isEmpty { return customColumns }
        let count = max(1, columnCount)
        let width = max(
            1,
            (contentWidthPoints - Double(count - 1) * columnSpacingPoints)
                / Double(count)
        )
        return (0..<count).map { index in
            OOXMLColumnLayout(
                widthPoints: width,
                spacingAfterPoints: index < count - 1 ? columnSpacingPoints : 0
            )
        }
    }
}

public struct OOXMLSectionLayout: Equatable, Sendable, Identifiable {
    public enum BreakKind: String, Sendable {
        case continuous
        case nextPage
        case evenPage
        case oddPage
        case nextColumn
    }

    public let id: Int
    public let startParagraphIndex: Int
    public let endParagraphIndex: Int
    public let breakKind: BreakKind
    public let pageLayout: OOXMLPageLayout

    public init(
        id: Int,
        startParagraphIndex: Int,
        endParagraphIndex: Int,
        breakKind: BreakKind,
        pageLayout: OOXMLPageLayout
    ) {
        self.id = id
        self.startParagraphIndex = startParagraphIndex
        self.endParagraphIndex = endParagraphIndex
        self.breakKind = breakKind
        self.pageLayout = pageLayout
    }
}

public struct OOXMLDocumentLayout: Equatable, Sendable {
    public let sections: [OOXMLSectionLayout]

    public init(sections: [OOXMLSectionLayout]) {
        self.sections = sections.isEmpty
            ? [OOXMLSectionLayout(
                id: 0,
                startParagraphIndex: 0,
                endParagraphIndex: .max,
                breakKind: .continuous,
                pageLayout: .a4
            )]
            : sections
    }

    public static let a4 = OOXMLDocumentLayout(sections: [])
    public var primaryPageLayout: OOXMLPageLayout { sections[0].pageLayout }
}

public extension NSAttributedString.Key {
    static let ooxmlKeepNext = NSAttributedString.Key("com.lawmatic.ooxml.keep-next")
    static let ooxmlKeepLines = NSAttributedString.Key("com.lawmatic.ooxml.keep-lines")
    static let ooxmlPageBreakBefore = NSAttributedString.Key("com.lawmatic.ooxml.page-break-before")
    static let ooxmlWidowControl = NSAttributedString.Key("com.lawmatic.ooxml.widow-control")
    static let ooxmlSectionIndex = NSAttributedString.Key("com.lawmatic.ooxml.section-index")
    static let ooxmlSyntheticSectionBreak = NSAttributedString.Key("com.lawmatic.ooxml.synthetic-section-break")
    static let ooxmlSectionBreakKind = NSAttributedString.Key("com.lawmatic.ooxml.section-break-kind")
    static let ooxmlParityFiller = NSAttributedString.Key("com.lawmatic.ooxml.parity-filler")
}

extension OOXMLPackage {
    public func pageLayout() throws -> OOXMLPageLayout {
        try documentLayout().primaryPageLayout
    }

    public func documentLayout() throws -> OOXMLDocumentLayout {
        guard let data = parts[Self.mainDocumentPath] else {
            throw OOXMLPackageError.missingMainDocument
        }
        let document = try XMLDocument(data: data, options: [.nodePreserveAll])
        let paragraphs = try document.nodes(
            forXPath: "//*[local-name()='body']//*[local-name()='p']"
        ).compactMap { $0 as? XMLElement }

        var sections: [OOXMLSectionLayout] = []
        var startParagraph = 0
        var inheritedLayout = OOXMLPageLayout.a4
        for (paragraphIndex, paragraph) in paragraphs.enumerated() {
            guard let section = paragraph.lmChild("pPr")?.lmChild("sectPr") else { continue }
            let layout = Self.readPageLayout(section, inherited: inheritedLayout)
            sections.append(
                OOXMLSectionLayout(
                    id: sections.count,
                    startParagraphIndex: startParagraph,
                    endParagraphIndex: paragraphIndex,
                    breakKind: Self.breakKind(section),
                    pageLayout: layout
                )
            )
            inheritedLayout = layout
            startParagraph = paragraphIndex + 1
        }

        let finalSection = try document.nodes(
            forXPath: "/*[local-name()='document']/*[local-name()='body']/*[local-name()='sectPr']"
        ).last as? XMLElement
        if let finalSection {
            let layout = Self.readPageLayout(finalSection, inherited: inheritedLayout)
            sections.append(
                OOXMLSectionLayout(
                    id: sections.count,
                    startParagraphIndex: startParagraph,
                    endParagraphIndex: max(startParagraph, paragraphs.count - 1),
                    breakKind: Self.breakKind(finalSection),
                    pageLayout: layout
                )
            )
        } else if sections.isEmpty {
            sections.append(
                OOXMLSectionLayout(
                    id: 0,
                    startParagraphIndex: 0,
                    endParagraphIndex: max(0, paragraphs.count - 1),
                    breakKind: .continuous,
                    pageLayout: .a4
                )
            )
        }
        return OOXMLDocumentLayout(sections: sections)
    }

    private static func readPageLayout(
        _ section: XMLElement,
        inherited: OOXMLPageLayout
    ) -> OOXMLPageLayout {
        let pageSize = section.lmChild("pgSz")
        let margins = section.lmChild("pgMar")
        let columns = section.lmChild("cols")
        let grid = section.lmChild("docGrid")
        let customColumns: [OOXMLColumnLayout] = if columns?.lmAttribute("equalWidth") == "0" {
            (columns?.children ?? []).compactMap { node in
                guard let column = node as? XMLElement,
                      column.lmLocalName == "col",
                      let width = column.lmTwipsOptional("w") else { return nil }
                return OOXMLColumnLayout(
                    widthPoints: width,
                    spacingAfterPoints: column.lmTwipsOptional("space") ?? 0
                )
            }
        } else {
            []
        }

        return OOXMLPageLayout(
            widthPoints: pageSize?.lmTwipsOptional("w") ?? inherited.widthPoints,
            heightPoints: pageSize?.lmTwipsOptional("h") ?? inherited.heightPoints,
            marginTopPoints: margins?.lmTwipsOptional("top") ?? inherited.marginTopPoints,
            marginRightPoints: margins?.lmTwipsOptional("right") ?? inherited.marginRightPoints,
            marginBottomPoints: margins?.lmTwipsOptional("bottom") ?? inherited.marginBottomPoints,
            marginLeftPoints: margins?.lmTwipsOptional("left") ?? inherited.marginLeftPoints,
            headerDistancePoints: margins?.lmTwipsOptional("header") ?? inherited.headerDistancePoints,
            footerDistancePoints: margins?.lmTwipsOptional("footer") ?? inherited.footerDistancePoints,
            gutterPoints: margins?.lmTwipsOptional("gutter") ?? inherited.gutterPoints,
            orientation: pageSize.map {
                $0.lmAttribute("orient") == "landscape" ? .landscape : .portrait
            } ?? inherited.orientation,
            columnCount: max(
                1,
                Int(columns?.lmAttribute("num") ?? "") ?? inherited.columnCount
            ),
            columnSpacingPoints: columns?.lmTwipsOptional("space") ?? inherited.columnSpacingPoints,
            customColumns: customColumns.isEmpty && columns == nil
                ? inherited.customColumns
                : customColumns,
            documentGridLinePitchPoints: grid?.lmAttribute("linePitch").flatMap(Double.init).map { $0 / 20 }
                ?? inherited.documentGridLinePitchPoints
        )
    }

    private static func breakKind(_ section: XMLElement) -> OOXMLSectionLayout.BreakKind {
        switch section.lmChild("type")?.lmAttribute("val") {
        case "continuous": return .continuous
        case "evenPage": return .evenPage
        case "oddPage": return .oddPage
        case "nextColumn": return .nextColumn
        default: return .nextPage
        }
    }
}

enum OOXMLParagraphFormatting {
    private struct TabStop {
        let alignment: String
        let positionPoints: Double
    }

    private struct Values {
        var alignment: String?
        var leftPoints: Double?
        var rightPoints: Double?
        var firstLinePoints: Double?
        var spacingBeforePoints: Double?
        var spacingAfterPoints: Double?
        var lineValue: Double?
        var lineRule: String?
        var tabStops: [TabStop]?
        var keepNext: Bool?
        var keepLines: Bool?
        var pageBreakBefore: Bool?
        var widowControl: Bool?

        mutating func overlay(_ other: Values) {
            if let value = other.alignment { alignment = value }
            if let value = other.leftPoints { leftPoints = value }
            if let value = other.rightPoints { rightPoints = value }
            if let value = other.firstLinePoints { firstLinePoints = value }
            if let value = other.spacingBeforePoints { spacingBeforePoints = value }
            if let value = other.spacingAfterPoints { spacingAfterPoints = value }
            if let value = other.lineValue { lineValue = value }
            if let value = other.lineRule { lineRule = value }
            if let value = other.tabStops { tabStops = value }
            if let value = other.keepNext { keepNext = value }
            if let value = other.keepLines { keepLines = value }
            if let value = other.pageBreakBefore { pageBreakBefore = value }
            if let value = other.widowControl { widowControl = value }
        }
    }

    private struct StyleDefinition {
        let basedOn: String?
        let paragraphValues: Values
    }

    static func apply(
        parts: [String: Data],
        to attributedString: NSMutableAttributedString,
        expectedParagraphs: [String]
    ) throws {
        guard let documentData = parts[OOXMLPackage.mainDocumentPath] else { return }
        let document = try XMLDocument(data: documentData, options: [.nodePreserveAll])
        let paragraphElements = try document.nodes(
            forXPath: "//*[local-name()='body']//*[local-name()='p']"
        ).compactMap { $0 as? XMLElement }
        guard paragraphElements.count == expectedParagraphs.count else { return }

        let styleModel = try readStyles(parts["word/styles.xml"])
        let defaultTabInterval = try readDefaultTabInterval(parts["word/settings.xml"])
        let ranges = paragraphRanges(in: attributedString.string)
        guard ranges.count == paragraphElements.count else { return }

        for index in paragraphElements.indices {
            let paragraph = paragraphElements[index]
            let directProperties = paragraph.lmChild("pPr")
            let styleID = directProperties?.lmChild("pStyle")?.lmAttribute("val")

            var values = styleModel.defaults
            if let styleID {
                values.overlay(resolvedStyle(styleID, styles: styleModel.styles, visited: []))
            }
            values.overlay(readParagraphValues(directProperties))

            let range = ranges[index]
            guard range.length > 0 else { continue }
            let existing = attributedString.attribute(
                .paragraphStyle,
                at: range.location,
                effectiveRange: nil
            ) as? NSParagraphStyle
            let style = (existing?.mutableCopy() as? NSMutableParagraphStyle)
                ?? NSMutableParagraphStyle()
            apply(values, defaultTabInterval: defaultTabInterval, to: style)
            attributedString.addAttribute(.paragraphStyle, value: style, range: range)
            addStructuralAttributes(values, to: attributedString, range: range)
        }
    }

    private static func readStyles(
        _ data: Data?
    ) throws -> (defaults: Values, styles: [String: StyleDefinition]) {
        guard let data else { return (Values(), [:]) }
        let document = try XMLDocument(data: data, options: [.nodePreserveAll])
        let defaultProperties = try document.nodes(
            forXPath: "//*[local-name()='docDefaults']/*[local-name()='pPrDefault']/*[local-name()='pPr']"
        ).first as? XMLElement
        let defaults = readParagraphValues(defaultProperties)

        var styles: [String: StyleDefinition] = [:]
        for node in try document.nodes(forXPath: "//*[local-name()='style']") {
            guard let element = node as? XMLElement,
                  element.lmAttribute("type") == "paragraph",
                  let identifier = element.lmAttribute("styleId") else { continue }
            styles[identifier] = StyleDefinition(
                basedOn: element.lmChild("basedOn")?.lmAttribute("val"),
                paragraphValues: readParagraphValues(element.lmChild("pPr"))
            )
        }
        return (defaults, styles)
    }

    private static func resolvedStyle(
        _ identifier: String,
        styles: [String: StyleDefinition],
        visited: Set<String>
    ) -> Values {
        guard !visited.contains(identifier), let style = styles[identifier] else {
            return Values()
        }
        var nextVisited = visited
        nextVisited.insert(identifier)
        var result = style.basedOn.map {
            resolvedStyle($0, styles: styles, visited: nextVisited)
        } ?? Values()
        result.overlay(style.paragraphValues)
        return result
    }

    private static func readParagraphValues(_ properties: XMLElement?) -> Values {
        guard let properties else { return Values() }
        var result = Values()
        result.alignment = properties.lmChild("jc")?.lmAttribute("val")

        if let indentation = properties.lmChild("ind") {
            result.leftPoints = indentation.lmTwipsOptional("left")
                ?? indentation.lmTwipsOptional("start")
            result.rightPoints = indentation.lmTwipsOptional("right")
                ?? indentation.lmTwipsOptional("end")
            if let firstLine = indentation.lmTwipsOptional("firstLine") {
                result.firstLinePoints = firstLine
            } else if let hanging = indentation.lmTwipsOptional("hanging") {
                result.firstLinePoints = -hanging
            }
        }

        if let spacing = properties.lmChild("spacing") {
            result.spacingBeforePoints = spacing.lmTwipsOptional("before")
            result.spacingAfterPoints = spacing.lmTwipsOptional("after")
            result.lineValue = spacing.lmAttribute("line").flatMap(Double.init)
            result.lineRule = spacing.lmAttribute("lineRule")
        }

        if let tabs = properties.lmChild("tabs") {
            result.tabStops = (tabs.children ?? []).compactMap { node in
                guard let tab = node as? XMLElement,
                      tab.lmLocalName == "tab",
                      tab.lmAttribute("val") != "clear",
                      let position = tab.lmTwipsOptional("pos") else { return nil }
                return TabStop(
                    alignment: tab.lmAttribute("val") ?? "left",
                    positionPoints: position
                )
            }
        }

        result.keepNext = toggleValue(properties.lmChild("keepNext"))
        result.keepLines = toggleValue(properties.lmChild("keepLines"))
        result.pageBreakBefore = toggleValue(properties.lmChild("pageBreakBefore"))
        result.widowControl = toggleValue(properties.lmChild("widowControl"))
        return result
    }

    private static func toggleValue(_ element: XMLElement?) -> Bool? {
        guard let element else { return nil }
        switch element.lmAttribute("val") {
        case "0", "false", "off": return false
        default: return true
        }
    }

    private static func apply(
        _ values: Values,
        defaultTabInterval: Double?,
        to style: NSMutableParagraphStyle
    ) {
        if let alignment = values.alignment {
            switch alignment {
            case "center": style.alignment = .center
            case "right", "end": style.alignment = .right
            case "both", "distribute": style.alignment = .justified
            default: style.alignment = .left
            }
        }
        if let left = values.leftPoints { style.headIndent = left }
        if let right = values.rightPoints { style.tailIndent = -right }
        if let firstLine = values.firstLinePoints {
            style.firstLineHeadIndent = style.headIndent + firstLine
        }
        if let before = values.spacingBeforePoints { style.paragraphSpacingBefore = before }
        if let after = values.spacingAfterPoints { style.paragraphSpacing = after }

        if let line = values.lineValue {
            switch values.lineRule ?? "auto" {
            case "exact":
                style.minimumLineHeight = line / 20
                style.maximumLineHeight = line / 20
                style.lineHeightMultiple = 0
            case "atLeast":
                style.minimumLineHeight = line / 20
                style.maximumLineHeight = 0
                style.lineHeightMultiple = 0
            default:
                style.minimumLineHeight = 0
                style.maximumLineHeight = 0
                style.lineHeightMultiple = line / 240
            }
        }

        if let interval = defaultTabInterval { style.defaultTabInterval = interval }
        if let tabs = values.tabStops {
            style.tabStops = tabs.map {
                NSTextTab(
                    textAlignment: textAlignment(for: $0.alignment),
                    location: $0.positionPoints,
                    options: [:]
                )
            }
        }
    }

    private static func textAlignment(for value: String) -> NSTextAlignment {
        switch value {
        case "center": return .center
        case "right", "decimal", "end", "num": return .right
        default: return .left
        }
    }

    private static func addStructuralAttributes(
        _ values: Values,
        to value: NSMutableAttributedString,
        range: NSRange
    ) {
        let attributes: [(NSAttributedString.Key, Bool?)] = [
            (.ooxmlKeepNext, values.keepNext),
            (.ooxmlKeepLines, values.keepLines),
            (.ooxmlPageBreakBefore, values.pageBreakBefore),
            (.ooxmlWidowControl, values.widowControl)
        ]
        for (key, enabled) in attributes {
            if let enabled { value.addAttribute(key, value: enabled, range: range) }
        }
    }

    private static func readDefaultTabInterval(_ data: Data?) throws -> Double? {
        guard let data else { return nil }
        let document = try XMLDocument(data: data, options: [.nodePreserveAll])
        let value = (try document.nodes(
            forXPath: "//*[local-name()='defaultTabStop']"
        ).first as? XMLElement)?.lmAttribute("val")
        return value.flatMap(Double.init).map { $0 / 20 }
    }

    private static func paragraphRanges(in text: String) -> [NSRange] {
        let value = text as NSString
        var result: [NSRange] = []
        var location = 0
        while location < value.length {
            let range = value.paragraphRange(for: NSRange(location: location, length: 0))
            result.append(range)
            let next = NSMaxRange(range)
            if next <= location { break }
            location = next
        }
        if value.length == 0 { return [NSRange(location: 0, length: 0)] }
        return result
    }
}

enum OOXMLSectionProjection {
    static func applySectionAttributes(
        _ layout: OOXMLDocumentLayout,
        to value: NSMutableAttributedString
    ) {
        let ranges = paragraphRanges(in: value.string)
        for section in layout.sections {
            guard !ranges.isEmpty else { continue }
            let lower = max(0, min(section.startParagraphIndex, ranges.count - 1))
            let upper = max(lower, min(section.endParagraphIndex, ranges.count - 1))
            for paragraphIndex in lower...upper {
                value.addAttribute(
                    .ooxmlSectionIndex,
                    value: section.id,
                    range: ranges[paragraphIndex]
                )
            }
        }
    }

    /// Inserts protected form-feed controls at page-section boundaries. TextKit
    /// natively flows the following glyph into the next text container. Editor
    /// snapshots remove these synthetic controls before OOXML comparison/save.
    static func insertPageBreakControls(
        _ layout: OOXMLDocumentLayout,
        into value: NSMutableAttributedString
    ) -> [Int] {
        let ranges = paragraphRanges(in: value.string)
        let sections = layout.sections.dropLast().filter { section in
            switch section.breakKind {
            case .nextColumn:
                return true
            case .continuous:
                guard layout.sections.indices.contains(section.id + 1) else { return false }
                return section.pageLayout.resolvedColumns
                    != layout.sections[section.id + 1].pageLayout.resolvedColumns
            default:
                return true
            }
        }
        let locatedSections = sections.compactMap { section -> (OOXMLSectionLayout, Int)? in
            guard ranges.indices.contains(section.endParagraphIndex) else { return nil }
            return (section, NSMaxRange(ranges[section.endParagraphIndex]))
        }.sorted { $0.1 < $1.1 }
        let locations = locatedSections.map(\.1)

        for (section, location) in locatedSections.reversed() {
            var attributes: [NSAttributedString.Key: Any] = [
                .ooxmlSyntheticSectionBreak: true,
                .ooxmlSectionBreakKind: section.breakKind.rawValue,
                .ooxmlSectionIndex: min(section.id + 1, layout.sections.count - 1)
            ]
            if value.length > 0 {
                let probe = min(location, value.length - 1)
                attributes.merge(value.attributes(at: probe, effectiveRange: nil)) {
                    current, _ in current
                }
                attributes[.ooxmlSyntheticSectionBreak] = true
                attributes[.ooxmlSectionBreakKind] = section.breakKind.rawValue
                attributes[.ooxmlSectionIndex] = min(section.id + 1, layout.sections.count - 1)
            }
            value.insert(NSAttributedString(string: "\u{000C}", attributes: attributes), at: location)
        }
        return locations
    }

    private static func paragraphRanges(in text: String) -> [NSRange] {
        let source = text as NSString
        guard source.length > 0 else { return [NSRange(location: 0, length: 0)] }
        var result: [NSRange] = []
        var location = 0
        while location < source.length {
            let range = source.paragraphRange(for: NSRange(location: location, length: 0))
            result.append(range)
            let next = NSMaxRange(range)
            if next <= location { break }
            location = next
        }
        return result
    }
}

private extension Optional where Wrapped == XMLElement {
    func lmTwips(_ name: String, default defaultValue: Double) -> Double {
        self?.lmTwipsOptional(name) ?? defaultValue / 20
    }
}

private extension XMLNode {
    var lmLocalName: String? {
        localName ?? name?.split(separator: ":").last.map(String.init)
    }
}

private extension XMLElement {
    func lmChild(_ localName: String) -> XMLElement? {
        children?.compactMap { $0 as? XMLElement }.first { $0.lmLocalName == localName }
    }

    func lmAttribute(_ localName: String) -> String? {
        attributes?.first { $0.lmLocalName == localName }?.stringValue
    }

    func lmTwipsOptional(_ name: String) -> Double? {
        lmAttribute(name).flatMap(Double.init).map { $0 / 20 }
    }
}
#endif
