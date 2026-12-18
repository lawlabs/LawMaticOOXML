#if os(macOS)
import AppKit
import Foundation
import LawMaticOOXMLCore

public enum OOXMLNextPageSectionBreakError: LocalizedError, Equatable {
    case unsupportedDocument
    case protectedParagraph

    public var errorDescription: String? {
        switch self {
        case .unsupportedDocument:
            "Разрыв раздела пока можно добавить в обычный DOCX с одним разделом и одной колонкой."
        case .protectedParagraph:
            "Установите курсор в обычный абзац без защищённой разметки."
        }
    }
}

public struct OOXMLInsertedNextPageSectionBreak {
    public let data: Data
    /// Offset in the text with the synthetic display control omitted.
    public let normalizedCaret: Int
}

extension OOXMLPackage {
    /// Word inserts a section by splitting the paragraph at the caret. Its
    /// earlier half (even when empty) owns the previous section properties.
    /// The final section retains geometry/numbering, but no story references:
    /// ordinary headers/footers remain implicitly linked to the preceding section.
    public func insertingNextPageSectionBreak(atEditorUTF16Location location: Int,
                                               editorText: String) throws -> OOXMLInsertedNextPageSectionBreak {
        guard let source = parts[Self.mainDocumentPath] else { throw OOXMLPackageError.missingMainDocument }
        let layout = try documentLayout()
        let unsupported = OOXMLNextPageSectionBreakError.unsupportedDocument
        guard layout.sections.count == 1, layout.primaryPageLayout.resolvedColumns.count == 1,
              try !headerFooterEvenAndOddEnabled(requireUnambiguous: true) else { throw unsupported }

        let editorParagraphs = OOXMLDocumentXML.editorParagraphTexts(editorText)
        let baseline = try OOXMLDocumentXML(data: source).paragraphTexts
        func same(_ lhs: [String], _ rhs: [String]) -> Bool {
            lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.0.utf16.elementsEqual($0.1.utf16) }
        }
        guard !editorParagraphs.isEmpty, same(editorParagraphs, baseline), location >= 0 else {
            throw OOXMLPackageError.unsafeTextMapping
        }
        let document = try XMLDocument(data: source, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
        guard document.dtd == nil, let root = document.rootElement(), root.localName == "document",
              let word = root.uri, [WordprocessingML.namespace, WordprocessingML.strictNamespace].contains(word),
              let body = root.elements(forLocalName: "body", uri: word).first else { throw unsupported }
        let allSections = try document.nodes(forXPath: "//*[local-name()='sectPr']").compactMap { $0 as? XMLElement }
        guard allSections.count <= 1, allSections.first.map({
            $0.parent === body && $0.uri == word
                && (body.children ?? []).compactMap { $0 as? XMLElement }.last === $0
        }) != false else { throw unsupported }
        let final = try allSections.first ?? SectionBreakXML.element("sectPr", word: word)
        try SectionBreakXML.validateSection(final, word: word)
        if final.parent == nil { body.addChild(final) }
        // Clone before moving the original. Relationship-bearing references
        // remain only on the original owned section; the clone is linked.
        guard let newFinal = final.copy() as? XMLElement else { throw unsupported }
        for reference in (newFinal.children ?? []).compactMap({ $0 as? XMLElement }) where
            reference.localName == "headerReference" || reference.localName == "footerReference" {
            reference.detach()
        }

        let paragraphs = try document.nodes(forXPath: "//*[local-name()='body']//*[local-name()='p']")
            .compactMap { $0 as? XMLElement }
        guard paragraphs.count == editorParagraphs.count else { throw OOXMLPackageError.unsafeTextMapping }
        // AppKit has a virtual line after the last terminator in a backed
        // document. Inserting there is a cut at the end of the last real p.
        let lastEnd = editorParagraphs.reduce(0) { $0 + $1.utf16.count + 1 } - 1
        guard location <= lastEnd || (location == lastEnd + 1 && editorText.utf16.last == 10) else {
            throw OOXMLPackageError.unsafeTextMapping
        }
        let cut = min(location, lastEnd)
        var paragraphStart = 0
        guard let index = editorParagraphs.firstIndex(where: { value in
            if cut <= paragraphStart + value.utf16.count { return true }
            paragraphStart += value.utf16.count + 1
            return false
        }) else { throw OOXMLPackageError.unsafeTextMapping }
        let paragraph = paragraphs[index]
        let originalText = editorParagraphs[index] as NSString
        let offset = cut - paragraphStart
        let protected = OOXMLNextPageSectionBreakError.protectedParagraph
        guard paragraph.parent === body, paragraph.uri == word,
              offset == originalText.length || originalText.rangeOfComposedCharacterSequence(at: offset).location == offset
        else { throw protected }

        try OOXMLDocumentXML.materializeLiteralSpaceNodes(in: document)
        let pieces = try SectionBreakXML.split(paragraph, at: offset, literal: originalText, word: word)
        final.detach()
        let previousProperties: XMLElement
        if let existing = pieces.left.elements(forLocalName: "pPr", uri: word).first { previousProperties = existing }
        else {
            previousProperties = try SectionBreakXML.element("pPr", word: word)
            pieces.left.insertChild(previousProperties, at: 0)
        }
        previousProperties.addChild(final)
        body.addChild(newFinal)

        let changed = document.xmlData(options: [.nodePreserveAll])
        var expected = baseline
        expected.replaceSubrange(index...index, with: [originalText.substring(to: offset), originalText.substring(from: offset)])
        guard same(try OOXMLDocumentXML(data: changed).paragraphTexts, expected) else {
            throw OOXMLPackageError.unsafeTextMapping
        }
        let data = try dataByUpdatingParts(updating: [Self.mainDocumentPath: changed])
        let witness = try OOXMLPackage(data: data).documentLayout().sections
        guard witness.count == 2, witness[0].endParagraphIndex == index,
              witness[1].startParagraphIndex == index + 1, witness[1].breakKind == .nextPage,
              witness.allSatisfy({ $0.pageLayout == layout.primaryPageLayout }) else {
            throw OOXMLPackageError.unsafeTextMapping
        }
        return .init(data: data, normalizedCaret: cut + 1)
    }
}

