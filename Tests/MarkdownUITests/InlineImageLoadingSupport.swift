@testable import MarkdownUI
import SwiftUI

@MainActor
extension InlineText {
    /// Loads the images of some inlines the way a paragraph does, and returns the ones that loaded.
    static func loadInlineImages(
        in inlines: [InlineNode],
        baseURL: URL?,
        imageProvider: any InlineImageProvider,
        imageLoadingPolicy: ImageLoadingPolicy = .allowAll
    ) async -> [RawImageData: Image] {
        let loads = InlineImageLoads()
        loads.load(
            inlines.inlineImageDataSet(), baseURL: baseURL,
            provider: InlineImageProviderContext(provider: imageProvider), policy: imageLoadingPolicy
        )
        while loads.isLoading {
            do {
                try await Task.sleep(for: .milliseconds(2))
            } catch {
                loads.cancel()
            }
        }
        return loads.images.mapValues(\.image)
    }
}
