import SwiftUI

/// A type that loads images that are displayed within a line of text.
///
/// To configure the current inline image provider for a view hierarchy,
/// use the `markdownInlineImageProvider(_:)` modifier.
///
/// A paragraph, heading or table cell shows its first 1,000 images within text. The images after those aren't loaded
/// and show their alternative text.
public protocol InlineImageProvider: Sendable {
    /// Returns an image for the given URL.
    ///
    /// ``MarkdownView`` calls this method to load images within a line of text. It scales an image down if
    /// it is wider than the space for the line.
    ///
    /// - Parameters:
    ///   - url: The URL of the image to display.
    ///   - label: The accessibility label associated with the image.
    func image(with url: URL, label: String) async throws -> Image
}
