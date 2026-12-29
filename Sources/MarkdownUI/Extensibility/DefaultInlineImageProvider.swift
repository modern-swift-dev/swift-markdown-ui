import Foundation
import ImageIO
import SwiftUI

/// The default inline image provider, which loads and caches images from the network.
public struct DefaultInlineImageProvider: InlineImageProvider {
    /// Controls the decoded image size.
    public enum Resolution: Hashable, Sendable {
        /// Decodes every pixel of the source image, up to 32 megapixels (32 × 1,024 × 1,024 pixels).
        /// Larger images are scaled down to that size.
        case original
        /// Limits the longest decoded dimension in pixels. This also changes intrinsic image size.
        case maximumPixelDimension(Int)
        /// Limits the longest decoded dimension in pixels while keeping the intrinsic image size
        /// of the original resolution, so larger images render with fewer pixels per point.
        case downsampled(maximumPixelDimension: Int)

        func validate() {
            switch self {
                case .original:
                    break
                case let .maximumPixelDimension(dimension),
                     let .downsampled(dimension):
                    precondition(dimension > 0, "The maximum pixel dimension must be positive.")
            }
        }
    }

    let resolution: Resolution

    /// Creates a provider.
    ///
    /// By default, images decode with at most 2048 pixels along their longest side and keep their
    /// original intrinsic size. Pass `.original` to decode at full size, up to 32 megapixels.
    public init(resolution: Resolution = .downsampled(maximumPixelDimension: 2048)) {
        resolution.validate()
        self.resolution = resolution
    }

    /// Loads and decodes the image at a URL, or returns a cached copy.
    ///
    /// An image of more than 32 megapixels (32 × 1,024 × 1,024 pixels) is scaled down to that size,
    /// whatever the resolution setting.
    /// - Parameters:
    ///   - url: The absolute URL of the image.
    ///   - label: The accessibility label of the returned image.
    /// - Returns: The decoded image.
    /// - Throws: `CancellationError` if the task is cancelled. Otherwise a `URLError`, for example when
    ///   the request fails, the HTTP status isn't 2xx, the response exceeds 50 MB, the data isn't an
    ///   image, or the image loading policy blocks a redirect.
    public func image(with url: URL, label: String) async throws -> Image {
        let decoded = try await InlineImageLoader.shared.image(for: .init(
            url: url.absoluteURL, resolution: resolution
        ))
        try Task.checkCancellation()
        // Labels belong to occurrences, not cached backing images.
        let image = Image(decoded.image, scale: decoded.scale, label: Text(label))
        // SwiftUI draws a resized image at its natural size first, which is too large for a photo.
        return decoded.isDistorted ? image.resized(to: decoded.size, label: label) : image
    }
}

public extension InlineImageProvider where Self == DefaultInlineImageProvider {
    /// The default inline image provider, which loads images from the network.
    ///
    /// Use the `markdownInlineImageProvider(_:)` modifier to configure
    /// this image provider for a view hierarchy.
    static var `default`: Self {
        .init()
    }
}
