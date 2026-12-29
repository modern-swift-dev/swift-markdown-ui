import ImageIO
@testable import MarkdownUI
import SwiftUI
import XCTest

final class AssetInlineImageProviderTests: XCTestCase {
    func testMissingAssetThrowsSoItsAltTextIsShown() async throws {
        let provider = AssetInlineImageProvider(bundle: .module)
        let missing = try XCTUnwrap(URL(string: "https://example.com/missing-image"))
        do {
            _ = try await provider.image(with: missing, label: "missing")
            XCTFail("Expected a missing asset to throw")
        } catch {}

        let images = await InlineText.loadInlineImages(
            in: [
                .image(source: "https://example.com/237-125x75", children: [.text("existing")]),
                .image(source: "https://example.com/missing-image", children: [.text("missing")])
            ],
            baseURL: nil,
            imageProvider: provider
        )
        XCTAssertEqual(images.keys.map(\.alt), ["existing"], "Only loaded images replace their alt text")
    }

    func testCustomNameMappingThrowsForMissingAsset() async throws {
        let provider = AssetInlineImageProvider(name: { $0.host() ?? "" }, bundle: .module)
        _ = try await provider.image(with: XCTUnwrap(URL(string: "asset://237-125x75/x")), label: "existing")
        do {
            _ = try await provider.image(with: XCTUnwrap(URL(string: "asset://missing-image/x")), label: "missing")
            XCTFail("Expected a missing asset to throw")
        } catch {}
    }

    @MainActor func testImageFileOutsideAnAssetCatalogIsShown() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).bundle")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try PropertyListSerialization
            .data(fromPropertyList: ["CFBundleIdentifier": UUID().uuidString, "CFBundlePackageType": "BNDL"], format: .xml, options: 0)
            .write(to: directory.appendingPathComponent("Info.plist"))
        for (name, width, height) in [("dog", 60, 30), ("photo", 6000, 4000)] {
            let context = try XCTUnwrap(CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            let file = directory.appendingPathComponent("\(name).png") as CFURL
            let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(file, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
        }

        let provider = AssetInlineImageProvider(bundle: try XCTUnwrap(Bundle(url: directory)))
        for name in ["dog", "dog.png"] {
            let image = try await provider.image(with: XCTUnwrap(URL(string: name)), label: "a dog")
            let rendered = try RenderedImage.render(Text(image))
            let red = try RenderedImage.column(30, in: rendered).filter { $0.red > 200 && $0.green < 80 && $0.blue < 80 }
            XCTAssertEqual(red.count, 30, name)
        }

        // A large file is drawn too where it is scaled to a column.
        let photo = LoadedInlineImage(try await provider.image(with: XCTUnwrap(URL(string: "photo")), label: "a photo"))
        XCTAssertEqual(photo.size, CGSize(width: 6000, height: 4000))
        let renderer = ImageRenderer(content: Text(photo.fitting(90, label: "a photo")))
        renderer.scale = 3
        let red = try RenderedImage.column(135, in: XCTUnwrap(renderer.cgImage)).filter { $0.red > 200 && $0.green < 80 && $0.blue < 80 }
        XCTAssertEqual(red.count, 180, accuracy: 1)
    }
}

#if os(macOS)
    import AppKit

    @MainActor final class AssetImageProviderTests: XCTestCase {
        func testBundleImagesAreCachedByBundleAndName() throws {
            let image = try XCTUnwrap(AssetImageProvider.image(named: "237-125x75", in: .module))
            XCTAssertTrue(AssetImageProvider.image(named: "237-125x75", in: .module) === image)
            XCTAssertEqual(image.size, Bundle.module.image(forResource: "237-125x75")?.size)
            let other = try XCTUnwrap(AssetImageProvider.image(named: "237-100x150", in: .module))
            XCTAssertFalse(other === image)
            XCTAssertNil(AssetImageProvider.image(named: "missing-image", in: .module))
            XCTAssertNil(AssetImageProvider.image(named: "missing-image", in: .module))
        }

        func testMissingAssetRendersNothing() {
            let provider = AssetImageProvider(bundle: .module)
            let existing = NSHostingView(rootView: provider.makeImage(url: URL(string: "https://example.com/237-125x75")))
            XCTAssertEqual(existing.fittingSize, CGSize(width: 125, height: 75))
            let missing = NSHostingView(rootView: provider.makeImage(url: URL(string: "https://example.com/missing-image")))
            XCTAssertEqual(missing.fittingSize, .zero)
        }
    }
#endif
