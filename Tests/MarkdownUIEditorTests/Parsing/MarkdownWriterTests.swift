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

    func testCaretBeforeBracketsIsKept() {
        let link = MarkdownInline.link(destination: "https://a.co", title: nil, children: [.text("1")])
        for source in ["a^[1](https://a.co)\n", "a^[1][ref]\n\n[ref]: https://a.co\n", "a^[1]\n\n[1]: https://a.co\n"] {
            let document = MarkdownDocument(markdown: source)
            XCTAssertEqual(document.blocks, [.paragraph([.text("a^"), link])], source)
            XCTAssertEqual(document.markdown, "a\\^[1](https://a.co)\n", source)
            XCTAssertEqual(MarkdownDocument(markdown: document.markdown).markdown, document.markdown, source)
        }
        for source in [
            "# a^[1](/u)\n", "| a^[1](/u) |\n| --- |\n| **b^[*2*](/u)** |\n", "> - ^[a][r]\n>\n>   ^[r]: q\n", "^[r]: q\n", "a^[b](color: red, b)\n",
            "`^[a](b)`\n\n``` ^[a]\n^[a](b)\n```\n\n<p title='^[a](b)'>\n", "[a](/x^[b] \"^[c]\")\n"
        ] {
            assertKeepsHTML(source, saves: 3)
        }
        assertKeepsHTML("a^[1](/u)[^1] ^[^1]\n\n[^1]: ^[a](b)\n\n[^[]: /v\n\n> [!NOTE]\n> ^[a](b)\n")
        assertRoundTrips([.paragraph([.text("a^"), link])])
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

    func testUnusedLinkDefinitionsAreKept() {
        XCTAssertTrue(MarkdownDocument(markdown: "text\n\n[foo]: http://x.com\n").markdown.contains("http://x.com"))
        for definition in [
            "[foo]: http://x.com\n",
            "[foo]:   <http://x.com>   'A title'\n[Bar baz]: /b\n",
            "[foo]:\n   /url\n  \"title\n  over lines\"\n",
            "[foo]: /url\n(title)\n",
            "[foo]: /first\n[FOO]: /second\n",
            "  [a\\]b]: /c\\*d\n"
        ] {
            assertKeepsSource(definition)
        }
    }

    func testUsedLinkDefinitionsBecomeInlineLinks() {
        let source = "[a][used] ![b][Picture] [c]\n\n[used]: /u 'T'\n[spare]: /s\n[picture]: <p q.png>\n[c]: /c\n[used]: /v\n[last]: /l\n"
        XCTAssertEqual(
            MarkdownDocument(markdown: source).markdown,
            "[a](/u \"T\") ![b](<p q.png>) [c](/c)\n\n[spare]: /s\n[used]: /v\n[last]: /l\n"
        )
    }

    func testDefinitionsDoNotChangeTheBlocksAroundThem() {
        for source in [
            "| a |\n|---|\n| x |\n[r]: /u\n\nSee [r].\n",
            "[r]: /u\n| --- |\n",
            "text\n[r]: /u\n| --- |\n",
            "[r]: /u\n    more text\n",
            "[r]: /u\n---\n\n[r]\n",
            "[r]: /u\n2. text\n",
            "[r]: /u\n*\n",
            "[r]: /u\ntext\n===\n",
            "> [r]: /u\ntext [r]\n",
            "> [r]:\n/u\n\n[r]\n",
            "- a\n- b [d]\n\n  [d]: /u\n",
            "- [d]\n\n[d]: /u\n\n- c\n",
            "[a]: /a\n    [b]: /b\n[a]\n"
        ] {
            assertKeepsHTML(source, saves: 2)
        }
        XCTAssertEqual(
            MarkdownDocument(markdown: "- a\n- b [d]\n\n  [d]: /u\n").blocks,
            [bullets([.paragraph([.text("a")])], [.paragraph([.text("b "), .link(destination: "/u", title: nil, children: [.text("d")])])])]
        )
        // The definition stays where it was, with every line of it.
        XCTAssertEqual(MarkdownDocument(markdown: "> [r]:\n/u\ntext\n").markdown, "> [r]:\n> /u\n> \n> text\n")
        // It would be code with this indentation if the definition above it isn't written.
        XCTAssertEqual(MarkdownDocument(markdown: "[a]: /a\n    [b]: /b\n[a]\n").markdown, "[b]: /b\n\n[a](/a)\n")
    }

    func testDefinitionsNextToThematicBreaksAreKept() {
        for source in [
            "Text\n\n-----\n\n[a]: /x\n",
            "-----\n\n[a]: /x\n\n-----\n\n[b]: /y\n\n-----\n",
            "> -----\n> \n> [a]: /x\n",
            "  - a\n    \n    _____\n    \n    [a]: /x\n",
            "-----\n\n[^1]: See [a].\n\n-----\n\n[a]: /x\n",
            "> [!NOTE]\n> See [a].\n\n-----\n\n[a]: /x\n"
        ] {
            XCTAssertEqual(MarkdownDocument(markdown: source).markdown, source)
        }
        XCTAssertEqual(MarkdownDocument(markdown: "text\n\n---\n[a]: /x\n\n---\n[b]: /y\n").blocks, [
            .paragraph([.text("text")]), .thematicBreak, .html("[a]: /x\n"), .thematicBreak, .html("[b]: /y\n")
        ])
    }

    func testDefinitionsNextToTablesStaySeparate() {
        for source in [
            "- | a |\n  |---|\n  | b |\n\n  [u]: /h\n",
            "- | a |\n  |---|\n  | b |\n\n  [^1]: note\n",
            "- [u]: /h\n\n  | a |\n  |---|\n  | b |\n"
        ] {
            let document = MarkdownDocument(markdown: source)
            XCTAssertEqual(MarkdownDocument(markdown: document.markdown), document, document.markdown)
            guard case let .list(list)? = document.blocks.first else {
                XCTFail("\(document.blocks)")
                continue
            }
            XCTAssertEqual(list.items.first?.blocks.count, 2)
        }
        // cmark reads the definition at the dashes, which could have underlined a heading.
        XCTAssertEqual(
            MarkdownDocument(markdown: "[u]: /h\n---\n| a |\n|---|\n").markdown,
            "[u]: /h\n\n\\---\n\n|a|\n| --- |\n"
        )
        assertKeepsHTML("[u]: /h\n| a |\n|---|\n\n[u]\n")
    }

    func testTitlesThatEndAtALaterQuoteAreReadLikeCMark() {
        for source in [
            "[d]: /u 'C:\\'\nIt's here\n\n[d]\n",
            "[d]: /u 'C:\\'\nhere'\n[d]\n",
            "[d]: /u\n'C:\\'\nIt's here\n",
            "[d]: /u \"C:\\\"\n[e]: /v \"x\"\n\n[d] [e]\n",
            "[d]: /u 'C:\\'\n[e]: /v \"x\"\n\n[d] [e]\n",
            "[d]: /u (C:\\)\n(x) here\n\n[d]\n",
            "[d]: /it\\'\nIt's here [d]\n"
        ] {
            assertKeepsHTML(source, saves: 2)
        }
        XCTAssertEqual(
            MarkdownDocument(markdown: "[d]: /u 'C:\\'\nIt's here\n").blocks,
            [.paragraph([.text("[d]: /u 'C:'"), .softBreak, .text("It's here")])]
        )
    }

    func testParsingTimeGrowsWithTheNumberOfRawBlocks() {
        for line in ["- [l#]: /u\n", "- [^#]: x\n", "> [!NOTE]\n> a [l#]\n\n[l#]: /u\n\n[^#]: x\n\n"] {
            /// The processor time of this thread doesn't depend on what else is running.
            func time(count: Int) -> UInt64 {
                let source = (0 ..< count).map { line.replacingOccurrences(of: "#", with: "\($0)") }.joined()
                return (0 ..< 3).map { _ in
                    let start = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
                    _ = MarkdownDocument(markdown: source)
                    return clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - start
                }.min() ?? 0
            }
            // Eight times as many take 64 times as long if every block looks at all others.
            XCTAssertLessThan(Double(time(count: 1600)) / Double(time(count: 200)), 20, line)
        }
    }

    func testDefinitionsRightAfterAFootnoteAreRead() {
        for content in [
            "    ```\n    code\n    ```\n", "    ```\n    a\n\n    b\n    ```\n", "    ~~~\n    code\n    ~~~\n", "        code\n",
            "    | a |\n    |---|\n    | b |\n", "    # Heading\n", "    > ```\n    > code\n", "    - ```\n      code\n      ```\n"
        ] {
            let footnote = "[^1]: Note\n\n" + content
            XCTAssertEqual(
                MarkdownDocument(markdown: "x [rc].[^1]\n\n" + footnote + "[rc]: /u\n").markdown,
                "x [rc](/u).[^1]\n\n" + footnote,
                content
            )
            XCTAssertEqual(MarkdownDocument(markdown: footnote + "text\n").blocks, [.html(footnote), .paragraph([.text("text")])], content)
        }
        // These lines continue the paragraph that the footnote ends with.
        for source in ["[^1]: Note\n\n    - a\nb\n", "[^1]: Note\n\n    > a\n    > b\nc\n    d\n[e]: /u\n", "[^1]: Note\n\n    ```\n    ```\n    a\nb\n"] {
            XCTAssertEqual(MarkdownDocument(markdown: source).blocks, [.html(source)])
        }
    }

    func testIndentedLinesOutsideOfTheirBlockAreNotDefinitions() {
        for start in ["- ", "> "] {
            let markdown = MarkdownDocument(markdown: "See [rb].\n\n\(start)[c]: /x\n [rb]: /wrong\n\n[rb]: /right\n").markdown
            XCTAssertTrue(markdown.hasPrefix("See [rb](/right).\n"), markdown)
            XCTAssertTrue(markdown.contains("[c]: /x\n"), markdown)
            XCTAssertTrue(markdown.contains("[rb](/right): /wrong\n"), markdown)
        }
        XCTAssertEqual(MarkdownDocument(markdown: "[rb]\n\n- [c]: /x\n[rb]: /first\n\n[rb]: /second\n").blocks.first, .paragraph([
            .link(destination: "/first", title: nil, children: [.text("rb")])
        ]))
    }

    func testDefinitionsInListsAndQuotesStayThere() {
        let saved = "  - a\n    \n    [foo]: /f\n\n  - b\n\n> c\n> \n> [bar]: /b\n> [^1]: note\n"
        XCTAssertEqual(MarkdownDocument(markdown: saved).markdown, saved)
        XCTAssertEqual(
            MarkdownDocument(markdown: "- - a\n\n  [foo]: /f\n- b\n").blocks,
            [bullets([bullets([.paragraph([.text("a")])]), .html("[foo]: /f\n")], [.paragraph([.text("b")])], tight: false)]
        )
    }

    func testTextThatOnlyResemblesADefinitionStaysText() {
        for (source, blocks) in [
            ("text\n[foo]: /url\n", [.paragraph([.text("text"), .softBreak, .text("[foo]: /url")])]),
            ("> text\n[foo]: /url\n", [.blockquote([.paragraph([.text("text"), .softBreak, .text("[foo]: /url")])])]),
            ("[foo]: /url title\n", [.paragraph([.text("[foo]: /url title")])]),
            ("[foo]: /url\n\"title\" more\n", [.html("[foo]: /url\n"), .paragraph([.text("\"title\" more")])]),
            ("[foo]: /url\n    more\n", [.html("[foo]: /url\n"), .paragraph([.text("more")])]),
            ("    [foo]: /url\n", [.codeBlock(info: nil, content: "[foo]: /url\n")]),
            ("```\n[foo]: /url\n[^1]: note\n> [!NOTE]\n```\n", [.codeBlock(info: nil, content: "[foo]: /url\n[^1]: note\n> [!NOTE]\n")]),
            ("\\[^1] [\\^1] &#91;^1] `[^1]`\n", [.paragraph([.text("[^1] [^1] [^1] "), .code("[^1]")])]),
            ("[^1](/url)\n", [.paragraph([.link(destination: "/url", title: nil, children: [.text("^1")])])])
        ] as [(String, [MarkdownBlock])] {
            XCTAssertEqual(MarkdownDocument(markdown: source).blocks, blocks, source.debugDescription)
        }
    }

    func testFootnotesAreKept() {
        func footnotes(_ markdown: String) -> String {
            guard let buffer = cmark_markdown_to_html(markdown, markdown.utf8.count, CMARK_OPT_FOOTNOTES) else {
                return ""
            }
            defer { free(buffer) }
            return String(cString: buffer)
        }
        for source in ["Text[^1].\n\n[^1]: The note text.\n", "Text[^1].\n\n[^1]: https://a.co\n"] {
            let saved = MarkdownDocument(markdown: source).markdown
            XCTAssertTrue(footnotes(source).contains("footnote-ref"))
            XCTAssertTrue(footnotes(saved).contains("footnote-ref"), saved.debugDescription)
        }
        for definition in [
            "[^1]: The *note* text.\n[^long_name]:https://a.co\n",
            "[^1]: First\nlazy line.\n\n    Second [^2].\n\n    ```\n    code\n    ```\n",
            "[^1]:\n    - a\n    - b\n"
        ] {
            assertKeepsSource(definition)
        }
        let inline = "**Bold**[^1] *a[^b_c*d]* [link[^2]](/u) <https://a.co/[^3]> [^4][^5][^6][see] [^7]\\(x)\n\n|a[^8]|\n| --- |\n|`[^9]`|\n"
        XCTAssertEqual(
            MarkdownDocument(markdown: inline).markdown,
            "**Bold**[^1] *a[^b_c*d]* [link[^2]](/u) <https://a.co/[^3]> [^4][^5][^6]\\[see\\] [^7]\\(x)\n\n|a[^8]|\n| --- |\n|`[^9]`|\n"
        )
        for source in ["[a](/u[^1]b) <https://a.co/[^1]b>\n", "<b title='[^1]'>a</b> ![[^1]](<[^1]> \"[^1]\")\n", "``` [^1]\n[^1]\n```\n"] {
            assertKeepsHTML(source)
        }
        XCTAssertEqual(
            MarkdownDocument(markdown: "a[^1]").blocks,
            [.paragraph([.text("a"), .html("[^1]")])]
        )
    }

    func testBlankLinesInNestedFootnotesAreEmpty() {
        XCTAssertEqual(
            MarkdownDocument(markdown: "- x[^1]\n\n  [^1]: note\n\n      para\n").markdown,
            "  - x[^1]\n    \n    [^1]: note\n\n        para\n"
        )
    }

    func testRawSourceWithCombiningMarksIsKept() {
        for mark in ["\u{338}", "\u{FE0F}", "\u{301}"] {
            assertKeepsSource("[^1]\(mark) a[^2]\(mark) `[^3]\(mark)`\n\n[^1]:\(mark) note\n")
            assertKeepsSource("[\(mark)a]: /u\(mark)\n")
            assertKeepsSource("[^1]: See [\(mark)a].\n\n[\(mark)a]: /u\(mark)\n")
            XCTAssertEqual(MarkdownDocument(markdown: "[a]\(mark)\n\n[a]: /u\n").markdown, "[a](/u)\(mark)\n")
        }
    }

    func testFootnoteDefinitionsEndWhereTheNextBlockStarts() {
        for next in ["# Heading", "```\ncode\n```", "-----", "> quote", "<div>html</div>"] {
            let source = "[^1]: note\n\(next)\n"
            XCTAssertEqual(MarkdownDocument(markdown: source).markdown, "[^1]: note\n\n\(next)\n")
        }
        XCTAssertEqual(
            MarkdownDocument(markdown: "text\n[^1]: a\n[^2]: b\n\nend\n").blocks,
            [.paragraph([.text("text")]), .html("[^1]: a\n[^2]: b\n"), .paragraph([.text("end")])]
        )
    }

    func testTextAfterAFootnoteReferenceStaysText() {
        assertRoundTrips([.paragraph([.html("[^1]"), .text("(a) b")])])
        assertRoundTrips([.paragraph([.html("[^1]"), .text(": a")])])
        assertRoundTrips([.paragraph([.html("[^1]"), .text("[a]")])])
        XCTAssertEqual(MarkdownDocument(markdown: "See [^1]: a\n").markdown, "See [^1]: a\n")
    }

    func testLinkDefinitionsThatFootnotesAndAlertsUseAreKept() {
        assertKeepsSource("[^1]: See [Foo].\n\n[foo]: /f\n")
        assertKeepsHTML("[a  B]\n\n[^1]: See [a b].\n\n[A B]: /f\n")
        XCTAssertTrue(MarkdownDocument(markdown: "[a  B]\n\n[^1]: See [a\n  b].\n\n[A B]: /f\n").markdown.contains("[A B]: /f"))
        assertKeepsSource("> [!TIP]\n> See [this][foo].\n\n[foo]: /f\n")
        XCTAssertEqual(
            MarkdownDocument(markdown: "[foo]\n\n[^1]: See [foo].\n\n[foo]: /f\n").markdown,
            "[foo](/f)\n\n[^1]: See [foo].\n\n[foo]: /f\n"
        )
    }

    func testAlertsAreKept() {
        XCTAssertEqual(MarkdownDocument(markdown: "> [!NOTE]\n> body\n").markdown, "> [!NOTE]\n> body\n")
        for alert in [
            "> [!warning]  \n>body *text*\n>\n> - a\n> - b[^1]\nlazy\n",
            ">[!IMPORTANT]\n> > quote\n"
        ] {
            assertKeepsSource(alert)
        }
        // GitHub shows these as ordinary quotes.
        let text = MarkdownBlock.paragraph([.text("[!NOTE]")])
        for (source, blocks) in [
            ("> [!NOTE] title\n", [.blockquote([.paragraph([.text("[!NOTE] title")])])]),
            ("> > [!NOTE]\n", [.blockquote([.blockquote([text])])]),
            ("- > [!NOTE]\n", [bullets([.blockquote([text])])])
        ] as [(String, [MarkdownBlock])] {
            XCTAssertEqual(MarkdownDocument(markdown: source).blocks, blocks, source)
        }
    }

    func testFrontMatterIsKept() {
        let saved = MarkdownDocument(markdown: "---\ntitle: x\ntags: a\n---\n\nbody\n").markdown
        XCTAssertTrue(saved.hasPrefix("---\ntitle: x\ntags: a\n---\n"), saved.debugDescription)
        for frontMatter in [
            "---\ntitle: x\n---\n",
            "---\n---\n",
            "---\n# comment\ntags:\n  - a\n\n  - '[^1]'\n---\n",
            "--- \ntitle: \"[a]: b\"\n...\n"
        ] {
            let document = MarkdownDocument(markdown: frontMatter + "\n# body\n")
            XCTAssertEqual(document.blocks, [.html(frontMatter), .heading(level: .one, content: [.text("body")])])
            XCTAssertEqual(document.markdown, frontMatter + "\n# body\n")
            XCTAssertEqual(MarkdownDocument(markdown: frontMatter).markdown, frontMatter)
        }
        XCTAssertEqual(MarkdownDocument(markdown: "---\ntitle: x\n---").blocks, [.html("---\ntitle: x\n---\n")])
    }

    func testRawSourceGetsTheLineEndingsOfTheRestOfTheDocument() {
        let source = "---\ntitle: x\n---\n\n> [!NOTE]\n> body\n\n[^1]: note\n\n    more\n\n[foo]: /f\n"
        for ending in ["\r\n", "\r"] {
            XCTAssertEqual(MarkdownDocument(markdown: source.replacingOccurrences(of: "\n", with: ending)).markdown, source)
        }
    }

    func testThematicBreaksAreNotFrontMatter() {
        for source in ["---\n\ntitle: x\n\n---\n", "---\ntext\n---\n", "---\ntitle: x\n", "text\n\n---\ntitle: x\n---\n"] {
            let hasHTML = MarkdownDocument(markdown: source).blocks.contains { block in
                if case .html = block {
                    true
                } else {
                    false
                }
            }
            XCTAssertFalse(hasHTML, source.debugDescription)
            assertKeepsHTML(source)
        }
    }

    func testRawSourceStaysSeparateFromItsNeighboursInTightLists() {
        for source in ["[foo]: /f\n", "[^1]: note\n", "> [!NOTE]\n> body\n"] {
            let text = MarkdownBlock.paragraph([.text("\"text\"")])
            let document = MarkdownDocument(blocks: [bullets([bullets([text]), .html(source), text], [text])])
            let saved = MarkdownDocument(markdown: document.markdown)
            XCTAssertEqual(saved.markdown, MarkdownDocument(markdown: saved.markdown).markdown)
            guard case let .list(list) = saved.blocks.first else {
                return XCTFail(document.markdown)
            }
            XCTAssertEqual(list.items.first?.blocks.count, 3, document.markdown)
        }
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

    /// Raw source must not change when the rest of the document does.
    private func assertKeepsSource(_ source: String, line: UInt = #line) {
        XCTAssertEqual(MarkdownDocument(markdown: source).markdown, source, line: line)
        var document = MarkdownDocument(markdown: "before\n\n" + source + "\n# After\n")
        document.blocks[0] = .paragraph([.text("changed")])
        document.blocks.append(.paragraph([.text("added")]))
        XCTAssertEqual(document.markdown, "changed\n\n" + source + "\n# After\n\nadded\n", line: line)
        XCTAssertEqual(MarkdownDocument(markdown: document.markdown), document, line: line)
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
