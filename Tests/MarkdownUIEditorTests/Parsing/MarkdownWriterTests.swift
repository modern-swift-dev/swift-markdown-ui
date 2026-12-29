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

    func testLinkTextThatStartsWithItsAddressIsKept() {
        assertKeepsHTML("[https://a.co\nmore words](https://a.co)\n")
        assertKeepsHTML("[https://a.co`x`](https://a.co)\n")
        assertKeepsHTML("[http://a b](<http://a b>)\n")
    }

    func testTouchingMarksKeepTheirRanges() {
        let marks: [([MarkdownInline]) -> MarkdownInline] = [MarkdownInline.emphasis, MarkdownInline.strong, MarkdownInline.strikethrough]
        for (first, mark) in marks.enumerated() {
            for (second, other) in marks.enumerated() where first != second {
                for (left, right) in [("a", "b"), ("Note:", "important"), ("old", "(new)"), ("(a)", "(b)")] {
                    assertRoundTrips([.paragraph([mark([.text(left)]), other([.text(right)])])])
                    assertRoundTrips([.paragraph([.text("x"), mark([.text(left)]), other([.text(right)]), .text("y")])])
                    assertRoundTrips([.paragraph([.text("x"), mark([.text(left), other([.text(right)])]), .text("y")])])
                    assertRoundTrips([.paragraph([.text("x"), mark([other([.text(left)]), .text(right)]), .text("y")])])
                }
            }
        }
    }

    func testLiteralTextThatLooksLikeMarkdownStaysText() {
        assertKeepsHTML("\\| a \\| b \\|\n\\| - \\| - \\|\n")
        assertKeepsHTML("> a||\n|-|-\n")
        assertKeepsHTML("a\n\\:-\n")
        assertKeepsHTML("www&#46;example.com and http&#58;//a.co\n")
        assertRoundTrips([.paragraph([.text("mail a@b.com now, or c.d+e@f-g.org")])])
        assertRoundTrips([.paragraph([.text("@name and a@b and &copy; and &#35;")])])
        XCTAssertEqual(MarkdownDocument(blocks: [.paragraph([.text("@name: a@b")])]).markdown, "@name: a@b\n")
    }

    func testAddressesThatAreNotEscapedStillBecomeLinks() {
        let document = MarkdownDocument(markdown: "a@b.com and c\\@d.com and \\\\@e")
        XCTAssertEqual(document.blocks, [
            .paragraph([.link(destination: "mailto:a@b.com", title: nil, children: [.text("a@b.com")]), .text(" and c@d.com and \\@e")])
        ])
    }

    func testCharacterReferencesInAddressesTitlesAndInfoAreKept() {
        assertKeepsHTML("[a](/x?a=1&amp;copy;=2)\n")
        assertKeepsHTML("[a](/x \"&amp;copy;\")\n")
        assertRoundTrips([.codeBlock(info: "a&amp;b", content: "x\n")])
        assertRoundTrips([.codeBlock(info: "a\\*b", content: "x\n")])
        XCTAssertEqual(MarkdownDocument(markdown: "[a](/x?a=1&lang=en)").markdown, "[a](/x?a=1&lang=en)\n")
    }

    func testCharactersWithCombiningMarksAreEscaped() {
        for mark in ["\u{338}", "\u{FE0F}", "\u{301}", "\u{E31}"] {
            for character in ["`", "*", "_", "[", "]", "<", ">", "\\", "#", "~", "!", "&", " ", "|"] {
                assertRoundTrips([.paragraph([.text(character + mark + "a " + character + mark)])])
                assertRoundTrips([.paragraph([.text("a"), .lineBreak, .text(character + mark + "b")])])
                assertRoundTrips([.paragraph([.code("a" + character + mark + "b")])])
                assertRoundTrips([.paragraph([.code(character + mark)])])
                assertRoundTrips([.paragraph([
                    .link(destination: "/" + character + mark, title: "t" + character + mark, children: [.text("a")])
                ])])
            }
            assertRoundTrips([.paragraph([.text("https:/\(mark)/a.co http:/" + "/\(mark)b.co &copy;\(mark) a@\(mark)b.co")])])
            assertRoundTrips([.paragraph([.link(destination: "https://a.co/>\(mark)", title: nil, children: [.text("https://a.co/>\(mark)")])])])
            assertRoundTrips([.codeBlock(info: "a`\(mark)", content: "```\(mark)\n~~~\(mark)\n")])
        }
    }

    func testLinesOfPunctuationThatAreNotATableStayAsTheyAre() {
        for text in [":::", "|", ":", "| |"] {
            XCTAssertEqual(MarkdownDocument(markdown: "::: tip\ntext\n\(text)\n").markdown, "::: tip\ntext\n\(text)\n")
        }
    }

    func testTitleThatEndsWithABackslashStaysInItsLink() {
        let document = MarkdownDocument(blocks: [.paragraph([
            .link(destination: "/u", title: "C:\\", children: [.text("d")]), .text(" and the \"other\" one (x \"y\")")
        ])])
        XCTAssertEqual(MarkdownDocument(markdown: document.markdown), document, document.markdown)
    }

    func testManyAtSignsAreWrittenQuickly() {
        let document = MarkdownDocument(blocks: [.paragraph([.text(String(repeating: "a@", count: 8000) + "b.co")])])
        let start = ContinuousClock.now
        let markdown = document.markdown
        XCTAssertLessThan(start.duration(to: .now), .seconds(2))
        XCTAssertEqual(MarkdownDocument(markdown: markdown), document)
    }

    func testSpacesAtTheEdgesOfLinesAreKept() {
        assertRoundTrips([.paragraph([.text("    code?")])])
        assertRoundTrips([.paragraph([.text("a"), .softBreak, .text("    - b")])])
        assertRoundTrips([.paragraph([.text("a "), .lineBreak, .text(" b")])])
        XCTAssertEqual(MarkdownDocument(blocks: [.paragraph([.text("a "), .lineBreak, .text("b ")])]).markdown, "a \\\nb\n")
    }

    func testSpacesAfterALineBreakAreKept() {
        for text in [" b", "    b", "\tb", "\u{A0} b", " *b"] {
            assertRoundTrips([.paragraph([.text("a"), .lineBreak, .text(text)])])
            assertRoundTrips([.paragraph([.text("a"), .softBreak, .text(text)])])
            assertRoundTrips([.paragraph([.strong([.text("a"), .lineBreak, .text(text)]), .text("c")])])
            assertRoundTrips([bullets([.paragraph([.code("a"), .lineBreak, .text(text)])])])
        }
    }

    func testCodeWithSpacesIsKept() {
        assertKeepsHTML("**bold `x `** t\n")
        assertKeepsHTML("a `  ` b\n", saves: 3)
        assertKeepsHTML("a ` ` b\n", saves: 3)
        assertKeepsHTML("``` ```\n", saves: 3)
    }

    func testUnusualLinkDestinationsAreKept() {
        assertKeepsHTML("[a](<> \"t\")\n")
        assertKeepsHTML("[a](/x&#10;y)\n")
        assertRoundTrips([.paragraph([.link(destination: "/a", title: "t\n\nu", children: [.text("x")])])])
        assertRoundTrips([.paragraph([.link(destination: " a b\\*(<c>)", title: nil, children: [.text("x")])])])
    }

    func testTableCellThatEndsWithABackslashStaysSeparate() {
        assertKeepsHTML("| Dir | OS |\n| - | - |\n| C:\\\\Temp\\\\ | Windows |\n")
        assertKeepsHTML("| Dir\\\\ | OS |\n| - | - |\n| a | b |\n")
    }

    func testLineBreaksInTableCellsStayInTheirRow() {
        let contents: [([MarkdownInline], [MarkdownInline])] = [
            ([.text("a"), .lineBreak, .text("b")], [.text("a"), .html("<br />"), .text("b")]),
            ([.text("a"), .softBreak, .text("b")], [.text("a b")]),
            ([.strong([.text("a"), .lineBreak, .text("b")])], [.strong([.text("a"), .html("<br />"), .text("b")])]),
            ([.code("a\nb")], [.code("a b")]),
            (
                [.image(source: "c", title: nil, children: [.text("a"), .lineBreak, .text("b")])],
                [.image(source: "c", title: nil, children: [.text("a"), .html("<br />"), .text("b")])]
            )
        ]
        for (content, expected) in contents {
            let markdown = MarkdownDocument(blocks: [table(alignments: [.none, .none], [[content, [.text("z")]]])]).markdown
            XCTAssertEqual(MarkdownDocument(markdown: markdown).blocks, [table(alignments: [.none, .none], [[expected, [.text("z")]]])], markdown)
        }
    }

    func testPipesWithCombiningMarksStayInTheirCell() {
        for mark in ["\u{338}", "\u{FE0F}", "\u{E31}"] {
            let text = "|\(mark)"
            let cells: [[MarkdownInline]] = [[.text(text)], [.code("a" + text)], [.link(destination: "/" + text, title: text, children: [.text("b")])]]
            let content = [[[.text("a")], [.text("b")], [.text("c")]], cells, [[.text("KEEP")], [.text("d")], [.text("e")]]]
            assertRoundTrips([table(alignments: [.none, .none, .none], content)])
        }
    }

    func testTableRowsOfDifferentLengthsKeepTheirCells() {
        let long = MarkdownDocument(blocks: [table(alignments: [.left], [[[.text("a")]], [[.text("b")], [.text("c")]]])])
        XCTAssertEqual(MarkdownDocument(markdown: long.markdown).blocks, [
            table(alignments: [.left, .none], [[[.text("a")], []], [[.text("b")], [.text("c")]]])
        ])
        let unaligned = MarkdownDocument(blocks: [table(alignments: [], [[[.text("a")]]])])
        XCTAssertEqual(MarkdownDocument(markdown: unaligned.markdown).blocks, [table(alignments: [.none], [[[.text("a")]]])])
        XCTAssertEqual(MarkdownDocument(blocks: [table(alignments: [], [[]])]).markdown, MarkdownDocument().markdown)
    }

    func testTextAfterANULCharacterIsKept() {
        let blocks: [MarkdownBlock] = [
            .paragraph([.text("a\0b"), .code("c\0d"), .link(destination: "e\0f", title: "g\0h", children: [.text("i")])]),
            .codeBlock(info: "j\0k", content: "l\0m\n"), .html("<div>n\0o\n")
        ]
        XCTAssertEqual(MarkdownDocument(blocks: blocks).markdown, """
        a\u{FFFD}b`c\u{FFFD}d`[i](e\u{FFFD}f "g\u{FFFD}h")

        ``` j\u{FFFD}k
        l\u{FFFD}m
        ```

        <div>n\u{FFFD}o

        """)
    }

    func testHeadingsWithLineBreaksInsideHTMLAndTitlesStayWhole() {
        assertRoundTrips([.heading(level: .one, content: [.text("a "), .html("<b\nc>"), .text(" d")])])
        assertRoundTrips([.paragraph([.text("p")]), .heading(level: .two, content: [.text("- a "), .html("<b\nc>")])])
        assertRoundTrips([.heading(level: .three, content: [.link(destination: "b", title: "x\ny", children: [.text("a")])])])
        XCTAssertEqual(MarkdownDocument(blocks: [.heading(level: .three, content: [.html("<b\nc>")])]).markdown, "### <b c>\n")
    }

    func testInlineHTMLAtTheStartOfALineStaysInItsParagraph() {
        assertKeepsHTML("a\n    <div>\nb\n")
    }

    func testBareAddressAtTheStartOfALineRoundTrips() {
        let document = MarkdownDocument(markdown: "https://a.co is the site\n")
        XCTAssertEqual(MarkdownDocument(markdown: document.markdown), document)
    }

    func testRandomInlinesRoundTrip() {
        let failures = (0 ..< 3000).compactMap { seed -> String? in
            var generator = RandomBlocks(seed: seed)
            let document = MarkdownDocument(blocks: [generator.paragraphOfInlines()])
            let markdown = document.markdown
            let reloaded = MarkdownDocument(markdown: markdown)
            guard reloaded == document, reloaded.markdown == markdown else {
                return "\(markdown.debugDescription)\n\(document.blocks)\n\(reloaded.blocks)"
            }
            return nil
        }
        XCTAssertNil(failures.min { $0.count < $1.count }, "\(failures.count) failures")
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

    /// Makes a table whose first row is the header.
    private func table(alignments: [MarkdownTableAlignment], _ rows: [[[MarkdownInline]]]) -> MarkdownBlock {
        let rows = rows.map { MarkdownTableRow(cells: $0.map(MarkdownTableCell.init)) }
        return .table(.init(alignments: alignments, header: rows[0], rows: Array(rows.dropFirst())))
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
        switch number(in: 0 ... (depth > 0 ? 10 : 6)) {
            case 0: .codeBlock(info: pick([nil, "swift", "a`b"]), content: pick(["", "x\n", "```\n~~~~\n", "  y\n\n\tz\n", "- a\n"]))
            case 1: .html(pick(["<div>\nx\n</div>\n", "<!-- c\n\nd -->\n", "<img src=\"a\">\n", "  <p>\n", "<!-- e --> f\n"]))
            case 2: .thematicBreak
            case 3: .heading(level: pick(MarkdownHeadingLevel.allCases), content: [.text(pick(["h", "- h", "1. h"]))])
            case 4: paragraph()
            case 5: paragraphOfInlines()
            case 6: table()
            case 7: .blockquote(blocks(depth: depth - 1))
            default: list(depth: depth)
        }
    }

    private mutating func table() -> MarkdownBlock {
        let columns = number(in: 1 ... 3)
        var rows = (0 ..< number(in: 2 ... 3)).map { _ in
            MarkdownTableRow(cells: (0 ..< columns).map { _ in
                .init(content: number(in: 0 ... 5) == 0 ? [] : trimmingEnd(inlines(depth: 2, in: .init(isInCell: true))))
            })
        }
        return .table(.init(
            alignments: (0 ..< columns).map { _ in pick([.none, .left, .center, .right]) },
            header: rows.removeFirst(),
            rows: rows
        ))
    }

    /// Spaces at the end show nothing, so they aren't written.
    private func trimmingEnd(_ content: [MarkdownInline]) -> [MarkdownInline] {
        guard case let .text(text)? = content.last else {
            return content
        }
        let trimmed = text.replacing(/[ \t]+$/, with: "")
        return content.dropLast() + [.text(trimmed.isEmpty ? "t" : trimmed)]
    }

    /// A paragraph or heading whose content is already in the form the editor normalizes to.
    mutating func paragraphOfInlines() -> MarkdownBlock {
        var content: [MarkdownInline] = []
        for line in 0 ..< number(in: 1 ... 3) {
            if line > 0 {
                content.append(pick([.softBreak, .lineBreak]))
            }
            content += inlines(depth: 3, in: .init(startsParagraph: line == 0))
        }
        content = trimmingEnd(content)
        guard content.contains(where: { $0 == .softBreak || $0 == .lineBreak }) || number(in: 0 ... 3) > 0 else {
            return .heading(level: pick([.one, .two]), content: content)
        }
        return .paragraph(content)
    }

    private struct Enclosing {
        var startsParagraph = false
        var isInLink = false
        var isInCell = false
        var marks: Set<Int> = []
    }

    private mutating func inlines(depth: Int, in enclosing: Enclosing) -> [MarkdownInline] {
        var result: [MarkdownInline] = []
        var previousKind = -1
        for index in 0 ..< number(in: 1 ... 4) {
            var kind = number(in: 0 ... 7)
            let isFirst = index == 0 && enclosing.startsParagraph
            // Neighbours of the same kind would merge, and a line that starts with HTML can be an HTML block.
            while kind == previousKind || enclosing.marks.contains(kind) || (kind >= 3 && kind <= 6 && depth == 0)
                || (kind == 6 && enclosing.isInLink) || (kind == 2 && isFirst) {
                kind = number(in: 0 ... 7)
            }
            previousKind = kind
            var inner = enclosing
            inner.startsParagraph = false
            switch kind {
                case 0: result.append(.text(text(trimmed: !enclosing.marks.isEmpty)))
                case 1: result.append(.code(pick(["x", " ", "`", "a`b", " y ", "z ", "|", "``", "&amp;", "\\"])))
                case 2: result.append(.html(pick(["<b>", "<br />", "<!-- x -->", "</div>", enclosing.isInCell ? "<i>" : "<a\nb>"])))
                case 3,
                     4,
                     5:
                    inner.marks.insert(kind)
                    let children = inlines(depth: depth - 1, in: inner)
                    result.append(kind == 3 ? .emphasis(children) : kind == 4 ? .strong(children) : .strikethrough(children))
                case 6:
                    inner.isInLink = true
                    let destination = destination()
                    let children = number(in: 0 ... 4) == 0 ? [.text(destination.isEmpty ? "e" : destination)] : inlines(depth: depth - 1, in: inner)
                    result.append(.link(destination: destination, title: title(), children: children))
                default:
                    result.append(.image(source: destination(), title: title(), children: [.text(text(trimmed: false))]))
            }
        }
        return result
    }

    private mutating func text(trimmed: Bool) -> String {
        let pieces = [
            "a", "b c", " d ", "*", "_", "~", "`", "|", "&", "&amp;", "&copy;", "\\", "!", "^", "https://a.co", "www.b.co", "c@d.co",
            "1.", "-", "#", "中", "“", "(x)", "\u{A0}", "é.", "<", ">", "[x]", ":-", "=", "+ ", "    f", "\tg", "mailto:"
        ]
        let text = (0 ..< number(in: 1 ... 3)).map { _ in pick(pieces) }.joined()
        guard trimmed else {
            return text
        }
        let result = text.trimmingCharacters(in: .whitespaces)
        return result.isEmpty ? "t" : result
    }

    private mutating func destination() -> String {
        pick(["", "/a", "https://a.co", "b c", "/x?a&copy;=1", "<d>", "e(f", " g\\*h ", "mailto:a@b.co", "i\nj", "`k`|"])
    }

    private mutating func title() -> String? {
        pick([nil, nil, "t", "\"q\"", "&copy; \\*", "u\n\nv", " w "])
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
