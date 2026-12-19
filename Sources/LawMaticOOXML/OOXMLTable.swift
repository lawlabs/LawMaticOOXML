#if os(macOS)
import AppKit
import Foundation

public extension NSAttributedString.Key {
    static let ooxmlTableID = NSAttributedString.Key("com.lawmatic.ooxml.table-id")
    static let ooxmlTableCellID = NSAttributedString.Key("com.lawmatic.ooxml.table-cell-id")
}

public struct OOXMLTableBorder: Equatable, Sendable {
    public let style: String
    public let widthPoints: Double
    public let colorRGB: String?

    public init(style: String = "single", widthPoints: Double = 0.5, colorRGB: String? = nil) {
        self.style = style
        self.widthPoints = widthPoints
        self.colorRGB = colorRGB
    }
}

public enum OOXMLTableLayoutMode: String, Equatable, Sendable {
    case automatic
    case fixed
}

public enum OOXMLTableAlignment: String, Equatable, Sendable {
    case left
    case center
    case right
}

public enum OOXMLTableRowHeightRule: String, Equatable, Sendable {
    case automatic
    case atLeast
    case exact
}

public enum OOXMLTableCellVerticalAlignment: String, Equatable, Sendable {
    case top
    case center
    case bottom
}

public struct OOXMLTableRow: Equatable, Sendable, Identifiable {
    public let id: String
    public let index: Int
    public let heightPoints: Double?
    public let heightRule: OOXMLTableRowHeightRule
    /// Direct row property only. If the row is taller than a page, layout
    /// must still offer a way for its content to flow across pages.
    public let preventsPageBreak: Bool
    /// Direct row property only; use the table's leading-header count for repetition.
    public let repeatsAsHeader: Bool

    public init(
        id: String,
        index: Int,
        heightPoints: Double?,
        heightRule: OOXMLTableRowHeightRule,
        preventsPageBreak: Bool,
        repeatsAsHeader: Bool
    ) {
        self.id = id
        self.index = index
        self.heightPoints = heightPoints
        self.heightRule = heightRule
        self.preventsPageBreak = preventsPageBreak
        self.repeatsAsHeader = repeatsAsHeader
    }
}

public struct OOXMLTableCellSegment: Equatable, Sendable {
    public let row: Int
    public let paragraphIndices: [Int]
    public let widthPoints: Double
    public let fillRGB: String?
    public let marginsPoints: [Double]
    public let borders: [OOXMLTableBorder?]

    public init(
        row: Int,
        paragraphIndices: [Int],
        widthPoints: Double,
        fillRGB: String?,
        marginsPoints: [Double],
        borders: [OOXMLTableBorder?]
    ) {
        self.row = row
        self.paragraphIndices = paragraphIndices
        self.widthPoints = widthPoints
        self.fillRGB = fillRGB
        self.marginsPoints = marginsPoints
        self.borders = borders
    }
}

public struct OOXMLTableCell: Equatable, Sendable, Identifiable {
    public let id: String
    public let row: Int
    public let column: Int
    public let rowSpan: Int
    public let columnSpan: Int
    public let paragraphIndices: [Int]
    public let widthPoints: Double
    public let fillRGB: String?
    public let marginsPoints: [Double]
    public let borders: [OOXMLTableBorder?]
    public let verticalAlignment: OOXMLTableCellVerticalAlignment
    public let segments: [OOXMLTableCellSegment]

    public init(
        id: String,
        row: Int,
        column: Int,
        rowSpan: Int,
        columnSpan: Int,
        paragraphIndices: [Int],
        widthPoints: Double,
        fillRGB: String?,
        marginsPoints: [Double],
        borders: [OOXMLTableBorder?],
        verticalAlignment: OOXMLTableCellVerticalAlignment = .top,
        segments: [OOXMLTableCellSegment]? = nil
    ) {
        self.id = id
        self.row = row
        self.column = column
        self.rowSpan = rowSpan
        self.columnSpan = columnSpan
        self.paragraphIndices = paragraphIndices
        self.widthPoints = widthPoints
        self.fillRGB = fillRGB
        self.marginsPoints = marginsPoints
        self.borders = borders
        self.verticalAlignment = verticalAlignment
        self.segments = segments ?? [OOXMLTableCellSegment(
            row: row,
            paragraphIndices: paragraphIndices,
            widthPoints: widthPoints,
            fillRGB: fillRGB,
            marginsPoints: marginsPoints,
            borders: borders
        )]
    }
}

public struct OOXMLTableDescriptor: Equatable, Sendable, Identifiable {
    public let id: String
    public let columnWidthsPoints: [Double]
    public let rowCount: Int
    public let rows: [OOXMLTableRow]
    public let cells: [OOXMLTableCell]
    public let widthPoints: Double
    public let layoutMode: OOXMLTableLayoutMode
    /// The authored mode is still AutoFit. The native projection uses the
    /// consistent grid Word stored, not a new layout or a change to the DOCX.
    var usesRecordedAutoFitGrid = false
    public let alignment: OOXMLTableAlignment
    public let indentPoints: Double
    public let availableWidthPoints: Double
    /// True if an XML descendant is another WordprocessingML table. The
    /// catalog describes this outer table, not the layout of its descendants.
    public let containsNestedTables: Bool

    /// Word repeats only consecutive marked rows starting at the first row.
    /// A mark after the first unmarked row does not make a repeating header.
    public var repeatingHeaderRowCount: Int {
        rows.prefix(while: \.repeatsAsHeader).count
    }

    public init(
        id: String,
        columnWidthsPoints: [Double],
        rowCount: Int,
        rows: [OOXMLTableRow] = [],
        cells: [OOXMLTableCell],
        widthPoints: Double? = nil,
        layoutMode: OOXMLTableLayoutMode = .automatic,
        alignment: OOXMLTableAlignment = .left,
        indentPoints: Double = 0,
        availableWidthPoints: Double? = nil,
        containsNestedTables: Bool = false
    ) {
        self.id = id
        self.columnWidthsPoints = columnWidthsPoints
        self.rowCount = rowCount
        self.rows = rows
        self.cells = cells
        self.widthPoints = widthPoints ?? columnWidthsPoints.reduce(0, +)
        self.layoutMode = layoutMode
        self.alignment = alignment
        self.indentPoints = indentPoints
        self.availableWidthPoints = availableWidthPoints ?? columnWidthsPoints.reduce(0, +)
        self.containsNestedTables = containsNestedTables
    }
}

public struct OOXMLTableCatalog: Equatable, Sendable {
    public let tables: [OOXMLTableDescriptor]
    public init(tables: [OOXMLTableDescriptor] = []) { self.tables = tables }
    public static let empty = OOXMLTableCatalog()
}

public enum OOXMLTableStructureEdit: Equatable, Sendable {
    case insertRowBefore
    case insertRowAfter
    case deleteRow
    case insertColumnBefore
    case insertColumnAfter
    case deleteColumn
}

