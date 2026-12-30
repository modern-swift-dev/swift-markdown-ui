internal import cmark_gfm
internal import cmark_gfm_extensions
import Foundation
internal import MarkdownUICore

/// A point where parsing a document can stop early.
enum ParseCheckpoint: Equatable {
    /// cmark finished parsing; no block has been converted yet.
    case parsed
    /// About to convert the top-level node at this index into a block.
    case beforeBlock(Int)
    /// Every block is converted; the color-scheme image scan is next.
    case beforeImageScan
}

extension [RawListItem] {
    /// Whether these items can be in a tight list.
    ///
    /// They can't if an item has more than one paragraph, or if Markdown needs a blank line between
    /// other blocks to keep them apart.
    var canBeTight: Bool {
        guard self.allSatisfy({ $0.children.filter(\.isParagraph).count <= 1 }) else {
            return false
        }
        let areParagraphs = self.allSatisfy { item in
            guard case .paragraph? = item.children.first else {
                return item.children.isEmpty
            }
            return item.children.count == 1
        }
        guard !areParagraphs else {
            return true
        }
        return UnsafeNode.makeDocument([.bulletedList(isTight: true, items: self)]) { document in
            document.children.allSatisfy { MarkdownWriter.canBeTight($0.children) }
        } ?? false
    }
}

extension [BlockNode] {
    init(markdown: String) {
        self.init(markdown: markdown) { _ in }
    }

    /// Parses a document like ``init(markdown:)``, rethrowing whatever `checkpoint` throws to stop early.
    init(markdown: String, checkpoint: (ParseCheckpoint) throws -> Void) rethrows {
        let blocks = try MarkdownCMark.withDocument(markdown) { document in
            try checkpoint(.parsed)
            var blocks: [BlockNode] = []
            for (index, child) in document.children.enumerated() {
                try checkpoint(.beforeBlock(index))
                if let block = BlockNode(unsafeNode: child) {
                    blocks.append(block)
                }
            }
            return blocks
        }
        self.init(blocks ?? .init())
    }

    /// Parses a document like ``init(markdown:)`` and also reports the source lines of each block.
    static func parseTopLevelBlocks(markdown: String) -> (blocks: [BlockNode], spans: [TopLevelBlockSpan]) {
        let parsed = MarkdownCMark.withDocument(markdown) { document in
            var blocks: [BlockNode] = []
            var lines: [(start: Int, end: Int, closesAtBlankLine: Bool)] = []
            var droppedPredecessor = false
            for child in document.children {
                guard let block = BlockNode(unsafeNode: child) else {
                    droppedPredecessor = true
                    continue
                }
                blocks.append(block)
                // A block whose real predecessor was dropped cannot be split at safely.
                lines.append((
                    start: droppedPredecessor ? 0 : Int(cmark_node_get_start_line(child)),
                    end: Int(cmark_node_get_end_line(child)),
                    closesAtBlankLine: child.closesAtBlankLine
                ))
                droppedPredecessor = false
            }
            return (blocks, lines)
        }
        guard let parsed else {
            return ([], [])
        }
        let (blocks, lines) = parsed
        let lineStarts = TopLevelBlockSpan.lineStartOffsets(in: markdown)
        func offset(ofLine line: Int) -> Int {
            line <= lineStarts.count ? lineStarts[line - 1] : markdown.utf8.count
        }
        let spans = lines.map { line in
            // Nodes that cmark synthesizes, like a paragraph split off a table header, report line 0.
            guard line.start >= 1, line.end >= line.start else {
                return TopLevelBlockSpan(start: nil, end: nil, closesAtBlankLine: line.closesAtBlankLine)
            }
            return TopLevelBlockSpan(
                start: offset(ofLine: line.start),
                end: offset(ofLine: line.end + 1),
                closesAtBlankLine: line.closesAtBlankLine
            )
        }
        return (blocks, spans)
    }

    func renderMarkdown() -> String {
        UnsafeNode.makeDocument(self) { document in
            MarkdownWriter.markdown(from: document, style: .init(hardBreak: .spaces, taskBulletIndent: 0))
        } ?? ""
    }

