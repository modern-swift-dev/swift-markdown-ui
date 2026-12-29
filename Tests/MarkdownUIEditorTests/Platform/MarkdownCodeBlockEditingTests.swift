#if os(macOS) || os(iOS) || os(visionOS)
    @testable import MarkdownUIEditor
    import XCTest

    /// Code blocks are text containers: edits inside them stay inside, and edits
    /// at their edges never change their kind.
    @MainActor final class MarkdownCodeBlockEditingTests: XCTestCase {
        private static let code = MarkdownBlock.codeBlock(info: nil, content: "code\n")

        func testBackspaceAtCodeBlockStartRemovesEmptyParagraphBeforeIt() {
            let editor = MarkdownTextView.editing("", in: self)
            editor.document = MarkdownDocument(blocks: [.paragraph([]), Self.code])
            editor.selectedRange = NSRange(location: 1, length: 0)

            editor.pressBackspace()

            XCTAssertEqual(editor.document.blocks, [Self.code])
            XCTAssertEqual(editor.selectedRange, NSRange(location: 0, length: 0))
            editor.assertProjectsDocument("empty paragraph before code")
        }

        func testBackspaceAtCodeBlockStartAfterTextOnlyMovesTheCaret() {
            let editor = MarkdownTextView.editing("text\n\n```\ncode\n```", in: self)
            let original = editor.document
            editor.selectedRange = NSRange(location: 5, length: 0)

            editor.pressBackspace()

            XCTAssertEqual(editor.document, original)
            XCTAssertEqual(editor.selectedRange, NSRange(location: 4, length: 0))
            editor.assertProjectsDocument("text before code")
        }

        func testBackspaceAfterCodeBlockRemovesEmptyParagraphOrMovesTheCaret() {
            let editor = MarkdownTextView.editing("", in: self)
            editor.document = MarkdownDocument(blocks: [Self.code, .paragraph([]), .paragraph([.text("after")])])
            let emptyStart = "code\n\n".utf16.count
            editor.selectedRange = NSRange(location: emptyStart, length: 0)

            editor.pressBackspace()

            XCTAssertEqual(editor.document.blocks, [Self.code, .paragraph([.text("after")])])
            XCTAssertEqual(editor.selectedRange, NSRange(location: emptyStart - 1, length: 0))

            editor.selectedRange = NSRange(location: emptyStart, length: 0)
            editor.pressBackspace()

            XCTAssertEqual(editor.document.blocks, [Self.code, .paragraph([.text("after")])])
            XCTAssertEqual(editor.selectedRange, NSRange(location: emptyStart - 1, length: 0))
            editor.assertProjectsDocument("paragraph after code")
        }

        func testForwardDeleteBeforeCodeBlockRemovesEmptyParagraph() {
            let editor = MarkdownTextView.editing("", in: self)
            editor.document = MarkdownDocument(blocks: [.paragraph([.text("text")]), .paragraph([]), Self.code])
            editor.selectedRange = NSRange(location: 5, length: 0)

            editor.pressForwardDelete()

            XCTAssertEqual(editor.document.blocks, [.paragraph([.text("text")]), Self.code])
            editor.assertProjectsDocument("forward delete before code")
        }

        func testPastingCodeCopiedFromCodeBlockInsertsPlainTextInSameBlock() throws {
            let editor = MarkdownTextView.editing("```swift\nlet value = 1\n```", in: self)
            editor.selectedRange = NSRange(location: 4, length: 5)
            let payload = try XCTUnwrap(editor.editingSession.clipboardPayload())
            XCTAssertEqual(payload.plainText, "value")

            editor.selectedRange = NSRange(location: 13, length: 0)
            XCTAssertTrue(editor.editingSession.paste(payload))

            XCTAssertEqual(editor.document.blocks, [.codeBlock(info: "swift", content: "let value = 1value\n")])
            XCTAssertEqual(editor.selectedRange, NSRange(location: 18, length: 0))
            editor.assertProjectsDocument("paste in code")
        }

        func testReturnTwiceAtEndOfLastCodeBlockStartsParagraph() {
            let editor = MarkdownTextView.editing("before\n\n```\ncode\n```", in: self)
            let codeEnd = "before\ncode".utf16.count
            editor.selectedRange = NSRange(location: codeEnd, length: 0)

            editor.pressReturn()

            XCTAssertEqual(editor.document.blocks, [.paragraph([.text("before")]), .codeBlock(info: nil, content: "code\n\n")])

            editor.pressReturn()

            XCTAssertEqual(editor.document.blocks, [.paragraph([.text("before")]), Self.code, .paragraph([])])
            XCTAssertEqual(editor.selectedRange, NSRange(location: codeEnd + 2, length: 0))
            editor.type("x")
            XCTAssertEqual(editor.document.blocks, [.paragraph([.text("before")]), Self.code, .paragraph([.text("x")])])
            editor.assertProjectsDocument("leave code block")
        }

        func testTypingAtEndOfDocumentEndingInParagraphAppendsToIt() {
            for markdown in ["last", "```\ncode\n```\n\nlast"] {
                let editor = MarkdownTextView.editing(markdown, in: self)
                let original = editor.document
                let end = editor.projectedText.utf16.count
                editor.selectedRange = NSRange(location: end, length: 0)

                editor.type("x")

                XCTAssertEqual(editor.document.blocks, original.blocks.dropLast() + [.paragraph([.text("lastx")])], markdown)
                XCTAssertEqual(editor.selectedRange, NSRange(location: end, length: 0), markdown)
                editor.assertProjectsDocument(markdown)
            }
        }

        func testSelectionAcrossCodeBlockEdgeKeepsBothKinds() {
            let editor = MarkdownTextView.editing("text\n\n```\ncode\n```", in: self)
            editor.selectedRange = NSRange(location: 2, length: 5)

            editor.type("X")

            XCTAssertEqual(editor.document.blocks, [.paragraph([.text("teX")]), .codeBlock(info: nil, content: "de\n")])
            editor.assertProjectsDocument("selection across code edge")
        }

        func testCodeBlockCommandIsUnavailableAtTablesAndRules() {
            let command = MarkdownEditorCommand.convertBlock(.code(info: nil))
            for source in ["a\n\n| h1 | h2 |\n|---|---|\n| c1 | c2 |\n\nb", "a\n\n---\n\nb"] {
                let editor = MarkdownTextView.editing(source, in: self)
                let original = editor.document
                editor.selectedRange = NSRange(location: 2, length: 0)

                XCTAssertFalse(editor.canPerform(command), source)
                editor.perform(command)
                XCTAssertEqual(editor.document, original, source)
                let path = MarkdownLogicalSelection(path: .block(1))
                XCTAssertEqual(MarkdownEditingEngine.apply(command, to: original, selection: path).document, original, source)

                editor.selectedRange = NSRange(location: 0, length: 0)
                XCTAssertTrue(editor.canPerform(command), source)
            }
        }

        func testCodeBlockCommandOnACodeBlockChangesOnlyItsLanguage() {
            let source = "def f():\n    if x:\n        return 1\n\n    return 2\n"
            let cases: [(info: String?, command: String?, expected: String?)] = [
                (nil, "python", "python"),
                ("swift", "python", "python"),
                ("python", nil, "python"),
                (nil, nil, nil)
            ]
            for (info, language, expected) in cases {
                let editor = MarkdownTextView.editing("", in: self)
                editor.document = MarkdownDocument(blocks: [.codeBlock(info: info, content: source)])
                editor.selectedRange = NSRange(location: 14, length: 0)
                let command = MarkdownEditorCommand.convertBlock(.code(info: language))
                let message = "\(info ?? "none") to \(language ?? "none")"
                XCTAssertTrue(editor.editingSession.isActive(command), message)

                editor.perform(command)

                XCTAssertEqual(editor.document.blocks, [.codeBlock(info: expected, content: source)], message)
                XCTAssertEqual(editor.selectedRange, NSRange(location: 14, length: 0), message)
            }
        }

        func testCodeBlockCommandKeepsTheSourceOfAnHTMLBlock() {
            let source = "<div>\n  <p>\n\n    a</p>\n</div>\n"
            let editor = MarkdownTextView.editing("", in: self)
            editor.document = MarkdownDocument(blocks: [.html(source)])
            editor.selectedRange = NSRange(location: 8, length: 0)

            editor.perform(.convertBlock(.code(info: "html")))

            XCTAssertEqual(editor.document.blocks, [.codeBlock(info: "html", content: source)])
            XCTAssertEqual(editor.selectedRange, NSRange(location: 8, length: 0))
        }

        func testCodeBlockCommandWritesImagesAsMarkdown() {
            let editor = MarkdownTextView.editing("see **![alt](pic.png \"title\")** end", in: self)
            editor.selectedRange = NSRange(location: 9, length: 0)

            editor.perform(.convertBlock(.code(info: nil)))

            let content = "see ![alt](pic.png \"title\") end"
            XCTAssertEqual(editor.document.blocks, [.codeBlock(info: nil, content: content)])
            XCTAssertEqual(editor.selectedRange, NSRange(location: content.utf16.count, length: 0))
            editor.assertProjectsDocument("image in code")
        }

        func testCodeBlockCommandJoinsSelectedParagraphsIntoOneBlock() {
            let editor = MarkdownTextView.editing("# one\n\n![a](b.png)\n\ntwo\n\nafter", in: self)
            editor.selectedRange = NSRange(location: 1, length: 7)

            editor.perform(.convertBlock(.code(info: nil)))

            XCTAssertEqual(editor.document.blocks, [
                .codeBlock(info: nil, content: "one\n![a](b.png)\ntwo\n"), .paragraph([.text("after")])
            ])
            XCTAssertEqual(MarkdownDocument(markdown: editor.document.markdown), editor.document)
            XCTAssertEqual(editor.selectedRange, NSRange(location: 1, length: 17), "The same text stays selected")
            editor.assertProjectsDocument("joined paragraphs")
        }

        /// Blocks join only with their neighbours in the same container, and never across a table, rule or code block.
        func testCodeBlockCommandOnAMixedSelectionKeepsOtherBlocks() {
            let table = "| h |\n|---|\n| c |"
            let cases: [(source: String, info: String?, expected: String)] = [
                ("a\n\nb\n\n\(table)\n\nc\n\nd", "x", "```x\na\nb\n```\n\n\(table)\n\n```x\nc\nd\n```"),
                ("a\n\nb\n\n---\n\nc\n\nd", "x", "```x\na\nb\n```\n\n---\n\n```x\nc\nd\n```"),
                ("```swift\nlet a = 1\n```\n\na\n\nb", nil, "```swift\nlet a = 1\n```\n\n```\na\nb\n```"),
                ("> a\n>\n> b\n\nc\n\nd", "x", "> ```x\n> a\n> b\n> ```\n\n```x\nc\nd\n```")
            ]
            for (source, info, expected) in cases {
                let editor = MarkdownTextView.editing(source, in: self)
                editor.selectedRange = NSRange(location: 0, length: editor.projectedText.utf16.count - 1)

                editor.perform(.convertBlock(.code(info: info)))

                XCTAssertEqual(editor.document, MarkdownDocument(markdown: expected), source)
            }

            let list = MarkdownTextView.editing("- a\n- b", in: self)
            list.selectedRange = NSRange(location: 0, length: 3)
            list.perform(.convertBlock(.code(info: "x")))
            XCTAssertEqual(list.document.blocks, [.list(MarkdownList(kind: .unordered, isTight: true, items: ["a", "b"].map {
                MarkdownListItem(blocks: [.codeBlock(info: "x", content: $0)])
            }))])
        }

        func testHeadingFromACodeBlockKeepsTheCaretInTheHeading() {
            // Lines: "      x" at 0, "" at 8, "  yz  " at 9, then the empty line after the final newline at 16.
            let cases: [(caret: Int, expected: Int)] = [(0, 0), (7, 1), (8, 2), (12, 3), (16, 4)]
            for (caret, expected) in cases {
                let editor = MarkdownTextView.editing("```\n      x\n\n  yz  \n```\n\nafter", in: self)
                editor.selectedRange = NSRange(location: caret, length: 0)

                editor.perform(.convertBlock(.heading(.one)))

                XCTAssertEqual(editor.projectedText, "x yz\nafter\n")
                XCTAssertEqual(editor.selectedRange, NSRange(location: expected, length: 0), "caret \(caret)")
            }
        }
    }
#endif
