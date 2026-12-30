import cmark_gfm
import MarkdownUICore
@testable import MarkdownUIEditor
import XCTest

final class MarkdownDocumentParsingTests: XCTestCase {
    /// Runs on a background thread, whose small stack deep recursion used to overflow.
    func testExcessiveNestingIsFlattenedWithoutLosingText() async {
        let depth = 5000
        let samples: [(name: String, source: String)] = [
            ("quotes", String(repeating: ">", count: depth) + " text"),
            ("quoted lists", String(repeating: "> - ", count: depth) + "text"),
            ("emphasis", String(repeating: "*", count: depth) + "text" + String(repeating: "*", count: depth)),
            ("images", String(repeating: "![", count: depth) + "text" + String(repeating: "](u)", count: depth))
        ]
        for (name, source) in samples {
            let (saved, isStable) = await Task.detached {
                let saved = MarkdownDocument(markdown: source).markdown
                return (saved, MarkdownDocument(markdown: saved).markdown == saved)
            }.value
            XCTAssertTrue(saved.contains("text"), name)
            XCTAssertTrue(isStable, name)
        }
    }

    func testNestingWithinTheLimitIsKept() {
        func depth(of blocks: [MarkdownBlock]) -> Int {
            guard case let .blockquote(children)? = blocks.first else {
                return 0
            }
            return 1 + depth(of: children)
        }
        let limit = MarkdownCMark.maximumNestingDepth / MarkdownCMark.quoteNestingLevels
        for (count, expected) in [(limit - 1, limit - 1), (limit, limit), (limit + 1, limit), (limit * 3, limit)] {
            let source = String(repeating: ">", count: count) + " text\n\nafter"
            let document = MarkdownDocument(markdown: source)
            XCTAssertEqual(depth(of: document.blocks), expected)
            XCTAssertEqual(document.blocks.last, .paragraph([.text("after")]))
        }
    }

    /// Runs on a background thread, whose small stack deep recursion would overflow.
    func testBuiltDocumentsAreSavedWithTheNestingOfParsedOnes() async {
        let (saved, expected) = await Task.detached {
            var quotes = MarkdownBlock.paragraph([.text("text")])
            var items = quotes
            var strong = MarkdownInline.text("text")
            for _ in 0 ..< 300 {
                quotes = .blockquote([quotes])
                items = .list(MarkdownList(kind: .unordered, isTight: true, items: [MarkdownListItem(blocks: [items])]))
                strong = .strong([strong])
            }
            let markers = String(repeating: "**", count: 300)
            let sources = [
                String(repeating: ">", count: 300) + " text",
                // A list and its item are two levels. cmark has a limit of its own, and takes more bullets for text.
                String(repeating: "- ", count: MarkdownCMark.maximumNestingDepth / 2) + "text",
                markers + "text" + markers
            ]
            return (
                [quotes, items, .paragraph([strong])].map { MarkdownDocument(blocks: [$0]).markdown },
                sources.map { MarkdownDocument(markdown: $0).markdown }
            )
        }.value
        XCTAssertEqual(saved, expected)
    }

    func testTableWithMoreColumnsThanTheParserSupportsIsSaved() {
        let limit = MarkdownWriter.maximumTableColumnCount
        let row = MarkdownTableRow(cells: Array(repeating: MarkdownTableCell(content: [.text("x")]), count: limit + 2))
        let short = MarkdownTableRow(cells: [MarkdownTableCell(content: [.text("y")])])
        let saved = MarkdownDocument(blocks: [.table(MarkdownTable(alignments: [.left], header: row, rows: [row, short]))]).markdown
        guard case let .table(table)? = MarkdownDocument(markdown: saved).blocks.first else {
            return XCTFail("Expected a table")
        }
        XCTAssertEqual(table.alignments.count, limit)
        XCTAssertEqual([table.header.cells.count, table.rows[0].cells.count, table.rows[1].cells.count], [limit, limit, limit])
    }

