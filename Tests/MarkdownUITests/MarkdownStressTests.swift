import Foundation
@testable import MarkdownUI
import MarkdownUICore
import SwiftUI
import XCTest

final class MarkdownStressTests: XCTestCase {
    func testRepeatedParsingAndRenderingIsDeterministicForMixedGFMDocument() {
        let markdown = """
        # Résumé

        > - [x] completed
        > - [ ] pending with [link](https://example.com/a?x=1&y=2)

        | Name | Value |
        | :--- | ---: |
        | *café* | ~~42~~ |

        <span>inline HTML</span>
        """
        let baseline = MarkdownContent(markdown)
        let expectedMarkdown = baseline.renderMarkdown()
        let expectedPlainText = baseline.renderPlainText()
        let expectedHTML = baseline.renderHTML()

        for _ in 0 ..< 40 {
            let content = MarkdownContent(markdown)
            XCTAssertEqual(content, baseline)
            XCTAssertEqual(content.renderMarkdown(), expectedMarkdown)
            XCTAssertEqual(content.renderPlainText(), expectedPlainText)
            XCTAssertEqual(content.renderHTML(), expectedHTML)
            XCTAssertEqual(MarkdownContent(content.renderMarkdown()), content)
        }
    }

    /// Runs on a background thread, whose small stack deep recursion used to overflow.
    func testExcessiveNestingParsesAndRendersOffTheMainThread() async {
        for source in [
            String(repeating: ">", count: 5000) + " text",
            String(repeating: "*", count: 5000) + "text" + String(repeating: "*", count: 5000)
        ] {
            let content = await MarkdownContent(parsing: source)
            let texts = await Task.detached { [content.renderMarkdown(), content.renderPlainText(), content.renderHTML()] }.value
            for text in texts {
                XCTAssertTrue(text.contains("text"))
            }
        }
    }

    func testOutlineWithinTheLimitKeepsItsText() {
        // A list, its item, the paragraph and the link are a level each.
        let depth = MarkdownCMark.maximumNestingDepth / 2 - 1
        let outline = (0 ..< depth).map { String(repeating: "  ", count: $0) + "- [item \($0)](https://example.invalid/\($0))" }
        let content = MarkdownContent(outline.joined(separator: "\n"))
        XCTAssertEqual(content.renderHTML().components(separatedBy: "<li><a href=").count - 1, depth)
        XCTAssertEqual(MarkdownContent(content.renderMarkdown()), content)
    }

    func testContentsOfDeeperListsStayApartInHTML() {
        let source = (0 ..< 80).map { String(repeating: "  ", count: $0) + "- item \($0)" }.joined(separator: "\n")
        let content = MarkdownContent(source)
        var built = MarkdownContent("text")
        for index in (0 ..< 80).reversed() {
            let nested = built
            built = MarkdownContent { BulletedList(tight: true) { ListItem { Paragraph { "item \(index)" }; nested } } }
        }
        for content in [content, built] {
            XCTAssertTrue(content.renderHTML().contains("<li>item 40\n<ul>"))
            XCTAssertTrue(content.renderHTML().contains("<p>item 70</p>\n<p>item 71</p>"))
            XCTAssertEqual(MarkdownContent(content.renderMarkdown()), content)
        }
    }

    @MainActor func testDeepestNestingRenders() {
        let depth = MarkdownCMark.maximumNestingDepth
        let quotes = String(repeating: ">", count: depth / MarkdownCMark.quoteNestingLevels)
        for source in [String(repeating: "> - ", count: depth) + "text", "\(quotes)|a|\n\(quotes)|-|\n\(quotes)|b|"] {
            for theme in [Theme.basic, .gitHub, .docC] {
                let renderer = ImageRenderer(content: MarkdownView(source).markdownTheme(theme).frame(width: 400))
                XCTAssertNotNil(renderer.cgImage)
            }
        }
    }

