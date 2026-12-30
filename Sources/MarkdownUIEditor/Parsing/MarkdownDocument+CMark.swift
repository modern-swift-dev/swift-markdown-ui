internal import cmark_gfm
internal import cmark_gfm_extensions
import Foundation
internal import MarkdownUICore

public extension MarkdownDocument {
    /// Parses GitHub Flavored Markdown into the editor's structured document model.
    ///
    /// Front matter, footnotes, GitHub alerts and link definitions that no link uses are kept as raw
    /// source, in ``MarkdownBlock/html(_:)`` and ``MarkdownInline/html(_:)``. Other unsupported nodes
    /// are omitted rather than represented as invalid model values.
    init(markdown: String) {
        self = CMarkDocument.parse(markdown) ?? MarkdownDocument()
    }

    /// Serializes the document as normalized GitHub Flavored Markdown.
    var markdown: String {
        CMarkDocument.render(limitingNesting()) ?? ""
    }
}

/// Thin ownership wrapper around cmark-gfm parsing and rendering calls.
private enum CMarkDocument {
    /// Parses source with the editor's enabled GFM extensions.
    static func parse(_ markdown: String) -> MarkdownDocument? {
        let (frontMatter, markdown) = markdown.normalizingLineEndings.separatingFrontMatter
        return RawSourceParser.withDocument(String(markdown)) { root in
            MarkdownDocument(blocks: (frontMatter.map { [.html($0)] } ?? []) + root.children.markdownBlocks)
        }
    }

    /// Builds a cmark tree from the model and writes it as Markdown.
    static func render(_ document: MarkdownDocument) -> String? {
        cmark_gfm_core_extensions_ensure_registered()

        guard let root = cmark_node_new(CMARK_NODE_DOCUMENT) else {
            return nil
        }
        defer { cmark_node_free(root) }

        for block in document.blocks {
            guard let child = CMarkNode.make(block) else {
                continue
            }
            cmark_node_append_child(root, child)
        }

        return MarkdownWriter.markdown(from: root, style: .init(hardBreak: .backslash, taskBulletIndent: 2))
    }
}

private extension MarkdownBlock {
    init?(cmarkNode node: CMarkNode) {
        switch node.type {
            case .blockquote:
                self = .blockquote(node.children.editableBlocks)
            case .list:
                let kind: MarkdownListKind
                switch cmark_node_get_list_type(node) {
                    case CMARK_BULLET_LIST:
                        kind = .unordered
                    case CMARK_ORDERED_LIST:
                        kind = .ordered(start: Int(cmark_node_get_list_start(node)))
                    default:
                        return nil
                }
                let items = node.children.compactMap(MarkdownListItem.init(cmarkNode:))
                self = .list(.init(kind: kind, isTight: cmark_node_get_list_tight(node) != 0, items: items))
            case .codeBlock:
                self = .codeBlock(info: node.optionalFenceInfo, content: node.literal ?? "")
            case .htmlBlock:
                self = .html(node.literal ?? "")
            case .paragraph:
                self = .paragraph(node.children.compactMap(MarkdownInline.init(cmarkNode:)))
            case .heading:
                guard let level = MarkdownHeadingLevel(rawValue: Int(cmark_node_get_heading_level(node))) else {
                    return nil
                }
                self = .heading(level: level, content: node.children.compactMap(MarkdownInline.init(cmarkNode:)))
            case .table:
                let tableRows = Array(node.children)
                guard let headerNode = tableRows.first else {
                    return nil
                }
                let header = MarkdownTableRow(cmarkNode: headerNode)
                let rows = tableRows.dropFirst().map(MarkdownTableRow.init(cmarkNode:))
                self = .table(.init(alignments: node.tableAlignments, header: header, rows: rows))
            case .thematicBreak:
                self = .thematicBreak
            default:
                return nil
        }
    }
}

private extension MarkdownListItem {
    init?(cmarkNode node: CMarkNode) {
        guard node.type == .item || node.type == .taskListItem else {
            return nil
        }
        let taskState: MarkdownTaskState? = switch node.type {
            case .taskListItem:
                cmark_gfm_extensions_get_tasklist_item_checked(node) ? .checked : .unchecked
            default:
                nil
        }
        let blocks = node.children.editableBlocks
        self.init(
            taskState: taskState,
            // An empty item that directly follows a paragraph is written with a space as its text.
            blocks: blocks == [.paragraph([.text(" ")])] ? [.paragraph([])] : blocks
        )
    }
}

