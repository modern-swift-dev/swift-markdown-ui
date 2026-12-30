#if os(macOS) || os(iOS) || os(visionOS)
    import MarkdownUICore
    @testable import MarkdownUIEditor
    import XCTest

    #if canImport(UIKit)
        import UIKit
    #else
        import AppKit
    #endif

    /// Deleting lines, Return, Tab and Shift-Tab around headings and list items.
    @MainActor final class MarkdownHeadingAndListEditingTests: XCTestCase {
        func testTextTypedIntoAnEmptyQuoteIsKept() {
            let cases: [(source: String, caret: Int, expected: String)] = [
                (">", 0, "> x\n"), (">", 1, "> x\n"), ("> >", 0, "> > x\n"), ("a\n\n>\n\nb", 2, "a\n\n> x\n\nb\n")
            ]
            for (source, caret, expected) in cases {
                let editor = MarkdownTextView.editing(source, in: self)
                editor.selectedRange = NSRange(location: caret, length: 0)

                editor.type("x")

                XCTAssertEqual(editor.document.markdown, expected, source)
                editor.assertProjectsDocument(source)
            }
        }

        func testListNumbersStayWithinWhatMarkdownSupports() {
            let editor = MarkdownTextView.editing("a\n\nb", in: self)
            editor.selectedRange = NSRange(location: 0, length: 3)
            editor.perform(.convertList(.ordered(start: .max)))
            XCTAssertEqual(editor.document.markdown, "999999999. a\n999999999. b\n")
            editor.assertProjectsDocument("converted")

            editor.selectedRange = NSRange(location: 3, length: 0)
            editor.pressReturn()
            editor.type("c")
            XCTAssertEqual(editor.document.markdown, "999999999. a\n999999999. b\n999999999. c\n")
            XCTAssertEqual(MarkdownDocument(markdown: editor.document.markdown), editor.document)

            // Return in an empty item ends the list, and the items after it start another one.
            let texts: [[MarkdownInline]] = [[.text("a")], [], [.text("c")]]
            let list = MarkdownList(kind: .ordered(start: .max), isTight: true, items: texts.map { MarkdownListItem(blocks: [.paragraph($0)]) })
            editor.document = MarkdownDocument(blocks: [.list(list)])
            editor.selectedRange = NSRange(location: 3, length: 1)
            XCTAssertEqual(editor.editingSession.clipboardPayload()?.markdown, "999999999. c")
            editor.selectedRange = NSRange(location: 2, length: 0)
            editor.pressReturn()
            guard case let .list(following)? = editor.document.blocks.last else {
                return XCTFail("Expected a list")
            }
            XCTAssertEqual(following.kind, .ordered(start: 999_999_999))
        }

        func testNestingIsLimitedLikeInParsedMarkdown() {
            let limit = MarkdownCMark.maximumNestingDepth / MarkdownCMark.quoteNestingLevels
            func quotes(_ count: Int, _ text: String) -> String {
                String(repeating: ">", count: count) + " \(text)"
            }
            let deepest = MarkdownDocument(markdown: quotes(limit, "text"))
            var block = MarkdownBlock.paragraph([.text("text")])
            for _ in 0 ..< limit * 3 {
                block = .blockquote([block])
            }
            let editor = MarkdownTextView.editing("", in: self)
            editor.document = MarkdownDocument(blocks: [block])
            XCTAssertEqual(editor.document, deepest)

            editor.selectedRange = NSRange(location: 0, length: 4)
            for command in [MarkdownEditorCommand.setLink(destination: "a", title: nil), .toggleInline(.strong)] {
                XCTAssertFalse(editor.canPerform(command))
                editor.perform(command)
            }
            editor.selectedRange = NSRange(location: 0, length: 0)
            editor.type(">")
            editor.type(" ")
            XCTAssertEqual(editor.projectedText, "> text\n")
            XCTAssertEqual(MarkdownDocument(markdown: editor.document.markdown), editor.document)

            // Two paragraphs, so that they are pasted as blocks.
            editor.document = deepest
            editor.selectedRange = NSRange(location: 4, length: 0)
            let payload = MarkdownClipboardPayload(markdown: quotes(limit, "one\n\ntwo"), plainText: "one two")
            XCTAssertTrue(editor.editingSession.paste(payload))
            XCTAssertEqual(editor.projectedText, "textone\ntwo\n")
            XCTAssertEqual(editor.selectedRange, NSRange(location: 11, length: 0))
            XCTAssertEqual(MarkdownDocument(markdown: editor.document.markdown).markdown, editor.document.markdown)
            editor.assertProjectsDocument("pasted")
        }

        func testTypingInAnOutlineWithinTheLimitKeepsItsText() {
            let depth = MarkdownCMark.maximumNestingDepth / 2 - 1
            let outline = (0 ..< depth).map { String(repeating: "  ", count: $0) + "- [item \($0)](https://example.invalid/\($0))" }
            let editor = MarkdownTextView.editing(outline.joined(separator: "\n"), in: self)
            editor.selectedRange = NSRange(location: 1, length: 0)
            editor.type("x")
            XCTAssertEqual(editor.document.markdown.components(separatedBy: "](https://example.invalid/").count - 1, depth)
            XCTAssertEqual(MarkdownDocument(markdown: editor.document.markdown), editor.document)
        }

        func testStylesTypedAtTheDeepestLevelAreLeftOut() {
            let limit = MarkdownCMark.maximumNestingDepth / MarkdownCMark.quoteNestingLevels
            let editor = MarkdownTextView.editing(String(repeating: ">", count: limit) + " text\n\nafter", in: self)
            let expected = MarkdownDocument(markdown: String(repeating: ">", count: limit) + " textab\n\nafter")
            editor.selectedRange = NSRange(location: 4, length: 0)
            editor.perform(.toggleInline(.strong))
            editor.perform(.setLink(destination: "https://example.invalid/a", title: nil))
            editor.type("a")
            editor.type("b")
            XCTAssertEqual(editor.document, expected)
            editor.assertProjectsDocument("typed")

            editor.selectedRange = NSRange(location: 7, length: 5)
            XCTAssertTrue(editor.canPerform(.toggleInline(.strong)))
            editor.perform(.toggleInline(.strong))
            XCTAssertEqual(editor.document.blocks.last, .paragraph([.strong([.text("after")])]))
        }

        func testDeletingALineKeepsTheNextLinesStyle() {
            let empty = [MarkdownBlock.paragraph([])]
            let code = MarkdownBlock.codeBlock(info: nil, content: "xyz\n")
            let cases: [(name: String, blocks: [MarkdownBlock], selection: NSRange, expected: String)] = [
                ("empty paragraph before a heading", empty + blocks("## Title"), NSRange(location: 1, length: 0), "## Title"),
                ("empty paragraph before a list", empty + blocks("- [x] a\n- [ ] b"), NSRange(location: 1, length: 0), "- [x] a\n- [ ] b"),
                ("empty paragraph before an item with children", empty + blocks("- b\n  - c"), NSRange(location: 1, length: 0), "- b\n  - c"),
                ("heading line", blocks("# Title\n\nbody"), NSRange(location: 0, length: 6), "body"),
                ("checked task", blocks("- [x] a\n- [ ] b"), NSRange(location: 0, length: 2), "- [ ] b"),
                ("several lines", blocks("# Title\n\nbody\n\n1. a\n2. b"), NSRange(location: 0, length: 11), "1. a\n2. b"),
                ("start of the next line", blocks("text\n\n## Title"), NSRange(location: 0, length: 7), "## tle"),
                ("item before one with children", blocks("- a\n- b\n  - c"), NSRange(location: 0, length: 2), "- b\n  - c"),
                ("item with children", blocks("- a\n  - [x] b\n    - c\n  - d\n- e"), NSRange(location: 0, length: 2), "- [x] b\n  - c\n- d\n- e"),
                ("item with children and text after them", blocks("- a\n\n  - x\n  - y\n\n  tail\n- b"), NSRange(location: 0, length: 2), "- x\n\n- y\n\n  tail\n\n- b"),
                ("item up to a nested one", blocks("- a\n- b\n  - c"), NSRange(location: 0, length: 4), "- c"),
                ("first paragraph of an item", blocks("- a\n\n  a2\n- b"), NSRange(location: 0, length: 2), "- a2\n\n- b"),
                ("code before a list", [code] + blocks("- [x] b\n- [ ] c"), NSRange(location: 0, length: 5), "- [x] b\n- [ ] c"),
                ("line before code", blocks("p") + [code], NSRange(location: 0, length: 2), "```\nxyz\n```"),
                ("empty last item", blocks("a") + blocks("- "), NSRange(location: 0, length: 2), "- ")
            ]
            for (name, blocks, selection, expected) in cases {
                let editor = MarkdownTextView.editing("", in: self)
                editor.document = MarkdownDocument(blocks: blocks)
                editor.selectedRange = selection

                editor.pressBackspace()

                XCTAssertEqual(editor.document, MarkdownDocument(markdown: expected), name)
                XCTAssertEqual(editor.selectedRange, NSRange(location: 0, length: 0), name)
                editor.assertProjectsDocument(name)
            }
        }

        func testDeletingAnItemBeforeACodeBlockKeepsTheCodeOutOfTheList() {
            let editor = MarkdownTextView.editing("- a\n- p\n\n```\nxyz\n```", in: self)
            editor.selectedRange = NSRange(location: 2, length: 2)

            editor.pressBackspace()

            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "- a\n\n```\nxyz\n```"))
            editor.assertProjectsDocument("item before code")
        }

        /// Without text or a line break left, the last line doesn't survive, so its style goes too.
        func testDeletingAllTextLeavesAParagraph() {
            let cases: [(source: String, length: Int?, expected: String)] = [
                ("intro\n\n- [x] a", nil, "z"),
                ("intro\n\n# T", nil, "z"),
                ("intro\n\n# T\n\nafter", 7, "z\n\nafter"),
                ("intro\n\n- a\n  - x", 7, "z\n\n- x")
            ]
            for (source, length, expected) in cases {
                // Select All includes the last line break, while a drag to the end of the text doesn't.
                let text = MarkdownTextView.editing(source, in: self).projectedText.utf16.count
                for length in length.map({ [$0] }) ?? [text, text - 1] {
                    let editor = MarkdownTextView.editing(source, in: self)
                    editor.selectedRange = NSRange(location: 0, length: length)

                    editor.pressBackspace()
                    editor.type("z")

                    XCTAssertEqual(editor.document, MarkdownDocument(markdown: expected), "\(source) \(length)")
                }
            }
        }

        func testPastingAListIntoAnItemKeepsItsItemsAsSiblings() {
            for (marker, first, second) in [("-", "-", "-"), ("1.", "1.", "2.")] {
                let list = blocks("\(first) x\n\(second) y\n\(second) z")[0]
                let cases: [(name: String, item: String, range: NSRange, after: String)] = [
                    ("empty item", "", NSRange(location: 2, length: 0), "!"),
                    ("start of an item", "bc", NSRange(location: 2, length: 0), "!bc"),
                    ("whole text of an item", "bc", NSRange(location: 2, length: 2), "!")
                ]
                for (name, item, range, after) in cases {
                    let editor = MarkdownTextView.editing("\(marker) a\n\(second) \(item)", in: self)
                    editor.selectedRange = range

                    XCTAssertTrue(editor.editingSession.paste(MarkdownClipboardPayload(
                        markdown: MarkdownDocument(blocks: [list]).markdown, plainText: nil
                    )), name)
                    editor.type("!")

                    guard case let .list(outer)? = editor.document.blocks.first else {
                        return XCTFail("Expected a list")
                    }
                    XCTAssertEqual(outer.items.map(\.blocks), [
                        [.paragraph([.text("a")])], [list, .paragraph([.text(after)])]
                    ], "\(name) \(marker)")
                    XCTAssertEqual(editor.projectedText, "a\nx\ny\nz\n\(after)\n", "\(name) \(marker)")
                }
            }
        }

        func testForwardDeleteInAnEmptyParagraphKeepsTheNextLinesStyle() {
            let editor = MarkdownTextView.editing("", in: self)
            editor.document = MarkdownDocument(blocks: [.paragraph([])] + blocks("## Title"))
            editor.selectedRange = NSRange(location: 0, length: 0)

            editor.pressForwardDelete()

            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "## Title"))
        }

        /// The children of an item move with its text, instead of staying in an item without text.
        func testJoiningAnItemWithChildrenLeavesNoEmptyBullet() {
            let cases: [(source: String, selection: NSRange, expected: String)] = [
                ("text\n\n- b\n  - c", NSRange(location: 5, length: 0), "textb\n\n- c"),
                ("text\n\n- b\n  - c\n\nd", NSRange(location: 3, length: 3), "tex\n\n- c\n\nd"),
                ("- a\n- b\n  - c", NSRange(location: 2, length: 0), "- ab\n  - c"),
                ("- alpha\n- b\n  - cde\n    - f\n  - g", NSRange(location: 2, length: 7), "- alde\n  - f\n  - g")
            ]
            for (source, selection, expected) in cases {
                let editor = MarkdownTextView.editing(source, in: self)
                editor.selectedRange = selection

                editor.pressBackspace()

                XCTAssertEqual(editor.document, MarkdownDocument(markdown: expected), source)
                editor.assertProjectsDocument(source)
            }
        }

        func testReturnAtTheStartOfAHeadingMovesTheHeadingDown() {
            let title = MarkdownBlock.heading(level: .one, content: [.text("Title")])
            let empty = MarkdownBlock.paragraph([])
            let cases: [(source: String, expected: [MarkdownBlock])] = [
                ("# Title", [empty, title]),
                ("> # Title", [.blockquote([empty, title])]),
                ("- # Title", [.list(MarkdownList(kind: .unordered, isTight: true, items: [
                    MarkdownListItem(blocks: [empty]), MarkdownListItem(blocks: [title])
                ]))])
            ]
            for (source, expected) in cases {
                let editor = MarkdownTextView.editing(source, in: self)
                editor.selectedRange = NSRange(location: 0, length: 0)

                editor.pressReturn()

                XCTAssertEqual(editor.document.blocks, expected, source)
                XCTAssertEqual(editor.selectedRange, NSRange(location: 1, length: 0), source)
                editor.assertProjectsDocument(source)
            }
        }

        func testReturnInAHeadingInAListItemKeepsTheHeading() {
            for (caret, expected) in [(5, "- # Title\n- \n- b"), (3, "- # Tit\n- le\n- b")] {
                let editor = MarkdownTextView.editing("- # Title\n- b", in: self)
                editor.selectedRange = NSRange(location: caret, length: 0)

                editor.pressReturn()

                XCTAssertEqual(editor.document, MarkdownDocument(markdown: expected))
                XCTAssertEqual(editor.selectedRange, NSRange(location: caret + 1, length: 0))
            }
        }

        func testReturnOverASelectionReplacesItAndKeepsBothLines() {
            let cases: [(source: String, selection: NSRange, expected: String)] = [
                ("- alpha\n- beta", NSRange(location: 2, length: 7), "- al\n- a"),
                ("- alpha\n- x\n- [x] beta\n  - c", NSRange(location: 2, length: 9), "- al\n- [x] a\n  - c"),
                ("- alpha\n\nbeta", NSRange(location: 2, length: 7), "- al\n\na"),
                ("text\n\n## Title", NSRange(location: 2, length: 5), "te\n\n## tle"),
                ("- bcd\n- e", NSRange(location: 0, length: 3), "-\n-\n- e")
            ]
            for (source, selection, expected) in cases {
                let editor = MarkdownTextView.editing(source, in: self)
                editor.selectedRange = selection

                editor.pressReturn()

                XCTAssertEqual(editor.document, MarkdownDocument(markdown: expected), source)
                XCTAssertEqual(editor.selectedRange, NSRange(location: selection.location + 1, length: 0), source)
                editor.assertProjectsDocument(source)
            }
        }

        func testReturnOverANestedItemsWholeTextReplacesIt() {
            let editor = MarkdownTextView.editing("- a\n  - bcd", in: self)
            editor.selectedRange = NSRange(location: 2, length: 3)

            editor.pressReturn()

            let empty = MarkdownListItem(blocks: [.paragraph([])])
            XCTAssertEqual(editor.document.blocks, [.list(MarkdownList(kind: .unordered, isTight: true, items: [
                MarkdownListItem(blocks: [
                    .paragraph([.text("a")]), .list(MarkdownList(kind: .unordered, isTight: true, items: [empty, empty]))
                ])
            ]))])
            XCTAssertEqual(editor.selectedRange, NSRange(location: 3, length: 0))
        }

        /// Two paragraphs in a tight item would read back as one.
        func testAnItemWithTwoParagraphsReadsBackTheSame() {
            let joined = blocks("- a") + blocks("- b\n\n  b2")
            let cases: [(name: String, blocks: [MarkdownBlock], caret: Int, edit: (MarkdownTextView) -> Void)] = [
                ("indent", blocks("- a\n  - x\n\n- b\n\n  b2"), 4, { $0.perform(.indent) }),
                ("outdent", blocks("- a\n  - x\n\n    x2\n- b"), 2, { $0.perform(.outdent) }),
                ("join", joined, 2, { $0.pressBackspace() }),
                ("heading off", blocks("- # a\n  bc"), 0, { $0.perform(.convertBlock(.heading(.one))) }),
                ("heading off in a quoted list", blocks("> - # a\n>   bc"), 0, { $0.perform(.convertBlock(.paragraph)) }),
                ("rule", blocks("- a\n- b"), 0, { $0.perform(.insertThematicBreak) }),
                ("paragraph after a quote", blocks("- a\n  > q\n  # h"), 4, { $0.perform(.convertBlock(.paragraph)) })
            ]
            for (name, blocks, caret, edit) in cases {
                let editor = MarkdownTextView.editing("", in: self)
                editor.document = MarkdownDocument(blocks: blocks)
                editor.selectedRange = NSRange(location: caret, length: 0)

                edit(editor)

                XCTAssertNotEqual(editor.document.blocks, blocks, name)
                XCTAssertEqual(MarkdownDocument(markdown: editor.document.markdown), editor.document, name)
                editor.assertProjectsDocument(name)
            }

            // A list that already reads back the same stays tight, here and elsewhere in the document.
            let tight = MarkdownTextView.editing("- # a\n  bc\n- d\n\ne", in: self)
            tight.selectedRange = NSRange(location: 5, length: 0)
            tight.perform(.convertBlock(.heading(.two)))
            XCTAssertEqual(tight.document, MarkdownDocument(markdown: "- # a\n  bc\n- ## d\n\ne"))
            tight.selectedRange = NSRange(location: 7, length: 0)
            tight.perform(.convertBlock(.heading(.two)))
            XCTAssertEqual(tight.document, MarkdownDocument(markdown: "- # a\n  bc\n- ## d\n\n## e"))

            // Return in the second paragraph, and in a heading before one.
            for (caret, expected) in [(3, "- # a\n\n  b\n\n  c"), (1, "- # a\n- x\n\n  bc")] {
                let editor = MarkdownTextView.editing("- # a\n  bc", in: self)
                editor.selectedRange = NSRange(location: caret, length: 0)

                editor.pressReturn()
                if caret == 1 {
                    editor.type("x")
                }

                XCTAssertEqual(editor.document, MarkdownDocument(markdown: expected))
                XCTAssertEqual(MarkdownDocument(markdown: editor.document.markdown), editor.document)
            }
        }

        func testOutdentKeepsTheOrderOfTheTextAroundTheItem() {
            let cases: [(source: String, caret: Int, expected: String)] = [
                ("- a\n\n  - x\n\n  tail\n- b", 2, "- a\n\n- x\n\n  tail\n\n- b"),
                ("- a\n\n  - x\n  - y\n\n  tail\n- b", 2, "- a\n\n- x\n\n  - y\n\n  tail\n\n- b")
            ]
            for (source, caret, expected) in cases {
                let editor = MarkdownTextView.editing(source, in: self)
                let text = editor.projectedText
                editor.selectedRange = NSRange(location: caret, length: 0)

                editor.perform(.outdent)

                XCTAssertEqual(editor.projectedText, text, source)
                XCTAssertEqual(editor.document, MarkdownDocument(markdown: expected), source)
                XCTAssertEqual(editor.selectedRange, NSRange(location: caret, length: 0), source)
            }
        }

        /// An item without any block isn't shown, and doesn't read back from the saved text.
        func testOutdentReplacesAnItemThatHoldsOnlyTheMovedItem() {
            let cases: [(source: String, caret: Int, expected: String)] = [
                ("- - ab", 1, "- ab"),
                ("- - - - ab", 1, "- - - ab"),
                ("1. - ab", 1, "1. ab"),
                ("- x\n- - ab\n- y", 3, "- x\n- ab\n- y"),
                ("> - - ab", 1, "> - ab"),
                ("- - ab\n  - c", 1, "- ab\n  - c"),
                ("- - ab\n\n  tail", 1, "- ab\n\n  tail"),
                ("- - [x] ab", 1, "- [x] ab"),
                // An item that keeps something stays.
                ("- - ab\n  - c", 4, "- - ab\n- c")
            ]
            for (source, caret, expected) in cases {
                let editor = MarkdownTextView.editing(source, in: self)
                let text = editor.projectedText
                editor.selectedRange = NSRange(location: caret, length: 0)

                editor.perform(.outdent)

                XCTAssertEqual(editor.document, MarkdownDocument(markdown: expected), source)
                XCTAssertEqual(MarkdownDocument(markdown: editor.document.markdown), editor.document, source)
                XCTAssertEqual(editor.projectedText, text, source)
                XCTAssertEqual(editor.selectedRange, NSRange(location: caret, length: 0), source)
                editor.assertProjectsDocument(source)
            }
        }

        func testOutdentKeepsTheCheckboxOfAnItemThatHoldsOnlyTheMovedItem() {
            let list = { (state: MarkdownTaskState?, blocks: [MarkdownBlock]) in
                MarkdownBlock.list(MarkdownList(kind: .unordered, isTight: true, items: [MarkdownListItem(taskState: state, blocks: blocks)]))
            }
            for (moved, expected) in [(nil, .checked), (.unchecked, .unchecked)] as [(MarkdownTaskState?, MarkdownTaskState)] {
                let editor = MarkdownTextView.editing("", in: self)
                editor.document = MarkdownDocument(blocks: [list(.checked, [list(moved, [.paragraph([.text("ab")])])])])

                editor.perform(.outdent)

                XCTAssertEqual(editor.document.blocks, [list(expected, [.paragraph([.text("ab")])])])
            }
        }

        func testReturnInAnItemThatHoldsOnlyAnEmptyItemLeavesOneItem() {
            let editor = MarkdownTextView.editing("- - ", in: self)

            editor.pressReturn()

            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "- "))
            editor.assertProjectsDocument("Return")
        }

        func testEditingLinesInAnItemKeepsOneMarker() {
            let cases: [(name: String, source: String, selection: NSRange, edit: (MarkdownTextView) -> Void, expected: String)] = [
                ("Return in code", "1. ```\n   l1\n   ```\n2. b", NSRange(location: 2, length: 0), { $0.pressReturn(); $0.type("x") }, "1. ```\n   l1\n   x\n   ```\n2. b"),
                ("Return at the start of code", "- ```\n  l1\n  ```\n- b", NSRange(location: 0, length: 0), { $0.pressReturn() }, "- ```\n\n  l1\n  ```\n- b"),
                ("deleted first code line", "- ```\n  l1\n  l2\n  ```\n- b", NSRange(location: 0, length: 3), { $0.pressBackspace() }, "- ```\n  l2\n  ```\n- b"),
                ("deleted first line", "- a\n\n  - one\n    soft\n- b", NSRange(location: 2, length: 4), { $0.pressBackspace() }, "- a\n\n  - soft\n- b"),
                ("replaced line break", "1. one\n   soft\n2. b", NSRange(location: 2, length: 3), { $0.type("x") }, "1. onxoft\n2. b"),
                ("joined lines", "- a\n  b\n\n  c", NSRange(location: 2, length: 0), { $0.pressBackspace() }, "- ab\n\n  c"),
                ("deleted text of an item", "- a\n- [ ] y\n- z", NSRange(location: 3, length: 0), { $0.pressBackspace() }, "- a\n- [ ] \n- z"),
                ("composed over a line break", "1. one\n   soft\n2. b", NSRange(location: 0, length: 4), { $0.compose(["n", "に"]); $0.commitComposition("に") }, "1. にsoft\n2. b"),
                ("typed after a line break", "- one\n  soft\n- b", NSRange(location: 4, length: 0), { $0.type("x") }, "- one\n  xsoft\n- b"),
                ("typed in a task", "- [x] one\n  soft\n\n  more\n- b", NSRange(location: 4, length: 0), { $0.type("x") }, "- [x] one\n  xsoft\n\n  more\n- b"),
                ("typed right to left", "- one\n\n  \\\n  two\n- [ ] b", NSRange(location: 4, length: 0), { $0.type("\u{5e9}") }, "- one\n\n  \u{5e9}\\\n  two\n- [ ] b")
            ]
            for (name, source, selection, edit, expected) in cases {
                let editor = MarkdownTextView.editing(source, in: self)
                editor.selectedRange = selection

                edit(editor)

                XCTAssertEqual(editor.document, MarkdownDocument(markdown: expected), name)
                editor.assertProjectsDocument(name)
                XCTAssertEqual(lineLayouts(of: editor.markdownTextStorage), lineLayouts(of: projection(of: editor)), name)
                let caret = editor.selectedRange
                editor.type("z")
                XCTAssertEqual(editor.selectedRange.location, caret.location + 1, name)
                XCTAssertEqual(lineLayouts(of: editor.markdownTextStorage), lineLayouts(of: projection(of: editor)), name)
            }
        }

        func testEditingTheFirstCharacterKeepsAnItemLinedUp() {
            #if canImport(UIKit)
                let large = UIFont.systemFont(ofSize: 40)
            #else
                let large = NSFont.systemFont(ofSize: 40)
            #endif
            let basic = MarkdownEditorTheme.basic
            let theme = MarkdownEditorTheme(
                bodyAttributes: basic.bodyAttributes,
                headingAttributes: basic.headingAttributes,
                codeAttributes: [.font: large],
                sourceAttributes: basic.sourceAttributes,
                linkAttributes: basic.linkAttributes,
                objectPlaceholderAttributes: basic.objectPlaceholderAttributes
            )
            for source in ["10. `x`y\n    soft\n\n    more\n11. z", "- a\n  10. `x`y\n      soft", "10. - `x`y\n    - z\n11. a", "10. - [ ] `x`y\n    - [ ] z"] {
                let editor = MarkdownTextView.editing(source, in: self)
                editor.editorTheme = theme
                let start = (editor.markdownTextStorage.string as NSString).range(of: "x").location
                XCTAssertEqual(lineLayouts(of: editor.markdownTextStorage), lineLayouts(of: projection(of: editor)), source)

                editor.selectedRange = NSRange(location: start + 1, length: 0)
                editor.pressBackspace()
                XCTAssertEqual(editor.document, MarkdownDocument(markdown: source.replacingOccurrences(of: "`x`", with: "")))
                XCTAssertEqual(lineLayouts(of: editor.markdownTextStorage), lineLayouts(of: projection(of: editor)), source)

                editor.perform(.toggleInline(.code))
                editor.type("x")
                XCTAssertEqual(editor.document, MarkdownDocument(markdown: source))
                XCTAssertEqual(lineLayouts(of: editor.markdownTextStorage), lineLayouts(of: projection(of: editor)), source)
            }
        }

        func testTextTypedIntoAnEmptyBlockHasItsStyleAtOnce() {
            let styles: [MarkdownBlockStyle] = MarkdownHeadingLevel.allCases.map { .heading($0) } + [.code(info: nil), .paragraph]
            for theme in [MarkdownEditorTheme.basic, .docC] {
                for style in styles {
                    let editor = MarkdownTextView.editing("", in: self)
                    editor.editorTheme = theme
                    editor.perform(.convertBlock(style))
                    editor.type("Title")
                    for key in [NSAttributedString.Key.font, .foregroundColor] {
                        XCTAssertEqual(
                            editor.markdownTextStorage.attribute(key, at: 0, effectiveRange: nil) as? NSObject,
                            projection(of: editor).attribute(key, at: 0, effectiveRange: nil) as? NSObject,
                            "\(style) \(key.rawValue)"
                        )
                    }
                }
            }
        }

        func testTabIndentsAnItemVisibly() throws {
            for source in ["- a\n- b", "1. a\n2. b", "- [ ] a\n- [ ] b"] {
                let editor = MarkdownTextView.editing(source, in: self)
                editor.frame.size = CGSize(width: 320, height: 480)
                editor.selectedRange = NSRange(location: 2, length: 0)
                let before = try textPosition(of: 2, in: editor)

                editor.perform(.indent)

                XCTAssertGreaterThan(try textPosition(of: 2, in: editor), before, source)
                XCTAssertEqual(try textPosition(of: 0, in: editor), before, source)
            }
        }

        /// The left edge of a character in the laid out text.
        private func textPosition(of offset: Int, in editor: MarkdownTextView) throws -> CGFloat {
            let manager = try XCTUnwrap(editor.textLayoutManager)
            let content = try XCTUnwrap(manager.textContentManager)
            manager.ensureLayout(for: manager.documentRange)
            let start = try XCTUnwrap(content.location(content.documentRange.location, offsetBy: offset))
            let end = try XCTUnwrap(content.location(start, offsetBy: 1))
            var position: CGFloat?
            try manager.enumerateTextSegments(in: XCTUnwrap(NSTextRange(location: start, end: end)), type: .standard) { _, rect, _, _ in
                position = rect.minX
                return false
            }
            return try XCTUnwrap(position)
        }

        private func projection(of editor: MarkdownTextView) -> NSAttributedString {
            MarkdownProjectionBuilder().build(document: editor.document, theme: editor.editorTheme).attributedString
        }

        /// The marker, indents and writing direction of each line.
        private func lineLayouts(of text: NSAttributedString) -> [String] {
            var offset = 0
            return ProjectionComparison.drawnLines(of: text).map { line in
                let style = text.attribute(.paragraphStyle, at: offset, effectiveRange: nil) as? NSParagraphStyle
                offset = NSMaxRange((text.string as NSString).paragraphRange(for: NSRange(location: offset, length: 0)))
                return style.map { "\(line) \($0.textLists.count) \($0.firstLineHeadIndent) \($0.headIndent) \($0.baseWritingDirection.rawValue)" } ?? line
            }
        }

        private func blocks(_ markdown: String) -> [MarkdownBlock] {
            MarkdownDocument(markdown: markdown).blocks
        }
    }
#endif
