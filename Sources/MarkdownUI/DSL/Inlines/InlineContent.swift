import Foundation

/// A protocol that represents any Markdown inline content.
public protocol InlineContentProtocol: Sendable {
    var _inlineContent: InlineContent { get }
}

/// A Markdown inline content value.
///
/// A Markdown inline content value represents the inline text inside a leaf Markdown block,
/// like a paragraph, heading, or table cell. Some inline elements, like emphasized or strong
/// text, can contain other inlines, allowing a piece of text to have multiple styles
/// simultaneously.
///
/// You don't use this type directly to create Markdown inline content. Instead, you create
/// inline content by composing specific inline instances inside a closure annotated with
/// the `@InlineContentBuilder` attribute. Types like ``Paragraph``,
/// ``Heading`` or ``TextTableColumn`` provide initializers for composing
/// inline content.
///
/// The following example shows how you can create a paragraph by composing inline
/// content.
///
/// ```swift
/// MarkdownView {
///   Paragraph {
///     "You can try "
///     Strong("CommonMark")
///     SoftBreak()
///     InlineLink("here", destination: URL(string: "https://spec.commonmark.org/dingus/")!)
///     "."
///   }
/// }
/// ```
public struct InlineContent: Equatable, InlineContentProtocol, Sendable {
    public var _inlineContent: InlineContent {
        self
    }

    let inlines: [InlineNode]

    init(inlines: [InlineNode] = []) {
        self.inlines = inlines
    }

    /// Creates the content of an inline that can hold others, nested no deeper than parsed Markdown.
    init(limitingNestingOf inline: InlineNode) {
        self.init(inlines: [inline].limitingNesting())
    }

    init(_ components: [InlineContentProtocol]) {
        var inlines: [InlineNode] = []
        for inline in components.flatMap(\._inlineContent.inlines) {
            // Markdown can't express two code spans without anything between them.
            if case let .code(text) = inline, case let .code(previous)? = inlines.last {
                inlines[inlines.count - 1] = .code(previous + text)
            } else {
                inlines.append(inline)
            }
        }
        self.init(inlines: inlines)
    }

    init(_ text: String) {
        self.init(inlines: [.text(text)])
    }
}