extension OOXMLPackage {
    public func tableCatalog() throws -> OOXMLTableCatalog {
        guard let data = parts[Self.mainDocumentPath] else {
            throw OOXMLPackageError.missingMainDocument
        }
        let document = try XMLDocument(data: data, options: [.nodePreserveAll])
        let stylesDocument = try parts["word/styles.xml"].map {
            try XMLDocument(data: $0, options: [.nodePreserveAll])
        }
        let allParagraphs = try document.nodes(
            forXPath: "//*[local-name()='body']//*[local-name()='p']"
        ).compactMap { $0 as? XMLElement }
        let paragraphIndices = Dictionary(uniqueKeysWithValues: allParagraphs.enumerated().map {
            (ObjectIdentifier($0.element), $0.offset)
        })
        let tableNodes = try document.nodes(
            forXPath: "//*[local-name()='body']//*[local-name()='tbl' and not(ancestor::*[local-name()='tbl'])]"
        ).compactMap { $0 as? XMLElement }
        let availableWidth = (try? documentLayout().primaryPageLayout.contentWidthPoints) ?? 468
        var tables: [OOXMLTableDescriptor] = []
        for (tableIndex, table) in tableNodes.enumerated() {
            let namespace = table.uri
            let containsNestedTables = try table.nodes(forXPath: "descendant::*[local-name()='tbl']")
                .contains { $0.uri == namespace }
            let gridNodes = table.lmTableChild("tblGrid")?.lmTableElements ?? []
            let gridWidths = gridNodes.filter { $0.lmTableLocalName == "gridCol" }
                .map { $0.lmTablePositiveTwips("w") }
            // Dropping one malformed column would shift every subsequent
            // cell into the wrong recorded slot. Fall back for the whole grid.
            let grid = gridWidths.allSatisfy { $0 != nil } ? gridWidths.compactMap { $0 } : []
            let rows = table.children?.compactMap { $0 as? XMLElement }
                .filter { $0.lmTableLocalName == "tr" } ?? []
            let tableProperties = table.lmTableChild("tblPr")
            let styleID = tableProperties?.lmTableChild("tblStyle")?.lmTableAttribute("val")
            let styled = Self.tableStyleProperties(styleID: styleID, document: stylesDocument)
            let tableBorders = Self.readBorderMap(
                tableProperties?.lmTableChild("tblBorders"),
                inherited: styled.borders
            )
            let tableMargins = Self.readMargins(
                tableProperties?.lmTableChild("tblCellMar"),
                inherited: styled.margins
            )
            let preferredWidth = tableProperties?.lmTableChild("tblW") ?? styled.width
            let gridWidth = grid.reduce(0, +)
            let preferredWidthPoints = Self.readTableWidth(
                preferredWidth, availableWidth: availableWidth, fallback: gridWidth)
            let layoutValue = tableProperties?.lmTableChild("tblLayout")?.lmTableAttribute("type")
                ?? styled.layout
            let layoutMode: OOXMLTableLayoutMode = layoutValue == "fixed" ? .fixed : .automatic
            let usesRecordedAutoFitGrid = (layoutValue == nil || layoutValue == "autofit")
                && !containsNestedTables && !styled.hasUnsupportedAutoFitGeometry
                && Self.canUseRecordedAutoFitGrid(table: table, properties: tableProperties,
                    rows: rows, gridNodes: gridNodes, grid: grid, preferredWidth: preferredWidth,
                    availableWidth: availableWidth)
            let tableWidth = usesRecordedAutoFitGrid ? gridWidth : preferredWidthPoints
            let alignmentValue = tableProperties?.lmTableChild("jc")?.lmTableAttribute("val")
                ?? styled.alignment
            let alignment: OOXMLTableAlignment
            switch alignmentValue {
            case "center": alignment = .center
            case "right", "end": alignment = .right
            default: alignment = .left
            }
            let indent = tableProperties?.lmTableChild("tblInd")?.lmTableTwips("w")
                ?? styled.indent
            let tableColumnCount = max(
                1,
                grid.count,
                rows.map { row in
                    row.children?.compactMap { $0 as? XMLElement }
                        .filter { $0.lmTableLocalName == "tc" }
                        .reduce(0) { total, cell in
                            total + max(1, cell.lmTableChild("tcPr")?
                                .lmTableChild("gridSpan")?.lmTableIntValue ?? 1)
                        } ?? 0
                }.max() ?? 0
            )

            final class MutableCell {
                let row: Int
                let column: Int
                let columnSpan: Int
                var rowSpan = 1
                var paragraphs: [Int]
                let width: Double
                let fill: String?
                let margins: [Double]
                let borders: [OOXMLTableBorder?]
                let verticalAlignment: OOXMLTableCellVerticalAlignment
                var segments: [OOXMLTableCellSegment]

                init(row: Int, column: Int, columnSpan: Int, paragraphs: [Int], width: Double, fill: String?, margins: [Double], borders: [OOXMLTableBorder?], verticalAlignment: OOXMLTableCellVerticalAlignment) {
                    self.row = row
                    self.column = column
                    self.columnSpan = columnSpan
                    self.paragraphs = paragraphs
                    self.width = width
                    self.fill = fill
                    self.margins = margins
                    self.borders = borders
                    self.verticalAlignment = verticalAlignment
                    self.segments = [OOXMLTableCellSegment(
                        row: row,
                        paragraphIndices: paragraphs,
                        widthPoints: width,
                        fillRGB: fill,
                        marginsPoints: margins,
                        borders: borders
                    )]
                }
            }

            var cells: [MutableCell] = []
            var activeVertical: [Int: MutableCell] = [:]
            for (rowIndex, row) in rows.enumerated() {
                var column = 0
                var occupiedThisRow = Set<Int>()
                for cellElement in row.children?.compactMap({ $0 as? XMLElement })
                    .filter({ $0.lmTableLocalName == "tc" }) ?? [] {
                    while occupiedThisRow.contains(column) { column += 1 }
                    let properties = cellElement.lmTableChild("tcPr")
                    let span = max(1, properties?.lmTableChild("gridSpan")?.lmTableIntValue ?? 1)
                    let merge = properties?.lmTableChild("vMerge")
                    let mergeValue = merge?.lmTableAttribute("val")
                    let paragraphs = (try? cellElement.nodes(forXPath: ".//*[local-name()='p']"))?
                        .compactMap { ($0 as? XMLElement).flatMap { paragraphIndices[ObjectIdentifier($0)] } } ?? []
                    let preference = properties?.lmTableChild("tcW")
                    let gridSlice = grid.dropFirst(column).prefix(span)
                    let gridWidth = gridSlice.count == span ? gridSlice.reduce(0, +) : nil
                    let width: Double
                    if usesRecordedAutoFitGrid {
                        width = grid[column]
                    } else {
                        // tcW is a preferred measure, not a raw twip scalar.
                        // For unverified percentage/auto layouts retain known
                        // grid slots or use a nominal width; never divide a
                        // percentage (or the auto sentinel 0) by 20.
                        width = Self.readCellAbsoluteWidth(preference) ?? gridWidth ?? 72.0 * Double(span)
                    }
                    let fill = properties?.lmTableChild("shd")?.lmTableAttribute("fill")
                    let margins = Self.readMargins(properties?.lmTableChild("tcMar"), inherited: tableMargins)
                    let inheritedBorders = Self.cellBorders(
                        from: tableBorders,
                        row: rowIndex,
                        rowCount: rows.count,
                        column: column,
                        columnSpan: span,
                        columnCount: tableColumnCount
                    )
                    let borders = Self.readBorders(
                        properties?.lmTableChild("tcBorders"),
                        inherited: inheritedBorders
                    )
                    let verticalAlignment: OOXMLTableCellVerticalAlignment
                    switch properties?.lmTableChild("vAlign")?.lmTableAttribute("val") {
                    case "center": verticalAlignment = .center
                    case "bottom": verticalAlignment = .bottom
                    default: verticalAlignment = .top
                    }

                    if merge != nil, mergeValue == nil || mergeValue == "continue",
                       let existing = activeVertical[column] {
                        existing.rowSpan += 1
                        existing.paragraphs += paragraphs
                        existing.segments.append(OOXMLTableCellSegment(
                            row: rowIndex,
                            paragraphIndices: paragraphs,
                            widthPoints: width,
                            fillRGB: fill,
                            marginsPoints: margins,
                            borders: borders
                        ))
                    } else {
                        let cell = MutableCell(
                            row: rowIndex,
                            column: column,
                            columnSpan: span,
                            paragraphs: paragraphs,
                            width: width,
                            fill: fill,
                            margins: margins,
                            borders: borders,
                            verticalAlignment: verticalAlignment
                        )
                        cells.append(cell)
                        if mergeValue == "restart" {
                            for index in column..<(column + span) { activeVertical[index] = cell }
                        } else {
                            for index in column..<(column + span) { activeVertical.removeValue(forKey: index) }
                        }
                    }
                    for index in column..<(column + span) { occupiedThisRow.insert(index) }
                    column += span
                }
            }
            let inferredColumns = max(
                grid.count,
                cells.map { $0.column + $0.columnSpan }.max() ?? 1
            )
            let widths = grid.isEmpty
                ? Array(repeating: 72.0, count: inferredColumns)
                : grid
            let tableID = "table-\(tableIndex)"
            let rowDescriptors = rows.enumerated().map { rowIndex, row in
                let properties = row.lmTableChild("trPr")
                let height = properties?.lmTableChild("trHeight")
                let rule: OOXMLTableRowHeightRule
                switch height?.lmTableAttribute("hRule") {
                case "exact": rule = .exact
                case "atLeast": rule = .atLeast
                default: rule = .automatic
                }
                return OOXMLTableRow(
                    id: "\(tableID)-row-\(rowIndex)",
                    index: rowIndex,
                    heightPoints: height?.lmTableTwips("val"),
                    heightRule: rule,
                    preventsPageBreak: properties?.lmTableChild("cantSplit")?.lmTableOnOffEnabled ?? false,
                    repeatsAsHeader: row.lmRepeatingTableHeader
                )
            }
            var descriptor = OOXMLTableDescriptor(
                id: tableID,
                columnWidthsPoints: widths,
                rowCount: rows.count,
                rows: rowDescriptors,
                cells: cells.enumerated().map { ordinal, cell in
                    OOXMLTableCell(
                        id: "\(tableID)-cell-\(ordinal)",
                        row: cell.row,
                        column: cell.column,
                        rowSpan: cell.rowSpan,
                        columnSpan: cell.columnSpan,
                        paragraphIndices: cell.paragraphs,
                        widthPoints: cell.width,
                        fillRGB: cell.fill,
                        marginsPoints: cell.margins,
                        borders: cell.borders,
                        verticalAlignment: cell.verticalAlignment,
                        segments: cell.segments
                    )
                },
                widthPoints: tableWidth,
                layoutMode: layoutMode,
                alignment: alignment,
                indentPoints: indent,
                availableWidthPoints: availableWidth,
                containsNestedTables: containsNestedTables
            )
            descriptor.usesRecordedAutoFitGrid = usesRecordedAutoFitGrid
            tables.append(descriptor)
        }
        return OOXMLTableCatalog(tables: tables)
    }

