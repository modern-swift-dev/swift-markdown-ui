@testable import MarkdownUI
import XCTest

final class MarkdownWriterTests: XCTestCase {
    func testTightItemsKeepEveryBlock() {
        for source in [
            "1. run:\n   ```\n   make\n   ```\n2. next",
            "- a\n  ```\n  code\n  ```",
            "- a\n  > one\n  >\n  > two\n- b",
            "- a\n  ***\n- b",
            "- a\n  <!-- c -->\n  b",
            "- - # h\n  after",
            "- - a\n  * b"
        ] {
            assertRoundTrips(source)
        }
    }

    func testOrdinaryItemsAfterTaskItemsStaySiblings() {
        assertRoundTrips("- [x] done\n- ordinary")
        assertRoundTrips("- [ ] a\n- b\n- [x] c")
    }

    func testNeighbouringListsStaySeparateWithoutAComment() {
        for source in ["- a\n\n1. b", "- a\n\n* b", "- a\n\n* b\n\n- c", "- a\n\n```\ncode\n```"] {
            assertRoundTrips(source)
        }
    }

    func testListNumbersStayWithinNineDigits() {
        assertRoundTrips("999999999. a\n1. b")
        assertRoundTrips(MarkdownContent { NumberedList(start: 1_000_000_000) { "a"; "b" } })
        assertRoundTrips(MarkdownContent { NumberedList(start: -3) { "a" } })
        let overflowing = MarkdownContent { NumberedList(start: .max) { "a"; "b" } }
        XCTAssertFalse(overflowing.renderPlainText().contains("0.  b"), overflowing.renderPlainText())
    }

    func testWhitespaceInCodeHTMLAndLeadingBreaksIsKept() {
        assertRoundTrips("` `")
        assertRoundTrips("1. <div>\n   x\n   </div>")
        assertRoundTrips("\\\na")
    }

    func testBuiltTightItemsKeepEveryBlock() {
        assertRoundTrips(MarkdownContent { NumberedList { ListItem { "Run:"; CodeBlock { "make test" } } } })
        assertRoundTrips(MarkdownContent { BulletedList { ListItem { "a"; ThematicBreak() } } })
        assertRoundTrips(MarkdownContent { BulletedList { ListItem { Blockquote { "q" }; "p" } } })
        assertRoundTrips(MarkdownContent { BulletedList { ListItem { "p"; NumberedList(start: 2) { "two" } } } })
        assertRoundTrips(MarkdownContent { BulletedList { ListItem { "a"; NumberedList(start: 5) { "b" } } } })
        assertRoundTrips(MarkdownContent { BulletedList { ListItem { BulletedList { "n" }; "after" } } })
        assertRoundTrips(MarkdownContent { BulletedList { ListItem { TextTable([1]) { TextTableColumn(title: "n") { "\($0)" } }; "p" } } })
        assertRoundTrips(MarkdownContent { TaskList { TaskListItem { Blockquote { "q" }; Blockquote { "r" } } } })
    }

    func testTaskItemsStartingWithOtherBlocksKeepThem() {
        assertRoundTrips(MarkdownContent { TaskList { TaskListItem { CodeBlock(language: "sh") { "make test" } } } })
        assertRoundTrips(MarkdownContent { TaskList { TaskListItem { Heading { "h" } } } })
        assertRoundTrips(MarkdownContent { TaskList { TaskListItem { Blockquote { "q" } } } })
        assertRoundTrips(MarkdownContent { TaskList { TaskListItem { BulletedList { "n" } } } })
    }

    func testCodeBlocksStaySeparateAndKeepTheirContent() {
        assertRoundTrips(MarkdownContent { CodeBlock { "brew update" }; CodeBlock { "brew upgrade" } })
        assertRoundTrips(MarkdownContent { CodeBlock(language: "a`b") { "~~~\nx\n~~~" } })
        XCTAssertEqual(
            MarkdownContent(MarkdownContent { CodeBlock(language: "a\nb") { "x" } }.renderMarkdown()).blocks,
            MarkdownContent { CodeBlock(language: "a\nb") { "x\n" } }.blocks
        )
    }

