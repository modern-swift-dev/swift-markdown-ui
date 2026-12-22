import Foundation

/// A Markdown code block element.
///
/// Pre-formatted code blocks are used for writing about programming or markup source code.
/// Rather than forming normal paragraphs, the lines of a code block are interpreted literally.
///
/// ```swift
/// MarkdownView {
///   Paragraph {
///     "Use a group to collect multiple views into a single instance, "
///     "without affecting the layout of those views."
///   }
///   CodeBlock(language: "swift") {
///     """
///     Group {
///         Text("SwiftUI")
///         Text("Combine")
///         Text("Swift System")
///     }
///     .font(.headline)
///     """
///   }
/// }
/// ```
///
/// ![](CodeBlock)
public struct CodeBlock: MarkdownContentProtocol {
    public var _markdownContent: MarkdownContent {
        .init(blocks: [.codeBlock(fenceInfo: self.language, content: self.content)])
    }

    private let language: String?
    private let content: String

    /// Creates a code block from a string.
    /// - Parameters:
    ///   - language: The text that follows the opening fence, such as `"swift"`. The syntax highlighter
    ///     and the code block style receive it unchanged.
    ///   - content: The code, taken literally. A single trailing newline isn't displayed.
    public init(language: String? = nil, content: String) {
        self.language = language
        self.content = content
    }

    /// Creates a code block from a closure that returns its code.
    ///
    /// The initializer calls the closure immediately.
    /// - Parameters:
    ///   - language: The text that follows the opening fence, such as `"swift"`.
    ///   - content: A closure that returns the code, taken literally.
    public init(language: String? = nil, content: () -> String) {
        self.init(language: language, content: content())
    }
}
