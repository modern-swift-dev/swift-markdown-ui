internal import cmark_gfm
import Foundation

/// Writes the inline content of a paragraph, heading or table cell as Markdown.
///
/// The result has no indentation; ``MarkdownWriter`` adds it to each line. Writing takes three steps:
/// flatten the nodes into pieces, choose the delimiters, and write the pieces. Whether a delimiter
/// works depends on the characters around it, so the characters that would prevent it are found in
/// the second step and written as numeric character references in the third.
struct MarkdownInlineWriter {
    /// How content is written that takes more than one line.
    enum Lines {
        case multiple
        /// Line breaks become spaces.
        case single
        /// Line breaks become spaces, but line breaks inside HTML stay.
        case singleExceptHTML
    }

    static func markdown(from node: CMarkNode, style: MarkdownWriter.Style, lines: Lines) -> String {
        var writer = MarkdownInlineWriter(style: style, lines: lines)
        writer.appendChildren(of: node, isInLink: false)
        writer.trimEmptyLines()
        while let mark = writer.chooseDelimiters() {
            writer.removeMark(from: mark.lowerBound, to: mark.upperBound)
        }
        return writer.write()
    }

    fileprivate enum Mark {
        case emphasis
        case strong
        case strikethrough
    }

    fileprivate enum Piece: Equatable {
        case text(String, isInLink: Bool)
        case code(String)
        /// HTML, brackets and link destinations.
        case markup(String)
        case opener(Mark)
        case closer(Mark)
        case softBreak
        case hardBreak

        var isBreak: Bool {
            self == .softBreak || self == .hardBreak
        }
    }

    fileprivate struct Delimiter {
        enum Symbol: String {
            case asterisk = "*"
            case underscore = "_"
            case tilde = "~"
        }

        let symbol: Symbol
        let count: Int
    }

    private let style: MarkdownWriter.Style
    private let lines: Lines
    private var pieces: [Piece] = []
    private var isStruck = false
    /// The delimiters of the opener and closer pieces, by the index of the piece.
    private var delimiters: [Delimiter?] = []
    /// The indices of the text pieces whose first or last character is written as a character reference.
    private var encodedStarts: Set<Int> = []
    private var encodedEnds: Set<Int> = []
}

// MARK: - Flattening

private extension MarkdownInlineWriter {
    mutating func appendChildren(of node: CMarkNode, isInLink: Bool) {
        for child in node.childNodes {
            append(child, isInLink: isInLink)
        }
    }

    mutating func append(_ node: CMarkNode, isInLink: Bool) {
        switch cmark_node_get_type(node) {
            case CMARK_NODE_TEXT:
                appendText(node.literal, isInLink: isInLink)
            case CMARK_NODE_SOFTBREAK:
                pieces.append(.softBreak)
            case CMARK_NODE_LINEBREAK:
                pieces.append(.hardBreak)
            case CMARK_NODE_CODE:
                appendCode(node.literal)
            case CMARK_NODE_HTML_INLINE:
                pieces.append(.markup(lines == .single ? node.literal.joiningLines : node.literal))
            case CMARK_NODE_EMPH:
                append(node, as: .emphasis, isInLink: isInLink)
            case CMARK_NODE_STRONG:
                append(node, as: .strong, isInLink: isInLink)
            case CMarkExtensionNodeTypes.shared.strikethrough:
                append(node, as: .strikethrough, isInLink: isInLink)
            case CMARK_NODE_LINK:
                if let address = node.autolinkAddress {
                    pieces.append(.markup("<\(address)>"))
                } else if isInLink {
                    // Links can't contain other links.
                    appendChildren(of: node, isInLink: true)
                } else {
                    pieces.append(.markup("["))
                    appendChildren(of: node, isInLink: true)
                    pieces.append(.markup("](\(node.destination))"))
                }
            case CMARK_NODE_IMAGE:
                pieces.append(.markup("!["))
                appendChildren(of: node, isInLink: isInLink)
                pieces.append(.markup("](\(node.destination))"))
            default:
                break
        }
    }

    mutating func appendText(_ text: String, isInLink: Bool) {
        guard !text.isEmpty else {
            return
        }
        if case let .text(previous, wasInLink)? = pieces.last, wasInLink == isInLink {
            pieces[pieces.count - 1] = .text(previous + text, isInLink: isInLink)
        } else {
            pieces.append(.text(text, isInLink: isInLink))
        }
    }

