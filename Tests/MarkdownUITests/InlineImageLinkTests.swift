#if os(macOS)
    import AppKit
    @testable import MarkdownUI
    import SwiftUI
    import XCTest

    @MainActor final class InlineImageLinkTests: XCTestCase {
        func testLoadedLinkedImageInRunningTextOpensItsLinkAndUnlinkedImageDoesNot() async throws {
            let opened = OpenedURLs()
            // SwiftUI creates its accessibility nodes lazily until assistive access is enabled.
            // The NSAccessibility protocol has no setter for this attribute, so the
            // informal protocol method is sent by selector, as assistive apps send it.
            _ = NSApplication.shared.perform(
                NSSelectorFromString("accessibilitySetValue:forAttribute:"),
                with: NSNumber(value: true),
                with: "AXEnhancedUserInterface"
            )
            let window = HostedView.show(
                MarkdownView("See [![badge](b.png)](https://ci.example/) and ![plain](p.png) status")
                    .markdownInlineImageProvider(SquareImageProvider())
                    .environment(\.openURL, opened.action),
                width: 400, height: 100
            )
            defer { window.close() }
            let hostingView = try XCTUnwrap(window.contentView)

            // Before the images load, the alt text is a text link; wait for the two 20-point images.
            for _ in 0 ..< 100 where try HostedView.drawnColors(in: window)?.red ?? 0 < 2 * 20 * 20 {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertEqual(try XCTUnwrap(HostedView.drawnColors(in: window)).red, 2 * 20 * 20, accuracy: 100)
            try await Task.sleep(for: .milliseconds(100))
            let badge = try XCTUnwrap(pressableElement(labeled: "badge", in: hostingView), "The loaded linked image is pressable")
            let frame = try XCTUnwrap((badge.value(forKey: "accessibilityFrame") as? NSValue)?.rectValue)
            XCTAssertEqual(frame.size, CGSize(width: 20, height: 20), "The link covers the image")
            XCTAssertNil(pressableElement(labeled: "plain", in: hostingView), "Unlinked images are not tappable")

            XCTAssertTrue(press(badge))
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertEqual(opened.urls, [URL(string: "https://ci.example/")])
        }

        func testLinkIsOverItsImageInBothLayoutDirections() async throws {
            for (text, direction) in [
                ("hello there", LayoutDirection.leftToRight), ("hello there", .rightToLeft), ("שלום עולם", .rightToLeft)
            ] {
                let opened = OpenedURLs()
                let window = HostedView.show(
                    MarkdownView("[![badge](b.png)](https://ci.example/) \(text)")
                        .markdownInlineImageProvider(SquareImageProvider())
                        .environment(\.openURL, opened.action)
                        .frame(width: 300, height: 60, alignment: .topLeading)
                        .environment(\.layoutDirection, direction),
                    width: 300, height: 60
                )
                defer { window.close() }

                var drawn: HostedView.DrawnColors?
                for _ in 0 ..< 100 where drawn == nil {
                    try await Task.sleep(for: .milliseconds(20))
                    drawn = try HostedView.drawnColors(in: window)
                }
                let image = try XCTUnwrap(drawn, "The image is drawn").columns
                XCTAssertEqual(image.count, 20, accuracy: 1)
                try await Task.sleep(for: .milliseconds(100))

                var opening: [Int] = []
                for x in stride(from: 5, to: 300, by: 10) {
                    try HostedView.click(at: NSPoint(x: x, y: 48), in: window)
                    try await Task.sleep(for: .milliseconds(10))
                    if !opened.urls.isEmpty {
                        opening.append(x)
                        opened.urls = []
                    }
                }
                XCTAssertEqual(opening, stride(from: 5, to: 300, by: 10).filter(image.contains), "\(text), \(direction)")
            }
        }

        /// Returns a link or button element with the label that can be pressed.
        private func pressableElement(labeled label: String, in object: Any) -> NSObject? {
            guard let element = object as? NSObject else {
                return nil
            }
            let role = element.value(forKey: "accessibilityRole") as? NSAccessibility.Role
            if role == .link || role == .button,
               element.value(forKey: "accessibilityLabel") as? String == label,
               element.responds(to: NSSelectorFromString("accessibilityPerformPress")) {
                return element
            }
            if let view = element as? NSView {
                for child in view.subviews {
                    if let match = pressableElement(labeled: label, in: child) {
                        return match
                    }
                }
            }
            for child in (element.value(forKey: "accessibilityChildren") as? [Any]) ?? [] {
                if let match = pressableElement(labeled: label, in: child) {
                    return match
                }
            }
            return nil
        }

        private func press(_ element: NSObject) -> Bool {
            let selector = NSSelectorFromString("accessibilityPerformPress")
            typealias Press = @convention(c) (AnyObject, Selector) -> Bool
            return unsafeBitCast(element.method(for: selector), to: Press.self)(element, selector)
        }
    }

    private struct SquareImageProvider: InlineImageProvider {
        func image(with url: URL, label: String) async throws -> Image {
            let context = try XCTUnwrap(CGContext(
                data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 20, height: 20))
            return Image(try XCTUnwrap(context.makeImage()), scale: 1, label: Text(label))
        }
    }
#endif
