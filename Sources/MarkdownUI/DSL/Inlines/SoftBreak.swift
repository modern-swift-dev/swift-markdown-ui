import Foundation

/// A soft break in a Markdown content block.
///
/// A ``MarkdownView`` will display a soft break as a space.
public struct SoftBreak: InlineContentProtocol {
    /// Creates a soft break inline element.
    public init() {}

    public var _inlineContent: InlineContent {
        .init(inlines: [.softBreak])
    }
}

public extension SoftBreak {
    /// How a Markdown view displays soft breaks, the single newlines inside a block of text.
    ///
    /// Set it with the `markdownSoftBreakMode(_:)` modifier. The default is ``space``. Paragraphs that
    /// contain only images ignore it.
    enum Mode: Sendable {
        /// Treat a soft break as a space
        case space

        /// Treat a soft break as a line break
        case lineBreak
    }
}