    func testLinkTextThatStartsWithItsAddressIsKept() throws {
        let url = try XCTUnwrap(URL(string: "https://e.com/x.png"))
        assertRoundTrips("[https://a.com*docs*](https://a.com)")
        assertRoundTrips("[`https://a.com`](https://a.com)")
        assertRoundTrips("[<https://a.com>](https://b.com)")
        assertRoundTrips("[![Puppy](https://e.com/x.png)](https://e.com/x.png)")
        assertRoundTrips(MarkdownContent { Paragraph { InlineLink(destination: url) { InlineImage("Puppy", source: url) } } })
        assertRoundTrips(MarkdownContent { Paragraph { InlineLink(destination: url) { "https://e.com/x.png"; Strong("new") } } })
    }

    func testLiteralTextThatLooksLikeMarkdownStaysText() {
        for source in ["foo\n\\| - |", "www\\.example.com", "&#32;- a", "&#32;&#32;&#32;&#32;a", "- | a | b |\n| - | - |"] {
            assertRoundTrips(source)
        }
        assertRoundTrips(MarkdownContent { Paragraph { "see https://example.com now" } })
        assertRoundTrips(MarkdownContent { Paragraph { "mail a@b.com now" } })
        assertRoundTrips(MarkdownContent { Paragraph { "&"; "copy;" } })
        assertRoundTrips(MarkdownContent { Paragraph { "|a|b|"; SoftBreak(); "|---|---|" } })
        assertRoundTrips(MarkdownContent { Paragraph { "    indented" } })
    }

    func testLinkDestinationsAndTitlesAreKept() {
        for source in ["[a](?x=1&amp;copy;=2)", "[a](b \"&amp;copy;\")", "[a](<> \"t\")", "[a](<b c>)", "http://a.co>"] {
            assertRoundTrips(source)
        }
    }

    func testStyledTextKeepsItsExactRange() {
        for source in ["*a*_b_", "**a**__b__", "*&nbsp;*", "**a __b__ c**", "*a _b_ c*", "***a** b*", "***a***", "**_a_**", "a**b**c", "中**文**字"] {
            assertRoundTrips(source)
        }
        XCTAssertEqual(MarkdownContent("中**文**字").renderMarkdown(), "中**文**字")
        XCTAssertEqual(MarkdownContent("***a***").renderMarkdown(), "***a***")
        assertRoundTrips(MarkdownContent { Paragraph { Strong("Note:"); "text" } })
        assertRoundTrips(MarkdownContent { Paragraph { Strong("Note: "); "read this" } })
        assertRoundTrips(MarkdownContent { Paragraph { Strikethrough("old "); "new" } })
        assertRoundTrips(MarkdownContent { Paragraph { Emphasis("a"); Emphasis("b") } })
        XCTAssertEqual(MarkdownContent { Paragraph { "a"; Strong(""); Emphasis("") } }.renderMarkdown(), "a")
    }

    func testRepeatedLineBreaksStayInTheirParagraph() {
        assertRoundTrips(MarkdownContent { Paragraph { "a"; LineBreak(); LineBreak(); "b" } })
        assertRoundTrips(MarkdownContent { Paragraph { "a  "; SoftBreak(); "b" } })
        assertRoundTrips("<b>\\\na")
        XCTAssertEqual(MarkdownContent { Paragraph { "a"; LineBreak() } }.renderMarkdown(), "a")
        XCTAssertEqual(
            MarkdownContent { Paragraph { "a"; Emphasis { LineBreak(); Emphasis("b"); "c"; LineBreak() }; "d" } }.renderMarkdown(),
            "a  \n*_b_&#99;*  \nd"
        )
        XCTAssertEqual(MarkdownContent("\\\na\n===").renderMarkdown(), "# a")
    }

    func testCodeSpansAreKept() {
        assertRoundTrips(MarkdownContent { Paragraph { Code("a"); Code("b") } })
        assertRoundTrips(MarkdownContent { Paragraph { Code(" ") } })
        XCTAssertEqual(MarkdownContent(MarkdownContent { Heading { Code("a\nb") } }.renderMarkdown()).blocks, [
            .heading(level: 1, content: [.code("a b")])
        ])
    }

    func testTableCellsKeepTheirContent() {
        for source in [
            "| dir | use |\n| - | - |\n| C:\\\\ | root |",
            "| dir\\\\ | use |\n| - | - |\n| a | b |",
            "| a | b |\n| - | - |\n| ~~x\\|y~~ | z |",
            "| a | b |\n| - | - |\n| [x\\|y](a\\|b \"c\\|d\") `e\\|f` | z |"
        ] {
            assertRoundTrips(source)
        }
    }

