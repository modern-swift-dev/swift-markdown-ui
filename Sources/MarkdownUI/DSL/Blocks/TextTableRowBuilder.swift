import Foundation

/// A result builder that creates table rows from closures.
///
/// You don't call the methods of the result builder directly. Instead, MarkdownUI annotates the `rows`
/// parameter of the ``TextTable/init(columns:rows:)`` initializer with the
/// `@TextTableRowBuilder` attribute, implicitly calling this builder for you.
@resultBuilder public enum TextTableRowBuilder<Value> {
    /// Joins the rows from every statement in the closure. Rows appear in the table in this order.
    public static func buildBlock(_ components: [TextTableRow<Value>]...) -> [TextTableRow<Value>] {
        components.flatMap(\.self)
    }

    /// Adds a single row.
    public static func buildExpression(_ expression: TextTableRow<Value>) -> [TextTableRow<Value>] {
        [expression]
    }

    /// Joins the rows that each iteration of a `for` loop produces.
    public static func buildArray(_ components: [[TextTableRow<Value>]]) -> [TextTableRow<Value>] {
        components.flatMap(\.self)
    }

    /// Supports an `if` without `else`, adding no rows when the condition is false.
    public static func buildOptional(_ component: [TextTableRow<Value>]?) -> [TextTableRow<Value>] {
        component ?? []
    }

    /// Returns the rows of the first branch of an `if`-`else` or `switch` statement.
    public static func buildEither(first component: [TextTableRow<Value>]) -> [TextTableRow<Value>] {
        component
    }

    /// Returns the rows of the second branch of an `if`-`else` or `switch` statement.
    public static func buildEither(second component: [TextTableRow<Value>]) -> [TextTableRow<Value>] {
        component
    }
}
