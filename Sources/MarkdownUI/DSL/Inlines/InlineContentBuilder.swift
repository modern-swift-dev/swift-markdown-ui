import Foundation

/// A result builder that you can use to compose Markdown inline content.
///
/// You don't call the methods of the result builder directly. Instead, MarkdownUI annotates the `content` parameter of the
/// ``Paragraph``, ``Heading``, and ``TextTableColumn`` initializers with the `@InlineContentBuilder` attribute,
/// implicitly calling this builder for you.
@resultBuilder public enum InlineContentBuilder {
    /// Joins the inlines from every statement in the closure, in order. No spaces or breaks are added between them.
    public static func buildBlock(_ components: InlineContentProtocol...) -> InlineContent {
        .init(components)
    }

    /// Adds an inline element or inline content value.
    public static func buildExpression(_ expression: InlineContentProtocol) -> InlineContent {
        expression._inlineContent
    }

    /// Adds a string as literal text. Markdown syntax in it isn't parsed.
    public static func buildExpression(_ expression: String) -> InlineContent {
        .init(expression)
    }

    /// Joins the inlines that each iteration of a `for` loop produces.
    public static func buildArray(_ components: [InlineContentProtocol]) -> InlineContent {
        .init(components)
    }

    /// Supports an `if` without `else`, adding nothing when the condition is false.
    public static func buildOptional(_ component: InlineContentProtocol?) -> InlineContent {
        component?._inlineContent ?? .init()
    }

    /// Returns the inlines of the first branch of an `if`-`else` or `switch` statement.
    public static func buildEither(first component: InlineContentProtocol) -> InlineContent {
        component._inlineContent
    }

    /// Returns the inlines of the second branch of an `if`-`else` or `switch` statement.
    public static func buildEither(second component: InlineContentProtocol) -> InlineContent {
        component._inlineContent
    }
}
