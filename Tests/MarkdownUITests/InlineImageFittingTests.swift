#if os(macOS)
    import AppKit
    import ImageIO
    @testable import MarkdownUI
    import SwiftUI
    import XCTest

    /// Images in running text are drawn whole: red on the left half and blue on the right half.
    @MainActor final class InlineImageFittingTests: XCTestCase {
        private var windows: [NSWindow] = []

        override func tearDown() async throws {
            for window in self.windows {
                window.close()
            }
            self.windows = []
        }

        func testAnImageWiderThanTheColumnIsScaledToFitIt() async throws {
            for markdown in ["Photo: ![a](1000x40)", "![a](1000x40) and more", "> Photo: ![a](1000x40)", "- Photo: ![a](1000x40)"] {
                let window = self.show(markdown, width: 200)
                let image = try await self.drawnImage(in: window, matching: { $0.red > 0 })
                XCTAssertEqual(image.red, image.blue, accuracy: image.red * 0.05, markdown)
                XCTAssertLessThan(image.columns.upperBound, 200, markdown)
                XCTAssertEqual(CGFloat(image.columns.count) / CGFloat(image.rows.count), 25, accuracy: 2, markdown)
            }
        }

        func testImagesSeparatedByASpaceFitTheColumn() async throws {
            let window = self.show("![a](1000x100) ![b](1000x100)", width: 200)
            let image = try await self.drawnImage(in: window, matching: { $0.red > 3000 })
            XCTAssertEqual(image.red, 2 * 100 * 20, accuracy: 200)
            XCTAssertEqual(image.blue, 2 * 100 * 20, accuracy: 200)
        }

        func testAnImageNarrowerThanTheColumnKeepsItsSize() async throws {
            let window = self.show("Icon: ![a](100x20)", width: 200)
            let image = try await self.drawnImage(in: window, matching: { $0.red > 0 })
            XCTAssertEqual(image.columns.count, 100)
            XCTAssertEqual(image.rows.count, 20)
        }

        func testAnImageFollowsTheColumnWidthAndRegainsItsSize() async throws {
            let width = ColumnWidth()
            let window = self.show(ResizableColumn(model: width))
            for (column, image) in [(200, (200, 40)), (100, (100, 20)), (250, (250, 50)), (390, (300, 60))] {
                width.value = CGFloat(column)
                _ = try await self.drawnImage(in: window, matching: { ($0.columns.count, $0.rows.count) == image })
            }
        }

        func testALargePhotoIsDrawn() async throws {
            for (width, height) in [(6000, 4000), (3000, 2000), (2000, 3000)] {
                let photo = try TwoColorImageProvider.dataURL(width: width, height: height)
                for displayScale in [2, 3] {
                    let window = self.show(
                        self.view("Photo: ![a](\(photo))", width: 60, provider: DefaultInlineImageProvider())
                            .environment(\.displayScale, CGFloat(displayScale))
                    )
                    let imageHeight = 60 * height / width
                    let image = try await self.drawnImage(in: window, matching: { $0.columns.count == 60 })
                    // The edges of a height that isn't a whole number of points are blurred.
                    XCTAssertEqual(image.rows.count, imageHeight, accuracy: 2, "\(width) \(displayScale)")
                    XCTAssertEqual(image.red, CGFloat(30 * imageHeight), accuracy: 100, "\(width) \(displayScale)")
                    XCTAssertEqual(image.blue, CGFloat(30 * imageHeight), accuracy: 100, "\(width) \(displayScale)")
                }
            }
        }

        func testAFittedImageIsRedrawnAtItsLayoutSize() async throws {
            let provider = DefaultInlineImageProvider()
            for (width, height) in [(6000, 4000), (3000, 2000)] {
                let url = try XCTUnwrap(URL(string: TwoColorImageProvider.dataURL(width: width, height: height)))
                // An image that the provider had to redraw would report the exact size of the photo.
                let photo = LoadedInlineImage(try await provider.image(with: url, label: "a"))
                XCTAssertNotEqual(photo.size.height, CGFloat(height), "The provider returns the bitmap itself")
                XCTAssertEqual(photo.size.height, CGFloat(height), accuracy: CGFloat(width) / 2048)
                let fitted = photo.fitting(90, label: "a")
                XCTAssertEqual(fitted.naturalSize.width, 90)
                XCTAssertEqual(fitted.naturalSize.height, 60, accuracy: 0.1)
            }
        }

        func testAccessibilityReadsAFittedImageOnce() async throws {
            // SwiftUI creates its accessibility nodes only once assistive access is enabled.
            _ = NSApplication.shared.perform(
                NSSelectorFromString("accessibilitySetValue:forAttribute:"),
                with: NSNumber(value: true),
                with: "AXEnhancedUserInterface"
            )
            let window = self.show("Photo: ![a beach](1000x40)", width: 200)
            _ = try await self.drawnImage(in: window, matching: { $0.blue > 0 })
            let texts = (window.contentView?.accessibilityChildren() ?? []).compactMap { ($0 as? NSObject)?.value(forKey: "accessibilityValue") as? String }
            XCTAssertEqual(texts, ["Photo: a beach"])
        }

        func testATableColumnFitsItsImage() async throws {
            let window = self.show("| A | B |\n|---|---|\n| text | see ![a](1000x100) |", width: 300)
            let image = try await self.drawnImage(in: window, matching: { $0.red > 0 && $0.blue > 0 })
            XCTAssertEqual(image.red, image.blue, accuracy: image.red * 0.05)
            XCTAssertLessThan(image.columns.upperBound, 300)
            XCTAssertGreaterThan(image.columns.count, 150)
        }

        private func show(_ markdown: String, width: CGFloat) -> NSWindow {
            self.show(self.view(markdown, width: width, provider: TwoColorImageProvider()))
        }

        private func show(_ view: some View) -> NSWindow {
            let window = HostedView.show(view, width: 400, height: 150)
            self.windows.append(window)
            return window
        }

        private func view(_ markdown: String, width: CGFloat, provider: some InlineImageProvider) -> some View {
            MarkdownView(markdown)
                .markdownInlineImageProvider(provider, id: 0)
                .frame(width: width, alignment: .topLeading)
        }

        /// Waits until the image is drawn as expected, and returns it.
        private func drawnImage(
            in window: NSWindow, matching condition: (HostedView.DrawnColors) -> Bool
        ) async throws -> HostedView.DrawnColors {
            var last: HostedView.DrawnColors?
            for _ in 0 ..< 60 {
                try await Task.sleep(for: .milliseconds(20))
                last = try HostedView.drawnColors(in: window)
                if let last, condition(last) {
                    // It must also stay that way.
                    try await Task.sleep(for: .milliseconds(60))
                    if let settled = try HostedView.drawnColors(in: window), condition(settled) {
                        return settled
                    }
                }
            }
            return try XCTUnwrap(nil, "The image isn't drawn as expected: \(String(describing: last))")
        }
    }

    private struct ResizableColumn: View {
        let model: ColumnWidth

        var body: some View {
            MarkdownView("Photo: ![a](300x60)")
                .markdownInlineImageProvider(TwoColorImageProvider())
                .frame(width: self.model.value, alignment: .topLeading)
        }
    }

    @MainActor @Observable private final class ColumnWidth {
        var value: CGFloat = 200
    }

    /// Images are named `<width>x<height>`.
    private struct TwoColorImageProvider: InlineImageProvider, Hashable {
        func image(with url: URL, label: String) async throws -> Image {
            let size = url.lastPathComponent.split(separator: "x").compactMap { Int($0) }
            return Image(try Self.image(width: XCTUnwrap(size.first), height: XCTUnwrap(size.last)), scale: 1, label: Text(label))
        }

        static func dataURL(width: Int, height: Int) throws -> String {
            let data = NSMutableData()
            let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
            CGImageDestinationAddImage(destination, try self.image(width: width, height: height), nil)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
            return "data:image/png;base64," + (data as Data).base64EncodedString()
        }

        private static func image(width: Int, height: Int) throws -> CGImage {
            let context = try XCTUnwrap(CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
            context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
            context.fill(CGRect(x: width / 2, y: 0, width: width / 2, height: height))
            return try XCTUnwrap(context.makeImage())
        }
    }
#endif