    /// Inserts a real block-level `w:tbl` beside the paragraph containing the
    /// editor caret while preserving all unrelated package parts and XML nodes.
    public func insertingTable(
        rows: Int,
        columns: Int,
        atEditorUTF16Location location: Int,
        editorText: String
    ) throws -> Data {
        try insertingTableWithTarget(rows: rows, columns: columns,
            atEditorUTF16Location: location, editorText: editorText).data
    }

    /// The new table identity is taken from the same post-edit XML traversal
    /// used by tableCatalog, not inferred from a previously selected index.
    /// Nested tables are not addressable by the top-level editor catalog.
    public func insertingTableWithTarget(
        rows: Int, columns: Int, atEditorUTF16Location location: Int, editorText: String
    ) throws -> (data: Data, tableID: String?) {
        guard (1...63).contains(rows), (1...63).contains(columns),
              let data = parts[Self.mainDocumentPath] else {
            throw OOXMLPackageError.unsafeStructuralParagraphEdit
        }
        let document = try XMLDocument(data: data, options: [.nodePreserveAll])
        try OOXMLDocumentXML.materializeLiteralSpaceNodes(in: document)
        let paragraphs = try document.nodes(
            forXPath: "//*[local-name()='body']//*[local-name()='p']"
        ).compactMap { $0 as? XMLElement }
        let editorParagraphs = OOXMLDocumentXML.editorParagraphTexts(editorText)
        guard !paragraphs.isEmpty, paragraphs.count == editorParagraphs.count else {
            throw OOXMLPackageError.unsafeTextMapping
        }

        var cursor = 0
        var paragraphIndex = paragraphs.count - 1
        var offsetInParagraph = (editorParagraphs.last! as NSString).length
        for (index, text) in editorParagraphs.enumerated() {
            let length = (text as NSString).length
            if location <= cursor + length {
                paragraphIndex = index
                offsetInParagraph = max(0, location - cursor)
                break
            }
            cursor += length + 1
        }

        let anchor = paragraphs[paragraphIndex]
        guard !PenaltyML.protectsSeam(anchor) else { throw OOXMLPenaltyCalculationError.protectedDestination }
        guard let parent = anchor.parent as? XMLElement,
              parent.lmTableLocalName == "body" || parent.lmTableLocalName == "tc",
              let anchorIndex = parent.children?.firstIndex(where: { $0 === anchor }) else {
            throw OOXMLPackageError.unsafeStructuralParagraphEdit
        }
        let contentWidth = (try? documentLayout().primaryPageLayout.contentWidthPoints) ?? 468
        let table = Self.makeTable(
            rows: rows,
            columns: columns,
            totalWidthTwips: Int((contentWidth * 20).rounded())
        )
        parent.insertChild(table, at: anchorIndex + (offsetInParagraph == 0 ? 0 : 1))

        let visibleTables = try document.nodes(
            forXPath: "//*[local-name()='body']//*[local-name()='tbl' and not(ancestor::*[local-name()='tbl'])]"
        )
        let tableID = visibleTables.firstIndex(where: { $0 === table }).map { "table-\($0)" }
        var updatedParts = parts
        updatedParts[Self.mainDocumentPath] = document.xmlData(options: [.nodePreserveAll])
        return (try Self.createArchive(parts: updatedParts), tableID)
    }

