import Foundation
internal import MarkdownUICore

/// Applies structural editor commands to the typed Markdown document model.
///
/// The engine has no TextKit dependency. The session translates native selections
/// into `MarkdownLogicalSelection` before calling it.
enum MarkdownEditingEngine {
    /// Applies a command and returns the updated document and logical selection.
    static func apply(
        _ command: MarkdownEditorCommand,
        to document: MarkdownDocument,
        selection: MarkdownLogicalSelection
    ) -> MarkdownEditingResult {
        guard selectionIsValid(selection, in: document) else {
            return unchanged(document, selection)
        }
        var result = applyWithoutLoosening(command, to: document, selection: selection)
        if result.document != document {
            result.document = loosened(result.document)
            if result.document.nestsTooDeeply {
                return unchanged(document, selection)
            }
        }
        return result
    }

    private static func applyWithoutLoosening(
        _ command: MarkdownEditorCommand,
        to document: MarkdownDocument,
        selection: MarkdownLogicalSelection
    ) -> MarkdownEditingResult {
        switch command {
            case let .toggleInline(style):
                return editInlines(document, selection) { inlines, range in
                    toggle(style, in: &inlines, range: range)
                }
            case let .setLink(destination, title):
                return editInlines(document, selection) { inlines, range in
                    wrapLink(destination: destination, title: title, in: &inlines, range: linkRange(around: range, in: inlines))
                }
            case .removeLink:
                return editInlines(document, selection) { inlines, range in
                    removeLinks(in: &inlines, range: linkRange(around: range, in: inlines))
                }
            case let .insertImage(source, title, alt):
                return insertImage(source: source, title: title, alt: alt, in: document, selection: selection)
            case let .convertBlock(style):
                return convertBlock(style, document, selection)
            case let .convertList(style):
                return convertList(style, document, selection)
            case .toggleTask:
                return toggleTask(document, selection)
            case .indent:
                return indent(document, selection)
            case .outdent:
                return outdent(document, selection)
            case .insertThematicBreak:
                return insertThematicBreak(in: document, selection: selection)
            case let .insertTable(columns, bodyRows):
                // Markdown has no limit for rows, but a table with more would hardly fit in memory.
                let limit = MarkdownWriter.maximumTableColumnCount
                guard (1 ... limit).contains(columns), (0 ... limit).contains(bodyRows) else {
                    return unchanged(document, selection)
                }
                let emptyRow = MarkdownTableRow(cells: Array(repeating: MarkdownTableCell(content: []), count: columns))
                let table = MarkdownTable(
                    alignments: Array(repeating: .none, count: columns),
                    header: emptyRow,
                    rows: Array(repeating: emptyRow, count: bodyRows)
                )
                return insertBlock(.table(table), in: document, selection: selection)
            case .insertTableRow:
                return editTable(document, selection, operation: .insertRow)
            case .deleteTableRow:
                return editTable(document, selection, operation: .deleteRow)
            case let .moveTableRow(direction):
                return editTable(document, selection, operation: .moveRow(direction))
            case .insertTableColumn:
                return editTable(document, selection, operation: .insertColumn)
            case .deleteTableColumn:
                return editTable(document, selection, operation: .deleteColumn)
            case let .moveTableColumn(direction):
                return editTable(document, selection, operation: .moveColumn(direction))
            case let .setTableColumnAlignment(alignment):
                return editTable(document, selection, operation: .align(alignment))
        }
    }
}

private extension MarkdownEditingEngine {
    typealias UTF16Range = Range<Int>

    enum TableOperation {
        case insertRow
        case deleteRow
        case moveRow(MarkdownMoveDirection)
        case insertColumn
        case deleteColumn
        case moveColumn(MarkdownMoveDirection)
        case align(MarkdownTableAlignment)
    }

    static func unchanged(_ document: MarkdownDocument, _ selection: MarkdownLogicalSelection) -> MarkdownEditingResult {
        MarkdownEditingResult(document: document, selection: selection)
    }

