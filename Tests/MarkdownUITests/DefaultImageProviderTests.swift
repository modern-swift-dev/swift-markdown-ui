#if os(macOS)
    import AppKit
    import ImageIO
    @testable import MarkdownUI
    import SwiftUI
    import XCTest

    @MainActor final class DefaultImageProviderTests: XCTestCase {
        func testBlockOccurrencesShareBackingWithInlineLoaderRequests() async throws {
            let probe = try BlockImageProbe()
            let loader = InlineImageLoader(load: { try await probe.load($0) })
            let url = try XCTUnwrap(URL(string: "https://example.com/shared"))
            let host = NSHostingView(rootView: VStack(spacing: 0) {
                DefaultImageView(url: url, loader: loader)
                DefaultImageView(url: URL(string: "shared", relativeTo: url.deletingLastPathComponent()), loader: loader)
            })
            let window = makeWindow(host)
            defer { window.contentView = nil }
            // The default inline provider requests this same absolute URL/resolution key.
            let resolution = DefaultInlineImageProvider().resolution
            let inlineBacking = try await loader.image(for: .init(url: url, resolution: resolution)).image
            try await wait { host.fittingSize == CGSize(width: 80, height: 80) }
            let requests = await probe.requests
            XCTAssertEqual(requests.count, 1)
            let cachedBacking = try await loader.image(for: .init(url: url, resolution: resolution)).image
            XCTAssertTrue(inlineBacking === cachedBacking)
        }

        func testSourceAndResolutionChangesCancelPreviousLoadsAndUpdateIntrinsicSize() async throws {
            let probe = try BlockImageProbe()
            let loader = InlineImageLoader(load: { try await probe.load($0) })
            let slow = try XCTUnwrap(URL(string: "https://example.com/slow"))
            let image = try XCTUnwrap(URL(string: "https://example.com/image"))
            let host = NSHostingView(rootView: DefaultImageView(url: slow, loader: loader))
            let window = makeWindow(host)
            defer { window.contentView = nil }
            try await wait { await probe.requests.count == 1 }
            XCTAssertEqual(host.fittingSize, .zero)

            host.rootView = DefaultImageView(url: image, loader: loader)
            try await wait { await probe.cancellations == 1 }
            try await wait { host.fittingSize == CGSize(width: 80, height: 40) }

            host.rootView = DefaultImageView(url: image, resolution: .maximumPixelDimension(20), loader: loader)
            try await wait { host.fittingSize == CGSize(width: 20, height: 10) }

            // Downsampling keeps the original intrinsic size.
            host.rootView = DefaultImageView(url: image, resolution: .downsampled(maximumPixelDimension: 20), loader: loader)
            try await wait { await probe.requests.count == 4 }
            try await wait { host.fittingSize == CGSize(width: 80, height: 40) }
            let requests = await probe.requests
            let defaultResolution = DefaultImageProvider.Resolution.downsampled(maximumPixelDimension: 2048)
            XCTAssertEqual(requests.map(\.resolution), [
                defaultResolution, defaultResolution, .maximumPixelDimension(20), .downsampled(maximumPixelDimension: 20)
            ])

            host.rootView = DefaultImageView(url: slow, loader: loader)
            try await wait { await probe.requests.count == 5 }
            host.rootView = DefaultImageView(url: nil, loader: loader)
            try await wait { await probe.cancellations == 2 }
            XCTAssertGreaterThan(host.fittingSize.width, 0, "A missing URL renders the failure placeholder")
        }

        func testFailurePlaceholderAndResizeToFitRemainAvailable() async throws {
            let loader = InlineImageLoader(load: { _ in throw URLError(.cannotLoadFromNetwork) })
            let url = try XCTUnwrap(URL(string: "https://example.com/failure"))
            let host = NSHostingView(rootView: DefaultImageView(url: url, loader: loader))
            let window = makeWindow(host)
            defer { window.contentView = nil }
            try await wait { host.fittingSize.width > 0 }
            let missing = NSHostingView(rootView: DefaultImageView(url: nil, loader: loader))
            XCTAssertEqual(host.fittingSize, missing.fittingSize)

            let probe = try BlockImageProbe()
            let imageLoader = InlineImageLoader(load: { try await probe.load($0) })
            let resized = NSHostingView(rootView: DefaultImageView(url: url, loader: imageLoader).frame(width: 40))
            window.contentView = resized
            try await wait { resized.fittingSize == CGSize(width: 40, height: 20) }
        }

        func testReducedDecodesKeepTheirNaturalLayoutSize() async throws {
            let data = try BlockImageProbe.encodedImage()
            let loader = InlineImageLoader(load: { _ in
                let decoded = try InlineImageLoader.decode(data, resolution: .original, maximumBitmapPixelCount: 800)
                XCTAssertEqual(decoded.image.width, 40)
                return .init(image: decoded.image, size: decoded.size, expiration: nil)
            })
            let url = try XCTUnwrap(URL(string: "https://example.com/large"))
            let host = NSHostingView(rootView: DefaultImageView(url: url, loader: loader))
            let window = makeWindow(host)
            defer { window.contentView = nil }
            try await wait { host.fittingSize == CGSize(width: 80, height: 40) }
        }

        func testAThinImageKeepsItsHeightWhenDownsampled() async throws {
            let data = try BlockImageProbe.encodedImage(width: 5000, height: 1)
            let url = try XCTUnwrap(URL(string: "data:image/png;base64,\(data.base64EncodedString())"))
            let host = NSHostingView(rootView: DefaultImageView(url: url, loader: InlineImageLoader()))
            let window = makeWindow(host)
            defer { window.contentView = nil }
            try await wait { host.fittingSize == CGSize(width: 5000, height: 1) }
        }

        func testReappearingKeepsLoadedImageWithoutReloading() async throws {
            let probe = try BlockImageProbe(expiration: nil)
            let loader = InlineImageLoader(load: { try await probe.load($0) })
            let url = try XCTUnwrap(URL(string: "https://example.com/image"))
            let host = NSHostingView(rootView: DefaultImageView(url: url, loader: loader))
            let window = makeWindow(host)
            defer { window.contentView = nil }
            try await wait { host.fittingSize == CGSize(width: 80, height: 40) }

            // Detaching and reattaching the hosting view keeps its state but restarts its tasks.
            window.contentView = NSView()
            try await Task.sleep(for: .milliseconds(50))
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(host.fittingSize, CGSize(width: 80, height: 40))
            let requests = await probe.requests
            XCTAssertEqual(requests.count, 1)
        }

        func testFileAndDataURLsRenderAndMissingFileShowsFailurePlaceholder() async throws {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let png = try BlockImageProbe.encodedImage()
            try png.write(to: directory.appendingPathComponent("logo.png"))
            let loader = InlineImageLoader()
            let urls = [
                URL(string: "logo.png", relativeTo: directory),
                URL(string: "data:image/png;base64,\(png.base64EncodedString())")
            ]
            for url in urls {
                let host = NSHostingView(rootView: DefaultImageView(url: try XCTUnwrap(url), loader: loader))
                let window = makeWindow(host)
                defer { window.contentView = nil }
                try await wait { host.fittingSize == CGSize(width: 80, height: 40) }
            }

            let missing = NSHostingView(rootView: DefaultImageView(
                url: URL(string: "missing.png", relativeTo: directory), loader: loader
            ))
            let window = makeWindow(missing)
            defer { window.contentView = nil }
            try await wait { missing.fittingSize.width > 0 }
            XCTAssertEqual(missing.fittingSize, NSHostingView(rootView: DefaultImageView(url: nil, loader: loader)).fittingSize)
        }

        private func makeWindow(_ view: NSView) -> NSWindow {
            let window = TestWindow(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.contentView = view
            view.layoutSubtreeIfNeeded()
            return window
        }

        private func wait(_ condition: () async -> Bool) async throws {
            for _ in 0 ..< 200 {
                if await condition() {
                    return
                }
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTFail("Timed out waiting for image view")
        }
    }

    private actor BlockImageProbe {
        private(set) var requests: [InlineImageLoader.Key] = []
        private(set) var cancellations = 0
        private let data: Data
        private let expiration: TimeInterval?

        init(expiration: TimeInterval? = 60) throws {
            self.expiration = expiration
            self.data = try Self.encodedImage()
        }

        static func encodedImage(width: Int = 80, height: Int = 40) throws -> Data {
            let context = try XCTUnwrap(CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            let image = try XCTUnwrap(context.makeImage())
            let data = NSMutableData()
            let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
            return data as Data
        }

        func load(_ key: InlineImageLoader.Key) async throws -> InlineImageLoader.Resource {
            self.requests.append(key)
            if key.url.lastPathComponent == "slow" {
                do {
                    try await Task.sleep(for: .seconds(30))
                } catch {
                    self.cancellations += 1
                    throw error
                }
            }
            let decoded = try InlineImageLoader.decode(self.data, resolution: key.resolution)
            return .init(
                image: decoded.image,
                size: decoded.size,
                expiration: self.expiration.map { Date().addingTimeInterval($0) }
            )
        }
    }
#endif