public enum OOXMLRemoveNextPageSectionBreakError: LocalizedError, Equatable {
    case unsupportedSections
    case protectedBoundary
    case inconsistentFollowingSection

    public var errorDescription: String? {
        switch self {
        case .unsupportedSections:
            "Удаление доступно для одного разрыва со следующей страницы между двумя обычными разделами."
        case .protectedBoundary:
            "Рядом с разрывом есть разметка, которую нельзя безопасно объединить. Документ не изменён."
        case .inconsistentFollowingSection:
            "Не удалось сохранить параметры или колонтитулы следующего раздела. Документ не изменён."
        }
    }
}

public struct OOXMLRemovedNextPageSectionBreak {
    public let data: Data
    public let normalizedCaret: Int
}

extension OOXMLPackage {
    /// Word removes the paragraph mark carrying the preceding section. The
    /// section setup comes from the right, independently of paragraph
    /// formatting or any surviving inline run properties.
    public func removingNextPageSectionBreak(atEditorUTF16Location boundary: Int,
                                              editorText: String) throws -> OOXMLRemovedNextPageSectionBreak {
        guard let source=parts[Self.mainDocumentPath] else {throw OOXMLPackageError.missingMainDocument}
        let unsupported=OOXMLRemoveNextPageSectionBreakError.unsupportedSections
        let protected=OOXMLRemoveNextPageSectionBreakError.protectedBoundary
        let inconsistent=OOXMLRemoveNextPageSectionBreakError.inconsistentFollowingSection
        let sections=try documentLayout().sections
        guard sections.count==2,sections[1].breakKind == .nextPage,
              sections.allSatisfy({$0.pageLayout.resolvedColumns.count==1}),
              try !headerFooterEvenAndOddEnabled(requireUnambiguous:true) else {throw unsupported}

        let document=try XMLDocument(data:source,options:[.nodePreserveAll,.nodeLoadExternalEntitiesNever])
        guard document.dtd==nil,let root=document.rootElement(),root.localName=="document",
              let word=root.uri,[WordprocessingML.namespace,WordprocessingML.strictNamespace].contains(word),
              let body=root.elements(forLocalName:"body",uri:word).first else {throw unsupported}
        let sectionNodes=try document.nodes(forXPath:"//*[local-name()='sectPr']").compactMap{$0 as? XMLElement}
        let paragraphs=try document.nodes(forXPath:"//*[local-name()='body']//*[local-name()='p']")
            .compactMap{$0 as? XMLElement}
        let index=sections[0].endParagraphIndex
        guard sectionNodes.count==2,paragraphs.indices.contains(index),paragraphs.indices.contains(index+1),
              sections[1].startParagraphIndex==index+1,
              let leftProperties=sectionNodes[0].parent as? XMLElement,leftProperties.localName=="pPr",
              leftProperties.uri==word,leftProperties.parent===paragraphs[index],
              sectionNodes.allSatisfy({$0.uri==word}),
              sectionNodes[1].parent===body,
              (body.children ?? []).compactMap({$0 as? XMLElement}).last===sectionNodes[1]
        else {throw unsupported}
        let left=paragraphs[index],right=paragraphs[index+1],preceding=sectionNodes[0],following=sectionNodes[1]
        guard left.uri==word,right.uri==word,left.parent===body,right.parent===body,
              (body.children ?? []).compactMap({$0 as? XMLElement}).first(where:{$0.index>left.index})===right
        else {throw protected}
        do {
            try SectionBreakXML.validateSection(preceding,word:word)
            try SectionBreakXML.validateSection(following,word:word)
        } catch {throw unsupported}
        let leftStyle=leftProperties.elements(forLocalName:"pStyle",uri:word).first.flatMap{
            Self.headerFooterWordAttribute($0,"val")
        }
        let rightStyle=right.elements(forLocalName:"pPr",uri:word).first?.elements(forLocalName:"pStyle",uri:word).first.flatMap{
            Self.headerFooterWordAttribute($0,"val")
        }

        let baseline=try OOXMLDocumentXML(data:source).paragraphTexts
        func same(_ a:[String],_ b:[String])->Bool {
            a.count==b.count && zip(a,b).allSatisfy{$0.utf16.elementsEqual($1.utf16)}
        }
        let projected=OOXMLDocumentXML.editorParagraphTexts(editorText)
        guard paragraphs.count==baseline.count,same(projected,baseline) else {throw OOXMLPackageError.unsafeTextMapping}
        guard baseline[index].isEmpty || baseline[index+1].isEmpty || leftStyle==rightStyle else {throw protected}
        let expectedBoundary=baseline.prefix(index+1).reduce(0){$0+$1.utf16.count+1}
        guard boundary==expectedBoundary else {throw protected}
        // A field begun before the seam must not gain a different result
        // paragraph by merging the boundary, even if its controls are elsewhere.
        var fieldDepth=0
        for child in (body.children ?? []).compactMap({$0 as? XMLElement}) where child.index<left.index {
            for field in try child.nodes(forXPath:".//*[local-name()='fldChar']").compactMap({$0 as? XMLElement}) {
                guard field.uri==word else {throw protected}
                switch Self.headerFooterWordAttribute(field,"fldCharType") {
                case "begin":fieldDepth+=1
                case "separate":guard fieldDepth>0 else {throw protected}
                case "end":guard fieldDepth>0 else {throw protected};fieldDepth-=1
                default:throw protected
                }
            }
        }
        guard fieldDepth==0 else {throw protected}

        let priorRefs=try validatedNextPageRemovalStories(in:preceding,word:word)
        let nextRefs=try validatedNextPageRemovalStories(in:following,word:word)
        let actualStories=try headerFooterCatalog().filter{$0.sectionID==1}
        func paths(_ content:[OOXMLHeaderFooterContent])->[String:String] {
            Dictionary(uniqueKeysWithValues:content.map{("\($0.region.rawValue)Reference:\($0.variant.rawValue)",$0.sourcePartPath)})
        }
        let effectiveBefore=priorRefs.merging(nextRefs){_,next in next}.mapValues(\.path)
        guard paths(actualStories)==effectiveBefore else {throw inconsistent}
        let defaultNames:Set<String>=["headerReference:default","footerReference:default"]
        let precedingDefaults=Set(priorRefs.keys).intersection(defaultNames)
        let followingDefaults=Set(nextRefs.keys).intersection(defaultNames)
        let inheritedDefaults=precedingDefaults.subtracting(followingDefaults)
        // Word keeps owned stories. When both defaults are linked, its
        // first-section result materializes their earlier references. With
        // the observed mixed configuration (linked header and an explicitly
        // blank owned footer), the missing header stays missing instead.
        // This was verified for both empty boundaries and a prose join.
        var wanted=nextRefs
        if !inheritedDefaults.isEmpty {
            let onlyDefaults=priorRefs.count==precedingDefaults.count && nextRefs.count==followingDefaults.count
            guard onlyDefaults else {throw unsupported}
            if followingDefaults.isEmpty {
                for key in inheritedDefaults.sorted() {
                    guard let prior=priorRefs[key],let reference=prior.node.copy() as? XMLElement else {throw inconsistent}
                    let position=(following.children ?? []).compactMap{$0 as? XMLElement}.first(where:{
                        $0.localName != "headerReference" && $0.localName != "footerReference"
                    })?.index ?? following.childCount
                    following.insertChild(reference,at:position)
                    wanted[key]=(reference,prior.path)
                }
            } else {
                guard followingDefaults==["footerReference:default"],
                      inheritedDefaults==["headerReference:default"],
                      let path=nextRefs["footerReference:default"]?.path,
                      let blank=parts[path],try SectionBreakXML.isExplicitBlankFooter(blank,word:word)
                else {throw unsupported}
            }
        }
        let wantedPaths=wanted.mapValues(\.path)
        try OOXMLDocumentXML.materializeLiteralSpaceNodes(in:document)
        preceding.detach()
        let leftRuns=try SectionBreakXML.mergeRuns(left,expecting:baseline[index],word:word)
        let rightRuns=try SectionBreakXML.mergeRuns(right,expecting:baseline[index+1],word:word)
        if baseline[index].isEmpty {
            // A bare boundary paragraph is not a paragraph style donor.
            let rightChildren=(right.children ?? []).compactMap{$0 as? XMLElement}
            let start=rightRuns.first?.index ?? rightChildren.last.map{$0.index+1} ?? 0
            for (i,node) in leftRuns.enumerated() {
                node.detach()
                right.insertChild(node,at:start+i)
            }
            left.detach()
        } else {
            // Native forward Delete retains the left paragraph's alignment,
            // indent and spacing, but the final paragraph mark is the right
            // one's. Runs themselves are moved without recreating formatting.
            let leftRunProperties=leftProperties.elements(forLocalName:"rPr",uri:word).first
            let rightMark=right.elements(forLocalName:"pPr",uri:word).first?.elements(forLocalName:"rPr",uri:word).first
            leftRunProperties?.detach()
            if let rightMark {
                rightMark.detach()
                leftProperties.addChild(rightMark)
            }
            for node in rightRuns {
                node.detach()
                left.addChild(node)
            }
            right.detach()
        }
        let changed=document.xmlData(options:[.nodePreserveAll])
        var expected=baseline
        expected.replaceSubrange(index...(index+1),with:[baseline[index]+baseline[index+1]])
        guard same(try OOXMLDocumentXML(data:changed).paragraphTexts,expected) else {
            throw OOXMLPackageError.unsafeTextMapping
        }
        let data=try dataByUpdatingParts(updating:[Self.mainDocumentPath:changed])
        let result=try OOXMLPackage(data:data)
        let finalLayout=try result.documentLayout()
        guard finalLayout.sections.count==1,finalLayout.primaryPageLayout==sections[1].pageLayout,
              try paths(result.headerFooterCatalog())==wantedPaths else {throw inconsistent}
        return .init(data:data,normalizedCaret:boundary-1)
    }
}

