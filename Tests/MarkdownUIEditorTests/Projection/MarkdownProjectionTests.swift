import Foundation
@testable import MarkdownUIEditor
import XCTest

#if canImport(UIKit)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

@MainActor final class MarkdownProjectionTests: XCTestCase {
    func testALinkOpensItsEncodedAddressAndKeepsItsDestination() {
        let destination = "https://example.com/a%20b/é"
        let projection = MarkdownProjectionBuilder().build(document: MarkdownDocument(blocks: [
            .paragraph([.link(destination: destination, title: nil, children: [.text("link")])])
        ]))
        let offset = (projection.attributedString.string as NSString).range(of: "link").location
        let attributes = projection.attributedString.attributes(at: offset, effectiveRange: nil)
        XCTAssertEqual(attributes[.link] as? String, "https://example.com/a%20b/%C3%A9")
        XCTAssertEqual(attributes[.markdownEditorLinkDestination] as? String, destination)
    }

    func testPlainTextMappingRoundTripsUTF16() {
        let text = "ASCII e\u{301} 👩‍👩‍👧‍👦 אבג"
        let projection = MarkdownProjectionBuilder().build(
            document: MarkdownDocument(blocks: [.paragraph([.text(text)])])
        )

        XCTAssertEqual(projection.string, text + "\n")
        XCTAssertEqual(projection.source, text + "\n")
        for offset in 0 ... (projection.string as NSString).length {
            let anchor = projection.index.sourceAnchor(atProjectionUTF16Offset: offset)
            XCTAssertEqual(anchor?.utf16Offset, offset, "projection UTF-16 offset \(offset)")
            XCTAssertEqual(anchor.flatMap(projection.index.projectionUTF16Offset), offset)
        }
    }

    func testSourceIndexBuildSkipsNativeTextAndPreservesMappings() {
        let document = MarkdownDocument(markdown: "**text** ![alt](image.png)\n\n> | Header |\n> | --- |\n> | cell |\n\n- [x] task")
        let native = MarkdownProjectionBuilder().build(document: document)
        let metadata = MarkdownProjectionBuilder().build(document: document, output: .sourceIndex)
        XCTAssertEqual(metadata.attributedString.length, 0)
        XCTAssertEqual(metadata.index.projectionUTF16Length, native.index.projectionUTF16Length)
        XCTAssertEqual(metadata.index.units.map(\.segments), native.index.units.map(\.segments))
        XCTAssertEqual(metadata.source, native.source)
    }

    func testLongPlainTextUsesOneMappingRun() {
        let value = String(repeating: "text e\u{301} 👩‍👩‍👧‍👦 ", count: 1000)
        let projection = MarkdownProjectionBuilder().build(document: MarkdownDocument(blocks: [.paragraph([.text(value)])]))
        let segments = projection.index.units.flatMap(\.segments)
        XCTAssertEqual(segments.count, 2, "One text run and the terminating newline")
        XCTAssertEqual(segments.first?.projectionRange.length, value.utf16.count)
        XCTAssertEqual(segments.first?.sourceRange.length, value.utf16.count)
        XCTAssertEqual(projection.string, value + "\n")
    }

    func testManyLeavesKeepIndependentMappingSegments() {
        let values = (0 ..< 1000).map { "Paragraph \($0) 😀" }
        let document = MarkdownDocument(blocks: values.map { .paragraph([.text($0)]) })
        let projection = MarkdownProjectionBuilder().build(document: document)
        let units = projection.index.units
        XCTAssertEqual(units.count, values.count)
        var offset = 0
        for (unit, value) in zip(units, values) {
            let length = value.utf16.count
            XCTAssertEqual(unit.segments.count, 2)
            XCTAssertEqual(unit.segments.first?.projectionRange, ProjectionUTF16Range(location: offset, length: length))
            XCTAssertEqual(unit.segments.last?.sourceRange, SourceUTF16Range(location: offset + length, length: 1))
            XCTAssertEqual(projection.index.sourceAnchor(atProjectionUTF16Offset: offset)?.utf16Offset, offset)
            offset += length + 1
        }
        XCTAssertEqual(projection.index.projectionUTF16Length, offset)
        XCTAssertEqual(projection.index.sourceUTF16Length, offset)
    }

    func testBatchedTextPreservesEscapeAffinitiesAndUTF16Boundaries() {
        let projection = MarkdownProjectionBuilder().build(document: MarkdownDocument(blocks: [.paragraph([.text("ab😀*cd")])]))
        XCTAssertEqual(projection.string, "ab😀*cd\n")
        XCTAssertEqual(projection.source, "ab😀\\*cd\n")
        XCTAssertEqual(projection.index.units[0].segments.count, 4)
        for offset in 0 ... 8 {
            XCTAssertEqual(
                projection.index.sourceAnchor(atProjectionUTF16Offset: offset, affinity: .downstream)?.utf16Offset,
                offset + (offset >= 4 ? 1 : 0)
            )
            XCTAssertEqual(
                projection.index.sourceAnchor(atProjectionUTF16Offset: offset, affinity: .upstream)?.utf16Offset,
                offset + (offset > 4 ? 1 : 0)
            )
        }
        for offset in 0 ... 9 {
            for affinity in [SourceAnchor.Affinity.upstream, .downstream] {
                XCTAssertEqual(
                    projection.index.projectionUTF16Offset(for: SourceAnchor(utf16Offset: offset, affinity: affinity)),
                    offset - (offset >= 5 ? 1 : 0)
                )
            }
        }
    }

    func testBatchedTextKeepsLiteralObjectMappingSeparate() {
        let projection = MarkdownProjectionBuilder().build(document: MarkdownDocument(blocks: [.paragraph([.text("before\u{fffc}after")])]))
        XCTAssertEqual(projection.index.units[0].segments.map(\.kind), [.text, .objectReplacement, .text, .text])
    }

