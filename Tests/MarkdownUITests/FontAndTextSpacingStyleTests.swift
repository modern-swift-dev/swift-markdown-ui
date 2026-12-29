@testable import MarkdownUI
import SwiftUI
import XCTest

#if os(macOS)
    import AppKit
#endif

final class FontAndTextSpacingStyleTests: XCTestCase {
    func testFontFamilyReplacesTheFamilyOnly() {
        var attributes = attributesWithFontProperties(FontProperties(family: .system(), capsVariant: .smallCaps))
        FontFamily(.custom("Menlo"))._collectAttributes(in: &attributes)
        XCTAssertEqual(attributes.fontProperties?.family, .custom("Menlo"))
        XCTAssertEqual(attributes.fontProperties?.capsVariant, .smallCaps)

        FontFamily(.system(.serif))._collectAttributes(in: &attributes)
        XCTAssertEqual(attributes.fontProperties?.family, .system(.serif))
    }

    func testFontCapsVariantReplacesTheCapsVariantOnly() {
        var attributes = attributesWithFontProperties(FontProperties(family: .custom("Menlo")))
        for variant: FontProperties.CapsVariant in [.smallCaps, .lowercaseSmallCaps, .uppercaseSmallCaps, .normal] {
            FontCapsVariant(variant)._collectAttributes(in: &attributes)
            XCTAssertEqual(attributes.fontProperties?.capsVariant, variant)
        }
        XCTAssertEqual(attributes.fontProperties?.family, .custom("Menlo"))
    }

    func testFontDigitVariantReplacesTheDigitVariantOnly() {
        var attributes = attributesWithFontProperties(FontProperties(family: .custom("Menlo")))
        FontDigitVariant(.monospaced)._collectAttributes(in: &attributes)
        XCTAssertEqual(attributes.fontProperties?.digitVariant, .monospaced)
        FontDigitVariant(.normal)._collectAttributes(in: &attributes)
        XCTAssertEqual(attributes.fontProperties?.digitVariant, .normal)
        XCTAssertEqual(attributes.fontProperties?.family, .custom("Menlo"))
    }

    func testFontWidthReplacesTheWidthOnly() {
        var attributes = attributesWithFontProperties(FontProperties(digitVariant: .monospaced, width: .standard))
        FontWidth(.expanded)._collectAttributes(in: &attributes)
        XCTAssertEqual(attributes.fontProperties?.width, .expanded)
        FontWidth(.condensed)._collectAttributes(in: &attributes)
        XCTAssertEqual(attributes.fontProperties?.width, .condensed)
        XCTAssertEqual(attributes.fontProperties?.digitVariant, .monospaced)
    }

    func testFontStylesDoNothingWithoutFontProperties() {
        var attributes = AttributeContainer()
        FontFamily(.custom("Menlo"))._collectAttributes(in: &attributes)
        FontCapsVariant(.smallCaps)._collectAttributes(in: &attributes)
        FontDigitVariant(.monospaced)._collectAttributes(in: &attributes)
        FontWidth(.expanded)._collectAttributes(in: &attributes)
        XCTAssertEqual(attributes, AttributeContainer())
    }

    func testTextKerningSetsAndClearsTheKern() {
        var attributes = AttributeContainer()
        TextKerning(2.5)._collectAttributes(in: &attributes)
        XCTAssertEqual(attributes.kern, 2.5)
        XCTAssertEqual(attributes, AttributeContainer().kern(2.5))
        TextKerning(nil)._collectAttributes(in: &attributes)
        XCTAssertNil(attributes.kern)
    }

    func testTextTrackingSetsAndClearsTheTracking() {
        var attributes = AttributeContainer()
        TextTracking(1.5)._collectAttributes(in: &attributes)
        XCTAssertEqual(attributes.tracking, 1.5)
        XCTAssertEqual(attributes, AttributeContainer().tracking(1.5))
        TextTracking(nil)._collectAttributes(in: &attributes)
        XCTAssertNil(attributes.tracking)
    }

