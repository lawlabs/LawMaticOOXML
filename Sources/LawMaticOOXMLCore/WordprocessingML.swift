package enum WordprocessingML {
    package static let namespace = "http://schemas.openxmlformats.org/wordprocessingml/2006/main"
    package static let strictNamespace = "http://purl.oclc.org/ooxml/wordprocessingml/main"

    /// Escapes an XML 1.0 value. XML attributes normalize literal whitespace.
    package static func escape(_ value: String, attribute: Bool = false) -> String {
        var result = ""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 0x26: result.append("&amp;")
            case 0x3C: result.append("&lt;")
            case 0x3E: result.append("&gt;")
            case 0x22 where attribute: result.append("&quot;")
            case 0x09 where attribute: result.append("&#9;")
            case 0x0A where attribute: result.append("&#10;")
            case 0x0D: result.append("&#13;")
            case 0x09, 0x0A, 0x20...0xD7FF, 0xE000...0xFFFD, 0x10000...0x10FFFF:
                result.unicodeScalars.append(scalar)
            default:
                continue
            }
        }
        return result
    }
}