enum SectionBreakXML {
    static func element(_ name: String, word: String) throws -> XMLElement {
        try XMLElement(xmlString: "<w:\(name) xmlns:w=\"\(word)\"/>")
    }

    private static let protected = OOXMLNextPageSectionBreakError.protectedParagraph
    private static let unsupported = OOXMLNextPageSectionBreakError.unsupportedDocument
    private static let xmlNamespace = "http://www.w3.org/XML/1998/namespace"
    private static let word14 = "http://schemas.microsoft.com/office/word/2010/wordml"

    static func nodes(_ parent: XMLElement, word: String, allowed: Set<String>) throws -> [XMLElement] {
        try (parent.children ?? []).compactMap { node in
            if node.kind == .text, node.stringValue?.allSatisfy(\.isWhitespace) == true { return nil }
            guard let element = node as? XMLElement, element.uri == word,
                  let tag = element.localName, allowed.contains(tag) else { throw protected }
            return element
        }
    }

    static func validateSection(_ section: XMLElement, word: String) throws {
        let allowed: Set<String> = ["headerReference", "footerReference", "type", "pgSz", "pgMar",
                                    "pgNumType", "cols", "docGrid", "titlePg"]
        guard let props = try? nodes(section, word: word, allowed: allowed),
              (section.attributes ?? []).allSatisfy({
                  $0.uri == word && ["rsidR", "rsidSect", "rsidRPr"].contains($0.localName ?? "")
              }),
              props.allSatisfy({ $0.childCount == 0 }),
              OOXMLPackage.supportsPlainArabicPageNumber(section) else { throw unsupported }
        var unique = Set<String>()
        for prop in props {
            guard let tag = prop.localName else { throw unsupported }
            let value = OOXMLPackage.headerFooterWordAttribute(prop, "val")
            if tag == "titlePg", !["0", "false", "off"].contains(value ?? "") { throw unsupported }
            if tag == "type", value != "nextPage" { throw unsupported }
            if tag == "cols", let count = OOXMLPackage.headerFooterWordAttribute(prop, "num"), count != "1" {
                throw unsupported
            }
            if tag == "headerReference" || tag == "footerReference" {
                guard let variant = OOXMLPackage.headerFooterWordAttribute(prop, "type"),
                      ["default", "first", "even"].contains(variant), unique.insert(tag + ":" + variant).inserted
                else { throw unsupported }
            } else if !unique.insert(tag).inserted { throw unsupported }
        }
    }