    /// Performs a structural edit directly on `word/document.xml`. The first
    /// version is grid-aware for horizontal `gridSpan` cells. Vertical merges
    /// and nested tables remain protected because guessing how a structural
    /// edit should cross them would risk changing document semantics.
    public func editingTableStructure(
        tableID: String,
        row: Int,
        column: Int,
        edit: OOXMLTableStructureEdit
    ) throws -> Data {
        guard let data = parts[Self.mainDocumentPath],
              let tableIndex = Int(tableID.split(separator: "-").last ?? ""),
              row >= 0, column >= 0 else {
            throw OOXMLPackageError.unsupportedTableStructureEdit
        }
        let document = try XMLDocument(data: data, options: [.nodePreserveAll])
        try OOXMLDocumentXML.materializeLiteralSpaceNodes(in: document)
        let tables = try document.nodes(
            forXPath: "//*[local-name()='body']//*[local-name()='tbl' and not(ancestor::*[local-name()='tbl'])]"
        ).compactMap { $0 as? XMLElement }
        guard tables.indices.contains(tableIndex) else {
            throw OOXMLPackageError.unsupportedTableStructureEdit
        }
        let table = tables[tableIndex]
        guard !PenaltyML.containsTag(table) else { throw OOXMLPenaltyCalculationError.protectedDestination }
        guard let grid = table.lmTableChild("tblGrid") else {
            throw OOXMLPackageError.unsupportedTableStructureEdit
        }
        var gridColumns = grid.children?.compactMap { $0 as? XMLElement }
            .filter { $0.lmTableLocalName == "gridCol" } ?? []
        var rows = table.children?.compactMap { $0 as? XMLElement }
            .filter { $0.lmTableLocalName == "tr" } ?? []
        guard !gridColumns.isEmpty, rows.indices.contains(row), gridColumns.indices.contains(column) else {
            throw OOXMLPackageError.unsupportedTableStructureEdit
        }

        func cells(in row: XMLElement) -> [XMLElement] {
            row.children?.compactMap { $0 as? XMLElement }
                .filter { $0.lmTableLocalName == "tc" } ?? []
        }
        func columnSpan(of cell: XMLElement) -> Int {
            max(1, cell.lmTableChild("tcPr")?.lmTableChild("gridSpan")?.lmTableIntValue ?? 1)
        }
        let isRectangular = rows.allSatisfy { tableRow in
            let rowCells = cells(in: tableRow)
            let coversWholeGrid = rowCells.reduce(0) { $0 + columnSpan(of: $1) } == gridColumns.count
            return coversWholeGrid && rowCells.allSatisfy { cell in
                let properties = cell.lmTableChild("tcPr")
                let hasMerge = properties?.lmTableChild("vMerge") != nil
                let hasNestedTable = ((try? cell.nodes(forXPath: ".//*[local-name()='tbl']"))?.isEmpty == false)
                return !hasMerge && !hasNestedTable
            }
        }
        guard isRectangular else {
            throw OOXMLPackageError.unsupportedTableStructureEdit
        }

        func rawWidth(_ gridColumn: XMLElement) -> Int {
            max(1, Int(gridColumn.lmTableAttribute("w") ?? "") ?? 1_440)
        }
        func setCellWidth(_ cell: XMLElement, twips: Int) {
            let properties: XMLElement
            if let existing = cell.lmTableChild("tcPr") {
                properties = existing
            } else {
                properties = XMLElement(name: "w:tcPr")
                cell.insertChild(properties, at: 0)
            }
            let width: XMLElement
            if let existing = properties.lmTableChild("tcW") {
                width = existing
            } else {
                width = XMLElement(name: "w:tcW")
                properties.insertChild(width, at: 0)
            }
            width.lmSetTableAttribute("w", value: String(max(1, twips)))
            width.lmSetTableAttribute("type", value: "dxa")
        }
        func setColumnSpan(_ cell: XMLElement, span: Int) {
            let properties: XMLElement
            if let existing = cell.lmTableChild("tcPr") {
                properties = existing
            } else {
                properties = XMLElement(name: "w:tcPr")
                cell.insertChild(properties, at: 0)
            }
            if span <= 1 {
                properties.lmRemoveTableChildren(named: ["gridSpan"])
            } else if let existing = properties.lmTableChild("gridSpan") {
                existing.lmSetTableAttribute("val", value: String(span))
            } else {
                let gridSpan = XMLElement(name: "w:gridSpan")
                gridSpan.lmAddTableAttribute("val", value: String(span))
                properties.addChild(gridSpan)
            }
        }
        func emptyCell(copying template: XMLElement, widthTwips: Int, span: Int = 1) -> XMLElement {
            let cell = XMLElement(name: "w:tc")
            if let properties = template.lmTableChild("tcPr")?.copy() as? XMLElement {
                properties.lmRemoveTableChildren(named: ["gridSpan", "vMerge"])
                cell.addChild(properties)
            }
            setColumnSpan(cell, span: span)
            setCellWidth(cell, twips: widthTwips)
            cell.addChild(XMLElement(name: "w:p"))
            return cell
        }
        func cellRanges(in row: XMLElement) -> [(cell: XMLElement, range: Range<Int>)] {
            var start = 0
            return cells(in: row).map { cell in
                let end = start + columnSpan(of: cell)
                defer { start = end }
                return (cell, start..<end)
            }
        }
        func emptyRow(copying template: XMLElement, repeatsAsHeader: Bool) -> XMLElement {
            let newRow = XMLElement(name: "w:tr")
            if let original = template.lmWordRowProperties, let properties = original.copy() as? XMLElement {
                if !repeatsAsHeader {
                    // Match in the live XML tree; a detached clone may not
                    // resolve prefixes declared only on the document root.
                    for (index, node) in (original.children ?? []).enumerated().reversed()
                    where node.lmTableLocalName == "tblHeader" && node.uri == template.uri {
                        properties.removeChild(at: index)
                    }
                }
                newRow.addChild(properties)
            }
            for item in cellRanges(in: template) {
                let width = item.range.reduce(0) { $0 + rawWidth(gridColumns[$1]) }
                newRow.addChild(emptyCell(
                    copying: item.cell,
                    widthTwips: width,
                    span: item.range.count
                ))
            }
            return newRow
        }
        func synchronizeCellWidths(in row: XMLElement, gridWidths: [Int]) {
            for item in cellRanges(in: row) {
                let width = item.range.reduce(0) { partial, index in
                    partial + (gridWidths.indices.contains(index) ? gridWidths[index] : 0)
                }
                setCellWidth(item.cell, twips: width)
            }
        }

        switch edit {
        case .insertRowBefore, .insertRowAfter:
            let insertionRow = edit == .insertRowBefore ? row : row + 1
            guard let childIndex = table.children?.firstIndex(where: { $0 === rows[row] }) else {
                throw OOXMLPackageError.unsupportedTableStructureEdit
            }
            // Word extends the repeating group when inserting relative to
            // an effective header row, including below the last header.
            // A marked row after a gap is not part of that group.
            let headerCount = rows.prefix(while: \.lmRepeatingTableHeader).count
            table.insertChild(
                emptyRow(copying: rows[row], repeatsAsHeader: row < headerCount),
                at: childIndex + (insertionRow > row ? 1 : 0)
            )
        case .deleteRow:
            guard rows.count > 1 else { throw OOXMLPackageError.unsupportedTableStructureEdit }
            rows[row].detach()
        case .insertColumnBefore, .insertColumnAfter:
            guard let selected = cellRanges(in: rows[row]).first(where: { $0.range.lowerBound == column })
                ?? cellRanges(in: rows[row]).first(where: { $0.range.contains(column) }) else {
                throw OOXMLPackageError.unsupportedTableStructureEdit
            }
            let insertAfter = edit == .insertColumnAfter
            let insertionColumn = insertAfter ? selected.range.upperBound : selected.range.lowerBound
            let sourceColumn = insertAfter ? insertionColumn - 1 : insertionColumn
            guard gridColumns.indices.contains(sourceColumn) else {
                throw OOXMLPackageError.unsupportedTableStructureEdit
            }
            let originalWidth = rawWidth(gridColumns[sourceColumn])
            let firstWidth = max(1, originalWidth / 2)
            let secondWidth = max(1, originalWidth - firstWidth)
            gridColumns[sourceColumn].lmSetTableAttribute(
                "w",
                value: String(insertAfter ? firstWidth : secondWidth)
            )
            let newGridColumn = XMLElement(name: "w:gridCol")
            newGridColumn.lmAddTableAttribute(
                "w",
                value: String(insertAfter ? secondWidth : firstWidth)
            )
            guard let gridChildIndex = grid.children?.firstIndex(where: { $0 === gridColumns[sourceColumn] }) else {
                throw OOXMLPackageError.unsupportedTableStructureEdit
            }
            grid.insertChild(newGridColumn, at: gridChildIndex + (insertAfter ? 1 : 0))
            for tableRow in rows {
                let ranges = cellRanges(in: tableRow)
                if let spanning = ranges.first(where: {
                    $0.range.lowerBound < insertionColumn && insertionColumn < $0.range.upperBound
                }) {
                    setColumnSpan(spanning.cell, span: spanning.range.count + 1)
                    continue
                }
                let insertionCellIndex = ranges.firstIndex(where: {
                    $0.range.lowerBound >= insertionColumn
                }) ?? ranges.count
                let templateIndex = min(
                    max(0, insertAfter ? insertionCellIndex - 1 : insertionCellIndex),
                    ranges.count - 1
                )
                let template = ranges[templateIndex].cell
                let directCells = cells(in: tableRow)
                let referenceCell: XMLElement
                let insertDirectIndex: Int
                if insertionCellIndex < directCells.count {
                    referenceCell = directCells[insertionCellIndex]
                    insertDirectIndex = tableRow.children?.firstIndex(where: { $0 === referenceCell }) ?? 0
                } else if let last = directCells.last,
                          let lastIndex = tableRow.children?.firstIndex(where: { $0 === last }) {
                    referenceCell = last
                    insertDirectIndex = lastIndex + 1
                } else {
                    throw OOXMLPackageError.unsupportedTableStructureEdit
                }
                tableRow.insertChild(
                    emptyCell(
                        copying: template,
                        widthTwips: insertAfter ? secondWidth : firstWidth
                    ),
                    at: insertDirectIndex
                )
            }
            gridColumns = grid.children?.compactMap { $0 as? XMLElement }
                .filter { $0.lmTableLocalName == "gridCol" } ?? []
            let updatedWidths = gridColumns.map(rawWidth)
            rows.forEach { synchronizeCellWidths(in: $0, gridWidths: updatedWidths) }
        case .deleteColumn:
            guard gridColumns.count > 1 else { throw OOXMLPackageError.unsupportedTableStructureEdit }
            let selectedColumn = min(column, gridColumns.count - 1)
            let recipientColumn = selectedColumn == 0 ? 1 : selectedColumn - 1
            let combinedWidth = rawWidth(gridColumns[selectedColumn]) + rawWidth(gridColumns[recipientColumn])
            gridColumns[recipientColumn].lmSetTableAttribute("w", value: String(combinedWidth))
            gridColumns[selectedColumn].detach()
            for tableRow in rows {
                guard let covering = cellRanges(in: tableRow).first(where: {
                    $0.range.contains(selectedColumn)
                }) else {
                    throw OOXMLPackageError.unsupportedTableStructureEdit
                }
                if covering.range.count > 1 {
                    setColumnSpan(covering.cell, span: covering.range.count - 1)
                } else {
                    covering.cell.detach()
                }
            }
            gridColumns = grid.children?.compactMap { $0 as? XMLElement }
                .filter { $0.lmTableLocalName == "gridCol" } ?? []
            let updatedWidths = gridColumns.map(rawWidth)
            rows.forEach { synchronizeCellWidths(in: $0, gridWidths: updatedWidths) }
        }

        // Keep local arrays alive only while validating/mutating the original DOM.
        gridColumns.removeAll(keepingCapacity: false)
        rows.removeAll(keepingCapacity: false)
        var updatedParts = parts
        updatedParts[Self.mainDocumentPath] = document.xmlData(options: [.nodePreserveAll])
        return try Self.createArchive(parts: updatedParts)
    }

    /// Moves one internal grid boundary without changing the total table width.
    /// Cell preferred widths are recomputed from the grid, including cells that
    /// horizontally span either resized column.
    public func resizingTableColumn(
        tableID: String,
        boundaryAfterColumn column: Int,
        deltaPoints: Double,
        minimumColumnWidthPoints: Double = 18
    ) throws -> Data {
        guard let data = parts[Self.mainDocumentPath],
              let tableIndex = Int(tableID.split(separator: "-").last ?? ""),
              column >= 0 else {
            throw OOXMLPackageError.unsupportedTableStructureEdit
        }
        let document = try XMLDocument(data: data, options: [.nodePreserveAll])
        try OOXMLDocumentXML.materializeLiteralSpaceNodes(in: document)
        let tables = try document.nodes(
            forXPath: "//*[local-name()='body']//*[local-name()='tbl' and not(ancestor::*[local-name()='tbl'])]"
        ).compactMap { $0 as? XMLElement }
        guard tables.indices.contains(tableIndex),
              let grid = tables[tableIndex].lmTableChild("tblGrid") else {
            throw OOXMLPackageError.unsupportedTableStructureEdit
        }
        let gridColumns = grid.children?.compactMap { $0 as? XMLElement }
            .filter { $0.lmTableLocalName == "gridCol" } ?? []
        guard column + 1 < gridColumns.count else {
            throw OOXMLPackageError.unsupportedTableStructureEdit
        }
        let rawWidths = gridColumns.map {
            max(1, Int($0.lmTableAttribute("w") ?? "") ?? 1_440)
        }
        let minimum = max(1, Int((minimumColumnWidthPoints * 20).rounded()))
        let requestedDelta = Int((deltaPoints * 20).rounded())
        let delta = min(
            max(requestedDelta, minimum - rawWidths[column]),
            rawWidths[column + 1] - minimum
        )
        guard delta != 0 else { return originalData }
        var updatedWidths = rawWidths
        updatedWidths[column] += delta
        updatedWidths[column + 1] -= delta
        gridColumns[column].lmSetTableAttribute("w", value: String(updatedWidths[column]))
        gridColumns[column + 1].lmSetTableAttribute("w", value: String(updatedWidths[column + 1]))

        let rows = tables[tableIndex].children?.compactMap { $0 as? XMLElement }
            .filter { $0.lmTableLocalName == "tr" } ?? []
        for row in rows {
            var start = 0
            let cells = row.children?.compactMap { $0 as? XMLElement }
                .filter { $0.lmTableLocalName == "tc" } ?? []
            for cell in cells {
                let span = max(1, cell.lmTableChild("tcPr")?
                    .lmTableChild("gridSpan")?.lmTableIntValue ?? 1)
                let end = min(updatedWidths.count, start + span)
                let width = updatedWidths[start..<end].reduce(0, +)
                Self.setPreferredCellWidth(cell, twips: width)
                start = end
            }
        }

        var updatedParts = parts
        updatedParts[Self.mainDocumentPath] = document.xmlData(options: [.nodePreserveAll])
        return try Self.createArchive(parts: updatedParts)
    }

