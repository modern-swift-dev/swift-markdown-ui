import Foundation
internal import MarkdownUICore

/// A block-level construct in a Markdown document.
public enum MarkdownBlock: Hashable, Sendable {
    /// A block quote containing nested blocks.
    case blockquote([MarkdownBlock])
    /// An ordered, unordered, or task list.
    case list(MarkdownList)
    /// A fenced or indented code block, with an optional info string.
    case codeBlock(info: String?, content: String)
    /// A block of raw source preserved verbatim.
    ///
    /// This is HTML, YAML front matter, footnote definitions, a GitHub alert, or link definitions that no link uses.
    case html(String)
    /// A paragraph containing inline content.
    case paragraph([MarkdownInline])
    /// A heading with a level and inline content.
    case heading(level: MarkdownHeadingLevel, content: [MarkdownInline])
    /// A GitHub Flavored Markdown table.
    case table(MarkdownTable)
    /// A horizontal rule.
    case thematicBreak
}

/// The six heading levels supported by Markdown.
public enum MarkdownHeadingLevel: Int, CaseIterable, Hashable, Sendable {
    /// A level-one heading.
    case one = 1
    /// A level-two heading.
    case two
    /// A level-three heading.
    case three
    /// A level-four heading.
    case four
    /// A level-five heading.
    case five
    /// A level-six heading.
    case six
}

/// The content and layout metadata for a Markdown list.
public struct MarkdownList: Hashable, Sendable {
    /// Whether items use bullets or ordinal markers.
    public var kind: MarkdownListKind
    /// Whether adjacent list items omit blank lines.
    public var isTight: Bool
    /// The list items in source order.
    public var items: [MarkdownListItem]

    /// Creates a list with the given layout and items.
    ///
    /// Markdown separates paragraphs with blank lines, so the list isn't tight if an item holds
    /// neighbouring paragraphs, whatever the value of `isTight`.
    public init(kind: MarkdownListKind, isTight: Bool, items: [MarkdownListItem]) {
        self.kind = kind
        self.isTight = isTight && !items.contains { $0.hasNeighbouringParagraphs }
        self.items = items
    }
}

/// The marker style used by a Markdown list.
public enum MarkdownListKind: Hashable, Sendable {
    /// A list marked with bullets.
    case unordered
    /// A list numbered from the supplied value. Numbers are shown and saved between 0 and 999,999,999, the highest in Markdown.
    case ordered(start: Int)

    /// The kind of a list with the items of this one from `index` on.
    func starting(atItem index: Int) -> MarkdownListKind {
        switch self {
            case .unordered: self
            case let .ordered(start): .ordered(start: MarkdownWriter.listNumber(start: start, index: index))
        }
    }

    /// The Markdown marker of the item at `index`, with the space after it.
    func marker(ofItem index: Int) -> String {
        switch self {
            case .unordered: "- "
            case let .ordered(start): "\(MarkdownWriter.listNumber(start: start, index: index)). "
        }
    }
}

/// A single item in a Markdown list.
public struct MarkdownListItem: Hashable, Sendable {
    /// The item's checkbox state, or `nil` when it is not a task item.
    public var taskState: MarkdownTaskState?
    /// The blocks nested beneath this list marker.
    public var blocks: [MarkdownBlock]

    /// Creates a list item with optional task state.
    public init(taskState: MarkdownTaskState? = nil, blocks: [MarkdownBlock]) {
        self.taskState = taskState
        self.blocks = blocks
    }

    fileprivate var hasNeighbouringParagraphs: Bool {
        zip(blocks, blocks.dropFirst()).contains { previous, next in
            guard case let .paragraph(first) = previous, case let .paragraph(second) = next else {
                return false
            }
            return !first.isEmpty && !second.isEmpty
        }
    }
}

/// The checked state of a task-list item.
public enum MarkdownTaskState: Hashable, Sendable {
    /// The task is incomplete.
    case unchecked
    /// The task is complete.
    case checked
}