    func testHeadingsWithLineBreaksAreSavedAsOneHeading() {
        for source in ["Foo\\\nbar\n===", "Foo  \nbar\n===", "Foo\nbar\n==="] {
            let saved = MarkdownDocument(markdown: source).markdown
            XCTAssertEqual(saved, "# Foo bar\n", source)
        }
        let nested = MarkdownDocument(markdown: "a **b\\\nc** d\n---").markdown
        XCTAssertEqual(nested, "## a **b c** d\n")
    }

    func testExtensionNodeTypesMatchTheTypesCMarkRegistered() {
        let types = CMarkExtensionNodeTypes.shared
        let resolved = [types.table, types.tableRow, types.tableCell, types.strikethrough]
        XCTAssertEqual(Set(resolved.map(\.rawValue)).count, 4)
        XCTAssertFalse(resolved.contains(CMARK_NODE_NONE))

        let source = "|a|\n| --- |\n|b|\n\nsome ~~struck~~ text\n"
        XCTAssertEqual(MarkdownDocument(markdown: source).markdown, source)
    }

    /// Both libraries convert the nodes of these types, and no others.
    func testParserOnlyProducesNodesThatTheModelsHave() {
        let types = CMarkExtensionNodeTypes.shared
        let convertedTypes = Set([
            CMARK_NODE_BLOCK_QUOTE, CMARK_NODE_LIST, CMARK_NODE_ITEM, CMARK_NODE_CODE_BLOCK, CMARK_NODE_HTML_BLOCK, CMARK_NODE_PARAGRAPH,
            CMARK_NODE_HEADING, CMARK_NODE_THEMATIC_BREAK, CMARK_NODE_TEXT, CMARK_NODE_SOFTBREAK, CMARK_NODE_LINEBREAK, CMARK_NODE_CODE,
            CMARK_NODE_HTML_INLINE, CMARK_NODE_EMPH, CMARK_NODE_STRONG, CMARK_NODE_LINK, CMARK_NODE_IMAGE,
            types.table, types.tableRow, types.tableCell, types.strikethrough
        ].map(\.rawValue))
        var producedTypes: Set<cmark_node_type.RawValue> = []
        func collectTypes(below node: CMarkNode) {
            for child in node.childNodes {
                producedTypes.insert(cmark_node_get_type(child).rawValue)
                collectTypes(below: child)
            }
        }
        let pieces = [
            "a", " ", "\n", "\n\n", "# ", "> ", "- ", "- [x] ", "1. ", "    ", "```", "***", "<div>", "<b>", "`", "*", "**", "_", "~~", "~", "^", "^[", "[",
            "![", "[^1]", "[^1]: ", "]", "](u)", "][r]", "\n[r]: /u\n", "\n^[r]: q\n", "|", "\n|a|\n|-|\n", "\\", "\\\n", "https://a.co", "a@b.co", "&amp;"
        ]
        for _ in 0 ..< 5000 {
            let source = (0 ..< 24).map { _ in pieces.randomElement() ?? "" }.joined()
            MarkdownCMark.withDocument(source, body: collectTypes)
            guard producedTypes.isSubset(of: convertedTypes) else {
                return XCTFail(source.debugDescription)
            }
        }
        XCTAssertEqual(producedTypes, convertedTypes)
    }

