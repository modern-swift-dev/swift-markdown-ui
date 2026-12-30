import MarkdownUICore
@testable import MarkdownUIEditor
import XCTest

final class MarkdownEditingTests: XCTestCase {
    func testNormalizationMergesAdjacentTextAndCodeRuns() {
        XCTAssertEqual(
            MarkdownEditingEngine.normalized([
                .text("a"), .text(""), .code("b"), .code("c"), .text("d"), .text("é"),
                .strong([.text("x")]), .strong([.text("y")]), .code(""), .text("z"), .softBreak, .text("w")
            ]),
            [.text("a"), .code("bc"), .text("dé"), .strong([.text("xy")]), .code(""), .text("z"), .softBreak, .text("w")]
        )
        let digits = (0 ..< 2000).map { "\($0 % 10)" }
        XCTAssertEqual(MarkdownEditingEngine.normalized(digits.map(MarkdownInline.text)), [.text(digits.joined())])
    }

    func testInlineCommandsMeasureNestedImagesAndSurrogatePairs() {
        let document = MarkdownDocument(blocks: [.paragraph([
            .text("👍"),
            .image(source: "i.png", title: nil, children: [.text("alt")]),
            .strong([.text("b😀c")]),
            .softBreak,
            .link(destination: "https://example.com", title: nil, children: [.emphasis([.text("é")])])
        ])])
        let result = MarkdownEditingEngine.apply(
            .toggleInline(.strikethrough),
            to: document,
            selection: MarkdownLogicalSelection(path: .block(0), utf16Offset: 4, utf16Length: 5)
        )
        XCTAssertEqual(result.document.blocks, [.paragraph([
            .text("👍"),
            .image(source: "i.png", title: nil, children: [.text("alt")]),
            .strong([.text("b")]),
            .strikethrough([.strong([.text("😀c")]), .softBreak, .link(destination: "https://example.com", title: nil, children: [.emphasis([.text("é")])])])
        ])])
    }

    func testListNumbersStayWithinWhatMarkdownSupports() {
        let maximum = MarkdownWriter.maximumListNumber
        let bullets = MarkdownDocument(markdown: "- a\n- b\n- c")
        for (start, expected) in [(Int.max, maximum), (maximum, maximum), (Int.min, 0)] {
            let numbered = MarkdownEditingEngine.apply(
                .convertList(.ordered(start: start)), to: bullets, selection: MarkdownLogicalSelection(path: .block(0))
            ).document
            guard case let .list(list)? = numbered.blocks.first else {
                return XCTFail("Expected a list")
            }
            XCTAssertEqual(list.kind, .ordered(start: expected))
            XCTAssertEqual(MarkdownDocument(markdown: numbered.markdown), numbered)
        }

        // The items after the lifted one start a list of their own.
        let items = ["a", "b", "c"].map { MarkdownListItem(blocks: [.paragraph([.text($0)])]) }
        let list = MarkdownList(kind: .ordered(start: .max), isTight: true, items: items)
        let lifted = MarkdownEditingEngine.apply(
            .convertList(.ordered(start: 1)),
            to: MarkdownDocument(blocks: [.list(list)]),
            selection: MarkdownLogicalSelection(path: .listItemBlock(list: .block(0), item: 1, block: 0))
        ).document
        guard case let .list(following)? = lifted.blocks.last else {
            return XCTFail("Expected a list")
        }
        XCTAssertEqual(following.kind, .ordered(start: maximum))
    }

    func testCommandsNestNoDeeperThanTheParser() {
        let limit = MarkdownCMark.maximumNestingDepth / MarkdownCMark.quoteNestingLevels
        let document = MarkdownDocument(markdown: String(repeating: ">", count: limit) + " text")
        let path = (0 ..< limit).reduce(MarkdownLogicalPath.block(0)) { path, _ in .blockquote(parent: path, child: 0) }
        let selection = MarkdownLogicalSelection(path: path, utf16Offset: 0, utf16Length: 4)
        for command in [MarkdownEditorCommand.setLink(destination: "a", title: nil), .toggleInline(.strong)] {
            XCTAssertEqual(MarkdownEditingEngine.apply(command, to: document, selection: selection).document, document)
            XCTAssertFalse(MarkdownEditingEngine.changesDocument(command, in: document, selection: selection))
        }
        XCTAssertNil(MarkdownEditingEngine.apply(.blockquote, toParagraphAt: path, in: document))
        XCTAssertNotEqual(MarkdownEditingEngine.apply(.convertBlock(.heading(.one)), to: document, selection: selection).document, document)
    }

    func testTablesAreInsertedOnlyInSizesThatMarkdownSupports() {
        let limit = MarkdownWriter.maximumTableColumnCount
        let document = MarkdownDocument(markdown: "text")
        let selection = MarkdownLogicalSelection(path: .block(0))
        for (columns, bodyRows) in [(limit + 1, 0), (.max, 0), (1, .max), (.max, .max), (0, 1), (1, -1)] {
            let command = MarkdownEditorCommand.insertTable(columns: columns, bodyRows: bodyRows)
            XCTAssertEqual(MarkdownEditingEngine.apply(command, to: document, selection: selection).document, document)
        }
        let widest = MarkdownEditingEngine.apply(.insertTable(columns: limit, bodyRows: 0), to: document, selection: selection)
        XCTAssertEqual(widest.document.blocks.count, 2)
        let wider = MarkdownEditingEngine.apply(
            .insertTableColumn, to: widest.document, selection: MarkdownLogicalSelection(path: .tableCell(table: .block(1), row: 0, column: 0))
        )
        XCTAssertEqual(wider.document, widest.document)
    }