    func testPipesAndBackticksWithCombiningMarksAreKept() {
        for mark in ["\u{338}", "\u{FE0F}", "\u{E31}"] {
            assertRoundTrips("| a | b |\n| - | - |\n| \\|\(mark) | KEEP |")
            assertRoundTrips(MarkdownContent { TextTable(["|\(mark)"]) { TextTableColumn(title: "h", value: \.self); TextTableColumn(title: "i") { Code($0) } } })
        }
    }

    func testLineBreaksInTableCellsSeparateWords() {
        let content = MarkdownContent {
            TextTable(["x"]) {
                TextTableColumn<String>(title: "h") { _ in
                    "a"
                    LineBreak()
                    "b"
                    SoftBreak()
                    Strong {
                        "c"
                        LineBreak()
                        "d"
                    }
                }
            }
        }
        XCTAssertEqual(content.renderMarkdown(), "|h|\n| --- |\n|a<br />b **c<br />d**|")
        XCTAssertTrue(content.renderPlainText().contains("a b c d"), content.renderPlainText())
        XCTAssertTrue(content.renderHTML().contains("a b <strong>c d</strong>"), content.renderHTML())
    }

    func testHTMLTableCellsHaveTagsAndTheAlignmentOfTheirColumn() {
        let html = """
        <table>
        <thead>
        <tr>
        <th>a</th>
        <th align="left">b</th>
        <th align="center">c</th>
        <th align="right">d</th>
        </tr>
        </thead>
        <tbody>
        <tr>
        <td>1</td>
        <td align="left">2</td>
        <td align="center">3</td>
        <td align="right">4</td>
        </tr>
        <tr>
        <td>5</td>
        <td align="left"></td>
        <td align="center"></td>
        <td align="right"></td>
        </tr>
        </tbody>
        </table>

        """
        let parsed = MarkdownContent("| a | b | c | d |\n| - | :- | :-: | -: |\n| 1 | 2 | 3 | 4 | 5 |\n| 5 |")
        let built = MarkdownContent {
            TextTable([["1", "2", "3", "4"], ["5", "", "", ""]]) {
                TextTableColumn<[String]>(title: "a", value: \.[0])
                TextTableColumn(alignment: .leading, title: "b", value: \.[1])
                TextTableColumn(alignment: .center, title: "c", value: \.[2])
                TextTableColumn(alignment: .trailing, title: "d", value: \.[3])
            }
        }
        XCTAssertEqual(parsed.renderHTML(), html)
        XCTAssertEqual(built.renderHTML(), html)
    }

    func testHTMLTableCellsKeepStylesAndStaySafe() throws {
        let parsed = MarkdownContent(
            "| h |\n| - |\n| ***a*** ~~b *c*~~ `<d>` [e](https://e.com/?a&b \"\\\"t\\\"\") |\n| \\<script> <b>f</b> [g](javascript:h) |"
        )
        let cells = """
        <td><em><strong>a</strong></em> <del>b <em>c</em></del> <code>&lt;d&gt;</code> \
        <a href="https://e.com/?a&amp;b" title="&quot;t&quot;">e</a></td>
        </tr>
        <tr>
        <td>&lt;script&gt; <!-- raw HTML omitted -->f<!-- raw HTML omitted --> <a href="">g</a></td>
        """
        XCTAssertTrue(parsed.renderHTML().contains(cells), parsed.renderHTML())

        let script = try XCTUnwrap(URL(string: "javascript:h"))
        let built = MarkdownContent {
            TextTable(["</td><script>"]) {
                TextTableColumn(title: "<h>", value: \.self)
                TextTableColumn<String>(title: "i") { _ in InlineLink("g", destination: script) }
            }
        }
        XCTAssertTrue(built.renderHTML().contains("<th>&lt;h&gt;</th>"), built.renderHTML())
        XCTAssertTrue(built.renderHTML().contains("<td>&lt;/td&gt;&lt;script&gt;</td>\n<td><a href=\"\">g</a></td>"), built.renderHTML())
    }