    func testNodesWithoutAModelAreReplacedWithTheirContent() throws {
        let syntaxExtension = try XCTUnwrap(cmark_syntax_extension_new("custom-nodes"))
        defer { cmark_syntax_extension_free(cmark_get_default_mem_allocator(), syntaxExtension) }
        cmark_syntax_extension_set_postprocess_func(syntaxExtension) { _, _, document in
            guard let quote = cmark_node_first_child(document), let paragraph = cmark_node_first_child(quote),
                  let block = cmark_node_new(CMARK_NODE_CUSTOM_BLOCK), let inline = cmark_node_new(CMARK_NODE_ATTRIBUTE),
                  let text = cmark_node_first_child(paragraph) else {
                return nil
            }
            cmark_node_append_child(inline, text)
            cmark_node_prepend_child(paragraph, inline)
            cmark_node_append_child(block, paragraph)
            cmark_node_append_child(quote, block)
            return nil
        }
        let html = MarkdownCMark.withDocument("> a *b*", blockExtension: syntaxExtension) { document in
            cmark_render_html(document, CMARK_OPT_DEFAULT, nil).map { buffer in
                defer { free(buffer) }
                return String(cString: buffer)
            }
        }
        XCTAssertEqual(html, "<blockquote>\n<p>a <em>b</em></p>\n</blockquote>\n")
    }

    func testTaskMarkersUseItemOffsetAndOnlyTheirOwnCompletionMarker() {
        let samples: [(String, [MarkdownTaskState?])] = [
            ("1. [ ] todo contains [x] text", [.unchecked]),
            ("> 1. [ ] todo", [.unchecked]),
            ("> - [x] done", [.checked]),
            ("> > - [X] café 😀", [.checked]),
            ("- outer\n  > 1. [ ] todo\n  >    continuation", [nil, .unchecked]),
            ("> -\t[ ]\ttodo\r\n> - [x] done\r\n", [.unchecked, .checked]),
            ("> - outer\n>   - [x] inner", [nil, .checked]),
            ("> - [ ] [link](https://example.com)", [.unchecked]),
            ("> -\n>   [ ] todo", [.unchecked]),
            ("> - [ ]\n> - [X] done", [.unchecked, .checked])
        ]
        for (source, expected) in samples {
            let document = MarkdownDocument(markdown: source)
            XCTAssertEqual(taskStates(in: document.blocks), expected, source)
            XCTAssertEqual(taskStates(in: MarkdownDocument(markdown: document.markdown).blocks), expected, source)
        }
        XCTAssertEqual(MarkdownDocument(markdown: "> > - [X] café 😀").blocks, [
            .blockquote([.blockquote([
                .list(.init(kind: .unordered, isTight: true, items: [
                    .init(taskState: .checked, blocks: [.paragraph([.text("café 😀")])])
                ]))
            ])])
        ])
    }

