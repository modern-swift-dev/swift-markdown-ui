#if os(macOS) || os(iOS) || os(visionOS)
    @testable import MarkdownUIEditor
    import XCTest

    /// Tables, horizontal rules and HTML blocks are atomic: key presses next to
    /// them remove the whole block or leave it unchanged.
    @MainActor final class MarkdownAtomicBlockEditingTests: XCTestCase {
        private static let table = "| A |\n| --- |\n| b |"
        private static let html = "<div>html</div>"

        func testBackspaceAfterAtomicBlockSelectsItThenDeletesIt() {
            for block in [Self.table, "---", Self.html] {
                let editor = MarkdownTextView.editing(block + "\n\nafter", in: self)
                let original = editor.document
                let paragraphStart = (editor.projectedText as NSString).range(of: "after").location
                editor.selectedRange = NSRange(location: paragraphStart, length: 0)

                editor.pressBackspace()

                XCTAssertEqual(editor.document, original, block)
                XCTAssertEqual(editor.selectedRange, NSRange(location: 0, length: paragraphStart - 1), block)
                editor.assertProjectsDocument(block)

                editor.pressBackspace()

                XCTAssertEqual(editor.document.blocks, [.paragraph([.text("after")])], block)
                XCTAssertEqual(editor.selectedRange, NSRange(location: 0, length: 0), block)
                editor.assertProjectsDocument(block)
            }
        }

        func testForwardDeleteBeforeAtomicBlockSelectsItThenDeletesIt() {
            for block in [Self.table, "---"] {
                let editor = MarkdownTextView.editing("before\n\n" + block, in: self)
                let original = editor.document
                editor.selectedRange = NSRange(location: 6, length: 0)

                editor.pressForwardDelete()

                XCTAssertEqual(editor.document, original, block)
                XCTAssertEqual(editor.selectedRange, NSRange(location: 7, length: 1), block)

                editor.pressForwardDelete()

                XCTAssertEqual(editor.document.blocks, [.paragraph([.text("before")])], block)
                editor.assertProjectsDocument(block)
            }
        }

        func testRawSourceIsShownEditedAndRestoredByUndo() throws {
            #if os(macOS)
                // An AppKit text view gets its undo manager from its window.
                let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
            #endif
            for (source, search, replacement) in [
                ("---\ntitle: x\n---\n", "x", "y"),
                ("[^1]: The note.\n", "note", "text"),
                ("> [!NOTE]\n> body\n", "NOTE", "TIP"),
                ("[foo]: http://x.com\n", "x.com", "y.com")
            ] {
                let markdown = source + "\nafter[^1] all\n"
                let editor = MarkdownTextView.editing(markdown, in: self)
                #if os(macOS)
                    window.contentView = editor
                    defer { window.contentView = nil }
                #endif
                XCTAssertTrue(editor.projectedText.hasPrefix(source), source)
                XCTAssertTrue(editor.projectedText.contains("after[^1] all"), source)
                let undoManager = try XCTUnwrap(editor.undoManager)
                undoManager.groupsByEvent = false
                defer { undoManager.groupsByEvent = true }
                func edit(_ text: String, with replacement: String) {
                    editor.selectedRange = (editor.projectedText as NSString).range(of: text, options: .backwards)
                    undoManager.beginUndoGrouping()
                    editor.type(replacement)
                    undoManager.endUndoGrouping()
                    editor.assertProjectsDocument(source)
                }

                edit("all", with: "some")
                XCTAssertEqual(editor.document.markdown, source + "\nafter[^1] some\n")
                edit(search, with: replacement)
                let edited = source.replacingOccurrences(of: search, with: replacement) + "\nafter[^1] some\n"
                XCTAssertEqual(editor.document.markdown, edited)
                XCTAssertEqual(MarkdownDocument(markdown: edited), editor.document)
                edit("1", with: "2")
                XCTAssertTrue(editor.document.markdown.hasSuffix("\nafter[^2] some\n"), editor.document.markdown)

                undoManager.undo()
                XCTAssertEqual(editor.document.markdown, edited)
                undoManager.undo()
                undoManager.undo()
                XCTAssertEqual(editor.document.markdown, markdown)
                undoManager.redo()
                undoManager.redo()
                XCTAssertEqual(editor.document.markdown, edited)
                undoManager.removeAllActions()
            }
        }

        func testCopyAndPasteKeepRawSource() throws {
            let markdown = "---\ntitle: x\n---\n\nText[^1].\n\n> [!NOTE]\n> body\n\n[^1]: The note.\n\n[foo]: http://x.com\n"
            let source = MarkdownTextView.editing(markdown, in: self)
            source.selectedRange = NSRange(location: 0, length: (source.projectedText as NSString).length)
            let all = try XCTUnwrap(source.editingSession.clipboardPayload())
            XCTAssertEqual(all.markdown.map { MarkdownDocument(markdown: $0) }, source.document)

            let copy = MarkdownTextView.editing("", in: self)
            XCTAssertTrue(copy.editingSession.paste(all))
            XCTAssertTrue(copy.document.markdown.hasPrefix(markdown), copy.document.markdown)
            copy.assertProjectsDocument(markdown)

            source.selectedRange = (source.projectedText as NSString).range(of: "Text[^1].")
            let sentence = try XCTUnwrap(source.editingSession.clipboardPayload())
            let other = MarkdownTextView.editing("Before.", in: self)
            other.selectedRange = NSRange(location: 7, length: 0)
            XCTAssertTrue(other.editingSession.paste(sentence))
            XCTAssertEqual(other.document.markdown, "Before.Text[^1].\n")
            other.assertProjectsDocument(markdown)
        }

        func testTypingAfterTableOrRuleAttachmentStartsParagraph() {
            for block in [Self.table, "---"] {
                let editor = MarkdownTextView.editing(block + "\n\nafter", in: self)
                let original = editor.document
                editor.selectedRange = NSRange(location: 1, length: 0)

                editor.type("x")

                XCTAssertEqual(editor.document.blocks, [original.blocks[0], .paragraph([.text("x")]), original.blocks[1]], block)
                XCTAssertEqual(editor.selectedRange, NSRange(location: 3, length: 0), block)
                editor.assertProjectsDocument(block)
            }
        }

        func testReturnAfterTableOrRuleAttachmentStartsParagraph() {
            for block in [Self.table, "---"] {
                let editor = MarkdownTextView.editing(block + "\n\nafter", in: self)
                let original = editor.document
                editor.selectedRange = NSRange(location: 1, length: 0)

                editor.pressReturn()

                XCTAssertEqual(editor.document.blocks, [original.blocks[0], .paragraph([]), original.blocks[1]], block)
                XCTAssertEqual(editor.selectedRange, NSRange(location: 2, length: 0), block)
                editor.assertProjectsDocument(block)
            }
        }

        func testTypingAtTheStartOfATableOrRuleLineStartsAParagraphBeforeIt() {
            for block in [Self.table, "---"] {
                for (markdown, start) in [("before\n\n" + block, 7), (block + "\n\nafter", 0)] {
                    let editor = MarkdownTextView.editing(markdown, in: self)
                    var expected = editor.document.blocks
                    let index = start == 0 ? 0 : 1
                    expected.insert(.paragraph([.text("x")]), at: index)
                    editor.selectedRange = NSRange(location: start, length: 0)

                    editor.type("x")

                    XCTAssertEqual(editor.document.blocks, expected, markdown)
                    XCTAssertEqual(editor.selectedRange, NSRange(location: start + 1, length: 0), markdown)
                    editor.assertProjectsDocument(markdown)
                }
            }
        }

        func testReturnAtTheStartOfATableOrRuleLineInsertsAnEmptyParagraphBeforeIt() {
            for block in [Self.table, "---"] {
                for (markdown, start) in [("before\n\n" + block, 7), (block + "\n\nafter", 0)] {
                    let editor = MarkdownTextView.editing(markdown, in: self)
                    var expected = editor.document.blocks
                    expected.insert(.paragraph([]), at: start == 0 ? 0 : 1)
                    editor.selectedRange = NSRange(location: start, length: 0)

                    editor.pressReturn()

                    XCTAssertEqual(editor.document.blocks, expected, markdown)
                    XCTAssertEqual(editor.selectedRange, NSRange(location: start, length: 0), markdown)
                    editor.assertProjectsDocument(markdown)
                }
            }
        }

        func testPastingAtTheStartOfATableOrRuleLineInsertsTheBlocksBeforeIt() {
            let payloads: [(MarkdownClipboardPayload, [MarkdownBlock], caretOffset: Int)] = [
                (MarkdownClipboardPayload(plainText: "plain"), [.paragraph([.text("plain")])], 5),
                (MarkdownClipboardPayload(plainText: "one\n\ntwo"), [.paragraph([.text("one")]), .paragraph([.text("two")])], 7),
                (MarkdownClipboardPayload(markdown: "**bold**", plainText: "bold"), [.paragraph([.strong([.text("bold")])])], 4),
                (
                    MarkdownClipboardPayload(markdown: "# Title\n\nbody", plainText: "Title\n\nbody"),
                    [.heading(level: .one, content: [.text("Title")]), .paragraph([.text("body")])],
                    10
                ),
                // A last block without inline text leaves the caret at the start of the table or rule.
                (MarkdownClipboardPayload(markdown: "```\ncode\n```"), [.codeBlock(info: nil, content: "code\n")], 6)
            ]
            for block in [Self.table, "---"] {
                for (markdown, start) in [("before\n\n" + block, 7), (block + "\n\nafter", 0)] {
                    for (payload, pasted, caretOffset) in payloads {
                        let editor = MarkdownTextView.editing(markdown, in: self)
                        var expected = editor.document.blocks
                        expected.insert(contentsOf: pasted, at: start == 0 ? 0 : 1)
                        editor.selectedRange = NSRange(location: start, length: 0)

                        XCTAssertTrue(editor.editingSession.paste(payload))

                        let message = "\(markdown) + \(pasted)"
                        XCTAssertEqual(editor.document.blocks, expected, message)
                        XCTAssertEqual(editor.selectedRange, NSRange(location: start + caretOffset, length: 0), message)
                        editor.assertProjectsDocument(message)
                    }
                }
            }
        }

        func testPastingBlankTextAtTheStartOfATableOrRuleLineChangesNothing() {
            for block in [Self.table, "---"] {
                for payload in [MarkdownClipboardPayload(markdown: " \n\n"), MarkdownClipboardPayload(plainText: "\n \n")] {
                    let editor = MarkdownTextView.editing(block + "\n\nafter", in: self)
                    let original = editor.document
                    editor.selectedRange = NSRange(location: 0, length: 0)

                    XCTAssertTrue(editor.editingSession.paste(payload))

                    XCTAssertEqual(editor.document, original, block)
                }
            }
        }

        func testTypingAtEndOfDocumentEndingInAtomicBlockAddsParagraph() {
            for block in ["---", Self.html, Self.table] {
                let editor = MarkdownTextView.editing("before\n\n" + block, in: self)
                let original = editor.document
                let end = editor.projectedText.utf16.count
                editor.selectedRange = NSRange(location: end, length: 0)

                editor.type("y")

                XCTAssertEqual(editor.document.blocks, original.blocks + [.paragraph([.text("y")])], block)
                XCTAssertEqual(editor.selectedRange, NSRange(location: end + 1, length: 0), block)
                editor.assertProjectsDocument(block)
            }
        }

        /// Documents and carets where typed text starts a paragraph, with the index of that paragraph.
        private static var paragraphStartingCarets: [(markdown: String, caret: (String) -> Int, index: Int)] {
            [table, "---"].flatMap { block -> [(markdown: String, caret: (String) -> Int, index: Int)] in
                [
                    (block + "\n\nafter", { _ in 1 }, 1),
                    (block + "\n\nafter", { _ in 0 }, 0),
                    ("before\n\n" + block, { _ in 7 }, 1)
                ]
            } + [table, "---", html].map { block in
                ("before\n\n" + block, { $0.utf16.count }, 2)
            }
        }

        func testComposingWhereTypedTextStartsAParagraphShowsAndCommitsTheTextThere() {
            for (markdown, caret, index) in Self.paragraphStartingCarets {
                let editor = MarkdownTextView.editing(markdown, in: self)
                let start = caret(editor.projectedText)
                let message = "\(markdown) at \(start)"
                var expected = editor.document.blocks
                expected.insert(.paragraph([.text("你好")]), at: index)
                editor.selectedRange = NSRange(location: start, length: 0)

                editor.compose(["n", "ni"])

                guard let marked = editor.composedRange else {
                    XCTFail("The composition should be in progress: \(message)")
                    continue
                }
                // The marked text is on a line of its own, not on the table's or rule's line.
                let text = editor.projectedText as NSString
                XCTAssertEqual(text.substring(with: marked), "ni", message)
                XCTAssertTrue(marked.location == 0 || text.substring(with: NSRange(location: marked.location - 1, length: 1)) == "\n", message)
                XCTAssertEqual(text.substring(with: NSRange(location: NSMaxRange(marked), length: 1)), "\n", message)

                editor.commitComposition("你好")

                XCTAssertNil(editor.composedRange, message)
                XCTAssertEqual(editor.document.blocks, expected, message)
                XCTAssertEqual(editor.selectedRange, NSRange(location: marked.location + 2, length: 0), message)
                editor.assertProjectsDocument(message)
            }
        }

        func testCancellingACompositionWhereTypedTextStartsAParagraphChangesNothing() {
            for (markdown, caret, _) in Self.paragraphStartingCarets {
                let editor = MarkdownTextView.editing(markdown, in: self)
                let original = editor.document
                let originalText = editor.projectedText
                let start = caret(originalText)
                let message = "\(markdown) at \(start)"
                editor.selectedRange = NSRange(location: start, length: 0)

                editor.compose(["n", "ni"])
                editor.cancelComposition()

                XCTAssertNil(editor.composedRange, message)
                XCTAssertEqual(editor.document, original, message)
                XCTAssertEqual(editor.projectedText, originalText, message)
            }
        }

        func testOneUndoRemovesTheParagraphACompositionStarted() throws {
            for (markdown, caret, _) in Self.paragraphStartingCarets {
                let editor = MarkdownTextView.editing(markdown, in: self)
                #if os(macOS)
                    // An AppKit text view gets its undo manager from its window.
                    let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
                    window.contentView = editor
                    defer { window.contentView = nil }
                #endif
                let original = editor.document
                let start = caret(editor.projectedText)
                let message = "\(markdown) at \(start)"
                editor.selectedRange = NSRange(location: start, length: 0)
                let undoManager = try XCTUnwrap(editor.undoManager)
                undoManager.groupsByEvent = false
                defer { undoManager.groupsByEvent = true }
                // Each input method step is a separate event, with its own undo group.
                func event(_ action: () -> Void) {
                    undoManager.beginUndoGrouping()
                    action()
                    undoManager.endUndoGrouping()
                }

                event { editor.compose(["n"]) }
                event { editor.compose(["ni"]) }
                event { editor.commitComposition("你好") }
                XCTAssertNotEqual(editor.document, original, message)

                undoManager.undo()

                XCTAssertEqual(editor.document, original, message)
                editor.assertProjectsDocument(message)
                undoManager.removeAllActions()
            }
        }

        func testUndoAndRedoKeepTheTextTypedWhereTypedTextStartsAParagraph() throws {
            for (markdown, caret, index) in Self.paragraphStartingCarets {
                let editor = MarkdownTextView.editing(markdown, in: self)
                #if os(macOS)
                    let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
                    window.contentView = editor
                    defer { window.contentView = nil }
                #endif
                let original = editor.document
                let start = caret(editor.projectedText)
                let message = "\(markdown) at \(start)"
                // The document with a paragraph of typed text where typed text starts one.
                func typed(_ text: String) -> MarkdownDocument {
                    var blocks = original.blocks
                    blocks.insert(.paragraph([.text(text)]), at: index)
                    return MarkdownDocument(blocks: blocks)
                }
                editor.selectedRange = NSRange(location: start, length: 0)
                let undoManager = try XCTUnwrap(editor.undoManager)
                undoManager.groupsByEvent = false
                defer { undoManager.groupsByEvent = true }
                // Each key press is a separate event, with its own undo group.
                func event(_ action: () -> Void) {
                    undoManager.beginUndoGrouping()
                    action()
                    undoManager.endUndoGrouping()
                }
                func assertShows(_ expected: MarkdownDocument, line: UInt = #line) {
                    XCTAssertEqual(editor.document, expected, message, line: line)
                    editor.assertProjectsDocument(message, line: line)
                }

                event { editor.type("x") }
                event { editor.type("y") }
                event { editor.type("z") }
                assertShows(typed("xyz"))

                undoManager.undo()
                assertShows(typed("xy"))
                undoManager.undo()
                assertShows(typed("x"))
                undoManager.redo()
                assertShows(typed("xy"))

                undoManager.undo()
                assertShows(typed("x"))
                undoManager.undo()
                assertShows(original)
                undoManager.redo()
                assertShows(typed("x"))
                undoManager.redo()
                assertShows(typed("xy"))
                undoManager.redo()
                assertShows(typed("xyz"))
                undoManager.removeAllActions()
            }
        }

        func testCommittingACompositionWithUnmarkTextEndsItAtOnce() throws {
            let editor = MarkdownTextView.editing("---\n\nafter", in: self)
            #if os(macOS)
                let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
                window.contentView = editor
                window.makeFirstResponder(editor)
                defer { window.contentView = nil }
            #endif
            let undoManager = try XCTUnwrap(editor.undoManager)
            editor.selectedRange = NSRange(location: 1, length: 0)

            editor.compose(["ni"])
            editor.unmarkText()

            XCTAssertNil(editor.composedRange)
            XCTAssertTrue(undoManager.isUndoRegistrationEnabled)
            XCTAssertEqual(editor.document.blocks[1], .paragraph([.text("ni")]))
            undoManager.removeAllActions()
        }

        func testLeavingTheWindowMidCompositionRecordsUndoAgain() throws {
            let editor = MarkdownTextView.editing("---\n\nafter", in: self)
            #if os(macOS)
                let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 240, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
                window.contentView = editor
                window.makeFirstResponder(editor)
            #endif
            let undoManager = try XCTUnwrap(editor.undoManager)
            editor.selectedRange = NSRange(location: 1, length: 0)

            editor.compose(["ni"])
            #if os(macOS)
                window.contentView = nil
            #else
                editor.removeFromSuperview()
            #endif

            XCTAssertTrue(undoManager.isUndoRegistrationEnabled)
            undoManager.removeAllActions()
        }

        func testReturnAtEndOfDocumentEndingInAtomicBlockAddsParagraph() {
            for block in ["---", Self.html] {
                let editor = MarkdownTextView.editing("before\n\n" + block, in: self)
                let original = editor.document
                editor.selectedRange = NSRange(location: editor.projectedText.utf16.count, length: 0)

                editor.pressReturn()

                XCTAssertEqual(editor.document.blocks, original.blocks + [.paragraph([])], block)
                editor.assertProjectsDocument(block)
            }
        }
    }
#endif
