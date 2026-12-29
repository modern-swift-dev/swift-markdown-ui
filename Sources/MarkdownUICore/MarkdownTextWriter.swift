/// Writes text so that none of it is read as Markdown.
struct MarkdownTextWriter {
    let text: String
    var startsLine = false
    /// Whether the text is a whole line below another line of the same paragraph.
    var followsLine = false
    /// Whether the first or last character is written as a character reference.
    var encodesStart = false
    var encodesEnd = false
    var escapesAddresses = false
    var followsBracket = false
    var precedesBracket = false
    /// Whether the text comes after a footnote reference, such as `[^1]`, and whether that starts the line.
    var followsReference = false
    var followsReferenceAtLineStart = false

    func write(to output: inout String) {
        let bytes = text.utf8
        var start = text.startIndex
        var end = text.endIndex
        if encodesStart, let first = text.unicodeScalars.first {
            output += first.characterReference
            text.unicodeScalars.formIndex(after: &start)
        }
        if encodesEnd, start < end {
            text.unicodeScalars.formIndex(before: &end)
        }
        // Digits at the start of a line can make a list marker with what follows.
        let digitsEnd = startsLine && !encodesStart ? bytes.firstIndex { !$0.isASCIIDigit } : nil
        let isTableDelimiterRow = followsLine && bytes.contains(UInt8(ascii: "-")) && bytes.allSatisfy { "|:- ".utf8.contains($0) }
        var emailRun = EmailRun(end: start, lastPeriod: nil)
        var copied = start
        var index = start
        while index < end {
            let byte = bytes[index]
            let next = bytes.index(after: index)
            let isFirst = index == text.startIndex
            let needsEscape: Bool
            switch byte {
                case UInt8(ascii: "*"),
                     UInt8(ascii: "_"),
                     UInt8(ascii: "["),
                     UInt8(ascii: "]"),
                     UInt8(ascii: "#"),
                     UInt8(ascii: "<"),
                     UInt8(ascii: ">"),
                     UInt8(ascii: "\\"),
                     UInt8(ascii: "`"),
                     UInt8(ascii: "~"),
                     UInt8(ascii: "!"):
                    needsEscape = true
                case UInt8(ascii: "&"):
                    needsEscape = next < bytes.endIndex && bytes[next].isASCIILetter
                case UInt8(ascii: "-"),
                     UInt8(ascii: "+"),
                     UInt8(ascii: "="):
                    needsEscape = isFirst && startsLine
                case UInt8(ascii: "."),
                     UInt8(ascii: ")"):
                    let endsListMarker = index == digitsEnd && !isFirst && (next == bytes.endIndex || bytes[next] <= UInt8(ascii: " "))
                    needsEscape = endsListMarker || (escapesAddresses && byte == UInt8(ascii: ".") && endsWebPrefix(at: index))
                case UInt8(ascii: "("):
                    needsEscape = isFirst && followsReference
                case UInt8(ascii: "|"):
                    needsEscape = isFirst && isTableDelimiterRow
                case UInt8(ascii: ":"):
                    needsEscape = (isFirst && (isTableDelimiterRow || followsReferenceAtLineStart)) || (escapesAddresses && endsScheme(at: index))
                case UInt8(ascii: "@"):
                    needsEscape = escapesAddresses && separatesEmailParts(at: index, in: &emailRun)
                case UInt8(ascii: "^"):
                    // A caret next to a bracket would be read as syntax.
                    needsEscape = (isFirst && followsBracket) || (next == bytes.endIndex && precedesBracket)
                case 0 ..< 0x20:
                    output += text[copied ..< index]
                    output += Unicode.Scalar(byte).characterReference
                    copied = next
                    needsEscape = false
                default:
                    needsEscape = false
            }
            if needsEscape {
                output += text[copied ..< index]
                output += "\\"
                copied = index
            }
            index = next
        }
        output += text[copied ..< end]
        if encodesEnd, end < text.endIndex, end >= start {
            output += text.unicodeScalars[end].characterReference
        }
    }

    /// Whether the period at `index` belongs to a "www." that the parser would make a link.
    private func endsWebPrefix(at index: String.Index) -> Bool {
        let prefix = text.utf8[..<index]
        guard prefix.suffix(3).elementsEqual("www".utf8) else {
            return false
        }
        // The parser requires a space or punctuation before it.
        return text.unicodeScalars[..<prefix.dropLast(3).endIndex].last.map { $0.properties.isAlphabetic || $0.properties.numericType != nil } != true
    }

