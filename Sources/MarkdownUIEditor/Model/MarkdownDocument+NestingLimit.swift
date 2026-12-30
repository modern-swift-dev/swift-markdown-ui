internal import MarkdownUICore

extension MarkdownDocument {
    /// Replaces containers nested deeper than the parser allows with their contents, like the parser does.
    func limitingNesting() -> MarkdownDocument {
        guard nestsTooDeeply else {
            return self
        }
        return MarkdownEditingEngine.loosened(MarkdownDocument(blocks: blocks.limitingNesting(to: MarkdownCMark.maximumNestingDepth)))
    }

    var nestsTooDeeply: Bool {
        blocks.contains { $0.nestsDeeper(than: MarkdownCMark.maximumNestingDepth) }
    }
}

extension EditorNodePath {
    /// The levels of nesting that a block at this path has left.
    var remainingNestingLevels: Int {
        components.dropFirst().reduce(MarkdownCMark.maximumNestingDepth) { levels, component in
            if case .blockquoteBlock = component {
                levels - MarkdownCMark.quoteNestingLevels
            } else {
                // A list item has two components, and it is a level too.
                levels - 1
            }
        }
    }
}

extension [MarkdownBlock] {
    /// Replaces containers nested deeper than `levels` with their contents, like the parser does.
    func limitingNesting(to levels: Int) -> [MarkdownBlock] {
        guard contains(where: { $0.nestsDeeper(than: levels) }) else {
            return self
        }
        return flattened { $0.nestingLevels > levels ? $0.containedBlocks : nil }
            .map { $0.limitingContents(to: levels) }
    }

    /// The contents of a quote or list item, which keep at least an empty paragraph.
    fileprivate func limitingContents(to levels: Int) -> [MarkdownBlock] {
        let blocks = limitingNesting(to: levels)
        return blocks.isEmpty ? [.paragraph([])] : blocks
    }
}

extension [MarkdownInline] {
    /// Replaces containers nested deeper than `levels` with their contents, like the parser does.
    func limitingNesting(to levels: Int) -> [MarkdownInline] {
        guard contains(where: { $0.nestsDeeper(than: levels) }) else {
            return self
        }
        return levels > 0 ? map { $0.limitingContents(to: levels) } : MarkdownEditingEngine.normalized(flattened { $0.children })
    }
}

private extension MarkdownBlock {
    /// The blocks in this quote or list, or nil for other blocks.
    var containedBlocks: [MarkdownBlock]? {
        switch self {
            case let .blockquote(children):
                children
            case let .list(list):
                list.items.flatMap(\.blocks)
            case .codeBlock,
                 .html,
                 .paragraph,
                 .heading,
                 .table,
                 .thematicBreak:
                nil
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
        switch self {
            case let .blockquote(children):
                levels < nestingLevels || children.contains { $0.nestsDeeper(than: levels - nestingLevels) }
            // The items of a list are a level of their own, like the rows and cells of a table.
            case let .list(list):
                levels <= 0 || list.items.contains { $0.blocks.contains { $0.nestsDeeper(than: levels - 2) } }
            case let .paragraph(content),
                 let .heading(_, content):
                content.contains { $0.nestsDeeper(than: levels - 1) }
            case let .table(table):
                ([table.header] + table.rows).contains { $0.cells.contains { $0.content.contains { $0.nestsDeeper(than: levels - 3) } } }
            case .codeBlock,
                 .html,
                 .thematicBreak:
                false
        }
    }

    func limitingContents(to levels: Int) -> MarkdownBlock {
        switch self {
            case let .blockquote(children):
                .blockquote(children.limitingContents(to: levels - nestingLevels))
            case let .list(list):
                .list(MarkdownList(kind: list.kind, isTight: list.isTight, items: list.items.map {
                    MarkdownListItem(taskState: $0.taskState, blocks: $0.blocks.limitingContents(to: levels - 2))
                }))
            case let .paragraph(content):
                .paragraph(content.limitingNesting(to: levels - 1))
            case let .heading(level, content):
                .heading(level: level, content: content.limitingNesting(to: levels - 1))
            case let .table(table):
                .table(MarkdownTable(
                    alignments: table.alignments,
                    header: table.header.limitingContents(to: levels - 1),
                    rows: table.rows.map { $0.limitingContents(to: levels - 1) }
                ))
            case .codeBlock,
                 .html,
                 .thematicBreak:
                self
        }
    }
}

private extension MarkdownTableRow {
    func limitingContents(to levels: Int) -> MarkdownTableRow {
        MarkdownTableRow(cells: cells.map { MarkdownTableCell(content: $0.content.limitingNesting(to: levels - 2)) })
    }
}

private extension MarkdownInline {
    /// The contents of this inline, or nil for one that can't hold others.
    var children: [MarkdownInline]? {
        switch self {
            case let .emphasis(children),
                 let .strong(children),
                 let .strikethrough(children),
                 let .link(_, _, children),
                 let .image(_, _, children):
                children
            case .text,
                 .softBreak,
                 .lineBreak,
                 .code,
                 .html:
                nil
        }
    }

    func nestsDeeper(than levels: Int) -> Bool {
        guard let children else {
            return false
        }
        return levels <= 0 || children.contains { $0.nestsDeeper(than: levels - 1) }
    }

    func limitingContents(to levels: Int) -> MarkdownInline {
        switch self {
            case let .emphasis(children):
                .emphasis(children.limitingNesting(to: levels - 1))
            case let .strong(children):
                .strong(children.limitingNesting(to: levels - 1))
            case let .strikethrough(children):
                .strikethrough(children.limitingNesting(to: levels - 1))
            case let .link(destination, title, children):
                .link(destination: destination, title: title, children: children.limitingNesting(to: levels - 1))
            case let .image(source, title, children):
                .image(source: source, title: title, children: children.limitingNesting(to: levels - 1))
            case .text,
                 .softBreak,
                 .lineBreak,
                 .code,
                 .html:
                self
        }
    }
}
