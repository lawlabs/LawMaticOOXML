import Foundation

/// Текст абзаца, сшитый из всех его `w:t`, с картой обратно в эти элементы.
///
/// Word свободно рвёт строку на несколько run'ов — из-за проверки орфографии, языка,
/// правок. Поэтому `{{кворум}}` в файле легко оказывается разложенным на `{{кво` и `рум}}`.
/// Сшивка решает это, а правка возвращается только в те слоты, которых коснулись, —
/// так жирный, курсив и выравнивание в абзаце остаются на месте.
struct TextSlots {
    struct Edit {
        let start: Int
        let end: Int
        let replacement: String
    }

    private let elements: [XMLElement]
    private var texts: [String]
    let joined: String

    init(paragraph: XMLElement) {
        var found: [XMLElement] = []
        Self.collect(from: paragraph, into: &found, isRoot: true)
        elements = found
        texts = found.map { $0.stringValue ?? "" }
        joined = texts.joined()
    }

    private static func collect(from element: XMLElement, into found: inout [XMLElement], isRoot: Bool) {
        for child in element.children ?? [] {
            guard let child = child as? XMLElement else { continue }
            // Во вложенный абзац (надпись, вставленный блок) не спускаемся: у него свой текст.
            if child.localName == "p", !isRoot { continue }
            if child.localName == "t" {
                found.append(child)
            } else {
                collect(from: child, into: &found, isRoot: false)
            }
        }
    }

    func edit(_ range: Range<String.Index>, with replacement: String) -> Edit {
        Edit(
            start: joined.distance(from: joined.startIndex, to: range.lowerBound),
            end: joined.distance(from: joined.startIndex, to: range.upperBound),
            replacement: replacement
        )
    }

    mutating func apply(_ edits: [Edit]) {
        guard !edits.isEmpty else { return }
        let ordered = edits.sorted { $0.start < $1.start }
        let characters = Array(joined)

        var offset = 0
        for (slotIndex, text) in texts.enumerated() {
            let start = offset
            let end = offset + text.count
            offset = end

            let touching = ordered.filter { $0.start < end && $0.end > start || ($0.start == $0.end && $0.start >= start && $0.start < end) }
            guard !touching.isEmpty else { continue }

            var buffer = ""
            var position = start
            for edit in touching {
                if edit.start > position {
                    buffer += String(characters[position..<min(edit.start, end)])
                }
                if edit.start >= start && edit.start < end || (edit.start == start) {
                    buffer += edit.replacement
                }
                position = max(position, min(edit.end, end))
            }
            if position < end {
                buffer += String(characters[position..<end])
            }
            texts[slotIndex] = buffer
            elements[slotIndex].stringValue = buffer
            preserveSpace(elements[slotIndex])
        }
    }

    /// Без `xml:space="preserve"` Word срежет ведущие и хвостовые пробелы,
    /// а после вырезанного тега они часто как раз и остаются.
    private func preserveSpace(_ element: XMLElement) {
        if element.attribute(forName: "xml:space") != nil { return }
        if let attribute = XMLNode.attribute(withName: "xml:space", stringValue: "preserve") as? XMLNode {
            element.addAttribute(attribute)
        }
    }
}