    func renderPlainText() -> String {
        UnsafeNode.makeDocument(self.removingMarkdownSyntax()) { document in
            document.prepareForPlainTextRendering()
            guard let buffer = cmark_render_plaintext(document, CMARK_OPT_DEFAULT, 0) else {
                return ""
            }
            defer { cmark_get_default_mem_allocator().pointee.free(buffer) }
            return String(cString: buffer)
        } ?? ""
    }

    func renderHTML() -> String {
        UnsafeNode.makeDocument(self.replacingBreaksInTables()) { document in
            document.prepareForHTMLRendering()
            guard let buffer = cmark_render_html(document, CMARK_OPT_DEFAULT, nil) else {
                return ""
            }
            defer { cmark_get_default_mem_allocator().pointee.free(buffer) }
            return String(cString: buffer)
        } ?? ""
    }
}

private extension [BlockNode] {
    /// Replaces the line breaks in table cells with spaces, because the HTML that stands for them in
    /// Markdown isn't shown in other formats.
    func replacingBreaksInTables() -> [BlockNode] {
        self.rewrite { (block: BlockNode) -> [BlockNode] in
            guard case let .table(columnAlignments, rows) = block else {
                return [block]
            }
            let newRows = rows.map { row in
                RawTableRow(cells: row.cells.map { RawTableCell(content: $0.content.replacingBreaks()) })
            }
            return [.table(columnAlignments: columnAlignments, rows: newRows)]
        }
    }

    /// Replaces the content that cmark writes with Markdown syntax in plain text.
    ///
    /// The rows of a table become lines of text with tabs between the cells, and struck text loses its tildes.
    func removingMarkdownSyntax() -> [BlockNode] {
        self.repeatingMaximumListNumber().rewrite { (block: BlockNode) -> [BlockNode] in
            guard case let .table(_, rows) = block else {
                return [block]
            }
            let lines = rows.map { row in
                let cells = row.cells.map { $0.content.removingHTML().replacingBreaks() }
                let line = [InlineNode](cells.joined(separator: [.text("\t")]))
                // cmark merges line breaks that have nothing between them.
                return line.renderPlainText().isEmpty ? [.text(" ")] : line
            }
            return [.paragraph(content: [InlineNode](lines.joined(separator: [.lineBreak])))]
        }
        .rewrite { (inline: InlineNode) -> [InlineNode] in
            guard case let .strikethrough(children) = inline else {
                return [inline]
            }
            return children
        }
    }
}

private extension [BlockNode] {
    /// Gives list items past the highest number a list of their own, because cmark would keep counting.
    func repeatingMaximumListNumber() -> [BlockNode] {
        self.rewrite { (block: BlockNode) -> [BlockNode] in
            guard case let .numberedList(isTight, start, items) = block else {
                return [block]
            }
            let maximum = MarkdownWriter.maximumListNumber
            let count = maximum - MarkdownWriter.listNumber(start: start, index: 0) + 1
            guard items.count > count else {
                return [block]
            }
            return [.numberedList(isTight: isTight, start: start, items: items.dropLast(items.count - count))]
                + items.dropFirst(count).map { .numberedList(isTight: isTight, start: maximum, items: [$0]) }
        }
    }
}

private extension [InlineNode] {
    func replacingBreaks() -> [InlineNode] {
        self.rewrite { inline in
            switch inline {
                case .softBreak,
                     .lineBreak: [.text(" ")]
                default: [inline]
            }
        }
    }

    /// Removes the HTML, but keeps `<br>` tags, the only line breaks that Markdown has in table cells.
    func removingHTML() -> [InlineNode] {
        self.rewrite { inline in
            guard case let .html(html) = inline else {
                return [inline]
            }
            return HTMLTag(html)?.name.lowercased() == "br" ? [.lineBreak] : []
        }
    }
}