    func testInactiveRichInlineHidesDelimiters() {
        let document = MarkdownDocument(blocks: [
            .paragraph([
                .strong([.text("bold")]),
                .text(" and "),
                .emphasis([.text("italic")]),
                .text(" "),
                .strikethrough([.text("strike")]),
                .text(" "),
                .code("code"),
                .text(" "),
                .link(destination: "/target", title: "title", children: [.text("link")])
            ])
        ])
        let projection = MarkdownProjectionBuilder().build(document: document)

        XCTAssertEqual(projection.string, "bold and italic strike code link\n")
        XCTAssertEqual(projection.source, "**bold** and *italic* ~~strike~~ `code` [link](/target \"title\")\n")

        let boldProjectionOffset = (projection.string as NSString).range(of: "bold").location + 2
        let boldSourceOffset = (projection.source as NSString).range(of: "bold").location + 2
        let anchor = projection.index.sourceAnchor(atProjectionUTF16Offset: boldProjectionOffset)
        XCTAssertEqual(anchor?.utf16Offset, boldSourceOffset)
        XCTAssertEqual(anchor.flatMap(projection.index.projectionUTF16Offset), boldProjectionOffset)
    }

    func testTextPunctuationIsEscapedWithoutChangingProjection() {
        let projection = MarkdownProjectionBuilder().build(
            document: MarkdownDocument(blocks: [.paragraph([.text("# [literal] *text*")])])
        )

        XCTAssertEqual(projection.string, "# [literal] *text*\n")
        XCTAssertEqual(projection.source, "\\# \\[literal\\] \\*text\\*\n")
        XCTAssertEqual(MarkdownDocument(markdown: projection.source).blocks, [
            .paragraph([.text("# [literal] *text*")])
        ])
    }

    func testProjectionCarriesSemanticAttributesWithoutVisibleDelimiters() throws {
        let projection = MarkdownProjectionBuilder().build(
            document: MarkdownDocument(blocks: [
                .paragraph([.strong([.emphasis([.text("bold")])])])
            ])
        )

        XCTAssertEqual(projection.string, "bold\n")
        XCTAssertEqual(projection.source, "**_bold_**\n")
        let attributes = projection.attributedString.attributes(at: 1, effectiveRange: nil)
        XCTAssertTrue(try XCTUnwrap(attributes[.markdownEditorStrong] as? Bool))
        XCTAssertTrue(try XCTUnwrap(attributes[.markdownEditorEmphasis] as? Bool))
    }

    func testNestedQuoteAndListPrefixesAreSerializedAndHidden() {
        let document = MarkdownDocument(blocks: [
            .blockquote([
                .list(
                    MarkdownList(
                        kind: .unordered,
                        isTight: true,
                        items: [MarkdownListItem(blocks: [.paragraph([.text("value")])])]
                    )
                )
            ])
        ])
        let inactive = MarkdownProjectionBuilder().build(document: document)
        XCTAssertEqual(inactive.source, document.markdown)
        XCTAssertEqual(inactive.string, "value\n")

        XCTAssertFalse(inactive.string.contains(">"))
        XCTAssertFalse(inactive.string.contains("- "))
        let paragraphStyle = inactive.attributedString.attribute(
            .paragraphStyle,
            at: 0,
            effectiveRange: nil
        ) as? NSParagraphStyle
        XCTAssertEqual(paragraphStyle?.textLists.count, 1)
        XCTAssertGreaterThan(paragraphStyle?.headIndent ?? 0, 0)
    }

    func testOrderedListParagraphStylesShareListAndStartingNumber() throws {
        let document = MarkdownDocument(blocks: [
            .list(MarkdownList(
                kind: .ordered(start: 4),
                isTight: true,
                items: [
                    MarkdownListItem(blocks: [.paragraph([.text("first")])]),
                    MarkdownListItem(blocks: [.paragraph([.text("second")])]),
                    MarkdownListItem(blocks: [.paragraph([.text("third")])])
                ]
            ))
        ])
        let projection = MarkdownProjectionBuilder().build(document: document)

        let textLists = projection.index.units.compactMap { unit -> NSTextList? in
            let style = projection.attributedString.attribute(
                .paragraphStyle,
                at: unit.projectionRange.location,
                effectiveRange: nil
            ) as? NSParagraphStyle
            return style?.textLists.first
        }
        let firstTextList = try XCTUnwrap(textLists.first)

        XCTAssertEqual(textLists.map(\.startingItemNumber), [4, 4, 4])
        XCTAssertTrue(textLists.allSatisfy { $0 === firstTextList })
        XCTAssertEqual((1 ... 3).map { firstTextList.marker(forItemNumber: $0) }, ["1.", "2.", "3."])
        XCTAssertEqual(firstTextList.marker(forItemNumber: 4), "4.")
    }

    func testListItemsShowOneMarkerEach() {
        // Code read from Markdown ends with an empty line.
        let cases: [(source: String, expected: [String])] = [
            ("1. one\n   soft\n\n   second\n2. two", ["1. one", "soft", "second", "2. two"]),
            ("1. one\\\n   hard\n2. two\n3. three", ["1. one", "hard", "2. two", "3. three"]),
            ("- ```\n  l1\n\n  l2\n  ```\n- b", ["\u{2022} l1", "", "l2", "", "\u{2022} b"]),
            ("- a\n\n  ```\n  l1\n  l2\n  ```", ["\u{2022} a", "l1", "l2", ""]),
            ("- > q1\n  > soft\n  >\n  > q2", ["\u{2022} q1", "soft", "q2"]),
            ("- a\n\n  # Title", ["\u{2022} a", "Title"])
        ]
        for (source, expected) in cases {
            XCTAssertEqual(markers(source), expected, source)
        }
    }

