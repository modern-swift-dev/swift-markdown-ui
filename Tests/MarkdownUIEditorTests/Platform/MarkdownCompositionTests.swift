#if os(macOS) || os(iOS) || os(visionOS)
    @testable import MarkdownUIEditor
    import XCTest

    #if os(macOS)
        import AppKit
    #else
        import UIKit
    #endif

    /// Text composed with an input method or a dead key goes where typed text would.
    @MainActor final class MarkdownCompositionTests: XCTestCase {
        private static let blocks = "ab\n\n---\n\n| h |\n|---|\n| c |\n\n```\ncode\n```\n\n# cd\n\n- one\n- two"

        func testCompositionAtTheEndOfTheDocumentIsKept() {
            for (markdown, expected) in [("hi", "hi感x\n"), ("", "感x\n"), ("a\n\n# b", "a\n\n# b感x\n"), ("- a", "  - a感x\n")] {
                let editor = MarkdownTextView.editing(markdown, in: self)
                editor.selectedRange = NSRange(location: editor.projectedText.utf16.count, length: 0)

                editor.compose(["k", "か"])
                editor.commitComposition("感")
                editor.type("x")

                XCTAssertEqual(editor.document.markdown, expected)
                editor.assertProjectsDocument(markdown)
            }
        }

        func testComposingOverASelectionAcrossParagraphsReplacesIt() {
            let editor = MarkdownTextView.editing("hello world\n\nfoo bar", in: self)
            editor.selectedRange = NSRange(location: 6, length: 9)

            editor.compose(["´"])
            XCTAssertEqual(editor.composedRange, NSRange(location: 6, length: 1))
            editor.commitComposition("é")

            XCTAssertEqual(editor.projectedText, "hello é bar\n")
            XCTAssertEqual(editor.document.markdown, "hello é bar\n")
            XCTAssertEqual(editor.selectedRange, NSRange(location: 7, length: 0))
        }

        func testComposingOverSelectAllReplacesTheDocument() {
            for markdown in ["hello world\n\nfoo bar", "", "---", Self.blocks] {
                let editor = MarkdownTextView.editing(markdown, in: self)
                editor.selectAll(nil)

                editor.compose(["k", "か"])
                editor.commitComposition("か")

                XCTAssertEqual(editor.document.markdown, "か\n", markdown)
                editor.assertProjectsDocument(markdown)
            }
        }

        /// Composes over every short selection, across paragraphs, rules, tables, code and lists.
        func testComposingReplacesAnySelectionAsTypingDoes() {
            let length = MarkdownProjectionBuilder().build(document: MarkdownDocument(markdown: Self.blocks)).string.utf16.count
            let typing = MarkdownTextView.editing("", in: self)
            let composing = MarkdownTextView.editing("", in: self)
            for location in 0 ... length {
                for selected in 0 ... min(9, length - location) {
                    let range = NSRange(location: location, length: selected)
                    for editor in [typing, composing] {
                        editor.document = MarkdownDocument(markdown: Self.blocks)
                        editor.selectedRange = range
                    }

                    typing.type("é")
                    composing.compose(["´"])
                    composing.commitComposition("é")

                    XCTAssertEqual(composing.document, typing.document, "\(range)")
                    XCTAssertEqual(composing.projectedText, typing.projectedText, "\(range)")
                    XCTAssertEqual(composing.selectedRange, typing.selectedRange, "\(range)")
                }
            }
        }

        func testCancellingACompositionOverASelectionAcrossBlocksRestoresIt() {
            let editor = MarkdownTextView.editing(Self.blocks, in: self)
            let original = editor.document
            let host = RecordingHost()
            editor.markdownDelegate = host
            editor.selectedRange = NSRange(location: 1, length: 10)

            editor.compose(["n", "ni"])
            editor.cancelComposition()

            XCTAssertNil(editor.composedRange)
            XCTAssertEqual(editor.document, original)
            XCTAssertEqual(editor.selectedRange, NSRange(location: 1, length: 10))
            XCTAssertEqual(host.published, [])
            editor.assertProjectsDocument("cancelled")
        }

        func testCancellingACompositionOverSelectedTextTellsTheHost() {
            let editor = MarkdownTextView.editing("hello world", in: self)
            let host = RecordingHost()
            editor.markdownDelegate = host
            editor.selectedRange = NSRange(location: 5, length: 6)

            editor.compose(["n", "ni"])
            editor.cancelComposition()

            XCTAssertNil(editor.composedRange)
            XCTAssertEqual(editor.document.markdown, "hello\n")
            XCTAssertEqual(host.published, [editor.document])
            editor.type("x")
            XCTAssertEqual(editor.document.markdown, "hellox\n")
            editor.assertProjectsDocument("cancelled")
        }

        func testComposingOverASelectionThatStartsInALinkExtendsTheLinkAsTypingDoes() {
            for markdown in ["a [link](u) c\n\nnext", "# a [link](u)\n\n[next](v)", "a **bold** c\n\n- `next`"] {
                let length = MarkdownProjectionBuilder().build(document: MarkdownDocument(markdown: markdown)).string.utf16.count
                let typing = MarkdownTextView.editing("", in: self)
                let composing = MarkdownTextView.editing("", in: self)
                for location in 0 ..< length {
                    for selected in 0 ... length - location {
                        let range = NSRange(location: location, length: selected)
                        for editor in [typing, composing] {
                            editor.document = MarkdownDocument(markdown: markdown)
                            editor.selectedRange = range
                        }

                        typing.type("é")
                        typing.type("a")
                        composing.compose(["´"])
                        composing.commitComposition("é")
                        composing.type("a")

                        XCTAssertEqual(composing.document.markdown, typing.document.markdown, "\(markdown) \(range)")
                    }
                }
            }
        }

        func testARejectedCompositionKeepsAPrivateUseCharacter() {
            let editor = MarkdownTextView.editing("<p>\u{E000}x</p>\n\n---\n\nend", in: self)
            let original = editor.document
            let host = RecordingHost()
            editor.markdownDelegate = host
            let text = editor.projectedText as NSString
            let start = text.range(of: "\u{E000}").location + 1
            let range = NSRange(location: start, length: text.range(of: "\u{fffc}").location - start)
            editor.selectedRange = range

            editor.compose(["n"])
            editor.commitComposition("n")
            #if os(macOS)
                editor.selectedRange = NSRange(location: start, length: 0)
                editor.setMarkedText("n", selectedRange: NSRange(location: 1, length: 0), replacementRange: range)
                editor.unmarkText()
            #endif

            XCTAssertEqual(editor.document, original)
            XCTAssertEqual(host.published, [])
            editor.assertProjectsDocument("rejected")
        }

        func testOneUndoRestoresASelectionReplacedByAComposition() throws {
            for range in [NSRange(location: 1, length: 10), NSRange(location: 0, length: 5), NSRange(location: 2, length: 1)] {
                let editor = MarkdownTextView.editing(Self.blocks, in: self)
                hostForUndo(editor)
                let original = editor.document
                let undoManager = try XCTUnwrap(editor.undoManager)
                editor.selectedRange = range
                editor.compose(["n"])
                RunLoop.current.run(until: Date())
                editor.compose(["ni"])
                RunLoop.current.run(until: Date())
                editor.commitComposition("你")
                RunLoop.current.run(until: Date())
                let composed = editor.document
                XCTAssertNotEqual(composed, original)

                undoManager.undo()
                XCTAssertEqual(editor.document, original)
                editor.assertProjectsDocument("undo \(range)")
                XCTAssertFalse(undoManager.canUndo)
                undoManager.redo()
                XCTAssertEqual(editor.document, composed)
                editor.assertProjectsDocument("redo \(range)")
            }
        }

        func testUndoRestoresAReplacedSelectionWhenTheHostRewritesTheDocument() throws {
            let editor = MarkdownTextView.editing("HELLO\n\nWORLD", in: self)
            hostForUndo(editor)
            let original = editor.document
            let host = UppercasingHost()
            editor.markdownDelegate = host
            editor.selectedRange = NSRange(location: 3, length: 5)
            editor.compose(["n"])
            editor.commitComposition("n")
            RunLoop.current.run(until: Date())
            XCTAssertEqual(editor.document.markdown, "HELNRLD\n")
            XCTAssertEqual(host.changes, 1)

            try XCTUnwrap(editor.undoManager).undo()

            XCTAssertEqual(editor.document, original)
        }

        func testAThemeChangeKeepsTheComposition() {
            let editor = MarkdownTextView.editing("hello world", in: self)
            editor.selectedRange = NSRange(location: 5, length: 0)
            editor.compose(["ni"])

            editor.editorTheme = .gitHub
            editor.imageLoadingPolicy = .allowing(schemes: [])
            editor.baseURL = URL(string: "https://example.com")
            XCTAssertEqual(editor.composedRange, NSRange(location: 5, length: 2))
            editor.commitComposition("你")

            XCTAssertEqual(editor.document.markdown, "hello你 world\n")
            editor.assertProjectsDocument("theme change")
            RunLoop.current.run(until: Date())
            let font = editor.markdownTextStorage.attribute(.font, at: 0, effectiveRange: nil) as? NSObject
            XCTAssertEqual(font, editor.editingSession.theme.bodyAttributes[.font] as? NSObject)
        }

        func testACommandKeepsTheTextBeingComposed() {
            let editor = MarkdownTextView.editing("hello", in: self)
            editor.selectedRange = NSRange(location: 5, length: 0)
            editor.compose(["ni"])

            editor.perform(.convertBlock(.heading(.one)))

            XCTAssertNil(editor.composedRange)
            XCTAssertEqual(editor.document.markdown, "# helloni\n")
            editor.assertProjectsDocument("heading")
        }

        func testUndoDuringACompositionRestoresTheDocument() throws {
            for range in [NSRange(location: 6, length: 0), NSRange(location: 3, length: 5)] {
                let editor = MarkdownTextView.editing("hello\n\nworld", in: self)
                hostForUndo(editor)
                let original = editor.document
                editor.selectedRange = NSRange(location: 5, length: 0)
                editor.type("x")
                RunLoop.current.run(until: Date())
                editor.selectedRange = range
                editor.compose(["ni"])
                let host = RecordingHost()
                editor.markdownDelegate = host

                try XCTUnwrap(editor.undoManager).undo()

                XCTAssertNil(editor.composedRange)
                XCTAssertEqual(editor.document, original)
                XCTAssertEqual(host.published, [original])
                editor.type("y")
                editor.assertProjectsDocument("undo during composition")
            }
        }

        func testOpeningADocumentDuringACompositionDropsTheComposition() throws {
            for range in [NSRange(location: 6, length: 0), NSRange(location: 3, length: 5)] {
                let editor = MarkdownTextView.editing("hello\n\nworld", in: self)
                hostForUndo(editor)
                let host = RecordingHost()
                editor.markdownDelegate = host
                editor.selectedRange = range
                editor.compose(["ni"])

                editor.document = MarkdownDocument(markdown: "a")

                XCTAssertNil(editor.composedRange)
                XCTAssertEqual(editor.document.markdown, "a\n")
                XCTAssertEqual(host.published, [])
                XCTAssertFalse(try XCTUnwrap(editor.undoManager).canUndo)
                editor.selectedRange = NSRange(location: 1, length: 0)
                editor.type("y")
                XCTAssertEqual(editor.document.markdown, "ay\n")
                editor.assertProjectsDocument("opened")
            }
        }

        func testAReadOnlyEditorIgnoresComposition() {
            for range in [NSRange(location: 5, length: 0), NSRange(location: 3, length: 5)] {
                let editor = MarkdownTextView.editing("hello\n\nworld", in: self)
                editor.selectedRange = range
                editor.isEditable = false

                editor.compose(["X"])
                editor.unmarkText()

                XCTAssertEqual(editor.document.markdown, "hello\n\nworld\n")
                editor.assertProjectsDocument("read-only")
            }
        }

        func testAnEditorThatBecomesReadOnlyKeepsTheTextBeingComposed() throws {
            let editor = MarkdownTextView.editing("hello", in: self)
            hostForUndo(editor)
            let original = editor.document
            editor.selectedRange = NSRange(location: 5, length: 0)
            editor.compose(["に"])

            editor.isEditable = false
            editor.compose(["X"])

            XCTAssertNil(editor.composedRange)
            XCTAssertEqual(editor.document.markdown, "helloに\n")
            editor.assertProjectsDocument("read-only")
            editor.isEditable = true
            try XCTUnwrap(editor.undoManager).undo()
            XCTAssertEqual(editor.document, original)
        }

        func testACompositionInACellIsKeptWhenTheEditorLeavesItsWindow() throws {
            let (editor, cell) = try editorWithCell()
            cell.composeInCell("に")

            #if os(macOS)
                editor.window?.contentView = nil
            #else
                editor.removeFromSuperview()
            #endif

            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "|A|B|\n|-|-|\n|aに|b|"))
        }

        func testACompositionInACellIsKeptWhenFocusMoves() throws {
            let (editor, cell) = try editorWithCell()
            cell.composeInCell("に")

            #if os(macOS)
                editor.window?.makeFirstResponder(editor)
            #else
                editor.becomeFirstResponder()
            #endif

            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "|A|B|\n|-|-|\n|aに|b|"))
            #if os(macOS)
                XCTAssertFalse(cell.hasMarkedText())
            #else
                XCTAssertNil(cell.markedTextRange)
            #endif
        }

        func testAddingARowDuringACompositionInACellKeepsItAsItsOwnUndoStep() throws {
            let (editor, cell) = try editorWithCell()
            let original = editor.document
            let undoManager = try XCTUnwrap(editor.undoManager)
            undoManager.groupsByEvent = false
            func event(_ action: () -> Void) {
                undoManager.beginUndoGrouping()
                action()
                undoManager.endUndoGrouping()
            }
            cell.composeInCell("n")
            cell.composeInCell("に")
            event { cell.unmarkText() }
            let committed = MarkdownDocument(markdown: "|A|B|\n|-|-|\n|aに|b|")
            XCTAssertEqual(editor.document, committed)
            undoManager.undo()
            XCTAssertEqual(editor.document, original)
            undoManager.redo()
            XCTAssertEqual(editor.document, committed)

            try editor.focusFirstCell().composeInCell("ほ")
            event { editor.perform(.insertTableRow) }
            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "|A|B|\n|-|-|\n|aにほ|b|\n| | |"))
            editor.assertCellsShowDocument("row added")
        }

        func testCommittingMarkedTextInACellSavesIt() throws {
            let (editor, cell) = try editorWithCell()
            cell.composeInCell("に")
            cell.unmarkText()
            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "|A|B|\n|-|-|\n|aに|b|"))

            cell.composeInCell("ほ")
            cell.typeInCell("本")
            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "|A|B|\n|-|-|\n|aに本|b|"))
        }

        func testUndoDuringACompositionInACellRestoresTheTable() throws {
            let (editor, cell) = try editorWithCell()
            let original = editor.document
            cell.typeInCell("x")
            RunLoop.current.run(until: Date())
            XCTAssertNotEqual(editor.document, original)
            cell.composeInCell("に")

            try XCTUnwrap(editor.undoManager).undo()

            XCTAssertEqual(editor.document, original)
            XCTAssertEqual(cell.cellText, "a")
        }

        func testACellOfAReadOnlyEditorIgnoresComposition() throws {
            let (editor, cell) = try editorWithCell()
            let original = editor.document
            editor.isEditable = false

            cell.composeInCell("に")

            XCTAssertEqual(cell.cellText, "a")
            XCTAssertEqual(editor.document, original)
        }

        func testAThemeChangeKeepsACompositionInACell() throws {
            let (editor, cell) = try editorWithCell()
            let host = RecordingHost()
            editor.markdownDelegate = host
            cell.composeInCell("ni")

            editor.editorTheme = .gitHub
            cell.composeInCell("nih")
            XCTAssertEqual(host.published, [])
            cell.typeInCell("你")

            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "|A|B|\n|-|-|\n|a你|b|"))
            XCTAssertEqual(host.published, [editor.document])
            RunLoop.current.run(until: Date())
            let shown = try editor.firstCell()
            XCTAssertEqual(shown.cellText, "a你")
            XCTAssertEqual(shown.selectedRange, NSRange(location: 2, length: 0))
            let font = editor.editingSession.theme.bodyAttributes[.font] as? NSObject
            XCTAssertEqual(shown.cellStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSObject, font)
            shown.typeInCell("x")
            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "|A|B|\n|-|-|\n|a你x|b|"))
        }

        func testAThemeChangeAppliesOnceACompositionInACellIsCancelled() throws {
            let (editor, cell) = try editorWithCell()
            let original = editor.document
            cell.composeInCell("ni")
            editor.editorTheme = .gitHub

            cell.composeInCell("")

            RunLoop.current.run(until: Date())
            let shown = try editor.firstCell()
            XCTAssertEqual(editor.document, original)
            XCTAssertEqual(shown.cellText, "a")
            let font = editor.editingSession.theme.bodyAttributes[.font] as? NSObject
            XCTAssertEqual(shown.cellStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSObject, font)
        }

        func testMovingFocusToACellAfterAThemeChangeDuringACompositionKeepsItThere() throws {
            for (setsCaret, composesInCell) in [(true, true), (false, true), (true, false), (false, false)] {
                let message = "sets caret: \(setsCaret), composes in a cell: \(composesInCell)"
                let (editor, cell) = try editorWithCell("p\n\n|A|B|\n|-|-|\n|a|b|")
                if composesInCell {
                    cell.composeInCell("ni")
                } else {
                    focus(editor)
                    editor.selectedRange = NSRange(location: 1, length: 0)
                    editor.compose(["ni"])
                }
                editor.editorTheme = .gitHub

                let destination = editor.cells()[3]
                if setsCaret {
                    destination.focusCell()
                } else {
                    focus(destination)
                }
                destination.selectedRange = setsCaret ? NSRange(location: 1, length: 0) : destination.selectedRange
                XCTAssertTrue(editor.focusedCell === destination, message)
                RunLoop.current.run(until: Date())

                let focused = try XCTUnwrap(editor.focusedCell, message)
                XCTAssertTrue(focused === editor.cells()[3], message)
                focused.selectedRange = NSRange(location: 1, length: 0)
                focused.typeInCell("T")
                let texts = composesInCell ? ("p", "ani") : ("pni", "a")
                XCTAssertEqual(
                    editor.document, MarkdownDocument(markdown: "\(texts.0)\n\n|A|B|\n|-|-|\n|\(texts.1)|bT|"), message
                )
                assertShowsTheme(of: editor, message)
            }
        }

        func testMovingFocusToACellCommitsAParagraphBeingComposedBeforeItsTable() throws {
            let (editor, _) = try editorWithCell("p\n\n|A|B|\n|-|-|\n|a|b|")
            focus(editor)
            editor.selectedRange = NSRange(location: 2, length: 0)
            editor.compose(["ni"])
            let destination = editor.cells()[3]

            destination.focusCell()

            XCTAssertTrue(editor.focusedCell === destination)
            XCTAssertTrue(destination === editor.cells()[3])
            destination.typeInCell("T")
            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "p\n\nni\n\n|A|B|\n|-|-|\n|a|bT|"))
        }

        func testCommittingMarkedTextPublishesOneDocumentAndOneUndoStep() throws {
            for range in [NSRange(location: 5, length: 6), NSRange(location: 3, length: 0), NSRange(location: 8, length: 8)] {
                let editor = MarkdownTextView.editing("hello world\n\nfoo bar", in: self)
                hostForUndo(editor)
                let original = editor.document
                let undoManager = try XCTUnwrap(editor.undoManager)
                let host = RecordingHost()
                editor.markdownDelegate = host
                editor.selectedRange = range
                editor.compose(["n"])
                RunLoop.current.run(until: Date())
                editor.compose(["ni"])
                RunLoop.current.run(until: Date())

                editor.unmarkText()

                XCTAssertEqual(host.published, [editor.document], "\(range)")
                XCTAssertNotEqual(editor.document, original)
                editor.assertProjectsDocument("\(range)")
                RunLoop.current.run(until: Date())
                undoManager.undo()
                XCTAssertEqual(editor.document, original, "\(range)")
                XCTAssertFalse(undoManager.canUndo, "\(range)")
            }
        }

        func testCommittingMarkedTextInACellPublishesOneDocument() throws {
            let (editor, cell) = try editorWithCell()
            let host = RecordingHost()
            editor.markdownDelegate = host
            cell.selectedRange = NSRange(location: 0, length: 1)
            cell.composeInCell("ni")

            cell.unmarkText()

            XCTAssertEqual(host.published, [MarkdownDocument(markdown: "|A|B|\n|-|-|\n|ni|b|")])
        }

        func testMovingFocusOutOfACellAfterAThemeChangeDuringACompositionKeepsItThere() throws {
            let (editor, cell) = try editorWithCell("p\n\n|A|B|\n|-|-|\n|a|b|")
            cell.composeInCell("ni")
            editor.editorTheme = .gitHub

            focus(editor)
            editor.selectedRange = NSRange(location: 1, length: 0)
            RunLoop.current.run(until: Date())

            XCTAssertNil(editor.focusedCell)
            XCTAssertTrue(editor.markdownIsFirstResponder)
            editor.type("T")
            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "pT\n\n|A|B|\n|-|-|\n|ani|b|"))
            assertShowsTheme(of: editor, "outside the table")
        }

        func testRemovingAnEditorAfterAThemeChangeDuringACompositionEndsItsFocus() throws {
            for composesInCell in [true, false] {
                let (editor, cell) = try editorWithCell("p\n\n|A|B|\n|-|-|\n|a|b|")
                let window = try XCTUnwrap(editor.window)
                if composesInCell {
                    cell.composeInCell("ni")
                } else {
                    focus(editor)
                    editor.selectedRange = NSRange(location: 1, length: 0)
                    editor.compose(["ni"])
                }
                editor.editorTheme = .gitHub

                #if os(macOS)
                    window.contentView = nil
                #else
                    let superview = try XCTUnwrap(editor.superview)
                    editor.removeFromSuperview()
                #endif
                XCTAssertFalse(editor.isFirstResponderInWindow(window))
                RunLoop.current.run(until: Date())
                XCTAssertFalse(editor.isFirstResponderInWindow(window))

                #if os(macOS)
                    window.contentView = editor
                #else
                    superview.addSubview(editor)
                #endif
                let texts = composesInCell ? ("p", "ani") : ("pni", "a")
                XCTAssertEqual(editor.document, MarkdownDocument(markdown: "\(texts.0)\n\n|A|B|\n|-|-|\n|\(texts.1)|b|"))
                assertShowsTheme(of: editor, "composes in a cell: \(composesInCell)")
            }
        }

        func testAThemeChangeWaitsForACompositionThatFollowsAnother() throws {
            let (editor, cell) = try editorWithCell()
            cell.composeInCell("ni")
            editor.editorTheme = .gitHub
            cell.typeInCell("你")
            let next = editor.cells()[3]
            next.focusCell()
            next.composeInCell("ha")

            RunLoop.current.run(until: Date())
            XCTAssertTrue(next.isComposing)
            next.typeInCell("好")
            RunLoop.current.run(until: Date())

            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "|A|B|\n|-|-|\n|a你|b好|"))
            assertShowsTheme(of: editor, "second composition")
        }

        func testEmptyMarkedTextWithoutACompositionStartsNone() {
            let editor = MarkdownTextView.editing("hello\n\nworld", in: self)
            let original = editor.document
            let host = RecordingHost()
            editor.markdownDelegate = host

            editor.selectedRange = NSRange(location: 3, length: 5)
            editor.compose([""])
            XCTAssertEqual(editor.document, original)
            XCTAssertEqual(host.published, [])
            XCTAssertEqual(editor.selectedRange, NSRange(location: 3, length: 5))
            editor.assertProjectsDocument("selection")

            editor.selectedRange = NSRange(location: 2, length: 0)
            editor.compose([""])
            editor.pressReturn()
            XCTAssertEqual(editor.document.markdown, "he\n\nllo\n\nworld\n")
            XCTAssertEqual(host.published, [editor.document])
            editor.assertProjectsDocument("caret")

            editor.selectedRange = NSRange(location: 3, length: 2)
            editor.compose([""])
            XCTAssertEqual(editor.document.markdown, Self.emptyMarkedTextDeletesSelection ? "he\n\no\n\nworld\n" : "he\n\nllo\n\nworld\n")
            XCTAssertEqual(host.published.last, editor.document)
            editor.assertProjectsDocument("selection in a paragraph")
        }

        func testEmptyMarkedTextInACellTellsTheHost() throws {
            let (editor, cell) = try editorWithCell()
            cell.selectedRange = NSRange(location: 0, length: 1)

            cell.composeInCell("")

            let text = Self.emptyMarkedTextDeletesSelection ? "" : "a"
            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "|A|B|\n|-|-|\n|\(text)|b|"))
            editor.assertCellsShowDocument("empty marked text")
        }

        /// AppKit deletes a selection that empty marked text replaces, while UIKit keeps it.
        private static var emptyMarkedTextDeletesSelection: Bool {
            #if os(macOS)
                true
            #else
                false
            #endif
        }

        func testDiscardingACompositionInACellRestoresTheCell() throws {
            for undoes in [true, false] {
                let (editor, _) = try editorWithCell("para\n\n|A|B|\n|-|-|\n|a|b|")
                let original = editor.document
                if undoes {
                    editor.selectedRange = NSRange(location: 4, length: 0)
                    editor.type("x")
                    RunLoop.current.run(until: Date())
                }
                let cell = try editor.focusFirstCell()
                cell.composeInCell("ni")
                let host = RecordingHost()
                editor.markdownDelegate = host

                if undoes {
                    try XCTUnwrap(editor.undoManager).undo()
                    XCTAssertEqual(editor.document, original)
                    XCTAssertEqual(host.published, [original])
                } else {
                    editor.document = MarkdownDocument(markdown: "other\n\n|A|B|\n|-|-|\n|a|b|")
                    XCTAssertEqual(host.published, [])
                }

                XCTAssertEqual(try editor.firstCell().cellText, "a")
                try editor.focusFirstCell().typeInCell("Q")
                let paragraph = undoes ? "para" : "other"
                XCTAssertEqual(editor.document, MarkdownDocument(markdown: "\(paragraph)\n\n|A|B|\n|-|-|\n|aQ|b|"))
            }
        }

        #if os(macOS)
            func testComposingOverSeveralSelectionsReplacesTheFirst() {
                let cases = [
                    ([NSRange(location: 1, length: 2), NSRange(location: 8, length: 2)], "h你lo\n\nworld\n\nlast\n"),
                    ([NSRange(location: 1, length: 7), NSRange(location: 9, length: 2)], "h你rld\n\nlast\n")
                ]
                for (ranges, expected) in cases {
                    let editor = MarkdownTextView.editing("hello\n\nworld\n\nlast", in: self)
                    editor.selectedRanges = ranges.map(NSValue.init(range:))

                    editor.compose(["n", "ni"])
                    editor.commitComposition("你")

                    XCTAssertEqual(editor.document.markdown, expected)
                    editor.assertProjectsDocument("\(ranges)")
                }
            }
        #else
            func testStyledMarkedTextGoesWhereTypedTextWould() {
                let editor = MarkdownTextView.editing("ab\n\n---\n\ncd", in: self)
                editor.selectedRange = NSRange(location: 3, length: 0)
                editor.setAttributedMarkedText(NSAttributedString(string: "pred"), selectedRange: NSRange(location: 4, length: 0))
                editor.unmarkText()
                XCTAssertEqual(editor.document, MarkdownDocument(markdown: "ab\n\npred\n\n---\n\ncd"))
                editor.assertProjectsDocument("styled marked text")

                editor.isEditable = false
                let original = editor.document
                editor.setAttributedMarkedText(NSAttributedString(string: "X"), selectedRange: NSRange(location: 1, length: 0))
                editor.unmarkText()
                XCTAssertEqual(editor.document, original)
                editor.assertProjectsDocument("read-only")
            }
        #endif

        /// Moves keyboard focus without moving a caret.
        private func focus(_ view: CellTextView) {
            #if os(macOS)
                view.window?.makeFirstResponder(view)
            #else
                view.becomeFirstResponder()
            #endif
        }

        /// Asserts that the text and the cells of an editor have the fonts of its theme.
        private func assertShowsTheme(of editor: MarkdownTextView, _ message: String, line: UInt = #line) {
            let expected = editor.editingSession.theme.bodyAttributes[.font] as? NSObject
            let storages = [editor.markdownTextStorage, editor.cells().last?.cellStorage]
            for storage in storages {
                XCTAssertEqual(storage?.attribute(.font, at: 0, effectiveRange: nil) as? NSObject, expected, message, line: line)
            }
        }

        /// An editor in a window, and its focused first body cell with the caret at the end.
        private func editorWithCell(_ markdown: String = "|A|B|\n|-|-|\n|a|b|") throws -> (MarkdownTextView, CellTextView) {
            let editor = MarkdownTextView.editing(markdown, in: self)
            hostForUndo(editor)
            #if os(macOS)
                editor.window?.orderFront(nil)
            #endif
            return try (editor, editor.focusFirstCell())
        }

        /// An AppKit text view gets its undo manager from its window.
        private func hostForUndo(_ editor: MarkdownTextView) {
            #if os(macOS)
                let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = editor
                window.makeFirstResponder(editor)
                addTeardownBlock { @MainActor in window.orderOut(nil) }
            #endif
        }
    }

    @MainActor private final class UppercasingHost: MarkdownTextViewDelegate {
        private(set) var changes = 0

        func markdownTextView(_ textView: MarkdownTextView, didChange document: MarkdownDocument) {
            changes += 1
            textView.document = MarkdownDocument(markdown: document.markdown.uppercased())
        }
    }
#endif
