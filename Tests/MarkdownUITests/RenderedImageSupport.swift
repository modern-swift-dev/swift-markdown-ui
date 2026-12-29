import CoreGraphics
import SwiftUI
import XCTest
#if os(macOS)
    import AppKit
#elseif os(iOS)
    import UIKit
#endif

/// Renders SwiftUI views to bitmaps so tests can assert on size and pixels on every platform.
@MainActor enum RenderedImage {
    struct Pixel: Equatable {
        let red: UInt8
        let green: UInt8
        let blue: UInt8
        let alpha: UInt8

        static let clear = Pixel(red: 0, green: 0, blue: 0, alpha: 0)
        static let pureRed = Pixel(red: 255, green: 0, blue: 0, alpha: 255)
        static let pureGreen = Pixel(red: 0, green: 255, blue: 0, alpha: 255)
        static let pureBlue = Pixel(red: 0, green: 0, blue: 255, alpha: 255)
    }

    /// Renders a view at scale 1 using the given proposed size (`nil` lets the view pick its ideal size).
    static func render(
        _ view: some View, width: CGFloat? = nil, height: CGFloat? = nil
    ) throws -> CGImage {
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .light))
        renderer.scale = 1
        renderer.proposedSize = .init(width: width, height: height)
        return try XCTUnwrap(renderer.cgImage)
    }

    static func size(of image: CGImage) -> CGSize {
        CGSize(width: image.width, height: image.height)
    }

    /// The RGBA bytes of an image, top row first.
    static func bytes(of image: CGImage) throws -> [UInt8] {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try XCTUnwrap(context.data)
        return Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: image.width * image.height * 4))
    }

    /// The pixel at a point measured from the top-left corner of the image.
    static func pixel(in image: CGImage, x: Int, y: Int) throws -> Pixel {
        let bytes = try self.bytes(of: image)
        let offset = (y * image.width + x) * 4
        return Pixel(red: bytes[offset], green: bytes[offset + 1], blue: bytes[offset + 2], alpha: bytes[offset + 3])
    }

    /// The pixels of one column, top to bottom.
    static func column(_ x: Int, in image: CGImage) throws -> [Pixel] {
        let bytes = try self.bytes(of: image)
        return (0 ..< image.height).map { y in
            let offset = (y * image.width + x) * 4
            return Pixel(red: bytes[offset], green: bytes[offset + 1], blue: bytes[offset + 2], alpha: bytes[offset + 3])
        }
    }

    /// Whether two views render to identical bitmaps.
    static func rendersIdentically(
        _ lhs: some View, _ rhs: some View, width: CGFloat? = nil
    ) throws -> Bool {
        let left = try render(lhs, width: width)
        let right = try render(rhs, width: width)
        guard self.size(of: left) == self.size(of: right) else {
            return false
        }
        return try self.bytes(of: left) == self.bytes(of: right)
    }
}

extension Color {
    /// Fully saturated colors that survive rendering unchanged, unlike the adaptive system colors.
    static let pureRed = Color(red: 1, green: 0, blue: 0)
    static let pureGreen = Color(red: 0, green: 1, blue: 0)
    static let pureBlue = Color(red: 0, green: 0, blue: 1)
}

extension RenderedImage {
    /// Whether a view renders without any content.
    static func rendersNothing(_ view: some View) -> Bool {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        guard let image = renderer.cgImage else {
            return true
        }
        return image.width == 0 || image.height == 0
    }
}

/// The pixels of an image, for tests that look for what was drawn where.
struct Bitmap {
    let width: Int
    let height: Int
    private let bytes: [UInt8]

    @MainActor init(_ image: CGImage) throws {
        self.width = image.width
        self.height = image.height
        self.bytes = try RenderedImage.bytes(of: image)
    }

    func rgb(_ x: Int, _ y: Int) -> [UInt8] {
        let offset = (y * self.width + x) * 4
        return Array(self.bytes[offset ..< offset + 3])
    }

