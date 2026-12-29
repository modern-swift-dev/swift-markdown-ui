internal import cmark_gfm
import Foundation
internal import MarkdownUICore

/// Parses Markdown and keeps what the document model has no type for as raw source.
///
/// Footnotes, alerts and unused link definitions become HTML nodes, which are written as they are.
/// cmark would drop the definitions, and the writer would escape the brackets of the others.
final class RawSourceParser {
    private let references: FootnoteReferences
    private let lines: [Substring]
    /// The lines before the document's own.
    private var preludeLineCount = 0
    private var footnotes: [Footnote] = []
    private var paragraphs: [BracketParagraph] = []

    /// Calls `body` with the parsed document, which is only valid during the call.
    static func withDocument<Result>(_ markdown: String, body: (CMarkNode) -> Result) -> Result? {
        guard ["[^", "]:", "[!"].contains(where: markdown.containsBytes), !markdown.containsBytes(of: FootnoteReferences.placeholderMark) else {
            return MarkdownCMark.withDocument(markdown, body: body)
        }
        return RawSourceParser(markdown).withDocument(body: body)
    }

    private init(_ markdown: String) {
        references = FootnoteReferences(replacingReferencesIn: markdown)
        lines = references.markdown.linesWithEndings
    }

    private func withDocument<Result>(body: (CMarkNode) -> Result) -> Result? {
        var definitions: [LinkDefinition] = []
        let result = parse(prelude: []) { document -> Result? in
            definitions = paragraphs.flatMap(\.definitions)
            guard definitions.isEmpty else {
                return nil
            }
            finish(document)
            return body(document)
        }
        guard !definitions.isEmpty else {
            return result.flatMap(\.self)
        }
        // The first definition of a label counts, so these replace the document's own. Their
        // addresses tell which definition a link uses.
        let prelude = definitions.enumerated().compactMap { index, definition in
            definition.target.map { _ in "[\(definition.label)]: <\(FootnoteReferences.placeholderMark)\(index)>\n" }
        }
        return parse(prelude: prelude + ["\n"]) { document in
            finish(document)
            return body(document)
        }
    }
}

// MARK: - Reading lines

/// A footnote definition, which cmark reads as HTML.
private struct Footnote {
    let node: CMarkNode
    let firstLine: Int
    var lastLine: Int
    /// The footnote's own Markdown, from the last line that isn't indented.
    var content: String
}

/// A paragraph that starts with a bracket, so it could start with link definitions.
///
/// cmark removes the definitions, and the paragraph too if nothing else is in it.
private struct BracketParagraph {
    /// The document, quote or list item that the paragraph is in.
    let container: CMarkNode
    let firstLine: Int
    var lines: [Substring]
    /// The indices of the indented lines outside of the container. cmark keeps their indentation, and
    /// so doesn't read definitions there.
    var outerLines: Set<Int> = []
    var definitions: [LinkDefinition] = []
    /// The node that holds the definitions' source.
    var node: CMarkNode?
}

private extension RawSourceParser {
    func parse<Result>(prelude: [String], body: (CMarkNode) -> Result) -> Result? {
        guard let syntaxExtension = cmark_syntax_extension_new("markdown-raw-source") else {
            return nil
        }
        defer { cmark_syntax_extension_free(cmark_get_default_mem_allocator(), syntaxExtension) }
        footnotes = []
        paragraphs = []
        preludeLineCount = prelude.count
        cmark_syntax_extension_set_private(syntaxExtension, Unmanaged.passUnretained(self).toOpaque(), nil)
        cmark_syntax_extension_set_open_block_func(syntaxExtension) { syntaxExtension, indented, parser, parent, _, _ in
            guard let source = RawSourceParser.attached(to: syntaxExtension), let parser, let parent,
                  let footnote = source.readLine(in: parent, isIndented: indented != 0, parser: parser) else {
                return nil
            }
            // cmark then asks this extension which lines belong to the footnote.
            cmark_node_set_syntax_extension(footnote, syntaxExtension)
            return footnote
        }
        cmark_syntax_extension_set_match_block_func(syntaxExtension) { syntaxExtension, parser, _, _, _ in
            guard let source = RawSourceParser.attached(to: syntaxExtension), let parser else {
                return 0
            }
            return source.continuesFootnote(parser: parser) ? 1 : 0
        }
        cmark_syntax_extension_set_postprocess_func(syntaxExtension) { syntaxExtension, _, _ in
            RawSourceParser.attached(to: syntaxExtension)?.insertDefinitions()
            return nil
        }
        return MarkdownCMark.withDocument(prelude.joined() + references.markdown, blockExtension: syntaxExtension, body: body)
    }