    static func insertImage(
        source: String,
        title: String?,
        alt: String,
        in document: MarkdownDocument,
        selection: MarkdownLogicalSelection
    ) -> MarkdownEditingResult {
        let source = source.trimmingCharacters(in: .whitespacesAndNewlines)
        // Markdown can't hold line breaks and other control characters in an image's source.
        guard !source.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            return unchanged(document, selection)
        }
        let result = editInlines(document, selection) { inlines, range in
            replace(range: range, in: &inlines, with: [.image(source: source, title: title, children: [.text(alt)])])
        }
        guard result.document != document else {
            return result
        }
        var restored = result.selection
        restored.utf16Offset += 1
        restored.utf16Length = 0
        return MarkdownEditingResult(document: result.document, selection: restored)
    }

    static func selectionIsValid(_ selection: MarkdownLogicalSelection, in document: MarkdownDocument) -> Bool {
        guard selection.utf16Offset >= 0, selection.utf16Length >= 0,
              let text = logicalText(at: selection.path, in: document.blocks) else {
            return false
        }
        return validRange(selection, in: text) != nil
    }

    static func logicalText(at path: MarkdownLogicalPath, in blocks: [MarkdownBlock]) -> String? {
        if case let .tableCell(tablePath, row, column) = path {
            guard let block = block(at: tablePath, in: blocks), case let .table(table) = block else {
                return nil
            }
            let position = MarkdownTableCellPosition(row: row, column: column)
            return table.content(at: position).map { plainText($0.map(MarkdownTableCellSourceCodec.editableInline)) }
        }
        guard let block = block(at: path, in: blocks) else {
            return nil
        }
        switch block {
            case let .paragraph(content),
                 let .heading(_, content): return plainText(content)
            case let .codeBlock(_, content),
                 let .html(content): return content
            // These show as one attachment character.
            case .thematicBreak,
                 .table: return "\u{FFFC}"
            case .blockquote,
                 .list: return ""
        }
    }

    static func block(at path: MarkdownLogicalPath, in blocks: [MarkdownBlock]) -> MarkdownBlock? {
        switch path {
            case let .block(index):
                return blocks.indices.contains(index) ? blocks[index] : nil
            case let .blockquote(parent, child):
                guard let parentBlock = block(at: parent, in: blocks), case let .blockquote(children) = parentBlock,
                      children.indices.contains(child) else {
                    return nil
                }
                return children[child]
            case let .listItemBlock(listPath, item, blockIndex):
                guard let listBlock = block(at: listPath, in: blocks), case let .list(list) = listBlock,
                      list.items.indices.contains(item), list.items[item].blocks.indices.contains(blockIndex) else {
                    return nil
                }
                return list.items[item].blocks[blockIndex]
            case .tableCell:
                return nil
        }
    }

    static func editInlines(
        _ document: MarkdownDocument,
        _ selection: MarkdownLogicalSelection,
        edit: (inout [MarkdownInline], UTF16Range) -> Bool
    ) -> MarkdownEditingResult {
        var copy = document
        var changed = false
        let didReachPath = updateInlines(at: selection.path, in: &copy.blocks) { inlines in
            guard let range = validRange(selection, in: plainText(inlines)) else {
                return
            }
            changed = edit(&inlines, range)
        }
        guard didReachPath, changed else {
            return unchanged(document, selection)
        }
        return MarkdownEditingResult(document: copy, selection: selection)
    }

    static func validRange(_ selection: MarkdownLogicalSelection, in text: String) -> UTF16Range? {
        let end = selection.utf16Offset + selection.utf16Length
        guard end >= selection.utf16Offset, end <= text.utf16.count,
              stringIndex(atUTF16Offset: selection.utf16Offset, in: text) != nil,
              stringIndex(atUTF16Offset: end, in: text) != nil else {
            return nil
        }
        return selection.utf16Offset ..< end
    }

    static func stringIndex(atUTF16Offset offset: Int, in text: String) -> String.Index? {
        guard offset >= 0, let utf16Index = text.utf16.index(text.utf16.startIndex, offsetBy: offset, limitedBy: text.utf16.endIndex),
              let index = String.Index(utf16Index, within: text), index == text.endIndex || index == index.encodedOffsetInCharacter(in: text) else {
            return nil
        }
        return index
    }

    static func toggle(_ style: MarkdownInlineStyle, in inlines: inout [MarkdownInline], range: UTF16Range) -> Bool {
        let range = withoutPartialHTML(range, in: inlines)
        guard !range.isEmpty, let parts = split(inlines, around: range) else {
            return false
        }
        let middle: [MarkdownInline] = if parts.middle.allSatisfy({ carries(style, inline: $0) }) {
            parts.middle.flatMap { removing(style, from: $0) }
        } else {
            switch style {
                case .emphasis: [.emphasis(parts.middle.flatMap { removing(style, from: $0) })]
                case .strong: [.strong(parts.middle.flatMap { removing(style, from: $0) })]
                case .strikethrough: [.strikethrough(parts.middle.flatMap { removing(style, from: $0) })]
                case .code:
                    codeSpans(parts.middle)
            }
        }
        inlines = normalized(parts.before + middle + parts.after)
        return true
    }

    /// Turns text runs into code spans. Images stay outside the spans, and
    /// links and other styles keep wrapping the code they contained.
    static func codeSpans(_ inlines: [MarkdownInline]) -> [MarkdownInline] {
        var result: [MarkdownInline] = []
        var pending: [MarkdownInline] = []
        func flush() {
            if !pending.isEmpty {
                result.append(.code(plainText(pending)))
                pending = []
            }
        }
        for inline in inlines {
            let wrapped: MarkdownInline
            switch inline {
                case .image:
                    wrapped = inline
                case let .emphasis(children):
                    wrapped = .emphasis(codeSpans(children))
                case let .strong(children):
                    wrapped = .strong(codeSpans(children))
                case let .strikethrough(children):
                    wrapped = .strikethrough(codeSpans(children))
                case let .link(destination, title, children):
                    wrapped = .link(destination: destination, title: title, children: codeSpans(children))
                default:
                    pending.append(inline)
                    continue
            }
            flush()
            result.append(wrapped)
        }
        flush()
        return result
    }

    static func carries(_ style: MarkdownInlineStyle, inline: MarkdownInline) -> Bool {
        if unwrapped(inline, as: style) != nil {
            return true
        }
        switch inline {
            case let .emphasis(children),
                 let .strong(children),
                 let .strikethrough(children),
                 let .link(_, _, children):
                return !children.isEmpty && children.allSatisfy { carries(style, inline: $0) }
            case let .text(text): return text.allSatisfy(\.isWhitespace)
            case .softBreak,
                 .lineBreak: return true
            // An image can't be code, so it doesn't keep the text around it from losing the style.
            case .image: return style == .code
            default: return false
        }
    }

    static func removing(_ style: MarkdownInlineStyle, from inline: MarkdownInline) -> [MarkdownInline] {
        if let children = unwrapped(inline, as: style) {
            return children.flatMap { removing(style, from: $0) }
        }
        switch inline {
            case let .emphasis(children): return [.emphasis(children.flatMap { removing(style, from: $0) })]
            case let .strong(children): return [.strong(children.flatMap { removing(style, from: $0) })]
            case let .strikethrough(children): return [.strikethrough(children.flatMap { removing(style, from: $0) })]
            case let .link(destination, title, children):
                return [.link(destination: destination, title: title, children: children.flatMap { removing(style, from: $0) })]
            default: return [inline]
        }
    }

    static func unwrapped(_ inline: MarkdownInline, as style: MarkdownInlineStyle) -> [MarkdownInline]? {
        switch (style, inline) {
            case let (.emphasis, .emphasis(children)),
                 let (.strong, .strong(children)),
                 let (.strikethrough, .strikethrough(children)):
                children
            case let (.code, .code(text)):
                [.text(text)]
            default:
                nil
        }
    }

    static func wrapLink(destination: String, title: String?, in inlines: inout [MarkdownInline], range: UTF16Range) -> Bool {
        let range = withoutPartialHTML(range, in: inlines)
        guard !range.isEmpty, let parts = split(inlines, around: range) else {
            return false
        }
        inlines = normalized(parts.before + [.link(destination: destination, title: title, children: parts.middle.flatMap(removingLinks))] + parts.after)
        return true
    }

    static func removeLinks(in inlines: inout [MarkdownInline], range: UTF16Range) -> Bool {
        let range = withoutPartialHTML(range, in: inlines)
        guard !range.isEmpty, let parts = split(inlines, around: range) else {
            return false
        }
        let middle = parts.middle.flatMap(removingLinks)
        guard middle != parts.middle else {
            return false
        }
        inlines = normalized(parts.before + middle + parts.after)
        return true
    }

    /// A collapsed caret strictly inside a link stands for that whole link.
    static func linkRange(around range: UTF16Range, in inlines: [MarkdownInline]) -> UTF16Range {
        guard range.isEmpty else {
            return range
        }
        var start = 0
        for inline in inlines {
            let length = inlineLength(inline)
            let end = start + length
            if start < range.lowerBound, range.lowerBound < end {
                switch inline {
                    case .link:
                        return start ..< end
                    case let .emphasis(children),
                         let .strong(children),
                         let .strikethrough(children):
                        let inner = linkRange(around: (range.lowerBound - start) ..< (range.lowerBound - start), in: children)
                        return inner.isEmpty ? range : (inner.lowerBound + start) ..< (inner.upperBound + start)
                    default:
                        return range
                }
            }
            start = end
        }
        return range
    }

    static func removingLinks(_ inline: MarkdownInline) -> [MarkdownInline] {
        switch inline {
            case let .link(_, _, children):
                children.flatMap(removingLinks)
            case let .emphasis(children): [.emphasis(children.flatMap(removingLinks))]
            case let .strong(children): [.strong(children.flatMap(removingLinks))]
            case let .strikethrough(children): [.strikethrough(children.flatMap(removingLinks))]
            default: [inline]
        }
    }

}

extension MarkdownEditingEngine {
    /// The code block that shows a block's text, or nil for a block without text, such as a table or rule.
    ///
    /// A code block keeps its content, and its info string unless there is a new one. Images become their
    /// Markdown source, because code can't hold them.
    static func codeBlock(from block: MarkdownBlock, info: String?) -> MarkdownBlock? {
        switch block {
            case let .codeBlock(current, content):
                .codeBlock(info: info ?? current, content: content)
            case let .html(content):
                .codeBlock(info: info, content: content)
            default:
                inlineContent(of: block).map { .codeBlock(info: info, content: codeText($0)) }
        }
    }

    /// Where an offset in a block's text is in the content of its ``codeBlock(from:info:)``.
    static func codeOffset(_ offset: Int, in block: MarkdownBlock) -> Int {
        guard let content = inlineContent(of: block), let parts = split(content, at: offset) else {
            return offset
        }
        return codeText(parts.left).utf16.count
    }

    private static func codeText(_ inlines: [MarkdownInline]) -> String {
        inlines.map { inline in
            switch inline {
                case .image: MarkdownDocument(blocks: [.paragraph([inline])]).markdown.trimmingCharacters(in: .newlines)
                case let .emphasis(children),
                     let .strong(children),
                     let .strikethrough(children),
                     let .link(_, _, children): codeText(children)
                default: plainText([inline])
            }
        }.joined()
    }

    /// Returns false when the command's own guards leave any document unchanged
    /// for this selection, so callers can skip a trial application.
    static func mayChange(_ command: MarkdownEditorCommand, selection: MarkdownLogicalSelection) -> Bool {
        switch command {
            case .toggleTask:
                return listItemLocation(selection.path) != nil
            case .indent:
                return (listItemLocation(selection.path)?.item ?? 0) > 0
            case .outdent:
                return listItemLocation(selection.path) != nil
            case .insertTableRow,
                 .deleteTableRow,
                 .moveTableRow,
                 .insertTableColumn,
                 .deleteTableColumn,
                 .moveTableColumn,
                 .setTableColumnAlignment:
                guard case .tableCell = selection.path else {
                    return false
                }
                return true
            default:
                return true
        }
    }

    /// Whether a command changes the document at a selection. Tries it on the selection's top-level block
    /// alone, so the length of the document doesn't matter.
    static func changesDocument(_ command: MarkdownEditorCommand, in document: MarkdownDocument, selection: MarkdownLogicalSelection) -> Bool {
        guard mayChange(command, selection: selection),
              case let .block(index)? = ancestry(of: selection.path).first, document.blocks.indices.contains(index) else {
            return false
        }
        let block = MarkdownDocument(blocks: [document.blocks[index]])
        var selection = selection
        selection.path = relocating(selection.path, from: .block(index), to: .block(0))
        return apply(command, to: block, selection: selection).document != block
    }