    func testNoOpEditsKeepSharingTheOriginalBlockStorage() {
        let document = MarkdownDocument(markdown: """
        Intro

        > - First
        >   - Nested

        | A | B |
        | :-: | --- |
        | one | two |
        """)
        let cases: [(MarkdownEditorCommand, MarkdownLogicalPath)] = [
            (.toggleTask, .listItemBlock(list: .blockquote(parent: .block(1), child: 0), item: 0, block: 0)),
            (.toggleTask, .listItemBlock(
                list: .listItemBlock(list: .blockquote(parent: .block(1), child: 0), item: 0, block: 1), item: 0, block: 0
            )),
            (.setTableColumnAlignment(.center), .tableCell(table: .block(2), row: 1, column: 0))
        ]
        for (command, path) in cases {
            let result = MarkdownEditingEngine.apply(command, to: document, selection: MarkdownLogicalSelection(path: path))
            XCTAssertEqual(result.document, document, "\(command)")
            XCTAssertTrue(sharesStorage(result.document.blocks, document.blocks), "\(command) copied the unchanged document")
        }

        let changed = MarkdownEditingEngine.apply(
            .setTableColumnAlignment(.right),
            to: document,
            selection: MarkdownLogicalSelection(path: .tableCell(table: .block(2), row: 1, column: 0))
        )
        guard case let .table(table) = changed.document.blocks[2] else {
            return XCTFail("Expected a table")
        }
        XCTAssertEqual(table.alignments, [.right, .none])
        XCTAssertEqual(changed.document.blocks[..<2], document.blocks[..<2])
    }

    private func sharesStorage(_ lhs: [MarkdownBlock], _ rhs: [MarkdownBlock]) -> Bool {
        lhs.withUnsafeBufferPointer { lhs in
            rhs.withUnsafeBufferPointer { rhs in lhs.baseAddress == rhs.baseAddress }
        }
    }

    func testStructuralPrechecksOnlyRejectCommandsThatCannotChangeTheDocument() {
        let document = MarkdownDocument(markdown: """
        Plain

        - First
        - Second
          - Nested

        > - [ ] Quoted task

        | A | B |
        | --- | --- |
        | one | two |
        """)
        let paths: [MarkdownLogicalPath] = [
            .block(0),
            .listItemBlock(list: .block(1), item: 0, block: 0),
            .listItemBlock(list: .block(1), item: 1, block: 0),
            .listItemBlock(list: .listItemBlock(list: .block(1), item: 1, block: 1), item: 0, block: 0),
            .listItemBlock(list: .blockquote(parent: .block(2), child: 0), item: 0, block: 0),
            .tableCell(table: .block(3), row: 0, column: 0),
            .tableCell(table: .block(3), row: 1, column: 1)
        ]
        let commands: [MarkdownEditorCommand] = [
            .toggleTask, .indent, .outdent,
            .insertTableRow, .deleteTableRow, .moveTableRow(.backward), .moveTableRow(.forward),
            .insertTableColumn, .deleteTableColumn, .moveTableColumn(.backward), .moveTableColumn(.forward),
            .setTableColumnAlignment(.center)
        ]
        var rejected = 0
        for path in paths {
            for command in commands {
                let selection = MarkdownLogicalSelection(path: path, utf16Offset: 1)
                guard !MarkdownEditingEngine.mayChange(command, selection: selection) else {
                    continue
                }
                rejected += 1
                XCTAssertEqual(
                    MarkdownEditingEngine.apply(command, to: document, selection: selection).document, document,
                    "\(command) at \(path)"
                )
            }
        }
        XCTAssertGreaterThan(rejected, 0)
    }

    func testInlineStyleCommandsToggleEveryStyle() {
        let styles: [(MarkdownInlineStyle, MarkdownInline)] = [
            (.emphasis, .emphasis([.text("word")])),
            (.strong, .strong([.text("word")])),
            (.strikethrough, .strikethrough([.text("word")])),
            (.code, .code("word"))
        ]

        for (style, expected) in styles {
            let document = paragraph("word")
            let selection = MarkdownLogicalSelection(path: .block(0), utf16Length: 4)
            let applied = MarkdownEditingEngine.apply(.toggleInline(style), to: document, selection: selection)
            XCTAssertEqual(applied.document.blocks, [.paragraph([expected])])
            XCTAssertEqual(applied.selection, selection)

            let removed = MarkdownEditingEngine.apply(.toggleInline(style), to: applied.document, selection: selection)
            XCTAssertEqual(removed.document, document)
        }
    }