    func testNumberingContinuesAfterOtherContentInAnItem() {
        let cases: [(source: String, expected: [String])] = [
            ("1. one\n   1. sub\n2. two", ["1. one", "1. sub", "2. two"]),
            ("4. one\n   - sub\n     - deep\n5. two\n   1. sub\n6. three", ["4. one", "\u{2022} sub", "\u{2022} deep", "5. two", "1. sub", "6. three"]),
            ("1. one\n   1. sub\n\n      more\n   2. sub\n\n   tail\n2. two\n3. three", ["1. one", "1. sub", "more", "2. sub", "tail", "2. two", "3. three"]),
            ("4. a\n5. b\n   7. c\n   8. d\n      2. e\n      3. f\n   9. g\n6. h", ["4. a", "5. b", "7. c", "8. d", "2. e", "3. f", "9. g", "6. h"]),
            ("1. a\n2. b\n\n1) c\n2) d", ["1. a", "2. b", "1. c", "2. d"]),
            ("1. - sub\n2. two", ["1. \u{2002}\u{2022} sub", "2. two"]),
            ("1. one\n2. [ ] task\n3. three", ["1. one", "task", "3. three"]),
            ("> 1. one\n>    1. sub\n> 2. two", ["1. one", "1. sub", "2. two"]),
            ("99. a\n100. b\n101. c\n     - d\n102. e", ["99. a", "100. b", "101. c", "\u{2022} d", "102. e"]),
            ("9. a\n10. # T\n11. b", ["9. a", "10. T", "11. b"])
        ]
        for (source, expected) in cases {
            XCTAssertEqual(markers(source), expected, source)
        }
    }

    func testAnItemThatStartsWithANestedOneShowsBothMarkers() {
        let bullet = "\u{2002}\u{2022}"
        let cases: [(source: String, expected: [String])] = [
            ("1. - a\n2. - b\n3. d", ["1. \(bullet) a", "2. \(bullet) b", "3. d"]),
            ("1. - a\n   - b\n\n   c\n2. d", ["1. \(bullet) a", "\u{2022} b", "c", "2. d"]),
            ("- 4. a\n  5. b\n- c", ["\u{2022} \u{2002}4. a", "5. b", "\u{2022} c"]),
            ("7. - 1. a\n     2. b\n   - c", ["7. \(bullet) \u{2002}1. a", "2. b", "\u{2022} c"]),
            ("1. > - a\n   > - b", ["1. \(bullet) a", "\u{2022} b"]),
            ("1. - [ ] a\n   - [x] b\n2. c", ["1. a", "b", "2. c"])
        ]
        for (source, expected) in cases {
            XCTAssertEqual(markers(source), expected, source)
        }
    }

    func testAnItemThatStartsWithANestedOneLinesUpWithTheNextNestedItem() {
        for size in [13, 17, 28, 53] as [CGFloat] {
            for marker in ["1.", "10.", "1000.", "-"] {
                for (nested, next) in [("-", "-"), ("9.", "10."), ("- [ ]", "- [ ]"), ("> -", "> -")] {
                    for letter in ["a", "\u{5d0}"] {
                        let indent = String(repeating: " ", count: marker.count + 1)
                        let markdown = "\(marker) \(nested) \(letter)\n\(indent)\(next) \(letter)\n\n\(indent)\(letter)\n"
                        let starts = lineStarts(markdown, theme: theme(size: size))
                        XCTAssertEqual(starts.count, 3, markdown)
                        XCTAssertEqual(starts[1], starts[0], accuracy: 0.5, "\(markdown) \(size) \(starts)")
                        XCTAssertLessThan(starts[2], starts[0], "\(markdown) \(size) \(starts)")
                    }
                }
            }
        }
    }

    func testEachListLevelIsIndented() throws {
        for source in ["- a\n  - b\n    - c", "1. a\n   1. b\n      1. c", "- [ ] a\n  - [ ] b\n    - [ ] c", "- a\n  - [ ] b\n    1. c", "- [ ] a\n  - b\n    - [ ] c"] {
            let text = MarkdownProjectionBuilder().build(document: MarkdownDocument(markdown: source)).attributedString
            let indents = try [0, 2, 4].map { offset in
                try XCTUnwrap(text.attribute(.paragraphStyle, at: offset, effectiveRange: nil) as? NSParagraphStyle).headIndent
            }
            XCTAssertLessThan(indents[0], indents[1], source)
            XCTAssertLessThan(indents[1], indents[2], source)
        }
    }

    func testFurtherLinesOfAnItemLineUpWithItsText() throws {
        for source in ["- one\n  two\n\n  three", "- [ ] one\n  two\n\n  three", "- x\n  - one\n    two\n\n    three"] {
            let text = MarkdownProjectionBuilder().build(document: MarkdownDocument(markdown: source)).attributedString
            let styles = try ["one", "two", "three"].map { line in
                try XCTUnwrap(text.attribute(.paragraphStyle, at: (text.string as NSString).range(of: line).location, effectiveRange: nil) as? NSParagraphStyle)
            }
            XCTAssertEqual(styles[1].firstLineHeadIndent, styles[0].headIndent, source)
            XCTAssertEqual(styles[2].firstLineHeadIndent, styles[0].headIndent, source)
            XCTAssertEqual(styles[2].headIndent, styles[0].headIndent, source)
        }
    }

    func testItemsLineUpBesideTheWidestMarkerOfTheirList() {
        for size in [13, 17, 28, 53] as [CGFloat] {
            for (first, second) in [("1.", "2."), ("9.", "10."), ("99.", "100."), ("99999.", "100000."), ("-", "-")] {
                for letter in ["a", "\u{5d0}"] {
                    let indent = String(repeating: " ", count: second.count + 1)
                    let markdown = "\(first) \(letter)\n\(second) \(letter)\n\(indent)\(letter)\n\n\(indent)> \(letter)\n\n\(indent)- \(letter)\n"
                    let starts = lineStarts(markdown, theme: theme(size: size))
                    XCTAssertEqual(starts.count, 5, markdown)
                    let message = "\(second) \(letter) \(size) \(starts)"
                    // Both items and the second line of the last one.
                    XCTAssertEqual(starts[1], starts[0], accuracy: 0.5, message)
                    XCTAssertEqual(starts[2], starts[0], accuracy: 0.5, message)
                    // The quote and the nested item.
                    XCTAssertGreaterThan(starts[3], starts[0], message)
                    XCTAssertGreaterThan(starts[4], starts[0], message)
                }
            }
        }
    }