    /// Joins neighbouring code spans, because their backticks would run together.
    mutating func appendCode(_ code: String) {
        guard !code.isEmpty else {
            return
        }
        if case let .code(previous)? = pieces.last {
            pieces[pieces.count - 1] = .code(previous + code.joiningLines)
        } else {
            pieces.append(.code(code.joiningLines))
        }
    }

    mutating func append(_ node: CMarkNode, as mark: Mark, isInLink: Bool) {
        // Struck text in struck text looks the same, and tildes have no second form to nest.
        if mark == .strikethrough, isStruck {
            appendChildren(of: node, isInLink: isInLink)
            return
        }
        let opener: Int
        if mark == .strikethrough, pieces.last == .closer(.strikethrough), let previous = pieces.lastIndex(of: .opener(.strikethrough)) {
            // Four tildes in a row aren't delimiters, so neighbouring struck texts join.
            pieces.removeLast()
            opener = previous
        } else {
            opener = pieces.count
            pieces.append(.opener(mark))
        }
        let wasStruck = isStruck
        isStruck = isStruck || mark == .strikethrough
        appendChildren(of: node, isInLink: isInLink)
        isStruck = wasStruck
        pieces.append(.closer(mark))
        moveBreaksOutOfMark(mark, from: opener)
    }

    /// Moves the breaks next to the delimiters of the last mark out of it, because the delimiters
    /// wouldn't work there. Removes the mark if nothing else is in it.
    mutating func moveBreaksOutOfMark(_ mark: Mark, from opener: Int) {
        let content = pieces[(opener + 1)...].dropLast()
        let leading = Array(content.prefix(while: \.isBreak))
        let marked = content.dropFirst(leading.count)
        let trailing = Array(marked.reversed().prefix(while: \.isBreak).reversed())
        if marked.isEmpty {
            pieces.replaceSubrange(opener..., with: leading)
        } else if !leading.isEmpty || !trailing.isEmpty {
            pieces.replaceSubrange(opener..., with: leading + [.opener(mark)] + marked.dropLast(trailing.count) + [.closer(mark)] + trailing)
        }
    }

    /// Removes what Markdown can't express: breaks and spaces that end the content, and soft breaks
    /// that would leave an empty line.
    mutating func trimEmptyLines() {
        while let last = pieces.last {
            if case let .text(text, isInLink) = last {
                let end = text.utf8.lastIndex { $0 != UInt8(ascii: " ") && $0 != UInt8(ascii: "\t") }
                if let end {
                    if text.utf8.index(after: end) != text.endIndex {
                        pieces[pieces.count - 1] = .text(String(text[..<text.utf8.index(after: end)]), isInLink: isInLink)
                    }
                    break
                }
            } else if !last.isBreak {
                break
            }
            pieces.removeLast()
        }
        if lines != .multiple {
            pieces.removeFirst(pieces.prefix(while: \.isBreak).count)
        }
        var isAfterBreak = true
        pieces.removeAll { piece in
            defer { isAfterBreak = piece.isBreak }
            return isAfterBreak && piece == .softBreak
        }
    }
}

// MARK: - Delimiters

private extension MarkdownInlineWriter {
    enum CharacterClass {
        case space
        case punctuation
        case other

        init(_ scalar: Unicode.Scalar) {
            if cmark_utf8proc_is_space(Int32(scalar.value)) != 0 {
                self = .space
            } else if cmark_utf8proc_is_punctuation(Int32(scalar.value)) != 0 {
                self = .punctuation
            } else {
                self = .other
            }
        }
    }

    /// A mark whose closing delimiter hasn't been reached yet.
    struct OpenMark {
        let opener: Int
        let mark: Mark
        let symbol: Delimiter.Symbol
        /// Whether a mark of the same kind with the same symbol is open around this one.
        ///
        /// If the opening delimiter of this mark could also close, it would close that one instead.
        let isIsolated: Bool
    }

    enum Direction {
        case forward
        case backward

        var offset: Int {
            self == .forward ? 1 : -1
        }

        var opposite: Self {
            self == .forward ? .backward : .forward
        }
    }

