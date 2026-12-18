#if os(macOS)
import Foundation
import Testing
@testable import LawMaticOOXML

@Suite("Atomic OOXML compound clipboard")
struct OOXMLCompoundClipboardTests {
    private let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAHElEQVR4nGP4z8AARwz/cSAKJZB5//8zwBEVJQC2jU+xpR5PuwAAAABJRU5ErkJggg==")!
    private let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"

    private func fixture(_ target: String) throws -> OOXMLPackage {
        let main = """
        <w:document xmlns:w="\(w)" xmlns:w14="http://schemas.microsoft.com/office/word/2010/wordml">
          <w:body><w:p><w:r><w:t xml:space="preserve"> START </w:t></w:r></w:p>\(target)
          <w:p><w:r><w:rPr><w:i/></w:rPr><w:t xml:space="preserve"> KEEP END </w:t></w:r></w:p><w:sectPr/></w:body>
        </w:document>
        """
        let types = """
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Default Extension="xml" ContentType="application/xml"/>
        <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
        </Types>
        """
        let rel = """
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument"
        Target="word/document.xml"/></Relationships>
        """
        return try OOXMLPackage(data: OOXMLPackage.createArchive(parts: [
            "word/document.xml": Data(main.utf8), "[Content_Types].xml": Data(types.utf8),
            "_rels/.rels": Data(rel.utf8), "customXml/opaque.xml": Data("<immutable/>".utf8)
        ]))
    }

    @Test("Splice marked text and two original images in order; preserve adjacent authored XML")
    func splice() throws {
        let package = try fixture("""
        <w:p w14:paraId="12345678"><w:pPr><w:jc w:val="right"/></w:pPr>
        <w:r><w:rPr><w:i/></w:rPr><w:t xml:space="preserve">👩🏽‍💻 REMOVE Suffix </w:t></w:r></w:p>
        """)
        let opening = " START \n👩🏽‍💻 "
        let location = opening.utf16.count
        let fragments: [OOXMLCompoundPastePiece] = [
            .text(" X ", .init(isBold: true)),
            .image(png, fileExtension: "png", widthPoints: 20, heightPoints: 10),
            .text(" 👋\n\nY", .init(isItalic: true)),
            .image(png, fileExtension: "png", widthPoints: 12, heightPoints: 6),
            .text(" Z ", .init())
        ]
        let result = try package.insertingCompoundClipboard(fragments,
            replacing: .init(location: location, length: 6),
            editorText: opening + "REMOVE Suffix \n KEEP END \n")
        let updated = try OOXMLPackage(data: result.data)
        let expected = [" START ", "👩🏽‍💻  X \u{FFFC} 👋", "", "Y\u{FFFC} Z  Suffix ", " KEEP END "]
        #expect(result.expectedParagraphs == expected)
        let edited = try #require(updated.parts["word/document.xml"])
        #expect(try OOXMLDocumentXML(data: edited).paragraphTexts == expected)
        #expect(result.normalizedCaret == location + " X \u{FFFC} 👋\n\nY\u{FFFC} Z ".utf16.count)
        let pictures = try updated.imageCatalog()
        #expect(pictures.count == 2 && Set(pictures.map(\.id)).count == 2)
        #expect(pictures.map(\.imageData) == [png, png])
        #expect(Set(pictures.map(\.mediaPath)) == Set(result.addedMediaPaths))
        #expect(Set(pictures.compactMap(\.paragraphIndex)) == [1, 3])
        #expect(updated.parts["customXml/opaque.xml"] == package.parts["customXml/opaque.xml"])
        #expect(updated.parts["_rels/.rels"] == package.parts["_rels/.rels"])
        let xml = try XMLDocument(data: edited)
        #expect(try xml.nodes(forXPath: "//*[local-name()='p']/@*[local-name()='paraId']").map(\.stringValue) == ["12345678"])
        #expect(try xml.nodes(forXPath: "//*[local-name()='p']/*[local-name()='pPr']/*[local-name()='jc']").count == 3)
        #expect(try xml.nodes(forXPath: "//*[local-name()='r'][*[local-name()='t'][contains(text(),'Suffix')]]//*[local-name()='i']").count == 1)
    }

