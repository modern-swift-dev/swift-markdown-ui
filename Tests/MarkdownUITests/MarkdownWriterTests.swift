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
            MarkdownContent { CodeBlock(language: "a b") { "x\n" } }.blocks
        )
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

/// Merges adjacent text and ignores a code block's final newline and nil-versus-empty language.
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

private func mergingText(_ nodes: [InlineNode]) -> [InlineNode] {
    var result: [InlineNode] = []
    for var node in nodes {
        node.children = mergingText(node.children)
        if case let .text(text) = node, case let .text(previous)? = result.last {
            result[result.count - 1] = .text(previous + text)
        } else {
            result.append(node)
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
        switch number(in: 0 ... (depth > 0 ? 9 : 5)) {
            case 0: .codeBlock(fenceInfo: pick(["", "swift", "a`b"]), content: pick(["", "x\n", "```\n~~~~\n", "  y\n\n\tz\n", "- a\n"]))
            case 1: .htmlBlock(content: pick(["<div>\nx\n</div>\n", "<!-- c\n\nd -->\n", "<img src=\"a\">\n", "  <p>\n", "<!-- e --> f\n"]))
            case 2: .thematicBreak
            case 3: .heading(level: number(in: 1 ... 6), content: [.text(pick(["h", "- h", "1. h"]))])
            case 4,
                 5: paragraph()
            case 6: .blockquote(children: blocks(depth: depth - 1))
            default: list(depth: depth)
        }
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