    /// Converts several selected leaves to one list. Lists that directly hold a leaf take the style. Then the
    /// sibling blocks from the first leaf to the last become the items of one list, and lists among them
    /// give it their items.
    static func convertToOneList(_ style: MarkdownListStyle, _ document: MarkdownDocument, leaves: [MarkdownLogicalPath]) -> MarkdownDocument {
        let command = MarkdownEditorCommand.convertList(style)
        var result = document
        for selection in leaves.map({ MarkdownLogicalSelection(path: $0) })
            where containingListPath(selection.path) != nil && !styleIsActive(command, in: result, selection: selection) {
            result = apply(command, to: result, selection: selection).document
        }
        guard let first = leaves.first, let last = leaves.last,
              let (start, end) = zip(ancestry(of: first), ancestry(of: last)).first(where: { $0 != $1 }) else {
            return result
        }
        switch (start, end) {
            case let (.block(lower), .block(upper)):
                result.blocks.replaceSubrange(lower ... upper, with: [oneList(style, of: result.blocks[lower ... upper])])
            case let (.blockquote(quote, lower), .blockquote(_, upper)) where containingListPath(quote) == nil:
                updateBlock(at: quote, in: &result.blocks) { block in
                    if case var .blockquote(children) = block {
                        children.replaceSubrange(lower ... upper, with: [oneList(style, of: children[lower ... upper])])
                        block = .blockquote(children)
                    }
                }
            default:
                // The leaves are in the same list already.
                break
        }
        result = loosened(result)
        return result.nestsTooDeeply ? document : result
    }

    private static func oneList(_ style: MarkdownListStyle, of blocks: ArraySlice<MarkdownBlock>) -> MarkdownBlock {
        var list = MarkdownList(kind: .unordered, isTight: true, items: [])
        for block in blocks {
            if case let .list(merged) = block {
                list.items += merged.items
                list.isTight = list.isTight && merged.isTight
            } else {
                list.items.append(MarkdownListItem(blocks: [block]))
            }
        }
        apply(style, to: &list)
        return .list(list)
    }

    /// The paths of the blocks around a path, from the top-level block to the path itself.
    private static func ancestry(of path: MarkdownLogicalPath) -> [MarkdownLogicalPath] {
        switch path {
            case .block: [path]
            case let .blockquote(parent, _): ancestry(of: parent) + [path]
            case let .listItemBlock(list, _, _): ancestry(of: list) + [path]
            case let .tableCell(table, _, _): ancestry(of: table) + [path]
        }
    }

    /// Returns whether a block or list style command would remove its style at
    /// the selection rather than apply it. This is also the command's checkmark state.
    static func styleIsActive(_ command: MarkdownEditorCommand, in document: MarkdownDocument, selection: MarkdownLogicalSelection) -> Bool {
        switch command {
            case let .convertBlock(.heading(level)):
                guard case let .heading(current, _)? = block(at: selection.path, in: document.blocks) else {
                    return false
                }
                return current == level
            case .convertBlock(.blockquote):
                return enclosingQuote(selection.path) != nil
            case let .convertList(style):
                guard let location = listItemLocation(selection.path),
                      case let .list(list)? = block(at: location.list, in: document.blocks) else {
                    return false
                }
                switch (style, list.kind) {
                    // In a list mixing tasks and plain items, only a task item toggles off.
                    case (.task, _): return list.items.indices.contains(location.item) && list.items[location.item].taskState != nil
                    case (.unordered, .unordered): return list.items.allSatisfy { $0.taskState == nil }
                    case (.ordered, .ordered): return true
                    default: return false
                }
            default:
                return false
        }
    }

    static func plainText(_ inlines: [MarkdownInline]) -> String {
        inlines.map { inline in
            switch inline {
                case let .text(text),
                     let .code(text),
                     let .html(text): text
                case .softBreak,
                     .lineBreak: "\n"
                case let .emphasis(children),
                     let .strong(children),
                     let .strikethrough(children): plainText(children)
                case let .link(_, _, children): plainText(children)
                case .image: "\u{FFFC}"
            }
        }.joined()
    }

    /// The part of a range that can have an inline style: all of it, except an HTML tag at either end that
    /// is only partly in the range. Tags can't be split.
    static func withoutPartialHTML(_ range: Range<Int>, in inlines: [MarkdownInline]) -> Range<Int> {
        var lower = range.lowerBound
        var upper = range.upperBound
        func visit(_ inlines: [MarkdownInline], from start: Int) {
            var start = start
            for inline in inlines {
                let end = start + inlineLength(inline)
                switch inline {
                    case let .emphasis(children),
                         let .strong(children),
                         let .strikethrough(children),
                         let .link(_, _, children):
                        visit(children, from: start)
                    case .html:
                        if start < range.lowerBound, range.lowerBound < end {
                            lower = end
                        }
                        if start < range.upperBound, range.upperBound < end {
                            upper = start
                        }
                    default:
                        break
                }
                start = end
            }
        }
        visit(inlines, from: 0)
        return lower ..< max(lower, upper)
    }

    /// The text of a paragraph or heading, or nil for other blocks.
    static func inlineContent(of block: MarkdownBlock) -> [MarkdownInline]? {
        switch block {
            case let .paragraph(content),
                 let .heading(_, content): content
            default: nil
        }
    }

    /// Makes each tight list loose that has an item whose blocks need a blank line between them, because a
    /// tight list is written without it. Every structural edit ends with this, so what it wrote reads back.
    static func loosened(_ document: MarkdownDocument) -> MarkdownDocument {
        loosened(document.blocks).map(MarkdownDocument.init(blocks:)) ?? document
    }

    /// Returns nil when nothing changes, so unchanged blocks keep sharing their storage.
    private static func loosened(_ blocks: [MarkdownBlock]) -> [MarkdownBlock]? {
        var result: [MarkdownBlock]?
        for (index, block) in blocks.enumerated() {
            if let block = loosened(block) {
                result = result ?? blocks
                result?[index] = block
            }
        }
        return result
    }

    private static func loosened(_ block: MarkdownBlock) -> MarkdownBlock? {
        switch block {
            case let .blockquote(children):
                return loosened(children).map(MarkdownBlock.blockquote)
            case let .list(list):
                var result: MarkdownList?
                for (index, item) in list.items.enumerated() {
                    if let blocks = loosened(item.blocks) {
                        result = result ?? list
                        result?.items[index].blocks = blocks
                    }
                    if list.isTight, zip(item.blocks, item.blocks.dropFirst()).contains(where: needsBlankLine) {
                        result = result ?? list
                        result?.isTight = false
                    }
                }
                return result.map(MarkdownBlock.list)
            default:
                return nil
        }
    }

    private static func needsBlankLine(between block: MarkdownBlock, and next: MarkdownBlock) -> Bool {
        switch (block, next) {
            // An HTML block ends at a blank line, and dashes below a paragraph make it a heading.
            case (.html, _),
                 (.paragraph, .thematicBreak),
                 (.blockquote, .blockquote): true
            // The text would continue the block before it.
            case (.paragraph, .paragraph),
                 (.blockquote, .paragraph),
                 (.blockquote, .table),
                 (.list, .paragraph),
                 (.list, .table),
                 (.table, .paragraph),
                 (.table, .table): true
            default: false
        }
    }

    /// Adds the items that followed `item` in `list` as its children, so they keep their place in the text.
    static func adopting(_ following: [MarkdownListItem], of list: MarkdownList, into item: MarkdownListItem) -> MarkdownListItem {
        guard !following.isEmpty else {
            return item
        }
        var item = item
        if let last = item.blocks.indices.last,
           case var .list(children) = item.blocks[last], sameMarkerType(children.kind, list.kind) {
            children.items += following
            item.blocks[last] = .list(children)
        } else {
            var children = list
            children.kind = restartedKind(list.kind)
            children.items = following
            item.blocks.append(.list(children))
        }
        return item
    }

    /// The nested items that take the place of an item without text of its own, which starts with their
    /// list. The item's other blocks follow the last of them.
    static func promotingChildren(of item: MarkdownListItem) -> [MarkdownListItem] {
        guard case let .list(nested)? = item.blocks.first, var last = nested.items.last else {
            return [item]
        }
        last.blocks += item.blocks.dropFirst()
        return nested.items.dropLast() + [last]
    }