private extension BlockNode {
    init?(unsafeNode: UnsafeNode) {
        switch unsafeNode.nodeType {
            case .blockquote:
                self = .blockquote(children: unsafeNode.children.compactMap(BlockNode.init(unsafeNode:)))
            case .list:
                if unsafeNode.listType == CMARK_BULLET_LIST,
                   unsafeNode.children.allSatisfy(\.isTaskListItem) {
                    self = .taskList(
                        isTight: unsafeNode.isTightList,
                        items: unsafeNode.children.map(RawTaskListItem.init(unsafeNode:))
                    )
                } else {
                    switch unsafeNode.listType {
                        case CMARK_BULLET_LIST:
                            self = .bulletedList(
                                isTight: unsafeNode.isTightList,
                                items: unsafeNode.children.map(RawListItem.init(unsafeNode:))
                            )
                        case CMARK_ORDERED_LIST:
                            self = .numberedList(
                                isTight: unsafeNode.isTightList,
                                start: unsafeNode.listStart,
                                items: unsafeNode.children.map(RawListItem.init(unsafeNode:))
                            )
                        default:
                            fatalError("cmark reported a list node without a list type.")
                    }
                }
            case .codeBlock:
                self = .codeBlock(fenceInfo: unsafeNode.fenceInfo, content: unsafeNode.literal ?? "")
            case .htmlBlock:
                self = .htmlBlock(content: unsafeNode.literal ?? "")
            case .paragraph:
                self = .paragraph(content: unsafeNode.children.compactMap(InlineNode.init(unsafeNode:)))
            case .heading:
                self = .heading(
                    level: unsafeNode.headingLevel,
                    content: unsafeNode.children.compactMap(InlineNode.init(unsafeNode:))
                )
            case .table:
                self = .table(
                    columnAlignments: unsafeNode.tableAlignments,
                    rows: unsafeNode.children.map(RawTableRow.init(unsafeNode:))
                )
            case .thematicBreak:
                self = .thematicBreak
            default:
                // `MarkdownCMark` replaces nodes of other types with their contents.
                return nil
        }
    }
}

private extension RawListItem {
    init(unsafeNode: UnsafeNode) {
        guard unsafeNode.nodeType == .item || unsafeNode.nodeType == .taskListItem else {
            fatalError("Expected a list item but got a '\(unsafeNode.nodeType)' instead.")
        }
        self.init(
            children: unsafeNode.children.compactMap(BlockNode.init(unsafeNode:)),
            isCompleted: unsafeNode.isTaskListItem ? unsafeNode.isTaskListItemChecked : nil
        )
    }
}

private extension RawTaskListItem {
    init(unsafeNode: UnsafeNode) {
        guard unsafeNode.nodeType == .taskListItem || unsafeNode.nodeType == .item else {
            fatalError("Expected a list item but got a '\(unsafeNode.nodeType)' instead.")
        }
        self.init(
            isCompleted: unsafeNode.isTaskListItemChecked,
            children: unsafeNode.children.compactMap(BlockNode.init(unsafeNode:))
        )
    }
}

private extension RawTableRow {
    init(unsafeNode: UnsafeNode) {
        guard unsafeNode.nodeType == .tableRow || unsafeNode.nodeType == .tableHead else {
            fatalError("Expected a table row but got a '\(unsafeNode.nodeType)' instead.")
        }
        self.init(cells: unsafeNode.children.map(RawTableCell.init(unsafeNode:)))
    }
}

private extension RawTableCell {
    init(unsafeNode: UnsafeNode) {
        guard unsafeNode.nodeType == .tableCell else {
            fatalError("Expected a table cell but got a '\(unsafeNode.nodeType)' instead.")
        }
        self.init(content: unsafeNode.children.compactMap(InlineNode.init(unsafeNode:)))
    }
}