    /// Merges a rectangular grid region. Horizontal coverage is represented by
    /// `w:gridSpan`; multi-row coverage uses a restart/continue `w:vMerge`
    /// chain. All cell content is retained in row-major order in the top-left
    /// cell instead of being discarded with the redundant physical cells.
    public func mergingTableCells(
        tableID: String,
        topRow: Int,
        leftColumn: Int,
        bottomRow: Int,
        rightColumn: Int
    ) throws -> Data {
        guard let data = parts[Self.mainDocumentPath],
              let tableIndex = Int(tableID.split(separator: "-").last ?? ""),
              topRow >= 0, leftColumn >= 0,
              bottomRow >= topRow, rightColumn >= leftColumn,
              bottomRow > topRow || rightColumn > leftColumn else {
            throw OOXMLPackageError.unsupportedTableStructureEdit
        }
        let document = try XMLDocument(data: data, options: [.nodePreserveAll])
        try OOXMLDocumentXML.materializeLiteralSpaceNodes(in: document)
        let tables = try document.nodes(
            forXPath: "//*[local-name()='body']//*[local-name()='tbl' and not(ancestor::*[local-name()='tbl'])]"
        ).compactMap { $0 as? XMLElement }
        guard tables.indices.contains(tableIndex),
              let grid = tables[tableIndex].lmTableChild("tblGrid") else {
            throw OOXMLPackageError.unsupportedTableStructureEdit
        }
        let table = tables[tableIndex]
        guard !PenaltyML.containsTag(table) else { throw OOXMLPenaltyCalculationError.protectedDestination }
        let gridColumns = grid.children?.compactMap { $0 as? XMLElement }
            .filter { $0.lmTableLocalName == "gridCol" } ?? []
        let rows = table.children?.compactMap { $0 as? XMLElement }
            .filter { $0.lmTableLocalName == "tr" } ?? []
        guard rows.indices.contains(topRow), rows.indices.contains(bottomRow),
              gridColumns.indices.contains(leftColumn), gridColumns.indices.contains(rightColumn) else {
            throw OOXMLPackageError.unsupportedTableStructureEdit
        }

        func cells(in row: XMLElement) -> [XMLElement] {
            row.children?.compactMap { $0 as? XMLElement }
                .filter { $0.lmTableLocalName == "tc" } ?? []
        }
        func span(of cell: XMLElement) -> Int {
            max(1, cell.lmTableChild("tcPr")?.lmTableChild("gridSpan")?.lmTableIntValue ?? 1)
        }
        func ranges(in row: XMLElement) -> [(cell: XMLElement, range: Range<Int>)] {
            var start = 0
            return cells(in: row).map { cell in
                let end = start + span(of: cell)
                defer { start = end }
                return (cell, start..<end)
            }
        }
        func properties(of cell: XMLElement) -> XMLElement {
            if let existing = cell.lmTableChild("tcPr") { return existing }
            let value = XMLElement(name: "w:tcPr")
            cell.insertChild(value, at: 0)
            return value
        }
        func setSpan(_ value: Int, on cell: XMLElement) {
            let properties = properties(of: cell)
            if value <= 1 {
                properties.lmRemoveTableChildren(named: ["gridSpan"])
            } else if let existing = properties.lmTableChild("gridSpan") {
                existing.lmSetTableAttribute("val", value: String(value))
            } else {
                let element = XMLElement(name: "w:gridSpan")
                element.lmAddTableAttribute("val", value: String(value))
                properties.addChild(element)
            }
        }
        func setVerticalMerge(_ value: String?, on cell: XMLElement) {
            let properties = properties(of: cell)
            properties.lmRemoveTableChildren(named: ["vMerge"])
            guard let value else { return }
            let element = XMLElement(name: "w:vMerge")
            if value == "restart" { element.lmAddTableAttribute("val", value: value) }
            properties.addChild(element)
        }
        func setWidth(_ twips: Int, on cell: XMLElement) {
            Self.setPreferredCellWidth(cell, twips: twips)
        }
        func hasNestedTable(_ cell: XMLElement) -> Bool {
            (try? cell.nodes(forXPath: ".//*[local-name()='tbl']").isEmpty) == false
        }
        func contentChildren(of cell: XMLElement) -> [XMLNode] {
            cell.children?.filter {
                ($0 as? XMLElement)?.lmTableLocalName != "tcPr"
            } ?? []
        }
        func clearContent(of cell: XMLElement) {
            contentChildren(of: cell).forEach { $0.detach() }
            cell.addChild(XMLElement(name: "w:p"))
        }

        let selectedColumns = leftColumn..<(rightColumn + 1)
        var selectedRows: [[(cell: XMLElement, range: Range<Int>)]] = []
        for rowIndex in topRow...bottomRow {
            let rowRanges = ranges(in: rows[rowIndex])
            guard rowRanges.reduce(0, { $0 + $1.range.count }) == gridColumns.count else {
                throw OOXMLPackageError.unsupportedTableStructureEdit
            }
            let selected = rowRanges.filter { $0.range.overlaps(selectedColumns) }
            guard !selected.isEmpty,
                  selected.first?.range.lowerBound == leftColumn,
                  selected.last?.range.upperBound == rightColumn + 1,
                  selected.allSatisfy({ item in
                      selectedColumns.contains(item.range.lowerBound)
                          && selectedColumns.contains(item.range.upperBound - 1)
                          && item.cell.lmTableChild("tcPr")?.lmTableChild("vMerge") == nil
                          && !hasNestedTable(item.cell)
                  }) else {
                throw OOXMLPackageError.unsupportedTableStructureEdit
            }
            selectedRows.append(selected)
        }
        guard let master = selectedRows.first?.first?.cell else {
            throw OOXMLPackageError.unsupportedTableStructureEdit
        }

        // Preserve every paragraph/drawing in deterministic reading order.
        for rowItems in selectedRows {
            for item in rowItems where item.cell !== master {
                for child in contentChildren(of: item.cell) {
                    child.detach()
                    master.addChild(child)
                }
            }
        }

        let mergedWidth = gridColumns[leftColumn...rightColumn].reduce(0) { partial, column in
            partial + max(1, Int(column.lmTableAttribute("w") ?? "") ?? 1_440)
        }
        let mergedSpan = rightColumn - leftColumn + 1
        for (offset, rowItems) in selectedRows.enumerated() {
            guard let leading = rowItems.first?.cell else {
                throw OOXMLPackageError.unsupportedTableStructureEdit
            }
            rowItems.dropFirst().forEach { $0.cell.detach() }
            setSpan(mergedSpan, on: leading)
            setWidth(mergedWidth, on: leading)
            if selectedRows.count > 1 {
                setVerticalMerge(offset == 0 ? "restart" : "continue", on: leading)
            } else {
                setVerticalMerge(nil, on: leading)
            }
            if offset > 0 { clearContent(of: leading) }
        }

        var updatedParts = parts
        updatedParts[Self.mainDocumentPath] = document.xmlData(options: [.nodePreserveAll])
        return try Self.createArchive(parts: updatedParts)
    }

