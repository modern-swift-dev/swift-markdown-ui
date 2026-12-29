import SwiftUI

/// An inline image provider that loads images from resources located in an app or a module.
public struct AssetInlineImageProvider: InlineImageProvider {
    /// Closures aren't comparable, so only the default name mapping has a value identity.
    enum ID: Hashable, Sendable {
        case lastPathComponent(Bundle?)
        case instance(UUID)
    }

    static let defaultProvider = AssetInlineImageProvider()
    let id: ID

    private let name: @Sendable (URL) -> String
    private let bundle: Bundle?

    /// Creates an asset inline image provider.
    /// - Parameters:
    ///   - name: A closure that extracts the image resource name from the URL in the Markdown content.
    ///   - bundle: The bundle where the image resources are located. Specify `nil` to search the app’s main bundle.
    public init(
        name: @escaping @Sendable (URL) -> String = \.lastPathComponent,
        bundle: Bundle? = nil
    ) {
        self.name = name
        self.bundle = bundle
        self.id = .instance(UUID())
    }

    /// Creates an asset inline image provider that uses the last path component of each URL as the resource name.
    ///
    /// Providers created with this initializer and the same bundle are interchangeable, so recreating
    /// one during a view update preserves the images that are already loaded.
    /// - Parameter bundle: The bundle where the image resources are located. Specify `nil` to search
    ///                     the app’s main bundle.
    public init(bundle: Bundle? = nil) {
        self.name = \.lastPathComponent
        self.bundle = bundle
        self.id = .lastPathComponent(bundle)
    }

    /// Throws when the bundle has no image with the resource name, so the image's alt text is shown.
    public func image(with url: URL, label: String) async throws -> Image {
        guard let image = await Self.image(named: self.name(url), in: self.bundle, label: label) else {
            throw URLError(.fileDoesNotExist)
        }
        return image
    }

    @MainActor private static func image(named name: String, in bundle: Bundle?, label: String) -> Image? {
        #if canImport(UIKit)
            let resource = UIImage(named: name, in: bundle, with: nil)
        #elseif canImport(AppKit)
            let resource = (bundle ?? .main).image(forResource: name)
        #endif
        guard let resource else {
            return nil
        }
        let image = Image(name, bundle: bundle, label: Text(label))
        // SwiftUI finds images by name only in asset catalogs; others are empty.
        return image.naturalSize == .zero ? resource.image(label: label) : image
    }
}

private extension PlatformImage {
    /// An image for running text. `Image(uiImage:)` and `Image(nsImage:)` have no label.
    @MainActor func image(label: String) -> Image {
        guard let bitmap = self.uprightBitmap else {
            return Image(platformImage: self).resized(to: self.size, label: label)
        }
        return Image(bitmap, scale: CGFloat(bitmap.width) / self.size.width, label: Text(label))
    }

    /// `nil` for a vector image, or one that needs to be rotated.
    private var uprightBitmap: CGImage? {
        #if canImport(UIKit)
            self.imageOrientation == .up ? self.cgImage : nil
        #elseif canImport(AppKit)
            self.representations.compactMap { $0 as? NSBitmapImageRep }.max { $0.pixelsWide < $1.pixelsWide }?.cgImage
        #endif
    }
}

public extension InlineImageProvider where Self == AssetInlineImageProvider {
    /// An inline image provider that loads images from resources located in an app or a module.
    ///
    /// Use the `markdownInlineImageProvider(_:)` modifier to configure this image provider for a view hierarchy.
    static var asset: Self {
        .defaultProvider
    }
}