private extension InlineNode {
    init?(unsafeNode: UnsafeNode) {
        switch unsafeNode.nodeType {
            case .text:
                // The autolink extension leaves empty text next to links.
                guard let text = unsafeNode.literal, !text.isEmpty else {
                    return nil
                }
                self = .text(text)
            case .softBreak:
                self = .softBreak
            case .lineBreak:
                self = .lineBreak
            case .code:
                self = .code(unsafeNode.literal ?? "")
            case .html:
                self = .html(unsafeNode.literal ?? "")
            case .emphasis:
                self = .emphasis(children: unsafeNode.children.compactMap(InlineNode.init(unsafeNode:)))
            case .strong:
                self = .strong(children: unsafeNode.children.compactMap(InlineNode.init(unsafeNode:)))
            case .strikethrough:
                self = .strikethrough(children: unsafeNode.children.compactMap(InlineNode.init(unsafeNode:)))
            case .link:
                self = .link(
                    destination: unsafeNode.url ?? "",
                    title: unsafeNode.title ?? "",
                    children: unsafeNode.children.compactMap(InlineNode.init(unsafeNode:))
                )
            case .image:
                self = .image(
                    source: unsafeNode.url ?? "",
                    title: unsafeNode.title ?? "",
                    children: unsafeNode.children.compactMap(InlineNode.init(unsafeNode:))
                )
            default:
                // `MarkdownCMark` replaces nodes of other types with their contents.
                return nil
        }
    }
}

private typealias UnsafeNode = CMarkNode

private extension UnsafeNode {
    /// cmark's plain text renderer writes task items as bullets even inside ordered lists, so this
    /// turns them into ordinary numbered items with a literal checkbox prefix instead.
    func prepareForPlainTextRendering() {
        switch cmark_node_get_type(self) {
            case CMARK_NODE_DOCUMENT,
                 CMARK_NODE_BLOCK_QUOTE,
                 CMARK_NODE_LIST:
                break
            case CMARK_NODE_ITEM:
                // Only task items receive a syntax extension when constructing this tree.
                if cmark_node_get_syntax_extension(self) != nil,
                   let parent = cmark_node_parent(self), parent.listType == CMARK_ORDERED_LIST {
                    // An item that does not start with a paragraph (for example an empty one)
                    // gets a new paragraph to hold the checkbox.
                    let paragraph: UnsafeNode?
                    if let first = cmark_node_first_child(self), cmark_node_get_type(first) == CMARK_NODE_PARAGRAPH {
                        paragraph = first
                    } else if let created = cmark_node_new(CMARK_NODE_PARAGRAPH) {
                        cmark_node_prepend_child(self, created)
                        paragraph = created
                    } else {
                        paragraph = nil
                    }
                    if let paragraph, let marker = cmark_node_new(CMARK_NODE_TEXT) {
                        marker.setLiteral(self.isTaskListItemChecked ? "[x] " : "[ ] ")
                        cmark_node_prepend_child(paragraph, marker)
                        cmark_node_set_syntax_extension(self, nil)
                    }
                }
            default:
                // Other blocks cannot contain nested list blocks.
                return
        }
        for child in self.children {
            child.prepareForPlainTextRendering()
        }
    }

    /// cmark writes no tags for table cells that its parser didn't make, and has no setter for their
    /// column. So this replaces tables with custom nodes, which write the tags they are given.
    func prepareForHTMLRendering() {
        for child in self.children {
            switch child.nodeType {
                case .blockquote,
                     .list,
                     .item,
                     .taskListItem:
                    child.prepareForHTMLRendering()
                case .table:
                    if let table = child.makeHTMLTable() {
                        cmark_node_replace(child, table)
                        cmark_node_free(child)
                    }
                default:
                    // Other blocks cannot contain tables.
                    break
            }
        }
    }

    /// Moves the contents of this table's cells to a new custom block.
    private func makeHTMLTable() -> UnsafeNode? {
        guard let table = UnsafeNode.makeCustom(CMARK_NODE_CUSTOM_BLOCK, start: "<table>", end: "</table>"),
              let head = UnsafeNode.makeCustom(CMARK_NODE_CUSTOM_BLOCK, start: "<thead>", end: "</thead>"),
              let body = UnsafeNode.makeCustom(CMARK_NODE_CUSTOM_BLOCK, start: "<tbody>", end: "</tbody>") else {
            return nil
        }
        let alignments = self.tableAlignments
        for row in self.children {
            let isHeader = cmark_gfm_extensions_get_table_row_is_header(row) != 0
            let tag = isHeader ? "th" : "td"
            guard let htmlRow = UnsafeNode.makeCustom(CMARK_NODE_CUSTOM_BLOCK, start: "<tr>", end: "</tr>") else {
                continue
            }
            cmark_node_append_child(isHeader ? head : body, htmlRow)
            for (cell, alignment) in zip(row.children, alignments) {
                let start = "<\(tag)\(alignment.htmlAttribute)>"
                // An inline adds no line breaks around the content.
                guard let htmlCell = UnsafeNode.makeCustom(CMARK_NODE_CUSTOM_INLINE, start: start, end: "</\(tag)>\n") else {
                    continue
                }
                cmark_node_append_child(htmlRow, htmlCell)
                for inline in cell.children {
                    cmark_node_append_child(htmlCell, inline)
                }
            }
        }
        for section in [head, body] {
            if cmark_node_first_child(section) == nil {
                cmark_node_free(section)
            } else {
                cmark_node_append_child(table, section)
            }
        }
        return table
    }

