internal import cmark_gfm
internal import MarkdownUICore

/// A link definition, such as `[label]: address "title"`.
struct LinkDefinition {
    /// The definition as it was written, without the indentation of the block it's in.
    let source: String
    let lineCount: Int
    let label: String
    /// Where links to the label go, or nil if nothing can link to it.
    let target: (url: String, title: String)?

    /// The definitions that a paragraph with these lines starts with, up to one that starts on an excluded line.
    static func definitions(in paragraph: [Substring], excludingLines excludedLines: Set<Int>) -> [LinkDefinition] {
        var definitions: [LinkDefinition] = []
        var rest = paragraph[...]
        while !excludedLines.contains(rest.startIndex), let count = lineCount(of: rest) {
            let source = rest.prefix(count).joined().endingLine
            definitions.append(LinkDefinition(source: source.droppingCodeIndentation, lineCount: count))
            rest = rest.dropFirst(count)
        }
        return definitions
    }

    private init(source: String, lineCount: Int) {
        self.source = source
        self.lineCount = lineCount
        var isEscaped = false
        let text = source.utf8.drop { $0 != UInt8(ascii: "[") }.dropFirst()
        let label = text.prefix { byte in
            defer { isEscaped = byte == UInt8(ascii: "\\") && !isEscaped }
            return byte != UInt8(ascii: "]") || isEscaped
        }
        self.label = String(Substring(label)).replacing("\n", with: " ")
        target = MarkdownCMark.withDocument("\(source)\n[\(self.label)]") { document in
            guard let link = cmark_node_first_child(document).flatMap(cmark_node_first_child), cmark_node_get_type(link) == CMARK_NODE_LINK else {
                return nil
            }
            return (link.url, link.title)
        } ?? nil
    }

    /// Longer definitions aren't recognized, which limits the work for text that resembles one.
    private static let maximumLineCount = 100

    /// The number of lines in the definition that starts the paragraph, or nil if there is none.
    private static func lineCount(of paragraph: ArraySlice<Substring>) -> Int? {
        var source = ""
        var count: Int?
        for (index, line) in paragraph.prefix(maximumLineCount).enumerated() {
            let text = line.utf8.drop(while: \.isMarkdownSpace)
            if index == count, let first = text.first, !"\"'(".utf8.contains(first) {
                break
            }
            source += Substring(text)
            guard source.isLinkDefinition else {
                continue
            }
            if let quote = titleQuoteAfterBackslash(in: source) {
                switch end(ofTitleWith: quote, in: paragraph.dropFirst(index + 1)) {
                    case .sameLine: return index + 1
                    case let .laterLine(lineCount): return index + 1 + lineCount
                    // Without the title, the definition ends where its address does.
                    case .none: return count
                }
            }
            let hasTitleBelow = count != nil
            count = index + 1
            if hasTitleBelow {
                break
            }
            // The title can still follow on the next lines.
        }
        return count
    }

    /// The quote that ends a definition's title, if there is a backslash before it.
    private static func titleQuoteAfterBackslash(in source: String) -> UInt8? {
        let end = source.utf8.reversed().drop(while: \.isMarkdownSpace).prefix(2)
        guard let quote = end.first, "\"')".utf8.contains(quote), end.last == UInt8(ascii: "\\"),
              LinkDefinition(source: source, lineCount: 1).target?.title.isEmpty == false else {
            return nil
        }
        return quote
    }

    private enum TitleEnd {
        case sameLine
        /// The title ends on one of the lines below, which is the last of this many.
        case laterLine(Int)
        /// More text follows the title, so it isn't one.
        case none
    }

    /// Finds the end of a title that has a quote after a backslash.
    ///
    /// That quote is part of the title if there is another one below, and ends the title if not.
    private static func end(ofTitleWith quote: UInt8, in lines: ArraySlice<Substring>) -> TitleEnd {
        var end = TitleEnd.sameLine
        for (index, line) in lines.enumerated() {
            var previous: UInt8?
            for position in line.utf8.indices {
                let byte = line.utf8[position]
                let isEscaped = previous == UInt8(ascii: "\\")
                previous = byte
                if byte == quote {
                    end = line.utf8[position...].dropFirst().allSatisfy(\.isMarkdownSpace) ? .laterLine(index + 1) : .none
                    if !isEscaped {
                        return end
                    }
                } else if quote == UInt8(ascii: ")"), byte == UInt8(ascii: "("), !isEscaped {
                    return end
                }
            }
        }
        return end
    }
}

private extension String {
    /// This text without an indentation that only the line above keeps from starting a code block.
    var droppingCodeIndentation: String {
        let indentation = utf8.prefix(while: \.isMarkdownSpace)
        guard indentation.count >= 4 || indentation.contains(UInt8(ascii: "\t")) else {
            return self
        }
        return String(self[indentation.endIndex...])
    }

    /// Whether this is a link definition and nothing else.
    var isLinkDefinition: Bool {
        containsBytes(of: "]:") && MarkdownCMark.withDocument(self) { cmark_node_first_child($0) == nil } == true
    }
}
