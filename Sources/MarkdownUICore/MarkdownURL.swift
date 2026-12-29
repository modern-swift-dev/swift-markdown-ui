import Foundation

package extension URL {
    /// Creates a URL from a Markdown link destination or image source.
    init?(markdownDestination destination: String, relativeTo baseURL: URL?) {
        self.init(string: destination.encodingInvalidURLCharacters, relativeTo: baseURL)
    }
}

package extension String {
    /// A Markdown link destination or image source in which characters that a URL can't contain are percent-encoded.
    ///
    /// Valid percent escapes stay as they are, as in the HTML that CommonMark specifies. `URL(string:)` would
    /// encode their `%` again if the same URL component also has a character that needs encoding. A host isn't
    /// percent-encoded, so `URL(string:)` still encodes international ones its own way.
    var encodingInvalidURLCharacters: String {
        // An image source can hold a whole image, which rarely needs encoding.
        var text = self
        if text.withUTF8({ bytes in bytes.indices.allSatisfy { bytes.isValidInURL(at: $0) } }) {
            return self
        }
        let host = self.urlHost
        let end = self[host.endIndex...]
        let fragment = end.utf8.firstIndex(of: UInt8(ascii: "#"))
        let encoded = Self.encodingInvalidCharacters(self[..<host.startIndex]) + host
            + Self.encodingInvalidCharacters(end[..<(fragment ?? end.endIndex)])
        guard let fragment else {
            return encoded
        }
        return encoded + "#" + Self.encodingInvalidCharacters(end[self.utf8.index(after: fragment)...])
    }

    /// The host and port, or an empty string at the start if there is no host.
    private var urlHost: Substring {
        var rest = self.utf8[...]
        if let colon = rest.firstIndex(of: UInt8(ascii: ":")), rest[..<colon].allSatisfy(\.isURLSchemeCharacter) {
            rest = rest[rest.index(after: colon)...]
        }
        guard rest.starts(with: "//".utf8) else {
            return self[..<self.startIndex]
        }
        let authority = rest.dropFirst(2).prefix { !"/?#".utf8.contains($0) }
        let start = authority.lastIndex(of: UInt8(ascii: "@")).map(authority.index(after:)) ?? authority.startIndex
        return self[start ..< authority.endIndex]
    }

    private static func encodingInvalidCharacters(_ text: Substring) -> String {
        var text = text
        return text.withUTF8 { bytes in
            bytes.indices.reduce(into: "") { result, index in
                if bytes.isValidInURL(at: index) {
                    result.unicodeScalars.append(UnicodeScalar(bytes[index]))
                } else {
                    result += String(format: "%%%02X", bytes[index])
                }
            }
        }
    }
}

private extension UnsafeBufferPointer<UInt8> {
    /// Whether a UTF-8 byte is valid in a URL's path, query or fragment, on its own or as the start of a percent escape.
    func isValidInURL(at index: Int) -> Bool {
        self[index].isURLCharacter
            || self[index] == UInt8(ascii: "%") && index + 2 < self.count && self[index + 1].isHexDigit && self[index + 2].isHexDigit
    }
}

private extension UInt8 {
    var isLetterOrDigit: Bool {
        switch self {
            case UInt8(ascii: "a") ... UInt8(ascii: "z"),
                 UInt8(ascii: "A") ... UInt8(ascii: "Z"),
                 UInt8(ascii: "0") ... UInt8(ascii: "9"):
                true
            default:
                false
        }
    }

    var isHexDigit: Bool {
        switch self {
            case UInt8(ascii: "a") ... UInt8(ascii: "f"),
                 UInt8(ascii: "A") ... UInt8(ascii: "F"),
                 UInt8(ascii: "0") ... UInt8(ascii: "9"):
                true
            default:
                false
        }
    }

    var isURLSchemeCharacter: Bool {
        self.isLetterOrDigit || "+-.".utf8.contains(self)
    }

    /// Whether a URL's path, query and fragment can contain the ASCII character without encoding it.
    var isURLCharacter: Bool {
        self.isLetterOrDigit || "-._~:/?@!$&'()*+,;=".utf8.contains(self)
    }
}