    func testTextStyleBuilderAppliesAllSpacingAndFontStylesInOrder() {
        @TextStyleBuilder func style() -> some TextStyle {
            FontFamily(.custom("Menlo"))
            FontCapsVariant(.smallCaps)
            FontDigitVariant(.monospaced)
            TextKerning(1)
            TextTracking(2)
            TextKerning(3)
        }
        var attributes = attributesWithFontProperties(FontProperties())
        style()._collectAttributes(in: &attributes)
        XCTAssertEqual(attributes.fontProperties?.family, .custom("Menlo"))
        XCTAssertEqual(attributes.fontProperties?.capsVariant, .smallCaps)
        XCTAssertEqual(attributes.fontProperties?.digitVariant, .monospaced)
        XCTAssertEqual(attributes.kern, 3)
        XCTAssertEqual(attributes.tracking, 2)
    }

    @MainActor func testRelativeSizesInTheTextStyleOrAroundTheViewChangeTheTextSize() throws {
        let base = FontProperties.defaultSize
        let expected = try size(MarkdownView("Hello world").markdownTheme(Theme().text { FontSize(base * 2) }))
        let view = MarkdownView("Hello world").markdownTheme(Theme())

        XCTAssertEqual(try size(MarkdownView("Hello world").markdownTheme(Theme().text { FontSize(.em(2)) })), expected)
        XCTAssertEqual(try size(MarkdownView("Hello world").markdownTheme(Theme().text { FontSize(.rem(2)) })), expected)
        XCTAssertEqual(try size(MarkdownView("Hello world").markdownTextStyle(\.text) { FontSize(.em(2)) }), expected)
        XCTAssertEqual(try size(view.markdownTextStyle { FontSize(.em(2)) }), expected)
        XCTAssertEqual(try size(MarkdownView("Hello world").markdownTheme(Theme().text {
            FontSize(base)
            FontSize(.em(2))
        })), expected)
    }

    @MainActor func testRemStaysRelativeToTheRootSizeInsideAStyleWithAPointSize() throws {
        let theme = Theme()
            .text { FontSize(16) }
            .code { FontSize(.rem(1)) }
            .heading1 { $0.label.markdownTextStyle { FontSize(40) } }
            .paragraph { $0.label.relativePadding(length: .rem(1)) }

        XCTAssertEqual(
            try size(MarkdownView("# `Hello`").markdownTheme(theme)),
            try size(MarkdownView("`Hello`").markdownTheme(theme.paragraph { $0.label }))
        )
        // The padding stays one root size on each side.
        let plain = try size(MarkdownView("Hello").markdownTheme(Theme().text { FontSize(40) }))
        let padded = try size(MarkdownView("Hello").markdownTheme(
            Theme().text { FontSize(16) }.paragraph {
                $0.label.relativePadding(length: .rem(1)).markdownTextStyle { FontSize(40) }
            }
        ))
        XCTAssertEqual(padded.height, plain.height + 32)
    }

    @MainActor func testAnInheritedForegroundStyleColoursTextAndCode() throws {
        for markdown in ["████", "`████`", "```\n████\n```"] {
            for view in [MarkdownView(markdown).markdownTheme(Theme()), MarkdownView(markdown).markdownTheme(Theme().text {})] {
                let image = try RenderedImage.render(view.foregroundStyle(Color.pureRed))
                XCTAssertEqual(try RenderedImage.pixel(in: image, x: image.width / 2, y: image.height / 2), .pureRed, markdown)
            }
        }
    }

    #if os(macOS)
        @MainActor func testSettingAForegroundColourKeepsTheStateInsideTheView() async throws {
            let states = StateCounter()
            let theme = Theme().paragraph { _ in StatefulBlock(states: states) }
            func view(_ color: Color?) -> some View {
                MarkdownView("Hello").markdownTheme(theme).markdownTextStyle { ForegroundColor(color) }
            }
            let host = NSHostingView(rootView: view(nil))
            let window = TestWindow(
                contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.contentView = host
            defer { window.contentView = nil }

            for color in [nil, Color.pureRed, nil] {
                host.rootView = view(color)
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(100))
            }

            XCTAssertEqual(states.count, 1)
        }
    #endif

