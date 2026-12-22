import SwiftUI

/// An image provider that loads images from resources located in an app or a module.
///
/// The following example shows how to configure the asset image provider to load images
/// from the main bundle.
///
/// ```swift
/// MarkdownView {
///   "![A dog](dog)"
///   "― Photo by André Spieker"
/// }
/// .markdownImageProvider(.asset)
/// ```
public struct AssetImageProvider: ImageProvider {
    private let name: @MainActor @Sendable (URL) -> String
    private let bundle: Bundle?

    /// Creates an asset image provider.
    /// - Parameters:
    ///   - name: A closure that extracts the image resource name from the URL in the Markdown content.
    ///   - bundle: The bundle where the image resources are located. Specify `nil` to search the app’s main bundle.
    public init(
        name: @escaping @Sendable (URL) -> String = \.lastPathComponent,
        bundle: Bundle? = nil
    ) {
        self.name = name
        self.bundle = bundle
    }

    /// Returns a view that shows the asset image for a URL.
    ///
    /// The image keeps its own size unless it is wider than the available space, in which case it is
    /// scaled down. The view is empty when `url` is `nil` or the bundle has no matching image.
    @MainActor public func makeImage(url: URL?) -> some View {
        if let url, let image = self.image(url: url) {
            ResizeToFit {
                Image(platformImage: image)
                    .resizable()
            }
        }
    }

    @MainActor private func image(url: URL) -> PlatformImage? {
        #if canImport(UIKit)
            return UIImage(named: self.name(url), in: self.bundle, with: nil)
        #elseif canImport(AppKit)
            if let bundle, bundle != .main {
                return Self.image(named: self.name(url), in: bundle)
            } else {
                return NSImage(named: self.name(url))
            }
        #endif
    }

    #if canImport(AppKit) && !canImport(UIKit)
        private final class CachedImage {
            let image: NSImage?

            init(_ image: NSImage?) {
                self.image = image
            }
        }

        /// Unlike `NSImage(named:)`, `Bundle.image(forResource:)` bypasses the system image cache
        /// and reads from disk on every call, which happens on each body evaluation.
        @MainActor private static let cache = NSCache<NSString, CachedImage>()

        /// Returns the bundle image for a name, caching both images and missing resources.
        @MainActor static func image(named name: String, in bundle: Bundle) -> NSImage? {
            let key = "\(bundle.bundleURL.path)\u{0}\(name)" as NSString
            if let cached = self.cache.object(forKey: key) {
                return cached.image
            }
            let image = bundle.image(forResource: name)
            self.cache.setObject(CachedImage(image), forKey: key)
            return image
        }
    #endif
}

public extension ImageProvider where Self == AssetImageProvider {
    /// An image provider that loads images from resources located in an app or a module.
    ///
    /// Use the `markdownImageProvider(_:)` modifier to configure this image provider for a view hierarchy.
    static var asset: Self {
        .init()
    }
}

#if canImport(UIKit)
    private typealias PlatformImage = UIImage
#elseif canImport(AppKit)
    private typealias PlatformImage = NSImage
#endif

private extension Image {
    init(platformImage: PlatformImage) {
        #if canImport(UIKit)
            self.init(uiImage: platformImage)
        #elseif canImport(AppKit)
            self.init(nsImage: platformImage)
        #endif
    }
}