    /// Creates a node that writes the given HTML, which must be safe, around its children.
    private static func makeCustom(_ type: cmark_node_type, start: String, end: String) -> UnsafeNode? {
        guard let node = cmark_node_new(type) else {
            return nil
        }
        cmark_node_set_on_enter(node, start)
        cmark_node_set_on_exit(node, end)
        return node
    }

    var nodeType: NodeType {
        let type = cmark_node_get_type(self)
        switch type {
            case CMARK_NODE_DOCUMENT: return .document
            case CMARK_NODE_BLOCK_QUOTE: return .blockquote
            case CMARK_NODE_LIST: return .list
            case CMARK_NODE_ITEM:
                // The task list extension is the only one cmark attaches to list items.
                return cmark_node_get_syntax_extension(self) == nil ? .item : .taskListItem
            case CMARK_NODE_CODE_BLOCK: return .codeBlock
            case CMARK_NODE_HTML_BLOCK: return .htmlBlock
            case CMARK_NODE_CUSTOM_BLOCK: return .customBlock
            case CMARK_NODE_PARAGRAPH: return .paragraph
            case CMARK_NODE_HEADING: return .heading
            case CMARK_NODE_THEMATIC_BREAK: return .thematicBreak
            case CMARK_NODE_TEXT: return .text
            case CMARK_NODE_SOFTBREAK: return .softBreak
            case CMARK_NODE_LINEBREAK: return .lineBreak
            case CMARK_NODE_CODE: return .code
            case CMARK_NODE_HTML_INLINE: return .html
            case CMARK_NODE_CUSTOM_INLINE: return .customInline
            case CMARK_NODE_EMPH: return .emphasis
            case CMARK_NODE_STRONG: return .strong
            case CMARK_NODE_LINK: return .link
            case CMARK_NODE_IMAGE: return .image
            default:
                break
        }
        // Extensions register their types at run time, so they can't be `switch` constants above.
        let extensionTypes = CMarkExtensionNodeTypes.shared
        switch type {
            case extensionTypes.table: return .table
            case extensionTypes.tableRow: return .tableRow
            case extensionTypes.tableCell: return .tableCell
            case extensionTypes.strikethrough: return .strikethrough
            default:
                let typeString = String(cString: cmark_node_get_type_string(self))
                guard let nodeType = NodeType(rawValue: typeString) else {
                    fatalError("Unknown node type '\(typeString)' found.")
                }
                return nodeType
        }
    }

    /// Whether a following blank line closes this top-level block and leaves no other block open.
    var closesAtBlankLine: Bool {
        switch cmark_node_get_type(self) {
            case CMARK_NODE_PARAGRAPH,
                 CMARK_NODE_HEADING,
                 CMARK_NODE_THEMATIC_BREAK:
                true
            default:
                false
        }
    }

    var children: UnsafeNodeSequence {
        .init(cmark_node_first_child(self))
    }

    var literal: String? {
        cmark_node_get_literal(self).map(String.init(cString:))
    }

    var url: String? {
        cmark_node_get_url(self).map(String.init(cString:))
    }

    var title: String? {
        cmark_node_get_title(self).map(String.init(cString:))
    }

    var isTaskListItem: Bool {
        self.nodeType == .taskListItem
    }

    var listType: cmark_list_type {
        cmark_node_get_list_type(self)
    }

    var listStart: Int {
        Int(cmark_node_get_list_start(self))
    }

