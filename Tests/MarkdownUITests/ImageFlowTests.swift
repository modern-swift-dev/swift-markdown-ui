@testable import MarkdownUI
import SwiftUI
import XCTest

@MainActor final class ImageFlowTests: XCTestCase {
    /// Spacing between images is a quarter of the font size.
    private static let fontSize: CGFloat = 20
    private static let spacing = 5

    private func image(_ size: String) -> InlineNode {
        .image(source: size, children: [.text("alt")])
    }

    /// Renders a paragraph made only of the given Markdown images.
    private func render(_ markdown: String, width: CGFloat?) throws -> CGImage {
        try RenderedImage.render(
            MarkdownView(markdown)
                .markdownImageProvider(SizedSwatchImageProvider())
                .markdownTextStyle(\.text) { FontSize(Self.fontSize) },
            width: width
        )
    }

    func testImagesSeparatedBySpacesAreInlineTextNotAnImageFlow() {
        XCTAssertNil(ImageFlow([image("10x10"), .text(" "), image("10x10")]))
    }

    func testOnlyImagesLinksToImagesAndBreaksFormAnImageFlow() {
        XCTAssertNotNil(ImageFlow([image("10x10"), .softBreak, .text(""), image("10x10")]))
        XCTAssertNotNil(ImageFlow([.link(destination: "https://example.com", children: [image("10x10")])]))
        XCTAssertNotNil(ImageFlow([image("10x10"), .lineBreak, image("10x10")]))
        XCTAssertNil(ImageFlow([image("10x10"), .text("caption")]))
        XCTAssertNil(ImageFlow([image("10x10"), .strong(children: [.text("bold")])]))
        XCTAssertNil(ImageFlow([.link(destination: "https://example.com", children: [.text("not an image")])]))
        XCTAssertNil(ImageFlow([.link(destination: "https://example.com", children: [image("10x10"), image("10x10")])]))
    }

    func testImagesOfDifferentSizesShareARowSeparatedByAQuarterOfTheFontSize() throws {
        let image = try render("![a](30x10)\n![b](20x25)\n![c](40x15)", width: 400)
        XCTAssertEqual(RenderedImage.size(of: image).height, 25)
        // Images align to the bottom edge of the row and are 5pt apart.
        let first = try RenderedImage.column(10, in: image)
        XCTAssertEqual(first.filter { $0 == .pureRed }.count, 10)
        XCTAssertEqual(first.last, .pureRed)
        XCTAssertEqual(first[14], .clear)
        let second = try RenderedImage.column(30 + Self.spacing + 10, in: image)
        XCTAssertEqual(second.filter { $0 == .pureRed }.count, 25)
        let third = try RenderedImage.column(30 + Self.spacing + 20 + Self.spacing + 20, in: image)
        XCTAssertEqual(third.filter { $0 == .pureRed }.count, 15)
        let gap = try RenderedImage.column(30 + Self.spacing / 2, in: image)
        XCTAssertEqual(gap.filter { $0 == .pureRed }.count, 0, "The spacing between images stays empty")
    }

    func testImagesWrapWhenTheRowIsFullAndRowsAreSeparatedBySpacing() throws {
        // Two 30pt images take 65pt including a trailing spacing, so a third one wraps at 70pt.
        let image = try render("![a](30x10)\n![b](30x20)\n![c](30x10)", width: 70)
        XCTAssertEqual(RenderedImage.size(of: image).height, CGFloat(20 + Self.spacing + 10))
        let firstColumn = try RenderedImage.column(10, in: image)
        XCTAssertEqual(firstColumn.filter { $0 == .pureRed }.count, 10 + 10, "Both rows have an image at x=10")
        XCTAssertEqual(firstColumn.last, .pureRed)
        XCTAssertEqual(firstColumn[20 + Self.spacing / 2], .clear, "Spacing between the rows")
    }

    func testImagesWiderThanTheAvailableWidthStackOnSeparateRows() throws {
        let image = try render("![a](50x10)\n![b](50x10)\n![c](50x10)", width: 60)
        XCTAssertEqual(RenderedImage.size(of: image).height, CGFloat(10 * 3 + Self.spacing * 2))
    }

    func testSoftBreaksDoNotSplitRowsButLineBreaksDo() throws {
        let softBroken = try render("![a](20x10)\n![b](20x10)", width: 400)
        XCTAssertEqual(RenderedImage.size(of: softBroken).height, 10)

        let hardBroken = try render("![a](20x10)\\\n![b](20x10)", width: 400)
        XCTAssertEqual(
            RenderedImage.size(of: hardBroken).height, CGFloat(10 + Self.spacing + 10),
            "A hard break puts each image on its own row separated by a single spacing"
        )
        let column = try RenderedImage.column(10, in: hardBroken)
        XCTAssertEqual(column.filter { $0 == .pureRed }.count, 20)
    }