private extension MarkdownTableRow {
    init(cmarkNode node: CMarkNode) {
        self.init(cells: node.children.map(MarkdownTableCell.init(cmarkNode:)))
    }
}

private extension MarkdownTableCell {
    init(cmarkNode node: CMarkNode) {
        self.init(content: node.children.compactMap(MarkdownInline.init(cmarkNode:)))
    }
}

private extension MarkdownInline {
    init?(cmarkNode node: CMarkNode) {
        switch node.type {
            case .text:
                // The autolink extension leaves empty text next to links.
                guard let text = node.literal, !text.isEmpty else {
                    return nil
                }
                self = .text(text)
            case .softBreak:
                self = .softBreak
            case .lineBreak:
                self = .lineBreak
            case .code:
                self = .code(node.literal ?? "")
            case .htmlInline:
                self = .html(node.literal ?? "")
            case .emphasis:
                self = .emphasis(node.children.compactMap(MarkdownInline.init(cmarkNode:)))
            case .strong:
                self = .strong(node.children.compactMap(MarkdownInline.init(cmarkNode:)))
            case .strikethrough:
                self = .strikethrough(node.children.compactMap(MarkdownInline.init(cmarkNode:)))
            case .link:
                self = .link(
                    destination: node.url ?? "",
                    title: node.optionalTitle,
                    children: node.children.compactMap(MarkdownInline.init(cmarkNode:))
                )
            case .image:
                self = .image(
                    source: node.url ?? "",
                    title: node.optionalTitle,
                    children: node.children.compactMap(MarkdownInline.init(cmarkNode:))
                )
            default:
                return nil
        }
    }
}

private extension CMarkNode {
    var type: CMarkNodeType {
        let type = cmark_node_get_type(self)
        switch type {
            case CMARK_NODE_BLOCK_QUOTE: return .blockquote
            case CMARK_NODE_LIST: return .list
            case CMARK_NODE_ITEM:
                // The task list extension is the only one cmark attaches to list items.
                return cmark_node_get_syntax_extension(self) == nil ? .item : .taskListItem
            case CMARK_NODE_CODE_BLOCK: return .codeBlock
            case CMARK_NODE_HTML_BLOCK: return .htmlBlock
            case CMARK_NODE_PARAGRAPH: return .paragraph
            case CMARK_NODE_HEADING: return .heading
            case CMARK_NODE_THEMATIC_BREAK: return .thematicBreak
            case CMARK_NODE_TEXT: return .text
            case CMARK_NODE_SOFTBREAK: return .softBreak
            case CMARK_NODE_LINEBREAK: return .lineBreak
            case CMARK_NODE_CODE: return .code
            case CMARK_NODE_HTML_INLINE: return .htmlInline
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
            default: return CMarkNodeType(rawValue: String(cString: cmark_node_get_type_string(self))) ?? .unknown
        }
    }

    var children: CMarkNodeSequence {
        CMarkNodeSequence(cmark_node_first_child(self))
    }

    var literal: String? {
        cmark_node_get_literal(self).map(String.init(cString:))
    }

    var url: String? {
        cmark_node_get_url(self).map(String.init(cString:))
    }

    var optionalTitle: String? {
        cmark_node_get_title(self).map(String.init(cString:)).flatMap { $0.isEmpty ? nil : $0 }
    }

    var optionalFenceInfo: String? {
        cmark_node_get_fence_info(self).map(String.init(cString:)).flatMap { $0.isEmpty ? nil : $0 }
    }

    var tableAlignments: [MarkdownTableAlignment] {
        let count = Int(cmark_gfm_extensions_get_table_columns(self))
        guard count > 0, let values = cmark_gfm_extensions_get_table_alignments(self) else {
            return []
        }
        return (0 ..< count).map { index in
            MarkdownTableAlignment(rawValue: Character(UnicodeScalar(values[index]))) ?? .none
        }
    }

