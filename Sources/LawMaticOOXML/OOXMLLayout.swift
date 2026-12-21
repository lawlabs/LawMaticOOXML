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

/// Authored decimal numbering, independent of whether the section has any
/// header/footer. Unsupported number formats are never rendered as decimals.
public enum OOXMLSectionPageNumbering: Equatable, Sendable {
    case continues
    case restarts(at: Int)
    case preservesCachedValue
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
    /// How this section begins relative to the preceding section.
    public let breakKind: BreakKind
    public let pageLayout: OOXMLPageLayout
    public let pageNumbering: OOXMLSectionPageNumbering

    public init(
        id: Int,
        startParagraphIndex: Int,
        endParagraphIndex: Int,
        breakKind: BreakKind,
        pageLayout: OOXMLPageLayout,
        pageNumbering: OOXMLSectionPageNumbering = .continues
    ) {
        self.id = id
        self.startParagraphIndex = startParagraphIndex
        self.endParagraphIndex = endParagraphIndex
        self.breakKind = breakKind
        self.pageLayout = pageLayout
        self.pageNumbering = pageNumbering
    }
}

public struct OOXMLDocumentLayout: Equatable, Sendable {
    public let sections: [OOXMLSectionLayout]
    private let verifiedSectionTopology: Bool

    public init(sections: [OOXMLSectionLayout], verifiedSectionTopology: Bool = true) {
        self.verifiedSectionTopology = verifiedSectionTopology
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

    public struct PageNumberOrigin: Equatable, Sendable {
        public let sectionIndex: Int
        public let start: Int
    }

    /// The supported page-owner rule is unambiguous: every later section
    /// starts on its own physical sheet. A shared continuous page or an
    /// automatically inserted parity sheet still keeps its original caches.
    public var supportsSequentialStoryPageNumbering: Bool {
        guard verifiedSectionTopology else { return false }
        if sections.count == 1 { return true }
        return sections.dropFirst().allSatisfy { $0.breakKind == .nextPage }
            && sections.allSatisfy { $0.pageLayout.resolvedColumns.count == 1 }
    }

    public func pageNumberOrigin(forSection index: Int) -> PageNumberOrigin? {
        guard supportsSequentialStoryPageNumbering, sections.indices.contains(index) else { return nil }
        for previous in stride(from: index, through: 0, by: -1) {
            switch sections[previous].pageNumbering {
            case let .restarts(start): return .init(sectionIndex: previous, start: start)
            case .preservesCachedValue: return nil
            case .continues: break
            }
        }
        return .init(sectionIndex: 0, start: 1)
    }

    public static let a4 = OOXMLDocumentLayout(sections: [])
    public var primaryPageLayout: OOXMLPageLayout { sections[0].pageLayout }
}

public extension NSAttributedString.Key {
    /// Authored decimal stop locations (signed twips). The app may resolve
    /// the appropriate terminator only as it lays out a literal Tab.
    static let ooxmlDecimalTabStops = NSAttributedString.Key("com.lawmatic.ooxml.decimal-tab-stops")
    /// Authored dotted stop locations for ordinary main-story paragraphs.
    static let ooxmlDottedTabStops = NSAttributedString.Key("com.lawmatic.ooxml.dotted-tab-stops")
    /// Background font measurement can resolve the Tab run's actual face
    /// on the same limited main-story surface as custom leader drawing.
    static let ooxmlCustomTabBody = NSAttributedString.Key("com.lawmatic.ooxml.custom-tab-body")
    /// Resolved authored positions only, for the ruler. Never used to save
    /// paragraph properties or to materialize automatic tab stops.
    static let ooxmlRulerTabs = NSAttributedString.Key("com.lawmatic.ooxml.ruler-tabs")
    /// Package-only provenance for structural paragraph edits. It is not
    /// part of the text or of the resolved paragraph style.
    static let ooxmlTabParagraphOrigin = NSAttributedString.Key("com.lawmatic.ooxml.tab-paragraph-origin")
    static let ooxmlKeepNext = NSAttributedString.Key("com.lawmatic.ooxml.keep-next")
    static let ooxmlKeepLines = NSAttributedString.Key("com.lawmatic.ooxml.keep-lines")
    static let ooxmlPageBreakBefore = NSAttributedString.Key("com.lawmatic.ooxml.page-break-before")
    static let ooxmlWidowControl = NSAttributedString.Key("com.lawmatic.ooxml.widow-control")
    static let ooxmlSectionIndex = NSAttributedString.Key("com.lawmatic.ooxml.section-index")
    static let ooxmlSyntheticSectionBreak = NSAttributedString.Key("com.lawmatic.ooxml.synthetic-section-break")
    /// The actual Word section's paragraph terminator and display seam.
    /// Unlike pageBreakBefore this boundary must not be merged by Delete.
    static let ooxmlSectionBoundary = NSAttributedString.Key("com.lawmatic.ooxml.section-boundary")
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
        let document = try XMLDocument(data: data, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
        let root = document.rootElement()
        let body = root?.children?.compactMap { $0 as? XMLElement }.first { $0.localName == "body" && $0.uri == root?.uri }
        var wellFormed = document.dtd == nil && root?.localName == "document" && body != nil
        var recognizedSections = 0
        let paragraphs = try document.nodes(
            forXPath: "//*[local-name()='body']//*[local-name()='p']"
        ).compactMap { $0 as? XMLElement }

        var sections: [OOXMLSectionLayout] = []
        var startParagraph = 0
        var inheritedLayout = OOXMLPageLayout.a4
        for (paragraphIndex, paragraph) in paragraphs.enumerated() {
            guard let section = paragraph.lmChild("pPr")?.lmChild("sectPr") else { continue }
            recognizedSections += 1
            if paragraph.parent !== body || section.uri != root?.uri
                || !Self.hasKnownStoryBreakKind(section) { wellFormed = false }
            let layout = Self.readPageLayout(section, inherited: inheritedLayout)
            sections.append(
                OOXMLSectionLayout(
                    id: sections.count,
                    startParagraphIndex: startParagraph,
                    endParagraphIndex: paragraphIndex,
                    breakKind: Self.breakKind(section),
                    pageLayout: layout,
                    pageNumbering: Self.readStoryPageNumbering(section)
                )
            )
            inheritedLayout = layout
            startParagraph = paragraphIndex + 1
        }

        let finalSection = try document.nodes(
            forXPath: "/*[local-name()='document']/*[local-name()='body']/*[local-name()='sectPr']"
        ).last as? XMLElement
        if let finalSection {
            recognizedSections += 1
            let last = (body?.children ?? []).compactMap { $0 as? XMLElement }.last
            if finalSection !== last || finalSection.uri != root?.uri || !Self.hasKnownStoryBreakKind(finalSection) ||
                (!sections.isEmpty && startParagraph >= paragraphs.count) { wellFormed = false }
            let layout = Self.readPageLayout(finalSection, inherited: inheritedLayout)
            sections.append(
                OOXMLSectionLayout(
                    id: sections.count,
                    startParagraphIndex: startParagraph,
                    endParagraphIndex: max(startParagraph, paragraphs.count - 1),
                    breakKind: Self.breakKind(finalSection),
                    pageLayout: layout,
                    pageNumbering: Self.readStoryPageNumbering(finalSection)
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
        let allSectionNodes = try document.nodes(forXPath: "//*[local-name()='sectPr']").count
        let laterRestart = sections.dropFirst().contains {
            if case .restarts = $0.pageNumbering { return true }
            return false
        }
        // Native Word can insert an implicit blank parity sheet even at
        // nextPage when a later restart and different even/odd stories occur
        // together. Do not recalculate with the wrong physical assignment.
        let requiresUnverifiedParity = laterRestart &&
            (try? headerFooterEvenAndOddEnabled(requireUnambiguous: true)) != false
        let validated = wellFormed && recognizedSections == allSectionNodes
            && (sections.count <= 1 || finalSection != nil) && !requiresUnverifiedParity
        return OOXMLDocumentLayout(sections: sections, verifiedSectionTopology: validated)
    }

    private static func hasKnownStoryBreakKind(_ section: XMLElement) -> Bool {
        let types = (section.children ?? []).compactMap { $0 as? XMLElement }.filter { $0.localName == "type" }
        guard !types.isEmpty else { return true }
        guard types.count == 1, let type = types.first, type.uri == section.uri,
              let value = headerFooterWordAttribute(type, "val") else { return false }
        return OOXMLSectionLayout.BreakKind(rawValue: value) != nil
    }

    private static func readStoryPageNumbering(_ section: XMLElement) -> OOXMLSectionPageNumbering {
        let declarations = (section.children ?? []).compactMap { $0 as? XMLElement }
            .filter { $0.localName == "pgNumType" }
        guard !declarations.isEmpty else { return .continues }
        guard declarations.count == 1, let declaration = declarations.first,
              declaration.uri == section.uri,
              (declaration.children ?? []).allSatisfy({
                  $0.kind == .text && ($0.stringValue ?? "").allSatisfy(\.isWhitespace)
              }),
              (declaration.attributes ?? []).allSatisfy({
                  $0.uri == section.uri && ["fmt", "start"].contains($0.localName ?? "")
              }),
              (headerFooterWordAttribute(declaration, "fmt") ?? "decimal") == "decimal"
        else { return .preservesCachedValue }
        guard let raw = headerFooterWordAttribute(declaration, "start") else { return .continues }
        guard let value = UInt32(raw) else { return .preservesCachedValue }
        return .restarts(at: Int(value))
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

/// Exact authored custom tab values. Automatic grid stops are not authored
/// positions. A clear is retained in the direct map, but is never a stop.
public struct OOXMLCustomTabStop: Equatable, Sendable {
    public let alignment: String
    public let leader: String?
    public var isClear: Bool { alignment == "clear" }
}

public struct OOXMLParagraphTabSources: Equatable, Sendable {
    public let inherited: [Int32: OOXMLCustomTabStop]
    public let direct: [Int32: OOXMLCustomTabStop]

    public var effective: [Int32: OOXMLCustomTabStop] {
        inherited.merging(direct) { _, moreSpecific in moreSpecific }.filter { !$0.value.isClear }
    }
}

public extension OOXMLPackage {
    /// Uses the same style cascade as document projection. Indices address
    /// the package's main-story paragraph order, including nested paragraphs.
    func paragraphTabSources(at indices: ClosedRange<Int>) throws -> [OOXMLParagraphTabSources] {
        try OOXMLParagraphFormatting.tabSources(parts: parts, at: indices)
    }
}

enum OOXMLParagraphFormatting {
    private struct Values {
        var alignment: String?
        var leftPoints: Double?
        var rightPoints: Double?
        var firstLinePoints: Double?
        var spacingBeforePoints: Double?
        var spacingAfterPoints: Double?
        var lineValue: Double?
        var lineRule: String?
        // The key is the authored, signed integer twip position. Keep a
        // removal in this map: a resolved style is still an overlay on
        // document defaults, not a fully projected paragraph.
        var tabs: [Int32: OOXMLCustomTabStop]?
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
            if let changes = other.tabs {
                tabs = (tabs ?? [:]).merging(changes) { _, moreSpecific in moreSpecific }
            }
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
        let implicitStyle = styleModel.defaultParagraphStyleID.map {
            resolvedStyle($0, styles: styleModel.styles, visited: [])
        }
        let defaultTabInterval = try readDefaultTabInterval(parts["word/settings.xml"])
        let ranges = paragraphRanges(in: attributedString.string)
        guard ranges.count == paragraphElements.count else { return }
        let hasTabProvenance = styleModel.defaults.tabs != nil
            || styleModel.styles.values.contains { $0.paragraphValues.tabs != nil }
            || paragraphElements.contains { $0.lmChild("pPr")?.lmChild("tabs") != nil }

        for index in paragraphElements.indices {
            let paragraph = paragraphElements[index]
            let directProperties = paragraph.lmChild("pPr")
            let styleID = directProperties?.lmChild("pStyle")?.lmAttribute("val")

            var values = styleModel.defaults
            if let styleID {
                values.overlay(resolvedStyle(styleID, styles: styleModel.styles, visited: []))
            } else if let implicitStyle {
                // Resolve spacing and supported pagination rules for an
                // implicitly selected paragraph style. Other layout
                // properties keep their previous projection. Direct pPr is
                // applied afterwards, including explicit zero values.
                values.overlay(Values(
                    spacingBeforePoints: implicitStyle.spacingBeforePoints,
                    spacingAfterPoints: implicitStyle.spacingAfterPoints,
                    lineValue: implicitStyle.lineValue,
                    lineRule: implicitStyle.lineRule,
                    tabs: implicitStyle.tabs,
                    keepNext: implicitStyle.keepNext,
                    keepLines: implicitStyle.keepLines,
                    pageBreakBefore: implicitStyle.pageBreakBefore,
                    widowControl: implicitStyle.widowControl
                ))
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
            if hasTabProvenance {
                attributedString.addAttribute(.ooxmlTabParagraphOrigin, value: index, range: range)
            }
            // Only project conventional main-story paragraphs; do not make a
            // literal/synthetic tab in table cells or other nested stories.
            if paragraph.parent?.lmLocalName == "body", style.textBlocks.isEmpty,
               let tabs = values.tabs {
                let effective = tabs.filter { !$0.value.isClear }
                if !effective.isEmpty {
                    attributedString.addAttribute(.ooxmlCustomTabBody, value: true, range: range)
                    let ruler = Dictionary(uniqueKeysWithValues: effective.map {
                        (Int($0.key), [$0.value.alignment, $0.value.leader ?? ""])
                    })
                    attributedString.addAttribute(.ooxmlRulerTabs, value: ruler, range: range)
                }
                let decimalPositions = tabs.keys.sorted().filter { position in
                    guard let tab = tabs[position] else { return false }
                    return tab.alignment == "decimal" && (tab.leader == nil || tab.leader == "none" || tab.leader == "dot")
                }
                if !decimalPositions.isEmpty {
                    attributedString.addAttribute(.ooxmlDecimalTabStops, value: decimalPositions.map(Int.init), range: range)
                }
                let dottedPositions = tabs.keys.sorted().filter { position in
                    guard let entry = tabs[position] else { return false }
                    return entry.leader == "dot" && ["left","center","right","decimal"].contains(entry.alignment)
                }
                if !dottedPositions.isEmpty {
                    attributedString.addAttribute(.ooxmlDottedTabStops, value: dottedPositions.map(Int.init), range: range)
                }
            }
        }
    }

    static func tabSources(parts: [String: Data], at indices: ClosedRange<Int>) throws -> [OOXMLParagraphTabSources] {
        guard let data = parts[OOXMLPackage.mainDocumentPath] else { return [] }
        let document = try XMLDocument(data: data, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
        let paragraphs = try document.nodes(forXPath: "//*[local-name()='body']//*[local-name()='p']")
            .compactMap { $0 as? XMLElement }
        guard paragraphs.indices.contains(indices.lowerBound), paragraphs.indices.contains(indices.upperBound) else { return [] }
        let model = try readStyles(parts["word/styles.xml"])
        return indices.map { index in
            let props = paragraphs[index].lmChild("pPr")
            let styleID = props?.lmChild("pStyle")?.lmAttribute("val") ?? model.defaultParagraphStyleID
            let styleTabs = styleID.flatMap { resolvedStyle($0, styles: model.styles, visited: []).tabs } ?? [:]
            let inherited = (model.defaults.tabs ?? [:]).merging(styleTabs) { _, moreSpecific in moreSpecific }
            return OOXMLParagraphTabSources(inherited: inherited, direct: readParagraphValues(props).tabs ?? [:])
        }
    }

    private static func readStyles(
        _ data: Data?
    ) throws -> (defaults: Values, styles: [String: StyleDefinition], defaultParagraphStyleID: String?) {
        guard let data else { return (Values(), [:], nil) }
        let document = try XMLDocument(data: data, options: [.nodePreserveAll])
        let defaultProperties = try document.nodes(
            forXPath: "//*[local-name()='docDefaults']/*[local-name()='pPrDefault']/*[local-name()='pPr']"
        ).first as? XMLElement
        let defaults = readParagraphValues(defaultProperties)

        var styles: [String: StyleDefinition] = [:]
        var defaultParagraphStyleID: String?
        for node in try document.nodes(forXPath: "//*[local-name()='style']") {
            guard let element = node as? XMLElement,
                  element.lmAttribute("type") == "paragraph",
                  let identifier = element.lmAttribute("styleId") else { continue }
            if element.parent?.lmLocalName == "styles",
               ["1", "true", "on"].contains(element.lmAttribute("default") ?? "") {
                defaultParagraphStyleID = identifier
            }
            styles[identifier] = StyleDefinition(
                basedOn: element.lmChild("basedOn")?.lmAttribute("val"),
                paragraphValues: readParagraphValues(element.lmChild("pPr"))
            )
        }
        return (defaults, styles, defaultParagraphStyleID)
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
            var changes: [Int32: OOXMLCustomTabStop] = [:]
            for case let tab as XMLElement in tabs.children ?? [] where tab.lmLocalName == "tab" {
                guard let raw = tab.lmAttribute("pos"),
                      let position = Int32(raw.trimmingCharacters(in: .whitespacesAndNewlines)) else { continue }
                let alignment = tab.lmAttribute("val") ?? "left"
                changes[position] = OOXMLCustomTabStop(alignment: alignment, leader: tab.lmAttribute("leader"))
            }
            result.tabs = changes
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
        if let tabs = values.tabs {
            // Clearing every custom stop is an explicit empty projection;
            // it does not turn off automatic tab stops from settings.xml.
            if defaultTabInterval == nil { style.defaultTabInterval = 36 }
            style.tabStops = tabs.keys.sorted().compactMap { position in
                guard let tab = tabs[position], !tab.isClear else { return nil }
                return NSTextTab(textAlignment: textAlignment(for: tab.alignment),
                                 location: Double(position) / 20, options: [:])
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

    /// Inserts protected form-feed controls at section boundaries and before
    /// paragraphs whose resolved formatting requires a new page. A section's
    /// w:type describes its start relative to the preceding section, even
    /// though w:sectPr sits at its own end. Synthetic controls are not saved.
    static func insertPageBreakControls(
        _ layout: OOXMLDocumentLayout,
        into value: NSMutableAttributedString
    ) -> [Int] {
        let ranges = paragraphRanges(in: value.string)
        let text = value.string as NSString
        var boundaries: [Int: (kind: OOXMLSectionLayout.BreakKind, sectionID: Int)] = [:]
        var actualSections = Set<Int>()
        for (outgoing, incoming) in zip(layout.sections, layout.sections.dropFirst()) {
            guard ranges.indices.contains(outgoing.endParagraphIndex) else { continue }
            let end = NSMaxRange(ranges[outgoing.endParagraphIndex])
            actualSections.insert(end)
            if end > 0, text.character(at: end - 1) == 10 {
                value.addAttribute(.ooxmlSectionBoundary, value: true, range: NSRange(location: end - 1, length: 1))
            }
            // Same-column continuous text already flows without a control.
            if incoming.breakKind == .continuous,
               outgoing.pageLayout.resolvedColumns == incoming.pageLayout.resolvedColumns {
                continue
            }
            boundaries[end] = (incoming.breakKind, incoming.id)
        }

        // Skip the document start: its first paragraph is already on a new
        // page. This reads resolved properties, including explicit false
        // overrides of pageBreakBefore inherited from a style.
        for range in ranges.dropFirst() {
            let location = range.location
            guard location < value.length,
                  value.attribute(.ooxmlPageBreakBefore, at: location, effectiveRange: nil) as? Bool == true
            else { continue }

            if let sectionBreak = boundaries[location] {
                // A coincident parity break already starts a page. Otherwise
                // the paragraph's page requirement takes precedence over a
                // same-page column transition without adding a second control.
                if sectionBreak.kind == .continuous || sectionBreak.kind == .nextColumn {
                    boundaries[location] = (.nextPage, sectionBreak.sectionID)
                }
                continue
            }

            // Reuse a real page break at the paragraph boundary. Its character
            // remains in the snapshot; only an editor-side type is attached so
            // a multi-column layout can finish the physical page as well.
            let explicitBreak: Int?
            if text.character(at: location) == 0x000C {
                explicitBreak = location
            } else if location >= 2,
                      text.character(at: location - 1) == 0x000A,
                      text.character(at: location - 2) == 0x000C {
                explicitBreak = location - 2
            } else {
                explicitBreak = nil
            }
            if let explicitBreak {
                value.addAttribute(
                    .ooxmlSectionBreakKind,
                    value: OOXMLSectionLayout.BreakKind.nextPage.rawValue,
                    range: NSRange(location: explicitBreak, length: 1)
                )
                continue
            }
            let sectionID = value.attribute(.ooxmlSectionIndex, at: location, effectiveRange: nil) as? Int ?? 0
            boundaries[location] = (.nextPage, sectionID)
        }

        let locations = boundaries.keys.sorted()
        for location in locations.reversed() {
            guard let boundary = boundaries[location] else { continue }
            var control = value.length > 0
                ? value.attributes(at: min(location, value.length - 1), effectiveRange: nil)
                : [:]
            control.removeValue(forKey: .attachment)
            control.removeValue(forKey: .ooxmlDrawingID)
            control.removeValue(forKey: .link)
            control.removeValue(forKey: .ooxmlPageBreakBefore)
            if actualSections.contains(location) { control[.ooxmlSectionBoundary] = true }
            else { control.removeValue(forKey: .ooxmlSectionBoundary) }
            control[.ooxmlSyntheticSectionBreak] = true
            control[.ooxmlSectionBreakKind] = boundary.kind.rawValue
            control[.ooxmlSectionIndex] = boundary.sectionID
            value.insert(NSAttributedString(string: "\u{000C}", attributes: control), at: location)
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
