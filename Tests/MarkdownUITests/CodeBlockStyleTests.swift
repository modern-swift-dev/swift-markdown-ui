@testable import MarkdownUI
import SwiftUI
import XCTest

#if os(macOS)
    import AppKit
    import os

    @MainActor final class CodeBlockStyleTests: XCTestCase {
        func testCodeBlockCollectsTextStyleOnce() {
            let style = CountingStyle()
            let highlighter = HighlightedCode()
            let host = NSHostingView(
                rootView: CodeBlockView(fenceInfo: "swift", content: "let x = 1\n")
                    .markdownTheme(Theme())
                    .markdownCodeSyntaxHighlighter(highlighter)
                    .markdownTextStyle { style }
            )
            let window = TestWindow(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.contentView = host
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()

            XCTAssertEqual(style.calls.withLock { $0 }, 1)
        }

        func testFontAndForegroundMatchSeparateReadersWithCustomHighlighting() throws {
            for foreground: Color? in [.orange, nil] {
                let highlighter = HighlightedCode()
                let actual = CodeBlockView(fenceInfo: "swift", content: "let x = 1\n")
                    .markdownTheme(Theme())
                    .markdownCodeSyntaxHighlighter(highlighter)
                    .markdownTextStyle {
                        FontSize(23)
                        FontFamilyVariant(.monospaced)
                        ForegroundColor(foreground)
                    }
                let expected = highlighter.highlightCode("let x = 1", language: "swift")
                    .textStyleFont()
                    .textStyleForegroundColor()
                    .markdownTextStyle {
                        FontSize(23)
                        FontFamilyVariant(.monospaced)
                        ForegroundColor(foreground)
                    }

                let actualImage = try render(actual)
                let expectedImage = try render(expected)
                XCTAssertEqual(actualImage.width, expectedImage.width)
                XCTAssertEqual(actualImage.height, expectedImage.height)
                XCTAssertEqual(try pixels(actualImage), try pixels(expectedImage))
            }
        }

        func testHighlighterWholeTextFontAndColorOverrideDefaults() throws {
            let highlighter = WholeTextStyleHighlighter()
            let actual = CodeBlockView(fenceInfo: "swift", content: "let x = 1\n")
                .markdownTheme(Theme())
                .markdownCodeSyntaxHighlighter(highlighter)
                .markdownTextStyle {
                    FontSize(23)
                    ForegroundColor(.orange)
                }
            let expected = highlighter.highlightCode("let x = 1", language: "swift")
                .textStyleFont()
                .textStyleForegroundColor()
                .markdownTextStyle {
                    FontSize(23)
                    ForegroundColor(.orange)
                }

            let actualImage = try render(actual)
            let expectedImage = try render(expected)
            XCTAssertEqual(actualImage.width, expectedImage.width)
            XCTAssertEqual(actualImage.height, expectedImage.height)
            XCTAssertEqual(try pixels(actualImage), try pixels(expectedImage))
        }

        func testBuiltInThemesShowTheStartOfALongCodeLineInARightToLeftLayout() async throws {
            let markdown = "```\n    let value = \"a line of code that is much wider than the view\"\n```"

            for theme in [Theme.basic, .gitHub, .docC] {
                func bitmap(_ direction: LayoutDirection) async throws -> Data {
                    let view = MarkdownView(markdown).markdownTheme(theme)
                        .frame(width: 220, height: 80)
                        .environment(\.layoutDirection, direction)
                        .environment(\.colorScheme, .light)
                    let host = NSHostingView(rootView: view)
                    let window = TestWindow(
                        contentRect: NSRect(x: 0, y: 0, width: 220, height: 80),
                        styleMask: [.borderless], backing: .buffered, defer: false
                    )
                    window.appearance = NSAppearance(named: .aqua)
                    window.contentView = host
                    window.orderFront(nil)
                    defer { window.contentView = nil }
                    // The scroll view takes a few layout passes to reach its initial position.
                    for _ in 0 ..< 10 {
                        host.layoutSubtreeIfNeeded()
                        try await Task.sleep(for: .milliseconds(30))
                    }
                    let representation = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: representation)
                    return try XCTUnwrap(representation.representation(using: .png, properties: [:]))
                }

                let leftToRight = try await bitmap(.leftToRight)
                let rightToLeft = try await bitmap(.rightToLeft)
                XCTAssertEqual(rightToLeft, leftToRight)
            }
        }

        private func render(_ view: some View) throws -> CGImage {
            let renderer = ImageRenderer(content: view.padding(4).fixedSize().environment(\.colorScheme, .light))
            renderer.scale = 1
            return try XCTUnwrap(renderer.cgImage)
        }

        private func pixels(_ image: CGImage) throws -> Data {
            let context = try XCTUnwrap(CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.clear(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return Data(bytes: try XCTUnwrap(context.data), count: image.width * image.height * 4)
        }
    }

    private struct CountingStyle: TextStyle {
        let calls = OSAllocatedUnfairLock(initialState: 0)

        func _collectAttributes(in attributes: inout AttributeContainer) {
            calls.withLock { $0 += 1 }
            attributes.foregroundColor = .orange
        }
    }

    private struct HighlightedCode: CodeSyntaxHighlighter {
        func highlightCode(_ code: String, language: String?) -> Text {
            Text(verbatim: language ?? "none").foregroundColor(.blue)
                + Text(verbatim: ": \(code)").bold()
        }
    }

    private struct WholeTextStyleHighlighter: CodeSyntaxHighlighter {
        func highlightCode(_ code: String, language: String?) -> Text {
            Text(verbatim: code).font(.system(size: 40)).foregroundColor(.blue)
        }
    }
#endif

@MainActor final class CodeBlockRenderingTests: XCTestCase {
    func testALineStyleKeepsItsPatternAndColour() {
        for pattern in [Text.LineStyle.Pattern.solid, .dot, .dash, .dashDot, .dashDotDot] {
            for color in [nil, Color.red] {
                let line = Text.LineStyle(pattern: pattern, color: color)
                XCTAssertEqual(Text.LineStyle(pattern: line.pattern, color: line.color), line)
                XCTAssertEqual(line.color, color)
            }
        }
    }

    func testCodeBlockKeepsItsIndentationInARightToLeftLayout() throws {
        let code = CodeBlockView(fenceInfo: nil, content: "if x {\n    y\n}").markdownTheme(Theme())

        func firstInkColumns(_ direction: LayoutDirection) throws -> [Int] {
            let image = try RenderedImage.render(code.environment(\.layoutDirection, direction))
            let bytes = try RenderedImage.bytes(of: image), rowHeight = image.height / 3
            return (0 ..< 3).map { row in
                (0 ..< image.width).first { x in
                    (row * rowHeight ..< (row + 1) * rowHeight).contains { bytes[($0 * image.width + x) * 4 + 3] > 80 }
                } ?? -1
            }
        }

        XCTAssertEqual(try firstInkColumns(.rightToLeft), try firstInkColumns(.leftToRight))
    }

    func testCodeBlockUsesItsWholeTextStyle() throws {
        let plain = CodeBlockView(fenceInfo: nil, content: "let").markdownTheme(Theme())
        let styles: [any TextStyle] = [
            TextKerning(5), TextTracking(5), UnderlineStyle(.single), StrikethroughStyle(.single), BackgroundColor(.pureRed)
        ]
        for style in styles {
            XCTAssertFalse(try RenderedImage.rendersIdentically(plain, plain.textStyle(style)), "\(type(of: style)) has no effect")
        }
    }

    func testCodeBlockDrawsLinesWithTheirPatternAndColor() throws {
        let code = CodeBlockView(fenceInfo: nil, content: "let value = 1").markdownTheme(Theme())
        let line = Text.LineStyle(pattern: .dash, color: .pureRed)
        for (style, expected) in [
            (UnderlineStyle(line) as any TextStyle, Text(verbatim: "let value = 1").underline(pattern: .dash, color: .pureRed)),
            (StrikethroughStyle(line), Text(verbatim: "let value = 1").strikethrough(pattern: .dash, color: .pureRed))
        ] {
            XCTAssert(try RenderedImage.rendersIdentically(
                code.textStyle(style), expected.font(.system(size: FontProperties.defaultSize))
            ), "\(type(of: style))")
        }
    }

    func testATrailingCarriageReturnLineFeedAddsNoLine() throws {
        func size(_ code: String) throws -> CGSize {
            try RenderedImage.size(of: RenderedImage.render(MarkdownView { CodeBlock(content: code) }.markdownTheme(Theme())))
        }

        XCTAssertEqual(try size("a\r\n"), try size("a\n"))
        XCTAssertEqual(try size("a\r"), try size("a\n"))
    }
}