    func testAHardBreakAfterAnImageThatFillsTheRowAddsNoIndentOrEmptyRow() throws {
        for (width, height) in [(180, 20), (190, 20), (200, 20), (400, 10)] {
            let image = try render("![a](\(width)x20)\\\n![b](30x20)", width: 200)
            XCTAssertEqual(
                RenderedImage.size(of: image), CGSize(width: min(width, 200), height: height + Self.spacing + 20), "\(width)"
            )
            XCTAssertEqual(try RenderedImage.pixel(in: image, x: 0, y: height + Self.spacing + 10), .pureRed, "\(width)")
            XCTAssertEqual(try RenderedImage.pixel(in: image, x: 31, y: height + Self.spacing + 10), .clear, "\(width)")
        }
        let wide = try render("![a](400x20)\\\n![b](400x20)", width: 200)
        XCTAssertEqual(RenderedImage.size(of: wide), CGSize(width: 200, height: 10 + Self.spacing + 10))
    }

    func testAHardBreakStartsANewRowWhenNoWidthIsProposed() throws {
        let image = try render("![a](30x20)\\\n![b](20x10)", width: nil)
        XCTAssertEqual(RenderedImage.size(of: image), CGSize(width: 30, height: 20 + Self.spacing + 10))
        XCTAssertEqual(try RenderedImage.pixel(in: image, x: 0, y: 20 + Self.spacing + 5), .pureRed)
    }

    func testHardBreaksAroundAHiddenImageAddNoEmptyRow() throws {
        let image = try render("![a](30x20)\\\n![b](30x20#gh-dark-mode-only)\\\n![c](30x20)", width: 200)
        XCTAssertEqual(RenderedImage.size(of: image), CGSize(width: 30, height: 20 + Self.spacing + 20))
    }

    func testALinkedLightAndDarkPairLooksLikeASingleLinkedImage() throws {
        let single = try render("[![logo](600x40)](https://example.com)", width: 200)
        XCTAssertEqual(RenderedImage.size(of: single).width, 200)
        for separator in ["\n", "\\\n"] {
            let pair = try render(
                "[![logo](600x40#gh-light-mode-only)](https://example.com)\(separator)[![logo](500x90#gh-dark-mode-only)](https://example.com)",
                width: 200
            )
            XCTAssertEqual(RenderedImage.size(of: pair), RenderedImage.size(of: single))
            XCTAssertTrue(try RenderedImage.bytes(of: pair) == RenderedImage.bytes(of: single))
        }
    }

    func testAParagraphWhoseOnlyImagesAreHiddenTakesNoSpace() throws {
        let expected = try render("Before\n\nAfter", width: 200)
        for hidden in [
            "![d](60x40#gh-dark-mode-only)",
            "[![d](60x40#gh-dark-mode-only)](https://example.com)",
            "![d](60x40#gh-dark-mode-only)\n**![e](60x40#gh-dark-mode-only)**",
            "![d](60x40#gh-dark-mode-only) ![e](60x40#gh-dark-mode-only)"
        ] {
            let image = try render("Before\n\n\(hidden)\n\nAfter", width: 200)
            XCTAssertEqual(RenderedImage.size(of: image), RenderedImage.size(of: expected), hidden)
        }
    }

    func testLinkedImagesAreIncludedInTheFlow() throws {
        let image = try render("![a](15x10)\n[![b](25x10)](https://example.com)", width: 400)
        XCTAssertEqual(RenderedImage.size(of: image).height, 10)
        let linked = try RenderedImage.column(15 + Self.spacing + 10, in: image)
        XCTAssertEqual(linked.filter { $0 == .pureRed }.count, 10)
    }
}

private struct SizedSwatchImageProvider: ImageProvider {
    /// Images are named `<width>x<height>` and render as red rectangles of that size, scaled
    /// down to the available width.
    func makeImage(url: URL?) -> some View {
        let parts = url?.lastPathComponent.split(separator: "x").compactMap { Double($0) } ?? []
        return ResizeToFit {
            Color.pureRed.frame(minWidth: 0, idealWidth: parts.first ?? 1, minHeight: 0, idealHeight: parts.last ?? 1)
        }
    }
}