    func testAdjacentStylesAndBoundaryWhitespaceRoundTrip() {
        for style in [MarkdownInlineStyle.strong, .emphasis, .strikethrough] {
            let first = MarkdownEditingEngine.apply(
                .toggleInline(style),
                to: paragraph("helloworld"),
                selection: .init(path: .block(0), utf16Length: 5)
            )
            let second = MarkdownEditingEngine.apply(
                .toggleInline(style),
                to: first.document,
                selection: .init(path: .block(0), utf16Offset: 5, utf16Length: 5)
            )
            XCTAssertEqual(MarkdownDocument(markdown: second.document.markdown), second.document)
            let whitespace = MarkdownEditingEngine.apply(
                .toggleInline(style),
                to: paragraph("hello world"),
                selection: .init(path: .block(0), utf16Length: 6)
            )
            XCTAssertEqual(MarkdownDocument(markdown: whitespace.document.markdown), whitespace.document)
        }
    }

    func testStyleRemovalFindsNestedWrappers() {
        let document = MarkdownDocument(blocks: [.paragraph([.emphasis([.strong([.text("hello")])])])])
        let result = MarkdownEditingEngine.apply(
            .toggleInline(.strong),
            to: document,
            selection: .init(path: .block(0), utf16Length: 5)
        )
        XCTAssertEqual(result.document.blocks, [.paragraph([.emphasis([.text("hello")])])])
        XCTAssertEqual(MarkdownDocument(markdown: result.document.markdown), result.document)
    }

    func testChangingLinkReplacesExistingDestination() {
        let document = MarkdownDocument(markdown: "[hello](/old)")
        let result = MarkdownEditingEngine.apply(
            .setLink(destination: "/new", title: nil),
            to: document,
            selection: .init(path: .block(0), utf16Length: 5)
        )
        XCTAssertEqual(result.document, MarkdownDocument(markdown: "[hello](/new)"))
        XCTAssertEqual(MarkdownDocument(markdown: result.document.markdown), result.document)
    }

    func testFormattingAfterImageUsesAttachmentWidth() {
        let document = MarkdownDocument(markdown: "![long alt](image.png)hello world")
        let result = MarkdownEditingEngine.apply(
            .toggleInline(.strong),
            to: document,
            selection: .init(path: .block(0), utf16Offset: 1, utf16Length: 5)
        )
        XCTAssertEqual(result.document, MarkdownDocument(markdown: "![long alt](image.png)**hello** world"))
    }

    func testInlineCodeLeavesImagesOutsideAndKeepsLinks() {
        // Each image counts as one UTF-16 unit of the paragraph's text.
        let cases: [(source: String, length: Int, expected: String)] = [
            ("a![alt](i.png)b", 3, "`a`![alt](i.png)`b`"),
            ("a [b](/u) c", 5, "`a `[`b`](/u)` c`"),
            ("a [b ![alt](i.png)](/u)", 5, "`a `[`b `![alt](i.png)](/u)")
        ]
        for (source, length, expected) in cases {
            let document = MarkdownDocument(markdown: source)
            let result = MarkdownEditingEngine.apply(
                .toggleInline(.code),
                to: document,
                selection: MarkdownLogicalSelection(path: .block(0), utf16Length: length)
            )
            XCTAssertEqual(result.document, MarkdownDocument(markdown: expected), source)
            XCTAssertFalse(result.document.markdown.contains("\u{FFFC}"), source)
            XCTAssertEqual(MarkdownDocument(markdown: result.document.markdown), result.document, source)
        }
    }

    func testMultiLineCodeBlockConvertsToParagraphLinesOrSingleLineHeading() {
        let code = MarkdownDocument(markdown: "```\nfirst line\n  second *line*\n\nlast\n```")
        let selection = MarkdownLogicalSelection(path: .block(0))

        let paragraph = MarkdownEditingEngine.apply(.convertBlock(.paragraph), to: code, selection: selection)
        XCTAssertEqual(paragraph.document.blocks, [
            .paragraph([.text("first line"), .lineBreak, .text("second *line*")]),
            .paragraph([.text("last")])
        ])
        XCTAssertEqual(MarkdownDocument(markdown: paragraph.document.markdown), paragraph.document)

        let heading = MarkdownEditingEngine.apply(.convertBlock(.heading(.two)), to: code, selection: selection)
        XCTAssertEqual(heading.document.blocks, [.heading(level: .two, content: [.text("first line second *line* last")])])
        XCTAssertEqual(MarkdownDocument(markdown: heading.document.markdown), heading.document)

        let softBreaks = MarkdownDocument(markdown: "a *b\nc* d")
        let joined = MarkdownEditingEngine.apply(.convertBlock(.heading(.one)), to: softBreaks, selection: selection)
        XCTAssertEqual(joined.document, MarkdownDocument(markdown: "# a *b c* d"))
        XCTAssertEqual(MarkdownDocument(markdown: joined.document.markdown), joined.document)
    }