    @MainActor func testManyInlineImagesResolveOnASmallStack() {
        let nodes = (0 ..< 5000).flatMap { _ in [InlineNode.text("x "), .image(source: "a.png", children: [.text("a")])] }
        let text = nodes.renderText(
            baseURL: nil,
            textStyles: .init(
                code: EmptyTextStyle(), emphasis: EmptyTextStyle(), strong: EmptyTextStyle(),
                strikethrough: EmptyTextStyle(), link: EmptyTextStyle()
            ),
            images: [RawImageData(source: "a.png", alt: "a"): Image(systemName: "star")],
            softBreakMode: .space,
            attributes: AttributeContainer()
        )
        runOnThread(stackSize: 1024 * 1024) {
            XCTAssertEqual(text._resolveText(in: EnvironmentValues()).count { $0 == "x" }, 5000)
        }
    }

    func testImagesBeyondTheLimitOfAParagraphShowTheirAlternativeText() {
        let limit = TextInlineRenderer.maximumImageCount
        let image = [InlineNode.image(source: "a.png", children: [.text("alt")])]
        let last = [InlineNode.strong(children: [.image(source: "b.png", children: [.text("other")])])]
        func renderedText(_ nodes: [InlineNode]) -> String {
            nodes.renderText(
                baseURL: nil,
                textStyles: .init(
                    code: EmptyTextStyle(), emphasis: EmptyTextStyle(), strong: EmptyTextStyle(),
                    strikethrough: EmptyTextStyle(), link: EmptyTextStyle()
                ),
                images: [RawImageData(source: "a.png", alt: "alt"): Image(systemName: "star")],
                softBreakMode: .space,
                attributes: AttributeContainer()
            )
            ._resolveText(in: EnvironmentValues())
        }
        let images = Array(repeating: image, count: limit).flatMap(\.self)
        XCTAssertFalse(renderedText(images).contains("alt"))
        XCTAssertTrue(renderedText(images + image + image).hasSuffix("altalt"))
        XCTAssertEqual((images.dropLast() + last).inlineImageDataSet().count, 2)
        XCTAssertEqual((images + last).inlineImageDataSet(), [RawImageData(source: "a.png", alt: "alt")])
    }

    #if os(macOS)
        @MainActor func testManyInlineImagesRender() async throws {
            struct StarProvider: InlineImageProvider {
                func image(with _: URL, label _: String) async throws -> Image {
                    Image(systemName: "star")
                }
            }
            let source = String(repeating: "x ![a](https://example.com/a) ", count: 5000)
            let window = HostedView.show(MarkdownView(source).markdownInlineImageProvider(StarProvider()), width: 600, height: 400)
            defer { window.close() }
            // The image loads, then the paragraph renders again.
            try await Task.sleep(for: .milliseconds(500))
            XCTAssertGreaterThan(try XCTUnwrap(window.contentView).fittingSize.height, 0)
        }
    #endif

    func testBuiltContentIsLimitedToTheNestingOfParsedMarkdown() {
        runOnThread(stackSize: 512 * 1024) {
            var quotes = MarkdownContent("text")
            var items = MarkdownContent("text")
            // `return` passes the content on without the result builder.
            var unbuiltQuotes = quotes
            for _ in 0 ..< 300 {
                let (quote, item, unbuiltQuote) = (quotes, items, unbuiltQuotes)
                quotes = MarkdownContent { Blockquote { quote } }
                items = MarkdownContent { BulletedList { ListItem { item } } }
                unbuiltQuotes = Blockquote { unbuiltQuote }._markdownContent
            }
            for (content, source) in [
                (quotes, String(repeating: "> ", count: 300) + "text"),
                (unbuiltQuotes, String(repeating: "> ", count: 300) + "text"),
                // A list and its item are two levels. cmark has a limit of its own, and takes more bullets for text.
                (items, String(repeating: "- ", count: MarkdownCMark.maximumNestingDepth / 2) + "text")
            ] {
                XCTAssertEqual(content, MarkdownContent(source))
                XCTAssertEqual(content.blocks.hashValue, MarkdownContent(source).blocks.hashValue)
                XCTAssertEqual(MarkdownContent(content.renderMarkdown()), content)
                for text in [content.renderPlainText(), content.renderHTML()] {
                    XCTAssertTrue(text.contains("text"))
                }
            }
        }
    }

