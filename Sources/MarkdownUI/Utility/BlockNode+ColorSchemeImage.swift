import SwiftUI

extension MarkdownContent {
    func blocks(matching colorScheme: ColorScheme) -> [BlockNode] {
        self.blocks(matching: colorScheme, conditionalImageBlockIndices: self.colorSchemeImageBlockIndices)
    }

    func blocks(matching colorScheme: ColorScheme, conditionalImageBlockIndices indices: [Int]) -> [BlockNode] {
        guard !indices.isEmpty else {
            return self.blocks
        }
        var result = self.blocks
        // In reverse, so removing a block doesn't move the ones that are still to be filtered.
        for index in indices.reversed() {
            if let changed = self.blocks[index].filteringImagesIfChanged(matching: colorScheme) {
                result.replaceSubrange(index ... index, with: changed)
            }
        }
        return result
    }
}

extension BlockNode {
    var containsColorSchemeImages: Bool {
        switch self {
            case let .blockquote(children):
                children.contains(where: \.containsColorSchemeImages)
            case let .bulletedList(_, items),
                 let .numberedList(_, _, items):
                items.contains { $0.children.contains(where: \.containsColorSchemeImages) }
            case let .taskList(_, items):
                items.contains { $0.children.contains(where: \.containsColorSchemeImages) }
            case let .paragraph(content),
                 let .heading(_, content, _):
                content.contains(where: \.containsColorSchemeImages)
            case let .table(_, rows):
                rows.contains { $0.cells.contains { $0.content.contains(where: \.containsColorSchemeImages) } }
            case .codeBlock,
                 .htmlBlock,
                 .thematicBreak:
                false
        }
    }
}

private extension InlineNode {
    var containsColorSchemeImages: Bool {
        if case let .image(source, _, _) = self,
           source.contains("#"),
           let fragment = URL(string: source)?.fragment?.lowercased(),
           fragment == "gh-dark-mode-only" || fragment == "gh-light-mode-only" {
            return true
        }
        return self.children.contains(where: \.containsColorSchemeImages)
    }
}

extension Sequence<BlockNode> {
    func filterImagesMatching(colorScheme: ColorScheme) -> [BlockNode] {
        let blocks = Array(self)
        return blocks.updatingChangedElements { $0.filteringImagesIfChanged(matching: colorScheme) } ?? blocks
    }
}

private extension BlockNode {
    /// `nil` means the original node and all its array storage can be retained. The result is empty if the
    /// node was a paragraph that has nothing left to show.
    func filteringImagesIfChanged(matching colorScheme: ColorScheme) -> [BlockNode]? {
        switch self {
            case let .blockquote(children):
                children.updatingChangedElements {
                    $0.filteringImagesIfChanged(matching: colorScheme)
                }.map { [.blockquote(children: $0)] }
            case let .bulletedList(isTight, items):
                items.updatingChangedElements { item in
                    item.children.updatingChangedElements {
                        $0.filteringImagesIfChanged(matching: colorScheme)
                    }.map { [RawListItem(children: $0, isCompleted: item.isCompleted)] }
                }.map { [.bulletedList(isTight: isTight, items: $0)] }
            case let .numberedList(isTight, start, items):
                items.updatingChangedElements { item in
                    item.children.updatingChangedElements {
                        $0.filteringImagesIfChanged(matching: colorScheme)
                    }.map { [RawListItem(children: $0, isCompleted: item.isCompleted)] }
                }.map { [.numberedList(isTight: isTight, start: start, items: $0)] }
            case let .taskList(isTight, items):
                items.updatingChangedElements { item in
                    item.children.updatingChangedElements {
                        $0.filteringImagesIfChanged(matching: colorScheme)
                    }.map { [RawTaskListItem(isCompleted: item.isCompleted, children: $0)] }
                }.map { [.taskList(isTight: isTight, items: $0)] }
            case let .paragraph(content):
                content.filteringImagesIfChanged(matching: colorScheme)
                    .map { $0.allSatisfy(\.isSpace) ? [] : [.paragraph(content: $0)] }
            case let .heading(level, content, identifier):
                content.filteringImagesIfChanged(matching: colorScheme)
                    .map { [.heading(level: level, content: $0, identifier: identifier)] }
            case let .table(columnAlignments, rows):
                rows.updatingChangedElements { row in
                    row.cells.updatingChangedElements { cell in
                        cell.content.filteringImagesIfChanged(matching: colorScheme)
                            .map { [RawTableCell(content: $0)] }
                    }.map { [RawTableRow(cells: $0)] }
                }.map { [.table(columnAlignments: columnAlignments, rows: $0)] }
            case .codeBlock,
                 .htmlBlock,
                 .thematicBreak:
                nil
        }
    }
}

private extension Array {
    /// Copy only when a descendant supplies a replacement, which is empty to remove the element.
    /// `nil` denotes no changes.
    func updatingChangedElements(_ transform: (Element) -> [Element]?) -> Self? {
        var result: Self?
        for index in self.indices {
            if let replacement = transform(self[index]) {
                if result == nil {
                    result = Array(self[..<index])
                }
                result?.append(contentsOf: replacement)
            } else {
                result?.append(self[index])
            }
        }
        return result
    }
}

private extension [InlineNode] {
    func filteringImagesIfChanged(matching colorScheme: ColorScheme) -> Self? {
        self.updatingChangedElements { inline in
            if case let .image(source, _, _) = inline,
               source.contains("#"),
               let url = URL(string: source),
               !url.matchesColorScheme(colorScheme) {
                return []
            }
            return inline.children.filteringImagesIfChanged(matching: colorScheme).map { children in
                if children.isEmpty, !inline.isImage {
                    return []
                }
                var replacement = inline
                replacement.children = children
                return [replacement]
            }
        }
    }
}

private extension InlineNode {
    var isImage: Bool {
        if case .image = self {
            return true
        }
        return false
    }

    /// Whether the node only separates other nodes.
    var isSpace: Bool {
        switch self {
            case .softBreak,
                 .lineBreak:
                true
            case let .text(text):
                text.allSatisfy(\.isWhitespace)
            default:
                false
        }
    }
}

private extension URL {
    func matchesColorScheme(_ colorScheme: ColorScheme) -> Bool {
        guard let fragment = self.fragment?.lowercased() else {
            return true
        }

        switch colorScheme {
            case .light:
                return fragment != "gh-dark-mode-only"
            case .dark:
                return fragment != "gh-light-mode-only"
            @unknown default:
                return true
        }
    }
}