    func testAnItemWithALargerFirstLineLinesUpWithItsText() {
        for source in ["10. # Title\n\n    text\n    1. nested", "10. `code` text\\\n    text\n    1. nested"] {
            let starts = lineStarts(source, theme: theme(size: 13, largeSize: 40))
            XCTAssertEqual(starts.count, 3, source)
            XCTAssertEqual(starts[1], starts[0], accuracy: 0.5, "\(source) \(starts)")
            XCTAssertGreaterThan(starts[2], starts[0], "\(source) \(starts)")
        }
    }

    func testItemsLineUpBesideTheWideMarkerOfAHeading() {
        for source in ["1000. # Title\n1001. b", "9. b\n10. # Title", "9. b\n10. > # Title", "9. b\n10. ```\n    code\n    ```"] {
            let starts = lineStarts(source, theme: theme(size: 13, largeSize: 40))
            XCTAssertEqual(starts[1], starts[0], accuracy: 0.5, "\(source) \(starts)")
        }
    }

    /// A theme with large headings and code.
    private func theme(size: CGFloat, largeSize: CGFloat = 40) -> MarkdownEditorTheme {
        #if canImport(UIKit)
            let body = UIFont.systemFont(ofSize: size), large = UIFont.systemFont(ofSize: largeSize)
        #else
            let body = NSFont.systemFont(ofSize: size), large = NSFont.systemFont(ofSize: largeSize)
        #endif
        return MarkdownEditorTheme(
            bodyAttributes: [.font: body],
            headingAttributes: Dictionary(uniqueKeysWithValues: MarkdownHeadingLevel.allCases.map { ($0, [.font: large]) }),
            codeAttributes: [.font: large],
            sourceAttributes: [.font: body],
            linkAttributes: [:],
            objectPlaceholderAttributes: [.font: body]
        )
    }

    /// How far the text of each line is from the edge it starts at.
    private func lineStarts(_ markdown: String, theme: MarkdownEditorTheme) -> [CGFloat] {
        let width: CGFloat = 1000
        let content = NSTextContentStorage(), manager = NSTextLayoutManager()
        content.addTextLayoutManager(manager)
        manager.textContainer = NSTextContainer(size: CGSize(width: width, height: 0))
        content.attributedString = MarkdownProjectionBuilder().build(document: MarkdownDocument(markdown: markdown), theme: theme).attributedString
        var starts: [CGFloat] = []
        manager.enumerateTextLayoutFragments(from: manager.documentRange.location, options: .ensuresLayout) { fragment in
            manager.enumerateTextSegments(in: fragment.rangeInElement, type: .standard) { _, rect, _, _ in
                let isRightToLeft = (fragment.textElement as? NSTextParagraph)?.attributedString.string.contains("\u{5d0}") == true
                starts.append(isRightToLeft ? width - rect.maxX : rect.minX)
                return false
            }
            return true
        }
        return starts
    }

    /// Each line of the projection after the marker TextKit draws for it.
    private func markers(_ markdown: String) -> [String] {
        ProjectionComparison.drawnLines(of: MarkdownProjectionBuilder().build(document: MarkdownDocument(markdown: markdown)).attributedString)
    }

    func testRepeatedStylesShareResolvedAttributes() throws {
        let document = MarkdownDocument(markdown: """
        **one** *two*

        > **three** *four*

        - item one
        - item two
        """)
        let projection = MarkdownProjectionBuilder().build(document: document)
        let text = projection.attributedString
        func value(_ key: NSAttributedString.Key, at needle: String) throws -> AnyObject {
            let range = (projection.string as NSString).range(of: needle)
            XCTAssertNotEqual(range.location, NSNotFound, needle)
            return try XCTUnwrap(text.attribute(key, at: range.location, effectiveRange: nil) as AnyObject?)
        }

        XCTAssertTrue(try value(.font, at: "one") === value(.font, at: "three"))
        XCTAssertTrue(try value(.font, at: "two") === value(.font, at: "four"))
        XCTAssertFalse(try value(.font, at: "one") === value(.font, at: "two"))
        XCTAssertTrue(try value(.paragraphStyle, at: "item one") === value(.paragraphStyle, at: "item two"))
    }

    func testBlocksProjectTheSameInsideAndOutsideTheirDocument() {
        let document = ProjectionComparison.richDocument
        let projection = MarkdownProjectionBuilder().build(document: document, theme: .docC)

        for (index, block) in document.blocks.enumerated() {
            let units = projection.index.units.filter { $0.path.components.first == .block(index) }
            guard let first = units.first, let last = units.last else {
                continue
            }
            let range = NSRange(
                location: first.projectionRange.location,
                length: last.projectionRange.upperBound - first.projectionRange.location
            )
            let fragment = projection.attributedString.attributedSubstring(from: range)
            let alone = MarkdownProjectionBuilder().build(document: MarkdownDocument(blocks: [block]), theme: .docC).attributedString
            let expected = ProjectionComparison.runs(of: alone)
            let actual = ProjectionComparison.runs(of: fragment)
            XCTAssertEqual(actual.map(\.range), expected.map(\.range), "block \(index)")
            for (actual, expected) in zip(actual, expected) {
                XCTAssertEqual(actual.attributes, expected.attributes, "block \(index) at \(actual.range)")
            }
        }
    }

    func testCheckedTaskStrikethroughIsPresentationOnly() {
        let document = MarkdownDocument(markdown: "- [x] done **bold** `code`\n- [ ] pending ~~deleted~~")
        let projection = MarkdownProjectionBuilder().build(document: document)
        for text in ["done", "bold", "code", "deleted"] {
            let range = (projection.string as NSString).range(of: text)
            XCTAssertEqual(projection.attributedString.attribute(.strikethroughStyle, at: range.location, effectiveRange: nil) as? Int, NSUnderlineStyle.single.rawValue)
        }
        let pending = (projection.string as NSString).range(of: "pending")
        XCTAssertNil(projection.attributedString.attribute(.strikethroughStyle, at: pending.location, effectiveRange: nil))
        let done = (projection.string as NSString).range(of: "done")
        XCTAssertEqual(MarkdownAttributedInlineDecoder.decode(projection.attributedString.attributedSubstring(from: done)), [.text("done")])
        XCTAssertFalse(projection.source.contains("~~done"))
    }