    static func make(_ block: MarkdownBlock) -> CMarkNode? {
        switch block {
            case let .blockquote(blocks):
                guard let node = cmark_node_new(CMARK_NODE_BLOCK_QUOTE) else {
                    return nil
                }
                append(blocks.compactMap(make), to: node)
                return node
            case let .list(list):
                guard let node = cmark_node_new(CMARK_NODE_LIST) else {
                    return nil
                }
                switch list.kind {
                    case .unordered:
                        cmark_node_set_list_type(node, CMARK_BULLET_LIST)
                    case let .ordered(start):
                        cmark_node_set_list_type(node, CMARK_ORDERED_LIST)
                        cmark_node_set_list_start(node, Int32(clamping: start))
                }
                cmark_node_set_list_tight(node, list.isTight ? 1 : 0)
                append(list.items.compactMap(make), to: node)
                return node
            case let .codeBlock(info, content):
                guard let node = cmark_node_new(CMARK_NODE_CODE_BLOCK) else {
                    return nil
                }
                if let info {
                    node.setFenceInfo(info)
                }
                node.setLiteral(content)
                return node
            case let .html(content):
                guard let node = cmark_node_new(CMARK_NODE_HTML_BLOCK) else {
                    return nil
                }
                node.setLiteral(content)
                return node
            case let .paragraph(content):
                guard let node = cmark_node_new(CMARK_NODE_PARAGRAPH) else {
                    return nil
                }
                append(MarkdownEditingEngine.normalized(content).compactMap(make), to: node)
                return node
            case let .heading(level, content):
                guard let node = cmark_node_new(CMARK_NODE_HEADING) else {
                    return nil
                }
                cmark_node_set_heading_level(node, Int32(level.rawValue))
                // An ATX heading ends at the first line break.
                let inlines = MarkdownEditingEngine.normalized(MarkdownEditingEngine.joiningLines(content))
                append(inlines.compactMap(make), to: node)
                return node
            case let .table(table):
                return make(table)
            case .thematicBreak:
                return cmark_node_new(CMARK_NODE_THEMATIC_BREAK)
        }
    }

    static func make(_ item: MarkdownListItem) -> CMarkNode? {
        let node: CMarkNode?
        if let taskState = item.taskState {
            node = cmark_node_new_with_ext(CMARK_NODE_ITEM, cmark_find_syntax_extension("tasklist"))
            if let node {
                cmark_gfm_extensions_set_tasklist_item_checked(node, taskState == .checked)
            }
        } else {
            node = cmark_node_new(CMARK_NODE_ITEM)
        }
        guard let node else {
            return nil
        }
        append(item.blocks.compactMap(make), to: node)
        return node
    }

    static func make(_ table: MarkdownTable) -> CMarkNode? {
        // Markdown drops the cells beyond the header's, so every row gets as many as the longest.
        // The parser wouldn't take a table with more columns than the maximum for one.
        let longest = ([table.alignments.count, table.header.cells.count] + table.rows.map(\.cells.count)).max() ?? 0
        let columnCount = min(longest, MarkdownWriter.maximumTableColumnCount)
        guard columnCount > 0, let tableExtension = cmark_find_syntax_extension("table"),
              let node = cmark_node_new_with_ext(CMarkExtensionNodeTypes.shared.table, tableExtension) else {
            return nil
        }
        cmark_gfm_extensions_set_table_columns(node, UInt16(columnCount))
        var alignments = table.alignments.prefix(columnCount).map { $0.rawValue.asciiValue ?? 0 }
        alignments += Array(repeating: 0, count: columnCount - alignments.count)
        cmark_gfm_extensions_set_table_alignments(node, UInt16(columnCount), &alignments)

        guard let header = make(table.header, columnCount: columnCount, tableExtension: tableExtension) else {
            cmark_node_free(node)
            return nil
        }
        cmark_gfm_extensions_set_table_row_is_header(header, 1)
        cmark_node_append_child(node, header)
        append(table.rows.compactMap { make($0, columnCount: columnCount, tableExtension: tableExtension) }, to: node)
        return node
    }

    static func make(
        _ row: MarkdownTableRow,
        columnCount: Int,
        tableExtension: UnsafeMutablePointer<cmark_syntax_extension>
    ) -> CMarkNode? {
        guard let node = cmark_node_new_with_ext(CMarkExtensionNodeTypes.shared.tableRow, tableExtension) else {
            return nil
        }
        let cells = row.cells.prefix(columnCount)
        let missingCells = Array(repeating: MarkdownTableCell(content: []), count: columnCount - cells.count)
        append((cells + missingCells).compactMap { make($0, tableExtension: tableExtension) }, to: node)
        return node
    }

    static func make(_ cell: MarkdownTableCell, tableExtension: UnsafeMutablePointer<cmark_syntax_extension>) -> CMarkNode? {
        guard let node = cmark_node_new_with_ext(CMarkExtensionNodeTypes.shared.tableCell, tableExtension) else {
            return nil
        }
        MarkdownEditingEngine.normalized(cell.content).compactMap(make).forEach(node.appendCellContent)
        return node
    }

