internal import MarkdownUICore
import SwiftUI

/// An inline image, measured once when it has loaded.
struct LoadedInlineImage {
    let image: Image
    let size: CGSize

    @MainActor init(_ image: Image) {
        self.image = image
        self.size = image.naturalSize
    }

    /// The image, scaled down if it is wider than `width`.
    func fitting(_ width: CGFloat, label: String) -> Image {
        guard self.size.width > width else {
            return self.image
        }
        return self.image.resized(to: CGSize(width: width, height: self.size.height * width / self.size.width), label: label)
    }
}

/// Loads a paragraph's inline images, and shows each one as soon as it is loaded.
///
/// Loads continue while the paragraph changes, so an image added to streamed text is the only one requested.
@MainActor @Observable final class InlineImageLoads {
    private struct Source: Equatable {
        let baseURL: URL?
        let providerID: InlineImageProviderContext.ID
    }

    private struct Load {
        let url: URL
        let provider: any InlineImageProvider
        /// `nil` while the load waits for its turn.
        var task: Task<Void, Never>?
    }

    private(set) var images: [RawImageData: LoadedInlineImage] = [:]
    /// The images that are loading or waiting to load.
    @ObservationIgnored private var loads: [RawImageData: Load] = [:]
    /// Images that failed to load. They are requested again once the policy allows another image, or the
    /// paragraph appears again.
    @ObservationIgnored private var failedImages: Set<RawImageData> = []
    /// Bounds custom providers as well as the default provider's shared network and decode work.
    @ObservationIgnored private var queue = ImageRequestQueue<RawImageData>(sharedSlots: 4)
    @ObservationIgnored private var source: Source?
    /// The policy passed to the latest call to `load`.
    @ObservationIgnored private var policy = ImageLoadingPolicy.allowAll
    /// The rule that redirects follow, including those of loads in progress.
    @ObservationIgnored private let currentRule = CurrentImageURLRule()

    var isLoading: Bool {
        !loads.isEmpty
    }

    deinit {
        for load in loads.values {
            load.task?.cancel()
        }
    }

    /// Applies a new policy to redirects. A policy that allows other images also needs a call to `load`.
    func updateRedirectPolicy(_ policy: ImageLoadingPolicy) {
        currentRule.replace(with: policy.rule)
    }

    /// Loads the images that aren't loaded yet, and drops the ones that `requestedImages` no longer contains.
    ///
    /// Images that the policy blocks are never requested and keep rendering their alt text.
    func load(
        _ requestedImages: Set<RawImageData>, baseURL: URL?, provider: InlineImageProviderContext, policy: ImageLoadingPolicy
    ) {
        let source = Source(baseURL: baseURL, providerID: provider.id)
        if self.source != source {
            self.source = source
            cancel()
            images = [:]
        }
        for image in loads.keys where !requestedImages.contains(image) {
            cancel(image)
        }
        failedImages.formIntersection(requestedImages)
        if images.keys.contains(where: { !requestedImages.contains($0) }) {
            images = images.filter { requestedImages.contains($0.key) }
        }
        let previousPolicy = self.policy
        self.policy = policy
        updateRedirectPolicy(policy)
        var missing: [RawImageData: URL] = [:]
        for image in requestedImages where images[image] == nil && loads[image] == nil {
            if let url = URL(markdownDestination: image.source, relativeTo: baseURL), policy.allows(url) {
                missing[image] = url
            }
        }
        if missing.values.contains(where: { !previousPolicy.allows($0) }) {
            // An image that failed may load under the new policy too.
            failedImages = []
        }
        for (image, url) in missing where !failedImages.contains(image) {
            loads[image] = Load(url: url, provider: provider.provider)
            queue.add(image, url: url.absoluteURL)
        }
        startLoads()
    }

    /// Stops loading. The next call to `load` requests the missing images again.
    func cancel() {
        for image in loads.keys {
            cancel(image)
        }
        failedImages = []
    }

    private func cancel(_ image: RawImageData) {
        loads.removeValue(forKey: image)?.task?.cancel()
        queue.remove(image)
    }

    private func startLoads() {
        while let image = queue.startNext() {
            guard let load = loads[image] else {
                continue
            }
            loads[image]?.task = Task { [weak self, rule = currentRule.rule] in
                // A new policy may have blocked the image before this task started.
                guard !Task.isCancelled else {
                    return
                }
                let loaded = try? await ImageURLRule.$current.withValue(rule) {
                    try await load.provider.image(with: load.url, label: image.alt)
                }
                // A cancelled load may already have been replaced.
                guard !Task.isCancelled else {
                    return
                }
                self?.finish(image, with: loaded)
            }
        }
    }

    private func finish(_ image: RawImageData, with loaded: Image?) {
        loads[image] = nil
        queue.remove(image)
        if let loaded {
            images[image] = LoadedInlineImage(loaded)
        } else {
            failedImages.insert(image)
        }
        startLoads()
    }
}