    static func attached(to syntaxExtension: UnsafeMutablePointer<cmark_syntax_extension>?) -> RawSourceParser? {
        syntaxExtension.flatMap(cmark_syntax_extension_get_private).map { Unmanaged.fromOpaque($0).takeUnretainedValue() }
    }

    /// The number of the line that cmark is reading, starting at one. Lines of the prelude have smaller ones.
    func lineNumber(in parser: UnsafeMutablePointer<cmark_parser>) -> Int {
        Int(cmark_parser_get_line_number(parser)) - preludeLineCount
    }

    /// Reads a line that isn't in a code or HTML block and doesn't start another block, except perhaps a table.
    ///
    /// Returns a new node if the line starts a footnote.
    func readLine(in parent: CMarkNode, isIndented: Bool, parser: UnsafeMutablePointer<cmark_parser>) -> CMarkNode? {
        let lineNumber = lineNumber(in: parser)
        guard lines.indices.contains(lineNumber - 1), cmark_parser_is_blank(parser) == 0 else {
            return nil
        }
        let line = Substring(lines[lineNumber - 1].utf8.dropFirst(Int(cmark_parser_get_offset(parser))))
        let text = Substring(line.utf8.drop(while: \.isMarkdownSpace))
        if !isIndented, let footnoteText = FootnoteReferences.definitionText(of: text) {
            let column = cmark_parser_get_first_nonspace_column(parser) + 1
            guard let node = cmark_parser_add_child(parser, parent, CMARK_NODE_HTML_BLOCK, column) else {
                return nil
            }
            footnotes.append(Footnote(node: node, firstLine: lineNumber, lastLine: lineNumber, content: String(footnoteText)))
            return node
        }
        if continuesParagraph(in: parent, at: lineNumber) {
            if let last = paragraphs.last, last.firstLine + last.lines.count == lineNumber {
                if cmark_node_get_type(parent) != CMARK_NODE_PARAGRAPH, line.utf8.first?.isMarkdownSpace == true {
                    paragraphs[paragraphs.count - 1].outerLines.insert(last.lines.count)
                }
                paragraphs[paragraphs.count - 1].lines.append(line)
            }
        } else if !isIndented, text.utf8.first == UInt8(ascii: "["), cmark_node_get_type(parent) != CMarkExtensionNodeTypes.shared.table,
                  let container = parent.paragraphContainer {
            paragraphs.append(BracketParagraph(container: container, firstLine: lineNumber, lines: [line]))
        }
        return nil
    }

    /// Whether text on this line belongs to a paragraph that is still open.
    func continuesParagraph(in parent: CMarkNode, at lineNumber: Int) -> Bool {
        var last = parent
        while let child = cmark_node_last_child(last) {
            last = child
        }
        guard cmark_node_get_type(last) == CMARK_NODE_PARAGRAPH, lineNumber > 1 else {
            return false
        }
        // A blank line in a quote still has the quote's marker.
        return !lines[lineNumber - 2].utf8.allSatisfy { $0.isMarkdownSpace || $0 == UInt8(ascii: ">") }
    }