    /// Chooses the delimiters of all marks, or returns the pieces of a mark that can't have any.
    ///
    /// Only a mark inside another mark of the same kind can be returned. It shows nothing on its own.
    mutating func chooseDelimiters() -> ClosedRange<Int>? {
        delimiters = Array(repeating: nil, count: pieces.count)
        encodedStarts = []
        encodedEnds = []
        var open: [OpenMark] = []
        var closed: [(mark: OpenMark, closer: Int)] = []
        for (index, piece) in pieces.enumerated() {
            switch piece {
                case let .opener(mark):
                    let symbol = delimiterSymbol(for: mark, at: index, in: open)
                    delimiters[index] = Delimiter(symbol: symbol, count: mark == .emphasis ? 1 : 2)
                    let isIsolated = open.contains { $0.mark == mark && $0.symbol == symbol }
                    open.append(OpenMark(opener: index, mark: mark, symbol: symbol, isIsolated: isIsolated))
                case .closer:
                    guard let mark = open.popLast() else {
                        continue
                    }
                    delimiters[index] = delimiters[mark.opener]
                    closed.append((mark, index))
                default:
                    break
            }
        }
        // An encoded character counts as punctuation, which can prevent the delimiter on its other side.
        var encodedCount = -1
        while encodedCount != encodedStarts.count + encodedEnds.count {
            encodedCount = encodedStarts.count + encodedEnds.count
            for (mark, closer) in closed {
                allowDelimiter(at: mark.opener, symbol: mark.symbol, isIsolated: mark.isIsolated, inward: .forward)
                allowDelimiter(at: closer, symbol: mark.symbol, isIsolated: false, inward: .backward)
            }
        }
        return closed.first { mark, closer in
            guard mark.isIsolated else {
                return false
            }
            let couldClose = neighbour(of: mark.opener, .forward, symbol: mark.symbol).class != .other
                && neighbour(of: mark.opener, .backward, symbol: mark.symbol).class != .space
            // Two closing delimiters in a row can have a length that doesn't match the opening ones.
            let joinsCloser = delimiter(at: closer + 1)?.symbol == mark.symbol
            return couldClose || joinsCloser
        }.map { $0.mark.opener ... $0.closer }
    }

    func delimiter(at index: Int) -> Delimiter? {
        delimiters.indices.contains(index) ? delimiters[index] : nil
    }

    mutating func removeMark(from opener: Int, to closer: Int) {
        let flattened = pieces
        pieces = []
        for (index, piece) in flattened.enumerated() where index != opener && index != closer {
            switch piece {
                case let .text(text, isInLink): appendText(text, isInLink: isInLink)
                case let .code(code): appendCode(code)
                case .opener(.strikethrough) where pieces.last == .closer(.strikethrough): pieces.removeLast()
                default: pieces.append(piece)
            }
        }
    }

    func delimiterSymbol(for mark: Mark, at index: Int, in open: [OpenMark]) -> Delimiter.Symbol {
        if mark == .strikethrough {
            return .tilde
        }
        if let previous = delimiter(at: index - 1)?.symbol, previous != .tilde {
            // Three characters in a row are emphasis around strong text. Other characters in a row
            // would be read as something else, so they alternate.
            if mark == .strong, isOnlyContentOfEmphasis(at: index), !open.dropLast().contains(where: { $0.symbol == previous }) {
                return previous
            }
            return previous == .asterisk ? .underscore : .asterisk
        }
        return open.last { $0.mark == mark }?.symbol == .asterisk ? .underscore : .asterisk
    }

    /// Whether the mark that opens at `index` is all that's in the emphasis around it.
    func isOnlyContentOfEmphasis(at index: Int) -> Bool {
        guard index > 0, pieces[index - 1] == .opener(.emphasis) else {
            return false
        }
        var depth = 0
        for end in index ..< pieces.count {
            switch pieces[end] {
                case .opener: depth += 1
                case .closer: depth -= 1
                default: break
            }
            if depth == 0 {
                return pieces[end + 1] == .closer(.emphasis)
            }
        }
        return false
    }