    func testHTMLTablesInsideOtherBlocksHaveCells() {
        XCTAssertTrue(
            MarkdownContent("- [x] | a |\n  | - |").renderHTML().contains("disabled=\"\" /> \n<table>\n<thead>\n<tr>\n<th>a</th>\n</tr>")
        )
        XCTAssertEqual(MarkdownContent("> 1. b\n>\n>    | a |\n>    | -: |").renderHTML(), """
        <blockquote>
        <ol>
        <li>
        <p>b</p>
        <table>
        <thead>
        <tr>
        <th align="right">a</th>
        </tr>
        </thead>
        </table>
        </li>
        </ol>
        </blockquote>

        """)
    }

    func testPlainTextHasNoTableSyntax() {
        let text = "before\n\na\tb\n1|2\tc d e\n3\t\n\nafter"
        let parsed = MarkdownContent("before\n\n| a | b |\n| :- | -: |\n| 1\\|2 | *c* ~~d **e**~~ | f |\n| 3 |\n\nafter")
        let built = MarkdownContent {
            "before"
            TextTable([["1|2", "c", "d ", "e"], ["3", "", "", ""]]) {
                TextTableColumn<[String]>(alignment: .leading, title: "a", value: \.[0])
                TextTableColumn(alignment: .trailing, title: "b") { row in
                    if row[1].isEmpty {
                        ""
                    } else {
                        Emphasis(row[1])
                        " "
                        Strikethrough { row[2]; Strong(row[3]) }
                    }
                }
            }
            "after"
        }
        XCTAssertEqual(parsed.renderPlainText(), text)
        XCTAssertEqual(built.renderPlainText(), text)
    }

    func testPlainTextKeepsALineForTableRowsWithoutText() {
        for cell in ["", "<i></i>", "![](a.png)", "**![](a.png)**<!-- b -->"] {
            XCTAssertEqual(MarkdownContent("| a |\n| - |\n| \(cell) |\n| \(cell) |\n| b |").renderPlainText(), "a\n \n \nb", cell)
            XCTAssertEqual(MarkdownContent("| \(cell) |\n| - |\n| 1 |").renderPlainText(), " \n1", cell)
        }
        let built = MarkdownContent {
            "before"
            TextTable([""]) { TextTableColumn(title: "", value: \.self) }
            "after"
        }
        XCTAssertEqual(built.renderPlainText(), "before\n\n \n \n\nafter")
        XCTAssertEqual(MarkdownContent(built.renderMarkdown()).renderPlainText(), built.renderPlainText())
    }

    func testPlainTextTableRowsFollowTheIndentOfTheirList() {
        XCTAssertEqual(
            MarkdownContent("1. [x] done\n2. | a | b |\n   | - | - |\n   | c | d |\n3. e").renderPlainText(),
            "1.  [x] done\n2.  a\tb\n    c\td\n3.  e"
        )
        XCTAssertEqual(
            MarkdownContent { TaskList { TaskListItem { TextTable(["c"]) { TextTableColumn(title: "a", value: \.self) } } } }.renderPlainText(),
            "- [ ] a\n  c"
        )
    }

    func testPlainTextKeepsLineBreaksInTableCellsAsSpaces() {
        for tag in ["<br />", "<br>", "<BR/>"] {
            XCTAssertEqual(MarkdownContent("| h |\n| - |\n| a\(tag)**b\(tag)c** <i>d</i> |").renderPlainText(), "h\na b c d", tag)
        }
        let built = MarkdownContent {
            TextTable(["a"]) { TextTableColumn<String>(title: "h") { $0; LineBreak(); Strong { "b"; SoftBreak(); "c" }; " d" } }
        }
        XCTAssertEqual(built.renderPlainText(), "h\na b c d")
    }

    func testPlainTextHasNoStrikethroughSyntax() {
        XCTAssertEqual(MarkdownContent("a ~~b~~ *c*").renderPlainText(), "a b c")
        XCTAssertEqual(
            MarkdownContent("# ~~a *b*~~\n\n- **c ~~d `e`~~**\n- [ ] [~~f~~](g)\n\n> ~~h~~ i ~ j").renderPlainText(),
            "a b\n\n  - c d e\n- [ ] f\n\nh i ~ j"
        )
        let built = MarkdownContent { Paragraph { "a "; Strikethrough { "b "; Emphasis { Strikethrough("c") } }; Code("~~d~~") } }
        XCTAssertEqual(built.renderPlainText(), "a b c~~d~~")
    }