    /// The items of an item's first nested list, between items with the blocks before and after that list.
    /// Lists after it stay nested, in its last item when no text comes between.
    static func splittingAtFirstList(_ item: MarkdownListItem) -> [MarkdownListItem] {
        for (index, block) in item.blocks.enumerated() {
            guard case let .list(nested) = block, !nested.items.isEmpty else {
                continue
            }
            var items = nested.items
            if index > 0 {
                items.insert(MarkdownListItem(taskState: item.taskState, blocks: Array(item.blocks[..<index])), at: 0)
            }
            let rest = Array(item.blocks[(index + 1)...])
            if case .list? = rest.first {
                items[items.count - 1].blocks += rest
            } else if !rest.isEmpty {
                items.append(MarkdownListItem(taskState: index > 0 ? item.taskState.map { _ in .unchecked } : item.taskState, blocks: rest))
            }
            return items
        }
        return [item]
    }

    /// Splits a paragraph or heading at Return. A heading keeps its style on the line with its text, and
    /// the other line is a paragraph. Returns nil for other blocks.
    static func split(_ block: MarkdownBlock, before: [MarkdownInline], after: [MarkdownInline]) -> (first: MarkdownBlock, second: MarkdownBlock)? {
        switch block {
            case .paragraph:
                (.paragraph(before), .paragraph(after))
            case let .heading(level, _):
                before.isEmpty && !after.isEmpty
                    ? (.paragraph([]), .heading(level: level, content: after))
                    : (.heading(level: level, content: before), .paragraph(after))
            default:
                nil
        }
    }

    /// Drops line breaks that end inline content, including inside trailing
    /// styles. A paragraph's final hard break has no Markdown representation.
    static func trimmingTrailingBreaks(_ inlines: [MarkdownInline]) -> [MarkdownInline] {
        guard let last = inlines.last else {
            return inlines
        }
        let children: [MarkdownInline]
        let wrap: ([MarkdownInline]) -> MarkdownInline
        switch last {
            case .softBreak,
                 .lineBreak:
                return trimmingTrailingBreaks(Array(inlines.dropLast()))
            case let .emphasis(content):
                (children, wrap) = (content, MarkdownInline.emphasis)
            case let .strong(content):
                (children, wrap) = (content, MarkdownInline.strong)
            case let .strikethrough(content):
                (children, wrap) = (content, MarkdownInline.strikethrough)
            case let .link(destination, title, content):
                (children, wrap) = (content, { .link(destination: destination, title: title, children: $0) })
            default:
                return inlines
        }
        let trimmed = trimmingTrailingBreaks(children)
        if trimmed == children {
            return inlines
        }
        if trimmed.isEmpty {
            return trimmingTrailingBreaks(Array(inlines.dropLast()))
        }
        return inlines.dropLast() + [wrap(trimmed)]
    }

    /// Canonicalizes native formatting runs before they become Markdown delimiters.
    static func normalized(_ inlines: [MarkdownInline]) -> [MarkdownInline] {
        let result = mergeAdjacent(inlines).flatMap { inline -> [MarkdownInline] in
            let children: [MarkdownInline]
            let wrap: ([MarkdownInline]) -> MarkdownInline
            switch inline {
                case let .emphasis(content):
                    children = normalized(content.flatMap { removing(.emphasis, from: $0) })
                    wrap = MarkdownInline.emphasis
                case let .strong(content):
                    children = normalized(content.flatMap { removing(.strong, from: $0) })
                    wrap = MarkdownInline.strong
                case let .strikethrough(content):
                    children = normalized(content.flatMap { removing(.strikethrough, from: $0) })
                    wrap = MarkdownInline.strikethrough
                case let .link(destination, title, content):
                    return [.link(destination: destination, title: title, children: normalized(content.flatMap(removingLinks)))]
                default: return [inline]
            }
            // GFM emphasis delimiters cannot open or close against whitespace.
            let text = delimitedText(children)
            let leading = text.prefix(while: \.isWhitespace).utf16.count
            let trailing = text.reversed().prefix(while: \.isWhitespace).reduce(0) { $0 + String($1).utf16.count }
            guard leading < text.utf16.count,
                  let parts = split(children, around: leading ..< (text.utf16.count - trailing)) else {
                return children
            }
            return parts.before + [wrap(parts.middle)] + parts.after
        }
        return mergeAdjacent(result)
    }

    /// Replaces line breaks with spaces, because a heading is a single line.
    static func joiningLines(_ inlines: [MarkdownInline]) -> [MarkdownInline] {
        inlines.map { inline in
            switch inline {
                case .softBreak,
                     .lineBreak: .text(" ")
                case let .emphasis(children): .emphasis(joiningLines(children))
                case let .strong(children): .strong(joiningLines(children))
                case let .strikethrough(children): .strikethrough(joiningLines(children))
                case let .link(destination, title, children): .link(destination: destination, title: title, children: joiningLines(children))
                default: inline
            }
        }
    }

}

private extension MarkdownEditingEngine {
    static func mergeAdjacent(_ inlines: [MarkdownInline]) -> [MarkdownInline] {
        var result: [MarkdownInline] = []
        result.reserveCapacity(inlines.count)
        // Text and code runs grow in their own buffers. Concatenating through
        // `result.last` would copy the whole run for every adjacent fragment.
        var pendingText: String?
        var pendingCode: String?
        func flush() {
            if let text = pendingText {
                result.append(.text(text))
            } else if let code = pendingCode {
                result.append(.code(code))
            }
            pendingText = nil
            pendingCode = nil
        }
        for inline in inlines {
            switch inline {
                case .text(""):
                    continue
                case let .text(text):
                    if pendingText == nil {
                        flush()
                        pendingText = text
                    } else {
                        pendingText? += text
                    }
                    continue
                case let .code(text):
                    if pendingCode == nil {
                        flush()
                        pendingCode = text
                    } else {
                        pendingCode? += text
                    }
                    continue
                default:
                    flush()
            }
            let merged: MarkdownInline? = switch (result.last, inline) {
                case let (.strong(previous)?, .strong(children)): .strong(normalized(previous + children))
                case let (.emphasis(previous)?, .emphasis(children)): .emphasis(normalized(previous + children))
                case let (.strikethrough(previous)?, .strikethrough(children)): .strikethrough(normalized(previous + children))
                case let (.link(oldDestination, oldTitle, previous)?, .link(destination, title, children))
                where oldDestination == destination && oldTitle == title:
                    .link(destination: destination, title: title, children: normalized(previous + children))
                default: nil
            }
            if let merged {
                result[result.count - 1] = merged
            } else {
                result.append(inline)
            }
        }
        flush()
        return result
    }

    static func replace(range: UTF16Range, in inlines: inout [MarkdownInline], with replacement: [MarkdownInline]) -> Bool {
        guard let parts = split(inlines, around: range) else {
            return false
        }
        inlines = normalized(parts.before + replacement + parts.after)
        return true
    }

    static func split(_ inlines: [MarkdownInline], around range: UTF16Range) -> (before: [MarkdownInline], middle: [MarkdownInline], after: [MarkdownInline])? {
        guard let first = split(inlines, at: range.lowerBound), let second = split(first.right, at: range.count) else {
            return nil
        }
        return (first.left, second.left, second.right)
    }

    static func split(_ inlines: [MarkdownInline], at offset: Int) -> (left: [MarkdownInline], right: [MarkdownInline])? {
        guard offset >= 0 else {
            return nil
        }
        var consumed = 0
        var left: [MarkdownInline] = []
        for (index, inline) in inlines.enumerated() {
            let length = inlineLength(inline)
            if consumed + length < offset {
                left.append(inline)
                consumed += length
                continue
            }
            if consumed + length == offset {
                left.append(inline)
                return (left, Array(inlines.dropFirst(index + 1)))
            }
            let local = offset - consumed
            guard let pieces = split(inline, at: local) else {
                return nil
            }
            if let first = pieces.left {
                left.append(first)
            }
            var right: [MarkdownInline] = []
            if let second = pieces.right {
                right.append(second)
            }
            right.append(contentsOf: inlines.dropFirst(index + 1))
            return (left, right)
        }
        return offset == consumed ? (left, []) : nil
    }

