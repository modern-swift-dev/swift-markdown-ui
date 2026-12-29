import cmark_gfm
import MarkdownUICore
import MarkdownUIEditor
import XCTest

final class MarkdownWriterTests: XCTestCase {
    func testCodeBlockInTightItemStaysACodeBlock() {
        assertKeepsHTML("1. Run this:\n   ```\n   rm -rf build\n   ```\n2. Next\n")
        assertKeepsHTML("- [ ] a\n  ```\n  xyz\n  ```\n")
    }

    func testHTMLInOrderedItemDoesNotDriftOverRepeatedSaves() {
        assertKeepsHTML("1. <img src=\"a.png\">\n2. b\n", saves: 6)
        assertKeepsHTML("1. <details>\n   x\n   </details>\n2. b\n", saves: 6)
        assertKeepsHTML("-\n    <div>\n  x\n  </div>\n", saves: 6)
    }

    func testBlockAfterNestedListStaysInItsItem() {
        assertKeepsHTML("- - a\n\n  para\n")
        assertKeepsHTML("1. - a\n\n   para\n2. z\n")
        assertKeepsHTML("- - a\n\n  ```\n  code\n  ```\n- z\n")
    }

    func testQuoteStaysWholeAfterCodeOrHTML() {
        assertKeepsHTML("> run:\n>\n> ```\n> make\n> ```\n>\n> done\n")
        assertKeepsHTML("> <details>\n> <summary>s</summary>\n>\n> body\n>\n> </details>\n")
    }

    func testAdjacentCodeBlocksStaySeparate() {
        assertKeepsHTML("```\nabc\n```\n\n```\ndef\n```\n")
    }

    func testThematicBreakInTightItemDoesNotMakeAHeading() {
        assertKeepsHTML("- a\n  ***\n  b\n")
        assertKeepsHTML("- ***\n- * ___\n")
    }

    func testEmptyParagraphAfterAListKeepsTheNextBlockOutOfTheList() {
        let code = MarkdownBlock.codeBlock(info: nil, content: "code here\n")
        let withCode = MarkdownDocument(blocks: [bullets([.paragraph([.text("a")])]), .paragraph([]), code])
        XCTAssertTrue(MarkdownDocument(markdown: withCode.markdown).blocks.contains(code), withCode.markdown)
        let lists = MarkdownDocument(blocks: [
            bullets([.paragraph([.text("a")])]), .paragraph([]),
            .list(.init(kind: .unordered, isTight: true, items: [.init(taskState: .checked, blocks: [.paragraph([.text("b")])])]))
        ])
        XCTAssertEqual(MarkdownDocument(markdown: lists.markdown).blocks.count, 2, lists.markdown)
    }

    func testListNumbersStayWithinNineDigits() {
        assertKeepsHTML("999999999. a\n1. b\n")
        for start in [Int.max, Int.min] {
            let document = MarkdownDocument(blocks: [
                .list(.init(kind: .ordered(start: start), isTight: true, items: [.init(blocks: [.paragraph([.text("a")])])]))
            ])
            guard case .list = MarkdownDocument(markdown: document.markdown).blocks.first else {
                return XCTFail(document.markdown)
            }
        }
    }

    func testFenceIsLongerThanAnyRunItsCodeContains() {
        assertKeepsHTML("~~~~ a`b\nx\n~~~\ny\n~~~~\n")
        assertKeepsHTML("~~~~\n```\n~~~\n~~~~\n")
        assertRoundTrips([.codeBlock(info: nil, content: ""), .codeBlock(info: nil, content: "\n\n"), .codeBlock(info: "a", content: "  b\n")])
    }

    func testBlankLinesInCodeHaveNoSpaces() {
        let code = MarkdownBlock.codeBlock(info: nil, content: "a\n\nb\n")
        XCTAssertEqual(
            MarkdownDocument(blocks: [bullets([code, .paragraph([.text("c")])], tight: false), .blockquote([code])]).markdown,
            "  - ```\n    a\n\n    b\n    ```\n    \n    c\n\n> ```\n> a\n>\n> b\n> ```\n"
        )
    }

    func testTightItemWithTwoParagraphsBecomesLoose() {
        assertRoundTrips([bullets([.paragraph([.text("a")]), .paragraph([.text("b")])])])
    }

    func testNeighbouringListsStaySeparateWithoutAComment() {
        for source in ["- a\n\n1. b\n", "- a\n\n* b\n\n- c\n", "1. a\n\n1) b\n", "- - a\n  * b\n"] {
            assertKeepsHTML(source)
            XCTAssertFalse(MarkdownDocument(markdown: source).markdown.contains("<!--"), source)
        }
    }

    func testListSeparatorsWrittenByEarlierVersionsAreStillRemoved() {
        let document = MarkdownDocument(markdown: "  - a\n\n<!-- end list -->\n\n  - b\n")
        XCTAssertEqual(document.blocks.count, 2)
        XCTAssertFalse(document.markdown.contains("<!--"), document.markdown)
    }

    func testTaskItemStartingWithAnotherBlockKeepsIt() {
        for block in [
            MarkdownBlock.codeBlock(info: "sh", content: "make\n"),
            .heading(level: .one, content: [.text("h")]),
            .blockquote([.paragraph([.text("q")])]),
            bullets([.paragraph([.text("n")])])
        ] {
            assertRoundTrips([.list(.init(kind: .unordered, isTight: true, items: [.init(taskState: .checked, blocks: [block])]))])
        }
    }

