internal import cmark_gfm
internal import cmark_gfm_extensions
import Foundation

/// Writes a cmark tree as Markdown that parses back into the same tree.
///
/// This type lays out blocks. Inline content is written to a string first, which the block that
/// holds it then indents; see `MarkdownInlineWriter`.
package struct MarkdownWriter {
    /// The choices that Markdown leaves open and the two libraries make differently.
    package struct Style: Sendable {
        package enum HardBreak: String, Sendable {
            case spaces = "  "
            case backslash = "\\"
        }

        /// How a hard line break is written where both forms work.
        let hardBreak: HardBreak
        /// The number of spaces before the bullet of a task item. Other bullets have two.
        let taskBulletIndent: Int

        package init(hardBreak: HardBreak, taskBulletIndent: Int) {
            self.hardBreak = hardBreak
            self.taskBulletIndent = taskBulletIndent
        }
    }

    /// The largest list number that CommonMark allows.
    package static let maximumListNumber = 999_999_999

    /// The most columns that cmark accepts in a table.
    package static let maximumTableColumnCount = 65534

    /// The number of the item at `index` in a list that starts with `start`.
    ///
    /// Only a list's first number counts in Markdown, so numbers repeat once they reach the maximum.
    package static func listNumber(start: Int, index: Int) -> Int {
        let start = min(max(start, 0), maximumListNumber)
        return min(start + index, maximumListNumber)
    }

    package static func markdown(from document: CMarkNode, style: Style) -> String {
        var writer = MarkdownWriter(style: style)
        writer.writeBlocks(document.contentBlocks, tight: false)
        writer.output.endLine()
        return writer.output.text
    }

    /// Whether Markdown can express a tight list with these items, which must be cmark item nodes.
    package static func canBeTight(_ items: some Sequence<CMarkNode>) -> Bool {
        items.allSatisfy { item in
            let blocks = item.contentBlocks
            // cmark takes the end of a table that has only a header for a blank line.
            let endsWithBlankLine = blocks.contains { block in
                block.endsWithHeaderOnlyTable && (cmark_node_next(block) != nil || cmark_node_next(item) != nil)
            }
            return !endsWithBlankLine && !blocks.indices.dropFirst().contains { needsBlankLine(before: $0, in: blocks) }
        }
    }

    private let style: Style
    private var output = Output()
}

// MARK: - Blocks

private extension MarkdownWriter {
    /// Writes sibling blocks, starting on the current line.
    ///
    /// `itemMarker` is the marker of the list item on the current line, if there is one.
    mutating func writeBlocks(_ blocks: [CMarkNode], tight: Bool, after itemMarker: ListMarker? = nil) {
        var previousMarker: ListMarker?
        // More spaces would make the blocks after a list on the marker line part of that list.
        var bulletIndent = itemMarker != nil && blocks.first.map(cmark_node_get_type) == CMARK_NODE_LIST ? 0 : 2
        // HTML keeps the spaces it starts with, so the items before it need more.
        let taskBulletIndent = blocks.contains(where: \.isIndentedHTML) ? 2 : style.taskBulletIndent
        for (index, block) in blocks.enumerated() {
            let previous = index > 0 ? blocks[index - 1] : nil
            if let previous {
                writeSeparator(between: previous, and: block, tight: tight)
            }
            guard cmark_node_get_type(block) == CMARK_NODE_LIST else {
                write(block)
                previousMarker = nil
                continue
            }
            var marker: ListMarker = cmark_node_get_list_type(block) == CMARK_ORDERED_LIST ? .period : .dash
            // A list of the same type with the same marker would continue the previous list, and
            // equal bullets on one line, like "- - -", would be a thematic break.
            if marker == previousMarker || (index == 0 && marker == .dash && itemMarker == .dash) {
                marker = marker.alternate
            }
            writeList(
                block,
                marker: marker,
                bulletIndent: &bulletIndent,
                taskBulletIndent: taskBulletIndent,
                interruptsParagraph: tight && previous.map(cmark_node_get_type) == CMARK_NODE_PARAGRAPH
            )
            previousMarker = marker
        }
    }