    static func split(_ inline: MarkdownInline, at offset: Int) -> (left: MarkdownInline?, right: MarkdownInline?)? {
        let length = inlineLength(inline)
        if offset == 0 {
            return (nil, inline)
        }
        if offset == length {
            return (inline, nil)
        }
        switch inline {
            case let .code(text):
                guard let index = stringIndex(atUTF16Offset: offset, in: text) else {
                    return nil
                }
                return (.code(String(text[..<index])), .code(String(text[index...])))
            case let .text(text):
                guard let index = stringIndex(atUTF16Offset: offset, in: text) else {
                    return nil
                }
                return (.text(String(text[..<index])), .text(String(text[index...])))
            case let .emphasis(children):
                guard let parts = split(children, at: offset) else {
                    return nil
                }
                return (parts.left.isEmpty ? nil : .emphasis(parts.left), parts.right.isEmpty ? nil : .emphasis(parts.right))
            case let .strong(children):
                guard let parts = split(children, at: offset) else {
                    return nil
                }
                return (parts.left.isEmpty ? nil : .strong(parts.left), parts.right.isEmpty ? nil : .strong(parts.right))
            case let .strikethrough(children):
                guard let parts = split(children, at: offset) else {
                    return nil
                }
                return (parts.left.isEmpty ? nil : .strikethrough(parts.left), parts.right.isEmpty ? nil : .strikethrough(parts.right))
            case let .link(destination, title, children):
                guard let parts = split(children, at: offset) else {
                    return nil
                }
                return (
                    parts.left.isEmpty ? nil : .link(destination: destination, title: title, children: parts.left),
                    parts.right.isEmpty ? nil : .link(destination: destination, title: title, children: parts.right)
                )
            case .softBreak,
                 .lineBreak,
                 .html,
                 .image:
                return nil
        }
    }

    /// The UTF-16 length of an inline's plain text, measured without building it.
    static func inlineLength(_ inline: MarkdownInline) -> Int {
        switch inline {
            case let .text(text),
                 let .code(text),
                 let .html(text): text.utf16.count
            case .softBreak,
                 .lineBreak,
                 .image: 1
            case let .emphasis(children),
                 let .strong(children),
                 let .strikethrough(children),
                 let .link(_, _, children): children.reduce(0) { $0 + inlineLength($1) }
        }
    }

    /// The plain text with other characters in place of inlines that have delimiters of their own,
    /// such as code, because spaces inside those don't touch the delimiters around them.
    static func delimitedText(_ inlines: [MarkdownInline]) -> String {
        inlines.map { inline in
            switch inline {
                case let .text(text): text
                case .softBreak,
                     .lineBreak: "\n"
                case let .emphasis(children),
                     let .strong(children),
                     let .strikethrough(children): delimitedText(children)
                case .code,
                     .html,
                     .link,
                     .image: String(repeating: "\u{FFFC}", count: inlineLength(inline))
            }
        }.joined()
    }

    static func convertBlock(_ style: MarkdownBlockStyle, _ document: MarkdownDocument, _ selection: MarkdownLogicalSelection) -> MarkdownEditingResult {
        if styleIsActive(.convertBlock(style), in: document, selection: selection) {
            if case .blockquote = style {
                return unquote(document, selection)
            }
            return convertBlock(.paragraph, document, selection)
        }
        let original = block(at: selection.path, in: document.blocks)
        switch (style, original) {
            case let (.paragraph, .codeBlock(_, content)?),
                 let (.paragraph, .html(content)?):
                return convertLinesToParagraphs(content, document, selection)
            case let (.heading(level), .codeBlock(_, content)?),
                 let (.heading(level), .html(content)?):
                return convertLinesToHeading(level, content, document, selection)
            default:
                break
        }
        var copy = document
        var changed = false
        let reached = updateBlock(at: selection.path, in: &copy.blocks) { block in
            let converted: MarkdownBlock? = switch style {
                case .paragraph:
                    inlineContent(of: block).map(MarkdownBlock.paragraph)
                case let .heading(level):
                    inlineContent(of: block).map { content in
                        let joined = joiningLines(content)
                        return .heading(level: level, content: joined == content ? content : normalized(joined))
                    }
                case .blockquote:
                    .blockquote([block])
                case let .code(info):
                    codeBlock(from: block, info: info)
            }
            if let converted, converted != block {
                block = converted
                changed = true
            }
        }
        guard reached, changed else {
            return unchanged(document, selection)
        }
        var restored = selection
        if case .blockquote = style {
            restored.path = .blockquote(parent: selection.path, child: 0)
        }
        if case .code = style, let original {
            let end = codeOffset(selection.utf16Offset + selection.utf16Length, in: original)
            restored.utf16Offset = codeOffset(selection.utf16Offset, in: original)
            restored.utf16Length = end - restored.utf16Offset
        }
        return MarkdownEditingResult(document: copy, selection: restored)
    }

    /// Replaces a code or HTML block with one paragraph per run of non-blank lines,
    /// joining the lines of a run with hard breaks.
    ///
    /// Blank lines only separate paragraphs, and each line loses its leading and
    /// trailing whitespace, because a paragraph cannot keep either through save and
    /// reload. A block with only blank lines becomes one empty paragraph.
    ///
    /// The caret moves to the paragraph made from its line, next to the same text. In
    /// dropped leading whitespace it goes before the line's text, and in dropped trailing
    /// whitespace to the end of that paragraph. A caret on a blank line moves to the start
    /// of the next paragraph, or the end of the last.
    static func convertLinesToParagraphs(
        _ content: String,
        _ document: MarkdownDocument,
        _ selection: MarkdownLogicalSelection
    ) -> MarkdownEditingResult {
        let (paragraphs, caret) = paragraphs(fromLinesOf: content, caretOffset: selection.utf16Offset)
        var copy = document
        guard replaceBlock(at: selection.path, with: paragraphs.map(MarkdownBlock.paragraph), in: &copy.blocks) else {
            return unchanged(document, selection)
        }
        return MarkdownEditingResult(
            document: copy,
            selection: MarkdownLogicalSelection(path: offsetting(selection.path, by: caret.paragraph), utf16Offset: caret.offset)
        )
    }

    /// Replaces a code or HTML block with one heading holding its non-blank lines, joined with spaces.
    ///
    /// The caret stays next to the same text, as in ``convertLinesToParagraphs(_:_:_:)``.
    static func convertLinesToHeading(
        _ level: MarkdownHeadingLevel,
        _ content: String,
        _ document: MarkdownDocument,
        _ selection: MarkdownLogicalSelection
    ) -> MarkdownEditingResult {
        let (paragraphs, caret) = paragraphs(fromLinesOf: content, caretOffset: selection.utf16Offset)
        let heading = MarkdownBlock.heading(level: level, content: normalized(joiningLines(Array(paragraphs.joined(separator: [.lineBreak])))))
        var copy = document
        guard replaceBlock(at: selection.path, with: [heading], in: &copy.blocks) else {
            return unchanged(document, selection)
        }
        let preceding = paragraphs[..<caret.paragraph].reduce(0) { $0 + plainText($1).utf16.count + 1 }
        return MarkdownEditingResult(
            document: copy,
            selection: MarkdownLogicalSelection(path: selection.path, utf16Offset: preceding + caret.offset)
        )
    }