    func testAttributedNormalizationPreservesStylesAroundCodeAndDropsNativeOnlyStyles() {
        let attributes: [NSAttributedString.Key: Any] = [
            .markdownEditorCode: true,
            .markdownEditorStrong: true,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .foregroundColor: "red"
        ]
        let attributed = NSAttributedString(string: "code", attributes: attributes)

        XCTAssertEqual(MarkdownAttributedInlineDecoder.decode(attributed), [.strong([.code("code")])])
    }

    func testCodeAndHTMLKeepEnclosingLinksAndStylesWhenDecodingEditedParagraph() {
        for source in [
            "[`code`](/target) tail",
            "**`code`** tail",
            "*`code`* tail",
            "~~`code`~~ tail",
            "[**`code`**](/target \"Title\") tail",
            "[<kbd>HTML</kbd>](/target) tail"
        ] {
            let document = MarkdownDocument(markdown: source)
            let projection = MarkdownProjectionBuilder().build(document: document)
            let content = NSMutableAttributedString(attributedString: projection.attributedString.attributedSubstring(
                from: NSRange(location: 0, length: projection.attributedString.length - 1)
            ))
            content.append(NSAttributedString(string: "!"))
            let decoded = MarkdownDocument(blocks: [.paragraph(MarkdownAttributedInlineDecoder.decode(content))])
            XCTAssertEqual(decoded, MarkdownDocument(markdown: source + "!"), source)
            XCTAssertEqual(MarkdownDocument(markdown: decoded.markdown), decoded, source)
        }
    }

    func testHardLineBreakSurvivesRichProjectionDecoding() throws {
        let document = MarkdownDocument(blocks: [
            .paragraph([.text("before"), .lineBreak, .text("after")])
        ])
        let projection = MarkdownProjectionBuilder().build(document: document)
        let lineBreakOffset = (projection.string as NSString).range(of: "\n").location

        XCTAssertTrue(try XCTUnwrap(
            projection.attributedString.attribute(
                .markdownEditorHardBreak,
                at: lineBreakOffset,
                effectiveRange: nil
            ) as? Bool
        ))
        XCTAssertEqual(
            MarkdownAttributedInlineDecoder.decode(
                projection.attributedString.attributedSubstring(
                    from: NSRange(location: 0, length: projection.string.utf16.count - 1)
                )
            ),
            [.text("before"), .lineBreak, .text("after")]
        )
    }

    func testEveryBlockAndInlineKindProjects() {
        let inlineContent: [MarkdownInline] = [
            .text("text"), .softBreak, .lineBreak, .code("code"), .html("<b>x</b>"),
            .emphasis([.text("em")]), .strong([.text("strong")]),
            .strikethrough([.text("strike")]),
            .link(destination: "/link", title: nil, children: [.text("link")]),
            .image(source: "/image.png", title: "image", children: [.text("alt")])
        ]
        let table = MarkdownTable(
            alignments: [.left, .right],
            header: MarkdownTableRow(cells: [
                MarkdownTableCell(content: [.text("A")]),
                MarkdownTableCell(content: [.text("B")])
            ]),
            rows: [MarkdownTableRow(cells: [
                MarkdownTableCell(content: [.text("1")]),
                MarkdownTableCell(content: [.text("2")])
            ])]
        )
        let document = MarkdownDocument(blocks: [
            .blockquote([.paragraph([.text("quote")])]),
            .list(MarkdownList(
                kind: .ordered(start: 3),
                isTight: false,
                items: [MarkdownListItem(taskState: .checked, blocks: [.paragraph([.text("task")])])]
            )),
            .codeBlock(info: "swift", content: "let x = 1"),
            .html("<div>block</div>"),
            .paragraph(inlineContent),
            .heading(level: .three, content: [.text("Heading")]),
            .table(table),
            .thematicBreak
        ])

        let projection = MarkdownProjectionBuilder().build(document: document)
        XCTAssertEqual(projection.index.units.count, 8)
        XCTAssertEqual(
            projection.index.units.map(\.kind),
            [.paragraph, .paragraph, .codeBlock, .htmlBlock, .paragraph, .heading(.three), .table, .thematicBreak]
        )
        XCTAssertTrue(projection.string.contains("quote"))
        XCTAssertTrue(projection.string.contains("\u{fffc}"))
        XCTAssertEqual(projection.source, document.markdown)
        XCTAssertTrue(projection.source.contains("let x = 1"))
    }

    func testImagesTablesAndThematicBreaksUseOneUTF16ObjectUnit() {
        let table = MarkdownTable(
            alignments: [.none],
            header: MarkdownTableRow(cells: [MarkdownTableCell(content: [.text("H")])]),
            rows: []
        )
        let document = MarkdownDocument(blocks: [
            .paragraph([.image(source: "/image", title: nil, children: [.text("alt")])]),
            .table(table),
            .thematicBreak
        ])
        let projection = MarkdownProjectionBuilder().build(document: document)
        let objects = projection.index.units.flatMap(\.segments).filter { $0.kind == .objectReplacement }

        XCTAssertEqual(objects.count, 3)
        XCTAssertTrue(objects.allSatisfy { $0.projectionRange.length == 1 })
        for object in objects {
            XCTAssertEqual((projection.string as NSString).substring(with: object.projectionRange.nsRange), "\u{fffc}")
        }

        let tableAttachment = projection.attributedString.attribute(
            .attachment,
            at: objects[1].projectionRange.location,
            effectiveRange: nil
        )
        let imageAttachment = projection.attributedString.attribute(
            .attachment,
            at: objects[0].projectionRange.location,
            effectiveRange: nil
        )
        XCTAssertTrue(imageAttachment is MarkdownImageAttachment)
        XCTAssertTrue(tableAttachment is MarkdownTableAttachment)
        XCTAssertEqual(
            projection.attributedString.attribute(
                .markdownEditorObjectKind,
                at: objects[0].projectionRange.location,
                effectiveRange: nil
            ) as? String,
            "image"
        )
    }