    func testCodeAndHTMLBlocksConvertToOneParagraphPerRunOfLines() {
        let cases: [(name: String, block: MarkdownBlock, expected: [MarkdownBlock])] = [
            ("indented line", .codeBlock(info: nil, content: "a\n\n    b\n"), [
                .paragraph([.text("a")]),
                .paragraph([.text("b")])
            ]),
            ("several blank lines", .codeBlock(info: nil, content: "a\nb\n\n\nc\n"), [
                .paragraph([.text("a"), .lineBreak, .text("b")]),
                .paragraph([.text("c")])
            ]),
            ("edge blank lines", .codeBlock(info: nil, content: "\n\na\n\n"), [.paragraph([.text("a")])]),
            ("only blank lines", .codeBlock(info: nil, content: "\n \n"), [.paragraph([])]),
            ("HTML block", .html("<pre>\na\n\nb\n</pre>\n"), [
                .paragraph([.text("<pre>"), .lineBreak, .text("a")]),
                .paragraph([.text("b"), .lineBreak, .text("</pre>")])
            ])
        ]
        for (name, block, expected) in cases {
            let document = MarkdownDocument(blocks: [.paragraph([.text("before")]), block, .paragraph([.text("after")])])
            let result = MarkdownEditingEngine.apply(
                .convertBlock(.paragraph),
                to: document,
                selection: MarkdownLogicalSelection(path: .block(1))
            )
            XCTAssertEqual(result.document.blocks, [.paragraph([.text("before")])] + expected + [.paragraph([.text("after")])], name)
            // An empty paragraph writes no Markdown, so it is the one result a reload drops.
            if expected != [.paragraph([])] {
                XCTAssertEqual(MarkdownDocument(markdown: result.document.markdown), result.document, name)
            }
        }
    }

    func testCodeBlockConvertedToParagraphsKeepsTheCaretOnItsLine() {
        // Lines: "a" at 0, "" at 2, "  bc  " at 3, "d" at 10, then the empty line after the final newline at 12.
        let document = MarkdownDocument(blocks: [.codeBlock(info: nil, content: "a\n\n  bc  \nd\n")])
        let expectedBlocks: [MarkdownBlock] = [
            .paragraph([.text("a")]),
            .paragraph([.text("bc"), .lineBreak, .text("d")])
        ]
        let cases: [(caret: Int, expected: MarkdownLogicalSelection)] = [
            (1, MarkdownLogicalSelection(path: .block(0), utf16Offset: 1)),
            (2, MarkdownLogicalSelection(path: .block(1), utf16Offset: 0)),
            // In leading whitespace, the caret stays before the line's text.
            (3, MarkdownLogicalSelection(path: .block(1), utf16Offset: 0)),
            (4, MarkdownLogicalSelection(path: .block(1), utf16Offset: 0)),
            (6, MarkdownLogicalSelection(path: .block(1), utf16Offset: 1)),
            (9, MarkdownLogicalSelection(path: .block(1), utf16Offset: 4)),
            (11, MarkdownLogicalSelection(path: .block(1), utf16Offset: 4)),
            (12, MarkdownLogicalSelection(path: .block(1), utf16Offset: 4))
        ]
        for (caret, expected) in cases {
            let result = MarkdownEditingEngine.apply(
                .convertBlock(.paragraph),
                to: document,
                selection: MarkdownLogicalSelection(path: .block(0), utf16Offset: caret)
            )
            XCTAssertEqual(result.document.blocks, expectedBlocks, "caret \(caret)")
            XCTAssertEqual(result.selection, expected, "caret \(caret)")
        }

        let nested = MarkdownDocument(blocks: [.blockquote([.paragraph([.text("q")]), .codeBlock(info: nil, content: "a\n\nb\n")])])
        let result = MarkdownEditingEngine.apply(
            .convertBlock(.paragraph),
            to: nested,
            selection: MarkdownLogicalSelection(path: .blockquote(parent: .block(0), child: 1), utf16Offset: 4)
        )
        XCTAssertEqual(result.document.blocks, [.blockquote([.paragraph([.text("q")]), .paragraph([.text("a")]), .paragraph([.text("b")])])])
        XCTAssertEqual(result.selection, MarkdownLogicalSelection(path: .blockquote(parent: .block(0), child: 2), utf16Offset: 1))
    }

    func testParagraphNeverSavesWithTrailingHardBreak() {
        let document = MarkdownDocument(blocks: [
            .paragraph([.text("a"), .lineBreak]),
            .paragraph([.strong([.text("b"), .lineBreak])]),
            .paragraph([.text("c"), .lineBreak, .text("d")])
        ])
        XCTAssertEqual(document.markdown, "a\n\n**b**\n\nc\\\nd\n")
        XCTAssertEqual(MarkdownDocument(markdown: document.markdown), MarkdownDocument(blocks: [
            .paragraph([.text("a")]),
            .paragraph([.strong([.text("b")])]),
            .paragraph([.text("c"), .lineBreak, .text("d")])
        ]))
    }

    func testInlineCodeCanBePartiallyUnformatted() {
        let document = MarkdownDocument(markdown: "`hello world`")
        let result = MarkdownEditingEngine.apply(
            .toggleInline(.code),
            to: document,
            selection: .init(path: .block(0), utf16Offset: 6, utf16Length: 5)
        )
        XCTAssertEqual(result.document.blocks, [.paragraph([.code("hello "), .text("world")])])
        XCTAssertEqual(MarkdownDocument(markdown: result.document.markdown), result.document)
    }

    func testSerializationNormalizesNativeFormattingRuns() {
        let document = MarkdownDocument(blocks: [.paragraph([
            .strong([.text("hello")]), .strong([.text(" world ")]), .text("tail")
        ])])
        XCTAssertEqual(MarkdownDocument(markdown: document.markdown), MarkdownDocument(markdown: "**hello world** tail"))
    }