    var isTaskListItemChecked: Bool {
        cmark_gfm_extensions_get_tasklist_item_checked(self)
    }

    var isTightList: Bool {
        cmark_node_get_list_tight(self) != 0
    }

    var fenceInfo: String? {
        // cmark returns an empty string for a code block without an info string.
        cmark_node_get_fence_info(self).map(String.init(cString:)).flatMap { $0.isEmpty ? nil : $0 }
    }

    var headingLevel: Int {
        Int(cmark_node_get_heading_level(self))
    }

    var tableColumns: Int {
        Int(cmark_gfm_extensions_get_table_columns(self))
    }

    var tableAlignments: [RawTableColumnAlignment] {
        (0 ..< self.tableColumns).map { column in
            let ascii = cmark_gfm_extensions_get_table_alignments(self)[column]
            let scalar = UnicodeScalar(ascii)
            let character = Character(scalar)
            return .init(rawValue: character) ?? .none
        }
    }

    static func makeDocument<ResultType>(
        _ blocks: [BlockNode],
        body: (UnsafeNode) throws -> ResultType
    ) rethrows -> ResultType? {
        cmark_gfm_core_extensions_ensure_registered()
        guard let document = cmark_node_new(CMARK_NODE_DOCUMENT) else {
            return nil
        }
        blocks.lazy.compactMap(UnsafeNode.make).forEach { cmark_node_append_child(document, $0) }

        defer { cmark_node_free(document) }
        return try body(document)
    }

    static func make(_ block: BlockNode) -> UnsafeNode? {
        switch block {
            case let .blockquote(children):
                guard let node = cmark_node_new(CMARK_NODE_BLOCK_QUOTE) else {
                    return nil
                }
                children.lazy.compactMap(UnsafeNode.make).forEach { cmark_node_append_child(node, $0) }
                return node
            case let .bulletedList(isTight, items):
                guard let node = cmark_node_new(CMARK_NODE_LIST) else {
                    return nil
                }
                cmark_node_set_list_type(node, CMARK_BULLET_LIST)
                cmark_node_set_list_tight(node, isTight ? 1 : 0)
                items.lazy.compactMap(UnsafeNode.make).forEach { cmark_node_append_child(node, $0) }
                return node
            case let .numberedList(isTight, start, items):
                guard let node = cmark_node_new(CMARK_NODE_LIST) else {
                    return nil
                }
                cmark_node_set_list_type(node, CMARK_ORDERED_LIST)
                cmark_node_set_list_tight(node, isTight ? 1 : 0)
                cmark_node_set_list_start(node, Int32(clamping: start))
                items.lazy.compactMap(UnsafeNode.make).forEach { cmark_node_append_child(node, $0) }
                return node
            case let .taskList(isTight, items):
                guard let node = cmark_node_new(CMARK_NODE_LIST) else {
                    return nil
                }
                cmark_node_set_list_type(node, CMARK_BULLET_LIST)
                cmark_node_set_list_tight(node, isTight ? 1 : 0)
                items.lazy.compactMap(UnsafeNode.make).forEach { cmark_node_append_child(node, $0) }
                return node
            case let .codeBlock(fenceInfo, content):
                guard let node = cmark_node_new(CMARK_NODE_CODE_BLOCK) else {
                    return nil
                }
                if let fenceInfo {
                    node.setFenceInfo(fenceInfo)
                }
                node.setLiteral(content)
                return node
            case let .htmlBlock(content):
                guard let node = cmark_node_new(CMARK_NODE_HTML_BLOCK) else {
                    return nil
                }
                node.setLiteral(content)
                return node
            case let .paragraph(content):
                guard let node = cmark_node_new(CMARK_NODE_PARAGRAPH) else {
                    return nil
                }
                content.lazy.compactMap(UnsafeNode.make).forEach { cmark_node_append_child(node, $0) }
                return node
            case let .heading(level, content, _):
                guard let node = cmark_node_new(CMARK_NODE_HEADING) else {
                    return nil
                }
                cmark_node_set_heading_level(node, Int32(level))
                content.lazy.compactMap(UnsafeNode.make).forEach { cmark_node_append_child(node, $0) }
                return node
            case let .table(columnAlignments, rows):
                return self.makeTable(columnAlignments: columnAlignments, rows: rows)
            case .thematicBreak:
                guard let node = cmark_node_new(CMARK_NODE_THEMATIC_BREAK) else {
                    return nil
                }
                return node
        }
    }