    private static func checkRunProperties(_ element: XMLElement, word: String) throws {
        let known: Set<String> = ["rStyle", "rFonts", "b", "bCs", "i", "iCs", "caps",
                                  "smallCaps", "strike", "dstrike", "color", "sz", "szCs",
                                  "u", "highlight", "lang", "spacing", "kern", "vertAlign", "noProof"]
        let properties = try nodes(element, word: word, allowed: known)
        guard Set(properties.compactMap(\.localName)).count == properties.count,
              properties.allSatisfy({ $0.childCount == 0 }) else { throw protected }
    }

    private static func checkParagraphProperties(_ element: XMLElement, word: String) throws {
        let known: Set<String> = ["pStyle", "keepNext", "keepLines", "widowControl", "spacing",
                                  "tabs", "ind", "jc", "contextualSpacing", "pageBreakBefore", "rPr"]
        let properties = try nodes(element, word: word, allowed: known)
        guard Set(properties.compactMap(\.localName)).count == properties.count else { throw protected }
        for property in properties {
            if property.localName == "rPr" { try checkRunProperties(property, word: word) }
            else if property.localName == "tabs" {
                // AppKit puts default tab stops in otherwise ordinary drafts.
                // Keep the property exactly; this does not accept a literal
                // w:tab token or move/split any opaque run.
                let tabs = try nodes(property, word: word, allowed: ["tab"])
                guard tabs.allSatisfy({ tab in
                    tab.childCount == 0 && (tab.attributes ?? []).allSatisfy {
                        $0.uri == word && ["val", "leader", "pos"].contains($0.localName ?? "")
                    }
                }) else { throw protected }
            } else if property.childCount != 0 { throw protected }
            if property.localName == "pageBreakBefore",
               !["0", "false", "off"].contains(OOXMLPackage.headerFooterWordAttribute(property, "val") ?? "") {
                throw protected
            }
        }
    }

