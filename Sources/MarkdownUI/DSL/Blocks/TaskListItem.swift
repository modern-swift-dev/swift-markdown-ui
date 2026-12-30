import Foundation

/// A Markdown task list item.
///
/// You can use task list items to compose task lists.
///
/// ```swift
/// MarkdownView {
///   Paragraph {
///     "Things to do:"
///   }
///   TaskList {
///     TaskListItem(isCompleted: true) {
///       Paragraph {
///         Strikethrough("A finished task")
///       }
///     }
///     TaskListItem {
///       "An unfinished task"
///     }
///     "Another unfinished task"
///   }
/// }
/// ```
public struct TaskListItem: Hashable, Sendable {
    let isCompleted: Bool
    let children: [BlockNode]

    init(isCompleted: Bool, children: [BlockNode]) {
        self.isCompleted = isCompleted
        self.children = children
    }

    init(_ text: String) {
        self.init(isCompleted: false, children: [.paragraph(content: [.text(text)])])
    }

    /// Creates a task list item from any number of blocks.
    /// - Parameters:
    ///   - isCompleted: Whether the item's marker is checked. The default is `false`.
    ///   - content: A Markdown content builder that returns the blocks of the item. Strings in it are
    ///     parsed as Markdown.
    public init(isCompleted: Bool = false, @MarkdownContentBuilder content: () -> MarkdownContent) {
        self.init(isCompleted: isCompleted, children: content().blocks)
    }
}