    func testBlockConversionCoversParagraphHeadingsQuoteAndCode() {
        let selection = MarkdownLogicalSelection(path: .block(0), utf16Offset: 1)
        let heading = MarkdownEditingEngine.apply(.convertBlock(.heading(.six)), to: paragraph("value"), selection: selection)
        XCTAssertEqual(heading.document.blocks, [.heading(level: .six, content: [.text("value")])])

        let paragraph = MarkdownEditingEngine.apply(.convertBlock(.paragraph), to: heading.document, selection: selection)
        XCTAssertEqual(paragraph.document, self.paragraph("value"))

        let quote = MarkdownEditingEngine.apply(.convertBlock(.blockquote), to: paragraph.document, selection: selection)
        XCTAssertEqual(quote.document.blocks, [.blockquote([.paragraph([.text("value")])])])
        XCTAssertEqual(quote.selection.path, .blockquote(parent: .block(0), child: 0))

        let code = MarkdownEditingEngine.apply(.convertBlock(.code(info: "swift")), to: paragraph.document, selection: selection)
        XCTAssertEqual(code.document.blocks, [.codeBlock(info: "swift", content: "value")])
    }

    func testTaskListOnAPlainItemInAMixedListMakesItATask() {
        let document = MarkdownDocument(markdown: "- [x] a\n- b")
        let selection = MarkdownLogicalSelection(path: .listItemBlock(list: .block(0), item: 1, block: 0), utf16Offset: 1)
        XCTAssertFalse(MarkdownEditingEngine.styleIsActive(.convertList(.task), in: document, selection: selection))

        let result = MarkdownEditingEngine.apply(.convertList(.task), to: document, selection: selection)
        guard case let .list(list)? = result.document.blocks.first else {
            return XCTFail("The items should stay in one list")
        }
        XCTAssertEqual(result.document.blocks.count, 1)
        XCTAssertEqual(list.items.map { $0.taskState != nil }, [true, true], "The plain item becomes a task")
        XCTAssertTrue(MarkdownEditingEngine.styleIsActive(.convertList(.task), in: result.document, selection: result.selection))
    }

    func testActiveBlockAndListStylesToggleOff() {
        let quotedItem = MarkdownLogicalPath.listItemBlock(list: .blockquote(parent: .block(0), child: 0), item: 0, block: 0)
        let cases: [(MarkdownEditorCommand, String, MarkdownLogicalPath, String, MarkdownLogicalPath)] = [
            (.convertBlock(.blockquote), "> a", .blockquote(parent: .block(0), child: 0), "a", .block(0)),
            (.convertBlock(.blockquote), "> a\n>\n> b\n>\n> c", .blockquote(parent: .block(0), child: 1), "> a\n\nb\n\n> c", .block(1)),
            (.convertBlock(.blockquote), "> - a", quotedItem, "- a", .listItemBlock(list: .block(0), item: 0, block: 0)),
            (.convertBlock(.heading(.two)), "## a", .block(0), "a", .block(0)),
            (.convertList(.unordered), "- a\n- b\n- c", .listItemBlock(list: .block(0), item: 1, block: 0), "- a\n\nb\n\n- c", .block(1)),
            (.convertList(.ordered(start: 1)), "3. a\n4. b\n5. c", .listItemBlock(list: .block(0), item: 1, block: 0), "3. a\n\nb\n\n5. c", .block(1)),
            (.convertList(.task), "- [ ] a\n- [x] b", .listItemBlock(list: .block(0), item: 0, block: 0), "a\n\n- [x] b", .block(0)),
            (
                .convertList(.unordered), "- a\n  - b\n  - c",
                .listItemBlock(list: .listItemBlock(list: .block(0), item: 0, block: 1), item: 0, block: 0),
                "- a\n\n  b\n\n  - c", .listItemBlock(list: .block(0), item: 0, block: 1)
            )
        ]
        for (command, source, path, expected, restoredPath) in cases {
            let document = MarkdownDocument(markdown: source)
            let selection = MarkdownLogicalSelection(path: path, utf16Offset: 1)
            XCTAssertTrue(MarkdownEditingEngine.styleIsActive(command, in: document, selection: selection), source)
            let result = MarkdownEditingEngine.apply(command, to: document, selection: selection)
            XCTAssertEqual(result.document, MarkdownDocument(markdown: expected), source)
            XCTAssertEqual(MarkdownDocument(markdown: result.document.markdown), result.document, source)
            XCTAssertEqual(result.selection, MarkdownLogicalSelection(path: restoredPath, utf16Offset: 1), source)
            // A nested item lifted into its parent item is still in the parent's list.
            let liftedIntoParentList = if case .convertList = command, case .listItemBlock = restoredPath {
                true
            } else {
                false
            }
            XCTAssertEqual(
                MarkdownEditingEngine.styleIsActive(command, in: result.document, selection: result.selection),
                liftedIntoParentList,
                source
            )
        }

        let heading = MarkdownDocument(markdown: "## a")
        let selection = MarkdownLogicalSelection(path: .block(0))
        XCTAssertFalse(MarkdownEditingEngine.styleIsActive(.convertBlock(.heading(.three)), in: heading, selection: selection))
        XCTAssertEqual(
            MarkdownEditingEngine.apply(.convertBlock(.heading(.three)), to: heading, selection: selection).document,
            MarkdownDocument(markdown: "### a")
        )
    }