    static func isExplicitBlankFooter(_ data:Data,word:String) throws -> Bool {
        let doc=try XMLDocument(data:data,options:[.nodePreserveAll,.nodeLoadExternalEntitiesNever])
        guard doc.dtd==nil,let root=doc.rootElement(),root.uri==word,root.localName=="ftr",
              let paragraphs=try? nodes(root,word:word,allowed:["p"]),paragraphs.count==1,
              let content=try? nodes(paragraphs[0],word:word,allowed:["pPr","r"]),
              content.filter({$0.localName=="pPr"}).count<=1 else {return false}
        for child in content {
            if child.localName=="pPr" {
                guard let props=try? nodes(child,word:word,allowed:["pStyle","spacing","jc","ind","widowControl","rPr"]),
                      props.allSatisfy({$0.localName=="rPr" || $0.childCount==0}) else {return false}
                for mark in props where mark.localName=="rPr" {
                    do {try checkRunProperties(mark,word:word)} catch {return false}
                }
            } else {
                guard let run=try? nodes(child,word:word,allowed:["rPr","t"]) else {return false}
                for leaf in run {
                    if leaf.localName=="rPr" {
                        do {try checkRunProperties(leaf,word:word)} catch {return false}
                    } else if !(leaf.children ?? []).allSatisfy({$0.kind == .text})
                                || !OOXMLDocumentXML.literalWordText(in:leaf).isEmpty {return false}
                }
            }
        }
        return true
    }