    func testReplacingChangedBlocksMatchesAFreshProjection() {
        let blocks = ProjectionComparison.richDocument.blocks
        let emptyList = MarkdownBlock.list(MarkdownList(kind: .unordered, isTight: true, items: []))
        let paragraph = MarkdownBlock.paragraph([.text("inserted")])
        var variants: [(String, [MarkdownBlock])] = [
            ("unchanged", blocks),
            ("insert first", [paragraph] + blocks),
            ("append", blocks + [paragraph]),
            ("remove first", Array(blocks.dropFirst())),
            ("remove last", Array(blocks.dropLast())),
            ("replace all", [paragraph]),
            ("empty", []),
            ("insert empty list", [emptyList] + blocks),
            ("reverse", Array(blocks.reversed()))
        ]
        for index in blocks.indices {
            var inserted = blocks
            inserted.insert(paragraph, at: index)
            var removed = blocks
            removed.remove(at: index)
            var replaced = blocks
            replaced[index] = paragraph
            var split = blocks
            split.insert(blocks[index], at: index)
            variants += [
                ("insert at \(index)", inserted),
                ("remove \(index)", removed),
                ("replace \(index)", replaced),
                ("duplicate \(index)", split)
            ]
        }
        let withEmptyList = [emptyList, paragraph, emptyList]
        variants += [
            ("remove empty list", Array(withEmptyList.dropFirst())),
            ("replace empty list", [paragraph, paragraph, emptyList])
        ]

        for (name, variant) in variants {
            let new = MarkdownDocument(blocks: variant)
            let (text, index) = spliced(from: ProjectionComparison.richDocument, to: new)
            ProjectionComparison.assertEquivalent(
                text,
                index,
                to: MarkdownProjectionBuilder().build(document: new, theme: .docC),
                name
            )
        }
        let (text, index) = spliced(from: MarkdownDocument(blocks: withEmptyList), to: MarkdownDocument(blocks: [paragraph]))
        ProjectionComparison.assertEquivalent(
            text,
            index,
            to: MarkdownProjectionBuilder().build(document: MarkdownDocument(blocks: [paragraph]), theme: .docC),
            "remove around empty lists"
        )
    }

    func testChangedBlocksRenderNativelyTypedBlocksAgain() throws {
        let document = MarkdownDocument(blocks: [
            .paragraph([.text("typed")]),
            .paragraph([.text("middle")]),
            .heading(level: .one, content: [.text("tail")])
        ])
        var projection = MarkdownProjectionBuilder().build(document: document)
        let storage = NSTextStorage(attributedString: projection.attributedString)
        let typed = try XCTUnwrap(projection.index.units.first)
        storage.replaceCharacters(in: NSRange(location: 1, length: 0), with: "!")
        XCTAssertTrue(projection.reconcileRichLeaf(
            at: typed.path,
            textStorage: storage,
            projectionLength: typed.projectionRange.length + 1
        ))

        var updated = document
        updated.blocks[0] = .paragraph([.text("t!yped")])
        updated.blocks.insert(.paragraph([.text("new")]), at: 2)
        XCTAssertEqual(projection.changedBlocks(in: updated), [
            ChangedBlocks(old: 0 ..< 1, new: 0 ..< 1),
            ChangedBlocks(old: 2 ..< 2, new: 2 ..< 3)
        ])
        // A forced block matches any block, so the insertion moves after it.
        XCTAssertEqual(projection.changedBlocks(in: updated, forcing: 2), [
            ChangedBlocks(old: 0 ..< 1, new: 0 ..< 1),
            ChangedBlocks(old: 2 ..< 3, new: 2 ..< 3),
            ChangedBlocks(old: 3 ..< 3, new: 3 ..< 4)
        ])

        // Spans of later blocks include the typed character before it is rendered again.
        let span = projection.index.blockSpan(2 ..< 3)
        let tail = try XCTUnwrap(projection.index.units.last)
        XCTAssertEqual(span.projection, tail.projectionRange)
        XCTAssertEqual(span.source, tail.sourceRange)
        XCTAssertEqual(span.units, 2 ..< 3)
    }

    func testReplaceFirstUnitWithPositiveDeltas() throws {
        try assertUnitReplacement(
            at: 0,
            projectionLengthChange: 3,
            sourceLengthChange: 5
        )
    }

    func testReplaceMiddleUnitWithNegativeDeltas() throws {
        try assertUnitReplacement(
            at: 2,
            projectionLengthChange: -2,
            sourceLengthChange: -1
        )
    }

    func testReplaceLastUnitWithZeroDeltas() throws {
        try assertUnitReplacement(
            at: 4,
            projectionLengthChange: 0,
            sourceLengthChange: 0
        )
    }

    func testRepeatedReplacementKeepsDeltasRelativeToFullBuild() {
        let projection = makeReplacementProjection()
        let originalUnits = projection.index.units
        let originalProjectionLength = projection.index.projectionUTF16Length
        let originalSourceLength = projection.index.sourceUTF16Length
        let activeUnit = originalUnits[2]
        var index = projection.index

        XCTAssertTrue(index.replaceUnit(
            at: activeUnit.path,
            projectionLength: activeUnit.projectionRange.length + 7,
            sourceLength: activeUnit.sourceRange.length + 5
        ))
        XCTAssertTrue(index.replaceUnit(
            at: activeUnit.path,
            projectionLength: activeUnit.projectionRange.length - 2,
            sourceLength: activeUnit.sourceRange.length - 1
        ))

        XCTAssertEqual(index.projectionUTF16Length, originalProjectionLength - 2)
        XCTAssertEqual(index.sourceUTF16Length, originalSourceLength - 1)
        XCTAssertEqual(
            index.units[3].projectionRange.location,
            originalUnits[3].projectionRange.location - 2
        )
        XCTAssertEqual(
            index.units[3].sourceRange.location,
            originalUnits[3].sourceRange.location - 1
        )
    }