    /// The paragraphs that ``convertLinesToParagraphs(_:_:_:)`` makes from source lines, and the caret's place in them.
    static func paragraphs(
        fromLinesOf content: String,
        caretOffset: Int
    ) -> (paragraphs: [[MarkdownInline]], caret: (paragraph: Int, offset: Int)) {
        var paragraphs: [[MarkdownInline]] = []
        var lengths: [Int] = []
        var isInRun = false
        var lineStart = 0
        var caretIsOnBlankLine = false
        // The caret's paragraph, and its offset there, or nil for the paragraph's end.
        var caret: (paragraph: Int, offset: Int?)?
        for line in content.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let holdsCaret = caret == nil && !caretIsOnBlankLine
                && (lineStart ... lineStart + line.utf16.count).contains(caretOffset)
            if trimmed.isEmpty {
                isInRun = false
                caretIsOnBlankLine = caretIsOnBlankLine || holdsCaret
            } else {
                if isInRun {
                    paragraphs[paragraphs.count - 1].append(.lineBreak)
                    lengths[lengths.count - 1] += 1
                } else {
                    paragraphs.append([])
                    lengths.append(0)
                    isInRun = true
                }
                let index = paragraphs.count - 1
                if caretIsOnBlankLine, caret == nil {
                    caret = (index, 0)
                } else if holdsCaret {
                    let leading = String(line.unicodeScalars.prefix { CharacterSet.whitespaces.contains($0) }).utf16.count
                    // A caret in leading whitespace stays before the line's text.
                    let column = max(0, caretOffset - lineStart - leading)
                    caret = (index, (0 ... trimmed.utf16.count).contains(column) ? lengths[index] + column : nil)
                }
                paragraphs[index].append(.text(trimmed))
                lengths[index] += trimmed.utf16.count
            }
            lineStart += line.utf16.count + 1
        }
        if paragraphs.isEmpty {
            paragraphs = [[]]
            lengths = [0]
        }
        let target = caret ?? (paragraphs.count - 1, nil)
        return (paragraphs, (target.paragraph, target.offset ?? lengths[target.paragraph]))
    }

    static func convertList(_ style: MarkdownListStyle, _ document: MarkdownDocument, _ selection: MarkdownLogicalSelection) -> MarkdownEditingResult {
        if styleIsActive(.convertList(style), in: document, selection: selection) {
            return liftListItem(document, selection)
        }
        var copy = document
        var changed = false
        if let listPath = containingListPath(selection.path) {
            let reached = updateBlock(at: listPath, in: &copy.blocks) { block in
                guard case var .list(list) = block else {
                    return
                }
                apply(style, to: &list)
                block = .list(list)
                changed = true
            }
            guard reached, changed else {
                return unchanged(document, selection)
            }
            return MarkdownEditingResult(document: copy, selection: selection)
        }
        let reached = updateBlock(at: selection.path, in: &copy.blocks) { block in
            var list = MarkdownList(kind: .unordered, isTight: true, items: [MarkdownListItem(blocks: [block])])
            apply(style, to: &list)
            block = .list(list)
            changed = true
        }
        guard reached, changed else {
            return unchanged(document, selection)
        }
        let restored = MarkdownLogicalSelection(
            path: .listItemBlock(list: selection.path, item: 0, block: 0),
            utf16Offset: selection.utf16Offset,
            utf16Length: selection.utf16Length
        )
        return MarkdownEditingResult(document: copy, selection: restored)
    }

    static func apply(_ style: MarkdownListStyle, to list: inout MarkdownList) {
        switch style {
            case .unordered:
                list.kind = .unordered
                for index in list.items.indices {
                    list.items[index].taskState = nil
                }
            case let .ordered(start):
                list.kind = MarkdownListKind.ordered(start: start).starting(atItem: 0)
                for index in list.items.indices {
                    list.items[index].taskState = nil
                }
            case .task:
                list.kind = .unordered
                for index in list.items.indices where list.items[index].taskState == nil {
                    list.items[index].taskState = .unchecked
                }
        }
    }

    static func toggleTask(_ document: MarkdownDocument, _ selection: MarkdownLogicalSelection) -> MarkdownEditingResult {
        guard let location = listItemLocation(selection.path) else {
            return unchanged(document, selection)
        }
        var copy = document
        var changed = false
        let reached = updateBlock(at: location.list, in: &copy.blocks) { block in
            guard case var .list(list) = block, list.items.indices.contains(location.item), list.items[location.item].taskState != nil else {
                return
            }
            list.items[location.item].taskState = list.items[location.item].taskState == .checked ? .unchecked : .checked
            block = .list(list)
            changed = true
        }
        return reached && changed ? MarkdownEditingResult(document: copy, selection: selection) : unchanged(document, selection)
    }

    static func indent(_ document: MarkdownDocument, _ selection: MarkdownLogicalSelection) -> MarkdownEditingResult {
        guard let location = listItemLocation(selection.path), location.item > 0 else {
            return unchanged(document, selection)
        }
        var copy = document
        var restored = selection
        var changed = false
        _ = updateBlock(at: location.list, in: &copy.blocks) { block in
            guard case var .list(list) = block, list.items.indices.contains(location.item) else {
                return
            }
            let moved = list.items.remove(at: location.item)
            let parent = location.item - 1
            let nestedIndex: Int
            let nestedItem: Int
            if let last = list.items[parent].blocks.indices.last,
               case var .list(nested) = list.items[parent].blocks[last], sameMarkerType(nested.kind, list.kind) {
                nestedItem = nested.items.count
                nested.items.append(moved)
                list.items[parent].blocks[last] = .list(nested)
                nestedIndex = last
            } else {
                nestedIndex = list.items[parent].blocks.count
                nestedItem = 0
                list.items[parent].blocks.append(.list(MarkdownList(kind: restartedKind(list.kind), isTight: list.isTight, items: [moved])))
            }
            block = .list(list)
            let nestedListPath = MarkdownLogicalPath.listItemBlock(list: location.list, item: parent, block: nestedIndex)
            restored.path = relocating(
                selection.path,
                from: .listItemBlock(list: location.list, item: location.item, block: location.block),
                to: .listItemBlock(list: nestedListPath, item: nestedItem, block: location.block)
            )
            changed = true
        }
        return changed ? MarkdownEditingResult(document: copy, selection: restored) : unchanged(document, selection)
    }

    static func outdent(_ document: MarkdownDocument, _ selection: MarkdownLogicalSelection) -> MarkdownEditingResult {
        guard let inner = listItemLocation(selection.path) else {
            return unchanged(document, selection)
        }
        // A top-level item has no outer list, so it turns back into its blocks.
        guard case let .listItemBlock(outerListPath, parentItem, nestedBlock) = inner.list else {
            return liftListItem(document, selection)
        }
        var copy = document
        var movedItem: MarkdownListItem?
        _ = updateBlock(at: inner.list, in: &copy.blocks) { block in
            guard case var .list(list) = block, list.items.indices.contains(inner.item) else {
                return
            }
            // Siblings after the moved item become its children, so reading order is kept.
            movedItem = adopting(Array(list.items[(inner.item + 1)...]), of: list, into: list.items[inner.item])
            list.items.removeSubrange(inner.item...)
            block = .list(list)
        }
        guard var movedItem else {
            return unchanged(document, selection)
        }
        var newIndex = parentItem + 1
        var inserted = false
        _ = updateBlock(at: outerListPath, in: &copy.blocks) { block in
            guard case var .list(list) = block, list.items.indices.contains(parentItem) else {
                return
            }
            // So do the parent's blocks after the nested list.
            movedItem.blocks += list.items[parentItem].blocks[(nestedBlock + 1)...]
            list.items[parentItem].blocks.removeSubrange((nestedBlock + 1)...)
            if list.items[parentItem].blocks.indices.contains(nestedBlock),
               case let .list(nested) = list.items[parentItem].blocks[nestedBlock], nested.items.isEmpty {
                list.items[parentItem].blocks.remove(at: nestedBlock)
            }
            if list.items[parentItem].blocks.isEmpty {
                // The parent held only the moved item, which takes its place.
                movedItem.taskState = movedItem.taskState ?? list.items[parentItem].taskState
                list.items[parentItem] = movedItem
                newIndex = parentItem
            } else {
                list.items.insert(movedItem, at: newIndex)
            }
            block = .list(list)
            inserted = true
        }
        guard inserted else {
            return unchanged(document, selection)
        }
        var restored = selection
        restored.path = relocating(
            selection.path,
            from: .listItemBlock(list: inner.list, item: inner.item, block: inner.block),
            to: .listItemBlock(list: outerListPath, item: newIndex, block: inner.block)
        )
        return MarkdownEditingResult(document: copy, selection: restored)
    }

    /// Moves the quoted block containing the selection out of its block quote,
    /// splitting the quote around it.
    static func unquote(_ document: MarkdownDocument, _ selection: MarkdownLogicalSelection) -> MarkdownEditingResult {
        guard let (quotePath, child) = enclosingQuote(selection.path),
              case let .blockquote(children)? = block(at: quotePath, in: document.blocks),
              children.indices.contains(child) else {
            return unchanged(document, selection)
        }
        let before = Array(children[..<child])
        let after = Array(children[(child + 1)...])
        var replacement: [MarkdownBlock] = before.isEmpty ? [] : [.blockquote(before)]
        let liftedPath = offsetting(quotePath, by: replacement.count)
        replacement.append(children[child])
        if !after.isEmpty {
            replacement.append(.blockquote(after))
        }
        var copy = document
        guard replaceBlock(at: quotePath, with: replacement, in: &copy.blocks) else {
            return unchanged(document, selection)
        }
        var restored = selection
        restored.path = relocating(selection.path, from: .blockquote(parent: quotePath, child: child), to: liftedPath)
        return MarkdownEditingResult(document: copy, selection: restored)
    }

    /// Turns the list item containing the selection back into its blocks,
    /// splitting the list around it.
    static func liftListItem(_ document: MarkdownDocument, _ selection: MarkdownLogicalSelection) -> MarkdownEditingResult {
        guard let location = listItemLocation(selection.path),
              case let .list(list)? = block(at: location.list, in: document.blocks),
              list.items.indices.contains(location.item) else {
            return unchanged(document, selection)
        }
        var replacement: [MarkdownBlock] = []
        if location.item > 0 {
            var preceding = list
            preceding.items = Array(list.items[..<location.item])
            replacement.append(.list(preceding))
        }
        let liftedPath = offsetting(location.list, by: replacement.count + location.block)
        replacement += list.items[location.item].blocks
        if location.item + 1 < list.items.count {
            var following = list
            following.items = Array(list.items[(location.item + 1)...])
            following.kind = list.kind.starting(atItem: location.item + 1)
            replacement.append(.list(following))
        }
        var copy = document
        guard replaceBlock(at: location.list, with: replacement, in: &copy.blocks) else {
            return unchanged(document, selection)
        }
        var restored = selection
        restored.path = relocating(
            selection.path,
            from: .listItemBlock(list: location.list, item: location.item, block: location.block),
            to: liftedPath
        )
        return MarkdownEditingResult(document: copy, selection: restored)
    }

    /// Replaces one block with several in its container.
    static func replaceBlock(at path: MarkdownLogicalPath, with replacement: [MarkdownBlock], in blocks: inout [MarkdownBlock]) -> Bool {
        switch path {
            case let .block(index):
                guard blocks.indices.contains(index) else {
                    return false
                }
                blocks.replaceSubrange(index ... index, with: replacement)
                return true
            case let .blockquote(parent, child):
                var replaced = false
                updateBlock(at: parent, in: &blocks) { block in
                    guard case var .blockquote(children) = block, children.indices.contains(child) else {
                        return
                    }
                    children.replaceSubrange(child ... child, with: replacement)
                    block = .blockquote(children)
                    replaced = true
                }
                return replaced
            case let .listItemBlock(listPath, item, blockIndex):
                var replaced = false
                updateBlock(at: listPath, in: &blocks) { block in
                    guard case var .list(list) = block, list.items.indices.contains(item),
                          list.items[item].blocks.indices.contains(blockIndex) else {
                        return
                    }
                    list.items[item].blocks.replaceSubrange(blockIndex ... blockIndex, with: replacement)
                    block = .list(list)
                    replaced = true
                }
                return replaced
            case .tableCell:
                return false
        }
    }

    static func offsetting(_ path: MarkdownLogicalPath, by offset: Int) -> MarkdownLogicalPath {
        switch path {
            case let .block(index): .block(index + offset)
            case let .blockquote(parent, child): .blockquote(parent: parent, child: child + offset)
            case let .listItemBlock(list, item, block): .listItemBlock(list: list, item: item, block: block + offset)
            case .tableCell: path
        }
    }

    /// The block quote nearest to a path, and the index of the quoted block that contains it.
    static func enclosingQuote(_ path: MarkdownLogicalPath) -> (quote: MarkdownLogicalPath, child: Int)? {
        switch path {
            case let .blockquote(parent, child): (parent, child)
            case let .listItemBlock(list, _, _): enclosingQuote(list)
            case let .tableCell(table, _, _): enclosingQuote(table)
            case .block: nil
        }
    }

    /// A newly nested list numbers from one rather than inheriting its parent's start.
    static func restartedKind(_ kind: MarkdownListKind) -> MarkdownListKind {
        if case .ordered = kind {
            return .ordered(start: 1)
        }
        return kind
    }

    /// Whether two lists use the same marker type, ignoring an ordered list's start.
    static func sameMarkerType(_ lhs: MarkdownListKind, _ rhs: MarkdownListKind) -> Bool {
        restartedKind(lhs) == restartedKind(rhs)
    }

    static func relocating(_ path: MarkdownLogicalPath, from oldParent: MarkdownLogicalPath, to newParent: MarkdownLogicalPath) -> MarkdownLogicalPath {
        if path == oldParent {
            return newParent
        }
        switch path {
            case .block:
                return path
            case let .blockquote(parent, child):
                return .blockquote(parent: relocating(parent, from: oldParent, to: newParent), child: child)
            case let .listItemBlock(list, item, block):
                return .listItemBlock(list: relocating(list, from: oldParent, to: newParent), item: item, block: block)
            case let .tableCell(table, row, column):
                return .tableCell(table: relocating(table, from: oldParent, to: newParent), row: row, column: column)
        }
    }

    static func insertBlock(_ block: MarkdownBlock, in document: MarkdownDocument, selection: MarkdownLogicalSelection) -> MarkdownEditingResult {
        var copy = document
        guard let insertedPath = insert(block, after: structuralBlockPath(selection.path), in: &copy.blocks) else {
            return unchanged(document, selection)
        }
        let restoredPath: MarkdownLogicalPath = if case .table = block {
            .tableCell(table: insertedPath, row: 0, column: 0)
        } else {
            insertedPath
        }
        return MarkdownEditingResult(document: copy, selection: MarkdownLogicalSelection(path: restoredPath))
    }

    /// Inserts a rule after the selected block, or in place of an empty paragraph, with the caret after the rule.
    static func insertThematicBreak(in document: MarkdownDocument, selection: MarkdownLogicalSelection) -> MarkdownEditingResult {
        var result = insertBlock(.thematicBreak, in: document, selection: selection)
        if block(at: selection.path, in: document.blocks) == .paragraph([]) {
            var copy = document
            updateBlock(at: selection.path, in: &copy.blocks) { $0 = .thematicBreak }
            result = MarkdownEditingResult(document: copy, selection: MarkdownLogicalSelection(path: selection.path))
        }
        result.selection.utf16Offset = 1
        return result
    }

    static func structuralBlockPath(_ path: MarkdownLogicalPath) -> MarkdownLogicalPath {
        if case let .tableCell(table, _, _) = path {
            return table
        }
        return path
    }

    static func insert(_ newBlock: MarkdownBlock, after path: MarkdownLogicalPath, in blocks: inout [MarkdownBlock]) -> MarkdownLogicalPath? {
        switch path {
            case let .block(index):
                guard blocks.indices.contains(index) else {
                    return nil
                }
                blocks.insert(newBlock, at: index + 1)
                return .block(index + 1)
            case let .blockquote(parent, child):
                var result: MarkdownLogicalPath?
                _ = updateBlock(at: parent, in: &blocks) { block in
                    guard case var .blockquote(children) = block, children.indices.contains(child) else {
                        return
                    }
                    children.insert(newBlock, at: child + 1)
                    block = .blockquote(children)
                    result = .blockquote(parent: parent, child: child + 1)
                }
                return result
            case let .listItemBlock(listPath, item, blockIndex):
                var result: MarkdownLogicalPath?
                _ = updateBlock(at: listPath, in: &blocks) { block in
                    guard case var .list(list) = block, list.items.indices.contains(item), list.items[item].blocks.indices.contains(blockIndex) else {
                        return
                    }
                    list.items[item].blocks.insert(newBlock, at: blockIndex + 1)
                    block = .list(list)
                    result = .listItemBlock(list: listPath, item: item, block: blockIndex + 1)
                }
                return result
            case .tableCell:
                return nil
        }
    }

    static func editTable(_ document: MarkdownDocument, _ selection: MarkdownLogicalSelection, operation: TableOperation) -> MarkdownEditingResult {
        guard case let .tableCell(tablePath, row, column) = selection.path else {
            return unchanged(document, selection)
        }
        var copy = document
        var restored = selection
        var changed = false
        _ = updateBlock(at: tablePath, in: &copy.blocks) { block in
            guard case var .table(table) = block,
                  table.content(at: MarkdownTableCellPosition(row: row, column: column)) != nil else {
                return
            }
            table.pad(toColumnCount: table.columnCount)
            let columnCount = table.alignments.count
            switch operation {
                case .insertRow:
                    table.rows.insert(MarkdownTableRow(cells: Array(repeating: MarkdownTableCell(content: []), count: columnCount)), at: row)
                    restored.path = .tableCell(table: tablePath, row: row + 1, column: column)
                case .deleteRow:
                    guard row > 0 else {
                        return
                    }
                    table.rows.remove(at: row - 1)
                    restored.path = .tableCell(table: tablePath, row: min(row, table.rows.count), column: column)
                case let .moveRow(direction):
                    guard row > 0 else {
                        return
                    }
                    let source = row - 1
                    let destination = direction == .backward ? source - 1 : source + 1
                    guard table.rows.indices.contains(destination) else {
                        return
                    }
                    table.rows.swapAt(source, destination)
                    restored.path = .tableCell(table: tablePath, row: destination + 1, column: column)
                case .insertColumn:
                    guard columnCount < MarkdownWriter.maximumTableColumnCount else {
                        return
                    }
                    table.alignments.insert(.none, at: column + 1)
                    table.header.cells.insert(MarkdownTableCell(content: []), at: column + 1)
                    for index in table.rows.indices {
                        table.rows[index].cells.insert(MarkdownTableCell(content: []), at: column + 1)
                    }
                    restored.path = .tableCell(table: tablePath, row: row, column: column + 1)
                case .deleteColumn:
                    guard columnCount > 1 else {
                        return
                    }
                    table.alignments.remove(at: column)
                    table.header.cells.remove(at: column)
                    for index in table.rows.indices {
                        table.rows[index].cells.remove(at: column)
                    }
                    restored.path = .tableCell(table: tablePath, row: row, column: min(column, columnCount - 2))
                case let .moveColumn(direction):
                    let destination = direction == .backward ? column - 1 : column + 1
                    guard table.alignments.indices.contains(destination) else {
                        return
                    }
                    table.alignments.swapAt(column, destination)
                    table.header.cells.swapAt(column, destination)
                    for index in table.rows.indices {
                        table.rows[index].cells.swapAt(column, destination)
                    }
                    restored.path = .tableCell(table: tablePath, row: row, column: destination)
                case let .align(alignment):
                    table.alignments[column] = alignment
            }
            block = .table(table)
            changed = true
        }
        switch operation {
            case .insertRow,
                 .deleteRow,
                 .insertColumn,
                 .deleteColumn:
                // Another cell gets the caret, whose text the old offsets don't fit.
                restored.utf16Offset = 0
                restored.utf16Length = 0
            case .moveRow,
                 .moveColumn,
                 .align:
                break
        }
        return changed ? MarkdownEditingResult(document: copy, selection: restored) : unchanged(document, selection)
    }

    @discardableResult static func updateInlines(at path: MarkdownLogicalPath, in blocks: inout [MarkdownBlock], edit: (inout [MarkdownInline]) -> Void) -> Bool {
        switch path {
            case let .tableCell(tablePath, row, column):
                updateBlock(at: tablePath, in: &blocks) { block in
                    let position = MarkdownTableCellPosition(row: row, column: column)
                    guard case var .table(table) = block, let stored = table.content(at: position) else {
                        return
                    }
                    // A cell shows each `<br />` as one line break, which the selection's offsets count.
                    var content = stored.map(MarkdownTableCellSourceCodec.editableInline)
                    edit(&content)
                    table.setContent(content.flatMap(MarkdownTableCellSourceCodec.storedInlines), at: position)
                    block = .table(table)
                }
            default:
                updateBlock(at: path, in: &blocks) { block in
                    switch block {
                        case var .paragraph(content):
                            edit(&content)
                            block = .paragraph(content)
                        case let .heading(level, oldContent):
                            var content = oldContent
                            edit(&content)
                            block = .heading(level: level, content: content)
                        default:
                            break
                    }
                }
        }
    }

    /// Edits the block at a path, writing it back only when the edit changed it.
    ///
    /// Mutating an element in place copies an array that still shares storage
    /// with the original document, so an edit that changes nothing would copy
    /// every ancestor array and defeat the identity check in document equality.
    @discardableResult static func updateBlock(at path: MarkdownLogicalPath, in blocks: inout [MarkdownBlock], edit: (inout MarkdownBlock) -> Void) -> Bool {
        switch path {
            case let .block(index):
                guard blocks.indices.contains(index) else {
                    return false
                }
                var block = blocks[index]
                edit(&block)
                if block != blocks[index] {
                    blocks[index] = block
                }
                return true
            case let .blockquote(parent, child):
                return updateBlock(at: parent, in: &blocks) { block in
                    guard case var .blockquote(children) = block, children.indices.contains(child) else {
                        return
                    }
                    var updated = children[child]
                    edit(&updated)
                    guard updated != children[child] else {
                        return
                    }
                    children[child] = updated
                    block = .blockquote(children)
                }
            case let .listItemBlock(listPath, item, blockIndex):
                return updateBlock(at: listPath, in: &blocks) { block in
                    guard case var .list(list) = block, list.items.indices.contains(item), list.items[item].blocks.indices.contains(blockIndex) else {
                        return
                    }
                    var updated = list.items[item].blocks[blockIndex]
                    edit(&updated)
                    guard updated != list.items[item].blocks[blockIndex] else {
                        return
                    }
                    list.items[item].blocks[blockIndex] = updated
                    block = .list(list)
                }
            case .tableCell:
                return false
        }
    }

    static func containingListPath(_ path: MarkdownLogicalPath) -> MarkdownLogicalPath? {
        switch path {
            case let .listItemBlock(list, _, _): list
            case let .blockquote(parent, _): containingListPath(parent)
            case let .tableCell(table, _, _): containingListPath(table)
            case .block: nil
        }
    }

    static func listItemLocation(_ path: MarkdownLogicalPath) -> (list: MarkdownLogicalPath, item: Int, block: Int)? {
        switch path {
            case let .listItemBlock(list, item, block): (list, item, block)
            case let .blockquote(parent, _): listItemLocation(parent)
            case let .tableCell(table, _, _): listItemLocation(table)
            case .block: nil
        }
    }
}