    @MainActor func testATranslucentBackgroundIsPaintedOnce() throws {
        let theme = Theme().text {
            BackgroundColor(Color.pureRed.opacity(0.5))
            FontSize(30)
        }
        let image = try RenderedImage.render(MarkdownView("Hello wide text\n\nx").markdownTheme(theme))
        let bytes = try RenderedImage.bytes(of: image)
        let alphas = stride(from: 3, to: bytes.count, by: 4).reduce(into: [UInt8: Int]()) { $0[bytes[$1], default: 0] += 1 }

        // An alpha of 0.5 painted twice gives 0.75.
        XCTAssertLessThan(alphas[191, default: 0], 100)
    }

    @MainActor func testAPointSizeIsNotStretchedByAFractionalRootSize() throws {
        let theme = Theme()
            .text { FontSize(.em(0.9)) }
            .paragraph { $0.label.markdownTextStyle { FontSize(60) } }

        XCTAssertEqual(
            try size(MarkdownView("Hello world").markdownTheme(theme)),
            try size(MarkdownView("Hello world").markdownTheme(Theme().text { FontSize(60) }))
        )
    }

    func testRelativeSizeMatchesItsDocumentedExample() {
        let heading = FontProperties(size: 17, scale: 2)
        XCTAssertEqual(RelativeSize.em(0.125).points(relativeTo: heading), 4.25)
        XCTAssertEqual(RelativeSize.rem(0.5).points(relativeTo: heading), 8.5)
    }

    #if os(iOS)
        @MainActor func testPointSizesInBlockAndInlineStylesScaleWithDynamicType() throws {
            let root = try size(MarkdownView("Hello").markdownTheme(Theme().text { FontSize(17) }), .accessibility5)
            let block = Theme().paragraph { $0.label.markdownTextStyle { FontSize(17) } }
            let inline = Theme().strong { FontSize(17) }
            let properties = Theme().paragraph { $0.label.markdownTextStyle { FontProperties(size: 17) } }

            XCTAssertEqual(try size(MarkdownView("Hello").markdownTheme(block), .accessibility5), root)
            XCTAssertEqual(try size(MarkdownView("**Hello**").markdownTheme(inline), .accessibility5), root)
            XCTAssertEqual(try size(MarkdownView("Hello").markdownTheme(properties), .accessibility5), root)
        }

        @MainActor func testANestedViewScalesWithDynamicTypeOnce() throws {
            for text in [Theme(), Theme().text { FontSize(17) }] {
                let nested = Theme().paragraph { NestedView(text: $0.content.renderPlainText(), theme: text) }
                XCTAssertEqual(
                    try size(MarkdownView("Hello").markdownTheme(nested), .accessibility5),
                    try size(MarkdownView("Hello").markdownTheme(text), .accessibility5)
                )
            }
        }
    #endif

    @MainActor private func size(_ view: some View, _ dynamicTypeSize: DynamicTypeSize = .large) throws -> CGSize {
        try RenderedImage.size(of: RenderedImage.render(view.environment(\.dynamicTypeSize, dynamicTypeSize)))
    }
}

#if os(iOS)
    private struct NestedView: View {
        let text: String
        let theme: Theme

        var body: some View {
            MarkdownView(self.text).markdownTheme(self.theme)
        }
    }
#endif

private func attributesWithFontProperties(_ properties: FontProperties) -> AttributeContainer {
    var attributes = AttributeContainer()
    attributes.fontProperties = properties
    return attributes
}

#if os(macOS)
    @MainActor private final class StateCounter {
        var count = 0
    }

    /// Counts how often SwiftUI creates its state anew.
    private struct StatefulBlock: View {
        let states: StateCounter
        @State private var id = UUID()

        var body: some View {
            Color.clear.frame(width: 10, height: 10)
                .onChange(of: self.id, initial: true) { self.states.count += 1 }
        }
    }
#endif