    /// Makes the delimiter at `index` open or close by encoding the characters that prevent it.
    ///
    /// A delimiter opens if the character after it isn't a space and, when that character is
    /// punctuation, the one before is a space or punctuation. An underscore opens only if the
    /// character before is a space or punctuation. Closing is the same with the sides swapped.
    /// So the inner character must not be a space, and the outer one must sometimes be punctuation,
    /// which an encoded character is at both ends.
    ///
    /// `inward` is the direction of the content that the delimiter marks. An isolated delimiter
    /// must not work in the other direction too.
    mutating func allowDelimiter(at index: Int, symbol: Delimiter.Symbol, isIsolated: Bool, inward: Direction) {
        let inner = neighbour(of: index, inward, symbol: symbol)
        let outer = neighbour(of: index, inward.opposite, symbol: symbol)
        if inner.class == .space, let text = inner.textIndex {
            encode(text, atStart: inward == .forward)
        }
        if outer.class == .other, inner.class != .other || symbol == .underscore || isIsolated, let text = outer.textIndex {
            encode(text, atStart: inward == .backward)
        }
    }

    /// The character next to a delimiter as the parser sees it, and the text piece that it's from.
    func neighbour(of index: Int, _ direction: Direction, symbol: Delimiter.Symbol) -> (class: CharacterClass, textIndex: Int?) {
        var index = index + direction.offset
        if symbol != .tilde {
            // The parser looks past the rest of the same delimiter, and then past tildes.
            while delimiter(at: index)?.symbol == symbol {
                index += direction.offset
            }
            while delimiter(at: index)?.symbol == .tilde {
                index += direction.offset
            }
        }
        guard pieces.indices.contains(index) else {
            return (.space, nil)
        }
        switch pieces[index] {
            case let .text(text, _):
                let isEncoded = direction == .forward ? encodedStarts.contains(index) : encodedEnds.contains(index)
                let scalar = direction == .forward ? text.unicodeScalars.first : text.unicodeScalars.last
                return (isEncoded ? .punctuation : scalar.map(CharacterClass.init) ?? .space, index)
            case .softBreak,
                 .hardBreak:
                return (.space, nil)
            default:
                return (.punctuation, nil)
        }
    }

    mutating func encode(_ index: Int, atStart: Bool) {
        let isSingleCharacter = if case let .text(text, _) = pieces[index] {
            text.unicodeScalars.count == 1
        } else {
            false
        }
        if atStart || isSingleCharacter {
            encodedStarts.insert(index)
        }
        if !atStart || isSingleCharacter {
            encodedEnds.insert(index)
        }
    }
}

// MARK: - Writing

private extension MarkdownInlineWriter {
    func write() -> String {
        var output = ""
        var isFirstLine = true
        for (index, piece) in pieces.enumerated() {
            let startsLine = output.utf8.last.map { $0 == UInt8(ascii: "\n") } ?? true
            switch piece {
                case .text:
                    writeText(at: index, startsLine: startsLine, isFirstLine: isFirstLine, to: &output)
                case let .code(code):
                    output += code.asCodeSpan
                case let .markup(markup):
                    if startsLine, !isFirstLine, markup.utf8.first == UInt8(ascii: "<"), markup.interruptsParagraphAsHTML {
                        // Only an indented line can start with this HTML and still continue the paragraph.
                        output += "    "
                    }
                    output += markup
                case .opener,
                     .closer:
                    if let delimiter = delimiters[index] {
                        output += delimiter.count == 1 ? delimiter.symbol.rawValue : delimiter.symbol.rawValue + delimiter.symbol.rawValue
                    }
                case .softBreak where lines == .multiple:
                    output += "\n"
                    isFirstLine = false
                case .hardBreak where lines == .multiple:
                    // Spaces at the start of a line are dropped, with the break they stand for. After
                    // a tag that is alone on the first line, they would make the paragraph an HTML block.
                    let needsBackslash = startsLine || (isFirstLine && output.utf8.first == UInt8(ascii: "<"))
                    output += (needsBackslash ? .backslash : style.hardBreak).rawValue + "\n"
                    isFirstLine = false
                case .softBreak,
                     .hardBreak:
                    output += " "
            }
        }
        return output
    }