    static func makeTable(
        columnAlignments: [RawTableColumnAlignment],
        rows: [RawTableRow]
    ) -> UnsafeNode? {
        guard let table = cmark_find_syntax_extension("table"),
              let node = cmark_node_new_with_ext(CMarkExtensionNodeTypes.shared.table, table) else {
            return nil
        }
        // The parser wouldn't take a wider table for one, so the cells beyond the limit are dropped.
        var alignments = columnAlignments.prefix(MarkdownWriter.maximumTableColumnCount).map { $0.rawValue.asciiValue ?? 0 }
        cmark_gfm_extensions_set_table_columns(node, UInt16(alignments.count))
        cmark_gfm_extensions_set_table_alignments(node, UInt16(alignments.count), &alignments)
        for row in rows {
            let cells = row.cells.prefix(MarkdownWriter.maximumTableColumnCount)
            if let row = UnsafeNode.make(RawTableRow(cells: Array(cells))) {
                cmark_node_append_child(node, row)
            }
        }
        if let header = cmark_node_first_child(node) {
            cmark_gfm_extensions_set_table_row_is_header(header, 1)
        }
        return node
    }

    static func make(_ item: RawListItem) -> UnsafeNode? {
        if let isCompleted = item.isCompleted {
            return self.make(RawTaskListItem(isCompleted: isCompleted, children: item.children))
        }
        guard let node = cmark_node_new(CMARK_NODE_ITEM) else {
            return nil
        }
        item.children.lazy.compactMap(UnsafeNode.make).forEach { cmark_node_append_child(node, $0) }
        return node
    }

    static func make(_ item: RawTaskListItem) -> UnsafeNode? {
        guard let tasklist = cmark_find_syntax_extension("tasklist"),
              let node = cmark_node_new_with_ext(CMARK_NODE_ITEM, tasklist) else {
            return nil
        }
        cmark_gfm_extensions_set_tasklist_item_checked(node, item.isCompleted)
        item.children.lazy.compactMap(UnsafeNode.make).forEach { cmark_node_append_child(node, $0) }
        return node
    }

    static func make(_ tableRow: RawTableRow) -> UnsafeNode? {
        guard let table = cmark_find_syntax_extension("table"),
              let node = cmark_node_new_with_ext(CMarkExtensionNodeTypes.shared.tableRow, table) else {
            return nil
        }
        tableRow.cells.lazy.compactMap(UnsafeNode.make).forEach { cmark_node_append_child(node, $0) }
        return node
    }

    static func make(_ tableCell: RawTableCell) -> UnsafeNode? {
        guard let table = cmark_find_syntax_extension("table"),
              let node = cmark_node_new_with_ext(CMarkExtensionNodeTypes.shared.tableCell, table) else {
            return nil
        }
        tableCell.content.lazy.compactMap(UnsafeNode.make).forEach { node.appendCellContent($0) }
        return node
    }

