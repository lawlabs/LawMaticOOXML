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

    private let elements: [TemplateXMLElement]
    private var texts: [String]
    let joined: String

    init(paragraph: TemplateXMLElement) {
        var found: [TemplateXMLElement] = []
        Self.collect(from: paragraph, into: &found)
        elements = found
        texts = found.map(\.text)
        joined = texts.joined()
    }

    private static func collect(from element: TemplateXMLElement, into found: inout [TemplateXMLElement]) {
        for child in element.children {
            guard let child = child.element else { continue }
            // Во вложенный абзац (надпись, вставленный блок) не спускаемся: у него свой текст.
            if child.wordName == "p" { continue }
            if child.wordName == "t" {
                found.append(child)
            } else {
                collect(from: child, into: &found)
            }
        }
    }

    func edit(_ range: Range<String.Index>, with replacement: String) -> Edit {
        Edit(
            start: range.lowerBound.utf16Offset(in: joined),
            end: range.upperBound.utf16Offset(in: joined),
            replacement: replacement
        )
    }

    mutating func apply(_ edits: [Edit]) {
        guard !edits.isEmpty else { return }
        let ordered = edits.sorted { $0.start < $1.start }
        let units = Array(joined.utf16)

        var offset = 0
        for (slotIndex, text) in texts.enumerated() {
            let start = offset
            let end = offset + text.utf16.count
            offset = end

            let touching = ordered.filter { $0.start < end && $0.end > start || ($0.start == $0.end && $0.start >= start && $0.start < end) }
            guard !touching.isEmpty else { continue }

            var buffer = ""
            var position = start
            for edit in touching {
                if edit.start > position {
                    buffer += String(decoding: units[position..<min(edit.start, end)], as: UTF16.self)
                }
                if edit.start >= start && edit.start < end {
                    buffer += edit.replacement
                }
                position = max(position, min(edit.end, end))
            }
            if position < end {
                buffer += String(decoding: units[position..<end], as: UTF16.self)
            }
            texts[slotIndex] = buffer
            elements[slotIndex].children = [.text(buffer)]
            elements[slotIndex].attributes["xml:space"] = "preserve"
        }
    }
}