    func testListConversionsAndTaskToggle() {
        let selection = MarkdownLogicalSelection(path: .block(0), utf16Offset: 2)
        let task = MarkdownEditingEngine.apply(.convertList(.task), to: paragraph("todo"), selection: selection)
        let itemPath = MarkdownLogicalPath.listItemBlock(list: .block(0), item: 0, block: 0)
        XCTAssertEqual(task.selection.path, itemPath)
        XCTAssertEqual(task.selection.utf16Offset, 2)

        let checked = MarkdownEditingEngine.apply(.toggleTask, to: task.document, selection: task.selection)
        XCTAssertEqual(list(in: checked.document).items[0].taskState, .checked)

        let ordered = MarkdownEditingEngine.apply(.convertList(.ordered(start: 4)), to: checked.document, selection: checked.selection)
        XCTAssertEqual(list(in: ordered.document).kind, .ordered(start: 4))
        XCTAssertNil(list(in: ordered.document).items[0].taskState)

        let unordered = MarkdownEditingEngine.apply(.convertList(.unordered), to: ordered.document, selection: ordered.selection)
        XCTAssertEqual(list(in: unordered.document).kind, .unordered)
    }

    func testIndentAndOutdentNestedListRestorePath() {
        let document = MarkdownDocument(blocks: [
            .list(MarkdownList(kind: .unordered, isTight: true, items: [
                MarkdownListItem(blocks: [.paragraph([.text("first")])]),
                MarkdownListItem(blocks: [.paragraph([.text("second")])])
            ]))
        ])
        let selection = MarkdownLogicalSelection(
            path: .listItemBlock(list: .block(0), item: 1, block: 0),
            utf16Offset: 3
        )

        let indented = MarkdownEditingEngine.apply(.indent, to: document, selection: selection)
        let nestedListPath = MarkdownLogicalPath.listItemBlock(list: .block(0), item: 0, block: 1)
        XCTAssertEqual(indented.selection.path, .listItemBlock(list: nestedListPath, item: 0, block: 0))
        XCTAssertEqual(list(in: indented.document).items.count, 1)

        let outdented = MarkdownEditingEngine.apply(.outdent, to: indented.document, selection: indented.selection)
        XCTAssertEqual(outdented.document, document)
        XCTAssertEqual(outdented.selection.path, selection.path)
        XCTAssertEqual(outdented.selection.utf16Offset, 3)
    }

    func testOutdentingNestedItemAdoptsFollowingSiblingsAsChildren() {
        let cases: [(source: String, expected: String)] = [
            ("- A\n  - B\n  - C\n", "- A\n- B\n  - C\n"),
            ("1. A\n   1. B\n   2. C\n   3. D\n", "1. A\n2. B\n   1. C\n   2. D\n"),
            ("- A\n  - B\n    - B1\n  - C\n", "- A\n- B\n  - B1\n  - C\n"),
            ("- A\n  - X\n  - B\n  - C\n", "- A\n  - X\n- B\n  - C\n")
        ]
        for (source, expected) in cases {
            let document = MarkdownDocument(markdown: source)
            let nestedList = MarkdownLogicalPath.listItemBlock(list: .block(0), item: 0, block: 1)
            let movedIndex = source.contains("X") ? 1 : 0
            let selection = MarkdownLogicalSelection(
                path: .listItemBlock(list: nestedList, item: movedIndex, block: 0),
                utf16Offset: 1
            )
            let result = MarkdownEditingEngine.apply(.outdent, to: document, selection: selection)
            XCTAssertEqual(result.document, MarkdownDocument(markdown: expected), source)
            XCTAssertEqual(
                result.selection,
                MarkdownLogicalSelection(path: .listItemBlock(list: .block(0), item: 1, block: 0), utf16Offset: 1),
                source
            )
        }
    }

    func testOutdentingTopLevelItemTurnsItIntoParagraphBetweenListParts() {
        let cases: [(source: String, path: MarkdownLogicalPath, expected: String, expectedPath: MarkdownLogicalPath)] = [
            ("- A\n- B\n- C\n", .listItemBlock(list: .block(0), item: 1, block: 0), "- A\n\nB\n\n- C\n", .block(1)),
            ("- [x] A\n- B\n", .listItemBlock(list: .block(0), item: 0, block: 0), "A\n\n- B\n", .block(0)),
            ("3. A\n4. B\n5. C\n", .listItemBlock(list: .block(0), item: 1, block: 0), "3. A\n\nB\n\n5. C\n", .block(1)),
            ("- A\n  - A1\n", .listItemBlock(list: .block(0), item: 0, block: 0), "A\n\n- A1\n", .block(0)),
            ("> - A\n> - B\n", .listItemBlock(list: .blockquote(parent: .block(0), child: 0), item: 1, block: 0), "> - A\n>\n> B\n", .blockquote(parent: .block(0), child: 1))
        ]
        for (source, path, expected, expectedPath) in cases {
            let selection = MarkdownLogicalSelection(path: path, utf16Offset: 1)
            XCTAssertTrue(MarkdownEditingEngine.mayChange(.outdent, selection: selection), source)
            let result = MarkdownEditingEngine.apply(.outdent, to: MarkdownDocument(markdown: source), selection: selection)
            XCTAssertEqual(result.document, MarkdownDocument(markdown: expected), source)
            XCTAssertEqual(result.selection, MarkdownLogicalSelection(path: expectedPath, utf16Offset: 1), source)
        }
    }

