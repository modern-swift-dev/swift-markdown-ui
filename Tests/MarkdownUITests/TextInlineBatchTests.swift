#if os(iOS) || os(macOS)
    @testable import MarkdownUI
    import SwiftUI
    import XCTest

    @MainActor final class TextInlineBatchTests: XCTestCase {
        private let baseURL = URL(string: "https://example.com/docs/")!

        private var attributes: AttributeContainer {
            var attributes = AttributeContainer()
            attributes.fontProperties = FontProperties(size: 17)
            attributes.foregroundColor = .black
            return attributes
        }

        private var styles: InlineTextStyles {
            InlineTextStyles(
                code: FontFamilyVariant(.monospaced),
                emphasis: FontStyle(.italic),
                strong: FontWeight(.bold),
                strikethrough: StrikethroughStyle(.single),
                link: ForegroundColor(.blue)
            )
        }

        func testThousandsOfStyledNodesProduceOneTextChunk() {
            let nodes: [InlineNode] = (0 ..< 1000).flatMap { index in
                [.text("item \(index) "), .strong(children: [.text("bold")]), .softBreak]
            }
            var renderer = makeRenderer()
            renderer.render(nodes)
            let actual = renderer.finish()

            var expected = AttributedString()
            for index in 0 ..< 1000 {
                expected.append(AttributedString("item \(index) ", attributes: attributes))
                expected.append(AttributedString("bold", attributes: styledAttributes(weight: .bold)))
                expected.append(AttributedString(" ", attributes: attributes))
            }
            XCTAssertEqual(renderer.textChunkCount, 1)
            XCTAssertEqual(actual, Text("") + Text(expected.resolvingFonts()))
            XCTAssertEqual(renderer.finish(), actual, "Finishing twice must not append the pending text again")
            XCTAssertEqual(renderer.textChunkCount, 1)
        }

        func testCoalescedFragmentsMatchFragmentByFragmentText() throws {
            // Adjacent fragments with equal attributes, split across sibling styles,
            // empty text, and a different run between equal ones.
            let nodes: [InlineNode] = [
                .text("one"), .text(" two"), .softBreak, .text(""),
                .strong(children: [.text("bold")]), .strong(children: [.text(" again")]),
                .emphasis(children: []), .text(" plain"), .code("code"), .code(" more"),
                .text(" end"), .strong(children: [.text(" bold")]), .lineBreak, .text("  last")
            ]
            var code = attributes
            code.fontProperties = FontProperties(familyVariant: .monospaced, size: 17)
            let bold = styledAttributes(weight: .bold)
            let fragments: [(String, AttributeContainer)] = [
                ("one", attributes), (" two", attributes), (" ", attributes), ("", attributes),
                ("bold", bold), (" again", bold), (" plain", attributes), ("code", code),
                (" more", code), (" end", attributes), (" bold", bold), ("\n", attributes), ("last", attributes)
            ]
            var renderer = makeRenderer()
            renderer.render(nodes)
            let actual = renderer.finish()
            var expected = AttributedString()
            for (text, attributes) in fragments {
                expected.append(AttributedString(text, attributes: attributes).resolvingFonts())
            }
            XCTAssertEqual(actual, Text("") + Text(expected))
            try assertSamePixels(actual, legacyText(fragments))
            XCTAssertEqual(renderer.textChunkCount, 1)
        }

        func testNestedStylesAndLinksMatchIndividualTextFragments() throws {
            let nodes: [InlineNode] = [
                .text("Before "),
                .strong(children: [.text("bold "), .emphasis(children: [.text("both")])]),
                .text(" "),
                .link(destination: "guide", children: [.text("guide "), .code("value")]),
                .text(" "),
                .strikethrough(children: [.text("old")])
            ]
            var link = attributes
            link.foregroundColor = .blue
            link.link = URL(string: "guide", relativeTo: baseURL)
            var linkedCode = link
            linkedCode.fontProperties = FontProperties(familyVariant: .monospaced, size: 17)
            var strike = attributes
            strike.strikethroughStyle = .single
            let fragments: [(String, AttributeContainer)] = [
                ("Before ", attributes), ("bold ", styledAttributes(weight: .bold)),
                ("both", styledAttributes(style: .italic, weight: .bold)), (" ", attributes),
                ("guide ", link), ("value", linkedCode), (" ", attributes), ("old", strike)
            ]
            var renderer = makeRenderer()
            renderer.render(nodes)
            let actual = renderer.finish()
            var expected = AttributedString()
            for (text, attributes) in fragments {
                expected.append(AttributedString(text, attributes: attributes))
            }
            // Text equality additionally checks retained link/attribute semantics that pixels cannot show.
            XCTAssertEqual(actual, Text("") + Text(expected.resolvingFonts()))
            try assertSamePixels(actual, legacyText(fragments))
            XCTAssertEqual(renderer.textChunkCount, 1)
        }

        func testLineBreakWhitespaceCodeAndMissingImageRemainEquivalent() throws {
            let nodes: [InlineNode] = [
                .text("first"), .lineBreak, .text("  second"), .softBreak,
                .text("  third"), .html("<br />"), .code("  code"),
                .lineBreak, .image(source: "missing.png", children: [.text("  fallback")]),
                .html("<span>literal</span>")
            ]
            var code = attributes
            code.fontProperties = FontProperties(familyVariant: .monospaced, size: 17)
            for mode in [SoftBreak.Mode.space, .lineBreak] {
                var renderer = makeRenderer(softBreakMode: mode)
                renderer.render(nodes)
                let fragments: [(String, AttributeContainer)] = [
                    ("first", attributes), ("\n", attributes), ("second", attributes),
                    (mode == .space ? " " : "\n", attributes),
                    (mode == .space ? "  third" : "third", attributes),
                    ("\n", attributes), ("  code", code), ("\n", attributes),
                    ("fallback", attributes), ("<span>literal</span>", attributes)
                ]
                try assertSamePixels(renderer.finish(), legacyText(fragments))
                XCTAssertEqual(renderer.textChunkCount, 1)
            }
        }

        func testLineBreakTrimsOnlySpacesAndTabsFromTheNextTextNode() {
            let samples: [(source: String, expected: String)] = [
                ("", ""),
                ("unchanged", "unchanged"),
                (" \t text", "text"),
                ("\u{00A0}\u{00A0}text", "\u{00A0}\u{00A0}text"),
                (" \t\u{3000}text", "\u{3000}text"),
                ("\u{2003}\u{202F} text", "\u{2003}\u{202F} text"),
                (" \u{0301}text", "\u{0301}text"),
                (" \t\u{00A0}", "\u{00A0}")
            ]

            for sample in samples {
                var renderer = makeRenderer()
                renderer.render([
                    .text("before"), .lineBreak, .text(sample.source), .text("  subsequent")
                ])
                let expected = AttributedString(
                    "before\n" + sample.expected + "  subsequent", attributes: attributes
                ).resolvingFonts()
                XCTAssertEqual(renderer.finish(), Text("") + Text(expected))
            }
        }

        func testALineBreakThatNothingFollowsIsDropped() {
            let samples: [(nodes: [InlineNode], expected: String)] = [
                ([.text("one"), .html("<br>")], "one"),
                ([.text("one"), .lineBreak, .text("")], "one"),
                ([.text("one"), .html("<br>"), .html("<br>")], "one\n"),
                ([.strong(children: [.text("one"), .html("<br>")]), .text("two")], "one\ntwo"),
                ([.html("<br>")], "")
            ]

            for sample in samples {
                var renderer = makeRenderer()
                renderer.render(sample.nodes)
                XCTAssertEqual(renderer.finish()._resolveText(in: EnvironmentValues()), sample.expected)
            }
        }

        func testHTMLCommentsContainingBreakTagsRemainVerbatim() {
            let comment = "<!-- <br> -->"
            let content = MarkdownContent("before \(comment)  after")
            guard case let .paragraph(inlines) = content.blocks.first else {
                return XCTFail("Expected an inline comment inside a paragraph")
            }
            XCTAssertTrue(inlines.contains(.html(comment)))
            var renderer = makeRenderer()
            renderer.render(inlines)
            let expected = AttributedString(
                "before \(comment)  after", attributes: attributes
            ).resolvingFonts()
            XCTAssertEqual(renderer.finish(), Text("") + Text(expected))
        }

        func testCustomFontsPreserveFontPropertiesPrecedenceAndStyleRestoration() throws {
            let customStyles = InlineTextStyles(
                code: FontFamilyVariant(.monospaced),
                emphasis: CustomFontStyle.clearingProperties,
                strong: CustomFontStyle.keepingProperties,
                strikethrough: StrikethroughStyle(.single),
                link: ForegroundColor(.blue)
            )
            let nodes: [InlineNode] = [
                .text("base "),
                .strong(children: [.text("properties win ")]),
                .emphasis(children: [
                    .text("direct font "),
                    .strong(children: [.text("nested direct ")]),
                    .link(destination: "guide", children: [.code("linked code ")]),
                    .text("restored direct ")
                ]),
                .text("restored base")
            ]
            // Compare with the previous whole-string resolution, including a direct
            // font overridden by properties and a custom style removing properties.
            var propertiesWin = attributes
            propertiesWin.font = .system(size: 29, weight: .heavy)
            var direct = attributes
            direct.fontProperties = nil
            direct.font = .system(size: 21, design: .serif)
            var nestedDirect = direct
            nestedDirect.font = .system(size: 29, weight: .heavy)
            var linkedCode = direct
            linkedCode.foregroundColor = .blue
            linkedCode.link = URL(string: "guide", relativeTo: baseURL)
            let fragments: [(String, AttributeContainer)] = [
                ("base ", attributes), ("properties win ", propertiesWin),
                ("direct font ", direct), ("nested direct ", nestedDirect),
                ("linked code ", linkedCode), ("restored direct ", direct),
                ("restored base", attributes)
            ]
            var renderer = TextInlineRenderer(
                baseURL: baseURL, textStyles: customStyles, images: [:],
                softBreakMode: .space, attributes: attributes
            )
            renderer.render(nodes)
            let actual = renderer.finish()
            var expected = AttributedString()
            for (text, attributes) in fragments {
                expected.append(AttributedString(text, attributes: attributes))
            }
            XCTAssertEqual(actual, Text("") + Text(expected.resolvingFonts()))
            try assertSamePixels(actual, legacyText(fragments))
            XCTAssertEqual(renderer.textChunkCount, 1)
        }

        private enum CustomFontStyle: TextStyle {
            case keepingProperties
            case clearingProperties

            func _collectAttributes(in attributes: inout AttributeContainer) {
                switch self {
                    case .keepingProperties:
                        attributes.font = .system(size: 29, weight: .heavy)
                    case .clearingProperties:
                        attributes.fontProperties = nil
                        attributes.font = .system(size: 21, design: .serif)
                }
            }
        }

        func testLoadedImagesSplitChunksAndKeepSurroundingTextOrder() throws {
            let image = Image(systemName: "star.fill")
            let data = RawImageData(source: "star", alt: "star")
            let nodes: [InlineNode] = [
                .text("before "), .image(source: "star", children: [.text("star")]),
                .strong(children: [.text(" middle ")]),
                .image(source: "missing", children: [.text("fallback")]),
                .image(source: "star", children: [.text("star")]), .text(" after")
            ]
            var renderer = makeRenderer(images: [data: image])
            renderer.render(nodes)
            let expected = legacyText([("before ", attributes)]) + Text(image)
                + legacyText([(" middle ", styledAttributes(weight: .bold)), ("fallback", attributes)])
                + Text(image) + legacyText([(" after", attributes)])
            try assertSamePixels(renderer.finish(), expected)
            XCTAssertEqual(renderer.textChunkCount, 3)
        }

        func testLoadedImageInsideLinkKeepsItsLink() throws {
            let image = Image(systemName: "star.fill")
            let data = RawImageData(source: "star", alt: "badge")
            let nodes: [InlineNode] = [
                .text("See "), .link(destination: "ci", children: [.image(source: "star", children: [.text("badge")])]),
                .text(" and "), .image(source: "star", children: [.text("badge")])
            ]
            var renderer = makeRenderer(images: [data: image])
            renderer.render(nodes)
            let actual = renderer.finish()
            let link = try XCTUnwrap(URL(string: "ci", relativeTo: baseURL))
            func chunk(_ string: String) -> Text {
                Text(AttributedString(string, attributes: attributes).resolvingFonts())
            }
            // The renderer joins its chunks as a balanced tree.
            let linkedImage = Text(image).customAttribute(InlineImageLink(url: link, label: "badge"))
            let expected = (Text("") + chunk("See ")) + (linkedImage + (chunk(" and ") + Text(image)))
            XCTAssertEqual(actual, expected, "Only the image inside the link carries the link")
            let unlinked = (Text("") + chunk("See ")) + (Text(image) + (chunk(" and ") + Text(image)))
            XCTAssertNotEqual(actual, unlinked)
        }

        private func makeRenderer(
            images: [RawImageData: Image] = [:],
            softBreakMode: SoftBreak.Mode = .space
        ) -> TextInlineRenderer {
            TextInlineRenderer(baseURL: baseURL, textStyles: styles, images: images, softBreakMode: softBreakMode, attributes: attributes)
        }

        private func styledAttributes(style: FontProperties.Style = .normal, weight: Font.Weight = .regular) -> AttributeContainer {
            var result = attributes
            result.fontProperties = FontProperties(style: style, weight: weight, size: 17)
            return result
        }

        private func legacyText(_ fragments: [(String, AttributeContainer)]) -> Text {
            fragments.reduce(Text("")) { result, fragment in
                result + Text(AttributedString(fragment.0, attributes: fragment.1).resolvingFonts())
            }
        }

        private func assertSamePixels(_ actual: Text, _ expected: Text, file: StaticString = #filePath, line: UInt = #line) throws {
            func render(_ text: Text) throws -> CGImage {
                let renderer = ImageRenderer(
                    content: text
                        .frame(width: 360, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .environment(\.colorScheme, .light)
                )
                renderer.scale = 1
                return try XCTUnwrap(renderer.cgImage, file: file, line: line)
            }
            let actualImage = try render(actual)
            let expectedImage = try render(expected)
            XCTAssertEqual(actualImage.width, expectedImage.width, file: file, line: line)
            XCTAssertEqual(actualImage.height, expectedImage.height, file: file, line: line)
            let actualData = try pixels(actualImage)
            let expectedData = try pixels(expectedImage)
            XCTAssertEqual(actualData, expectedData, file: file, line: line)
        }

        private func pixels(_ image: CGImage) throws -> Data {
            // Compare visible pixels, excluding ImageRenderer's backing-buffer padding.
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
#endif