    func continuesFootnote(parser: UnsafeMutablePointer<cmark_parser>) -> Bool {
        guard let index = footnotes.indices.last else {
            return false
        }
        if cmark_parser_is_blank(parser) != 0 {
            footnotes[index].content += "\n"
            return true
        }
        let lineNumber = lineNumber(in: parser)
        let text = Substring(lines[lineNumber - 1].utf8.dropFirst(Int(cmark_parser_get_first_nonspace(parser))))
        let indent = Int(cmark_parser_get_indent(parser))
        if indent >= 4 {
            footnotes[index].content += String(repeating: " ", count: indent - 4) + text
        } else if Self.canContinueParagraph(text), footnotes[index].content.endsWithOpenParagraph {
            footnotes[index].content = String(text)
        } else {
            return false
        }
        footnotes[index].lastLine = lineNumber
        return true
    }

    /// Whether a line without indentation is part of an open paragraph on the line above.
    static func canContinueParagraph(_ line: Substring) -> Bool {
        guard FootnoteReferences.definitionText(of: line) == nil else {
            return false
        }
        return MarkdownCMark.withDocument("text\n" + line) { document in
            guard let block = cmark_node_first_child(document) else {
                return false
            }
            // Only a line of dashes ends the paragraph; it's a thematic break. Equal signs are text here.
            return cmark_node_next(block) == nil
                && (cmark_node_get_type(block) != CMARK_NODE_HEADING || line.utf8.first == UInt8(ascii: "="))
        } ?? false
    }

    /// Inserts the source of all link definitions where cmark removed them.
    ///
    /// This has to happen before any container of the document is removed.
    func insertDefinitions() {
        // Going backwards, the search in each container continues where the last one ended.
        var following: [CMarkNode: CMarkNode] = [:]
        for index in paragraphs.indices.reversed() {
            let paragraph = paragraphs[index]
            let definitions = LinkDefinition.definitions(in: paragraph.lines, excludingLines: paragraph.outerLines)
            guard !definitions.isEmpty else {
                continue
            }
            let firstLine = Int32(paragraph.firstLine + preludeLineCount)
            var next = following[paragraph.container]
            var previous = next.map { cmark_node_previous($0) } ?? cmark_node_last_child(paragraph.container)
            // The text that cmark splits off a table's header row has no line number.
            while let node = previous, cmark_node_get_start_line(node) >= firstLine || cmark_node_get_start_line(node) == 0 {
                next = node
                previous = cmark_node_previous(node)
            }
            following[paragraph.container] = next
            // cmark reads the definitions of a paragraph that became a table only if a line that could
            // underline a heading follows them. It doesn't ask this extension about that line.
            let block = next.flatMap { cmark_node_get_start_line($0) == 0 ? cmark_node_next($0) : $0 }
            let lineCount = definitions.map(\.lineCount).reduce(0, +)
            if let block, cmark_node_get_start_line(block) == firstLine, cmark_node_get_type(block) == CMarkExtensionNodeTypes.shared.table,
               paragraph.lines.count > lineCount {
                continue
            }
            guard let node = cmark_node_new(CMARK_NODE_HTML_BLOCK) else {
                continue
            }
            if let next {
                cmark_node_insert_before(next, node)
            } else {
                cmark_node_append_child(paragraph.container, node)
            }
            following[paragraph.container] = node
            paragraphs[index].definitions = definitions
            paragraphs[index].node = node
        }
    }
}

// MARK: - Finished documents

/// Raw source in the finished document.
private struct RawBlock {
    let node: CMarkNode
    let firstLine: Int
    var lastLine: Int
    /// The source that is kept, which is empty if links use all of the block's definitions.
    var source: String
}

private extension RawSourceParser {
    /// Puts the source back in place of the placeholders, and removes the definitions that links used.
    func finish(_ document: CMarkNode) {
        let alerts = replaceAlerts(in: document)
        let rawText = alerts + footnotes.map(\.node.literal).joined()
        // The links in raw source stay as they are, so they still need their definitions.
        let neededLabels = references.restoring(rawText).bracketedLabels()
        let usedDefinitions = resolveLinks(in: document)

        var blocks = footnotes.map { footnote in
            RawBlock(node: footnote.node, firstLine: footnote.firstLine, lastLine: footnote.lastLine, source: footnote.node.literal.droppingTrailingBlankLines)
        }
        var definitionIndex = 0
        for paragraph in paragraphs {
            var source = ""
            for definition in paragraph.definitions {
                if !usedDefinitions.contains(definitionIndex) || neededLabels.contains(definition.label.normalizedLabel) {
                    source += definition.source
                }
                definitionIndex += 1
            }
            if let node = paragraph.node {
                let lineCount = paragraph.definitions.map(\.lineCount).reduce(0, +)
                blocks.append(RawBlock(
                    node: node, firstLine: paragraph.firstLine, lastLine: paragraph.firstLine + lineCount - 1, source: source
                ))
            }
        }
        write(joiningNeighbours(blocks.sorted { $0.firstLine < $1.firstLine }))
        restoreReferences(in: document)
    }