    @Test("One structured fragment keeps real tables and inline media in original order")
    func orderedBlockMedia() throws {
        let package=try fixture("<w:p><w:r><w:t>Target</w:t></w:r></w:p>")
        let table=OOXMLClipboardTable(widthsTwips:[1400,2100],rows:[
            .init(cells:[
                .init(paragraphs:[.init(runs:[.init("A",style:.init())],alignment:.left)]),
                .init(paragraphs:[.init(runs:[],alignment:.left)])
            ])
        ])
        let image=OOXMLClipboardImage(data:png,fileExtension:"png",widthPoints:20,heightPoints:10)
        let before=OOXMLClipboardTable.Paragraph(inlines:[
            .text(.init("Before ",style:.init(isBold:true))),.image(image),.text(.init(" after",style:.init()))
        ],alignment:.center)
        let after=OOXMLClipboardTable.Paragraph(inlines:[
            .image(image),.text(.init(" Final",style:.init()))
        ],alignment:.left)
        let result=try package.insertingClipboardTableFragment(.init(blocks:[
            .paragraph(before),.table(table),.paragraph(.init(runs:[],alignment:.left)),.paragraph(after)
        ]),at:" START \nTar".utf16.count,editorText:" START \nTarget\n KEEP END \n")
        #expect(result.paragraphTexts == [" START ","Tar","Before \u{fffc} after","A","","","\u{fffc} Final","get"," KEEP END "])
        let updated=try OOXMLPackage(data:result.data)
        #expect(try updated.tableCatalog().tables.first?.cells.count == 2)
        let images=try updated.imageCatalog()
        #expect(images.map(\.imageData) == [png,png])
        #expect(images.map(\.mediaPath) == result.addedMediaPaths)
        #expect(updated.parts["customXml/opaque.xml"] == package.parts["customXml/opaque.xml"])
        #expect(updated.parts["_rels/.rels"] == package.parts["_rels/.rels"])
    }