    mutating func writeSeparator(between previous: CMarkNode, and next: CMarkNode, tight: Bool) {
        output.endLine()
        if !tight {
            output.writeBlankLine()
        } else if cmark_node_get_type(previous) == CMARK_NODE_BLOCK_QUOTE, next.startsWithText, previous.endsWithOpenParagraph {
            // Without this line, the text would lazily continue the quote's last paragraph.
            output.write("> ")
            output.endLine()
        }
    }

    mutating func write(_ block: CMarkNode) {
        switch cmark_node_get_type(block) {
            case CMARK_NODE_BLOCK_QUOTE:
                output.write("> ")
                output.pushPrefix("> ")
                writeBlocks(block.contentBlocks, tight: false)
                output.popPrefix(2)
            case CMARK_NODE_PARAGRAPH:
                output.write(MarkdownInlineWriter.markdown(from: block, style: style, lines: .multiple))
            case CMARK_NODE_HEADING where block.isUnderlinedHeading:
                output.write(MarkdownInlineWriter.markdown(from: block, style: style, lines: .singleExceptHTML))
                output.endLine()
                output.write(cmark_node_get_heading_level(block) == 1 ? "===" : "---")
            case CMARK_NODE_HEADING:
                output.write(String(repeating: "#", count: Int(cmark_node_get_heading_level(block))) + " ")
                output.write(MarkdownInlineWriter.markdown(from: block, style: style, lines: .single))
            case CMARK_NODE_THEMATIC_BREAK:
                // In a list item, dashes could turn the text above into a heading, or join the
                // item's own bullet; asterisks could join it too.
                let isInItem = cmark_node_parent(block).map(cmark_node_get_type) == CMARK_NODE_ITEM
                output.write(isInItem ? "_____" : "-----")
            case CMARK_NODE_CODE_BLOCK:
                writeCodeBlock(block)
            case CMARK_NODE_HTML_BLOCK:
                let html = block.literal
                // The width of a tab depends on its column, and four spaces would make this code.
                let indent = html.utf8.prefix { $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") }
                output.write(indent.contains(UInt8(ascii: "\t")) ? " " + html[indent.endIndex...] : html[...])
            case CMarkExtensionNodeTypes.shared.table:
                writeTable(block)
            default:
                break
        }
    }

    mutating func writeCodeBlock(_ block: CMarkNode) {
        let info = cmark_node_get_fence_info(block).map(String.init(cString:)) ?? ""
        let line = info.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\u{B}\u{C}\r")).escaped("\\")
        let code = block.literal
        let character: Unicode.Scalar = line.utf8.contains(UInt8(ascii: "`")) ? "~" : "`"
        let fence = String(repeating: String(character), count: max(3, code.longestRun(of: UInt8(ascii: character)) + 1))
        output.write(line.isEmpty ? fence : "\(fence) \(line)")
        output.endLine()
        if !code.isEmpty {
            output.write(code)
            output.endLine()
        }
        output.write(fence)
    }

    mutating func writeTable(_ table: CMarkNode) {
        for (index, row) in table.childNodes.enumerated() {
            if index > 0 {
                output.endLine()
            }
            output.write("|")
            for cell in row.childNodes {
                let content = MarkdownInlineWriter.markdown(from: cell, style: style, lines: .single).escapingPipes
                output.write(content)
                // A backslash would escape the pipe that ends the cell.
                output.write(content.utf8.last == UInt8(ascii: "\\") ? " |" : "|")
            }
            if index == 0 {
                output.endLine()
                output.write("|" + table.columnAlignments.map(\.delimiter).joined())
            }
        }
    }
}

// MARK: - Lists

private extension MarkdownWriter {
    enum ListMarker {
        case dash
        case asterisk
        case period
        case parenthesis

        var alternate: Self {
            switch self {
                case .dash: .asterisk
                case .asterisk: .dash
                case .period: .parenthesis
                case .parenthesis: .period
            }
        }
    }

