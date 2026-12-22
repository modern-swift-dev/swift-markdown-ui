import Foundation

/// A result builder that you can use to compose bulleted and numbered lists.
///
/// You don't call the methods of the result builder directly. Instead, Swift uses them to combine the elements
/// you declare in any closure with the `@ListContentBuilder` attribute. In particular, you rely on this
/// behavior when you declare the `content` inside a list element initializer such as
/// ``NumberedList/init(tight:start:items:)``.
@resultBuilder public enum ListContentBuilder {
    /// Joins the items from every statement in the closure, in order.
    public static func buildBlock(_ components: [ListItem]...) -> [ListItem] {
        components.flatMap(\.self)
    }

    /// Turns a string into a list item with one paragraph.
    ///
    /// The string is literal text, so Markdown syntax in it isn't parsed. To use Markdown, pass the
    /// string inside a ``ListItem``.
    public static func buildExpression(_ expression: String) -> [ListItem] {
        [.init(expression)]
    }

    /// Adds a list item as it is.
    public static func buildExpression(_ expression: ListItem) -> [ListItem] {
        [expression]
    }

    /// Joins the items that each iteration of a `for` loop produces.
    public static func buildArray(_ components: [[ListItem]]) -> [ListItem] {
        components.flatMap(\.self)
    }

    /// Supports an `if` without `else`, adding no items when the condition is false.
    public static func buildOptional(_ component: [ListItem]?) -> [ListItem] {
        component ?? []
    }

    /// Returns the items of the first branch of an `if`-`else` or `switch` statement.
    public static func buildEither(first component: [ListItem]) -> [ListItem] {
        component
    }

    /// Returns the items of the second branch of an `if`-`else` or `switch` statement.
    public static func buildEither(second component: [ListItem]) -> [ListItem] {
        component
    }
}