    func testVisibleUnitStartsApplyDeltasWithoutReturningMappingSegments() {
        var index = makeReplacementProjection().index
        let originalUnits = index.units
        let first = originalUnits[0]
        XCTAssertTrue(index.replaceUnit(
            at: first.path,
            projectionLength: first.projectionRange.length + 7,
            sourceLength: first.sourceRange.length + 11
        ))
        let visibleStart = originalUnits[2].projectionRange.location + 7
        let visibleEnd = originalUnits[4].projectionRange.location + 7
        XCTAssertEqual(
            index.unitStartOffsets(in: ProjectionUTF16Range(
                location: visibleStart, length: visibleEnd - visibleStart
            )),
            [visibleStart, originalUnits[3].projectionRange.location + 7]
        )
        XCTAssertEqual(index.unitStartOffsets(in: ProjectionUTF16Range(location: 0, length: 0)), [])
        XCTAssertEqual(index.unitStartOffsets(in: ProjectionUTF16Range(
            location: index.projectionUTF16Length, length: 10
        )), [])
        XCTAssertEqual(index.unitStartOffsets(in: ProjectionUTF16Range(
            location: visibleStart + 1, length: 1
        )), [])
    }

    func testTargetedUnitLookupsMatchFullMaterializationAcrossEdits() {
        var index = makeReplacementProjection().index
        let paths = index.units.map(\.path)
        let edits: [(unit: Int, projectionChange: Int, sourceChange: Int)] = [
            (2, 5, 7), (2, -3, -1), (0, 4, 2), (4, -2, -2), (1, 0, 3)
        ]

        assertTargetedLookupsMatchMaterializedUnits(index)
        for edit in edits {
            let unit = index.units[edit.unit]
            XCTAssertTrue(index.replaceUnit(
                at: unit.path,
                projectionLength: unit.projectionRange.length + edit.projectionChange,
                sourceLength: unit.sourceRange.length + edit.sourceChange
            ))
            assertTargetedLookupsMatchMaterializedUnits(index)
        }
        let span = index.blockSpan(1 ..< 3)
        let fragment = MarkdownProjectionBuilder().build(
            blocks: 1 ..< 3,
            of: Self.replacementDocument,
            projectionOrigin: span.projection.location,
            sourceOrigin: span.source.location,
            theme: .basic,
            baseURL: nil,
            imageProvider: nil,
            callbacks: MarkdownProjectionBuilder.Callbacks()
        )
        index.replaceBlocks(
            span,
            with: fragment.units,
            projectionLength: fragment.projectionLength,
            sourceLength: fragment.sourceLength,
            blockDelta: 0
        )
        assertTargetedLookupsMatchMaterializedUnits(index)
        XCTAssertEqual(index.units.map(\.path), paths)
    }

    func testReplaceFirstUnitPerformance() throws {
        try measureUnitReplacement(at: 0)
    }

    func testReplaceMiddleUnitPerformance() throws {
        try measureUnitReplacement(at: Self.performanceUnitCount / 2)
    }

    func testReplaceLastUnitPerformance() throws {
        try measureUnitReplacement(at: Self.performanceUnitCount - 1)
    }

    func testInvalidAnchorsReturnNil() {
        let projection = MarkdownProjectionBuilder().build(
            document: MarkdownDocument(blocks: [.paragraph([.text("text")])])
        )

        XCTAssertNil(projection.index.sourceAnchor(atProjectionUTF16Offset: -1))
        XCTAssertNil(projection.index.sourceAnchor(atProjectionUTF16Offset: 100))
        XCTAssertNil(projection.index.projectionUTF16Offset(for: SourceAnchor(utf16Offset: -1)))
        XCTAssertNil(projection.index.projectionUTF16Offset(for: SourceAnchor(utf16Offset: 100)))
    }

    private static let performanceUnitCount = 5000