    /// Joins blocks on neighbouring lines, which would otherwise be written with blank lines between them.
    func joiningNeighbours(_ blocks: [RawBlock]) -> [RawBlock] {
        var joined: [RawBlock] = []
        for block in blocks {
            if let last = joined.last, last.lastLine == block.firstLine - 1, cmark_node_next(last.node) == block.node {
                joined[joined.count - 1].source += block.source
                joined[joined.count - 1].lastLine = block.lastLine
                cmark_node_free(block.node)
            } else {
                joined.append(block)
            }
        }
        return joined
    }

    func write(_ blocks: [RawBlock]) {
        var lists: Set<CMarkNode> = []
        for block in blocks {
            guard !block.source.isEmpty else {
                cmark_node_free(block.node)
                continue
            }
            block.node.setLiteral(block.source)
            if let list = cmark_node_parent(block.node).flatMap(cmark_node_parent), cmark_node_get_list_tight(list) != 0 {
                lists.insert(list)
            }
        }
        // cmark decided whether these lists are tight without the definitions.
        for list in lists where !MarkdownWriter.canBeTight(list.childNodes) {
            cmark_node_set_list_tight(list, 0)
        }
    }

    /// Replaces the document's alerts with their source, and returns that source.
    ///
    /// GitHub has alerts only at the top level.
    func replaceAlerts(in document: CMarkNode) -> String {
        var source = ""
        var alertLines = IndexSet()
        for quote in document.childNodes where cmark_node_get_type(quote) == CMARK_NODE_BLOCK_QUOTE {
            let start = Int(cmark_node_get_start_line(quote)) - preludeLineCount
            let end = Int(cmark_node_get_end_line(quote)) - preludeLineCount
            guard lines.indices.contains(start - 1), start <= end, end <= lines.count, lines[start - 1].startsAlert,
                  let node = cmark_node_new(CMARK_NODE_HTML_BLOCK) else {
                continue
            }
            let alert = lines[(start - 1) ..< end].joined().droppingTrailingBlankLines.endingLine
            node.setLiteral(alert)
            source += alert
            cmark_node_replace(quote, node)
            cmark_node_free(quote)
            alertLines.insert(integersIn: start ... end)
        }
        // The nodes in the quotes are gone.
        footnotes.removeAll { alertLines.contains($0.firstLine) }
        for index in paragraphs.indices where alertLines.contains(paragraphs[index].firstLine) {
            paragraphs[index].node = nil
        }
        return source
    }

    /// Gives links and images their address and title, and returns the indices of the definitions they use.
    func resolveLinks(in document: CMarkNode) -> Set<Int> {
        let definitions = paragraphs.flatMap(\.definitions)
        guard !definitions.isEmpty else {
            return []
        }
        var used: Set<Int> = []
        for node in document.descendants where cmark_node_get_url(node).hasPlaceholder {
            guard let index = Int(node.url.unicodeScalars.dropFirst().map(String.init).joined()), let target = definitions[index].target else {
                continue
            }
            node.setURL(target.url)
            node.setTitle(target.title)
            used.insert(index)
        }
        return used
    }

