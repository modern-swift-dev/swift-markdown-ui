import Foundation

/// A result builder that you can use to compose Markdown content.
///
/// You don't call the methods of the result builder directly. Instead, Swift uses them to combine the elements
/// you declare in any closure with the `@MarkdownContentBuilder` attribute. In particular, you rely on
/// this behavior when you declare the `content` inside a Markdown view initializer such as
/// ``MarkdownView/init(baseURL:imageBaseURL:content:)``.
@resultBuilder public enum MarkdownContentBuilder {
    /// Joins the blocks from every statement in the closure, in order.
    public static func buildBlock(_ components: MarkdownContentProtocol...) -> MarkdownContent {
        .init(components)
    }

    /// Adds the blocks of a Markdown element or content value.
    public static func buildExpression(_ expression: MarkdownContentProtocol) -> MarkdownContent {
        expression._markdownContent
    }

    /// Parses a string as Markdown and adds its blocks.
    ///
    /// Parsed strings are kept in a shared, size-bounded cache, because builder closures run again each
    /// time a view's body is evaluated.
    public static func buildExpression(_ expression: String) -> MarkdownContent {
        MarkdownSourceCache.shared.content(for: expression)
    }

    /// Joins the blocks that each iteration of a `for` loop produces.
    public static func buildArray(_ components: [MarkdownContentProtocol]) -> MarkdownContent {
        .init(components)
    }

    /// Supports an `if` without `else`, adding no blocks when the condition is false.
    public static func buildOptional(_ component: MarkdownContentProtocol?) -> MarkdownContent {
        component?._markdownContent ?? .init()
    }

    /// Returns the blocks of the first branch of an `if`-`else` or `switch` statement.
    public static func buildEither(first component: MarkdownContentProtocol) -> MarkdownContent {
        component._markdownContent
    }

    /// Returns the blocks of the second branch of an `if`-`else` or `switch` statement.
    public static func buildEither(second component: MarkdownContentProtocol) -> MarkdownContent {
        component._markdownContent
    }
}
