#if os(macOS)
import AppKit
import Foundation
import Testing
@testable import LawMaticOOXML

@Suite("Authored tab stops through ordinary paragraph edits")
struct TabStructureTests {
    private static let main = OOXMLPackage.mainDocumentPath
    private static let w = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"

    @Test("Splitting and rejoining plain paragraphs cannot flatten inherited or remove authored tab stops")
    func splitJoin() throws {
        let w = Self.w
        let tabs = """
        <w:tabs><w:tab w:val="clear" w:pos="1440"/><w:tab w:val="right" w:leader="dot" w:pos="3600"/><w:tab w:val="left" w:leader="underscore" w:pos="5601"/></w:tabs>
        """
        let data = try OOXMLPackage.createArchive(parts: [
          Self.main: Data("""
          <w:document xmlns:w="\(w)"><w:body>
            <w:p><w:pPr><w:pStyle w:val="Inherited"/></w:pPr><w:r><w:t>INHERITEDTAIL</w:t></w:r></w:p>
            <w:p><w:pPr><w:pStyle w:val="Inherited"/>\(tabs)</w:pPr><w:r><w:t>DIRECT</w:t><w:tab/><w:t>TAIL</w:t></w:r></w:p>
            <w:p><w:r><w:t>AFTER</w:t></w:r></w:p>
          </w:body></w:document>
          """.utf8),
          "word/styles.xml": Data("""
          <w:styles xmlns:w="\(w)"><w:style w:type="paragraph" w:styleId="Inherited"><w:pPr><w:tabs>
            <w:tab w:val="left" w:pos="1440"/><w:tab w:val="right" w:leader="dot" w:pos="4320"/>
          </w:tabs></w:pPr></w:style></w:styles>
          """.utf8)
        ])
        let source = try OOXMLPackage(data:data)
        let plain = "INHERITEDTAIL\nDIRECT\tTAIL\nAFTER\n"
        func attributed(_ package: OOXMLPackage, _ text: String) throws -> NSAttributedString {
            try package.editorProjection(from:NSAttributedString(string:text)).attributedString
        }
        let base = try attributed(source, plain)
        let initial = OOXMLEditorSnapshot(attributedString:base)
        let reference = try XMLDocument(data:#require(source.parts[Self.main]),options:[.nodePreserveAll])
        let tabPath = "//*[local-name()='body']/*[local-name()='p']/*[local-name()='pPr']/*[local-name()='tabs']"
        let authored = try #require(reference.nodes(forXPath:tabPath).first?.xmlString)

        let split = NSMutableAttributedString(attributedString:base)
        split.insert(NSAttributedString(string:"\n"),at:9)
        let dir = (split.string as NSString).range(of:"DIRECT").location
        split.insert(NSAttributedString(string:"\n"),at:dir+3)
        let after = OOXMLEditorSnapshot(attributedString:split)
        let splitPkg = try OOXMLPackage(data:source.applying(original:initial,edited:after))
        let splitXML = try XMLDocument(data:#require(splitPkg.parts[Self.main]),options:[.nodePreserveAll])
        #expect(try splitXML.nodes(forXPath:tabPath).map(\.xmlString) == [authored,authored])
        let ranges = try splitPkg.paragraphTabSources(at:0...4)
        #expect(ranges[0].direct.isEmpty && ranges[1].direct.isEmpty)
        #expect(ranges[0].effective[4320]?.leader == "dot" && ranges[1].effective[4320]?.leader == "dot")
        #expect(ranges[2].direct[1440]?.isClear == true && ranges[3].direct[1440]?.isClear == true)

        let cold = try attributed(splitPkg,split.string)
        let joined = NSMutableAttributedString(attributedString:cold)
        let seam = (joined.string as NSString).range(of:"DIR\nECT").location + 3
        joined.deleteCharacters(in:NSRange(location:seam,length:1))
        let final = try OOXMLPackage(data:splitPkg.applying(original:.init(attributedString:cold),edited:.init(attributedString:joined)))
        let result = try XMLDocument(data:#require(final.parts[Self.main]),options:[.nodePreserveAll])
        #expect(try result.nodes(forXPath:tabPath).map(\.xmlString) == [authored])
        #expect(final.parts.filter{$0.key != Self.main} == source.parts.filter{$0.key != Self.main})

        // Word Mac Backspace at the next paragraph's start preserves the
        // first paragraph's authored stops, not the surviving second mark.
        let originalJoined = NSMutableAttributedString(attributedString:base)
        let secondMark = (base.string as NSString).range(of:"\nAFTER").location
        originalJoined.deleteCharacters(in:NSRange(location:secondMark,length:1))
        let joinedAfter = try OOXMLPackage(data:source.applying(original:initial,edited:.init(attributedString:originalJoined)))
        let joinedXML = try XMLDocument(data:#require(joinedAfter.parts[Self.main]),options:[.nodePreserveAll])
        #expect(try joinedXML.nodes(forXPath:tabPath).map(\.xmlString) == [authored])

        // Generic spacing/format updates on the original paragraph must
        // retain the exact XML subtree, not a projected stop array.
        let formatting = NSMutableAttributedString(attributedString:base)
        let nsText = base.string as NSString
        let formatRange = nsText.paragraphRange(for:nsText.range(of:"DIRECT"))
        let oldStyle = base.attribute(.paragraphStyle,at:formatRange.location,effectiveRange:nil) as? NSParagraphStyle
        let style = try #require(oldStyle?.mutableCopy() as? NSMutableParagraphStyle)
        style.paragraphSpacing = 11
        formatting.addAttribute(.paragraphStyle,value:style,range:formatRange)
        let changedFormat = try OOXMLPackage(data:source.applying(original:initial,edited:.init(attributedString:formatting)))
        let formatXML = try XMLDocument(data:#require(changedFormat.parts[Self.main]),options:[.nodePreserveAll])
        #expect(try formatXML.nodes(forXPath:tabPath).map(\.xmlString) == [authored])
    }
}
#endif
