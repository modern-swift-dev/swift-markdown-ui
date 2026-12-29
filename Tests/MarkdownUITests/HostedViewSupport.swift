#if os(macOS)
    import AppKit
    import SwiftUI
    import XCTest

    /// Shows views in windows, so tests can click links, scroll, and read what is drawn.
    @MainActor enum HostedView {
        /// Shows a view in the top leading corner of a new window. The caller closes the window.
        static func show(_ view: some View, width: CGFloat, height: CGFloat) -> NSWindow {
            let host = NSHostingView(rootView: view.frame(width: width, height: height, alignment: .topLeading))
            let window = TestWindow(
                contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.isReleasedWhenClosed = false
            window.contentView = host
            // Scroll views apply programmatic scrolling only while their window is on screen.
            window.orderFront(nil)
            host.layoutSubtreeIfNeeded()
            return window
        }

        /// Clicks at a point measured from the bottom left corner of a window.
        static func click(at point: NSPoint, in window: NSWindow) throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                window.sendEvent(try XCTUnwrap(NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1
                )))
            }
        }

        /// The pure red and blue parts of what a view draws.
        struct DrawnColors {
            /// Areas in square points.
            let red: CGFloat
            let blue: CGFloat
            /// The points that both colors cover.
            let columns: ClosedRange<Int>
            let rows: ClosedRange<Int>
        }

        /// Returns `nil` if the view in a window draws no pure red or blue.
        static func drawnColors(in window: NSWindow) throws -> DrawnColors? {
            let view = try XCTUnwrap(window.contentView)
            view.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let image = try XCTUnwrap(bitmap.cgImage)
            let bytes = try RenderedImage.bytes(of: image)
            let scale = image.width / Int(view.bounds.width)
            var red = 0, blue = 0
            var minX = Int.max, maxX = -1, minY = Int.max, maxY = -1
            for y in 0 ..< image.height {
                for x in 0 ..< image.width {
                    let offset = (y * image.width + x) * 4
                    let isRed = bytes[offset] > 200 && bytes[offset + 1] < 80 && bytes[offset + 2] < 80
                    let isBlue = bytes[offset] < 80 && bytes[offset + 1] < 80 && bytes[offset + 2] > 200
                    guard isRed || isBlue else {
                        continue
                    }
                    red += isRed ? 1 : 0
                    blue += isBlue ? 1 : 0
                    minX = min(minX, x)
                    maxX = max(maxX, x)
                    minY = min(minY, y)
                    maxY = max(maxY, y)
                }
            }
            guard maxX >= 0 else {
                return nil
            }
            return DrawnColors(
                red: CGFloat(red) / CGFloat(scale * scale), blue: CGFloat(blue) / CGFloat(scale * scale),
                columns: minX / scale ... maxX / scale, rows: minY / scale ... maxY / scale
            )
        }
    }

    /// Records the links that a view opens.
    @MainActor final class OpenedURLs {
        var urls: [URL] = []

        var action: OpenURLAction {
            OpenURLAction { url in
                self.urls.append(url)
                return .handled
            }
        }
    }
#endif