    func testIndentAndOutdentPreserveDescendantSelectionAndAllowFurtherEditing() {
        let itemPath = MarkdownLogicalPath.listItemBlock(list: .block(0), item: 1, block: 0)
        let nestedListPath = MarkdownLogicalPath.listItemBlock(list: .block(0), item: 0, block: 1)
        let movedItemPath = MarkdownLogicalPath.listItemBlock(list: nestedListPath, item: 0, block: 0)
        let cases: [(MarkdownBlock, MarkdownLogicalPath, MarkdownLogicalPath)] = [
            (
                .blockquote([.blockquote([.paragraph([.text("second")])])]),
                .blockquote(parent: .blockquote(parent: itemPath, child: 0), child: 0),
                .blockquote(parent: .blockquote(parent: movedItemPath, child: 0), child: 0)
            ),
            (
                .table(MarkdownTable(alignments: [.none], header: .init(cells: [cell("second")]), rows: [])),
                .tableCell(table: itemPath, row: 0, column: 0),
                .tableCell(table: movedItemPath, row: 0, column: 0)
            )
        ]
        for (block, originalPath, movedPath) in cases {
            let document = MarkdownDocument(blocks: [.list(MarkdownList(kind: .unordered, isTight: true, items: [
                .init(blocks: [.paragraph([.text("first")])]),
                .init(blocks: [block])
            ]))])
            let selection = MarkdownLogicalSelection(path: originalPath, utf16Offset: 1, utf16Length: 3)
            let indented = MarkdownEditingEngine.apply(.indent, to: document, selection: selection)
            XCTAssertEqual(indented.selection, .init(path: movedPath, utf16Offset: 1, utf16Length: 3))
            let formatted = MarkdownEditingEngine.apply(.toggleInline(.strong), to: indented.document, selection: indented.selection)
            XCTAssertNotEqual(formatted.document, indented.document)

            let outdented = MarkdownEditingEngine.apply(.outdent, to: indented.document, selection: indented.selection)
            XCTAssertEqual(outdented.document, document)
            XCTAssertEqual(outdented.selection, selection)
            let formattedAfterOutdent = MarkdownEditingEngine.apply(.toggleInline(.strong), to: outdented.document, selection: outdented.selection)
            XCTAssertNotEqual(formattedAfterOutdent.document, outdented.document)
        }
    }

    func testLinkCommandsAndImageInsertion() {
        let selection = MarkdownLogicalSelection(path: .block(0), utf16Offset: 1, utf16Length: 3)
        let linked = MarkdownEditingEngine.apply(
            .setLink(destination: "/target", title: "Title"),
            to: paragraph("hello"),
            selection: selection
        )
        XCTAssertEqual(linked.document.blocks, [
            .paragraph([.text("h"), .link(destination: "/target", title: "Title", children: [.text("ell")]), .text("o")])
        ])
        let unlinked = MarkdownEditingEngine.apply(.removeLink, to: linked.document, selection: selection)
        XCTAssertEqual(unlinked.document, paragraph("hello"))

        let image = MarkdownEditingEngine.apply(
            .insertImage(source: "image.png", title: nil, alt: "cat"),
            to: paragraph("hello"),
            selection: selection
        )
        XCTAssertEqual(image.document.blocks, [
            .paragraph([.text("h"), .image(source: "image.png", title: nil, children: [.text("cat")]), .text("o")])
        ])
        XCTAssertEqual(image.selection.utf16Offset, 2)
        XCTAssertEqual(image.selection.utf16Length, 0)
    }

    func testStructuralInsertionsRestoreSelectionToNewBlock() {
        let selection = MarkdownLogicalSelection(path: .block(0), utf16Offset: 1)
        let breakResult = MarkdownEditingEngine.apply(.insertThematicBreak, to: paragraph("a"), selection: selection)
        XCTAssertEqual(breakResult.document.blocks, [.paragraph([.text("a")]), .thematicBreak])
        XCTAssertEqual(breakResult.selection, MarkdownLogicalSelection(path: .block(1), utf16Offset: 1), "The caret goes after the rule")

        let tableResult = MarkdownEditingEngine.apply(.insertTable(columns: 2, bodyRows: 1), to: paragraph("a"), selection: selection)
        guard case let .table(table) = tableResult.document.blocks.last else {
            return XCTFail("Expected table")
        }
        XCTAssertEqual(table.alignments, [.none, .none])
        XCTAssertEqual(table.header.cells.count, 2)
        XCTAssertEqual(table.rows.count, 1)
        XCTAssertEqual(tableResult.selection.path, .tableCell(table: .block(1), row: 0, column: 0))
    }

