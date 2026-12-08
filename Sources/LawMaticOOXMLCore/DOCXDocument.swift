import Foundation

/// A document authored in code with editable paragraphs, tables and running text.
public struct DOCXDocument: Sendable {
    public enum Block: Sendable {
        case paragraph(String)
        case table(Table)
    }

    public struct Table: Sendable {
        public var header: [String]?
        public var rows: [[String]]

        public init(header: [String]? = nil, rows: [[String]]) {
            self.header = header
            self.rows = rows
        }
    }

    public enum DocumentError: LocalizedError, Equatable, Sendable {
        case invalidTable

        public var errorDescription: String? {
            "В таблице DOCX все строки должны содержать одинаковое ненулевое число ячеек."
        }
    }

    public var blocks: [Block]
    public var header: String?
    public var footer: String?

    public init(blocks: [Block], header: String? = nil, footer: String? = nil) {
        self.blocks = blocks
        self.header = header
        self.footer = footer
    }

    public func data() throws -> Data {
        var body = ""
        for block in blocks {
            switch block {
            case .paragraph(let text): body.append(Self.paragraph(text))
            case .table(let table): body.append(try Self.table(table))
            }
        }
        if body.isEmpty { body = "<w:p/>" }

        let relationshipNamespace = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let relationshipsNamespace = "http://schemas.openxmlformats.org/package/2006/relationships"
        let documentType = "application/vnd.openxmlformats-officedocument.wordprocessingml"
        var parts: [String: Data] = [:]
        var sectionReferences = ""
        var documentRelationships = ""
        var contentOverrides = """
        <Override PartName="/word/document.xml" ContentType="\(documentType).document.main+xml"/>
        """

        for (kind, elementName, text) in [("header", "hdr", header), ("footer", "ftr", footer)] {
            guard let text else { continue }
            let file = "\(kind)1.xml"
            let id = "rId-\(kind)"
            let xml = "<w:\(elementName) xmlns:w=\"\(WordprocessingML.namespace)\">"
                + Self.paragraph(text) + "</w:\(elementName)>"
            parts["word/\(file)"] = Self.xmlData(xml)
            documentRelationships += """
            <Relationship Id="\(id)" Type="\(relationshipNamespace)/\(kind)" Target="\(file)"/>
            """
            sectionReferences += "<w:\(kind)Reference w:type=\"default\" r:id=\"\(id)\"/>"
            contentOverrides += "<Override PartName=\"/word/\(file)\" ContentType=\"\(documentType).\(kind)+xml\"/>"
        }

        parts["[Content_Types].xml"] = Self.xmlData("""
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          \(contentOverrides)
        </Types>
        """)
        parts["_rels/.rels"] = Self.xmlData("""
        <Relationships xmlns="\(relationshipsNamespace)">
          <Relationship Id="rId1" Type="\(relationshipNamespace)/officeDocument" Target="word/document.xml"/>
        </Relationships>
        """)
        if !documentRelationships.isEmpty {
            parts["word/_rels/document.xml.rels"] = Self.xmlData("""
            <Relationships xmlns="\(relationshipsNamespace)">\(documentRelationships)</Relationships>
            """)
        }

        parts[DOCXArchive.mainDocumentPath] = Self.xmlData("""
        <w:document xmlns:w="\(WordprocessingML.namespace)" xmlns:r="\(relationshipNamespace)">
          <w:body>\(body)<w:sectPr>\(sectionReferences)
            <w:pgSz w:w="11906" w:h="16838"/>
            <w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440" w:header="720" w:footer="720" w:gutter="0"/>
          </w:sectPr></w:body>
        </w:document>
        """)
        return try DOCXArchive.make(parts: parts)
    }

    private static func xmlData(_ content: String) -> Data {
        Data(("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n" + content).utf8)
    }

    private static func paragraph(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        let content = lines.map { line in
            line.components(separatedBy: "\t").map {
                "<w:t xml:space=\"preserve\">\(WordprocessingML.escape($0))</w:t>"
            }.joined(separator: "<w:tab/>")
        }.joined(separator: "<w:br/>")
        return "<w:p><w:r>\(content)</w:r></w:p>"
    }

    private static func table(_ table: Table) throws -> String {
        let columns = table.header?.count ?? table.rows.first?.count ?? 0
        guard columns > 0, table.rows.allSatisfy({ $0.count == columns }) else {
            throw DocumentError.invalidTable
        }
        let width = max(1, 9026 / columns)
        let grid = String(repeating: "<w:gridCol w:w=\"\(width)\"/>", count: columns)

        func row(_ cells: [String], isHeader: Bool = false) -> String {
            let properties = isHeader ? "<w:trPr><w:tblHeader/></w:trPr>" : ""
            let content = cells.map { cell in
                "<w:tc><w:tcPr><w:tcW w:w=\"\(width)\" w:type=\"dxa\"/></w:tcPr>\(paragraph(cell))</w:tc>"
            }.joined()
            return "<w:tr>\(properties)\(content)</w:tr>"
        }

        let header = table.header.map { row($0, isHeader: true) } ?? ""
        return "<w:tbl><w:tblPr><w:tblW w:w=\"9026\" w:type=\"dxa\"/></w:tblPr>"
            + "<w:tblGrid>\(grid)</w:tblGrid>\(header)"
            + table.rows.map { row($0) }.joined() + "</w:tbl>"
    }
}
