import Foundation

/// A line break in a Markdown content block.
///
/// You can use a line break inline to force line breaks in a text. As in HTML, a line break at the end of a text
/// adds no empty line.
public struct LineBreak: InlineContentProtocol {
    /// Creates a line break inline.
    public init() {}

    public var _inlineContent: InlineContent {
        .init(inlines: [.lineBreak])
    }
}