    /// Writes a list whose bullets have up to `bulletIndent` spaces before them.
    ///
    /// Reduces the indent where needed, because an item or list that is indented to the content of
    /// the one before would become part of it.
    mutating func writeList(
        _ list: CMarkNode,
        marker: ListMarker,
        bulletIndent: inout Int,
        taskBulletIndent: Int,
        interruptsParagraph: Bool
    ) {
        let items = Array(list.childNodes)
        let isTight = cmark_node_get_list_tight(list) != 0 && Self.canBeTight(items)
        let start = Int(cmark_node_get_list_start(list))
        for (index, item) in items.enumerated() {
            if index > 0 {
                output.endLine()
                if !isTight {
                    output.writeBlankLine()
                }
            }
            if item.isTaskItem {
                bulletIndent = min(bulletIndent, taskBulletIndent)
            }
            let indent = String(repeating: " ", count: bulletIndent)
            let number = Self.listNumber(start: start, index: index)
            let padding = number < 10 ? "  " : " "
            switch marker {
                case .dash: output.write("\(indent)- ")
                case .asterisk: output.write("\(indent)* ")
                case .period: output.write("\(number).\(padding)")
                case .parenthesis: output.write("\(number))\(padding)")
            }
            let isNumbered = marker == .period || marker == .parenthesis
            let width = isNumbered ? "\(number).\(padding)".count : bulletIndent + 2
            writeContent(
                of: item,
                markerWidth: width,
                // What's on the line after the marker, apart from the marker's one required space.
                markerPadding: isNumbered ? padding.count - 1 : 0,
                marker: marker,
                isTight: isTight,
                interruptsParagraph: interruptsParagraph && index == 0
            )
        }
    }

    mutating func writeContent(
        of item: CMarkNode,
        markerWidth: Int,
        markerPadding: Int,
        marker: ListMarker,
        isTight: Bool,
        interruptsParagraph: Bool
    ) {
        let blocks = item.contentBlocks
        if item.isTaskItem {
            output.write(cmark_gfm_extensions_get_tasklist_item_checked(item) ? "[x] " : "[ ] ")
        }
        guard let first = blocks.first else {
            if interruptsParagraph, !item.isTaskItem {
                // An item without text can't interrupt a paragraph, and its bullet would underline
                // the paragraph as a heading. A space shows nothing.
                output.write("&#32;")
            }
            return
        }
        let startsOnNextLine = item.isTaskItem
            // Only a paragraph can follow the checkbox on its line.
            ? cmark_node_get_type(first) != CMARK_NODE_PARAGRAPH
            : Self.startsAfterMarkerLine(blocks)
        // After a blank marker line, the content column is one space after the marker.
        let width = startsOnNextLine && !item.isTaskItem ? markerWidth - markerPadding : markerWidth
        output.pushPrefix(String(repeating: " ", count: width))
        if startsOnNextLine {
            output.endLine()
        }
        writeBlocks(blocks, tight: isTight, after: startsOnNextLine ? nil : marker)
        output.popPrefix(width)
    }

    /// Whether an ordinary item with these blocks starts with a line that has only its marker.
    ///
    /// The spaces that HTML starts with would otherwise move the item's content column, or make
    /// the HTML part of a list on the marker line.
    static func startsAfterMarkerLine(_ blocks: [CMarkNode]) -> Bool {
        guard let first = blocks.first else {
            return false
        }
        return first.isIndentedHTML || (cmark_node_get_type(first) == CMARK_NODE_LIST && blocks.contains(where: \.isIndentedHTML))
    }