    /// Whether the colon at `index` belongs to an address that the parser would make a link.
    private func endsScheme(at index: String.Index) -> Bool {
        guard text.utf8[index...].starts(with: "://".utf8) else {
            return false
        }
        // Letters before the scheme don't matter, because they could be written as character references.
        let end = text.utf8[..<index].suffix(5).map { $0 | 0x20 }
        return ["http", "https", "ftp"].contains { end.suffix($0.utf8.count).elementsEqual($0.utf8) }
    }

    /// Characters that can all be part of one e-mail address.
    private struct EmailRun {
        var end: String.Index
        var lastPeriod: String.Index?
    }

    /// Whether the at sign at `index` belongs to an e-mail address that the parser would make a link.
    ///
    /// `run` keeps the search from starting again at every at sign of the same run.
    private func separatesEmailParts(at index: String.Index, in run: inout EmailRun) -> Bool {
        let bytes = text.utf8
        guard index > bytes.startIndex, bytes[bytes.index(before: index)].isEmailCharacter else {
            return false
        }
        if run.end <= index {
            let rest = bytes[index...]
            run.end = rest.firstIndex { !$0.isEmailCharacter && $0 != UInt8(ascii: "@") } ?? rest.endIndex
            run.lastPeriod = rest[..<run.end].lastIndex(of: UInt8(ascii: "."))
        }
        return run.lastPeriod.map { $0 > index } ?? false
    }
}

private extension UInt8 {
    var isEmailCharacter: Bool {
        isASCIIAlphanumeric || "._-+".utf8.contains(self)
    }
}

private extension Unicode.Scalar {
    var characterReference: String {
        "&#\(value);"
    }
}

extension String {
    var joiningLines: String {
        guard utf8.contains(where: \.endsMarkdownLine) else {
            return self
        }
        return replacing("\r\n", with: " ").replacing("\n", with: " ").replacing("\r", with: " ")
    }

    var asCodeSpan: String {
        let backtick = UInt8(ascii: "`")
        let space = UInt8(ascii: " ")
        guard utf8.contains(backtick) || (utf8.first == space && utf8.last == space) else {
            return "`\(self)`"
        }
        let runs = Set(utf8.split { $0 != backtick }.map(\.count))
        let fence = String(repeating: "`", count: (1...).first { !runs.contains($0) } ?? 1)
        // The parser strips one space from both ends, unless the code is only spaces.
        let isStripped = utf8.first == space && utf8.last == space && !utf8.allSatisfy { $0 == space }
        let padding = utf8.first == backtick || utf8.last == backtick || isStripped ? " " : ""
        return fence + padding + self + padding + fence
    }

    /// Escapes a value that the parser unescapes, such as a link title.
    ///
    /// Backslashes before the characters in `escaping` and character references are kept as text,
    /// and control characters become character references.
    func escaped(_ escaping: String) -> String {
        var output = ""
        var copied = startIndex
        for index in utf8.indices {
            let byte = utf8[index]
            if byte == UInt8(ascii: "&"), utf8[index...].startsWithCharacterReference {
                output += self[copied ..< index] + "&amp;"
            } else if byte < 0x20 {
                output += self[copied ..< index] + Unicode.Scalar(byte).characterReference
            } else if escaping.utf8.contains(byte) {
                output += self[copied ..< index] + "\\"
                copied = index
                continue
            } else {
                continue
            }
            copied = utf8.index(after: index)
        }
        return output + self[copied...]
    }
}

extension Substring.UTF8View {
    /// Whether this starts with a character reference, such as `&amp;` or `&#38;`.
    var startsWithCharacterReference: Bool {
        var rest = dropFirst()
        var isPart: (UInt8) -> Bool = \.isASCIIAlphanumeric
        if rest.first == UInt8(ascii: "#") {
            rest = rest.dropFirst()
            if let first = rest.first, first | 0x20 == UInt8(ascii: "x") {
                rest = rest.dropFirst()
            } else {
                isPart = \.isASCIIDigit
            }
        } else if rest.first?.isASCIILetter != true {
            return false
        }
        let name = rest.prefix(while: isPart)
        return !name.isEmpty && rest[name.endIndex...].first == UInt8(ascii: ";")
    }
}