    func testTableRowCommandsAndAlignment() {
        let document = tableDocument()
        let selection = MarkdownLogicalSelection(path: .tableCell(table: .block(0), row: 1, column: 0))

        let inserted = MarkdownEditingEngine.apply(.insertTableRow, to: document, selection: selection)
        XCTAssertEqual(table(in: inserted.document).rows.count, 3)
        XCTAssertEqual(inserted.selection.path, .tableCell(table: .block(0), row: 2, column: 0))

        let moved = MarkdownEditingEngine.apply(.moveTableRow(.forward), to: document, selection: selection)
        XCTAssertEqual(cellText(table(in: moved.document).rows[1].cells[0]), "a")
        XCTAssertEqual(moved.selection.path, .tableCell(table: .block(0), row: 2, column: 0))

        let aligned = MarkdownEditingEngine.apply(.setTableColumnAlignment(.right), to: document, selection: selection)
        XCTAssertEqual(table(in: aligned.document).alignments[0], .right)

        let deleted = MarkdownEditingEngine.apply(.deleteTableRow, to: document, selection: selection)
        XCTAssertEqual(table(in: deleted.document).rows.count, 1)
    }

    func testTableColumnCommandsRestoreSelectedColumn() {
        let document = tableDocument()
        let selection = MarkdownLogicalSelection(path: .tableCell(table: .block(0), row: 1, column: 0))

        let inserted = MarkdownEditingEngine.apply(.insertTableColumn, to: document, selection: selection)
        XCTAssertEqual(table(in: inserted.document).alignments.count, 3)
        XCTAssertEqual(inserted.selection.path, .tableCell(table: .block(0), row: 1, column: 1))

        let moved = MarkdownEditingEngine.apply(.moveTableColumn(.forward), to: document, selection: selection)
        XCTAssertEqual(cellText(table(in: moved.document).header.cells[1]), "H1")
        XCTAssertEqual(moved.selection.path, .tableCell(table: .block(0), row: 1, column: 1))

        let deleted = MarkdownEditingEngine.apply(.deleteTableColumn, to: document, selection: selection)
        XCTAssertEqual(table(in: deleted.document).alignments.count, 1)
        XCTAssertEqual(deleted.selection.path, .tableCell(table: .block(0), row: 1, column: 0))
    }

    func testNestedBlockquoteAndTableCellPaths() {
        let quote = MarkdownDocument(blocks: [.blockquote([.paragraph([.text("inside")])])])
        let quoteSelection = MarkdownLogicalSelection(
            path: .blockquote(parent: .block(0), child: 0),
            utf16Length: 6
        )
        let strong = MarkdownEditingEngine.apply(.toggleInline(.strong), to: quote, selection: quoteSelection)
        XCTAssertEqual(strong.document.blocks, [.blockquote([.paragraph([.strong([.text("inside")])])])])

        let tableDocument = tableDocument()
        let cellSelection = MarkdownLogicalSelection(
            path: .tableCell(table: .block(0), row: 1, column: 0),
            utf16Length: 1
        )
        let emphasis = MarkdownEditingEngine.apply(.toggleInline(.emphasis), to: tableDocument, selection: cellSelection)
        XCTAssertEqual(table(in: emphasis.document).rows[0].cells[0].content, [.emphasis([.text("a")])])
    }

    func testInvalidPathsAndUTF16RangesAreNoOps() {
        let document = paragraph("A👩🏽‍💻B")
        let invalidPath = MarkdownLogicalSelection(path: .block(2), utf16Length: 1)
        XCTAssertEqual(
            MarkdownEditingEngine.apply(.toggleInline(.strong), to: document, selection: invalidPath),
            MarkdownEditingResult(document: document, selection: invalidPath)
        )

        let splitGrapheme = MarkdownLogicalSelection(path: .block(0), utf16Offset: 2, utf16Length: 1)
        XCTAssertEqual(
            MarkdownEditingEngine.apply(.toggleInline(.strong), to: document, selection: splitGrapheme),
            MarkdownEditingResult(document: document, selection: splitGrapheme)
        )

        let outOfBounds = MarkdownLogicalSelection(path: .block(0), utf16Offset: 50, utf16Length: 1)
        XCTAssertEqual(
            MarkdownEditingEngine.apply(.setLink(destination: "/", title: nil), to: document, selection: outOfBounds),
            MarkdownEditingResult(document: document, selection: outOfBounds)
        )

        XCTAssertEqual(
            MarkdownEditingEngine.apply(.insertThematicBreak, to: document, selection: outOfBounds),
            MarkdownEditingResult(document: document, selection: outOfBounds)
        )
    }

    private func paragraph(_ text: String) -> MarkdownDocument {
        MarkdownDocument(blocks: [.paragraph([.text(text)])])
    }

    private func list(in document: MarkdownDocument) -> MarkdownList {
        guard case let .list(list) = document.blocks[0] else {
            fatalError("Expected list")
        }
        return list
    }

    private func table(in document: MarkdownDocument) -> MarkdownTable {
        guard case let .table(table) = document.blocks[0] else {
            fatalError("Expected table")
        }
        return table
    }

    private func tableDocument() -> MarkdownDocument {
        MarkdownDocument(blocks: [.table(MarkdownTable(
            alignments: [.left, .right],
            header: MarkdownTableRow(cells: [cell("H1"), cell("H2")]),
            rows: [
                MarkdownTableRow(cells: [cell("a"), cell("b")]),
                MarkdownTableRow(cells: [cell("c"), cell("d")])
            ]
        ))])
    }

    private func cell(_ text: String) -> MarkdownTableCell {
        MarkdownTableCell(content: [.text(text)])
    }

    private func cellText(_ cell: MarkdownTableCell) -> String {
        guard case let .text(text) = cell.content.first else {
            return ""
        }
        return text
    }
}
