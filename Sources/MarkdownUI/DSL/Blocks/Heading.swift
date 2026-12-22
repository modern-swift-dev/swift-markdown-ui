import Foundation

/// A Markdown heading element.
///
/// You can use heading elements to display titles and subtitles or mark different sections in the content.
///
/// ```swift
/// MarkdownView {
///   Heading {
///     "The largest heading"
///   }
///   Heading(.level2) {
///     "The second largest heading"
///   }
///   Heading(.level6) {
///     "The smallest heading"
///   }
/// }
/// ```
///
/// ![](Heading)
public struct Heading: MarkdownContentProtocol {
    /// The level of a heading. The raw value is the level number, where 1 is the most prominent.
    public enum Level: Int, Sendable {
        /// A first-level heading, written `#` in Markdown.
        case level1 = 1
        /// A second-level heading, written `##` in Markdown.
        case level2 = 2
        /// A third-level heading, written `###` in Markdown.
        case level3 = 3
        /// A fourth-level heading, written `####` in Markdown.
        case level4 = 4
        /// A fifth-level heading, written `#####` in Markdown.
        case level5 = 5
        /// A sixth-level heading, written `######` in Markdown.
        case level6 = 6
    }

    public var _markdownContent: MarkdownContent {
        .init(configurationBlock: .heading(level: self.level.rawValue, content: self.content.inlines))
    }

    private let level: Level
    private let content: InlineContent

    /// Creates a heading element with the specified level and inline content.
    /// - Parameters:
    ///   - level: A level that determines the heading size.
    ///   - content: The inline content for the heading.
    public init(_ level: Level = .level1, @InlineContentBuilder content: () -> InlineContent) {
        self.level = level
        self.content = content()
    }
}
