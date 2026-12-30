internal import MarkdownUICore

extension [BlockNode] {
    /// Replaces containers nested deeper than `levels` with their contents, like the parser does.
    func limitingNesting(to levels: Int = MarkdownCMark.maximumNestingDepth) -> [BlockNode] {
        guard self.contains(where: { $0.nestsDeeper(than: levels) }) else {
            return self
        }
        return self.flattened { $0.isContainer && $0.nestingLevels > levels ? $0.children : nil }
            .map { $0.limitingContents(to: levels) }
    }
}

extension [InlineNode] {
    /// Replaces containers nested deeper than `levels` with their contents, like the parser does.
    func limitingNesting(to levels: Int = MarkdownCMark.maximumNestingDepth) -> [InlineNode] {
        guard self.contains(where: { $0.nestsDeeper(than: levels) }) else {
            return self
        }
        guard levels > 0 else {
            return self.flattened { $0.isContainer ? $0.children : nil }
        }
        return self.map { inline in
            var inline = inline
            inline.children = inline.children.limitingNesting(to: levels - 1)
            return inline
        }
    }
}

private extension BlockNode {
    var isContainer: Bool {
        switch self {
            case .blockquote,
                 .bulletedList,
                 .numberedList,
                 .taskList:
                true
            case .codeBlock,
                 .htmlBlock,
                 .paragraph,
                 .heading,
                 .table,
                 .thematicBreak:
                false
        }
    }

    /// The levels that this block takes up, without its contents.
    var nestingLevels: Int {
        guard case .blockquote = self else {
            return 1
        }
        return MarkdownCMark.quoteNestingLevels
    }

    func nestsDeeper(than levels: Int) -> Bool {
        guard levels >= self.nestingLevels || !self.isContainer else {
            return true
        }
        return switch self {
            case let .blockquote(children):
                children.contains { $0.nestsDeeper(than: levels - self.nestingLevels) }
            // The items of a list are a level of their own, like the rows and cells of a table.
            case let .bulletedList(_, items),
                 let .numberedList(_, _, items):
                items.contains { $0.children.contains { $0.nestsDeeper(than: levels - 2) } }
            case let .taskList(_, items):
                items.contains { $0.children.contains { $0.nestsDeeper(than: levels - 2) } }
            case let .paragraph(content),
                 let .heading(_, content, _):
                content.contains { $0.nestsDeeper(than: levels - 1) }
            case let .table(_, rows):
                rows.contains { $0.cells.contains { $0.content.contains { $0.nestsDeeper(than: levels - 3) } } }
            case .codeBlock,
                 .htmlBlock,
                 .thematicBreak:
                false
        }
    }

    func limitingContents(to levels: Int) -> BlockNode {
        switch self {
            case let .blockquote(children):
                return .blockquote(children: children.limitingNesting(to: levels - self.nestingLevels))
            // An item can get several paragraphs, which the HTML of a tight list would join.
            case let .bulletedList(isTight, items):
                let items = items.limitingContents(to: levels - 2)
                return .bulletedList(isTight: isTight && items.canBeTight, items: items)
            case let .numberedList(isTight, start, items):
                let items = items.limitingContents(to: levels - 2)
                return .numberedList(isTight: isTight && items.canBeTight, start: start, items: items)
            case let .taskList(isTight, items):
                let contents = items.map { RawListItem(children: $0.children) }.limitingContents(to: levels - 2)
                return .taskList(isTight: isTight && contents.canBeTight, items: zip(items, contents).map {
                    RawTaskListItem(isCompleted: $0.isCompleted, children: $1.children)
                })
            case let .paragraph(content):
                return .paragraph(content: content.limitingNesting(to: levels - 1))
            case let .heading(level, content, identifier):
                return .heading(level: level, content: content.limitingNesting(to: levels - 1), identifier: identifier)
            case let .table(columnAlignments, rows):
                return .table(columnAlignments: columnAlignments, rows: rows.map { row in
                    RawTableRow(cells: row.cells.map { RawTableCell(content: $0.content.limitingNesting(to: levels - 3)) })
                })
            case .codeBlock,
                 .htmlBlock,
                 .thematicBreak:
                return self
        }
    }
}

private extension [RawListItem] {
    func limitingContents(to levels: Int) -> [RawListItem] {
        self.map { RawListItem(children: $0.children.limitingNesting(to: levels), isCompleted: $0.isCompleted) }
    }
}

private extension InlineNode {
    var isContainer: Bool {
        switch self {
            case .emphasis,
                 .strong,
                 .strikethrough,
                 .link,
                 .image:
                true
            case .text,
                 .softBreak,
                 .lineBreak,
                 .code,
                 .html:
                false
        }
    }

    func nestsDeeper(than levels: Int) -> Bool {
        self.isContainer && (levels <= 0 || self.children.contains { $0.nestsDeeper(than: levels - 1) })
    }
}
