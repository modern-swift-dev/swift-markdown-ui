import Foundation

/// A result builder that creates table columns from closures.
///
/// You don't call the methods of the result builder directly. Instead, MarkdownUI annotates the `columns`
/// parameter of the various ``TextTable`` initializers with the `@TextTableColumnBuilder` attribute,
/// implicitly calling this builder for you.
@resultBuilder public enum TextTableColumnBuilder<RowValue> {
    /// Joins the columns from every statement in the closure. Columns appear in the table in this order.
    public static func buildBlock(
        _ components: [TextTableColumn<RowValue>]...
    ) -> [TextTableColumn<RowValue>] {
        components.flatMap(\.self)
    }

    /// Adds a single column.
    public static func buildExpression(
        _ expression: TextTableColumn<RowValue>
    ) -> [TextTableColumn<RowValue>] {
        [expression]
    }

    /// Joins the columns that each iteration of a `for` loop produces.
    public static func buildArray(
        _ components: [[TextTableColumn<RowValue>]]
    ) -> [TextTableColumn<RowValue>] {
        components.flatMap(\.self)
    }

    /// Supports an `if` without `else`, adding no columns when the condition is false.
    public static func buildOptional(
        _ component: [TextTableColumn<RowValue>]?
    ) -> [TextTableColumn<RowValue>] {
        component ?? []
    }

    /// Returns the columns of the first branch of an `if`-`else` or `switch` statement.
    public static func buildEither(
        first component: [TextTableColumn<RowValue>]
    ) -> [TextTableColumn<RowValue>] {
        component
    }

    /// Returns the columns of the second branch of an `if`-`else` or `switch` statement.
    public static func buildEither(
        second component: [TextTableColumn<RowValue>]
    ) -> [TextTableColumn<RowValue>] {
        component
    }
}
