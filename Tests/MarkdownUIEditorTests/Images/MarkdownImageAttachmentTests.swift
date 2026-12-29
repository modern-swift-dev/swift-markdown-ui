import Foundation
@testable import MarkdownUIEditor
import XCTest

#if os(macOS)
    import AppKit
    import UniformTypeIdentifiers
#elseif canImport(UIKit)
    import UIKit
#endif

@MainActor final class MarkdownImageAttachmentTests: XCTestCase {
    func testRelativeSourceResolvesAgainstBaseURLAndPreservesMetadata() {
        let metadata = MarkdownImageMetadata(
            source: "images/photo.png",
            title: "Photo",
            altText: "A descriptive alt"
        )
        let attachment = MarkdownImageAttachment(
            metadata: metadata,
            baseURL: URL(string: "https://example.com/docs/")
        )

        XCTAssertEqual(attachment.metadata, metadata)
        XCTAssertEqual(attachment.resolvedURL?.absoluteString, "https://example.com/docs/images/photo.png")
    }

    func testPercentEscapesInASourceAreNotEncodedAgain() {
        for (source, expected) in [
            ("foo%20bä.png", "https://example.com/foo%20b%C3%A4.png"),
            ("a b%20c.png", "https://example.com/a%20b%20c.png"),
            ("100%/é%zz%2F.png", "https://example.com/100%25/%C3%A9%25zz%2F.png"),
            ("https://bücher.example/ä%20.png", "https://xn--bcher-kva.example/%C3%A4%20.png"),
            ("http://[::1]:8080/[%20].png", "http://[::1]:8080/%5B%20%5D.png"),
            ("a.png?q=é%26#é%20#b", "https://example.com/a.png?q=%C3%A9%26#%C3%A9%20%23b")
        ] {
            let attachment = MarkdownImageAttachment(
                metadata: MarkdownImageMetadata(source: source, altText: ""), baseURL: URL(string: "https://example.com/")
            )
            XCTAssertEqual(attachment.resolvedURL?.absoluteString, expected)
        }
    }

    func testMetadataChangeCallbackIncludesAltSourceAndTitle() {
        var received: MarkdownImageMetadata?
        let attachment = MarkdownImageAttachment(
            metadata: MarkdownImageMetadata(source: "old.png", altText: "old"),
            onChange: { received = $0 }
        )
        let replacement = MarkdownImageMetadata(source: "new.png", title: "New", altText: "new alt")

        attachment.updateMetadata(replacement)

        XCTAssertEqual(attachment.metadata, replacement)
        XCTAssertEqual(received, replacement)
    }

    func testFormattedAltContentSurvivesEditingNeighboringText() throws {
        for source in ["![*cat*](cat.png) tail", "![a `b` and **c**](cat.png) tail", "![a \\* b](cat.png) tail"] {
            let document = MarkdownDocument(markdown: source)
            let projection = MarkdownProjectionBuilder().build(document: document)
            let content = NSMutableAttributedString(attributedString: projection.attributedString.attributedSubstring(
                from: NSRange(location: 0, length: projection.attributedString.length - 1)
            ))
            let attachment = try XCTUnwrap(content.attribute(.attachment, at: 0, effectiveRange: nil) as? MarkdownImageAttachment)
            XCTAssertEqual(attachment.metadata.altText, MarkdownImageMetadata.altText(for: attachment.altContent))
            content.append(NSAttributedString(string: "!"))
            let decoded = MarkdownDocument(blocks: [.paragraph(MarkdownAttributedInlineDecoder.decode(content))])
            XCTAssertEqual(decoded, MarkdownDocument(markdown: source + "!"))
            XCTAssertEqual(MarkdownDocument(markdown: decoded.markdown), decoded)
        }
    }

    func testImageMetadataChangesPreserveAltFormattingUntilAltTextChanges() throws {
        let document = MarkdownDocument(markdown: "![*cat*](cat.png)")
        let session = MarkdownEditingSession(document: document)
        let projection = session.projection
        let attachment = try XCTUnwrap(projection.attributedString.attribute(.attachment, at: 0, effectiveRange: nil) as? MarkdownImageAttachment)
        XCTAssertEqual(attachment.metadata.altText, "cat")

        attachment.updateMetadata(.init(source: "new.png", title: "New", altText: "cat"))
        XCTAssertEqual(attachment.altContent, [.emphasis([.text("cat")])])
        XCTAssertEqual(session.document, MarkdownDocument(markdown: "![*cat*](new.png \"New\")"))

        attachment.updateMetadata(.init(source: "new.png", title: "New", altText: "*literal*"))
        XCTAssertEqual(attachment.altContent, [.text("*literal*")])
        XCTAssertEqual(session.document, MarkdownDocument(markdown: "![\\*literal\\*](new.png \"New\")"))
    }

