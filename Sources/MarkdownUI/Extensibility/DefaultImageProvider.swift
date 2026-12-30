internal import MarkdownUICore
import SwiftUI

/// The default image provider, which shares network loads and decoded images with
/// the default inline image provider.
public struct DefaultImageProvider: ImageProvider {
    /// The decoded image size setting, shared with ``DefaultInlineImageProvider``.
    public typealias Resolution = DefaultInlineImageProvider.Resolution

    private let resolution: Resolution

    /// Creates a provider.
    ///
    /// By default, images decode with at most 2048 pixels along their longest side and keep their
    /// original intrinsic size. Pass `.original` to decode at full size, up to 32 megapixels for most images.
    public init(resolution: Resolution = .downsampled(maximumPixelDimension: 2048)) {
        resolution.validate()
        self.resolution = resolution
    }

    /// Returns a view that loads the image at a URL and shows it, scaled down if it is wider than the
    /// available space.
    ///
    /// The view is empty while the image loads. It shows a warning symbol when `url` is `nil` or the load
    /// fails, including for a response over 50 MB. Images whose bitmap would take more than 128 MB, which is
    /// 32 megapixels (32 × 1,024 × 1,024 pixels) for most images, are read at a reduced size, or fail to load
    /// if their format doesn't allow that. ``DefaultInlineImageProvider/image(with:label:)`` has the details.
    /// Redirects follow the view hierarchy's image loading policy.
    public func makeImage(url: URL?) -> some View {
        DefaultImageView(url: url, resolution: self.resolution)
    }
}

struct DefaultImageView: View {
    private enum Phase {
        case loaded(InlineImageLoader.Key, InlineImageLoader.Decoded)
        case failed(InlineImageLoader.Key)
    }

    private let key: InlineImageLoader.Key?
    private let loader: InlineImageLoader
    @Environment(\.imageLoadingPolicy) private var imageLoadingPolicy
    @State private var phase: Phase?
    /// Lets redirects of a load in progress follow a new policy.
    @State private var currentRule = CurrentImageURLRule()

    init(
        url: URL?,
        resolution: DefaultImageProvider.Resolution = .downsampled(maximumPixelDimension: 2048),
        loader: InlineImageLoader = .shared
    ) {
        self.key = url.map { .init(url: $0.absoluteURL, resolution: resolution) }
        self.loader = loader
    }

    var body: some View {
        self.currentRule.replace(with: self.imageLoadingPolicy.rule)
        return self.content.task(id: self.key) {
            guard !Task.isCancelled else {
                return
            }
            guard let key = self.key else {
                self.phase = nil
                return
            }
            // The task also restarts when a lazy container shows this view again;
            // keep the image the state already holds instead of reloading it.
            if case let .loaded(loadedKey, _) = self.phase, loadedKey == key {
                return
            }
            // Release any backing image from the previous resource while loading.
            self.phase = nil
            do {
                let image = try await self.loader.image(for: key, rule: self.currentRule.rule)
                try Task.checkCancellation()
                self.phase = .loaded(key, image)
            } catch {
                guard !Task.isCancelled else {
                    return
                }
                self.phase = .failed(key)
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch self.phase {
            case let .loaded(key, image) where key == self.key:
                ResizeToFit {
                    // ImageView supplies the occurrence's accessibility label and link.
                    Image(image.image, scale: image.scale, label: Text("")).resizable()
                        .frame(idealWidth: image.size.width, idealHeight: image.size.height)
                }
            case let .failed(key) where key == self.key:
                self.failurePlaceholder
            default:
                if self.key == nil {
                    self.failurePlaceholder
                } else {
                    Color.clear.frame(width: 0, height: 0)
                }
        }
    }

    private var failurePlaceholder: some View {
        Image(systemName: "exclamationmark.triangle")
            .imageScale(.large)
            .foregroundStyle(.secondary)
            .padding()
    }
}

public extension ImageProvider where Self == DefaultImageProvider {
    /// The default image provider, which loads images from the network.
    ///
    /// Use the `markdownImageProvider(_:)` modifier to configure this image provider for a view hierarchy.
    static var `default`: Self {
        .init()
    }
}