    /// Splits the complete merge containing the specified grid coordinate.
    /// Content remains in the top-left restored cell; all other physical cells
    /// are recreated from the original cell properties with empty paragraphs.
    public func splittingTableCell(
        tableID: String,
        row: Int,
        column: Int
    ) throws -> Data {
        guard let data = parts[Self.mainDocumentPath],
              let tableIndex = Int(tableID.split(separator: "-").last ?? ""),
              row >= 0, column >= 0 else {
            throw OOXMLPackageError.unsupportedTableStructureEdit
        }
        let document = try XMLDocument(data: data, options: [.nodePreserveAll])
        try OOXMLDocumentXML.materializeLiteralSpaceNodes(in: document)
        let tables = try document.nodes(
            forXPath: "//*[local-name()='body']//*[local-name()='tbl' and not(ancestor::*[local-name()='tbl'])]"
        ).compactMap { $0 as? XMLElement }
        guard tables.indices.contains(tableIndex),
              let grid = tables[tableIndex].lmTableChild("tblGrid") else {
            throw OOXMLPackageError.unsupportedTableStructureEdit
        }
        let table = tables[tableIndex]
        guard !PenaltyML.containsTag(table) else { throw OOXMLPenaltyCalculationError.protectedDestination }
        let gridColumns = grid.children?.compactMap { $0 as? XMLElement }
            .filter { $0.lmTableLocalName == "gridCol" } ?? []
        let rows = table.children?.compactMap { $0 as? XMLElement }
            .filter { $0.lmTableLocalName == "tr" } ?? []
        guard rows.indices.contains(row), gridColumns.indices.contains(column) else {
            throw OOXMLPackageError.unsupportedTableStructureEdit
        }

        func cells(in row: XMLElement) -> [XMLElement] {
            row.children?.compactMap { $0 as? XMLElement }
                .filter { $0.lmTableLocalName == "tc" } ?? []
        }
        func span(of cell: XMLElement) -> Int {
            max(1, cell.lmTableChild("tcPr")?.lmTableChild("gridSpan")?.lmTableIntValue ?? 1)
        }
        func ranges(in row: XMLElement) -> [(cell: XMLElement, range: Range<Int>)] {
            var start = 0
            return cells(in: row).map { cell in
                let end = start + span(of: cell)
                defer { start = end }
                return (cell, start..<end)
            }
        }
        func mergeValue(of cell: XMLElement) -> String? {
            guard let merge = cell.lmTableChild("tcPr")?.lmTableChild("vMerge") else { return nil }
            return merge.lmTableAttribute("val") == "restart" ? "restart" : "continue"
        }
        func hasNestedTable(_ cell: XMLElement) -> Bool {
            (try? cell.nodes(forXPath: ".//*[local-name()='tbl']").isEmpty) == false
        }
        func contentChildren(of cell: XMLElement) -> [XMLNode] {
            cell.children?.filter { ($0 as? XMLElement)?.lmTableLocalName != "tcPr" } ?? []
        }
        func clearContent(of cell: XMLElement) {
            contentChildren(of: cell).forEach { $0.detach() }
            cell.addChild(XMLElement(name: "w:p"))
        }
        func restoredCell(copying template: XMLElement, column: Int) -> XMLElement {
            let cell = XMLElement(name: "w:tc")
            if let properties = template.lmTableChild("tcPr")?.copy() as? XMLElement {
                properties.lmRemoveTableChildren(named: ["gridSpan", "vMerge"])
                cell.addChild(properties)
            }
            Self.setPreferredCellWidth(
                cell,
                twips: max(1, Int(gridColumns[column].lmTableAttribute("w") ?? "") ?? 1_440)
            )
            cell.addChild(XMLElement(name: "w:p"))
            return cell
        }

        guard let topItem = ranges(in: rows[row]).first(where: { $0.range.contains(column) }),
              topItem.range.lowerBound == column,
              mergeValue(of: topItem.cell) != "continue",
              !hasNestedTable(topItem.cell) else {
            throw OOXMLPackageError.unsupportedTableStructureEdit
        }
        let horizontalSpan = topItem.range.count
        let verticalMerge = mergeValue(of: topItem.cell) == "restart"
        guard horizontalSpan > 1 || verticalMerge else {
            throw OOXMLPackageError.unsupportedTableStructureEdit
        }

        var rowItems: [(rowIndex: Int, cell: XMLElement)] = [(row, topItem.cell)]
        if verticalMerge {
            var nextRow = row + 1
            while rows.indices.contains(nextRow),
                  let item = ranges(in: rows[nextRow]).first(where: {
                      $0.range.lowerBound == column && $0.range.upperBound == column + horizontalSpan
                  }), mergeValue(of: item.cell) == "continue" {
                guard !hasNestedTable(item.cell) else {
                    throw OOXMLPackageError.unsupportedTableStructureEdit
                }
                rowItems.append((nextRow, item.cell))
                nextRow += 1
            }
            guard rowItems.count > 1 else {
                throw OOXMLPackageError.unsupportedTableStructureEdit
            }
        }

        // Preserve non-empty content found in non-canonical continuation cells.
        let master = topItem.cell
        for item in rowItems.dropFirst() {
            for child in contentChildren(of: item.cell) {
                child.detach()
                master.addChild(child)
            }
        }

        for (offset, item) in rowItems.enumerated() {
            let source = item.cell
            guard let sourceIndex = rows[item.rowIndex].children?.firstIndex(where: { $0 === source }) else {
                throw OOXMLPackageError.unsupportedTableStructureEdit
            }
            let properties: XMLElement
            if let existing = source.lmTableChild("tcPr") {
                properties = existing
            } else {
                properties = XMLElement(name: "w:tcPr")
                source.insertChild(properties, at: 0)
            }
            properties.lmRemoveTableChildren(named: ["gridSpan", "vMerge"])
            Self.setPreferredCellWidth(
                source,
                twips: max(1, Int(gridColumns[column].lmTableAttribute("w") ?? "") ?? 1_440)
            )
            if offset > 0 { clearContent(of: source) }
            if horizontalSpan > 1 {
                for extra in 1..<horizontalSpan {
                    rows[item.rowIndex].insertChild(
                        restoredCell(copying: source, column: column + extra),
                        at: sourceIndex + extra
                    )
                }
            }
        }

        var updatedParts = parts
        updatedParts[Self.mainDocumentPath] = document.xmlData(options: [.nodePreserveAll])
        return try Self.createArchive(parts: updatedParts)
    }

    private static func makeTable(rows: Int, columns: Int, totalWidthTwips: Int) -> XMLElement {
        let table = XMLElement(name: "w:tbl")
        let properties = XMLElement(name: "w:tblPr")
        let width = XMLElement(name: "w:tblW")
        width.lmAddTableAttribute("w", value: String(totalWidthTwips))
        width.lmAddTableAttribute("type", value: "dxa")
        properties.addChild(width)

        let borders = XMLElement(name: "w:tblBorders")
        for edge in ["top", "left", "bottom", "right", "insideH", "insideV"] {
            let border = XMLElement(name: "w:\(edge)")
            border.lmAddTableAttribute("val", value: "single")
            border.lmAddTableAttribute("sz", value: "4")
            border.lmAddTableAttribute("color", value: "000000")
            borders.addChild(border)
        }
        properties.addChild(borders)
        table.addChild(properties)

        let columnWidth = max(1, totalWidthTwips / columns)
        let grid = XMLElement(name: "w:tblGrid")
        for _ in 0..<columns {
            let column = XMLElement(name: "w:gridCol")
            column.lmAddTableAttribute("w", value: String(columnWidth))
            grid.addChild(column)
        }
        table.addChild(grid)

        for _ in 0..<rows {
            let row = XMLElement(name: "w:tr")
            for _ in 0..<columns {
                let cell = XMLElement(name: "w:tc")
                let cellProperties = XMLElement(name: "w:tcPr")
                let cellWidth = XMLElement(name: "w:tcW")
                cellWidth.lmAddTableAttribute("w", value: String(columnWidth))
                cellWidth.lmAddTableAttribute("type", value: "dxa")
                cellProperties.addChild(cellWidth)
                cell.addChild(cellProperties)
                cell.addChild(XMLElement(name: "w:p"))
                row.addChild(cell)
            }
            table.addChild(row)
        }
        return table
    }

    private static func setPreferredCellWidth(_ cell: XMLElement, twips: Int) {
        let properties: XMLElement
        if let existing = cell.lmTableChild("tcPr") {
            properties = existing
        } else {
            properties = XMLElement(name: "w:tcPr")
            cell.insertChild(properties, at: 0)
        }
        let width: XMLElement
        if let existing = properties.lmTableChild("tcW") {
            width = existing
        } else {
            width = XMLElement(name: "w:tcW")
            properties.insertChild(width, at: 0)
        }
        width.lmSetTableAttribute("w", value: String(max(1, twips)))
        width.lmSetTableAttribute("type", value: "dxa")
    }

    private static func readMargins(_ element: XMLElement?, inherited: [Double] = [4, 4, 4, 4]) -> [Double] {
        let names = ["left", "top", "right", "bottom"]
        return names.enumerated().map { index, name in
            element?.lmTableChild(name)?.lmTableTwips("w") ?? inherited[index]
        }
    }

    private struct ResolvedTableStyle {
        var margins: [Double] = [4, 4, 4, 4]
        var borders: [String: OOXMLTableBorder] = [:]
        var width: XMLElement?
        var layout: String?
        var alignment: String?
        var indent: Double = 0
        var hasUnsupportedAutoFitGeometry = false
    }