    #if os(macOS)
        func testAppKitViewProviderConstructsAccessibleImageView() throws {
            let attachment = MarkdownImageAttachment(
                metadata: MarkdownImageMetadata(source: "image.png", altText: "Diagram alt")
            )
            let contentStorage = NSTextContentStorage()
            let provider = try XCTUnwrap(
                attachment.viewProvider(
                    for: nil,
                    location: contentStorage.documentRange.location,
                    textContainer: nil
                )
            )

            XCTAssertTrue(provider is MarkdownImageAttachmentViewProvider)
            let view = try XCTUnwrap(provider.view)
            XCTAssertEqual(view.accessibilityLabel(), "Diagram alt")
            XCTAssertTrue(provider.tracksTextAttachmentViewBounds)
        }

        func testLongAltTextWrapsToTwoLines() throws {
            let altText = "This is a long alternative text that certainly does not fit within a single line of the placeholder box"
            let editor = showEditor("![\(altText)](x.png)")
            let label = try XCTUnwrap(subviews(of: NSTextField.self, in: editor).first)
            XCTAssertEqual(label.stringValue, altText)
            XCTAssertEqual(label.maximumNumberOfLines, 2)
            XCTAssertGreaterThan(label.frame.height, 20, "Two lines")
            XCTAssertLessThan(label.frame.height, 40, "Two lines")
            XCTAssertLessThanOrEqual(label.frame.width, 240)
            XCTAssertFalse(label.isSelectable, "Clicks reach the editor")
        }