    func testListWithATableWithoutRowsIsLoose() {
        assertRoundTrips(MarkdownContent {
            BulletedList {
                ListItem { TextTable([Int]()) { TextTableColumn(title: "h") { "\($0)" } } }
                ListItem { "b" }
            }
        })
    }

    func testTableWithoutColumnsWritesNothing() {
        let content = MarkdownContent {
            TextTable([1, 2]) {
                if false {
                    TextTableColumn(title: "n") { "\($0)" }
                }
            }
        }
        XCTAssertEqual(content.renderMarkdown(), "")
        XCTAssertEqual(content.renderPlainText(), "")
        XCTAssertEqual(content.renderHTML(), "")
    }

    func testTextAfterANULCharacterIsKept() {
        let content = MarkdownContent { Paragraph { "a\0b" }; CodeBlock(content: "c\0d\n") }
        XCTAssertEqual(content.renderPlainText(), "a\u{FFFD}b\n\nc\u{FFFD}d")
        XCTAssertEqual(content.renderHTML(), "<p>a\u{FFFD}b</p>\n<pre><code>c\u{FFFD}d\n</code></pre>\n")
        XCTAssertEqual(content.renderMarkdown(), "a\u{FFFD}b\n\n```\nc\u{FFFD}d\n```")
    }

    func testRandomInlinesRoundTrip() {
        let failures = (0 ..< 3000).compactMap { seed -> String? in
            var generator = RandomBlocks(seed: seed)
            let content = MarkdownContent(blocks: [generator.paragraphOfInlines()])
            let markdown = content.renderMarkdown()
            let reparsed = MarkdownContent(markdown)
            guard normalized(reparsed.blocks) == normalized(content.blocks), reparsed.renderMarkdown() == markdown else {
                return "\(markdown.debugDescription)\n\(content.blocks)\n\(reparsed.blocks)"
            }
            return nil
        }
        XCTAssertNil(failures.min { $0.count < $1.count }, "\(failures.count) failures")
    }

    func testRandomBlocksRoundTrip() {
        let failures = (0 ..< 3000).compactMap { seed -> String? in
            var generator = RandomBlocks(seed: seed)
            let content = MarkdownContent(blocks: generator.blocks(depth: 3))
            let markdown = content.renderMarkdown()
            let reparsed = MarkdownContent(markdown)
            guard normalized(reparsed.blocks) == normalized(content.blocks), reparsed.renderMarkdown() == markdown else {
                return "\(markdown.debugDescription)\n\(content.blocks)\n\(reparsed.blocks)"
            }
            return nil
        }
        XCTAssertNil(failures.min { $0.count < $1.count }, "\(failures.count) failures")
    }

    private func assertRoundTrips(_ source: String, line: UInt = #line) {
        let content = MarkdownContent(source)
        let markdown = content.renderMarkdown()
        XCTAssertEqual(MarkdownContent(markdown), content, "\(source.debugDescription) -> \(markdown.debugDescription)", line: line)
        XCTAssertEqual(MarkdownContent(markdown).renderMarkdown(), markdown, line: line)
    }

    private func assertRoundTrips(_ content: MarkdownContent, line: UInt = #line) {
        let markdown = content.renderMarkdown()
        XCTAssertEqual(normalized(MarkdownContent(markdown).blocks), normalized(content.blocks), markdown.debugDescription, line: line)
    }
}

/// Merges adjacent text, drops redundant marks and ignores a code block's final newline and nil-versus-empty language.
private func normalized(_ blocks: [BlockNode]) -> [BlockNode] {
    blocks.rewrite { (node: BlockNode) -> [BlockNode] in
        switch node {
            case let .codeBlock(info, content): [.codeBlock(fenceInfo: info ?? "", content: content.isEmpty || content.hasSuffix("\n") ? content : content + "\n")]
            case let .paragraph(content): [.paragraph(content: mergingText(content))]
            case let .heading(level, content, _): [.heading(level: level, content: mergingText(content))]
            case let .table(alignments, rows):
                [.table(columnAlignments: alignments, rows: rows.map { .init(cells: $0.cells.map { .init(content: mergingText($0.content)) }) })]
            default: [node]
        }
    }
}