    func testBuiltInlinesAreLimitedToTheNestingOfParsedMarkdown() {
        runOnThread(stackSize: 512 * 1024) {
            var strong = InlineContent("text")
            for _ in 0 ..< 300 {
                let inlines = strong
                strong = Strong { inlines }._inlineContent
            }
            let content = MarkdownContent { Paragraph { strong } }
            let markers = String(repeating: "**", count: 300)
            XCTAssertEqual(content, MarkdownContent(markers + "text" + markers))
            XCTAssertEqual(content.renderPlainText(), "text")
        }
    }

    func testNumbersOfAnExportedListStayWithinWhatMarkdownSupports() {
        let content = MarkdownContent { NumberedList(tight: false, start: 999_999_998) { "a"; "b"; "c"; "d" } }
        XCTAssertEqual(content.renderPlainText(), "999999998. a\n\n999999999. b\n\n999999999. c\n\n999999999. d")
    }

    @MainActor func testNumbersOfABuiltListStayWithinWhatMarkdownSupports() {
        let numbers = RecordedNumbers()
        let list = MarkdownView { NumberedList(start: .max) { "one"; "two" } }
            .markdownNumberedListMarker(BlockStyle { (configuration: ListMarkerConfiguration) in
                numbers.recording(configuration.itemNumber)
            })
        XCTAssertNotNil(ImageRenderer(content: list.frame(width: 400)).cgImage)
        XCTAssertEqual(numbers.values, [999_999_999])
    }

    func testTableWithMoreColumnsThanTheParserSupportsIsExported() {
        let limit = MarkdownWriter.maximumTableColumnCount
        let columns = (0 ... limit + 1).map { index in TextTableColumn<String>(title: "\(index)") { _ in "x" } }
        let content = MarkdownContent {
            TextTable(["row"]) { for column in columns { column } }
        }
        let html = content.renderHTML()
        XCTAssertTrue(html.contains("<th>\(limit - 1)</th>"))
        XCTAssertFalse(html.contains("<th>\(limit)</th>"))
        XCTAssertEqual(MarkdownContent(content.renderMarkdown()).renderHTML(), html)
        XCTAssertFalse(content.renderPlainText().isEmpty)
    }

    func testNestedContainersRetainStructureThroughRepeatedRoundTrips() {
        let markdown = (0 ..< 24).map { depth in
            String(repeating: "> ", count: depth + 1) + "- level \(depth)"
        }
        .joined(separator: "\n")
        let baseline = MarkdownContent(markdown)
        let normalized = baseline.renderMarkdown()

        XCTAssertEqual(baseline.blocks.count, 1)
        for _ in 0 ..< 20 {
            XCTAssertEqual(MarkdownContent(markdown), baseline)
            XCTAssertEqual(MarkdownContent(normalized), baseline)
        }
    }

    func testLargeSingleParagraphKeepsUnicodeAndWhitespaceStable() {
        let line = "naïve café ☕\u{00A0}"
        let markdown = Array(repeating: line, count: 256).joined(separator: "\n")
        let baseline = MarkdownContent(markdown)

        for _ in 0 ..< 10 {
            let content = MarkdownContent(markdown)
            XCTAssertEqual(content, baseline)
            XCTAssertEqual(content.renderPlainText(), baseline.renderPlainText())
        }
    }
}

private extension XCTestCase {
    func runOnThread(stackSize: Int, _ body: @escaping @Sendable () -> Void) {
        let isDone = expectation(description: "The thread is done")
        let thread = Thread {
            body()
            isDone.fulfill()
        }
        thread.stackSize = stackSize
        thread.start()
        wait(for: [isDone], timeout: 60)
    }
}

@MainActor private final class RecordedNumbers {
    private(set) var values: Set<Int> = []

    func recording(_ number: Int) -> Text {
        values.insert(number)
        return Text("\(number).")
    }
}
