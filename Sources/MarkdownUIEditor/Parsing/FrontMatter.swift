import Foundation

extension String {
    /// This text with a newline at the end of every line, which is how cmark reads it.
    var normalizingLineEndings: String {
        utf8.contains(UInt8(ascii: "\r")) ? replacing("\r\n", with: "\n").replacing("\r", with: "\n") : self
    }

    /// Separates the YAML front matter at the start of a file from the Markdown after it.
    var separatingFrontMatter: (frontMatter: String?, markdown: Substring) {
        guard utf8.starts(with: "---".utf8) else {
            return (nil, self[...])
        }
        let lines = linesWithEndings
        guard lines[0].isFrontMatterDelimiter, lines.count > 1, !lines[1].isBlank,
              let end = lines.indices.dropFirst().first(where: { lines[$0].isFrontMatterDelimiter || lines[$0].trimmed == "..." }),
              lines[1].isFrontMatterDelimiter || lines[1 ..< end].contains(where: \.isFrontMatterEntry) else {
            return (nil, self[...])
        }
        let frontMatter = String(self[..<lines[end].endIndex])
        return (frontMatter.endingLine, self[lines[end].endIndex...])
    }

    /// The lines, each with the newline that ends it.
    var linesWithEndings: [Substring] {
        var lines: [Substring] = []
        var rest = utf8[...]
        while let newline = rest.firstIndex(of: UInt8(ascii: "\n")) {
            lines.append(Substring(rest[...newline]))
            rest = rest[newline...].dropFirst()
        }
        if !rest.isEmpty {
            lines.append(Substring(rest))
        }
        return lines
    }

    var endingLine: String {
        utf8.last == UInt8(ascii: "\n") ? self : self + "\n"
    }
}

extension StringProtocol {
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isBlank: Bool {
        utf8.allSatisfy(\.isMarkdownSpace)
    }
}

extension UInt8 {
    var isMarkdownSpace: Bool {
        self == UInt8(ascii: " ") || self == UInt8(ascii: "\t") || self == UInt8(ascii: "\n")
    }
}

private extension Substring {
    var isFrontMatterDelimiter: Bool {
        utf8.starts(with: "---".utf8) && utf8.dropFirst(3).allSatisfy(\.isMarkdownSpace)
    }

    /// Whether this line has a YAML key at the top level.
    var isFrontMatterEntry: Bool {
        guard let first = utf8.first, !first.isMarkdownSpace, first != UInt8(ascii: "#"),
              let colon = utf8.firstIndex(of: UInt8(ascii: ":")) else {
            return false
        }
        return utf8[colon...].dropFirst().first?.isMarkdownSpace != false
    }
}