/// Joins neighbouring text, code and struck text, and drops marks inside the same mark because they show nothing.
private func mergingText(_ nodes: [InlineNode], isEmphasized: Bool = false, isStrong: Bool = false) -> [InlineNode] {
    var result: [InlineNode] = []
    for var node in nodes {
        let children: [InlineNode]
        switch node {
            case .emphasis:
                node.children = mergingText(node.children, isEmphasized: true, isStrong: isStrong)
                children = isEmphasized ? node.children : [node]
            case .strong:
                node.children = mergingText(node.children, isEmphasized: isEmphasized, isStrong: true)
                children = isStrong ? node.children : [node]
            default:
                node.children = mergingText(node.children, isEmphasized: isEmphasized, isStrong: isStrong)
                children = [node]
        }
        for child in children {
            switch (result.last, child) {
                case let (.text(previous)?, .text(text)): result[result.count - 1] = .text(previous + text)
                case let (.code(previous)?, .code(code)): result[result.count - 1] = .code(previous + code)
                case let (.strikethrough(previous)?, .strikethrough(struck)):
                    result[result.count - 1] = .strikethrough(
                        children: mergingText(previous + struck, isEmphasized: isEmphasized, isStrong: isStrong)
                    )
                default: result.append(child)
            }
        }
    }
    return result
}

/// Generates content that Markdown can represent exactly.
private struct RandomBlocks {
    private var state: UInt64

    init(seed: Int) {
        state = UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 &+ 1
    }