    /// The columns of `x` with a dark pixel in the rows `y`.
    func ink(_ x: Range<Int>, _ y: Range<Int>) -> [Int] {
        x.filter { column in y.contains { self.rgb(column, $0)[0] < 128 } }
    }

    /// The number of dark pixels.
    var inkCount: Int {
        (0 ..< self.width * self.height).count { self.bytes[$0 * 4] < 128 && self.bytes[$0 * 4 + 3] > 128 }
    }
}

#if os(macOS) || os(iOS)
    /// A view in a window of its own, for what `ImageRenderer` can't show, such as layout that settles after an update.
    @MainActor final class HostedWindow {
        private let size: CGSize
        #if os(macOS)
            let root: NSHostingView<AnyView>
            private let window: NSWindow
        #else
            private let controller: UIHostingController<AnyView>
            private let window: UIWindow
            var root: UIView {
                self.controller.view
            }
        #endif

        /// Hosts a view on a white background and lets it settle.
        init(_ view: some View, width: CGFloat, height: CGFloat) async throws {
            self.size = CGSize(width: width, height: height)
            let content = AnyView(
                view
                    .frame(width: width, height: height, alignment: .topLeading)
                    .background(Color.white)
                    .environment(\.colorScheme, .light)
            )
            #if os(macOS)
                self.root = NSHostingView(rootView: content)
                self.window = TestWindow(
                    contentRect: CGRect(origin: .zero, size: self.size), styleMask: [.borderless], backing: .buffered, defer: false
                )
                self.window.isReleasedWhenClosed = false
                self.window.contentView = self.root
            #else
                self.controller = UIHostingController(rootView: AnyView(content.ignoresSafeArea()))
                self.window = UIWindow(frame: CGRect(origin: .zero, size: self.size))
                self.window.rootViewController = self.controller
                self.window.isHidden = false
            #endif
            for _ in 0 ..< 5 {
                #if os(macOS)
                    self.root.layoutSubtreeIfNeeded()
                #else
                    self.root.layoutIfNeeded()
                #endif
                try await Task.sleep(for: .milliseconds(30))
            }
        }

        func close() {
            #if os(macOS)
                self.window.orderOut(nil)
                self.window.contentView = nil
            #else
                self.window.isHidden = true
                self.window.rootViewController = nil
            #endif
        }

        /// Draws the view at scale 1.
        func bitmap() throws -> Bitmap {
            #if os(macOS)
                let representation = try XCTUnwrap(NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: Int(self.size.width), pixelsHigh: Int(self.size.height), bitsPerSample: 8,
                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
                ))
                representation.size = self.size
                self.root.cacheDisplay(in: self.root.bounds, to: representation)
                return try Bitmap(XCTUnwrap(representation.cgImage))
            #else
                let format = UIGraphicsImageRendererFormat()
                format.scale = 1
                let image = UIGraphicsImageRenderer(size: self.size, format: format).image { context in
                    // Drawing the view hierarchy needs a host app, which the test bundle doesn't have.
                    self.window.layer.render(in: context.cgContext)
                }
                return try Bitmap(XCTUnwrap(image.cgImage))
            #endif
        }
    }

    /// What an assistive technology reads for one element of a view.
    struct AccessibleElement: Equatable, CustomStringConvertible {
        enum Kind {
            case text
            case header
            case link
            case button
            case image
            case other
        }

        let kind: Kind
        /// The element's label, or its text if it has no label.
        let label: String
        /// The value that is read in addition to the label.
        let value: String?

        var description: String {
            "\(self.kind) \"\(self.label)\"" + (self.value.map { " = \"\($0)\"" } ?? "")
        }
    }

    extension HostedWindow {
        /// The elements in reading order, without containers.
        ///
        /// SwiftUI only creates them once an assistive technology is active, so this pretends that one is.
        /// It doesn't turn VoiceOver on.
        func accessibleElements() async throws -> [AccessibleElement] {
            let isActive = try AssistiveTechnology.setActive(true)
            defer { _ = try? AssistiveTechnology.setActive(isActive) }
            #if os(macOS)
                self.window.orderBack(nil)
            #endif
            var elements: [AccessibleElement] = []
            for _ in 0 ..< 50 where elements.isEmpty {
                try await Task.sleep(for: .milliseconds(20))
                elements = self.elements(in: self.root)
            }
            return elements
        }

        #if os(macOS)
            private func elements(in node: NSObject) -> [AccessibleElement] {
                func attribute<Value>(_ name: String) -> Value? {
                    node.responds(to: NSSelectorFromString(name)) ? node.value(forKey: name) as? Value : nil
                }
                let label: String? = attribute("accessibilityLabel")
                let value: String? = attribute("accessibilityValue")
                let role: NSAccessibility.Role? = attribute("accessibilityRole")
                let kind: AccessibleElement.Kind = switch role {
                    case .staticText: .text
                    case .link: .link
                    case .button: .button
                    case .image: .image
                    case NSAccessibility.Role(rawValue: "AXHeading"): .header
                    default: .other
                }
                let children: [NSObject] = attribute("accessibilityChildren") ?? []
                let element = (label ?? value).map {
                    AccessibleElement(kind: kind, label: $0, value: label == nil ? nil : value)
                }
                return (element.map { [$0] } ?? []) + children.flatMap(self.elements(in:))
            }
        #else
            private func elements(in node: NSObject) -> [AccessibleElement] {
                guard node.isAccessibilityElement else {
                    return (node.accessibilityElements ?? []).compactMap { $0 as? NSObject }.flatMap(self.elements(in:))
                }
                let traits = node.accessibilityTraits
                let kind: AccessibleElement.Kind = if traits.contains(.button) {
                    .button
                } else if traits.contains(.link) {
                    .link
                } else if traits.contains(.header) {
                    .header
                } else if traits.contains(.image) {
                    .image
                } else if traits.contains(.staticText) {
                    .text
                } else {
                    .other
                }
                return [AccessibleElement(kind: kind, label: node.accessibilityLabel ?? "", value: node.accessibilityValue)]
            }
        #endif
    }

    @MainActor private enum AssistiveTechnology {
        #if os(macOS)
            private static var isActive = false

            /// Returns the previous state.
            static func setActive(_ active: Bool) throws -> Bool {
                defer { self.isActive = active }
                _ = NSApplication.shared.perform(
                    NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: NSNumber(value: active),
                    with: "AXEnhancedUserInterface"
                )
                return self.isActive
            }
        #else
            /// Returns the previous state.
            static func setActive(_ active: Bool) throws -> Bool {
                let library = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW)
                let getter = try XCTUnwrap(dlsym(library, "_AXSApplicationAccessibilityEnabled"))
                let setter = try XCTUnwrap(dlsym(library, "_AXSApplicationAccessibilitySetEnabled"))
                let previous = unsafeBitCast(getter, to: (@convention(c) () -> Int32).self)()
                unsafeBitCast(setter, to: (@convention(c) (Int32) -> Void).self)(active ? 1 : 0)
                return previous != 0
            }
        #endif
    }

    extension RenderedImage {
        /// Hosts a view in a window, lets it settle, and draws it at scale 1.
        static func hosted(_ view: some View, width: CGFloat, height: CGFloat) async throws -> Bitmap {
            let host = try await HostedWindow(view, width: width, height: height)
            defer { host.close() }
            return try host.bitmap()
        }

        /// The height that a view takes at the given width once its layout has settled.
        static func settledHeight(of view: some View, width: CGFloat) async throws -> CGFloat {
            let recorder = HeightRecorder()
            let measured = view.fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { recorder.height = $0 }
            let host = try await HostedWindow(measured, width: width, height: 800)
            defer { host.close() }
            return recorder.height
        }
    }

    @MainActor private final class HeightRecorder {
        var height: CGFloat = 0
    }
#endif