    func testRandomBlocksRoundTrip() {
        let failures = (0 ..< 3000).compactMap { seed -> String? in
            var generator = RandomBlocks(seed: seed)
            let document = MarkdownDocument(blocks: generator.blocks(depth: 3))
            let markdown = document.markdown
            let reloaded = MarkdownDocument(markdown: markdown)
            guard reloaded == document, reloaded.markdown == markdown else {
                return "\(markdown.debugDescription)\n\(document.blocks)\n\(reloaded.blocks)"
            }
            return nil
        }
        XCTAssertNil(failures.min { $0.count < $1.count }, "\(failures.count) failures")
    }

    /// Renders through cmark-gfm with the editor's own parser setup.
    private func html(_ markdown: String) -> String {
        MarkdownCMark.withDocument(markdown) { document in
            guard let buffer = cmark_render_html(document, CMARK_OPT_UNSAFE, nil) else {
                return ""
            }
            defer { free(buffer) }
            return String(cString: buffer)
        } ?? ""
    }

    /// Loading and saving a file must not change what it renders.
    private func assertKeepsHTML(_ source: String, saves: Int = 1, line: UInt = #line) {
        var saved = source
        for _ in 0 ..< saves {
            saved = MarkdownDocument(markdown: saved).markdown
        }
        XCTAssertEqual(html(saved), html(source), "\(source.debugDescription) was saved as \(saved.debugDescription)", line: line)
    }

    private func assertRoundTrips(_ blocks: [MarkdownBlock], line: UInt = #line) {
        let document = MarkdownDocument(blocks: blocks)
        XCTAssertEqual(MarkdownDocument(markdown: document.markdown), document, "saved as \(document.markdown.debugDescription)", line: line)
    }

    private func bullets(_ items: [MarkdownBlock]..., tight: Bool = true) -> MarkdownBlock {
        .list(.init(kind: .unordered, isTight: tight, items: items.map { .init(blocks: $0) }))
    }
}

/// Generates documents that Markdown can represent exactly.
private struct RandomBlocks {
    private var state: UInt64

    init(seed: Int) {
        state = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 &+ 1
    }

    mutating func blocks(depth: Int, count: ClosedRange<Int> = 1 ... 4) -> [MarkdownBlock] {
        (0 ..< number(in: count)).map { _ in block(depth: depth) }
    }

    private mutating func number(in range: ClosedRange<Int>) -> Int {
        // SplitMix64
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        value ^= value >> 31
        return range.lowerBound + Int(value % UInt64(range.count))
    }

    private mutating func pick<Value>(_ values: [Value]) -> Value {
        values[number(in: 0 ... values.count - 1)]
    }

    private mutating func block(depth: Int) -> MarkdownBlock {
        switch number(in: 0 ... (depth > 0 ? 9 : 5)) {
            case 0: .codeBlock(info: pick([nil, "swift", "a`b"]), content: pick(["", "x\n", "```\n~~~~\n", "  y\n\n\tz\n", "- a\n"]))
            case 1: .html(pick(["<div>\nx\n</div>\n", "<!-- c\n\nd -->\n", "<img src=\"a\">\n", "  <p>\n", "<!-- e --> f\n"]))
            case 2: .thematicBreak
            case 3: .heading(level: pick(MarkdownHeadingLevel.allCases), content: [.text(pick(["h", "- h", "1. h"]))])
            case 4,
                 5: paragraph()
            case 6: .blockquote(blocks(depth: depth - 1))
            default: list(depth: depth)
        }
    }

    private mutating func paragraph() -> MarkdownBlock {
        .paragraph(pick([
            [.text("p")], [.text("p"), .softBreak, .text("q")], [.text("a"), .lineBreak, .text("b")],
            [.text("- p"), .softBreak, .text("1. q")], [.text("="), .softBreak, .text("-")], [.text("[x] p")]
        ]))
    }

    private mutating func list(depth: Int) -> MarkdownBlock {
        var items: [MarkdownListItem] = []
        for _ in 0 ..< number(in: 1 ... 3) {
            let blocks = number(in: 0 ... 5) == 0 ? [.paragraph([])] : blocks(depth: depth - 1, count: 1 ... 3)
            items.append(.init(taskState: pick([nil, nil, .checked, .unchecked]), blocks: blocks))
        }
        // Only a blank line makes a list loose, and cmark ignores the ones after headings and rules.
        let blankLines = (0 ..< items.count).contains { index in
            let isLast = index == items.count - 1
            return (isLast ? items[index].blocks.dropLast() : items[index].blocks[...]).contains(where: \.countsBlankLines)
        }
        let needsBlankLines = items.contains { $0.blocks.count > 1 }
        let isTight = !blankLines || (!needsBlankLines && number(in: 0 ... 1) == 0)
        return .list(.init(kind: pick([.unordered, .ordered(start: 1), .ordered(start: 7)]), isTight: isTight, items: items))
    }
}

private extension MarkdownBlock {
    var countsBlankLines: Bool {
        switch self {
            case .heading,
                 .thematicBreak: false
            case let .list(list): list.items.last?.blocks.last?.countsBlankLines ?? false
            default: true
        }
    }
}
