import Foundation

/// A result builder that you can use to compose task lists.
///
/// You don't call the methods of the result builder directly. Instead, Swift uses them to combine the elements
/// you declare in any closure with the `@TaskListContentBuilder` attribute. In particular, you rely on
/// this behavior when you declare the `content` inside a list element initializer such as
/// ``TaskList/init(tight:items:)``.
@resultBuilder public enum TaskListContentBuilder {
    /// Joins the items from every statement in the closure, in order.
    public static func buildBlock(_ components: [TaskListItem]...) -> [TaskListItem] {
        components.flatMap(\.self)
    }

    /// Turns a string into an unchecked task list item with one paragraph.
    ///
    /// The string is literal text, so Markdown syntax in it isn't parsed. To use Markdown, pass the
    /// string inside a ``TaskListItem``.
    public static func buildExpression(_ expression: String) -> [TaskListItem] {
        [.init(expression)]
    }

    /// Adds a task list item as it is.
    public static func buildExpression(_ expression: TaskListItem) -> [TaskListItem] {
        [expression]
    }

    /// Joins the items that each iteration of a `for` loop produces.
    public static func buildArray(_ components: [[TaskListItem]]) -> [TaskListItem] {
        components.flatMap(\.self)
    }

    /// Supports an `if` without `else`, adding no items when the condition is false.
    public static func buildOptional(_ component: [TaskListItem]?) -> [TaskListItem] {
        component ?? []
    }

    /// Returns the items of the first branch of an `if`-`else` or `switch` statement.
    public static func buildEither(first component: [TaskListItem]) -> [TaskListItem] {
        component
    }

    /// Returns the items of the second branch of an `if`-`else` or `switch` statement.
    public static func buildEither(second component: [TaskListItem]) -> [TaskListItem] {
        component
    }
}
