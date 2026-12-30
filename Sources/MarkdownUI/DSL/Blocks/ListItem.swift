import Foundation

/// A Markdown list item.
///
/// You can use list items to compose bulleted and numbered lists.
///
/// ```swift
/// MarkdownView {
///   NumberedList {
///     ListItem {
///       "Item one"
///       "Additional paragraph"
///     }
///     ListItem {
///       "Item two"
///       BulletedList {
///         "Subitem one"
///         "Subitem two"
///       }
///     }
///   }
/// }
/// ```
///
/// ![](ListItem)
public struct ListItem: Hashable, Sendable {
    let children: [BlockNode]

    init(children: [BlockNode]) {
        self.children = children
    }

    init(_ text: String) {
        self.init(children: [.paragraph(content: [.text(text)])])
    }

    /// Creates a list item from any number of blocks.
    /// - Parameter content: A Markdown content builder that returns the blocks of the item. Strings in
    ///   it are parsed as Markdown.
    public init(@MarkdownContentBuilder content: () -> MarkdownContent) {
        self.init(children: content().blocks)
    }
}