extension MarkdownEditingEngine {
    /// Converts a paragraph whose typed marker was already removed into the shortcut's block.
    ///
    /// Returns nil where the shortcut does not apply, so the typed characters stay text:
    /// list markers inside a list, or a task marker anywhere but the first paragraph of
    /// an ordinary list item or outside lists.
    static func apply(
        _ shortcut: MarkdownTypingShortcut,
        toParagraphAt path: MarkdownLogicalPath,
        in document: MarkdownDocument
    ) -> MarkdownEditingResult? {
        let selection = MarkdownLogicalSelection(path: path)
        let isInList = containingListPath(path) != nil
        let result: MarkdownEditingResult
        switch shortcut {
            case let .heading(level):
                result = apply(.convertBlock(.heading(level)), to: document, selection: selection)
            case .blockquote:
                // Not the quote command, which removes the quote around a quoted paragraph:
                // a marker typed inside a quote nests another, as `> > ` does in Markdown.
                var copy = document
                updateBlock(at: path, in: &copy.blocks) { block in
                    block = .blockquote([block])
                }
                result = MarkdownEditingResult(document: copy, selection: MarkdownLogicalSelection(path: .blockquote(parent: path, child: 0)))
            case let .codeBlock(info):
                result = apply(.convertBlock(.code(info: info)), to: document, selection: selection)
            case .bulletList where !isInList:
                result = apply(.convertList(.unordered), to: document, selection: selection)
            case let .orderedList(start) where !isInList:
                result = apply(.convertList(.ordered(start: start)), to: document, selection: selection)
            case let .task(state) where !isInList:
                result = apply(.convertList(.task), to: document, selection: selection)
                if state == .checked {
                    return apply(.toggleTask, to: result.document, selection: result.selection)
                }
            case let .task(state):
                guard case let .listItemBlock(listPath, item, 0) = path else {
                    return nil
                }
                var copy = document
                _ = updateBlock(at: listPath, in: &copy.blocks) { block in
                    guard case var .list(list) = block, list.items.indices.contains(item),
                          list.items[item].taskState == nil else {
                        return
                    }
                    list.items[item].taskState = state
                    block = .list(list)
                }
                result = MarkdownEditingResult(document: copy, selection: selection)
            case .bulletList,
                 .orderedList:
                return nil
        }
        return result.document == document || result.document.nestsTooDeeply ? nil : result
    }
}

private extension String.Index {
    func encodedOffsetInCharacter(in text: String) -> String.Index {
        guard self != text.endIndex else {
            return self
        }
        return text.rangeOfComposedCharacterSequence(at: self).lowerBound
    }
}