    static func mergeRuns(_ paragraph:XMLElement,expecting literal:String,word:String) throws -> [XMLElement] {
        let propertiesError=OOXMLRemoveNextPageSectionBreakError.protectedBoundary
        let pieces:[XMLElement]
        do {pieces=try nodes(paragraph,word:word,allowed:["pPr","r"])}
        catch {throw propertiesError}
        guard pieces.dropFirst().allSatisfy({$0.localName != "pPr"}),
              (paragraph.attributes ?? []).allSatisfy({
                  ($0.uri==word && ($0.localName ?? "").hasPrefix("rsid"))
                  || ($0.uri==word14 && ["paraId","textId"].contains($0.localName ?? ""))
              }) else {throw propertiesError}
        do {
            if let properties=pieces.first,properties.localName=="pPr" {try checkParagraphProperties(properties,word:word)}
            let runs=pieces.filter{$0.localName=="r"}
            var text=""
            for run in runs {
                let children=try nodes(run,word:word,allowed:["rPr","t"])
                guard children.dropFirst().allSatisfy({$0.localName != "rPr"}),
                      (run.attributes ?? []).allSatisfy({$0.uri==word && ($0.localName ?? "").hasPrefix("rsid")})
                else {throw propertiesError}
                if let p=children.first,p.localName=="rPr" {try checkRunProperties(p,word:word)}
                for leaf in children where leaf.localName=="t" {
                    guard (leaf.children ?? []).allSatisfy({$0.kind == .text}),
                          (leaf.attributes ?? []).allSatisfy({
                              $0.localName=="space" && ($0.uri==xmlNamespace || $0.name=="xml:space")
                          }) else {throw propertiesError}
                    let value=OOXMLDocumentXML.literalWordText(in:leaf)
                    guard !value.unicodeScalars.contains(where:{
                        CharacterSet.newlines.contains($0) || $0.value<0x20 || $0.value==0xfffc
                    }) else {throw propertiesError}
                    text+=value
                }
            }
            guard text.utf16.elementsEqual(literal.utf16) else {throw propertiesError}
            return runs
        } catch {throw propertiesError}
    }