    func restoreReferences(in document: CMarkNode) {
        guard !references.isEmpty else {
            return
        }
        for node in document.descendants where cmark_node_get_type(node) == CMARK_NODE_TEXT && cmark_node_get_literal(node).hasPlaceholder {
            guard node.canHoldFootnoteReferences else {
                continue
            }
            for piece in references.pieces(of: node.literal) {
                let (type, literal) = switch piece {
                    case let .text(text): (CMARK_NODE_TEXT, text)
                    case let .reference(source): (CMARK_NODE_HTML_INLINE, source)
                }
                if let pieceNode = cmark_node_new(type) {
                    pieceNode.setLiteral(literal)
                    cmark_node_insert_before(node, pieceNode)
                }
            }
            cmark_node_free(node)
        }
        for node in document.descendants {
            for (get, set) in [
                (cmark_node_get_literal, cmark_node_set_literal),
                (cmark_node_get_url, cmark_node_set_url),
                (cmark_node_get_title, cmark_node_set_title),
                (cmark_node_get_fence_info, cmark_node_set_fence_info)
            ] {
                if let value = get(node), Optional(value).hasPlaceholder {
                    _ = set(node, references.restoring(String(cString: value)))
                }
            }
        }
    }
}

private extension UnsafePointer<CChar>? {
    var hasPlaceholder: Bool {
        map { strstr($0, FootnoteReferences.placeholderMark) != nil } ?? false
    }
}

private extension CMarkNode {
    /// The document, quote or list item that a new paragraph goes in when cmark is at this node.
    ///
    /// cmark ends lists and thematic breaks only when it adds the next block.
    var paragraphContainer: CMarkNode? {
        let type = cmark_node_get_type(self)
        return type == CMARK_NODE_LIST || type == CMARK_NODE_THEMATIC_BREAK ? cmark_node_parent(self)?.paragraphContainer : self
    }

    /// The nodes below this one, each before its own children.
    var descendants: [CMarkNode] {
        guard let iterator = cmark_iter_new(self) else {
            return []
        }
        defer { cmark_iter_free(iterator) }
        var nodes: [CMarkNode] = []
        var event = cmark_iter_next(iterator)
        while event != CMARK_EVENT_DONE {
            if event == CMARK_EVENT_ENTER, let node = cmark_iter_get_node(iterator), node != self {
                nodes.append(node)
            }
            event = cmark_iter_next(iterator)
        }
        return nodes
    }

    /// Whether a footnote reference in this text is one, rather than a part of a bare address or an image description.
    var canHoldFootnoteReferences: Bool {
        var ancestor = cmark_node_parent(self)
        while let node = ancestor {
            let type = cmark_node_get_type(node)
            if type == CMARK_NODE_IMAGE || (type == CMARK_NODE_LINK && cmark_node_get_url(node).hasPlaceholder) {
                return false
            }
            ancestor = cmark_node_parent(node)
        }
        return true
    }
}

private extension String {
    /// Whether a line of text below this Markdown would continue a paragraph in it.
    var endsWithOpenParagraph: Bool {
        MarkdownCMark.withDocument(self + "text") { document in
            var block = document
            while [CMARK_NODE_DOCUMENT, CMARK_NODE_BLOCK_QUOTE, CMARK_NODE_LIST, CMARK_NODE_ITEM].contains(cmark_node_get_type(block)),
                  let child = cmark_node_last_child(block) {
                block = child
            }
            return cmark_node_get_type(block) == CMARK_NODE_PARAGRAPH && cmark_node_get_start_line(block) < cmark_node_get_end_line(block)
        } ?? false
    }

    var droppingTrailingBlankLines: String {
        guard let last = utf8.lastIndex(where: { !$0.isMarkdownSpace }) else {
            return ""
        }
        let end = utf8[last...].firstIndex(of: UInt8(ascii: "\n")).map { utf8.index(after: $0) } ?? endIndex
        return String(self[..<end])
    }
}

private extension Substring {
    /// Whether a quote with this first line is a GitHub alert.
    var startsAlert: Bool {
        let lines = ["NOTE", "TIP", "IMPORTANT", "WARNING", "CAUTION"].map { "[!\($0)]" }
        return lines.contains(String(trimmed.dropFirst()).trimmed.uppercased())
    }
}