    static func make(_ inline: InlineNode) -> UnsafeNode? {
        switch inline {
            case let .text(content):
                guard let node = cmark_node_new(CMARK_NODE_TEXT) else {
                    return nil
                }
                node.setLiteral(content)
                return node
            case .softBreak:
                return cmark_node_new(CMARK_NODE_SOFTBREAK)
            case .lineBreak:
                return cmark_node_new(CMARK_NODE_LINEBREAK)
            case let .code(content):
                guard let node = cmark_node_new(CMARK_NODE_CODE) else {
                    return nil
                }
                node.setLiteral(content)
                return node
            case let .html(content):
                guard let node = cmark_node_new(CMARK_NODE_HTML_INLINE) else {
                    return nil
                }
                node.setLiteral(content)
                return node
            case let .emphasis(children):
                guard let node = cmark_node_new(CMARK_NODE_EMPH) else {
                    return nil
                }
                children.lazy.compactMap(UnsafeNode.make).forEach { cmark_node_append_child(node, $0) }
                return node
            case let .strong(children):
                guard let node = cmark_node_new(CMARK_NODE_STRONG) else {
                    return nil
                }
                children.lazy.compactMap(UnsafeNode.make).forEach { cmark_node_append_child(node, $0) }
                return node
            case let .strikethrough(children):
                guard let strikethrough = cmark_find_syntax_extension("strikethrough"),
                      let node = cmark_node_new_with_ext(
                          CMarkExtensionNodeTypes.shared.strikethrough, strikethrough
                      ) else {
                    return nil
                }
                children.lazy.compactMap(UnsafeNode.make).forEach { cmark_node_append_child(node, $0) }
                return node
            case let .link(destination, title, children):
                guard let node = cmark_node_new(CMARK_NODE_LINK) else {
                    return nil
                }
                node.setURL(destination)
                node.setTitle(title)
                children.lazy.compactMap(UnsafeNode.make).forEach { cmark_node_append_child(node, $0) }
                return node
            case let .image(source, title, children):
                guard let node = cmark_node_new(CMARK_NODE_IMAGE) else {
                    return nil
                }
                node.setURL(source)
                node.setTitle(title)
                children.lazy.compactMap(UnsafeNode.make).forEach { cmark_node_append_child(node, $0) }
                return node
        }
    }
}

/// The source lines that a top-level block occupies, as UTF-8 offsets.
struct TopLevelBlockSpan: Equatable {
    /// The offset where the block's first line starts, or `nil` if cmark reported no position.
    var start: Int?
    /// The offset where the line after the block's last line starts, or `nil` if cmark reported no position.
    var end: Int?
    /// Whether a following blank line closes the block and leaves no other block open.
    var closesAtBlankLine: Bool

    func shifted(by offset: Int) -> Self {
        .init(start: self.start.map { $0 + offset }, end: self.end.map { $0 + offset }, closesAtBlankLine: self.closesAtBlankLine)
    }

    /// The offsets where each line starts, splitting lines at `\n`, `\r\n`, and `\r` like cmark does.
    static func lineStartOffsets(in source: String) -> [Int] {
        var source = source
        return source.withUTF8 { bytes in
            var starts = [0]
            var index = 0
            while index < bytes.count {
                switch bytes[index] {
                    case 0x0A:
                        starts.append(index + 1)
                    case 0x0D:
                        if index + 1 < bytes.count, bytes[index + 1] == 0x0A {
                            index += 1
                        }
                        starts.append(index + 1)
                    default:
                        break
                }
                index += 1
            }
            return starts
        }
    }
}

private extension RawTableColumnAlignment {
    var htmlAttribute: String {
        switch self {
            case .none: ""
            case .left: " align=\"left\""
            case .center: " align=\"center\""
            case .right: " align=\"right\""
        }
    }
}

private enum NodeType: String {
    case document
    case blockquote = "block_quote"
    case list
    case item
    case codeBlock = "code_block"
    case htmlBlock = "html_block"
    case customBlock = "custom_block"
    case paragraph
    case heading
    case thematicBreak = "thematic_break"
    case text
    case softBreak = "softbreak"
    case lineBreak = "linebreak"
    case code
    case html = "html_inline"
    case customInline = "custom_inline"
    case emphasis = "emph"
    case strong
    case link
    case image
    case inlineAttributes = "attribute"
    case none = "NONE"
    case unknown = "<unknown>"

    // Extensions

    case strikethrough
    case table
    case tableHead = "table_header"
    case tableRow = "table_row"
    case tableCell = "table_cell"
    case taskListItem = "tasklist"
}

private struct UnsafeNodeSequence: Sequence {
    struct Iterator: IteratorProtocol {
        private var node: UnsafeNode?

        init(_ node: UnsafeNode?) {
            self.node = node
        }

        mutating func next() -> UnsafeNode? {
            guard let node else {
                return nil
            }
            defer { self.node = cmark_node_next(node) }
            return node
        }
    }

    private let node: UnsafeNode?

    init(_ node: UnsafeNode?) {
        self.node = node
    }

    func makeIterator() -> Iterator {
        .init(self.node)
    }
}