    static func make(_ inline: MarkdownInline) -> CMarkNode? {
        switch inline {
            case let .text(content):
                return literalNode(CMARK_NODE_TEXT, content: content)
            case .softBreak:
                return cmark_node_new(CMARK_NODE_SOFTBREAK)
            case .lineBreak:
                return cmark_node_new(CMARK_NODE_LINEBREAK)
            case let .code(content):
                return literalNode(CMARK_NODE_CODE, content: content)
            case let .html(content):
                return literalNode(CMARK_NODE_HTML_INLINE, content: content)
            case let .emphasis(children):
                return containerNode(CMARK_NODE_EMPH, children: children)
            case let .strong(children):
                return containerNode(CMARK_NODE_STRONG, children: children)
            case let .strikethrough(children):
                guard let syntaxExtension = cmark_find_syntax_extension("strikethrough"),
                      let node = cmark_node_new_with_ext(CMarkExtensionNodeTypes.shared.strikethrough, syntaxExtension) else {
                    return nil
                }
                append(children.compactMap(make), to: node)
                return node
            case let .link(destination, title, children):
                guard let node = containerNode(CMARK_NODE_LINK, children: children) else {
                    return nil
                }
                node.setURL(destination)
                if let title {
                    node.setTitle(title)
                }
                return node
            case let .image(source, title, children):
                guard let node = containerNode(CMARK_NODE_IMAGE, children: children) else {
                    return nil
                }
                node.setURL(source)
                if let title {
                    node.setTitle(title)
                }
                return node
        }
    }

    private static func literalNode(_ type: cmark_node_type, content: String) -> CMarkNode? {
        guard let node = cmark_node_new(type) else {
            return nil
        }
        node.setLiteral(content)
        return node
    }

    private static func containerNode(_ type: cmark_node_type, children: [MarkdownInline]) -> CMarkNode? {
        guard let node = cmark_node_new(type) else {
            return nil
        }
        append(children.compactMap(make), to: node)
        return node
    }

    private static func append(_ children: [CMarkNode], to parent: CMarkNode) {
        for child in children {
            cmark_node_append_child(parent, child)
        }
    }
}

private enum CMarkNodeType: String {
    case blockquote = "block_quote"
    case list
    case item
    case codeBlock = "code_block"
    case htmlBlock = "html_block"
    case paragraph
    case heading
    case thematicBreak = "thematic_break"
    case text
    case softBreak = "softbreak"
    case lineBreak = "linebreak"
    case code
    case htmlInline = "html_inline"
    case emphasis = "emph"
    case strong
    case link
    case image
    case strikethrough
    case table
    case tableRow = "table_row"
    case tableCell = "table_cell"
    case taskListItem = "tasklist"
    case unknown
}

/// A sequence that walks cmark's sibling-linked child nodes without taking ownership.
private struct CMarkNodeSequence: Sequence {
    /// Iterator that advances through cmark siblings.
    struct Iterator: IteratorProtocol {
        private var current: CMarkNode?

        init(_ current: CMarkNode?) {
            self.current = current
        }

        mutating func next() -> CMarkNode? {
            guard let current else {
                return nil
            }
            self.current = cmark_node_next(current)
            return current
        }
    }

    private let first: CMarkNode?

    init(_ first: CMarkNode?) {
        self.first = first
    }

    func makeIterator() -> Iterator {
        Iterator(first)
    }
}

private extension CMarkNodeSequence {
    /// The blocks of a list item or quote, with an empty paragraph to type in when it has none.
    var editableBlocks: [MarkdownBlock] {
        let blocks = markdownBlocks
        return blocks.isEmpty ? [.paragraph([])] : blocks
    }

    var markdownBlocks: [MarkdownBlock] {
        let nodes = Array(self)
        return nodes.enumerated().compactMap { index, node in
            if node.isCommonMarkListSeparator,
               index > 0,
               index + 1 < nodes.count,
               nodes[index - 1].type == .list,
               nodes[index + 1].type == .list || nodes[index + 1].type == .codeBlock {
                return nil
            }
            return MarkdownBlock(cmarkNode: node)
        }
    }
}

private extension CMarkNode {
    var isCommonMarkListSeparator: Bool {
        type == .htmlBlock && literal == "<!-- end list -->\n"
    }
}
