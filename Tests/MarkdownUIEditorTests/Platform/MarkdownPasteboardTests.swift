#if os(macOS) || os(iOS) || os(visionOS)
    import Foundation
    @testable import MarkdownUIEditor
    import UniformTypeIdentifiers
    import XCTest

    #if os(macOS)
        import AppKit

        private typealias Pasteboard = NSPasteboard
    #else
        import UIKit

        private typealias Pasteboard = UIPasteboard
    #endif

    /// Cut, drag, drop and other text that arrives without the paste command. Uses private pasteboards only.
    @MainActor final class MarkdownPasteboardTests: XCTestCase {
        private static let table = "| A | B |\n| --- | --- |\n| 1 | 2 |"
        private static let rich = "a **bold** and [link](https://a.b) ![alt](x.png) z\n\n" + table + "\n\nend"

        func testCutThenPasteGivesTheOriginalAsCopyAndPasteDo() throws {
            for (selection, remaining) in [
                (NSRange(location: 2, length: 15), "a &#32;z\n\n" + Self.table + "\n\nend"),
                // The table, and from the first paragraph into the last.
                (NSRange(location: 20, length: 1), "a **bold** and [link](https://a.b) ![alt](x.png) z\n\nend"),
                (NSRange(location: 2, length: 21), "a nd")
            ] {
                let editor = makeEditor(Self.rich)
                editor.pasteboard = makePasteboard()
                let original = editor.document
                editor.selectedRange = selection
                editor.copy(nil)
                let copied = MarkdownEditorClipboard.read(from: editor.pasteboard)

                editor.cut(nil)

                XCTAssertEqual(MarkdownEditorClipboard.read(from: editor.pasteboard), copied)
                XCTAssertEqual(MarkdownDocument(markdown: editor.document.markdown), MarkdownDocument(markdown: remaining), "\(selection)")
                assertShowsDocument(editor, "cut \(selection)")

                try XCTUnwrap(editor.undoManager).undo()
                XCTAssertEqual(editor.document, original, "\(selection)")
                assertShowsDocument(editor, "undone cut \(selection)")
            }

            let editor = makeEditor(Self.rich)
            editor.pasteboard = makePasteboard()
            let original = editor.document
            editor.selectedRange = NSRange(location: 2, length: 15)
            editor.cut(nil)
            editor.paste(nil)
            XCTAssertEqual(editor.document, original)
            assertShowsDocument(editor, "cut and paste")
        }

        func testAReadOnlyEditorCopiesButDoesNotCut() {
            let editor = makeEditor("**bold**")
            editor.pasteboard = makePasteboard()
            editor.isEditable = false
            editor.selectedRange = NSRange(location: 0, length: 4)

            editor.copy(nil)
            editor.cut(nil)

            XCTAssertEqual(MarkdownEditorClipboard.read(from: editor.pasteboard)?.markdown, "**bold**")
            XCTAssertEqual(editor.document.markdown, "**bold**\n")
        }

        func testPlainTextOfACopiedTableImageOrRuleIsReadable() {
            for (markdown, expected) in [
                ("a ![alt](x.png) b", "a alt b\n"),
                ("a ![](x.png)", "a x.png\n"),
                (Self.table, "A\tB\n1\t2\n"),
                ("text\n\n---\n\nend", "text\n---\nend\n"),
                ("| A |\n| - |\n| ![alt](x.png) **b**<br>c |", "A\nalt b c\n")
            ] {
                let editor = makeEditor(markdown)
                editor.selectedRange = NSRange(location: 0, length: editor.projectedText.utf16.count)

                XCTAssertEqual(editor.editingSession.clipboardPayload()?.plainText, expected, markdown)
            }
        }

        func testInsertedLineSeparatorsBecomeLinesAndParagraphs() {
            for (text, expected) in [
                ("a\r\nb", "helloa\nb world\n"), ("a\u{2028}b", "helloa\nb world\n"), ("a\u{2029}b", "helloa\nb world\n"),
                ("a\n\nb", "helloa\n\nb world\n"), ("a\r\n\r\nb", "helloa\n\nb world\n")
            ] {
                let editor = makeEditor("hello world")
                editor.selectedRange = NSRange(location: 5, length: 0)

                editor.type(text)

                XCTAssertEqual(editor.document.markdown, expected, text.debugDescription)
                assertShowsDocument(editor, text.debugDescription)
            }
        }

        func testMovingASelectionInsideTheEditorKeepsItsMarkdown() throws {
            let link = "[link](https://a.b) ![alt](x.png)"
            let cases: [(source: String, selected: String, target: Int, expected: String)] = [
                ("**bold** and \(link) tail", "bold", 20, "&#32;and \(link) tail**bold**"),
                ("start **bold** \(link) tail", "link \u{FFFC} ", 0, "\(link) start **bold** tail"),
                // A table moves behind the next paragraph, and back in front of the one before it.
                ("one\n\n" + Self.table + "\n\ntwo\n\nend", "\u{FFFC}", 10, "one\n\ntwo\n\n" + Self.table + "\n\nend"),
                // Several blocks move into another paragraph.
                ("# T\n\n- a\n- b\n\nend", "a\nb\n", 9, "# T\n\nend\n\n- a\n- b")
            ]
            for (source, selected, target, expected) in cases {
                let editor = makeEditor(source)
                let original = editor.document
                let range = (editor.projectedText as NSString).range(of: selected)
                XCTAssertGreaterThan(range.length, 0, selected)
                editor.selectedRange = range
                let undoManager = try XCTUnwrap(editor.undoManager)

                XCTAssertTrue(try drop(from: editor, at: target, in: editor))

                XCTAssertEqual(
                    MarkdownDocument(markdown: editor.document.markdown).markdown.replacingOccurrences(of: "  ", with: " "),
                    MarkdownDocument(markdown: expected).markdown.replacingOccurrences(of: "  ", with: " "),
                    source
                )
                assertShowsDocument(editor, source)
                undoManager.undo()
                XCTAssertEqual(editor.document, original, source)
                XCTAssertFalse(undoManager.canUndo, source)
                assertShowsDocument(editor, "undone \(source)")
            }
        }

        func testMovingAnySelectionLosesNoTextAndUndoesInOneStep() throws {
            let sources = [
                "# Head\n\none **two** [three](https://a.b)\\\nfour\n\n- a\n- [x] b\n  - c\n\nend",
                "first\n\n" + Self.table + "\n\n> quote ![alt](x.png)\n\n---\n\nlast",
                "text\n\n```swift\nlet a\nlet b\n```\n\n1. one\n2. two",
                "text\n\n<div>\nx\n</div>\n\nend"
            ]
            let editor = makeEditor("")
            let undoManager = try XCTUnwrap(editor.undoManager)
            func characters() -> [Character] {
                editor.projectedText.filter { !$0.isWhitespace }.sorted()
            }
            for source in sources {
                let original = MarkdownDocument(markdown: source)
                editor.document = original
                let text = characters()
                let length = editor.projectedText.utf16.count
                for start in stride(from: 0, to: length, by: 3) {
                    for selected in [1, 5, 12] where start + selected <= length {
                        for target in stride(from: 0, through: length, by: 4) {
                            let message = "\(start), \(selected) to \(target) in \(source)"
                            editor.selectedRange = NSRange(location: start, length: selected)
                            editor.editingSession.moveText(in: [editor.selectedRange], to: target)

                            let moved = characters()
                            XCTAssertEqual(String(moved), String(text), message)
                            assertShowsDocument(editor, message)
                            if undoManager.canUndo {
                                undoManager.undo()
                            }
                            XCTAssertEqual(editor.document, original, message)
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

        func testMovingWholeLinesKeepsThemBlocksOfTheirOwn() throws {
            let cases: [(source: String, moved: String, target: Int, expected: String)] = [
                ("one\n\ntwo\n\nthree", "one\n", 8, "two\n\none\n\n|three"),
                ("# one\n\ntwo\n\nthree", "one\n", 8, "two\n\n# one\n\n|three"),
                ("one\n\n# two\n\nthree", "three\n", 0, "three\n\n|one\n\n# two"),
                ("one\n\ntwo\n\n---\n\nthree", "one\ntwo\n", 10, "---\n\none\n\ntwo\n\n|three"),
                // Dropped inside or at the end of another line, which they split.
                ("# one\n\nthree", "one\n", 6, "th\n\n# one\n\n|ree"),
                ("# one\n\nthree", "one\n", 9, "three\n\n# one|"),
                // List items become items of the list that they are moved to, also without their line break.
                ("- one\n- two\n- three", "three\n", 0, "- three\n- |one\n- two"),
                ("- one\n- two\n- three", "three", 0, "- three\n- |one\n- two"),
                ("- one\n- two\n- three", "one\n", 13, "- two\n- three\n- one|"),
                ("- one\n- two\n- three", "one", 10, "- two\n- th\n- one\n- |ree"),
                ("- [x] one\n- two\n\npara", "one\n", 8, "- two\n\n* [x] one\n\n|para"),
                ("- one\n  - two\n\npara", "one\n", 8, "- two\n\n* one\n\n|para")
            ]
            for (source, moved, target, expected) in cases {
                let editor = makeEditor(source)
                let original = editor.document
                let range = (editor.projectedText as NSString).range(of: moved)
                editor.selectedRange = range

                editor.editingSession.moveText(in: [range], to: target)

                assertDocument(of: editor, is: expected, "\(moved.debugDescription) in \(source)")
                try XCTUnwrap(editor.undoManager).undo()
                XCTAssertEqual(editor.document, original, source)
                assertShowsDocument(editor, "undone \(source)")
            }
        }

        func testCuttingAWholeLineAndPastingItKeepsItsBlock() {
            for (source, line, target, remaining, expected) in [
                ("one\n\ntwo\n\nthree", "one\n", "three", "two\n\nthree", "two\n\none\n\n|three"),
                ("# one\n\ntwo\n\nthree", "one\n", "three", "two\n\nthree", "two\n\n# one\n\n|three"),
                ("one\n\n# two\n\nthree", "one\n", "three", "# two\n\nthree", "# two\n\none\n\n|three")
            ] {
                let editor = makeEditor(source)
                editor.pasteboard = makePasteboard()
                editor.selectedRange = (editor.projectedText as NSString).range(of: line)

                editor.cut(nil)

                XCTAssertEqual(MarkdownDocument(markdown: editor.document.markdown), MarkdownDocument(markdown: remaining), source)
                editor.selectedRange = NSRange(location: (editor.projectedText as NSString).range(of: target).location, length: 0)
                editor.paste(nil)
                assertDocument(of: editor, is: expected, source)
            }
        }

        func testCuttingTheLineBreakBesideAnAtomicBlockLeavesACaret() {
            for block in [Self.table, "---", "<div>\nx\n</div>"] {
                let editor = makeEditor("text\n\n" + block + "\n\nend")
                let document = editor.document
                let end = editor.projectedText.utf16.count - 5
                for location in [4, end] {
                    editor.pasteboard = makePasteboard()
                    editor.selectedRange = NSRange(location: location, length: 1)

                    editor.cut(nil)

                    XCTAssertEqual(editor.selectedRange, NSRange(location: location, length: 0), "\(block) \(location)")
                    XCTAssertEqual(editor.document, document, "\(block) \(location)")
                }
            }
        }

        /// A host that keeps a note at the top of the document.
        func testTextMovedWhileTheHostChangesTheDocumentIsNeitherLostNorDoubled() throws {
            for (moved, target, expected) in [("one ", 8, "two one three"), ("three", 0, "threeone two ")] {
                let editor = makeEditor("one two three")
                let host = NotingHost()
                editor.markdownDelegate = host
                let range = (editor.projectedText as NSString).range(of: moved)
                editor.selectedRange = range

                editor.editingSession.moveText(in: [range], to: target)

                XCTAssertEqual(host.received, [MarkdownDocument(blocks: [.paragraph([.text(expected)])])])
                XCTAssertEqual(editor.projectedText, "NOTE\n\(expected)\n")
                assertShowsDocument(editor, moved)
                try XCTUnwrap(editor.undoManager).undo()
                XCTAssertEqual(editor.projectedText, "NOTE\none two three\n")
            }
        }

        func testMovingTextInsideACellReachesTheHostOnce() throws {
            let editor = makeEditor("| A | B |\n| --- | --- |\n| one **two** three | 2 |")
            let host = NotingHost()
            host.addsNote = false
            editor.markdownDelegate = host
            let cell = editor.cells()[2]
            for (range, target, expected) in [
                (NSRange(location: 0, length: 4), 8, "**two** one three"), (NSRange(location: 4, length: 4), 0, "one **two** three")
            ] {
                cell.selectedRange = range
                XCTAssertTrue(try drop(from: cell, at: target, in: cell))
                XCTAssertEqual(host.received.last, MarkdownDocument(markdown: "| A | B |\n| --- | --- |\n| \(expected) | 2 |"))
            }
            XCTAssertEqual(host.received.count, 2)
        }

        func testCellsUseThePasteboardOfTheEditor() {
            let editor = makeEditor("| A | B |\n| --- | --- |\n| **one** | 2 |")
            editor.pasteboard = makePasteboard()
            let cells = editor.cells()
            cells[2].selectedRange = NSRange(location: 0, length: 3)
            cells[2].copy(nil)
            XCTAssertEqual(MarkdownEditorClipboard.read(from: editor.pasteboard)?.markdown, "**one**")
            cells[3].selectedRange = NSRange(location: 1, length: 0)
            cells[3].paste(nil)
            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "| A | B |\n| --- | --- |\n| **one** | 2**one** |"))
        }

        func testDroppingASelectionOnItselfChangesNothing() throws {
            let editor = makeEditor(Self.rich)
            let original = editor.document
            for target in [2, 8, 17] {
                editor.selectedRange = NSRange(location: 2, length: 15)
                XCTAssertTrue(try drop(from: editor, at: target, in: editor))
                XCTAssertEqual(editor.document, original)
                XCTAssertEqual(editor.undoManager?.canUndo, false)
            }
        }

        func testDraggingToAnotherEditorKeepsMarkdown() throws {
            let source = makeEditor("**bold** and [link](https://a.b) ![alt](x.png)")
            source.selectedRange = NSRange(location: 0, length: 15)
            let target = makeEditor("tail")

            XCTAssertTrue(try drop(from: source, at: 4, in: target))

            XCTAssertEqual(target.document.markdown, "tail**bold** and [link](https://a.b) ![alt](x.png)\n")
            assertShowsDocument(target, "drop from another editor")
        }

        func testDraggingBetweenCellsAndTheDocumentKeepsContent() throws {
            let source = "| A | B |\n| --- | --- |\n| **bold** [l](https://a.b) ![alt](x.png) | 2 |\n\n**text** ![pic](y.png) tail"
            func markdown(_ cells: String, _ text: String) -> MarkdownDocument {
                MarkdownDocument(markdown: "| A | B |\n| --- | --- |\n| \(cells) |\n\n\(text)")
            }
            let cell = "**bold** [l](https://a.b) ![alt](x.png)"
            let text = "**text** ![pic](y.png) tail"

            // From a cell to the end of the document.
            var editor = makeEditor(source)
            var cells = editor.cells()
            cells[2].selectedRange = NSRange(location: 0, length: 8)
            XCTAssertTrue(try drop(from: cells[2], at: editor.projectedText.utf16.count - 1, in: editor))
            XCTAssertEqual(MarkdownDocument(markdown: editor.document.markdown), markdown("\(cell) | 2", text + cell))
            assertShowsDocument(editor, "cell to document")
            editor.assertCellsShowDocument("cell to document")

            // From a cell to another one.
            editor = makeEditor(source)
            cells = editor.cells()
            cells[2].selectedRange = NSRange(location: 0, length: 8)
            XCTAssertTrue(try drop(from: cells[2], at: 1, in: cells[3]))
            XCTAssertEqual(MarkdownDocument(markdown: editor.document.markdown), markdown("\(cell) | 2\(cell)", text))
            editor.assertCellsShowDocument("cell to cell")

            // Inside a cell, which moves the text.
            editor = makeEditor(source)
            cells = editor.cells()
            cells[2].selectedRange = NSRange(location: 0, length: 4)
            XCTAssertTrue(try drop(from: cells[2], at: 8, in: cells[2]))
            XCTAssertTrue(cells[2].cellText.hasPrefix(" l "), cells[2].cellText)
            XCTAssertTrue(cells[2].cellText.hasSuffix("bold"), cells[2].cellText)
            editor.assertCellsShowDocument("inside a cell")
            try XCTUnwrap(editor.undoManager).undo()
            XCTAssertEqual(editor.document, MarkdownDocument(markdown: source))
            editor.assertCellsShowDocument("undone move inside a cell")

            // From the document to a cell, also text with the whole table, of which a cell keeps the text.
            for (range, expected) in [
                (NSRange(location: 2, length: 6), "**text** ![pic](y.png)"),
                (NSRange(location: 0, length: 6), "A\tB<br />bold l alt\t2<br />text")
            ] {
                editor = makeEditor(source)
                cells = editor.cells()
                editor.selectedRange = range
                XCTAssertTrue(try drop(from: editor, at: 1, in: cells[3]))
                XCTAssertEqual(MarkdownDocument(markdown: editor.document.markdown), markdown("\(cell) | 2\(expected)", text), expected)
                assertShowsDocument(editor, "document to cell")
            }
        }

        #if os(macOS)
            private let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 400), styleMask: [.titled], backing: .buffered, defer: false)

            override func tearDown() async throws {
                window.contentView = nil
                window.orderOut(nil)
            }

            /// Shows an editor in the test's only window. AppKit gets the undo manager from the window.
            private func makeEditor(_ markdown: String) -> MarkdownTextView {
                let editor = MarkdownTextView(usingTextLayoutManager: true)
                editor.frame = NSRect(x: 0, y: 0, width: 500, height: 400)
                window.contentView = editor
                editor.undoManager?.removeAllActions()
                editor.document = MarkdownDocument(markdown: markdown)
                window.makeFirstResponder(editor)
                return editor
            }

            private func makePasteboard() -> NSPasteboard {
                let pasteboard = NSPasteboard.withUniqueName()
                addTeardownBlock { @MainActor in pasteboard.releaseGlobally() }
                return pasteboard
            }

            /// Drags the selection of one text view to a character of another, as AppKit does with the mouse.
            private func drop(from source: NSTextView, at offset: Int, in target: NSTextView, operation: NSDragOperation = .every) throws -> Bool {
                let pasteboard = makePasteboard()
                XCTAssertTrue(source.writeSelection(to: pasteboard, types: source.writablePasteboardTypes))
                let layoutManager = try XCTUnwrap(target.textLayoutManager)
                layoutManager.ensureLayout(for: layoutManager.documentRange)
                target.window?.contentView?.layoutSubtreeIfNeeded()
                let targetWindow = try XCTUnwrap(target.window)
                let rect = target.firstRect(forCharacterRange: NSRange(location: offset, length: 0), actualRange: nil)
                let point = targetWindow.convertPoint(fromScreen: NSPoint(x: rect.minX, y: rect.midY))
                XCTAssertEqual(target.characterIndexForInsertion(at: target.convert(point, from: nil)), offset)
                // Text dropped in another view is copied, so its source keeps it.
                XCTAssertEqual(NSDragOperation.copy, source === target ? .copy : target.draggingUpdated(DraggingInfo(
                    pasteboard: pasteboard, source: source, location: point, window: targetWindow, operation: operation
                )))
                let info = DraggingInfo(pasteboard: pasteboard, source: source, location: point, window: targetWindow, operation: operation)
                return target.prepareForDragOperation(info) && target.performDragOperation(info)
            }

            func testNativePasteboardRepresentationKeepsMarkdown() {
                let editor = makeEditor("**bold** and [link](https://a.b) ![alt](x.png)")
                editor.selectedRange = NSRange(location: 0, length: 15)
                let pasteboard = makePasteboard()
                // What dragging a selection, Services and the standard cut write.
                XCTAssertTrue(editor.writeSelection(to: pasteboard, types: editor.writablePasteboardTypes))
                XCTAssertNotNil(MarkdownEditorClipboard.read(from: pasteboard)?.markdown)
                // What dropping it reads.
                let target = makeEditor("tail")
                target.selectedRange = NSRange(location: 4, length: 0)
                XCTAssertTrue(target.readSelection(from: pasteboard))
                XCTAssertEqual(target.document.markdown, "tail**bold** and [link](https://a.b) ![alt](x.png)\n")
            }

            func testDroppedRichTextTakesTheThemesStyle() throws {
                let rich = NSAttributedString(string: "RICH", attributes: [
                    .font: NSFont.boldSystemFont(ofSize: 30), .foregroundColor: NSColor.red, .link: try XCTUnwrap(URL(string: "https://x.y"))
                ])
                for documentType in [NSAttributedString.DocumentType.rtf, .rtfd] {
                    let editor = makeEditor("hello world")
                    editor.selectedRange = NSRange(location: 5, length: 0)
                    let pasteboard = makePasteboard()
                    pasteboard.clearContents()
                    let data = documentType == .rtf
                        ? rich.rtf(from: NSRange(location: 0, length: 4)) : rich.rtfd(from: NSRange(location: 0, length: 4))
                    pasteboard.setData(data, forType: documentType == .rtf ? .rtf : .rtfd)

                    XCTAssertTrue(editor.readSelection(from: pasteboard))
                    assertShowsDocument(editor, "dropped rich text")
                    editor.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))

                    XCTAssertEqual(editor.document.markdown, "helloRICHx world\n")
                    let attributes = editor.markdownTextStorage.attributes(at: 9, effectiveRange: nil)
                    XCTAssertEqual(attributes[.font] as? NSFont, editor.editorTheme.bodyAttributes[.font] as? NSFont)
                    XCTAssertNil(attributes[.link])
                }
            }

            func testStringReadFromAPasteboardGetsTheDocumentedLineHandling() {
                for (text, expected) in [("a\n\nb", "xa\n\nb\n"), ("a\r\nb", "xa\nb\n"), ("a\u{2028}b", "xa\nb\n")] {
                    let pasteboard = makePasteboard()
                    pasteboard.clearContents()
                    pasteboard.setString(text, forType: .string)
                    let editor = makeEditor("x")
                    editor.selectedRange = NSRange(location: 1, length: 0)

                    XCTAssertTrue(editor.readSelection(from: pasteboard, type: .string))

                    XCTAssertEqual(editor.document.markdown, expected)
                    assertShowsDocument(editor, text.debugDescription)
                }
            }

            /// Paste and Match Style reads the plain text only.
            func testReadingAStringLeavesOutTheMarkdown() {
                let pasteboard = makePasteboard()
                MarkdownEditorClipboard.write(markdown: "**b**", plainText: "b", to: pasteboard)
                let editor = makeEditor("x")
                editor.selectedRange = NSRange(location: 1, length: 0)

                XCTAssertTrue(editor.readSelection(from: pasteboard, type: .string))

                XCTAssertEqual(editor.document.markdown, "xb\n")
            }

            func testControlReturnInsertsALineBreakThatMarkdownKeeps() {
                for (source, expected) in [("helloworld", "hello\\\nworld\n"), ("# helloworld", "# hello\n\nworld\n")] {
                    let editor = makeEditor(source)
                    editor.selectedRange = NSRange(location: 5, length: 0)

                    editor.insertLineBreak(nil)

                    XCTAssertEqual(editor.document, MarkdownDocument(markdown: expected), source)
                    assertShowsDocument(editor, source)
                }

                let editor = makeEditor("| A |\n| --- |\n| ab |")
                let cell = editor.cells()[1]
                cell.setSelectedRange(NSRange(location: 1, length: 0))
                cell.insertLineBreak(nil)
                XCTAssertEqual(cell.string, "a\nb")
                XCTAssertEqual(editor.document, MarkdownDocument(markdown: "| A |\n| --- |\n| a<br />b |"))
            }

            func testCopyingSeveralSelectionsCopiesAllOfThem() {
                let editor = makeEditor("one two **three** four\n\n# Head")
                editor.pasteboard = makePasteboard()
                editor.selectedRanges = [NSRange(location: 0, length: 3), NSRange(location: 8, length: 5)].map(NSValue.init(range:))
                XCTAssertEqual(editor.editingSession.clipboardPayload(), MarkdownClipboardPayload(markdown: "one\n\n**three**", plainText: "one\nthree"))

                editor.cut(nil)

                XCTAssertEqual(MarkdownEditorClipboard.read(from: editor.pasteboard)?.markdown, "one\n\n**three**")
                XCTAssertEqual(editor.document, MarkdownDocument(blocks: [
                    .paragraph([.text(" two  four")]), .heading(level: .one, content: [.text("Head")])
                ]))
            }

            /// Services such as Make Upper Case return a plain string for the selection.
            func testTextReturnedByAServiceKeepsBlocksAndFormatting() {
                let cases: [(source: String, result: String, expected: String)] = [
                    ("say **bold** and [link](https://a.b)", "SAY BOLD AND LINK", "SAY **BOLD** AND [LINK](https://a.b)"),
                    ("- c\n- b\n- a", "a\nb\nc", "- a\n- b\n- c"),
                    ("one\n\n# two", "ONE\nTWO", "ONE\n\n# TWO"),
                    ("a\n\n```\nb\n```", "A\nB", "A\n\n```\nB\n```"),
                    // Text with other lines is pasted.
                    ("one\n\n# two", "x", "x")
                ]
                for (source, result, expected) in cases {
                    let editor = makeEditor(source)
                    editor.selectedRange = NSRange(location: 0, length: editor.projectedText.utf16.count - (source.hasSuffix("```") ? 2 : 1))
                    let pasteboard = makePasteboard()
                    pasteboard.clearContents()
                    pasteboard.setString(result, forType: .string)

                    XCTAssertTrue(editor.readSelection(from: pasteboard))

                    XCTAssertEqual(MarkdownDocument(markdown: editor.document.markdown), MarkdownDocument(markdown: expected), source)
                    assertShowsDocument(editor, source)
                }
                // The paste command and a drop still paste the same text.
                let editor = makeEditor("- c\n- b")
                editor.pasteboard = makePasteboard()
                editor.pasteboard.clearContents()
                editor.pasteboard.setString("a\nb", forType: .string)
                editor.selectedRange = NSRange(location: 0, length: 3)
                editor.paste(nil)
                XCTAssertEqual(MarkdownDocument(markdown: editor.document.markdown), MarkdownDocument(markdown: "- a\n  b"))
            }

            func testAServiceKeepsImagesTablesAndRules() throws {
                let table = "| A | B |\n| --- | --- |\n| C | D |"
                let same = { (text: String) in text }
                let cases: [(source: String, service: (String) -> String, expected: String)] = [
                    ("see ![pic](x.png) now", { $0.uppercased() }, "SEE ![pic](x.png) NOW"),
                    ("a **b** ![pic](x.png)\n\n# h", { $0.uppercased() }, "A **B** ![pic](x.png)\n\n# H"),
                    ("one\n\n---\n\ntwo", { $0.uppercased() }, "ONE\n\n---\n\nTWO"),
                    ("one\n\n\(table)\n\ntwo", { $0.uppercased() }, "ONE\n\n\(table)\n\nTWO"),
                    ("a **b** ![pic](x.png)\n\n\(table)\n\n---\n\n- c", same, "a **b** ![pic](x.png)\n\n\(table)\n\n---\n\n- c"),
                    // Images without alternative text, with the same one, and with one that is also a word.
                    ("see ![](x.png) now", { $0.uppercased() }, "SEE ![](x.png) NOW"),
                    ("![pic](a.png) or ![pic](b.png)", { $0.uppercased() }, "![pic](a.png) OR ![pic](b.png)"),
                    ("pic ![pic](x.png) **b**", { $0.uppercased() }, "PIC ![pic](x.png) **B**"),
                    // Only the words around the objects change, or their order.
                    ("see ![pic](x.png) now", { _ in "look at pic today" }, "look at ![pic](x.png) today"),
                    ("# ![pic](a.png) or ![pic](b.png)\n\n\(table)", { $0.replacingOccurrences(of: "or", with: "and") }, "# ![pic](a.png) and ![pic](b.png)\n\n\(table)"),
                    ("- b ![pic](b.png)\n- a ![pic](a.png)", { _ in "a pic\nb pic" }, "- a ![pic](a.png)\n- b ![pic](b.png)"),
                    ("- ![b](b.png)\n- ![a](a.png)", { _ in "a\nb" }, "- ![a](a.png)\n- ![b](b.png)")
                ]
                for (source, service, expected) in cases {
                    try assertService(service, on: source, gives: expected)
                }
            }

            /// A service can change or leave out the text that stands for an object, which stays then.
            func testAServiceThatChangesTheTextOfAnObjectLeavesTheObject() throws {
                let table = "| A | B |\n| --- | --- |\n| C | D |"
                let cases: [(source: String, result: String, expected: String)] = [
                    ("see ![pic](x.png) now\n\n# title", "voir photo ici\ntitre", "voir photo ici ![pic](x.png)\n\n# titre"),
                    ("see ![pic](x.png) now", "see now", "see now ![pic](x.png)"),
                    ("one\n\n---\n\n# two", "un\n\u{2014}\ndeux", "un\n\n---\n\n# deux"),
                    // Other cells, one row less, and no row.
                    ("one\n\n\(table)\n\n# two", "un\nE\tF\nG\tH\ndeux", "un\n\n\(table)\n\n# deux"),
                    ("one\n\n\(table)\n\n# two", "un\nA\tB\ndeux", "un\n\n\(table)\n\n# deux"),
                    ("one\n\n\(table)\n\n# two", "un\ndeux", "un\n\n\(table)\n\n# deux"),
                    // Text with other lines is pasted, with the objects where their text is or else after it.
                    ("```\ncode\n```\n\nsee ![pic](x.png)", "see pic\n\ncode", "see ![pic](x.png)\n\ncode"),
                    ("one\n\n---\n\nsee ![pic](x.png)", "short", "short ![pic](x.png)\n\n---"),
                    ("one\n\n---\n\nsee ![pic](x.png)", "one --- two\nthree pic\nfour", "one\n\n---\n\n&#32;two\nthree ![pic](x.png)\nfour")
                ]
                for (source, result, expected) in cases {
                    try assertService({ _ in result }, on: source, gives: expected)
                }
            }

            func testAServiceLeavesTheLineBreakBeforeItsTextInPlace() {
                let editor = makeEditor("one\n\n# two")
                editor.selectedRange = NSRange(location: 3, length: 4)

                run({ $0.uppercased() }, on: editor)

                XCTAssertEqual(editor.document, MarkdownDocument(markdown: "one\n\n# TWO"))
            }

            func testAServiceThatReturnsALineBreakChangesNothing() {
                for location in [3, 7] {
                    let editor = makeEditor("one\n\ntwo")
                    editor.selectedRange = NSRange(location: location, length: 1)

                    run({ $0 }, on: editor)

                    XCTAssertEqual(editor.document, MarkdownDocument(markdown: "one\n\ntwo"))
                    XCTAssertEqual(editor.undoManager?.canUndo, false)
                }
            }

            /// Runs a service on all text, with and without the last line break, and undoes it.
            private func assertService(
                _ service: (String) -> String, on source: String, gives expected: String, file: StaticString = #filePath, line: UInt = #line
            ) throws {
                for unselected in [0, 1] {
                    let editor = makeEditor(source)
                    let undoManager = try XCTUnwrap(editor.undoManager)
                    let original = editor.document
                    editor.selectedRange = NSRange(location: 0, length: editor.projectedText.utf16.count - unselected)

                    run({ text in unselected == 0 ? service(String(text.dropLast())) + "\n" : service(text) }, on: editor)

                    let message = "\(source.debugDescription) \(unselected)"
                    XCTAssertEqual(
                        MarkdownDocument(markdown: editor.document.markdown).markdown, MarkdownDocument(markdown: expected).markdown, message, file: file, line: line
                    )
                    assertShowsDocument(editor, message, file: file, line: line)
                    XCTAssertEqual(undoManager.canUndo, editor.document != original, message, file: file, line: line)
                    if undoManager.canUndo {
                        undoManager.undo()
                    }
                    XCTAssertEqual(editor.document, original, message, file: file, line: line)
                    XCTAssertFalse(undoManager.canUndo, message, file: file, line: line)
                    assertShowsDocument(editor, "undone \(message)", file: file, line: line)
                }
            }

            /// Gives the selection's plain text to a service and reads back what it returns, as AppKit does.
            private func run(_ service: (String) -> String, on editor: MarkdownTextView) {
                let pasteboard = makePasteboard()
                XCTAssertTrue(editor.writeSelection(to: pasteboard, types: editor.writablePasteboardTypes))
                let result = service(pasteboard.string(forType: .string) ?? "")
                pasteboard.clearContents()
                pasteboard.setString(result, forType: .string)
                XCTAssertTrue(editor.readSelection(from: pasteboard))
            }

            func testCopyDraggingKeepsTheSelectedText() throws {
                let editor = makeEditor("**bold** tail")
                editor.selectedRange = NSRange(location: 0, length: 4)

                XCTAssertTrue(try drop(from: editor, at: 9, in: editor, operation: .copy))

                XCTAssertEqual(editor.document.markdown, "**bold** tail**bold**\n")
            }
        #else
            private func makeEditor(_ markdown: String) -> MarkdownTextView {
                .editing(markdown, in: self)
            }

            private func makePasteboard() -> UIPasteboard {
                let pasteboard = UIPasteboard.withUniqueName()
                addTeardownBlock { @MainActor in UIPasteboard.remove(withName: pasteboard.name) }
                return pasteboard
            }

            /// Drags the selection of one text view to a character of another, as UIKit does with a finger.
            private func drop(from source: UITextView, at offset: Int, in target: UITextView) throws -> Bool {
                let session = DragDropSession()
                let request = try DragRequest(dragRange: XCTUnwrap(source.selectedTextRange), dragSession: session)
                session.items = source.textDragDelegate?.textDraggableView?(source, itemsForDrag: request) ?? []
                XCTAssertEqual(session.items.count, 1)
                return try drop(session, at: offset, in: target, isSameView: source === target)
            }

            private func drop(_ session: DragDropSession, at offset: Int, in target: UITextView, isSameView: Bool = false) throws -> Bool {
                let drop = try DropRequest(
                    dropPosition: XCTUnwrap(target.position(from: target.beginningOfDocument, offset: offset)),
                    suggestedProposal: UITextDropProposal(operation: isSameView ? .move : .copy),
                    isSameView: isSameView,
                    dropSession: session
                )
                let proposal = target.textDropDelegate?.textDroppableView?(target, proposalForDrop: drop)
                target.textDropDelegate?.textDroppableView?(target, willPerformDrop: drop)
                return proposal?.dropPerformer == .delegate
            }

            func testDroppingAndPastingItemsFromAnotherAppKeepsMarkdownAndLines() async throws {
                func provider(_ representations: [(UTType, String)]) -> NSItemProvider {
                    let provider = NSItemProvider()
                    for (type, text) in representations {
                        provider.registerDataRepresentation(for: type, visibility: .all) { completion in
                            completion(Data(text.utf8), nil)
                            return nil
                        }
                    }
                    return provider
                }
                let red = NSAttributedString(string: "RICH", attributes: [.font: UIFont.boldSystemFont(ofSize: 30), .foregroundColor: UIColor.red])
                let url = try XCTUnwrap(URL(string: "https://x.y/z"))
                let cases: [(providers: [NSItemProvider], expected: String)] = [
                    ([provider([(.markdown, "**b** "), (.utf8PlainText, "b ")])], "hello**b** world\n"),
                    ([provider([(.utf8PlainText, "a\r\nb")])], "helloa\nbworld\n"),
                    ([provider([(.utf8PlainText, "a\n\nb")])], "helloa\n\nbworld\n"),
                    ([NSItemProvider(object: red)], "helloRICHworld\n"),
                    ([NSItemProvider(object: url as NSURL)], "hellohttps://x.y/zworld\n"),
                    ([provider([(.utf8PlainText, "a")]), provider([(.utf8PlainText, "b")])], "helloa\nbworld\n")
                ]
                for (providers, expected) in cases {
                    for isDrop in [true, false] {
                        let editor = makeEditor("helloworld")
                        editor.selectedRange = NSRange(location: 5, length: 0)
                        if isDrop {
                            let session = DragDropSession()
                            session.items = providers.map(UIDragItem.init)
                            XCTAssertTrue(try drop(session, at: 5, in: editor))
                        } else {
                            editor.paste(itemProviders: providers)
                        }
                        let deadline = ContinuousClock.now + .seconds(5)
                        while editor.document.markdown == "helloworld\n", ContinuousClock.now < deadline {
                            try await Task.sleep(for: .milliseconds(5))
                        }

                        XCTAssertEqual(editor.document, MarkdownDocument(markdown: expected), "drop: \(isDrop)")
                        assertShowsDocument(editor, "drop: \(isDrop), \(expected)")
                    }
                }
            }

            func testAMoveOfTextThatChangedDuringTheDragLeavesItInPlace() throws {
                let editor = makeEditor("one two three")
                editor.selectedRange = NSRange(location: 0, length: 3)
                let session = DragDropSession()
                let request = try DragRequest(dragRange: XCTUnwrap(editor.selectedTextRange), dragSession: session)
                session.items = editor.textDragDelegate?.textDraggableView?(editor, itemsForDrag: request) ?? []
                editor.selectedRange = NSRange(location: 0, length: 0)
                editor.insertText("x")

                XCTAssertTrue(try drop(session, at: 14, in: editor, isSameView: true))

                XCTAssertEqual(editor.document.markdown, "xone two threeone\n")
            }

            func testPasteAndMatchStyleLeavesOutTheMarkdown() {
                let editor = makeEditor("x")
                editor.pasteboard = makePasteboard()
                MarkdownEditorClipboard.write(markdown: "**b**", plainText: "b", to: editor.pasteboard)
                editor.selectedRange = NSRange(location: 1, length: 0)

                editor.pasteAndMatchStyle(nil)

                XCTAssertEqual(editor.document.markdown, "xb\n")
            }

            func testAReadOnlyEditorKeepsItsDocumentWhenTextIsDropped() throws {
                let source = makeEditor("**bold**")
                source.selectedRange = NSRange(location: 0, length: 4)
                let editor = makeEditor("text")
                editor.isEditable = false

                _ = try drop(from: source, at: 4, in: editor)
                editor.paste(itemProviders: [NSItemProvider(object: "x" as NSString)])

                XCTAssertEqual(editor.document.markdown, "text\n")
            }
        #endif

        /// Asserts that a document has this Markdown, with the caret where `|` is, and is shown as rendered.
        private func assertDocument(of editor: MarkdownTextView, is expected: String, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
            let document = MarkdownDocument(markdown: expected.replacingOccurrences(of: "|", with: ""))
            XCTAssertEqual(MarkdownDocument(markdown: editor.document.markdown), document, message, file: file, line: line)
            let session = editor.editingSession
            let marked = session.makeProjection(document: MarkdownDocument(markdown: expected)).attributedString.string as NSString
            XCTAssertEqual(editor.selectedRange, NSRange(location: marked.range(of: "|").location, length: 0), message, file: file, line: line)
            assertShowsDocument(editor, message, file: file, line: line)
        }

        /// Asserts that the text, its attributes and its mappings match a fresh render of the document.
        private func assertShowsDocument(_ editor: MarkdownTextView, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertFalse(editor.document.markdown.contains("\u{FFFC}"), message, file: file, line: line)
            let expected = editor.editingSession.makeProjection(document: editor.document)
            XCTAssertEqual(editor.projectedText, expected.string, message, file: file, line: line)
            // Without source ranges, which typing and deleting inside a block leave as they were.
            let units = [editor.editingSession.projection.index, expected.index].map { $0.units.map { "\($0.path) \($0.kind) \($0.projectionRange)" } }
            XCTAssertEqual(units[0], units[1], message, file: file, line: line)
            let runs = [editor.markdownTextStorage, expected.attributedString].map { ProjectionComparison.runs(of: $0).map { "\($0.range) \($0.attributes)" } }
            XCTAssertEqual(runs[0], runs[1], message, file: file, line: line)
        }
    }

    /// Records the documents it gets and can keep a note at the top.
    @MainActor private final class NotingHost: MarkdownTextViewDelegate {
        var addsNote = true
        private(set) var received: [MarkdownDocument] = []

        func markdownTextView(_ textView: MarkdownTextView, didChange document: MarkdownDocument) {
            received.append(document)
            let note = MarkdownBlock.paragraph([.text("NOTE")])
            if addsNote, document.blocks.first != note {
                textView.document = MarkdownDocument(blocks: [note] + document.blocks)
            }
        }
    }

    #if os(macOS)
        /// A drag that AppKit would report while the mouse button is released over a view.
        @MainActor private final class DraggingInfo: NSObject, NSDraggingInfo {
            let draggingPasteboard: NSPasteboard
            let draggingSource: Any?
            let draggingLocation: NSPoint
            let draggingDestinationWindow: NSWindow?
            let draggingSourceOperationMask: NSDragOperation
            let draggingSequenceNumber = 1
            let draggedImageLocation = NSPoint.zero
            let draggedImage: NSImage? = nil
            var draggingFormation = NSDraggingFormation.default
            var animatesToDestination = false
            var numberOfValidItemsForDrop = 1
            let springLoadingHighlight = NSSpringLoadingHighlight.none

            init(pasteboard: NSPasteboard, source: Any?, location: NSPoint, window: NSWindow, operation: NSDragOperation) {
                self.draggingPasteboard = pasteboard
                self.draggingSource = source
                self.draggingLocation = location
                self.draggingDestinationWindow = window
                self.draggingSourceOperationMask = operation
            }

            func slideDraggedImage(to screenPoint: NSPoint) {}
            func enumerateDraggingItems(
                options: NSDraggingItemEnumerationOptions,
                for view: NSView?,
                classes: [AnyClass],
                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
            ) {}
            func resetSpringLoading() {}
        }
    #else
        /// A drag of some items over a view.
        @MainActor private final class DragDropSession: NSObject, UIDragSession, UIDropSession {
            var items: [UIDragItem] = []
            var localContext: Any?
            var localDragSession: any UIDragSession? { self }
            var progressIndicatorStyle = UIDropSessionProgressIndicatorStyle.none
            let progress = Progress()
            let allowsMoveOperation = true
            let isRestrictedToDraggingApplication = false

            func location(in view: UIView) -> CGPoint { .zero }
            func hasItemsConforming(toTypeIdentifiers typeIdentifiers: [String]) -> Bool {
                items.contains { item in typeIdentifiers.contains(where: item.itemProvider.hasItemConformingToTypeIdentifier) }
            }

            func canLoadObjects(ofClass aClass: any NSItemProviderReading.Type) -> Bool {
                items.contains { $0.itemProvider.canLoadObject(ofClass: aClass) }
            }

            func loadObjects(ofClass aClass: any NSItemProviderReading.Type, completion: @escaping ([any NSItemProviderReading]) -> Void) -> Progress {
                progress
            }
        }

        @MainActor private final class DragRequest: NSObject, UITextDragRequest {
            let dragRange: UITextRange
            let suggestedItems: [UIDragItem] = []
            let existingItems: [UIDragItem] = []
            let isSelected = true
            let dragSession: any UIDragSession

            init(dragRange: UITextRange, dragSession: any UIDragSession) {
                self.dragRange = dragRange
                self.dragSession = dragSession
            }
        }

        @MainActor private final class DropRequest: NSObject, UITextDropRequest {
            let dropPosition: UITextPosition
            let suggestedProposal: UITextDropProposal
            let isSameView: Bool
            let dropSession: any UIDropSession

            init(dropPosition: UITextPosition, suggestedProposal: UITextDropProposal, isSameView: Bool, dropSession: any UIDropSession) {
                self.dropPosition = dropPosition
                self.suggestedProposal = suggestedProposal
                self.isSameView = isSameView
                self.dropSession = dropSession
            }
        }
    #endif
#endif