    func testTaskDetectionPreservesEscapesCodeLinksAndLaterParagraphs() {
        let literalSamples: [(String, [MarkdownInline])] = [
            (#"\[ ] escaped"#, [.text("[ ] escaped")]),
            ("`[ ] code`", [.code("[ ] code")]),
            ("[ ](https://example.com)", [.link(destination: "https://example.com", title: nil, children: [.text(" ")])]),
            ("&#91; ] entity", [.text("[ ] entity")])
        ]
        for prefix in ["", "> ", "> > "] {
            for (source, expected) in literalSamples {
                var blocks = MarkdownDocument(markdown: prefix + "- " + source).blocks
                for _ in prefix.filter({ $0 == ">" }) {
                    guard case let .blockquote(children) = blocks.first else {
                        return XCTFail("Expected blockquote: \(prefix + source)")
                    }
                    blocks = children
                }
                XCTAssertEqual(blocks, [.list(.init(kind: .unordered, isTight: true, items: [
                    .init(blocks: [.paragraph(expected)])
                ]))], source)
            }
        }
        let blockSamples: [(String, [MarkdownBlock])] = [
            ("> - normal\n>\n>   [ ] second paragraph", [
                .paragraph([.text("normal")]), .paragraph([.text("[ ] second paragraph")])
            ]),
            ("> -     [ ] code", [.codeBlock(info: nil, content: "[ ] code\n")])
        ]
        for (source, expected) in blockSamples {
            let document = MarkdownDocument(markdown: source)
            XCTAssertEqual(taskStates(in: document.blocks), [nil], source)
            guard case let .blockquote(children) = document.blocks.first,
                  case let .list(list) = children.first else {
                return XCTFail("Expected quoted list: \(source)")
            }
            XCTAssertEqual(list.items.first?.blocks, expected, source)
        }
    }

    private func taskStates(in blocks: [MarkdownBlock]) -> [MarkdownTaskState?] {
        blocks.flatMap { block -> [MarkdownTaskState?] in
            switch block {
                case let .list(list):
                    list.items.flatMap { [$0.taskState] + taskStates(in: $0.blocks) }
                case let .blockquote(children):
                    taskStates(in: children)
                default:
                    []
            }
        }
    }

    func testTaskExtensionIsIsolatedAcrossConcurrentParses() {
        let sources = ["> - [ ] todo contains [x] text", "> > 1. [X] café 😀"]
        let expected = sources.map { MarkdownDocument(markdown: $0) }
        DispatchQueue.concurrentPerform(iterations: 64) { index in
            XCTAssertEqual(MarkdownDocument(markdown: sources[index % sources.count]), expected[index % sources.count])
        }
    }

    func testComprehensiveGFMRoundTripIsSemanticallyStable() {
        let source = #"""
        # Héllø 👩🏽‍💻

        A paragraph with *emphasis*, **strong**, ~~removed~~, `code`,
        a hard break, [a link](https://example.com/a "Link title"),
        ![alt text](image.png 'Image title'), and www.example.com.

        > Quoted text
        >
        > 1. nested one
        > 2. nested two

        - ordinary item
        - [ ] incomplete task
        - [x] completed task
        - ordinary item after tasks

        3. ordered item
        4. another ordered item

        ```swift linenos
        let greeting = "こんにちは"
        ```

        | Name | Value | Notes |
        | :--- | ---: | :---: |
        | alpha | 1 | *first* |
        | beta | 2 | `second` |

        <section data-kind="raw">
        raw HTML stays raw
        </section>

        Inline <kbd>HTML</kbd> remains inline.

        ---
        """#

        assertSemanticRoundTrip(source)
    }

    func testEveryNodeTypeParsesIntoItsModelValue() {
        let document = MarkdownDocument(markdown: """
        ## *a* **b** ~~c~~ `d`

        e\\
        f
        g <b>h</b> [i](j "k") ![l](m)

        > n

        1. o
        - [x] p
        - q

        ```swift
        r
        ```

        <div>s</div>

        | t | u |
        | :- | -: |
        | v | w |

        ***
        """)

        XCTAssertEqual(document.blocks, [
            .heading(level: .two, content: [
                .emphasis([.text("a")]), .text(" "), .strong([.text("b")]), .text(" "),
                .strikethrough([.text("c")]), .text(" "), .code("d")
            ]),
            .paragraph([
                .text("e"), .lineBreak, .text("f"), .softBreak, .text("g "), .html("<b>"), .text("h"), .html("</b>"),
                .text(" "), .link(destination: "j", title: "k", children: [.text("i")]), .text(" "),
                .image(source: "m", title: nil, children: [.text("l")])
            ]),
            .blockquote([.paragraph([.text("n")])]),
            .list(MarkdownList(kind: .ordered(start: 1), isTight: true, items: [
                MarkdownListItem(blocks: [.paragraph([.text("o")])])
            ])),
            .list(MarkdownList(kind: .unordered, isTight: true, items: [
                MarkdownListItem(taskState: .checked, blocks: [.paragraph([.text("p")])]),
                MarkdownListItem(blocks: [.paragraph([.text("q")])])
            ])),
            .codeBlock(info: "swift", content: "r\n"),
            .html("<div>s</div>\n"),
            .table(MarkdownTable(
                alignments: [.left, .right],
                header: MarkdownTableRow(cells: [
                    MarkdownTableCell(content: [.text("t")]), MarkdownTableCell(content: [.text("u")])
                ]),
                rows: [MarkdownTableRow(cells: [
                    MarkdownTableCell(content: [.text("v")]), MarkdownTableCell(content: [.text("w")])
                ])]
            )),
            .thematicBreak
        ])
    }

    func testHardLineBreakSavesAsTrailingBackslashAndRoundTrips() {
        let cases: [(MarkdownDocument, String)] = [
            (MarkdownDocument(blocks: [.paragraph([.text("a"), .lineBreak, .text("b")])]), "a\\\nb\n"),
            (MarkdownDocument(blocks: [.paragraph([.strong([.text("a"), .lineBreak, .text("b")])])]), "**a\\\nb**\n"),
            (
                MarkdownDocument(blocks: [.list(MarkdownList(kind: .unordered, isTight: true, items: [
                    MarkdownListItem(blocks: [.paragraph([.text("a"), .lineBreak, .text("b")])])
                ]))]),
                "  - a\\\n    b\n"
            ),
            (MarkdownDocument(blocks: [.blockquote([.paragraph([.text("a"), .lineBreak, .text("b")])])]), "> a\\\n> b\n")
        ]
        for (document, expected) in cases {
            XCTAssertEqual(document.markdown, expected)
            XCTAssertEqual(MarkdownDocument(markdown: document.markdown), document, expected)
        }
    }

    func testLooseNestedListsRoundTrip() {
        let source = """
        - first paragraph

          second paragraph

          - nested
          - [x] nested task

        - final
        """

        assertSemanticRoundTrip(source)
    }

    func testPunctuationAdjacentFormattingPreservesEverySelectionOnExport() {
        for text in ["a.b", "a!b", "a_b", "a\\b", "hello (world)", "é。文", "👩🏽‍💻.文", "e\u{301}.b"] {
            for style in [MarkdownInlineStyle.emphasis, .strong, .strikethrough] {
                let boundaries = text.indices.map { $0.utf16Offset(in: text) } + [text.utf16.count]
                for (index, start) in boundaries.dropLast().enumerated() {
                    for end in boundaries.dropFirst(index + 1) {
                        let result = MarkdownEditingEngine.apply(
                            .toggleInline(style),
                            to: MarkdownDocument(blocks: [.paragraph([.text(text)])]),
                            selection: .init(path: .block(0), utf16Offset: start, utf16Length: end - start)
                        ).document
                        XCTAssertEqual(MarkdownDocument(markdown: result.markdown), result, "\(text), \(style), \(start)..<\(end): \(result.markdown)")
                    }
                }
            }
        }
    }

    func testFormattingBesideCodeAndLinksKeepsItsBoundaries() {
        for content: [MarkdownInline] in [
            [.text("a"), .strong([.code("code")]), .text("b")],
            [.text("é"), .emphasis([.link(destination: "/", title: nil, children: [.text("link")])]), .text("文")],
            [.text("a"), .strong([.text(".")]), .text("b"), .emphasis([.text("!")]), .text("c")]
        ] {
            let document = MarkdownDocument(blocks: [.paragraph(content)])
            XCTAssertEqual(MarkdownDocument(markdown: document.markdown), document, document.markdown)
        }
    }

    func testLinkAndImageTitlesArePreserved() {
        let document = MarkdownDocument(markdown: #"[link](/target "link title") ![alt](/image "image title")"#)

        guard case let .paragraph(content) = document.blocks.first else {
            return XCTFail("Expected a paragraph")
        }

        XCTAssertTrue(content.contains(.link(
            destination: "/target",
            title: "link title",
            children: [.text("link")]
        )))
        XCTAssertTrue(content.contains(.image(
            source: "/image",
            title: "image title",
            children: [.text("alt")]
        )))
        XCTAssertEqual(MarkdownDocument(markdown: document.markdown), document)
    }

    func testTableSeparatesHeaderAndBodyRows() {
        let document = MarkdownDocument(markdown: """
        | Left | Center | Right | None |
        | :--- | :----: | ----: | ---- |
        | a | b | c | d |
        """)

        guard case let .table(table) = document.blocks.first else {
            return XCTFail("Expected a table")
        }

        XCTAssertEqual(table.alignments, [.left, .center, .right, .none])
        XCTAssertEqual(table.header.cells.count, 4)
        XCTAssertEqual(table.rows.count, 1)
        XCTAssertEqual(MarkdownDocument(markdown: document.markdown), document)
    }

    func testMixedTaskAndOrdinaryItemsStayInOneList() {
        let document = MarkdownDocument(markdown: """
        - ordinary
        - [ ] todo
        - [x] done
        - still ordinary
        """)

        guard case let .list(list) = document.blocks.first else {
            return XCTFail("Expected a list")
        }

        XCTAssertEqual(list.items.map(\.taskState), [nil, .unchecked, .checked, nil])
        XCTAssertEqual(MarkdownDocument(markdown: document.markdown), document)
    }

    func testEmptyOrderedListItemRoundTrips() {
        let document = MarkdownDocument(blocks: [
            .list(MarkdownList(
                kind: .ordered(start: 1),
                isTight: true,
                items: [
                    MarkdownListItem(blocks: [.paragraph([.text("first")])]),
                    MarkdownListItem(blocks: [.paragraph([])]),
                    MarkdownListItem(blocks: [.paragraph([.text("third")])])
                ]
            ))
        ])

        XCTAssertEqual(MarkdownDocument(markdown: document.markdown), document, document.markdown)
    }

    func testEmptyUnorderedListItemRoundTrips() {
        let document = MarkdownDocument(blocks: [
            .list(MarkdownList(
                kind: .unordered,
                isTight: true,
                items: [
                    MarkdownListItem(blocks: [.paragraph([.text("first")])]),
                    MarkdownListItem(blocks: [.paragraph([])])
                ]
            ))
        ])

        XCTAssertEqual(MarkdownDocument(markdown: document.markdown), document, document.markdown)
    }

    func testEmptyTaskListItemRoundTrips() {
        let document = MarkdownDocument(blocks: [
            .list(MarkdownList(
                kind: .unordered,
                isTight: true,
                items: [
                    MarkdownListItem(taskState: .checked, blocks: [.paragraph([.text("done")])]),
                    MarkdownListItem(taskState: .unchecked, blocks: [.paragraph([])])
                ]
            ))
        ])

        XCTAssertEqual(MarkdownDocument(markdown: document.markdown), document, document.markdown)
    }

    func testEmptyQuoteHasAnEmptyParagraphAndRoundTrips() {
        let quote = MarkdownBlock.blockquote([.paragraph([])])
        for (source, expected) in [
            (">", [quote]),
            ("> >", [.blockquote([quote])]),
            ("a\n\n>\n\nb", [.paragraph([.text("a")]), quote, .paragraph([.text("b")])])
        ] {
            let document = MarkdownDocument(markdown: source)

            XCTAssertEqual(document.blocks, expected, source)
            XCTAssertEqual(MarkdownDocument(markdown: document.markdown), document, source)
        }
    }

    func testProgrammaticallyBuiltDocumentRoundTrips() {
        let document = MarkdownDocument(blocks: [
            .heading(level: .six, content: [.text("Small")]),
            .paragraph([
                .link(destination: "https://example.com", title: "Example", children: [.text("link")]),
                .text(" and "),
                .image(source: "asset.png", title: "Asset", children: [.text("alt")])
            ]),
            .codeBlock(info: "swift custom-info", content: "let value = \"🧪\"\n"),
            .html("<details>raw</details>\n"),
            .thematicBreak
        ])

        XCTAssertEqual(MarkdownDocument(markdown: document.markdown), document)
    }

    private func assertSemanticRoundTrip(_ source: String, file: StaticString = #filePath, line: UInt = #line) {
        let parsed = MarkdownDocument(markdown: source)
        let reparsed = MarkdownDocument(markdown: parsed.markdown)
        XCTAssertEqual(reparsed, parsed, file: file, line: line)
    }
}