    /// Whether the block at `index` of a list item would become part of the one before without a blank line.
    static func needsBlankLine(before index: Int, in blocks: [CMarkNode]) -> Bool {
        let previous = blocks[index - 1]
        let next = blocks[index]
        let previousType = cmark_node_get_type(previous)
        let nextType = cmark_node_get_type(next)
        if previousType == CMARK_NODE_HTML_BLOCK, !previous.closesItself {
            return true
        }
        switch nextType {
            case CMARK_NODE_HEADING where !next.isUnderlinedHeading:
                return false
            case CMARK_NODE_PARAGRAPH,
                 CMARK_NODE_HEADING,
                 CMarkExtensionNodeTypes.shared.table:
                switch previousType {
                    case CMARK_NODE_PARAGRAPH:
                        // A table's header row can follow the lines of a paragraph.
                        return nextType != CMarkExtensionNodeTypes.shared.table
                    case CMARK_NODE_LIST:
                        // An empty list after a paragraph gets a space as its text.
                        let followsParagraph = index > 1 && cmark_node_get_type(blocks[index - 2]) == CMARK_NODE_PARAGRAPH
                        return previous.endsWithOpenParagraph || followsParagraph
                    default:
                        return previousType == CMarkExtensionNodeTypes.shared.table
                }
            case CMARK_NODE_HTML_BLOCK:
                // Other raw source would continue the paragraph, or be a row of the table.
                return (previous.endsWithOpenParagraph || previousType == CMarkExtensionNodeTypes.shared.table)
                    && !next.literal.interruptsParagraphAsHTML
            case CMARK_NODE_LIST:
                guard previousType == CMARK_NODE_PARAGRAPH else {
                    return false
                }
                // Only a list that starts with text and with the number one can interrupt a paragraph.
                let startsLater = cmark_node_get_list_type(next) == CMARK_ORDERED_LIST && cmark_node_get_list_start(next) != 1
                return startsLater || cmark_node_first_child(next).map { !$0.isTaskItem && startsAfterMarkerLine($0.contentBlocks) } == true
            case CMARK_NODE_BLOCK_QUOTE:
                return previousType == CMARK_NODE_BLOCK_QUOTE
            default:
                return false
        }
    }
}

// MARK: - Table cells

package extension CMarkNode {
    /// Appends inline content to this table cell, which Markdown keeps on a single line.
    ///
    /// HTML stands for hard line breaks, and spaces for soft ones. cmark's cells can't hold breaks.
    func appendCellContent(_ node: CMarkNode) {
        cmark_node_append_child(self, node.replacingBreaks())
    }

    private func replacingBreaks() -> CMarkNode {
        let replacement: CMarkNode?
        switch cmark_node_get_type(self) {
            case CMARK_NODE_SOFTBREAK:
                replacement = cmark_node_new(CMARK_NODE_TEXT)
                replacement?.setLiteral(" ")
            case CMARK_NODE_LINEBREAK:
                replacement = cmark_node_new(CMARK_NODE_HTML_INLINE)
                replacement?.setLiteral("<br />")
            default:
                for child in Array(childNodes) {
                    _ = child.replacingBreaks()
                }
                return self
        }
        guard let replacement else {
            return self
        }
        cmark_node_replace(self, replacement)
        cmark_node_free(self)
        return replacement
    }
}

// MARK: - Output

private extension MarkdownWriter {
    /// The text written so far, with the current quote markers and indentation at the start of each line.
    struct Output {
        private(set) var text = ""
        private var prefix = ""
        private var isAtLineStart = true

        mutating func write(_ string: String) {
            write(string[...])
        }

        mutating func write(_ string: Substring) {
            guard !prefix.isEmpty else {
                // Nothing goes in front of the lines, so they can be written at once.
                if let last = string.utf8.last {
                    text += string
                    isAtLineStart = last.endsMarkdownLine
                }
                return
            }
            var rest = string.utf8
            while let first = rest.first {
                if isAtLineStart {
                    text += first.endsMarkdownLine ? blankLinePrefix : prefix[...]
                    isAtLineStart = false
                }
                guard let newline = rest.firstIndex(where: \.endsMarkdownLine) else {
                    text += Substring(rest)
                    return
                }
                var end = rest.index(after: newline)
                if rest[newline] == UInt8(ascii: "\r"), end < rest.endIndex, rest[end] == UInt8(ascii: "\n") {
                    rest.formIndex(after: &end)
                }
                text += Substring(rest[..<end])
                rest = rest[end...]
                isAtLineStart = true
            }
        }

        mutating func endLine() {
            if !isAtLineStart || text.isEmpty {
                text += "\n"
                isAtLineStart = true
            }
        }

        mutating func writeBlankLine() {
            text += prefix + "\n"
        }

        /// What goes in front of a blank line of code or HTML: only the quote markers.
        private var blankLinePrefix: Substring {
            let end = prefix.utf8.lastIndex { $0 != UInt8(ascii: " ") }
            return end.map { prefix[...$0] } ?? ""
        }

        mutating func pushPrefix(_ string: String) {
            prefix += string
        }