    static func split(_ paragraph: XMLElement, at offset: Int, literal: NSString, word: String,
                      acceptingToken: ((XMLElement) -> String?)? = nil)
        throws -> (left: XMLElement, right: XMLElement) {
        guard !PenaltyML.protectsSeam(paragraph) else { throw OOXMLPenaltyCalculationError.protectedDestination }
        let pieces = try nodes(paragraph, word: word, allowed: ["pPr", "r"])
        guard let parent = paragraph.parent as? XMLElement,
              pieces.dropFirst().allSatisfy({ $0.localName != "pPr" }),
              (paragraph.attributes ?? []).allSatisfy({
                  ($0.uri == word && ($0.localName ?? "").hasPrefix("rsid"))
                    || ($0.uri == word14 && ["paraId", "textId"].contains($0.localName ?? ""))
              }) else { throw protected }
        let properties = pieces.first.flatMap { $0.localName == "pPr" ? $0 : nil }
        if let properties { try checkParagraphProperties(properties, word: word) }

        struct Run {
            let node: XMLElement
            let style: XMLElement?
            let leaves: [(node: XMLElement, value: String)]
            let text: String
        }
        let allowed: Set<String> = acceptingToken == nil ? ["rPr", "t"] : ["rPr", "t", "drawing", "tab", "br", "cr"]
        var runs: [Run] = []
        for run in pieces where run.localName == "r" {
            let children = try nodes(run, word: word, allowed: allowed)
            guard children.dropFirst().allSatisfy({ $0.localName != "rPr" }),
                  (run.attributes ?? []).allSatisfy({ $0.uri == word && ($0.localName ?? "").hasPrefix("rsid") })
            else { throw protected }
            let style = children.first.flatMap { $0.localName == "rPr" ? $0 : nil }
            if let style { try checkRunProperties(style, word: word) }
            let leaves = try children.filter { $0.localName != "rPr" }.map { leaf -> (node: XMLElement, value: String) in
                if leaf.localName != "t" {
                    guard let token = acceptingToken?(leaf), token.utf16.count == 1 else { throw protected }
                    return (leaf, token)
                }
                guard (leaf.children ?? []).allSatisfy({ $0.kind == .text }),
                      (leaf.attributes ?? []).allSatisfy({
                          $0.localName == "space" && ($0.uri == xmlNamespace || $0.name == "xml:space")
                      }) else { throw protected }
                let text = OOXMLDocumentXML.literalWordText(in: leaf)
                guard !text.unicodeScalars.contains(where: {
                    CharacterSet.newlines.contains($0) || $0.value < 0x20 || $0.value == 0xFFFC
                }) else { throw protected }
                return (leaf, text)
            }
            runs.append(.init(node: run, style: style, leaves: leaves, text: leaves.map(\.value).joined()))
        }
        guard runs.map(\.text).joined().utf16.elementsEqual((literal as String).utf16) else {
            throw OOXMLPackageError.unsafeTextMapping
        }
        let fresh = try element("p", word: word)
        if let copied = properties?.copy() as? XMLElement { fresh.addChild(copied) }
        // Preserve the entire original paragraph on its surviving side at
        // boundaries. A new empty paragraph never duplicates w14 IDs.
        if offset == 0 {
            parent.insertChild(fresh, at: paragraph.index)
            return (fresh, paragraph)
        }
        parent.insertChild(fresh, at: paragraph.index + 1)
        if offset == literal.length { return (paragraph, fresh) }

        var cursor = 0
        for run in runs {
            let end = cursor + run.text.utf16.count
            if cursor >= offset {
                run.node.detach()
                fresh.addChild(run.node)
            } else if end > offset {
                let remainder = try element("r", word: word)
                remainder.attributes = run.node.attributes?.compactMap { $0.copy() as? XMLNode }
                if let style = run.style?.copy() as? XMLElement { remainder.addChild(style) }
                var leafStart = cursor
                for (leaf, raw) in run.leaves {
                    let value = raw as NSString
                    let leafEnd = leafStart + value.length
                    if leafStart >= offset {
                        leaf.detach()
                        remainder.addChild(leaf)
                    } else if leafEnd > offset {
                        guard leaf.localName == "t" else { throw protected }
                        let head = value.substring(to: offset - leafStart)
                        let tail = value.substring(from: offset - leafStart)
                        let left = try newText(head, word: word)
                        let right = try newText(tail, word: word)
                        run.node.replaceChild(at: leaf.index, with: left)
                        remainder.addChild(right)
                    }
                    leafStart = leafEnd
                }
                fresh.addChild(remainder)
            }
            cursor = end
        }
        return (paragraph, fresh)
    }

    private static func newText(_ value: String, word: String) throws -> XMLElement {
        let leaf = try element("t", word: word)
        if let space = XMLNode.attribute(withName: "xml:space", stringValue: "preserve") as? XMLNode {
            leaf.addAttribute(space)
        }
        leaf.stringValue = value
        return leaf
    }
}
#endif