    mutating func blocks(depth: Int, count: ClosedRange<Int> = 1 ... 4) -> [BlockNode] {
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

    private mutating func block(depth: Int) -> BlockNode {
        switch number(in: 0 ... (depth > 0 ? 10 : 6)) {
            case 0: .codeBlock(fenceInfo: pick(["", "swift", "a`b"]), content: pick(["", "x\n", "```\n~~~~\n", "  y\n\n\tz\n", "- a\n"]))
            case 1: .htmlBlock(content: pick(["<div>\nx\n</div>\n", "<!-- c\n\nd -->\n", "<img src=\"a\">\n", "  <p>\n", "<!-- e --> f\n"]))
            case 2: .thematicBreak
            case 3: .heading(level: number(in: 1 ... 6), content: [.text(pick(["h", "- h", "1. h"]))])
            case 4: paragraph()
            case 5: paragraphOfInlines()
            case 6: table()
            case 7: .blockquote(children: blocks(depth: depth - 1))
            default: list(depth: depth)
        }
    }

    private mutating func table() -> BlockNode {
        let columns = number(in: 1 ... 3)
        return .table(
            columnAlignments: (0 ..< columns).map { _ in pick([.none, .left, .center, .right]) },
            rows: (0 ..< number(in: 2 ... 3)).map { _ in
                .init(cells: (0 ..< columns).map { _ in
                    .init(content: number(in: 0 ... 5) == 0 ? [] : trimmingEnd(inlines(depth: 2, in: .init(isInCell: true))))
                })
            }
        )
    }

    /// Spaces at the end show nothing, so they aren't written.
    private func trimmingEnd(_ content: [InlineNode]) -> [InlineNode] {
        guard case let .text(text)? = content.last else {
            return content
        }
        let trimmed = text.replacing(/[ \t]+$/, with: "")
        return content.dropLast() + [.text(trimmed.isEmpty ? "t" : trimmed)]
    }

    mutating func paragraphOfInlines() -> BlockNode {
        var content: [InlineNode] = []
        for line in 0 ..< number(in: 1 ... 3) {
            if line > 0 {
                content.append(pick([.softBreak, .lineBreak]))
            }
            content += inlines(depth: 3, in: .init(startsParagraph: line == 0))
        }
        content = trimmingEnd(content)
        guard content.contains(where: { $0 == .softBreak || $0 == .lineBreak }) || number(in: 0 ... 3) > 0 else {
            return .heading(level: pick([1, 2]), content: content)
        }
        return .paragraph(content: content)
    }

    private struct Enclosing {
        var startsParagraph = false
        var isInLink = false
        var isStruck = false
        var isInCell = false
    }

    private mutating func inlines(depth: Int, in enclosing: Enclosing) -> [InlineNode] {
        var result: [InlineNode] = []
        var previousKind = -1
        for index in 0 ..< number(in: 1 ... 4) {
            var kind = number(in: 0 ... 7)
            let isFirst = index == 0 && enclosing.startsParagraph
            // Neighbouring code spans and struck texts merge, and a line that starts with HTML can be an HTML block.
            while (kind == previousKind && (kind == 1 || kind == 5)) || (kind == 5 && enclosing.isStruck) || (kind >= 3 && kind <= 6 && depth == 0)
                || (kind == 6 && enclosing.isInLink) || (kind == 2 && isFirst) {
                kind = number(in: 0 ... 7)
            }
            previousKind = kind
            var inner = enclosing
            inner.startsParagraph = false
            switch kind {
                case 0: result.append(.text(text()))
                case 1: result.append(.code(pick(["x", " ", "`", "a`b", " y ", "z ", "|", "``", "&amp;", "\\"])))
                case 2: result.append(.html(pick(["<b>", "<br />", "<!-- x -->", "</div>", enclosing.isInCell ? "<i>" : "<a\nb>"])))
                case 3: result.append(.emphasis(children: inlines(depth: depth - 1, in: inner)))
                case 4: result.append(.strong(children: inlines(depth: depth - 1, in: inner)))
                case 5:
                    inner.isStruck = true
                    result.append(.strikethrough(children: inlines(depth: depth - 1, in: inner)))
                case 6:
                    inner.isInLink = true
                    let destination = destination()
                    let children = number(in: 0 ... 4) == 0 ? [.text(destination.isEmpty ? "e" : destination)] : inlines(depth: depth - 1, in: inner)
                    result.append(.link(destination: destination, title: title(), children: children))
                default:
                    result.append(.image(source: destination(), title: title(), children: [.text(text())]))
            }
        }
        return result
    }

    private mutating func text() -> String {
        let pieces = [
            "a", "b c", " d ", "*", "_", "~", "`", "|", "&", "&amp;", "&copy;", "\\", "!", "^", "https://a.co", "www.b.co", "c@d.co",
            "1.", "-", "#", "中", "“", "(x)", "\u{A0}", "é.", "<", ">", "[x]", ":-", "=", "+ ", "    f", "\tg", "mailto:"
        ]
        return (0 ..< number(in: 1 ... 3)).map { _ in pick(pieces) }.joined()
    }

    private mutating func destination() -> String {
        pick(["", "/a", "https://a.co", "b c", "/x?a&copy;=1", "<d>", "e(f", " g\\*h ", "mailto:a@b.co", "i\nj", "`k`|"])
    }

    private mutating func title() -> String {
        pick(["", "", "t", "\"q\"", "&copy; \\*", "u\n\nv", " w "])
    }

    private mutating func paragraph() -> BlockNode {
        .paragraph(content: pick([
            [.text("p")], [.text("p"), .softBreak, .text("q")], [.text("a"), .lineBreak, .text("b")],
            [.text("- p"), .softBreak, .text("1. q")], [.text("="), .softBreak, .text("-")], [.text("[x] p")]
        ]))
    }

    private mutating func list(depth: Int) -> BlockNode {
        let isNumbered = number(in: 0 ... 1) == 0
        var items: [RawListItem] = []
        for _ in 0 ..< number(in: 1 ... 3) {
            let children = number(in: 0 ... 5) == 0 ? [] : blocks(depth: depth - 1, count: 1 ... 3)
            items.append(.init(children: children, isCompleted: pick([nil, nil, true, false])))
        }
        // Only a blank line makes a list loose, and cmark ignores the ones after headings and rules.
        let blankLines = (0 ..< items.count).contains { index in
            let isLast = index == items.count - 1
            return (isLast ? items[index].children.dropLast() : items[index].children[...]).contains(where: \.countsBlankLines)
        }
        let needsBlankLines = items.contains { $0.children.count > 1 }
        let isTight = !blankLines || (!needsBlankLines && number(in: 0 ... 1) == 0)
        if isNumbered {
            return .numberedList(isTight: isTight, start: pick([0, 1, 7]), items: items)
        }
        if items.allSatisfy({ $0.isCompleted != nil }) {
            return .taskList(isTight: isTight, items: items.map { .init(isCompleted: $0.isCompleted == true, children: $0.children) })
        }
        return .bulletedList(isTight: isTight, items: items)
    }
}

private extension BlockNode {
    var countsBlankLines: Bool {
        switch self {
            case .heading,
                 .thematicBreak: false
            case .bulletedList,
                 .numberedList,
                 .taskList: children.last?.countsBlankLines ?? false
            default: true
        }
    }
}