    private static func tableStyleProperties(
        styleID: String?,
        document: XMLDocument?
    ) -> ResolvedTableStyle {
        guard let styleID, let document else { return ResolvedTableStyle() }
        let styles = (try? document.nodes(
            forXPath: "//*[local-name()='style' and @*[local-name()='type']='table']"
        ))?.compactMap { $0 as? XMLElement } ?? []
        let byID = Dictionary(uniqueKeysWithValues: styles.compactMap { style -> (String, XMLElement)? in
            guard let id = style.lmTableAttribute("styleId") else { return nil }
            return (id, style)
        })

        func resolve(_ id: String, visited: Set<String>) -> ResolvedTableStyle {
            guard !visited.contains(id), let style = byID[id] else { return ResolvedTableStyle() }
            var visited = visited
            visited.insert(id)
            var result = style.lmTableChild("basedOn")?.lmTableAttribute("val")
                .map { resolve($0, visited: visited) } ?? ResolvedTableStyle()
            let properties = style.lmTableChild("tblPr")
            if let special = try? style.nodes(forXPath: ".//*[local-name()='tblCellSpacing' or local-name()='tblpPr' or local-name()='bidiVisual']"),
               !special.isEmpty {
                result.hasUnsupportedAutoFitGeometry = true
            }
            result.margins = readMargins(
                properties?.lmTableChild("tblCellMar"),
                inherited: result.margins
            )
            result.borders = readBorderMap(
                properties?.lmTableChild("tblBorders"),
                inherited: result.borders
            )
            if let width = properties?.lmTableChild("tblW") {
                result.width = width.copy() as? XMLElement
            }
            result.layout = properties?.lmTableChild("tblLayout")?.lmTableAttribute("type")
                ?? result.layout
            result.alignment = properties?.lmTableChild("jc")?.lmTableAttribute("val")
                ?? result.alignment
            result.indent = properties?.lmTableChild("tblInd")?.lmTableTwips("w")
                ?? result.indent
            return result
        }
        return resolve(styleID, visited: [])
    }

    private static func readCellAbsoluteWidth(_ element: XMLElement?) -> Double? {
        guard let element else { return nil }
        switch element.lmTableAttribute("type") {
        case nil, "dxa": return element.lmTablePositiveTwips("w")
        default: return nil
        }
    }

    /// Trust only a complete rectangle whose preferences agree with Word's
    /// saved grid. This deliberately is not an AutoFit algorithm: no grid
    /// synthesis or distribution based on a possibly different section width.
    private static func canUseRecordedAutoFitGrid(
        table: XMLElement, properties: XMLElement?, rows: [XMLElement],
        gridNodes: [XMLElement], grid: [Double], preferredWidth: XMLElement?, availableWidth: Double
    ) -> Bool {
        guard let namespace = table.uri,
              let parent = table.parent as? XMLElement, parent.uri == namespace, parent.lmTableLocalName == "body",
              let properties, let preferredWidth, preferredWidth.uri == namespace,
              table.lmTableElements.count == rows.count + 2,
              table.lmTableElements.filter({ $0.lmTableLocalName == "tblPr" }).count == 1,
              table.lmTableElements.filter({ $0.lmTableLocalName == "tblGrid" }).count == 1,
              table.lmTableElements.allSatisfy({ $0.uri == namespace }),
              !properties.lmTableElements.contains(where: {
                  ["tblpPr", "tblOverlap", "tblCellSpacing", "bidiVisual", "tblPrChange"].contains($0.lmTableLocalName ?? "")
              }),
              !rows.isEmpty, (1...63).contains(grid.count), rows.count <= 512,
              rows.count * grid.count <= 2_048, gridNodes.count == grid.count,
              zip(gridNodes, grid).allSatisfy({ node, points in
                  node.uri == namespace && node.lmTableLocalName == "gridCol"
                      && node.attribute(forLocalName: "w", uri: namespace)?.stringValue
                          .flatMap(Int.init).map { Double($0) / 20 } == points
              }),
              availableWidth.isFinite, availableWidth > 0 else { return false }
        let total = grid.reduce(0, +)
        // Word may round a preferred page-wide table differently from its
        // stored grid (the Mac fixture differs by 10 twips). Require agreement
        // to about one point, not mathematical equality of the two measures.
        let tolerance = 1 + 0.05 * Double(grid.count)
        guard total <= availableWidth + tolerance else { return false }
        let percentages: Bool
        let tableType = preferredWidth.attribute(forLocalName: "type", uri: namespace)?.stringValue
        let tableMeasure = preferredWidth.attribute(forLocalName: "w", uri: namespace)?.stringValue
        switch tableType {
        case "auto":
            guard tableMeasure == "0" else { return false }
            percentages = false
        case "pct":
            guard let raw = tableMeasure.flatMap(Int.init),
                  (1...5_000).contains(raw),
                  abs(availableWidth * Double(raw) / 5_000 - total) <= tolerance else { return false }
            percentages = true
        default: return false
        }
        var reference: [Int]?
        for row in rows {
            let children = row.lmTableElements
            let cells = children.filter { $0.lmTableLocalName == "tc" }
            let rowProperties = children.filter { $0.lmTableLocalName == "trPr" }
            guard cells.count == grid.count, rowProperties.count <= 1,
                  children.count == cells.count + rowProperties.count,
                  children.allSatisfy({ $0.uri == namespace }),
                  rowProperties.allSatisfy({ props in
                      !props.lmTableElements.contains {
                          ["gridBefore", "gridAfter", "wBefore", "wAfter", "tblCellSpacing", "trPrChange"].contains($0.lmTableLocalName ?? "")
                      }
                  }) else { return false }
            var values: [Int] = []
            for (index, cell) in cells.enumerated() {
                let children = cell.lmTableElements
                let cellProperties = children.filter { $0.lmTableLocalName == "tcPr" }
                guard cellProperties.count == 1,
                      children.contains(where: { $0.lmTableLocalName == "p" }),
                      children.allSatisfy({ $0.uri == namespace && ["tcPr", "p"].contains($0.lmTableLocalName ?? "") }),
                      let props = cellProperties.first,
                      !props.lmTableElements.contains(where: {
                          ["gridSpan", "hMerge", "vMerge", "tcPrChange", "noWrap", "tcFitText", "textDirection"].contains($0.lmTableLocalName ?? "")
                      }) else { return false }
                let preferences = props.lmTableElements.filter { $0.lmTableLocalName == "tcW" }
                guard preferences.count == 1, let width = preferences.first, width.uri == namespace,
                      let measure = width.attribute(forLocalName: "w", uri: namespace)?.stringValue,
                      let raw = Int(measure) else { return false }
                let unit = width.attribute(forLocalName: "type", uri: namespace)?.stringValue
                if percentages {
                    guard unit == "pct", (1...5_000).contains(raw),
                          abs(Double(raw) - grid[index] / total * 5_000) <= 1 else { return false }
                } else {
                    guard unit == "auto", raw == 0 else { return false }
                }
                values.append(raw)
            }
            if percentages && abs(values.reduce(0, +) - 5_000) > grid.count { return false }
            if let reference, values != reference { return false }
            reference = values
        }
        return true
    }

    private static func readTableWidth(
        _ element: XMLElement?,
        availableWidth: Double,
        fallback: Double
    ) -> Double {
        let baseline = fallback > 0 ? fallback : availableWidth
        guard let element else { return baseline }
        switch element.lmTableAttribute("type") {
        case "pct":
            // Transitional Word DOCX normally uses 1/50-percent increments;
            // other valid producers can include an explicit percent sign.
            guard let raw = element.lmTableAttribute("w") else { return baseline }
            let scale = raw.hasSuffix("%")
                ? Double(raw.dropLast()).map { $0 / 100 }
                : Double(raw).map { $0 / 5_000 }
            guard let scale, scale.isFinite, scale > 0,
                  (availableWidth * scale).isFinite, availableWidth * scale <= 2_000 else { return baseline }
            return availableWidth * scale
        case nil, "dxa":
            return element.lmTablePositiveTwips("w") ?? baseline
        default: return baseline
        }
    }

    private static func readBorderMap(
        _ element: XMLElement?,
        inherited: [String: OOXMLTableBorder] = [:]
    ) -> [String: OOXMLTableBorder] {
        var result = inherited
        for name in ["left", "top", "right", "bottom", "insideH", "insideV"] {
            guard let value = element?.lmTableChild(name) else { continue }
            let style = value.lmTableAttribute("val") ?? "single"
            if style == "nil" || style == "none" {
                result.removeValue(forKey: name)
            } else {
                result[name] = OOXMLTableBorder(
                    style: style,
                    widthPoints: (Double(value.lmTableAttribute("sz") ?? "") ?? 4) / 8,
                    colorRGB: value.lmTableAttribute("color")
                )
            }
        }
        return result
    }

    private static func cellBorders(
        from tableBorders: [String: OOXMLTableBorder],
        row: Int,
        rowCount: Int,
        column: Int,
        columnSpan: Int,
        columnCount: Int
    ) -> [OOXMLTableBorder?] {
        [
            tableBorders[column == 0 ? "left" : "insideV"],
            tableBorders[row == 0 ? "top" : "insideH"],
            tableBorders[column + columnSpan >= columnCount ? "right" : "insideV"],
            tableBorders[row + 1 >= rowCount ? "bottom" : "insideH"]
        ]
    }