    private func assertUnitReplacement(
        at replacedIndex: Int,
        projectionLengthChange: Int,
        sourceLengthChange: Int,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let projection = makeReplacementProjection()
        let originalUnits = projection.index.units
        let originalProjectionLength = projection.index.projectionUTF16Length
        let originalSourceLength = projection.index.sourceUTF16Length
        let original = originalUnits[replacedIndex]
        let replacementProjectionLength = original.projectionRange.length + projectionLengthChange
        let replacementSourceLength = original.sourceRange.length + sourceLengthChange
        var expectedUnits = originalUnits
        let expectedProjectionRange = ProjectionUTF16Range(
            location: original.projectionRange.location,
            length: replacementProjectionLength
        )
        let expectedSourceRange = SourceUTF16Range(
            location: original.sourceRange.location,
            length: replacementSourceLength
        )
        expectedUnits[replacedIndex] = ProjectionUnit(
            id: original.id,
            path: original.path,
            kind: original.kind,
            projectionRange: expectedProjectionRange,
            sourceRange: expectedSourceRange,
            segments: [OffsetMapSegment(
                projectionRange: expectedProjectionRange,
                sourceRange: expectedSourceRange,
                kind: .text
            )]
        )
        if replacedIndex + 1 < expectedUnits.count {
            for unitIndex in (replacedIndex + 1) ..< expectedUnits.count {
                expectedUnits[unitIndex].projectionRange.location += projectionLengthChange
                expectedUnits[unitIndex].sourceRange.location += sourceLengthChange
                for segmentIndex in expectedUnits[unitIndex].segments.indices {
                    expectedUnits[unitIndex].segments[segmentIndex].projectionRange.location += projectionLengthChange
                    expectedUnits[unitIndex].segments[segmentIndex].sourceRange.location += sourceLengthChange
                }
            }
        }
        let expectedIndex = ProjectionIndex(
            units: expectedUnits,
            projectionUTF16Length: originalProjectionLength + projectionLengthChange,
            sourceUTF16Length: originalSourceLength + sourceLengthChange
        )
        var index = projection.index

        XCTAssertTrue(
            index.replaceUnit(
                at: original.path,
                projectionLength: replacementProjectionLength,
                sourceLength: replacementSourceLength
            ),
            file: file,
            line: line
        )

        XCTAssertEqual(index.projectionUTF16Length, expectedIndex.projectionUTF16Length, file: file, line: line)
        XCTAssertEqual(index.sourceUTF16Length, expectedIndex.sourceUTF16Length, file: file, line: line)
        XCTAssertEqual(index.units, expectedIndex.units, file: file, line: line)

        for unit in expectedUnits {
            XCTAssertEqual(index.unit(at: unit.path), unit, file: file, line: line)
            XCTAssertEqual(
                index.sourceRange(forProjectionRange: unit.projectionRange),
                expectedIndex.sourceRange(forProjectionRange: unit.projectionRange),
                file: file,
                line: line
            )
            XCTAssertEqual(
                index.sourceRange(
                    forProjectionRange: unit.projectionRange,
                    includingBoundaryMarkup: true
                ),
                expectedIndex.sourceRange(
                    forProjectionRange: unit.projectionRange,
                    includingBoundaryMarkup: true
                ),
                file: file,
                line: line
            )
        }

        let affinities: [SourceAnchor.Affinity] = [.upstream, .downstream]
        for offset in 0 ... expectedIndex.projectionUTF16Length {
            XCTAssertEqual(
                index.unit(atProjectionUTF16Offset: offset),
                expectedIndex.unit(atProjectionUTF16Offset: offset),
                file: file,
                line: line
            )
            for affinity in affinities {
                XCTAssertEqual(
                    index.sourceAnchor(atProjectionUTF16Offset: offset, affinity: affinity),
                    expectedIndex.sourceAnchor(atProjectionUTF16Offset: offset, affinity: affinity),
                    file: file,
                    line: line
                )
            }
        }
        for offset in 0 ... expectedIndex.sourceUTF16Length {
            for affinity in affinities {
                let anchor = SourceAnchor(utf16Offset: offset, affinity: affinity)
                XCTAssertEqual(
                    index.projectionUTF16Offset(for: anchor),
                    expectedIndex.projectionUTF16Offset(for: anchor),
                    file: file,
                    line: line
                )
            }
        }
    }

    private func assertTargetedLookupsMatchMaterializedUnits(
        _ index: ProjectionIndex,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let units = index.units
        for (position, unit) in units.enumerated() {
            XCTAssertEqual(index.unit(at: unit.path), unit, file: file, line: line)
            XCTAssertEqual(
                index.unit(after: unit.path),
                units.indices.contains(position + 1) ? units[position + 1] : nil,
                file: file,
                line: line
            )
        }
        for location in 0 ... index.projectionUTF16Length {
            for length in 0 ... index.projectionUTF16Length - location {
                let range = ProjectionUTF16Range(location: location, length: length)
                XCTAssertEqual(
                    index.units(intersecting: range),
                    units.filter { NSIntersectionRange($0.projectionRange.nsRange, range.nsRange).length > 0 },
                    "range \(location)..<\(range.upperBound)",
                    file: file,
                    line: line
                )
            }
        }
    }

    /// Replaces the text and units of changed blocks the way an editing session does.
    private func spliced(
        from old: MarkdownDocument,
        to new: MarkdownDocument
    ) -> (text: NSAttributedString, index: ProjectionIndex) {
        let builder = MarkdownProjectionBuilder()
        let projection = builder.build(document: old, theme: .docC)
        let text = NSMutableAttributedString(attributedString: projection.attributedString)
        var index = projection.index
        var blockDelta = 0
        for change in projection.changedBlocks(in: new) {
            let span = index.blockSpan(change.old.lowerBound + blockDelta ..< change.old.upperBound + blockDelta)
            let fragment = builder.build(
                blocks: change.new,
                of: new,
                projectionOrigin: span.projection.location,
                sourceOrigin: span.source.location,
                theme: .docC,
                baseURL: nil,
                imageProvider: nil,
                callbacks: MarkdownProjectionBuilder.Callbacks()
            )
            text.replaceCharacters(in: span.projection.nsRange, with: fragment.attributedString)
            index.replaceBlocks(
                span,
                with: fragment.units,
                projectionLength: fragment.projectionLength,
                sourceLength: fragment.sourceLength,
                blockDelta: change.new.count - change.old.count
            )
            blockDelta += change.new.count - change.old.count
        }
        return (text, index)
    }

    private static let replacementDocument = MarkdownDocument(blocks: [
        .paragraph([.strong([.text("first")]), .text(" tail")]),
        .heading(level: .two, content: [.emphasis([.text("second")])]),
        .paragraph([
            .text("before "),
            .link(destination: "/target", title: "title", children: [.text("middle")]),
            .text(" after")
        ]),
        .paragraph([.strikethrough([.text("fourth")]), .text(" tail")]),
        .codeBlock(info: "swift", content: "let value = 5")
    ])

    private func makeReplacementProjection() -> DocumentProjection {
        MarkdownProjectionBuilder().build(document: Self.replacementDocument)
    }

    private func measureUnitReplacement(at unitIndex: Int) throws {
        let document = MarkdownDocument(
            blocks: (0 ..< Self.performanceUnitCount).map { index in
                .paragraph([.text("unit \(index)")])
            }
        )
        var index = MarkdownProjectionBuilder().build(document: document).index
        let unit = index.units[unitIndex]
        let projectionLength = unit.projectionRange.length
        let sourceLength = unit.sourceRange.length

        measure {
            for iteration in 0 ..< 10000 {
                let lengthChange = iteration.isMultiple(of: 2) ? 1 : 0
                _ = index.replaceUnit(
                    at: unit.path,
                    projectionLength: projectionLength + lengthChange,
                    sourceLength: sourceLength + lengthChange
                )
            }
        }

        XCTAssertEqual(index.unit(at: unit.path)?.projectionRange.length, projectionLength)
        XCTAssertEqual(index.unit(at: unit.path)?.sourceRange.length, sourceLength)
    }
}