    func writeText(at index: Int, startsLine: Bool, isFirstLine: Bool, to output: inout String) {
        guard case let .text(text, isInLink) = pieces[index] else {
            return
        }
        let previous = index > 0 ? pieces[index - 1] : nil
        let next = index + 1 < pieces.count ? pieces[index + 1] : nil
        let endsLine = next.map { $0.isBreak && lines == .multiple } ?? true
        let space = UInt8(ascii: " ")
        var writer = MarkdownTextWriter(text: text)
        writer.startsLine = startsLine
        writer.followsLine = startsLine && !isFirstLine && endsLine
        writer.encodesStart = encodedStarts.contains(index) || (startsLine && text.utf8.first == space)
        // A backslash keeps the spaces before it.
        let endsWithBackslash = next == .hardBreak && style.hardBreak == .backslash
        writer.encodesEnd = encodedEnds.contains(index) || (endsLine && !endsWithBackslash && text.utf8.last == space)
        writer.escapesAddresses = !isInLink
        writer.precedesBracket = next == .markup("[")
        if case let .markup(markup) = previous {
            writer.followsBracket = markup.utf8.last == UInt8(ascii: "[")
            writer.followsReference = markup.utf8.last == UInt8(ascii: "]")
            writer.followsReferenceAtLineStart = writer.followsReference
                && output.utf8.dropLast(markup.utf8.count).last.map { $0 == UInt8(ascii: "\n") } ?? true
        }
        writer.write(to: &output)
    }
}

// MARK: - Links

private extension CMarkNode {
    /// The destination and title of a link or image, as written between the parentheses.
    var destination: String {
        let title = writtenTitle
        let url = url
        guard !url.isEmpty else {
            return title.isEmpty ? "" : "<>" + title
        }
        guard url.utf8.contains(where: { $0 <= 0x20 || $0 == 0x7F }) else {
            return url.escaped("`<>\\()") + title
        }
        // The parser drops spaces at the ends.
        var target = url.escaped("<>\\")[...]
        var spaces = (start: "", end: "")
        if target.utf8.first == UInt8(ascii: " ") {
            target = target[target.utf8.index(after: target.startIndex)...]
            spaces.start = "&#32;"
        }
        if target.utf8.last == UInt8(ascii: " ") {
            target = target[..<target.utf8.index(before: target.endIndex)]
            spaces.end = "&#32;"
        }
        return "<\(spaces.start)\(target)\(spaces.end)>" + title
    }

    /// The title with the space before it, or an empty string.
    private var writtenTitle: String {
        var title = title
        guard !title.isEmpty else {
            return ""
        }
        var end = ""
        if title.utf8.last == UInt8(ascii: "\\") {
            // The parser would let an escaped backslash also escape the quote, if another quote follows later.
            title = String(title[..<title.utf8.index(before: title.endIndex)])
            end = "&#92;"
        }
        return " \"\(title.escaped("`<>\"\\"))\(end)\""
    }

    /// The text between angle brackets when this link can be written as an autolink.
    var autolinkAddress: String? {
        guard cmark_node_get_title(self).map({ $0.pointee == 0 }) ?? true, let child = cmark_node_first_child(self),
              cmark_node_get_type(child) == CMARK_NODE_TEXT, cmark_node_next(child) == nil else {
            return nil
        }
        let text = child.literal
        let url = url
        guard url == text ? text.isURI : url == "mailto:" + text && text.isEmailAddress else {
            return nil
        }
        let hasReference = text.utf8.indices.contains { text.utf8[$0] == UInt8(ascii: "&") && text[$0...].utf8.startsWithCharacterReference }
        return hasReference ? nil : text
    }
}

private extension String {
    /// Whether this has a scheme and only characters that an autolink allows.
    var isURI: Bool {
        let scheme = utf8.prefix { $0.isASCIIAlphanumeric || ".+-".utf8.contains($0) }
        return utf8.first?.isASCIILetter == true && (2 ... 32).contains(scheme.count)
            && utf8[scheme.endIndex...].first == UInt8(ascii: ":")
            && !utf8.contains { $0 <= 0x20 || $0 == UInt8(ascii: "<") || $0 == UInt8(ascii: ">") }
    }

    var isEmailAddress: Bool {
        let hyphen = UInt8(ascii: "-")
        let parts = utf8.split(separator: UInt8(ascii: "@"), omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty
            && parts[0].allSatisfy { $0.isASCIIAlphanumeric || ".+_-".utf8.contains($0) }
            && parts[1].split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false).allSatisfy { label in
                (1 ... 63).contains(label.count) && label.first != hyphen && label.last != hyphen
                    && label.allSatisfy { $0.isASCIIAlphanumeric || $0 == hyphen }
            }
    }
}
