#if os(macOS) || os(iOS) || os(visionOS)
    import Foundation
    @testable import MarkdownUIEditor
    import XCTest

    #if os(macOS)
        import AppKit
    #else
        import UIKit
    #endif

    /// Copying from and pasting into the text around and inside every kind of block.
    @MainActor final class MarkdownPastingTests: XCTestCase {
        private static let table = "| A | B |\n| --- | --- |\n| 1 | 2 |"

        func testPastingBlocksAfterAnAtomicOrCodeBlockKeepsThatBlock() {
            let cases = [
                (Self.table, 1), (Self.table, 2), ("---", 1), ("---", 2), ("```swift\nlet a\n```", 7), ("<div>\nx\n</div>", 15)
            ]
            for (source, location) in cases {
                let editor = MarkdownTextView.editing(source, in: self)
                let block = editor.document.blocks[0]
                editor.selectedRange = NSRange(location: location, length: 0)

                XCTAssertTrue(editor.editingSession.paste(MarkdownClipboardPayload(markdown: "# H\n\n- l", plainText: "H\nl")))

                XCTAssertEqual(editor.document.blocks, [block] + MarkdownDocument(markdown: "# H\n\n- l").blocks, "\(source) \(location)")
                XCTAssertEqual(caretContext(in: editor), "l|\n", source)
                assertShowsDocument(editor, source)
            }
        }

        func testPastingPlainParagraphsAfterATableOrRuleKeepsIt() {
            for source in [Self.table, "---"] {
                for location in 1 ... 2 {
                    let editor = MarkdownTextView.editing(source, in: self)
                    let block = editor.document.blocks[0]
                    editor.selectedRange = NSRange(location: location, length: 0)

                    XCTAssertTrue(editor.editingSession.paste(MarkdownClipboardPayload(plainText: "one\n\ntwo")))

                    XCTAssertEqual(editor.document.blocks, [block, .paragraph([.text("one")]), .paragraph([.text("two")])], source)
                    assertShowsDocument(editor, source)
                }
            }
        }

        func testPastingOverTextNextToATableOrCodeBlockKeepsThatBlock() {
            let blocks = MarkdownClipboardPayload(plainText: "one\n\ntwo")
            let word = MarkdownClipboardPayload(markdown: "**x**", plainText: "x")
            let cases: [(source: String, selected: String, payload: MarkdownClipboardPayload, expected: String)] = [
                // From right after the table into the next paragraph, and from a paragraph up to the table.
                (Self.table + "\n\nnext", "\nne", blocks, Self.table + "\n\none\n\ntwoxt"),
                (Self.table + "\n\nnext", "\nne", word, Self.table + "\n\n**x**xt"),
                ("text\n\n" + Self.table, "xt\n", blocks, "teone\n\ntwo\n\n" + Self.table),
                ("text\n\n" + Self.table, "xt\n", word, "te**x**\n\n" + Self.table),
                ("text\n\n```\ncode\nmore\n```", "xt\nco", blocks, "teone\n\ntwo\n\n```\nde\nmore\n```"),
                ("text\n\n```\ncode\nmore\n```", "xt\nco", word, "te**x**\n\n```\nde\nmore\n```"),
                // Plain text stays in the code that the selection starts in, with its blank lines.
                ("```\ncode\n```\n\nafter", "de\n\naf", blocks, "```\ncoone\n\ntwo\n```\n\nter"),
                ("```\ncode\n```\n\nafter", "de\n\naf", MarkdownClipboardPayload(markdown: "one\n\ntwo"), "```\nco\n```\n\none\n\ntwoter"),
                // A list stays apart from the table after it.
                ("- a\n- b\n\n" + Self.table, "b\n", blocks, "- a\n- one\n\n  two\n\n" + Self.table)
            ]
            for (source, selected, payload, expected) in cases {
                let editor = MarkdownTextView.editing(source, in: self)
                editor.selectedRange = (editor.projectedText as NSString).range(of: selected)

                XCTAssertTrue(editor.editingSession.paste(payload))

                XCTAssertEqual(editor.document.markdown, MarkdownDocument(markdown: expected).markdown, source)
                assertShowsDocument(editor, source)
            }
        }

        func testPastedFormattingAndImagesSurviveOverAWholeLineAndAfterATable() {
            let payload = MarkdownClipboardPayload(markdown: "**bold** ![i](x.png)", plainText: "bold")
            for (source, range, expected) in [
                ("first\n\nsecond", NSRange(location: 0, length: 6), "**bold** ![i](x.png)second\n"),
                (Self.table, NSRange(location: 1, length: 0), Self.table + "\n\n**bold** ![i](x.png)\n"),
                (Self.table, NSRange(location: 2, length: 0), Self.table + "\n\n**bold** ![i](x.png)\n"),
                ("a", NSRange(location: 2, length: 0), "a**bold** ![i](x.png)\n")
            ] {
                let editor = MarkdownTextView.editing(source, in: self)
                editor.selectedRange = range

                XCTAssertTrue(editor.editingSession.paste(payload))

                XCTAssertEqual(editor.document, MarkdownDocument(markdown: expected), source)
                assertShowsDocument(editor, source)
            }
        }

        func testCopyingAWordWithItsSpaceKeepsTheSpace() throws {
            for (source, selected, expected) in [
                ("the big dog", "big ", "hello big world\n"),
                ("the big dog", " big", "hello  bigworld\n"),
                ("the **big** dog", "big ", "hello **big** world\n"),
                ("the\\\nbig\\\ndog", "big\n", "hello big\\\nworld\n"),
                ("the\\\nbig\\\ndog", "\nbig", "hello \\\nbigworld\n")
            ] {
                let copied = try copy(selected, from: source)
                let editor = MarkdownTextView.editing("hello world", in: self)
                editor.selectedRange = NSRange(location: 6, length: 0)

                XCTAssertTrue(editor.editingSession.paste(copied))

                XCTAssertEqual(editor.document.markdown, expected, selected)
                assertShowsDocument(editor, selected)
            }
        }

        func testMarkdownFromAnotherAppKeepsTheOuterSpaceOfItsPlainText() {
            for (payload, expected) in [
                (MarkdownClipboardPayload(markdown: "**big** ", plainText: "big "), "hello **big** world\n"),
                (MarkdownClipboardPayload(markdown: " big"), "hello  bigworld\n"),
                // The line break that ends Markdown source is not part of its text.
                (MarkdownClipboardPayload(markdown: "**big**\n", plainText: "big\n"), "hello **big**world\n"),
                (MarkdownClipboardPayload(markdown: "**big**\n", plainText: "**big**\n"), "hello **big**world\n"),
                (MarkdownClipboardPayload(markdown: "big\n"), "hello bigworld\n")
            ] {
                let editor = MarkdownTextView.editing("hello world", in: self)
                editor.selectedRange = NSRange(location: 6, length: 0)

                XCTAssertTrue(editor.editingSession.paste(payload))

                XCTAssertEqual(editor.document.markdown, expected, "\(payload)")
                assertShowsDocument(editor, "\(payload)")
            }
        }

        func testPastingAWordCopiedFromAnotherKindOfBlockKeepsTheParagraph() throws {
            for (markdown, word) in [
                ("# Some title", "title"), ("- first item", "item"), ("> quoted text", "text"), ("- parent\n  - child one", "one"),
                ("```\nlet value = 1\n```", "value"), ("<div>\nx\n</div>", "div")
            ] {
                let copied = try copy(word, from: markdown)
                let editor = MarkdownTextView.editing("hello world", in: self)
                editor.selectedRange = NSRange(location: 6, length: 0)

                XCTAssertTrue(editor.editingSession.paste(copied))

                XCTAssertEqual(editor.document.markdown, "hello \(word)world\n")
                assertShowsDocument(editor, word)
            }
        }

        func testCopyingANestedItemLeavesOutTheListAroundIt() throws {
            for (text, source, expected) in [
                ("child one", "- parent\n  - child one", "- child one"),
                ("one\ntwo", "- parent\n  1. zero\n  2. one\n  3. two", "2. one\n3. two"),
                ("ent\none", "- parent\n  - one", "- ent\n  - one"),
                ("two\nnext", "- one\n  - two\n- next", "- two\n- next")
            ] {
                let markdown = try XCTUnwrap(copy(text, from: source).markdown)
                XCTAssertEqual(MarkdownDocument(markdown: markdown), MarkdownDocument(markdown: expected), source)
            }
        }

        func testCopyFromTheEndOfAHeadingLineOmitsAnEmptyHeading() throws {
            XCTAssertEqual(try copy("\nfoo", from: "# Head\n\nfoo bar").markdown, "foo")
        }

        func testPastingAtTheEndOfADocumentEndingInAnAtomicBlockAddsAParagraph() {
            for source in [Self.table, "---", "<div>\nx\n</div>"] {
                for payload in [MarkdownClipboardPayload(plainText: "hello"), MarkdownClipboardPayload(markdown: "hello", plainText: "hello")] {
                    let editor = MarkdownTextView.editing(source, in: self)
                    let block = editor.document.blocks[0]
                    editor.selectedRange = NSRange(location: editor.projectedText.utf16.count, length: 0)

                    XCTAssertTrue(editor.editingSession.paste(payload))

                    XCTAssertEqual(editor.document.blocks, [block, .paragraph([.text("hello")])], source)
                    XCTAssertEqual(caretContext(in: editor), "o|\n", source)
                    assertShowsDocument(editor, source)
                }
            }
        }

        func testPastingParagraphsIntoAHeadingKeepsTheHeading() {
            for (location, pasted, expected) in [
                (5, " one\n\ntwo", "# Title one\n\ntwo\n"),
                (2, "one\n\ntwo", "# Tione\n\ntwotle\n"),
                (0, "one\n\ntwo", "one\n\n# twoTitle\n")
            ] {
                let editor = MarkdownTextView.editing("# Title", in: self)
                editor.selectedRange = NSRange(location: location, length: 0)

                XCTAssertTrue(editor.editingSession.paste(MarkdownClipboardPayload(plainText: pasted)))

                XCTAssertEqual(editor.document.markdown, expected)
                assertShowsDocument(editor, expected)
            }
        }

        func testPastingAListIntoAHeadingKeepsTheHeadingsText() {
            for (location, expected) in [(5, "# Title\n\n- a\n- b\n"), (0, "- a\n- b\n\n# Title\n")] {
                let editor = MarkdownTextView.editing("# Title", in: self)
                editor.selectedRange = NSRange(location: location, length: 0)

                XCTAssertTrue(editor.editingSession.paste(MarkdownClipboardPayload(markdown: "- a\n- b")))

                XCTAssertEqual(MarkdownDocument(markdown: editor.document.markdown).markdown, MarkdownDocument(markdown: expected).markdown)
                assertShowsDocument(editor, expected)
            }
        }

        func testPastedLinesAfterAHardBreakStaySoft() {
            let editor = MarkdownTextView.editing("a\\\nb", in: self)
            editor.selectedRange = NSRange(location: 2, length: 0)
            editor.editingSession.selectionDidChange()

            XCTAssertTrue(editor.editingSession.paste(MarkdownClipboardPayload(plainText: "p\nq")))

            XCTAssertEqual(editor.document.markdown, "a\\\np\nqb\n")
            assertShowsDocument(editor, "after a hard break")
        }

        func testPastingIntoCodeOrHTMLInsertsPlainText() {
            let payload = MarkdownClipboardPayload(markdown: "# H\n\n**b** ![i](x.png)", plainText: "H\n\nb \u{FFFC}")
            for (source, expected) in [
                ("```\nab\n```", MarkdownBlock.codeBlock(info: nil, content: "aH\n\nb b\n")),
                ("<ab>\n</ab>", .html("<aH\n\nb b>\n</ab>\n"))
            ] {
                let editor = MarkdownTextView.editing(source, in: self)
                let start = (editor.projectedText as NSString).range(of: "a").location
                editor.selectedRange = NSRange(location: start + 1, length: 0)

                XCTAssertTrue(editor.editingSession.paste(payload))

                XCTAssertEqual(editor.document.blocks, [expected], source)
                assertShowsDocument(editor, source)
            }
        }

        func testPastingScrollsToTheCaret() async throws {
            let lines = (0 ..< 60).map { "line \($0)" }.joined(separator: "\n\n")
            #if os(macOS)
                let frame = NSRect(x: 0, y: 0, width: 400, height: 200)
                let scrollView = NSScrollView(frame: frame)
                let editor = MarkdownTextView(usingTextLayoutManager: true)
                editor.frame = frame
                editor.isVerticallyResizable = true
                editor.maxSize = NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude)
                editor.textContainer?.widthTracksTextView = true
                scrollView.documentView = editor
                let window = TestWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = scrollView
                defer { window.contentView = nil }
                editor.document = MarkdownDocument(markdown: "start\n\nend")
                let pasteboard = NSPasteboard.withUniqueName()
                defer { pasteboard.releaseGlobally() }
                func isCaretVisible() -> Bool {
                    let caret = editor.convert(window.convertFromScreen(editor.firstRect(forCharacterRange: editor.selectedRange(), actualRange: nil)), from: nil)
                    return editor.visibleRect.intersects(caret.insetBy(dx: -1, dy: 0))
                }
            #else
                let editor = MarkdownTextView.editing("start\n\nend", in: self)
                let pasteboard = UIPasteboard.withUniqueName()
                defer { UIPasteboard.remove(withName: pasteboard.name) }
                func isCaretVisible() -> Bool {
                    guard let caret = editor.selectedTextRange?.end else {
                        return false
                    }
                    return editor.bounds.inset(by: editor.adjustedContentInset).intersects(editor.caretRect(for: caret).insetBy(dx: -1, dy: 0))
                }
            #endif
            editor.pasteboard = pasteboard
            try await Task.sleep(for: .milliseconds(100))
            for markdown in [lines, "```\n" + lines + "\n```\n\nlast"] {
                MarkdownEditorClipboard.write(markdown: markdown, plainText: lines, to: pasteboard)
                editor.document = MarkdownDocument(markdown: "start\n\nend")
                editor.selectedRange = NSRange(location: 5, length: 0)

                editor.paste(nil)
                try await Task.sleep(for: .milliseconds(100))

                XCTAssertGreaterThan(editor.selectedRange.location, 300)
                XCTAssertTrue(isCaretVisible())
            }
        }

        /// Pasted text looks at once as it does when the document is opened again.
        func testPastedTextLooksLikeAFreshRender() {
            let payloads = [
                MarkdownClipboardPayload(markdown: "**bold** and `code` [link](https://a.b) ![i](x.png)", plainText: "bold"),
                MarkdownClipboardPayload(plainText: "p\nq"),
                MarkdownClipboardPayload(plainText: "p\n\nq"),
                MarkdownClipboardPayload(plainText: " "),
                MarkdownClipboardPayload(plainText: "\u{FFFC}"),
                MarkdownClipboardPayload(markdown: "p\n\n- q\n- r\n\n---"),
                MarkdownClipboardPayload(markdown: "> p\n>\n> q\n\n" + Self.table),
                MarkdownClipboardPayload(markdown: "", plainText: "p")
            ]
            let sources = [
                "# Some *title*\n\nnext", "- [x] finished task\n- [ ] open", "a `some code` b\n\n> quote", "[a link](https://c.d) **bold**",
                Self.table + "\n\ntext\n\n---", "```\nlet a\n```\n\ntext\n\n<div>\nx\n</div>"
            ]
            #if os(macOS)
                // One window for all passes.
                let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 240), styleMask: [.titled], backing: .buffered, defer: false)
                defer { window.contentView = nil }
            #endif
            let editor = MarkdownTextView.editing("", in: self)
            #if os(macOS)
                window.contentView = editor
            #endif
            guard let undoManager = editor.undoManager else {
                return XCTFail("The editor has no undo manager")
            }
            undoManager.groupsByEvent = false
            defer { undoManager.groupsByEvent = true }
            for source in sources {
                let original = MarkdownDocument(markdown: source)
                editor.document = original
                let length = editor.projectedText.utf16.count
                // The start, the inside and the end of every line, and the end of the document.
                let locations = Set(editor.editingSession.projection.index.units.flatMap { unit in
                    [unit.projectionRange.location, unit.projectionRange.location + 2, unit.projectionRange.upperBound - 1]
                } + [length])
                for location in locations.sorted() {
                    for selected in [0, 1, 4] where location + selected <= length {
                        for payload in payloads {
                            let message = "\(payload) into \(source) at \(location), \(selected)"
                            editor.selectedRange = NSRange(location: location, length: selected)
                            undoManager.beginUndoGrouping()
                            XCTAssertTrue(editor.editingSession.paste(payload), message)
                            undoManager.endUndoGrouping()

                            assertShowsDocument(editor, message)
                            if selected == 0 {
                                // A table or rule that isn't selected stays.
                                for case let block in original.blocks where block == .thematicBreak || block == MarkdownDocument(markdown: Self.table).blocks[0] {
                                    XCTAssertTrue(editor.document.blocks.contains(block), message)
                                }
                            }
                            if undoManager.canUndo {
                                undoManager.undo()
                            }
                            XCTAssertEqual(editor.document, original, message)
                            assertShowsDocument(editor, "undoing \(message)")
                            undoManager.removeAllActions()
                            editor.document = original
                            if testRun?.failureCount ?? 0 > 5 {
                                return
                            }
                        }
                    }
                }
            }
        }

        /// A line copied or cut with its line break stays a block of its own where a line starts.
        func testPastingWholeLinesAtTheStartOfALineKeepsThemApart() throws {
            let cases: [(source: String, copied: String, target: String, expected: String)] = [
                ("one\n\ntwo\n\nthree", "one\n", "three", "one\n\ntwo\n\none\n\n|three"),
                ("# one\n\ntwo\n\nthree", "one\n", "three", "# one\n\ntwo\n\n# one\n\n|three"),
                ("one\n\n# two", "one\n", "two", "one\n\none\n\n# |two"),
                ("one\n\ntwo\n\nthree", "one\ntwo\n", "three", "one\n\ntwo\n\none\n\ntwo\n\n|three"),
                ("- a\n\npara\n\n1. one\n2. two", "a\n", "para", "- a\n\n* a\n\n|para\n\n1. one\n2. two")
            ]
            for (source, copied, target, expected) in cases {
                let payload = try copy(copied, from: source)
                let editor = MarkdownTextView.editing(source, in: self)
                editor.selectedRange = NSRange(location: (editor.projectedText as NSString).range(of: target, options: .backwards).location, length: 0)

                XCTAssertTrue(editor.editingSession.paste(payload))

                assertDocument(of: editor, is: expected, source)
            }
        }

        func testPastingWholeLinesOverWholeLinesKeepsTheNextLineApart() throws {
            for (source, copied, replaced, expected) in [
                ("one\n\ntwo\n\nthree", "one\n", "two\n", "one\n\none\n\n|three"),
                ("# one\n\ntwo\n\nthree", "one\n", "two\n", "# one\n\n# one\n\n|three"),
                ("one\n\ntwo\n\n---", "one\n", "two\n", "one\n\none\n\n|---")
            ] {
                let payload = try copy(copied, from: source)
                let editor = MarkdownTextView.editing(source, in: self)
                editor.selectedRange = (editor.projectedText as NSString).range(of: replaced)

                XCTAssertTrue(editor.editingSession.paste(payload))

                assertDocument(of: editor, is: expected, source)
            }
        }

        func testPastingBlocksAtTheStartOfAnHTMLBlockGoesBeforeIt() throws {
            let html = "<div>\nx\n</div>"
            for payload in try [
                MarkdownClipboardPayload(markdown: "# H\n\n- l", plainText: "H\nl"), MarkdownClipboardPayload(markdown: Self.table),
                copy("one\n", from: "one\n\ntwo")
            ] {
                let pasted = try MarkdownDocument(markdown: XCTUnwrap(payload.markdown)).blocks
                for source in [html, "text\n\n" + html] {
                    let editor = MarkdownTextView.editing(source, in: self)
                    let blocks = editor.document.blocks
                    editor.selectedRange = NSRange(location: (editor.projectedText as NSString).range(of: "<div>").location, length: 0)

                    XCTAssertTrue(editor.editingSession.paste(payload))

                    XCTAssertEqual(editor.document.blocks, blocks.dropLast() + pasted + blocks.suffix(1), "\(payload) \(source)")
                    assertShowsDocument(editor, "\(payload) \(source)")
                }
            }
        }

        /// Front matter is only front matter at the start of a document, so nothing goes before it.
        func testPastingBlocksAtTheStartOfFrontMatterGoesAfterIt() {
            let editor = MarkdownTextView.editing("---\ntitle: x\n---\n\ntext", in: self)
            let blocks = editor.document.blocks
            editor.selectedRange = NSRange(location: 0, length: 0)

            XCTAssertTrue(editor.editingSession.paste(MarkdownClipboardPayload(markdown: "# H\n\n- l", plainText: "H\nl")))

            XCTAssertEqual(editor.document.blocks, blocks.prefix(1) + MarkdownDocument(markdown: "# H\n\n- l").blocks + blocks.suffix(1))
            XCTAssertEqual(MarkdownDocument(markdown: editor.document.markdown), editor.document)
            assertShowsDocument(editor, "front matter")
        }

        func testPastingPlainTextOverAWholeHTMLBlockIsLiteral() {
            for (source, selected) in [
                ("<div>\nx\n</div>\n\nend", "<div>\nx\n</div>\n\nend"), ("<div>\nx\n</div>\n\nend", "<div>\nx\n</div>\n"),
                ("---\ntitle: x\n---\n\nend", "---\ntitle: x\n---\n\nend")
            ] {
                for (pasted, paragraphs) in [("one\n\n**two** # x", ["one", "**two** # x"]), ("**two** # x", ["**two** # x"])] {
                    let editor = MarkdownTextView.editing(source, in: self)
                    editor.selectedRange = (editor.projectedText as NSString).range(of: selected)
                    XCTAssertGreaterThan(editor.selectedRange.length, 0)
                    let kept = selected.hasSuffix("end") ? [] : editor.document.blocks.suffix(1)

                    XCTAssertTrue(editor.editingSession.paste(MarkdownClipboardPayload(plainText: pasted)))

                    XCTAssertEqual(editor.document.blocks, paragraphs.map { .paragraph([.text($0)]) } + kept, selected)
                    XCTAssertEqual(MarkdownDocument(markdown: editor.document.markdown), editor.document, selected)
                    assertShowsDocument(editor, selected)
                }
            }
        }

        /// The payload of copying the first occurrence of some projected text.
        private func copy(_ text: String, from markdown: String) throws -> MarkdownClipboardPayload {
            let editor = MarkdownTextView.editing(markdown, in: self)
            editor.selectedRange = (editor.projectedText as NSString).range(of: text)
            XCTAssertGreaterThan(editor.selectedRange.length, 0, text)
            return try XCTUnwrap(editor.editingSession.clipboardPayload())
        }

        /// The characters around the caret, with `|` in its place.
        private func caretContext(in editor: MarkdownTextView) -> String {
            let caret = editor.selectedRange
            XCTAssertEqual(caret.length, 0)
            let text = editor.projectedText as NSString
            let start = max(0, caret.location - 1)
            return text.substring(with: NSRange(location: start, length: caret.location - start)) + "|"
                + text.substring(with: NSRange(location: caret.location, length: min(1, text.length - caret.location)))
        }

        /// Asserts that a document has this Markdown, with the caret where `|` is, and is shown as rendered.
        private func assertDocument(of editor: MarkdownTextView, is expected: String, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(editor.selectedRange.length, 0, message, file: file, line: line)
            let document = MarkdownDocument(markdown: expected.replacingOccurrences(of: "|", with: ""))
            XCTAssertEqual(MarkdownDocument(markdown: editor.document.markdown), document, message, file: file, line: line)
            // The projected text up to the caret has as many lines, and as much of the last one, as the Markdown has.
            let marked = MarkdownTextView.editing(expected.replacingOccurrences(of: "|---", with: "|\n\n---"), in: self).projectedText as NSString
            XCTAssertEqual(editor.selectedRange.location, marked.range(of: "|").location, "caret, \(message)", file: file, line: line)
            assertShowsDocument(editor, message, file: file, line: line)
        }

        /// Asserts that the text, its attributes and its mappings match a fresh render of the document.
        private func assertShowsDocument(_ editor: MarkdownTextView, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertFalse(editor.document.markdown.contains("\u{FFFC}"), message, file: file, line: line)
            ProjectionComparison.assertEquivalent(
                editor.markdownTextStorage,
                editor.editingSession.projection.index,
                to: editor.editingSession.makeProjection(document: editor.document),
                message,
                file: file,
                line: line
            )
        }
    }
#endif