        mutating func popPrefix(_ count: Int) {
            prefix.removeLast(count)
        }
    }
}

// MARK: - Nodes

private extension CMarkNode {
    /// The child blocks that appear in the document. Markdown has no empty paragraphs, lists or HTML blocks.
    var contentBlocks: [CMarkNode] {
        childNodes.filter { node in
            switch cmark_node_get_type(node) {
                case CMARK_NODE_PARAGRAPH: node.childNodes.contains(where: \.hasInlineContent)
                case CMARK_NODE_HTML_BLOCK: !node.literal.allSatisfy(\.isWhitespace)
                case CMARK_NODE_LIST: cmark_node_first_child(node) != nil
                default: true
            }
        }
    }

    var isTaskItem: Bool {
        // The task list extension is the only one cmark attaches to list items.
        cmark_node_get_syntax_extension(self) != nil
    }

    var startsWithText: Bool {
        let type = cmark_node_get_type(self)
        return type == CMARK_NODE_PARAGRAPH || type == CMarkExtensionNodeTypes.shared.table || isUnderlinedHeading
    }

    /// Whether this heading is written with a line below it, because its text takes more than one line.
    var isUnderlinedHeading: Bool {
        cmark_node_get_type(self) == CMARK_NODE_HEADING && cmark_node_get_heading_level(self) <= 2 && hasMultilineHTML
            // HTML at the start of a line could be a block.
            && cmark_node_first_child(self).map(cmark_node_get_type) != CMARK_NODE_HTML_INLINE
    }

    /// Whether a line of text right after this block would continue a paragraph in it.
    var endsWithOpenParagraph: Bool {
        switch cmark_node_get_type(self) {
            case CMARK_NODE_PARAGRAPH:
                true
            case CMARK_NODE_BLOCK_QUOTE,
                 CMARK_NODE_ITEM:
                contentBlocks.last?.endsWithOpenParagraph ?? false
            case CMARK_NODE_LIST:
                cmark_node_last_child(self)?.endsWithOpenParagraph ?? false
            default:
                false
        }
    }

    var endsWithHeaderOnlyTable: Bool {
        switch cmark_node_get_type(self) {
            case CMarkExtensionNodeTypes.shared.table:
                cmark_node_first_child(self).flatMap { cmark_node_next($0) } == nil
            case CMARK_NODE_LIST,
                 CMARK_NODE_ITEM:
                cmark_node_last_child(self)?.endsWithHeaderOnlyTable ?? false
            default:
                false
        }
    }

    var isIndentedHTML: Bool {
        cmark_node_get_type(self) == CMARK_NODE_HTML_BLOCK && literal.unicodeScalars.first?.properties.isWhitespace == true
    }

    /// Whether this HTML block ends with its last line, rather than at the next blank line.
    ///
    /// Other raw source, such as a footnote, could continue on the next line.
    var closesItself: Bool {
        MarkdownCMark.withDocument(literal.droppingFinalNewline + "\ntext") { document in
            cmark_node_first_child(document).map(cmark_node_get_type) == CMARK_NODE_HTML_BLOCK
                && cmark_node_last_child(document).map(cmark_node_get_type) == CMARK_NODE_PARAGRAPH
        } ?? false
    }

    var columnAlignments: [ColumnAlignment] {
        guard let values = cmark_gfm_extensions_get_table_alignments(self) else {
            return []
        }
        return (0 ..< Int(cmark_gfm_extensions_get_table_columns(self))).map { ColumnAlignment(rawValue: values[$0]) ?? .none }
    }
}

private enum ColumnAlignment: UInt8 {
    case none = 0
    case left = 0x6C
    case center = 0x63
    case right = 0x72

    var delimiter: String {
        switch self {
            case .none: " --- |"
            case .left: " :-- |"
            case .center: " :-: |"
            case .right: " --: |"
        }
    }
}

private extension String {
    var droppingFinalNewline: String {
        last?.isNewline == true ? String(dropLast()) : self
    }

    /// Escapes the pipes, which would end a table cell.
    var escapingPipes: String {
        let pipe = UInt8(ascii: "|")
        guard utf8.contains(pipe) else {
            return self
        }
        return utf8.split(separator: pipe, omittingEmptySubsequences: false).map { String(Substring($0)) }.joined(separator: "\\|")
    }

    func longestRun(of byte: UInt8) -> Int {
        var longest = 0
        var current = 0
        for other in utf8 {
            current = other == byte ? current + 1 : 0
            longest = max(longest, current)
        }
        return longest
    }
}