        func testAnimatedImagePlaysAtItsOwnSpeedInEveryView() throws {
            try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, "Reduce Motion stops animations")
            let image = try MarkdownEditorImageLoader.decode(animatedGIF(frameCount: 40, delay: 0.1), maximumPixelSize: 480).image
            let editor = showEditor("![a](a.gif)\n\n![b](b.gif)", provider: FixedImageProvider(image: image))
            let imageViews = subviews(of: NSImageView.self, in: editor)
            XCTAssertEqual(imageViews.count, 2)
            func currentFrames() throws -> [Int] {
                try imageViews.map { view in
                    let representation = try XCTUnwrap(view.image?.representations.first as? NSBitmapImageRep)
                    return try XCTUnwrap(representation.value(forProperty: .currentFrame) as? Int)
                }
            }
            let start = try currentFrames()
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 1))
            for (start, end) in zip(start, try currentFrames()) {
                XCTAssertGreaterThan(end - start, 1, "The image plays")
                XCTAssertLessThan(end - start, 15, "Views showing the same image don't speed each other up")
            }
        }

        func testSelectedImageLooksSelected() throws {
            let editor = showEditor("before\n\n![Alt](x.png)\n\nafter", provider: redImageProvider())
            let view = try XCTUnwrap(subviews(of: NSImageView.self, in: editor).first?.superview)
            func pixels(selecting range: NSRange) throws -> Data {
                editor.setSelectedRange(range)
                return try self.pixels(of: editor, in: view.convert(view.bounds, to: editor))
            }
            let unselected = try pixels(selecting: NSRange(location: 0, length: 6))
            XCTAssertNotEqual(try pixels(selecting: NSRange(location: 0, length: 8)), unselected)
            XCTAssertEqual(try pixels(selecting: NSRange(location: 9, length: 3)), unselected)
            XCTAssertNotEqual(try pixels(selecting: NSRange(location: 7, length: 1)), unselected)
            XCTAssertEqual(try pixels(selecting: NSRange(location: 7, length: 0)), unselected, "A caret selects nothing")
        }

        func testImageLooksSelectedWhileTheSelectionIsDragged() throws {
            for markdown in ["before\n\n![Alt](x.png)\n\nafter", "| a |\n| - |\n| ![Alt](x.png) |"] {
                let editor = showEditor(markdown, provider: redImageProvider())
                let view = try XCTUnwrap(subviews(of: NSImageView.self, in: editor).first?.superview)
                let textView = try XCTUnwrap(sequence(first: view, next: \.superview).compactMap { $0 as? NSTextView }.first)
                let imageRect = view.convert(view.bounds, to: editor)
                let all = NSRange(location: 0, length: textView.textStorage?.length ?? 0)
                textView.setSelectedRange(NSRange(location: 0, length: 0))
                let unselected = try pixels(of: editor, in: imageRect)
                textView.setSelectedRanges([NSValue(range: all)], affinity: .downstream, stillSelecting: true)
                XCTAssertNotEqual(try pixels(of: editor, in: imageRect), unselected, markdown)
                textView.setSelectedRanges([NSValue(range: NSRange(location: 0, length: 0))], affinity: .downstream, stillSelecting: true)
                XCTAssertEqual(try pixels(of: editor, in: imageRect), unselected, markdown)
            }
        }

        func testSelectedImageInATableCellLooksSelectedAndLeavesTheTextAroundItAlone() throws {
            let editor = showEditor("| a |\n| - |\n| ![Alt](x.png) |\n| b |", provider: redImageProvider())
            let view = try XCTUnwrap(subviews(of: NSImageView.self, in: editor).first?.superview)
            let cell = try XCTUnwrap(sequence(first: view, next: \.superview).compactMap { $0 as? NSTextView }.first)
            XCTAssertFalse(cell === editor)
            let imageRect = view.convert(view.bounds, to: editor)
            let nextRow = NSRect(x: imageRect.minX, y: imageRect.maxY + 12, width: imageRect.width, height: 8)
            let unselected = try pixels(of: editor, in: imageRect), row = try pixels(of: editor, in: nextRow)
            cell.setSelectedRange(NSRange(location: 0, length: 1))
            XCTAssertNotEqual(try pixels(of: editor, in: imageRect), unselected)
            XCTAssertEqual(try pixels(of: editor, in: nextRow), row)
        }

        func testImageIsOneAccessibilityElement() throws {
            for provider in [FixedImageProvider(image: NSImage(size: NSSize(width: 4, height: 4))), nil] {
                let editor = showEditor("![Alt words](x.png)", provider: provider)
                let view = try XCTUnwrap(subviews(of: NSImageView.self, in: editor).first?.superview)
                XCTAssertTrue(view.isAccessibilityElement())
                XCTAssertEqual(view.accessibilityRole(), .image)
                XCTAssertEqual(view.accessibilityLabel(), "Alt words")
                XCTAssertEqual(view.accessibilityChildren()?.count ?? 0, 0)
            }
        }

        private func redImageProvider() -> FixedImageProvider {
            FixedImageProvider(image: NSImage(size: NSSize(width: 240, height: 160), flipped: false) { rect in
                NSColor.red.setFill()
                rect.fill()
                return true
            })
        }

        private func pixels(of editor: MarkdownTextView, in rect: NSRect) throws -> Data {
            settle(editor)
            let bitmap = try XCTUnwrap(editor.bitmapImageRepForCachingDisplay(in: rect))
            editor.cacheDisplay(in: rect, to: bitmap)
            return try XCTUnwrap(bitmap.tiffRepresentation)
        }

        private func showEditor(_ markdown: String, provider: any MarkdownEditorImageProvider? = nil) -> MarkdownTextView {
            let editor = MarkdownTextView(usingTextLayoutManager: true)
            editor.imageProvider = provider
            editor.document = MarkdownDocument(markdown: markdown)
            editor.frame = NSRect(x: 0, y: 0, width: 600, height: 600)
            let window = TestWindow(contentRect: editor.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = editor
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(editor)
            addTeardownBlock { @MainActor in window.orderOut(nil) }
            settle(editor)
            return editor
        }

        private func settle(_ editor: MarkdownTextView) {
            for _ in 0 ..< 5 {
                if let manager = editor.textLayoutManager {
                    manager.ensureLayout(for: manager.documentRange)
                }
                editor.layoutSubtreeIfNeeded()
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
            }
        }

        private func subviews<View: NSView>(of type: View.Type, in rootView: NSView) -> [View] {
            ((rootView as? View).map { [$0] } ?? []) + rootView.subviews.flatMap { subviews(of: type, in: $0) }
        }

        private func animatedGIF(frameCount: Int, delay: Double) throws -> Data {
            let data = NSMutableData()
            let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, frameCount, nil))
            CGImageDestinationSetProperties(destination, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
            ] as CFDictionary)
            let context = try XCTUnwrap(CGContext(
                data: nil, width: 30, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            for frame in 0 ..< frameCount {
                context.setFillColor(red: CGFloat(frame) / CGFloat(frameCount), green: 0, blue: 1, alpha: 1)
                context.fill(CGRect(x: 0, y: 0, width: 30, height: 20))
                CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), [
                    kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]
                ] as CFDictionary)
            }
            XCTAssertTrue(CGImageDestinationFinalize(destination))
            return data as Data
        }
    #elseif canImport(UIKit)
        func testUIKitViewProviderConstructsAccessibleImageView() throws {
            let attachment = MarkdownImageAttachment(
                metadata: MarkdownImageMetadata(source: "image.png", altText: "Diagram alt")
            )
            let contentStorage = NSTextContentStorage()
            let provider = try XCTUnwrap(
                attachment.viewProvider(
                    for: nil,
                    location: contentStorage.documentRange.location,
                    textContainer: nil
                )
            )

            XCTAssertTrue(provider is MarkdownImageAttachmentViewProvider)
            let view = try XCTUnwrap(provider.view)
            XCTAssertEqual(view.accessibilityLabel, "Diagram alt")
            XCTAssertTrue(provider.tracksTextAttachmentViewBounds)
        }
    #endif
}

#if os(macOS)
    @MainActor private final class FixedImageProvider: MarkdownEditorImageProvider {
        private let image: NSImage

        init(image: NSImage) {
            self.image = image
        }

        func image(for url: URL) async throws -> NSImage {
            image
        }
    }
#endif