    private static func readBorders(
        _ element: XMLElement?,
        inherited: [OOXMLTableBorder?] = [nil, nil, nil, nil]
    ) -> [OOXMLTableBorder?] {
        let names = ["left", "top", "right", "bottom"]
        return names.enumerated().map { index, name in
            guard let border = element?.lmTableChild(name) else { return inherited[index] }
            let style = border.lmTableAttribute("val") ?? "single"
            if style == "nil" || style == "none" { return nil }
            return OOXMLTableBorder(
                style: style,
                widthPoints: (Double(border.lmTableAttribute("sz") ?? "") ?? 4) / 8,
                colorRGB: border.lmTableAttribute("color")
            )
        }
    }
}

enum OOXMLTableProjection {
    static func apply(_ catalog: OOXMLTableCatalog, to value: NSMutableAttributedString) {
        guard !catalog.tables.isEmpty else { return }
        let ranges = paragraphRanges(in: value.string)
        for descriptor in catalog.tables {
            let table = NSTextTable()
            table.numberOfColumns = max(1, descriptor.columnWidthsPoints.count)
            table.collapsesBorders = true
            table.layoutAlgorithm = descriptor.layoutMode == .fixed || descriptor.usesRecordedAutoFitGrid
                ? .fixedLayoutAlgorithm
                : .automaticLayoutAlgorithm
            table.setContentWidth(descriptor.widthPoints, type: .absoluteValueType)
            let freeWidth = max(0, descriptor.availableWidthPoints - descriptor.widthPoints)
            let leadingMargin: Double
            let trailingMargin: Double
            switch descriptor.alignment {
            case .left:
                leadingMargin = descriptor.indentPoints
                trailingMargin = 0
            case .center:
                leadingMargin = freeWidth / 2
                trailingMargin = freeWidth / 2
            case .right:
                leadingMargin = freeWidth
                trailingMargin = 0
            }
            table.setWidth(leadingMargin, type: .absoluteValueType, for: .margin, edge: .minX)
            table.setWidth(trailingMargin, type: .absoluteValueType, for: .margin, edge: .maxX)
            for cell in descriptor.cells {
                // TextKit cannot safely attach one row-spanning block to every
                // paragraph of a vertical OOXML merge: continuation paragraphs
                // then create overlapping table geometry. Project every physical
                // `w:tc` as its own one-row block and hide the internal borders.
                // All segments retain the same logical cell ID, so selection and
                // editing still treat the OOXML merge as one cell.
                for (segmentIndex, segment) in cell.segments.enumerated() {
                    let block = NSTextTableBlock(
                        table: table,
                        startingRow: segment.row,
                        rowSpan: 1,
                        startingColumn: cell.column,
                        columnSpan: cell.columnSpan
                    )
                    block.setContentWidth(segment.widthPoints, type: .absoluteValueType)
                    switch cell.verticalAlignment {
                    case .top: block.verticalAlignment = .topAlignment
                    case .center: block.verticalAlignment = .middleAlignment
                    case .bottom: block.verticalAlignment = .bottomAlignment
                    }
                    if let row = descriptor.rows.first(where: { $0.index == segment.row }),
                       let height = row.heightPoints {
                        switch row.heightRule {
                        case .exact:
                            block.setValue(height, type: .absoluteValueType, for: .height)
                        case .atLeast, .automatic:
                            block.setValue(height, type: .absoluteValueType, for: .minimumHeight)
                        }
                    }
                    let edges: [NSRectEdge] = [.minX, .minY, .maxX, .maxY]
                    for (index, edge) in edges.enumerated() {
                        let padding = segment.marginsPoints.indices.contains(index)
                            ? segment.marginsPoints[index]
                            : 0
                        block.setWidth(
                            padding,
                            type: .absoluteValueType,
                            for: .padding,
                            edge: edge
                        )
                        let isOuterMergeEdge = cell.segments.count == 1
                            || index == 0
                            || index == 2
                            || (index == 1 && segmentIndex == 0)
                            || (index == 3 && segmentIndex == cell.segments.count - 1)
                        guard isOuterMergeEdge,
                              segment.borders.indices.contains(index),
                              let border = segment.borders[index] else { continue }
                        block.setBorderColor(color(border.colorRGB) ?? .black, for: edge)
                        block.setWidth(
                            max(0.25, border.widthPoints),
                            type: .absoluteValueType,
                            for: .border,
                            edge: edge
                        )
                    }
                    if let fill = color(segment.fillRGB ?? cell.fillRGB) {
                        block.backgroundColor = fill
                    }
                    for paragraphIndex in segment.paragraphIndices
                    where ranges.indices.contains(paragraphIndex) {
                        let range = ranges[paragraphIndex]
                        guard range.length > 0 else { continue }
                        let existing = value.attribute(
                            .paragraphStyle,
                            at: range.location,
                            effectiveRange: nil
                        ) as? NSParagraphStyle
                        let style = (existing?.mutableCopy() as? NSMutableParagraphStyle)
                            ?? NSMutableParagraphStyle()
                        style.textBlocks = [block]
                        value.addAttribute(.paragraphStyle, value: style, range: range)
                        value.addAttribute(.ooxmlTableID, value: descriptor.id, range: range)
                        value.addAttribute(.ooxmlTableCellID, value: cell.id, range: range)
                    }
                }
            }
        }
    }

    private static func color(_ rgb: String?) -> NSColor? {
        guard let rgb, rgb != "auto", rgb.count == 6,
              let value = Int(rgb, radix: 16) else { return nil }
        return NSColor(
            calibratedRed: CGFloat((value >> 16) & 0xFF) / 255,
            green: CGFloat((value >> 8) & 0xFF) / 255,
            blue: CGFloat(value & 0xFF) / 255,
            alpha: 1
        )
    }

    private static func paragraphRanges(in text: String) -> [NSRange] {
        let source = text as NSString
        guard source.length > 0 else { return [NSRange(location: 0, length: 0)] }
        var ranges: [NSRange] = []
        var location = 0
        while location < source.length {
            let range = source.paragraphRange(for: NSRange(location: location, length: 0))
            ranges.append(range)
            location = NSMaxRange(range)
        }
        return ranges
    }
}

private extension XMLNode {
    var lmTableLocalName: String? { localName ?? name?.split(separator: ":").last.map(String.init) }
}

private extension XMLElement {
    func lmTableChild(_ localName: String) -> XMLElement? {
        children?.compactMap { $0 as? XMLElement }.first { $0.lmTableLocalName == localName }
    }

    var lmWordRowProperties: XMLElement? {
        guard lmTableLocalName == "tr", let namespace = uri,
              namespace == "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
                || namespace == "http://purl.oclc.org/ooxml/wordprocessingml/main" else { return nil }
        return elements(forLocalName: "trPr", uri: namespace).first
    }

    var lmRepeatingTableHeader: Bool {
        guard let namespace = uri, let flag = lmWordRowProperties?
            .elements(forLocalName: "tblHeader", uri: namespace).first else { return false }
        switch flag.attribute(forLocalName: "val", uri: namespace)?.stringValue {
        case nil, "on", "1", "true": return true
        default: return false
        }
    }

    func lmTableAttribute(_ localName: String) -> String? {
        attributes?.first { $0.lmTableLocalName == localName }?.stringValue
    }

    func lmAddTableAttribute(_ localName: String, value: String) {
        addAttribute(XMLNode.attribute(withName: "w:\(localName)", stringValue: value) as! XMLNode)
    }

    func lmSetTableAttribute(_ localName: String, value: String) {
        if let attribute = attributes?.first(where: { $0.lmTableLocalName == localName }) {
            attribute.stringValue = value
        } else {
            lmAddTableAttribute(localName, value: value)
        }
    }

    func lmRemoveTableChildren(named names: Set<String>) {
        children?.compactMap { $0 as? XMLElement }
            .filter { element in
                guard let localName = element.lmTableLocalName else { return false }
                return names.contains(localName)
            }
            .forEach { $0.detach() }
    }

    /// OnOffOnly elements are enabled by presence when w:val is omitted.
    /// Besides on/off, accept legacy lexical variants on read. Saving the
    /// package preserves the source XML rather than normalizing the flags.
    var lmTableOnOffEnabled: Bool {
        switch lmTableAttribute("val") {
        case nil, "on", "1", "true": return true
        default: return false
        }
    }

    var lmTableElements: [XMLElement] { children?.compactMap { $0 as? XMLElement } ?? [] }

    func lmTablePositiveTwips(_ localName: String) -> Double? {
        guard let points = lmTableTwips(localName), points.isFinite, points > 0, points <= 2_000 else { return nil }
        return points
    }

    var lmTableIntValue: Int? { lmTableAttribute("val").flatMap(Int.init) }
    func lmTableTwips(_ localName: String) -> Double? {
        lmTableAttribute(localName).flatMap(Double.init).map { $0 / 20 }
    }
}
#endif