    @Test("Unsupported image nested in a pasted table cannot publish a partial fragment")
    func rejectsImageInCell() throws {
        let original=try fixture("<w:p><w:r><w:t>Target</w:t></w:r></w:p>")
        let image=OOXMLClipboardImage(data:png,fileExtension:"png",widthPoints:20,heightPoints:10)
        let table=OOXMLClipboardTable(widthsTwips:[1400],rows:[.init(cells:[
            .init(paragraphs:[.init(inlines:[.image(image)],alignment:.left)])
        ])])
        #expect(throws:OOXMLClipboardTableError.unsupportedSource) {
            try original.insertingClipboardTableFragment(.init(blocks:[.table(table)]),
                at:" START \n".utf16.count,editorText:" START \nTarget\n KEEP END \n")
        }
    }

    @Test("Encodes 103 clipboard pictures in order using unique entries and a hard upper count")
    func largeVerifiedBatch() throws {
        let package = try fixture("<w:p><w:r><w:t>Before</w:t></w:r></w:p>")
        let baseline = " START \nBefore\n KEEP END \n"
        var payload: [OOXMLCompoundPastePiece] = []
        var expected = "Before"
        for i in 1...103 {
            let marker = " ROW\(i)\n"
            expected += marker + "\u{FFFC}"
            payload.append(.text(marker, .init()))
            payload.append(.image(png, fileExtension: "png", widthPoints: 18, heightPoints: 9))
        }
        let slot = " START \nBefore".utf16.count
        let result = try package.insertingCompoundClipboard(payload, replacing: .init(location: slot, length: 0),
                                                            editorText: baseline)
        let edited = try OOXMLPackage(data: result.data)
        let images = try edited.imageCatalog()
        #expect(images.count == 103)
        #expect(Set(images.map(\.id)).count == 103)
        #expect(Set(result.addedMediaPaths).count == 103)
        #expect(images.allSatisfy { $0.imageData == png })
        #expect(result.expectedParagraphs[1..<result.expectedParagraphs.count - 1].joined(separator: "\n") == expected)
        let excess = payload + Array(repeating: OOXMLCompoundPastePiece.image(png, fileExtension: "png",
            widthPoints: 18, heightPoints: 9), count: OOXMLCompoundPasteLimits.pictures - images.count + 1)
        #expect(throws: OOXMLPackageError.unsafeDrawingEdit) {
            try package.insertingCompoundClipboard(excess, replacing: .init(location: slot, length: 0),
                                                  editorText: baseline)
        }
    }



    @Test("Repeated clipboard splice preserves existing inline tokens and selected text only")
    func repeatedPasteBesideExistingImage() throws {
        let original = try fixture("<w:p><w:r><w:t>ABCD</w:t><w:tab/><w:t>DC</w:t><w:br/><w:t>TAIL</w:t></w:r></w:p>")
        let before = " START \nABCD\tDC\u{2028}TAIL\n KEEP END \n"
        let piece = OOXMLCompoundPastePiece.image(png, fileExtension: "png", widthPoints: 12, heightPoints: 8)
        let scope = " START \nAB".utf16.count
        let result = try original.insertingCompoundClipboard([piece],
            replacing: .init(location: scope, length: 1), editorText: before)
        let interim = try OOXMLPackage(data: result.data)
        let saved = try #require(try interim.imageCatalog().first)
        let second = try interim.insertingCompoundClipboard([.text("Z", .init()), piece],
            replacing: .init(location: scope+1, length: 0), editorText: " START \nAB\u{FFFC}D\tDC\u{2028}TAIL\n KEEP END \n")
        let edited = try OOXMLPackage(data: second.data)
        let images = try edited.imageCatalog()
        #expect(images.count == 2)
        #expect(images.first(where: { $0.id == saved.id })?.imageData == png)
        #expect(edited.parts[try #require(saved.mediaPath)] == png)
        #expect(second.expectedParagraphs[1] == "AB\u{FFFC}Z\u{FFFC}D\tDC\u{2028}TAIL")
        #expect(throws: OOXMLPackageError.unsafeTextMapping) {
            try interim.insertingCompoundClipboard([piece], replacing: .init(location: scope, length: 1),
                editorText: " START \nAB\u{FFFC}D\tDC\u{2028}TAIL\n KEEP END \n")
        }
    }

    @Test("Protect a plain-looking cached result inside a field spanning multiple paragraphs")
    func compoundPasteProtectsInheritedField() throws {
        let package = try fixture("""
        <w:p><w:r><w:fldChar w:fldCharType="begin"/></w:r><w:r><w:instrText> IF 1 = 1 </w:instrText></w:r>
          <w:r><w:fldChar w:fldCharType="separate"/></w:r></w:p>
        <w:p><w:r><w:t>CACHED_FIELD</w:t></w:r></w:p>
        <w:p><w:r><w:fldChar w:fldCharType="end"/></w:r></w:p>
        <w:p><w:r><w:t>SAFE_BODY</w:t></w:r></w:p>
        """)
        let xml = try OOXMLDocumentXML(data: #require(package.parts["word/document.xml"]))
        let projected = xml.paragraphTexts.joined(separator: "\n") + "\n"
        let search = projected as NSString
        let cached = search.range(of: "CACHED_FIELD")
        let safe = search.range(of: "SAFE_BODY")
        let bitmap = OOXMLCompoundPastePiece.image(png, fileExtension: "png", widthPoints: 8, heightPoints: 8)
        #expect(throws: OOXMLPackageError.unsafeStructuralParagraphEdit) {
            try package.insertingCompoundClipboard([bitmap], replacing: .init(location: cached.location, length: 0),
                editorText: projected)
        }
        let result = try package.insertingCompoundClipboard([bitmap],
            replacing: .init(location: safe.location, length: 0), editorText: projected)
        #expect(try OOXMLPackage(data: result.data).imageCatalog().count == 1)
    }



    @Test("Refuse a foreign structure, across-paragraph selection and invalid grapheme seam")
    func safeGuards() throws {
        let fragments: [OOXMLCompoundPastePiece] = [.text(" Hi", .init()),
            .image(png, fileExtension: "png", widthPoints: 20, heightPoints: 10)]
        for body in [
            "<w:p><w:fldSimple w:instr=\"PAGE\"><w:r><w:t>FIELD</w:t></w:r></w:fldSimple></w:p>",
            "<w:p><w:pPr><w:numPr/></w:pPr><w:r><w:t>FIELD</w:t></w:r></w:p>",
            "<w:tbl><w:tr><w:tc><w:p><w:r><w:t>FIELD</w:t></w:r></w:p></w:tc></w:tr></w:tbl>"
        ] {
            let package = try fixture(body)
            #expect(throws: (any Error).self) {
                try package.insertingCompoundClipboard(fragments, replacing: .init(location: 9, length: 0),
                    editorText: " START \nFIELD\n KEEP END \n")
            }
        }
        let fixed = try fixture("<w:p><w:pPr><w:spacing w:line=\"320\" w:lineRule=\"exact\"/></w:pPr><w:r><w:t>FIELD</w:t></w:r></w:p>")
        #expect(throws: OOXMLCompoundPasteError.fixedLineSpacing) {
            try fixed.insertingCompoundClipboard(fragments, replacing: .init(location: 9, length: 0),
                editorText: " START \nFIELD\n KEEP END \n")
        }
        let safe = try fixture("<w:p><w:r><w:t>👩🏽‍💻 FIELD</w:t></w:r></w:p>")
        for range in [NSRange(location: 9, length: 0), NSRange(location: 7, length: 2)] {
            #expect(throws: (any Error).self) {
                try safe.insertingCompoundClipboard(fragments, replacing: range, editorText: " START \n👩🏽‍💻 FIELD\n KEEP END \n")
            }
        }
    }
}
#endif
