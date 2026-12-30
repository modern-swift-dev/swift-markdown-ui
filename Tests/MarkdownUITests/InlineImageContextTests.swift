#if os(macOS)
    import AppKit
    @testable import MarkdownUI
    import MarkdownUICore
    import os
    import SwiftUI
    import XCTest

    final class InlineImageContextTests: XCTestCase {
        func testBuiltInProviderIdentityIsStable() {
            XCTAssertEqual(
                InlineImageProviderContext(provider: .default).id,
                InlineImageProviderContext(provider: .default).id
            )
            XCTAssertEqual(
                InlineImageProviderContext(provider: .asset).id,
                InlineImageProviderContext(provider: .asset).id
            )
            let asset = AssetInlineImageProvider(name: { $0.path })
            XCTAssertEqual(
                InlineImageProviderContext(provider: asset).id,
                InlineImageProviderContext(provider: asset).id
            )
        }

        func testHashableAndDefaultAssetProvidersAreIdentifiedByValue() {
            func id(_ provider: any InlineImageProvider) -> InlineImageProviderContext.ID {
                InlineImageProviderContext(provider: provider).id
            }
            let recording = RecordingInlineImageProvider()
            XCTAssertEqual(
                id(HashableInlineImageProvider(tag: 1, recording: recording)),
                id(HashableInlineImageProvider(tag: 1, recording: recording))
            )
            XCTAssertNotEqual(
                id(HashableInlineImageProvider(tag: 1, recording: recording)),
                id(HashableInlineImageProvider(tag: 2, recording: recording))
            )
            XCTAssertNotEqual(
                id(HashableInlineImageProvider(tag: 1, recording: recording)),
                id(OtherHashableInlineImageProvider(tag: 1))
            )

            XCTAssertEqual(id(AssetInlineImageProvider()), id(AssetInlineImageProvider()))
            XCTAssertEqual(id(AssetInlineImageProvider(bundle: .main)), id(AssetInlineImageProvider(bundle: .main)))
            XCTAssertEqual(id(AssetInlineImageProvider()), id(.asset))
            let testBundle = Bundle(for: Self.self)
            XCTAssertNotEqual(id(AssetInlineImageProvider(bundle: .main)), id(AssetInlineImageProvider(bundle: testBundle)))
            // Closures can't be compared, so each custom name mapping keeps its own identity.
            XCTAssertNotEqual(
                id(AssetInlineImageProvider(name: \.lastPathComponent, bundle: .main)),
                id(AssetInlineImageProvider(name: \.lastPathComponent, bundle: .main))
            )
        }

        @MainActor func testRecreatedHashableProviderDoesNotReloadAfterParentUpdate() async throws {
            let model = ImageContextModel()
            let recording = RecordingInlineImageProvider()
            let hostingView = NSHostingView(
                rootView: ImageContextView(model: model).padding(0)
                    .markdownInlineImageProvider(HashableInlineImageProvider(tag: 1, recording: recording))
            )
            let window = self.host(hostingView)
            defer { window.contentView = nil }

            try await self.waitForRequest("https://example.com/first/logo.png", from: recording)
            hostingView.rootView = ImageContextView(model: model).padding(10)
                .markdownInlineImageProvider(HashableInlineImageProvider(tag: 1, recording: recording))
            hostingView.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            let requests = await recording.requests
            XCTAssertEqual(requests, ["https://example.com/first/logo.png"])
        }

        @MainActor func testReusingProviderDoesNotReloadAfterParentUpdate() async throws {
            let model = ImageContextModel()
            let provider = RecordingInlineImageProvider()
            let hostingView = NSHostingView(
                rootView: ImageContextView(model: model).padding(0).markdownInlineImageProvider(provider)
            )
            let window = self.host(hostingView)
            defer { window.contentView = nil }

            try await self.waitForRequest("https://example.com/first/logo.png", from: provider)
            hostingView.rootView = ImageContextView(model: model).padding(10).markdownInlineImageProvider(provider)
            hostingView.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            let requests = await provider.requests
            XCTAssertEqual(requests, ["https://example.com/first/logo.png"])
        }

        @MainActor func testTextOnlyEditDoesNotReloadImagesAndAltEditDoes() async throws {
            let model = ImageContextModel()
            let provider = RecordingInlineImageProvider()
            let hostingView = NSHostingView(
                rootView: ImageContextView(model: model).markdownInlineImageProvider(provider)
            )
            let window = self.host(hostingView)
            defer { window.contentView = nil }
            try await self.waitForRequest("https://example.com/first/logo.png", from: provider)
            model.markdown = "edited neighboring text ![alt](logo.png)"
            hostingView.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            let requests = await provider.requests
            XCTAssertEqual(requests.count, 1)
            model.markdown = "edited neighboring text ![new label](logo.png)"
            hostingView.layoutSubtreeIfNeeded()
            for _ in 0 ..< 100 {
                if await provider.labels.contains("new label") {
                    break
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            let labels = await provider.labels
            XCTAssertEqual(labels, ["alt", "new label"])
        }

        @MainActor func testAddingImagesLoadsOnlyMissingImages() async throws {
            let model = ImageContextModel()
            let provider = RecordingInlineImageProvider()
            let hostingView = NSHostingView(
                rootView: ImageContextView(model: model).markdownInlineImageProvider(provider)
            )
            let window = self.host(hostingView)
            defer { window.contentView = nil }
            try await self.waitForRequest("https://example.com/first/logo.png", from: provider)
            // Allow the result to reach the view before changing the requested image set.
            try await Task.sleep(for: .milliseconds(100))

            model.markdown = "before ![alt](logo.png) ![second](second.png) after"
            hostingView.layoutSubtreeIfNeeded()
            try await self.waitForRequest("https://example.com/first/second.png", from: provider)
            try await Task.sleep(for: .milliseconds(100))
            model.markdown += " ![third](third.png)"
            hostingView.layoutSubtreeIfNeeded()
            try await self.waitForRequest("https://example.com/first/third.png", from: provider)
            try await Task.sleep(for: .milliseconds(100))

            let requests = await provider.requests
            XCTAssertEqual(requests, [
                "https://example.com/first/logo.png",
                "https://example.com/first/second.png",
                "https://example.com/first/third.png"
            ])
        }

        @MainActor func testLoadedImagesAppearWhileOthersLoad() async throws {
            let model = ImageContextModel()
            model.markdown = "x ![a](loaded.png) y"
            let expected = NSHostingView(rootView: ImageContextView(model: model).markdownInlineImageProvider(StallingInlineImageProvider()))
            let expectedWindow = self.host(expected)
            defer { expectedWindow.contentView = nil }
            let stalledModel = ImageContextModel()
            // One server stalls every request that a paragraph may have running with it.
            stalledModel.markdown = "x ![a](loaded.png) y" + (0 ..< 5).map { " ![](https://stalled.invalid/\($0))" }.joined()
            let provider = StallingInlineImageProvider()
            let hostingView = NSHostingView(rootView: ImageContextView(model: stalledModel).markdownInlineImageProvider(provider))
            let window = self.host(hostingView)
            defer { window.contentView = nil }

            for _ in 0 ..< 100 where hostingView.fittingSize.height < 60 || expected.fittingSize.height < 60 {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertGreaterThanOrEqual(expected.fittingSize.height, 60)
            XCTAssertEqual(hostingView.fittingSize.height, expected.fittingSize.height, accuracy: 1, "The loaded image is shown")
        }

        @MainActor func testAddingImagesWhileOthersLoadRequestsOnlyTheNewImages() async throws {
            let model = ImageContextModel()
            model.markdown = "t ![a](a.png) ![failed](failed.png) ![s](https://stalled.invalid/s.png)"
            let provider = StallingInlineImageProvider()
            let hostingView = NSHostingView(rootView: ImageContextView(model: model).markdownInlineImageProvider(provider))
            let window = self.host(hostingView)
            defer { window.contentView = nil }
            var expected = ["a.png", "failed.png", "s.png"]
            for index in 0 ..< 6 {
                for _ in 0 ..< 100 where await provider.requests.count < expected.count {
                    try await Task.sleep(for: .milliseconds(10))
                }
                // Give a repeated request the time to start.
                try await Task.sleep(for: .milliseconds(50))
                let requests = await provider.requests
                XCTAssertEqual(requests.sorted(), expected.sorted())
                model.markdown += " ![\(index)](\(index).png)"
                expected.append("\(index).png")
                hostingView.layoutSubtreeIfNeeded()
            }
        }

        @MainActor func testImageThatFailedLoadsOnceAPolicyChangeAllowsAnotherImage() async throws {
            let model = ImageContextModel()
            model.markdown = "t ![a](https://img.invalid/redirect.png) ![b](https://cdn.invalid/b.png)"
            let provider = RedirectingInlineImageProvider()
            func view(_ policy: ImageLoadingPolicy) -> some View {
                ImageContextView(model: model).markdownInlineImageProvider(provider).markdownImageLoadingPolicy(policy)
            }
            let hostingView = NSHostingView(rootView: view(.allowing(schemes: ["https"], hosts: ["img.invalid"])))
            let window = self.host(hostingView)
            defer { window.contentView = nil }
            for _ in 0 ..< 100 where await provider.failed.isEmpty {
                try await Task.sleep(for: .milliseconds(10))
            }
            let failed = await provider.failed
            XCTAssertEqual(failed, ["redirect.png"])
            // Let the failure reach the view.
            try await Task.sleep(for: .milliseconds(50))

            hostingView.rootView = view(.allowAll)
            hostingView.layoutSubtreeIfNeeded()
            for _ in 0 ..< 100 where await provider.loaded.count < 2 {
                try await Task.sleep(for: .milliseconds(10))
            }
            let loaded = await provider.loaded
            XCTAssertEqual(loaded, ["b.png", "redirect.png"], "Every allowed image loads")
        }

        @MainActor func testRemovedImagesAndRemovedViewsStopLoading() async throws {
            let model = ImageContextModel()
            model.markdown = "t ![a](https://stalled.invalid/a.png) ![b](https://stalled.invalid/b.png)"
            let provider = StallingInlineImageProvider()
            let hostingView = NSHostingView(
                rootView: AnyView(ImageContextView(model: model).markdownInlineImageProvider(provider))
            )
            let window = self.host(hostingView)
            defer { window.contentView = nil }
            func waitForCancelled(_ expected: [String]) async throws {
                for _ in 0 ..< 100 where await provider.cancelled != expected {
                    try await Task.sleep(for: .milliseconds(10))
                }
                let cancelled = await provider.cancelled
                XCTAssertEqual(cancelled, expected)
            }
            for _ in 0 ..< 100 where await provider.requests.count < 2 {
                try await Task.sleep(for: .milliseconds(10))
            }
            model.markdown = "t ![b](https://stalled.invalid/b.png)"
            hostingView.layoutSubtreeIfNeeded()
            try await waitForCancelled(["a.png"])
            hostingView.rootView = AnyView(Text("gone"))
            hostingView.layoutSubtreeIfNeeded()
            try await waitForCancelled(["a.png", "b.png"])
        }

        @MainActor func testRemovedImagesAreReleasedAndLoadedAgainWhenReinserted() async throws {
            let model = ImageContextModel()
            let provider = RecordingInlineImageProvider()
            let hostingView = NSHostingView(
                rootView: ImageContextView(model: model).markdownInlineImageProvider(provider)
            )
            let window = self.host(hostingView)
            defer { window.contentView = nil }
            try await self.waitForRequest("https://example.com/first/logo.png", from: provider)
            try await Task.sleep(for: .milliseconds(100))
            model.markdown = "before ![alt](logo.png) ![second](second.png) after"
            hostingView.layoutSubtreeIfNeeded()
            try await self.waitForRequest("https://example.com/first/second.png", from: provider)
            try await Task.sleep(for: .milliseconds(100))

            model.markdown = "before ![second](second.png) after"
            hostingView.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            model.markdown = "before ![alt](logo.png) ![second](second.png) after"
            hostingView.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            let afterReinsert = await provider.labels
            XCTAssertEqual(afterReinsert, ["alt", "second", "alt"])

            model.markdown = "before no images after"
            hostingView.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            model.markdown = "before ![second](second.png) after"
            hostingView.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            let afterEmpty = await provider.labels
            XCTAssertEqual(afterEmpty, ["alt", "second", "alt", "second"])
        }

        @MainActor func testExplicitValueProviderIdentityPreservesImagesAndInvalidatesConfiguration() async throws {
            let model = ImageContextModel()
            let recording = RecordingInlineImageProvider()
            let hostingView = NSHostingView(
                rootView: ImageContextView(model: model)
                    .markdownInlineImageProvider(ValueInlineImageProvider(recording: recording), id: 1)
            )
            let window = self.host(hostingView)
            defer { window.contentView = nil }
            try await self.waitForRequest("https://example.com/first/logo.png", from: recording)
            hostingView.rootView = ImageContextView(model: model)
                .markdownInlineImageProvider(ValueInlineImageProvider(recording: recording), id: 1)
            hostingView.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            let initialRequests = await recording.requests
            XCTAssertEqual(initialRequests.count, 1)
            hostingView.rootView = ImageContextView(model: model)
                .markdownInlineImageProvider(ValueInlineImageProvider(recording: recording), id: 2)
            hostingView.layoutSubtreeIfNeeded()
            for _ in 0 ..< 100 {
                if await recording.requests.count == 2 {
                    break
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            let requests = await recording.requests
            XCTAssertEqual(requests.count, 2)
        }

        @MainActor func testChangingImageBaseURLReloadsUnchangedMarkdown() async throws {
            let model = ImageContextModel()
            let provider = RecordingInlineImageProvider()
            let hostingView = NSHostingView(
                rootView: ImageContextView(model: model).markdownInlineImageProvider(provider)
            )
            let window = self.host(hostingView)
            defer { window.contentView = nil }

            try await self.waitForRequest("https://example.com/first/logo.png", from: provider)
            model.baseURL = URL(string: "https://example.com/second/")
            hostingView.layoutSubtreeIfNeeded()
            try await self.waitForRequest("https://example.com/second/logo.png", from: provider)
        }

        @MainActor func testReplacingInlineImageProviderReloadsUnchangedMarkdown() async throws {
            let model = ImageContextModel()
            let first = RecordingInlineImageProvider()
            let second = RecordingInlineImageProvider()
            let hostingView = NSHostingView(
                rootView: ImageContextView(model: model).markdownInlineImageProvider(first)
            )
            let window = self.host(hostingView)
            defer { window.contentView = nil }

            try await self.waitForRequest("https://example.com/first/logo.png", from: first)
            hostingView.rootView = ImageContextView(model: model).markdownInlineImageProvider(second)
            hostingView.layoutSubtreeIfNeeded()
            try await self.waitForRequest("https://example.com/first/logo.png", from: second)
        }

        @MainActor func testImageBlockedRightAfterItsLoadStartsIsNotRequested() async throws {
            let provider = RecordingInlineImageProvider()
            let context = InlineImageProviderContext(provider: provider)
            let image = RawImageData(source: "https://img.invalid/a.png", alt: "a")
            let loads = InlineImageLoads()
            loads.load([image], baseURL: nil, provider: context, policy: .allowAll)
            loads.load([], baseURL: nil, provider: context, policy: .allowing(schemes: []))
            try await Task.sleep(for: .milliseconds(50))
            let requests = await provider.requests
            XCTAssertEqual(requests, [])
        }

        @MainActor func testRedirectsOfLoadsInProgressFollowTheNewPolicy() async throws {
            let loose = ImageLoadingPolicy.allowAll
            let strict = ImageLoadingPolicy.allowing(schemes: ["https"], hosts: ["img.invalid"])
            for (before, after, isAllowed) in [(loose, strict, false), (strict, loose, true)] {
                for isBlock in [false, true] {
                    let server = HeldRedirectServer()
                    let loader = InlineImageLoader(fetch: { try await server.respond(to: $0) })
                    let provider = LoaderInlineImageProvider(loader: loader)
                    let url = try XCTUnwrap(URL(string: "https://img.invalid/start.png"))
                    func view(_ policy: ImageLoadingPolicy) -> some View {
                        Group {
                            if isBlock {
                                DefaultImageView(url: url, loader: loader)
                            } else {
                                MarkdownView("t ![a](https://img.invalid/start.png)")
                                    .markdownInlineImageProvider(provider)
                            }
                        }
                        .markdownImageLoadingPolicy(policy)
                    }
                    let hostingView = NSHostingView(rootView: view(before))
                    let window = self.host(hostingView)
                    defer { window.contentView = nil }
                    for _ in 0 ..< 200 where server.requestCount == 0 {
                        try await Task.sleep(for: .milliseconds(5))
                    }
                    XCTAssertEqual(server.requestCount, 1)

                    hostingView.rootView = view(after)
                    hostingView.layoutSubtreeIfNeeded()
                    server.release()
                    for _ in 0 ..< 200 where server.decisions.isEmpty {
                        try await Task.sleep(for: .milliseconds(5))
                    }
                    XCTAssertEqual(server.decisions, [isAllowed], isBlock ? "Block image" : "Inline image")
                    XCTAssertEqual(server.requestCount, 1, "The load in progress continues: \(isBlock ? "block" : "inline") image")
                }
            }
        }

        @MainActor private func host(_ hostingView: NSView) -> NSWindow {
            let window = TestWindow(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 100),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.contentView = hostingView
            hostingView.layoutSubtreeIfNeeded()
            return window
        }

        @MainActor private func waitForRequest(
            _ url: String, from provider: RecordingInlineImageProvider,
            file: StaticString = #filePath, line: UInt = #line
        ) async throws {
            for _ in 0 ..< 100 {
                if await provider.requests.contains(url) {
                    return
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            let requests = await provider.requests
            XCTFail("Expected request for \(url); received \(requests)", file: file, line: line)
        }
    }

    @MainActor private final class ImageContextModel: ObservableObject {
        @Published var markdown = "before ![alt](logo.png) after"
        @Published var baseURL = URL(string: "https://example.com/first/")
    }

    private struct ImageContextView: View {
        @ObservedObject var model: ImageContextModel

        var body: some View {
            MarkdownView(self.model.markdown, imageBaseURL: self.model.baseURL)
        }
    }

    private actor RecordingInlineImageProvider: InlineImageProvider {
        private(set) var requests: [String] = []
        private(set) var labels: [String] = []

        func image(with url: URL, label: String) async throws -> Image {
            self.requests.append(url.absoluteURL.absoluteString)
            self.labels.append(label)
            return Image(systemName: "photo")
        }
    }

    /// Redirects `redirect.png` to `cdn.invalid`.
    private actor RedirectingInlineImageProvider: InlineImageProvider {
        private(set) var loaded: Set<String> = []
        private(set) var failed: Set<String> = []

        func image(with url: URL, label: String) async throws -> Image {
            if url.lastPathComponent == "redirect.png", let end = URL(string: "https://cdn.invalid/end.png"),
               !ImageURLRule.current.allows(end) {
                self.failed.insert(url.lastPathComponent)
                throw URLError(.badServerResponse)
            }
            self.loaded.insert(url.lastPathComponent)
            return Image(systemName: "photo")
        }
    }

    private final class LoaderInlineImageProvider: InlineImageProvider {
        let loader: InlineImageLoader

        init(loader: InlineImageLoader) {
            self.loader = loader
        }

        func image(with url: URL, label: String) async throws -> Image {
            let image = try await self.loader.image(for: .init(url: url, resolution: .original))
            return Image(image.image, scale: image.scale, label: Text(label))
        }
    }

    /// Holds requests, then redirects them to `cdn.invalid`, the way `ImageHTTP.fetch` does.
    private final class HeldRedirectServer: Sendable {
        private struct State {
            var requestCount = 0
            var decisions: [Bool] = []
            var isHolding = true
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        var requestCount: Int {
            self.state.withLock { $0.requestCount }
        }

        /// Whether each redirect was allowed.
        var decisions: [Bool] {
            self.state.withLock { $0.decisions }
        }

        func release() {
            self.state.withLock { $0.isHolding = false }
        }

        func respond(to request: URLRequest) async throws -> (Data, URLResponse) {
            self.state.withLock { $0.requestCount += 1 }
            while self.state.withLock({ $0.isHolding }) {
                try await Task.sleep(for: .milliseconds(5))
            }
            let url = try XCTUnwrap(request.url)
            let isAllowed = ImageURLRule.current.allows(try XCTUnwrap(URL(string: "https://cdn.invalid/end.png")))
            self.state.withLock { $0.decisions.append(isAllowed) }
            let image = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jYioAAAAASUVORK5CYII="))
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: isAllowed ? 200 : 302, httpVersion: nil, headerFields: nil))
            return (isAllowed ? image : Data(), response)
        }
    }

    /// Never answers for `stalled.invalid`, fails for `failed.png`, and returns a 20×60 image otherwise.
    private actor StallingInlineImageProvider: InlineImageProvider {
        private(set) var requests: [String] = []
        private(set) var cancelled: [String] = []

        func image(with url: URL, label: String) async throws -> Image {
            self.requests.append(url.lastPathComponent)
            if url.host() == "stalled.invalid" {
                do {
                    try await Task.sleep(for: .seconds(600))
                } catch {
                    self.cancelled.append(url.lastPathComponent)
                    throw error
                }
            }
            guard url.lastPathComponent != "failed.png", let context = CGContext(
                data: nil, width: 20, height: 60, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ), let image = context.makeImage() else {
                throw URLError(.cannotDecodeContentData)
            }
            return Image(image, scale: 1, label: Text(label))
        }
    }

    private struct HashableInlineImageProvider: InlineImageProvider, Hashable {
        let tag: Int
        let recording: RecordingInlineImageProvider

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.tag == rhs.tag && lhs.recording === rhs.recording
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(self.tag)
        }

        func image(with url: URL, label: String) async throws -> Image {
            try await recording.image(with: url, label: label)
        }
    }

    private struct OtherHashableInlineImageProvider: InlineImageProvider, Hashable {
        let tag: Int

        func image(with url: URL, label: String) async throws -> Image {
            Image(systemName: "photo")
        }
    }

    private struct ValueInlineImageProvider: InlineImageProvider {
        let recording: RecordingInlineImageProvider
        func image(with url: URL, label: String) async throws -> Image {
            try await recording.image(with: url, label: label)
        }
    }
#endif
