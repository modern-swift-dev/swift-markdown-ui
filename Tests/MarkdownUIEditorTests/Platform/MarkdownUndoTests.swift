#if os(macOS) || os(iOS) || os(visionOS)
    @testable import MarkdownUIEditor
    import XCTest

    #if os(macOS)
        import AppKit

        private typealias PlatformFont = NSFont
    #else
        import UIKit

        private typealias PlatformFont = UIFont
    #endif

    @MainActor final class MarkdownUndoTests: XCTestCase {
        func testUndoLeavesADocumentTheHostOpenedUnchanged() throws {
            // The opened documents are longer, shorter, and the edited one with a paragraph added above.
            for opened in ["Note B is a separate and longer note", "hi", "", "NEW FIRST PARAGRAPH\n\nhello worldXYZ"] {
                let (editor, undoManager) = try makeEditor("hello world")
                editor.selectedRange = NSRange(location: 11, length: 0)
                for character in "XYZ" {
                    event(undoManager) { editor.type(String(character)) }
                }
                editor.selectedRange = NSRange(location: 0, length: 5)
                event(undoManager) { editor.perform(.toggleInline(.strong)) }
                XCTAssertEqual(editor.document.markdown, "**hello** worldXYZ\n")

                editor.document = MarkdownDocument(markdown: opened)
                let document = editor.document

                XCTAssertFalse(undoManager.canUndo, opened)
                for _ in 0 ..< 4 {
                    undoManager.undo()
                }
                XCTAssertEqual(editor.document, document, opened)
                editor.assertProjectsDocument(opened)
            }
        }

        func testRedoLeavesADocumentTheHostOpenedUnchanged() throws {
            let (editor, undoManager) = try makeEditor("hello")
            editor.selectedRange = NSRange(location: 0, length: 5)
            event(undoManager) { editor.perform(.toggleInline(.strong)) }
            undoManager.undo()
            XCTAssertTrue(undoManager.canRedo)

            editor.document = MarkdownDocument(markdown: "other")

            XCTAssertFalse(undoManager.canRedo)
        }

        func testAssigningTheShownDocumentKeepsTheUndoHistory() throws {
            let (editor, undoManager) = try makeEditor("hello")
            editor.selectedRange = NSRange(location: 0, length: 5)
            event(undoManager) { editor.perform(.toggleInline(.strong)) }

            editor.document = MarkdownDocument(markdown: editor.document.markdown)

            undoManager.undo()
            XCTAssertEqual(editor.document.markdown, "hello\n")
        }

        func testOpeningADocumentKeepsTheUndoStepsOfTheHost() throws {
            let (editor, undoManager) = try makeEditor("hello")
            let host = HostState()
            event(undoManager) { host.registerUndo(with: undoManager) }
            editor.selectedRange = NSRange(location: 0, length: 5)
            event(undoManager) { editor.perform(.toggleInline(.strong)) }

            editor.document = MarkdownDocument(markdown: "other")
            undoManager.undo()

            XCTAssertEqual(host.undoCount, 1)
            XCTAssertEqual(editor.document.markdown, "other\n")
        }

        func testTypingAfterUndoingPastAThemeChangeUsesTheNewTheme() throws {
            let (editor, undoManager) = try makeEditor("hello")
            editor.selectedRange = NSRange(location: 5, length: 0)
            event(undoManager) { editor.perform(.convertBlock(.heading(.one))) }
            editor.editorTheme = MarkdownEditorTheme(
                bodyAttributes: [.font: PlatformFont.systemFont(ofSize: 40)], headingAttributes: [:], codeAttributes: [:],
                sourceAttributes: [:], linkAttributes: [:], objectPlaceholderAttributes: [:]
            )

            undoManager.undo()
            event(undoManager) { editor.type("Z") }

            XCTAssertEqual(editor.projectedText, "helloZ\n")
            let font = editor.markdownTextStorage.attribute(.font, at: 5, effectiveRange: nil) as? PlatformFont
            XCTAssertEqual(font?.pointSize, 40)
        }

        func testUndoingTextTypedAtTheCaretKeepsTheLinkSetThere() throws {
            for changesTheme in [false, true] {
                let (editor, undoManager) = try makeEditor("x")
                editor.selectedRange = NSRange(location: 1, length: 0)
                editor.perform(.setLink(destination: "/u", title: nil))
                event(undoManager) { "abc".forEach { editor.type(String($0)) } }
                if changesTheme {
                    editor.editorTheme = .docC
                }

                undoManager.undo()
                XCTAssertEqual(editor.document.markdown, "x\n")
                event(undoManager) { "def".forEach { editor.type(String($0)) } }
                XCTAssertEqual(editor.document.markdown, "x[def](/u)\n", "\(changesTheme)")

                // Moving the caret away still ends the link.
                undoManager.undo()
                editor.selectedRange = NSRange(location: 0, length: 0)
                editor.selectedRange = NSRange(location: 1, length: 0)
                event(undoManager) { editor.type("g") }
                XCTAssertEqual(editor.document.markdown, "xg\n", "\(changesTheme)")
            }
        }

        func testACommandKeepsEarlierUndoSteps() throws {
            let commands: [MarkdownEditorCommand] = [.toggleInline(.strong), .convertBlock(.heading(.one)), .convertList(.unordered)]
            for command in commands {
                let (editor, undoManager) = try makeEditor("hello\n\nworld")
                undoManager.groupsByEvent = true
                let original = editor.document
                editor.selectedRange = NSRange(location: 5, length: 0)
                editor.type("x")
                RunLoop.current.run(until: Date())
                let typed = editor.document
                editor.selectedRange = NSRange(location: 0, length: 5)
                editor.perform(command)
                RunLoop.current.run(until: Date())
                let edited = editor.document
                XCTAssertNotEqual(edited, typed)

                for step in [typed, original] {
                    undoManager.undo()
                    assertShows(step, editor)
                }
                XCTAssertFalse(undoManager.canUndo)
                for step in [typed, edited] {
                    undoManager.redo()
                    assertShows(step, editor)
                }
            }
        }

        func testUndoAndRedoOfATextChangeGroupedWithReturnKeepTextAndDocumentTogether() throws {
            let (editor, undoManager) = try makeEditor("see dont\n\nnext paragraph")
            let original = editor.document
            editor.selectedRange = NSRange(location: 8, length: 0)
            // Return accepts an autocorrection.
            event(undoManager) {
                editor.replaceText(in: NSRange(location: 4, length: 4), with: "don't")
                editor.pressReturn()
            }
            let edited = editor.document
            XCTAssertEqual(edited.blocks, [.paragraph([.text("see don't")]), .paragraph([]), .paragraph([.text("next paragraph")])])

            for _ in 0 ..< 2 {
                undoManager.undo()
                assertShows(original, editor)
                undoManager.redo()
                assertShows(edited, editor)
            }

            undoManager.undo()
            editor.selectedRange = NSRange(location: 13, length: 0)
            event(undoManager) { editor.type("Q") }
            XCTAssertEqual(editor.document.markdown, "see dont\n\nnextQ paragraph\n")
        }

        func testUndoAndRedoOfReturnGroupedWithTypingKeepTextAndDocumentTogether() throws {
            let (editor, undoManager) = try makeEditor("first\n\nsecond")
            let original = editor.document
            editor.selectedRange = NSRange(location: 5, length: 0)
            event(undoManager) {
                editor.pressReturn()
                editor.type("x")
            }
            let edited = editor.document
            XCTAssertEqual(edited.markdown, "first\n\nx\n\nsecond\n")

            for _ in 0 ..< 2 {
                undoManager.undo()
                assertShows(original, editor)
                undoManager.redo()
                assertShows(edited, editor)
            }
        }

        func testUndoingATypingShortcutAndItsMarkerLeavesNoText() throws {
            for (typed, literal) in [("- ", "- "), ("# ", "# "), ("> ", "> "), ("1. ", "1. ")] {
                let (editor, undoManager) = try makeEditor("")
                undoManager.groupsByEvent = true
                editor.convertsMarkdownShortcuts = true
                pressKeys(typed.map { character in { editor.type(String(character)) } })
                let converted = editor.document
                XCTAssertNotEqual(converted.blocks, [.paragraph([.text(literal)])], typed)

                undoManager.undo()
                assertShows(MarkdownDocument(blocks: [.paragraph([.text(literal)])]), editor)
                while undoManager.canUndo {
                    undoManager.undo()
                }
                assertShows(MarkdownDocument(blocks: [.paragraph([])]), editor)
                while undoManager.canRedo {
                    undoManager.redo()
                }
                assertShows(converted, editor)
            }
        }

        func testUndoRightAfterATypingShortcutKeepsTheMarkerTypedInTheSameEvent() throws {
            let (editor, undoManager) = try makeEditor("")
            undoManager.groupsByEvent = true
            editor.convertsMarkdownShortcuts = true
            for character in "- " {
                editor.type(String(character))
            }
            RunLoop.current.run(until: Date())
            XCTAssertEqual(undoManager.groupingLevel, 0)

            undoManager.undo()
            assertShows(MarkdownDocument(blocks: [.paragraph([.text("- ")])]), editor)
            undoManager.undo()
            assertShows(MarkdownDocument(blocks: [.paragraph([])]), editor)
            XCTAssertFalse(undoManager.canUndo)
        }

        func testATypingShortcutStaysInTheUndoGroupOfTheHost() throws {
            let (editor, undoManager) = try makeEditor("")
            editor.convertsMarkdownShortcuts = true
            let original = editor.document
            event(undoManager) {
                editor.type("-")
                editor.type(" ")
            }
            XCTAssertNotEqual(editor.document, original)

            undoManager.undo()
            assertShows(original, editor)
            XCTAssertFalse(undoManager.canUndo)
        }

        func testUndoingATypingShortcutAfterAnExistingMarkerRemovesTheTypedSpace() throws {
            let (editor, undoManager) = try makeEditor("text")
            editor.document = MarkdownDocument(blocks: [.paragraph([.text("-abc")])])
            let original = editor.document
            editor.convertsMarkdownShortcuts = true
            undoManager.groupsByEvent = true
            editor.selectedRange = NSRange(location: 1, length: 0)
            pressKeys([{ editor.type(" ") }])
            XCTAssertNotEqual(editor.document, original)

            undoManager.undo()
            assertShows(MarkdownDocument(blocks: [.paragraph([.text("- abc")])]), editor)
            undoManager.undo()
            assertShows(original, editor)
            XCTAssertFalse(undoManager.canUndo)
        }

        func testOneUndoRevertsARunOfTyping() throws {
            let (editor, undoManager) = try makeEditor("start\n\nnext")
            let original = editor.document
            undoManager.groupsByEvent = true
            editor.selectedRange = NSRange(location: 5, length: 0)
            pressKeys("abc de".map { character in { editor.type(String(character)) } })
            let typed = editor.document
            pressKeys(Array(repeating: { editor.pressBackspace() }, count: 3))
            let deleted = editor.document
            XCTAssertEqual(deleted.markdown, "startabc\n\nnext\n")
            // Moving the caret ends the run.
            pressKeys([{ editor.type("X") }, { editor.selectedRange = NSRange(location: 0, length: 0) }])
            let before = editor.document
            pressKeys([{ editor.type("Y") }])
            let last = editor.document

            for step in [before, deleted, typed, original] {
                undoManager.undo()
                assertShows(step, editor)
            }
            XCTAssertFalse(undoManager.canUndo)
            for step in [typed, deleted, before, last] {
                undoManager.redo()
                assertShows(step, editor)
            }
            XCTAssertFalse(undoManager.canRedo)
        }

        func testUndoRevertsTypingAndStepsOfTheHostInOrder() throws {
            let (editor, undoManager) = try makeEditor("")
            undoManager.groupsByEvent = true
            let host = HostState()
            pressKeys([{ editor.type("a") }, { host.registerUndo(with: undoManager) }, { editor.type("b") }])
            XCTAssertEqual(editor.document.markdown, "ab\n")

            undoManager.undo()
            XCTAssertEqual(editor.document.markdown, "a\n")
            XCTAssertEqual(host.undoCount, 0)
            undoManager.undo()
            XCTAssertEqual(editor.document.markdown, "a\n")
            XCTAssertEqual(host.undoCount, 1)
            undoManager.undo()
            assertShows(MarkdownDocument(blocks: [.paragraph([])]), editor)
            XCTAssertFalse(undoManager.canUndo)
        }

        func testTypingInAGroupTheHostOpensIsUndoneWithTheGroup() throws {
            let (editor, undoManager) = try makeEditor("")
            undoManager.groupsByEvent = true
            let host = HostState()
            pressKeys([{ editor.type("a") }, {
                undoManager.beginUndoGrouping()
                editor.type("DATE")
                host.registerUndo(with: undoManager)
                undoManager.endUndoGrouping()
            }])
            XCTAssertEqual(editor.document.markdown, "aDATE\n")

            undoManager.undo()
            XCTAssertEqual(editor.document.markdown, "a\n")
            XCTAssertEqual(host.undoCount, 1)
        }

        func testTypingAfterUndoingAStepOfTheHostRemovesItsRedoStep() throws {
            let (editor, undoManager) = try makeEditor("")
            undoManager.groupsByEvent = true
            let host = HostState()
            pressKeys([{ editor.type("a") }, { host.registerUndo(with: undoManager) }, { undoManager.undo() }])
            XCTAssertTrue(undoManager.canRedo)

            pressKeys([{ editor.type("b") }])

            XCTAssertFalse(undoManager.canRedo)
            undoManager.undo()
            XCTAssertEqual(editor.document.markdown, "a\n")
        }

        func testTypingAfterTheEditorLostFocusIsItsOwnUndoStep() throws {
            let (editor, undoManager) = try makeEditor("")
            undoManager.groupsByEvent = true
            pressKeys([{ editor.type("a") }, { editor.loseAndRegainFocus() }, { editor.type("b") }])
            XCTAssertEqual(editor.document.markdown, "ab\n")

            undoManager.undo()
            XCTAssertEqual(editor.document.markdown, "a\n")
        }

        func testUndoIsNamedAfterTyping() throws {
            let (editor, undoManager) = try makeEditor("hello")
            undoManager.groupsByEvent = true
            editor.selectedRange = NSRange(location: 5, length: 0)
            pressKeys([{ editor.type("a") }])
            XCTAssertEqual(undoManager.undoActionName, "Typing")
            undoManager.undo()
            XCTAssertEqual(undoManager.redoActionName, "Typing")

            pressKeys([{ editor.pressBackspace() }])
            XCTAssertEqual(undoManager.undoActionName, "Typing")
            pressKeys([{ editor.replaceText(in: NSRange(location: 0, length: 4), with: "help") }])
            XCTAssertEqual(undoManager.undoActionName, "Typing")
            editor.selectedRange = NSRange(location: 0, length: 4)
            pressKeys([{ editor.perform(.toggleInline(.strong)) }])
            XCTAssertEqual(undoManager.undoActionName, "")
        }

        #if os(macOS)
            func testUndoRevertsTypingInTwoEditorsOfAWindowInOrder() throws {
                let (first, undoManager) = try makeEditor("")
                undoManager.groupsByEvent = true
                let window = try XCTUnwrap(first.window)
                let second = MarkdownTextView.editing("", in: self)
                let container = NSView(frame: first.frame)
                window.contentView = container
                container.addSubview(first)
                container.addSubview(second)
                pressKeys([{ first.type("1") }, { second.type("2") }, { first.type("3") }])

                undoManager.undo()
                XCTAssertEqual([first.document.markdown, second.document.markdown], ["1\n", "2\n"])
                undoManager.undo()
                XCTAssertEqual([first.document.markdown, second.document.markdown], ["1\n", "\n"])
                undoManager.undo()
                XCTAssertEqual([first.document.markdown, second.document.markdown], ["\n", "\n"])
            }

            func testTypingAfterMovingToAnotherWindowIsUndoneThere() throws {
                let (editor, undoManager) = try makeEditor("")
                undoManager.groupsByEvent = true
                pressKeys([{ editor.type("1") }])
                let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = editor
                defer { window.contentView = nil }
                pressKeys([{ editor.type("2") }])
                XCTAssertEqual(editor.document.markdown, "12\n")

                let newUndoManager = try XCTUnwrap(window.undoManager)
                XCTAssertFalse(newUndoManager === undoManager)
                XCTAssertTrue(newUndoManager.canUndo)
                newUndoManager.undo()
                XCTAssertEqual(editor.document.markdown, "1\n")
            }

            func testBreakingUndoCoalescingStartsANewUndoStep() throws {
                let (editor, undoManager) = try makeEditor("hello")
                undoManager.groupsByEvent = true
                editor.selectedRange = NSRange(location: 5, length: 0)
                pressKeys([{ editor.type("a") }, { editor.breakUndoCoalescing() }, { editor.type("b") }])

                undoManager.undo()
                XCTAssertEqual(editor.document.markdown, "helloa\n")
            }

            func testTypingAfterSavingADocumentMarksItEdited() {
                let document = NSDocument()
                let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                document.addWindowController(NSWindowController(window: window))
                let editor = MarkdownTextView.editing("", in: self)
                window.contentView = editor
                defer { window.contentView = nil }
                XCTAssertTrue(editor.undoManager === document.undoManager)
                pressKeys([{ editor.type("a") }])
                XCTAssertTrue(document.isDocumentEdited)

                document.updateChangeCount(.changeCleared)
                editor.breakUndoCoalescing()
                XCTAssertFalse(document.isDocumentEdited)
                pressKeys([{ editor.type("b") }])

                XCTAssertTrue(document.isDocumentEdited)
            }
        #endif

        func testOneUndoRevertsACommittedComposition() throws {
            let (editor, undoManager) = try makeEditor("start")
            let original = editor.document
            editor.selectedRange = NSRange(location: 5, length: 0)
            event(undoManager) { editor.compose(["n"]) }
            event(undoManager) { editor.compose(["ni"]) }
            event(undoManager) { editor.commitComposition("你") }
            let composed = editor.document
            XCTAssertEqual(composed.markdown, "start你\n")

            undoManager.undo()
            assertShows(original, editor)
            undoManager.redo()
            assertShows(composed, editor)
        }

        func testTypingInADocumentTheHostOpenedCanBeUndone() throws {
            let (editor, undoManager) = try makeEditor("hello")
            editor.selectedRange = NSRange(location: 5, length: 0)
            event(undoManager) { editor.type("X") }
            editor.document = MarkdownDocument(markdown: "world!")
            let opened = editor.document

            event(undoManager) { editor.type("Y") }
            XCTAssertNotEqual(editor.document, opened)
            undoManager.undo()

            assertShows(opened, editor)
            XCTAssertFalse(undoManager.canUndo)
        }

        func testTypingCanBeUndoneWhenTheHostRewritesTheDocumentAfterEachEdit() throws {
            let (editor, undoManager) = try makeEditor("A")
            undoManager.groupsByEvent = true
            let host = UppercasingHost()
            editor.markdownDelegate = host
            editor.selectedRange = NSRange(location: 1, length: 0)
            for character in "bc" {
                editor.type(String(character))
                RunLoop.current.run(until: Date())
            }
            assertShows(MarkdownDocument(markdown: "ABC"), editor)

            undoManager.undo()
            assertShows(MarkdownDocument(markdown: "AB"), editor)
        }

        func testTypingAfterTheOwnerRemovesTheParagraphBelowATableDoesNotCrash() throws {
            let (editor, undoManager) = try makeEditor("| A |\n| - |\n| c |\n\nquote\n\n---\n\n```\ncode\n```\n\nlast")
            #if os(macOS)
                editor.enabledTextCheckingTypes = 0
            #endif
            editor.convertsMarkdownShortcuts = true
            func type(_ text: String, replacing range: NSRange) {
                editor.selectedRange = range
                event(undoManager) { editor.type(text) }
                editor.layOutViewport()
            }
            func range(of text: String) -> NSRange {
                (editor.projectedText as NSString).range(of: text)
            }

            // Replaces the last paragraph, including its line break.
            type("#", replacing: range(of: "last\n"))
            type("x", replacing: NSRange(location: range(of: "quote").location + 1, length: 0))
            // Typing right after the table makes a new paragraph below it.
            type("b", replacing: NSRange(location: range(of: "\u{FFFC}").location + 1, length: 0))
            event(undoManager) { editor.type("c") }
            editor.layOutViewport()
            editor.document = MarkdownDocument(blocks: editor.document.blocks.filter { $0 != .paragraph([.text("bc")]) })
            editor.layOutViewport()
            type(" ", replacing: NSRange(location: range(of: "#").location + 1, length: 0))

            XCTAssertEqual(editor.document.blocks.last, .heading(level: .one, content: []))
        }

        func testTypingBelowDeletedCodeThatWasNeverLaidOutDoesNotCrash() throws {
            let lines = (100 ..< 500).map { "line \($0)" }
            let (editor, undoManager) = try makeEditor("```\n" + lines.joined(separator: "\n") + "\n```\n\nlast")
            func range(of text: String) -> NSRange {
                (editor.projectedText as NSString).range(of: text)
            }
            // The top and the end of the text get a layout, as after jumping to the end.
            editor.layOutViewport()
            let layout = try XCTUnwrap(editor.textLayoutManager)
            let content = try XCTUnwrap(layout.textContentManager)
            let lastLine = try XCTUnwrap(content.location(content.documentRange.location, offsetBy: range(of: "line 499").location))
            try layout.ensureLayout(for: XCTUnwrap(NSTextRange(location: lastLine, end: content.documentRange.endLocation)))

            // The text view deletes these lines and types the letter itself.
            editor.selectedRange = NSUnionRange(range(of: "line 400\n"), range(of: "line 409\n"))
            event(undoManager) { editor.pressBackspace() }
            editor.selectedRange = range(of: "last")
            event(undoManager) { editor.type("z") }

            let kept = lines[..<300] + lines[310...]
            XCTAssertEqual(editor.document.blocks, [
                .codeBlock(info: nil, content: kept.joined(separator: "\n") + "\n"),
                .paragraph([.text("z")])
            ])
        }

        func testRandomEditsBetweenLayoutsDoNotCrash() throws {
            let (editor, undoManager) = try makeEditor("")
            #if os(macOS)
                editor.enabledTextCheckingTypes = 0
            #endif
            editor.convertsMarkdownShortcuts = true
            let document = MarkdownDocument(
                markdown: "# Title\n\ntext\n\n- one\n- two\n\n|A|\n|-|\n|c|\n\n> quote\n\n---\n\n```\ncode\nmore\nlines\n```\n\nlast"
            )
            let commands: [MarkdownEditorCommand] = [
                .convertList(.unordered), .indent, .outdent, .convertBlock(.blockquote), .insertThematicBreak, .insertTable(columns: 1, bodyRows: 1)
            ]
            // On macOS and iOS 27.3, seed 490 crashes when TextKit is not told about each replacement.
            for seed in 460 ... 520 as ClosedRange<UInt64> {
                var random = SeededGenerator(state: seed)
                editor.document = MarkdownDocument()
                editor.document = document
                editor.layOutViewport()
                for step in 0 ..< 12 {
                    let length = editor.projectedText.utf16.count
                    // Edits close to the last one more often remove text that has no layout yet.
                    let isClose = Int.random(in: 0 ..< 3, using: &random) > 0
                    let location = isClose
                        ? min(length, max(0, editor.selectedRange.location - Int.random(in: 0 ... 12, using: &random)))
                        : Int.random(in: 0 ... length, using: &random)
                    let selected = Bool.random(using: &random) ? Int.random(in: 0 ... min(24, length - location), using: &random) : 0
                    editor.selectedRange = NSRange(location: location, length: selected)
                    switch Int.random(in: 0 ..< 18, using: &random) {
                        case 0 ..< 3: event(undoManager) { editor.type(["a", " ", "-", "#"].randomElement(using: &random) ?? "a") }
                        case 3: event(undoManager) { editor.pressBackspace() }
                        case 4: event(undoManager) { editor.pressReturn() }
                        case 5: event(undoManager) { editor.perform(commands.randomElement(using: &random) ?? .indent) }
                        case 6:
                            editor.compose(["n", "ni"])
                            event(undoManager) { Bool.random(using: &random) ? editor.commitComposition("é") : editor.cancelComposition() }
                        case 7: undoManager.undo()
                        case 8: undoManager.redo()
                        case 9 ..< 13:
                            // Shortening the last paragraph reads what TextKit kept about the end of the text.
                            let line = (editor.projectedText as NSString).lineRange(for: NSRange(location: max(0, length - 1), length: 0))
                            editor.selectedRange = NSRange(location: line.location, length: max(0, line.length - 1))
                            event(undoManager) { editor.type(["z", "longer text"].randomElement(using: &random) ?? "z") }
                        default:
                            var blocks = editor.document.blocks
                            if !blocks.isEmpty {
                                blocks.remove(at: Int.random(in: 0 ..< blocks.count, using: &random))
                            }
                            if Bool.random(using: &random) {
                                blocks.insert(.paragraph([.text("new")]), at: Int.random(in: 0 ... blocks.count, using: &random))
                            }
                            editor.document = MarkdownDocument(blocks: blocks)
                    }
                    if Int.random(in: 0 ..< 3, using: &random) == 0 {
                        editor.layOutViewport()
                    }
                    editor.assertProjectsDocument("seed \(seed), step \(step)")
                }
            }
        }

        func testRandomEditsUndoAndRedoKeepTextAndDocumentTogether() throws {
            for seed in 1 ... 12 as ClosedRange<UInt64> {
                try editRandomly(seed: seed, steps: 60)
            }
        }

        /// Edits, composes, undoes and redoes at random, as a host that sometimes replaces the document
        /// or theme. After every step the text, the document, the grids and the host's copy agree.
        private func editRandomly(seed: UInt64, steps: Int) throws {
            var random = SeededGenerator(state: seed)
            let (editor, undoManager) = try makeEditor(
                "# Title\n\nSome **bold** text\n\n- one\n- two\n\n|A|B|\n|-|-|\n|c|d|\n\n> quote\n\n---\n\n```\ncode\n```\n\nlast [words](u)"
            )
            #if os(macOS)
                // Corrections arrive in a later event, outside the test's undo groups.
                editor.enabledTextCheckingTypes = 0
            #endif
            editor.convertsMarkdownShortcuts = true
            var original = editor.document
            let host = RecordingHost()
            editor.markdownDelegate = host

            var hostDocument = original
            var themes = [MarkdownEditorTheme.basic, .gitHub]
            var changedTheme = false

            func assertAgreement(_ message: String) {
                // Composed text that wasn't committed never reaches the host.
                XCTAssertFalse(host.published.contains { $0.markdown.contains("ni") }, message)
                hostDocument = host.published.last ?? hostDocument
                XCTAssertEqual(hostDocument, editor.document, message)
                editor.assertProjectsDocument(message)
                editor.assertCellsShowDocument(message)
                host.published = []
            }
            // Composes with `compose` and ends the composition in one of the ways a user or host can.
            func endComposition(_ message: String, compose: (String) -> Void, commit: (String) -> Void) {
                let before = editor.document
                if Int.random(in: 0 ..< 8, using: &random) == 0 {
                    // Empty marked text starts no composition.
                    event(undoManager) { compose("") }
                    return
                }
                compose("n")
                compose("ni")
                XCTAssertEqual(host.published, [], message)
                if Int.random(in: 0 ..< 3, using: &random) == 0 {
                    themes.swapAt(0, 1)
                    editor.editorTheme = themes[0]
                    changedTheme = true
                    XCTAssertEqual(host.published, [], message)
                }
                switch Int.random(in: 0 ..< 10, using: &random) {
                    case 0,
                         1: event(undoManager) { compose("") }
                    case 2:
                        undoManager.undo()
                        if ([editor] + editor.cells()).contains(where: \.isComposing) {
                            // The undone event changed nothing.
                            event(undoManager) { compose("") }
                        }
                    case 3:
                        editor.document = MarkdownDocument(blocks: [.paragraph([.text("new")])] + before.blocks)
                        XCTAssertEqual(host.published, [], message)
                        original = editor.document
                        hostDocument = original
                    case 4,
                         5:
                        compose("é")
                        let cells = editor.cells()
                        let index = Int.random(in: 0 ... cells.count, using: &random)
                        let destination = index < cells.count ? cells[index] : editor
                        guard !destination.isComposing else {
                            event(undoManager) { commit("é") }
                            return
                        }
                        event(undoManager) { destination === editor ? editor.focus() : destination.focusCell() }
                        RunLoop.current.run(until: Date())
                        let shown = editor.cells()
                        XCTAssertTrue(editor.focusedCell === (index < shown.count ? shown[index] : nil), message)
                    default: event(undoManager) { commit("你") }
                }
            }

            for step in 0 ..< steps {
                let message = "seed \(seed), step \(step)"
                changedTheme = false
                let length = editor.projectedText.utf16.count
                let location = Int.random(in: 0 ... length, using: &random)
                if Bool.random(using: &random) {
                    let selected = Int.random(in: 0 ... 3, using: &random) == 0 ? Int.random(in: 0 ... min(12, length - location), using: &random) : 0
                    editor.focus()
                    editor.selectedRange = NSRange(location: location, length: selected)
                }
                let cell = editor.cells().randomElement(using: &random)
                switch Int.random(in: 0 ..< 20, using: &random) {
                    case 0 ..< 4: event(undoManager) { editor.type(["a", "b", " ", "-", "#"].randomElement(using: &random) ?? "a") }
                    case 4: event(undoManager) { editor.pressBackspace() }
                    case 5: event(undoManager) { editor.pressReturn() }
                    case 6: event(undoManager) { editor.perform(.toggleInline(.strong)) }
                    case 7: event(undoManager) { editor.perform(.convertList(.unordered)) }
                    case 8:
                        event(undoManager) {
                            editor.type("x")
                            editor.pressReturn()
                            editor.type("y")
                        }
                    case 9 ..< 11: undoManager.undo()
                    case 11 ..< 15:
                        editor.focus()
                        endComposition(message, compose: { editor.compose([$0]) }, commit: { editor.commitComposition($0) })
                    case 15:
                        event(undoManager) {
                            cell?.focusCell()
                            cell?.typeInCell("t")
                        }
                    case 16 ..< 19:
                        if let cell {
                            cell.focusCell()
                            endComposition(message, compose: { cell.composeInCell($0) }, commit: { cell.typeInCell($0) })
                        }
                    default: undoManager.redo()
                }
                assertAgreement(message)
                if Bool.random(using: &random) {
                    RunLoop.current.run(until: Date())
                    assertAgreement(message)
                    if changedTheme {
                        let expected = MarkdownProjectionBuilder().build(document: editor.document, theme: editor.editingSession.theme)
                        XCTAssertEqual(
                            editor.markdownTextStorage.attribute(.font, at: 0, effectiveRange: nil) as? NSObject,
                            expected.attributedString.attribute(.font, at: 0, effectiveRange: nil) as? NSObject,
                            message
                        )
                    }
                }
            }
            while undoManager.canRedo {
                undoManager.redo()
            }
            let final = editor.document
            while undoManager.canUndo {
                undoManager.undo()
                assertAgreement("undo, seed \(seed)")
            }
            XCTAssertEqual(editor.document, original, "seed \(seed)")
            while undoManager.canRedo {
                undoManager.redo()
                assertAgreement("redo, seed \(seed)")
            }
            XCTAssertEqual(editor.document, final, "seed \(seed)")
        }

        private func assertShows(_ document: MarkdownDocument, _ editor: MarkdownTextView, line: UInt = #line) {
            XCTAssertEqual(editor.document, document, line: line)
            editor.assertProjectsDocument("", line: line)
        }

        /// Creates a focused editor in a window whose undo steps are grouped by `event(_:_:)`.
        private func makeEditor(_ markdown: String) throws -> (MarkdownTextView, UndoManager) {
            let editor = MarkdownTextView.editing(markdown, in: self)
            #if os(macOS)
                // An AppKit text view gets its undo manager from its window.
                let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = editor
                window.makeFirstResponder(editor)
                addTeardownBlock { @MainActor in window.contentView = nil }
            #endif
            let undoManager = try XCTUnwrap(editor.undoManager)
            undoManager.groupsByEvent = false
            return (editor, undoManager)
        }

        /// Performs each key press in its own run loop event, by which undo managers group steps.
        private func pressKeys(_ keys: [() -> Void]) {
            for key in keys {
                key()
                RunLoop.current.run(until: Date())
            }
        }

        /// Performs one user event, which is one undo group.
        private func event(_ undoManager: UndoManager, _ action: () -> Void) {
            undoManager.beginUndoGrouping()
            action()
            undoManager.endUndoGrouping()
        }
    }

    @MainActor private final class UppercasingHost: MarkdownTextViewDelegate {
        func markdownTextView(_ textView: MarkdownTextView, didChange document: MarkdownDocument) {
            textView.document = MarkdownDocument(markdown: document.markdown.uppercased())
        }
    }

    private extension MarkdownTextView {
        func focus() {
            #if os(macOS)
                window?.makeFirstResponder(self)
            #else
                becomeFirstResponder()
            #endif
        }

        func loseAndRegainFocus() {
            #if os(macOS)
                window?.makeFirstResponder(nil)
                window?.makeFirstResponder(self)
            #else
                resignFirstResponder()
                becomeFirstResponder()
            #endif
        }

        /// Lays out the visible text, as the display does between events.
        func layOutViewport() {
            textLayoutManager?.textViewportLayoutController.layoutViewport()
            #if os(macOS)
                layoutSubtreeIfNeeded()
            #else
                layoutIfNeeded()
            #endif
        }

        /// Replaces text the way each platform's autocorrection does.
        func replaceText(in range: NSRange, with text: String) {
            #if os(macOS)
                insertText(text, replacementRange: range)
            #else
                selectedRange = range
                insertText(text)
            #endif
        }
    }

    /// A repeatable sequence of random numbers (SplitMix64).
    private struct SeededGenerator: RandomNumberGenerator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }

    @MainActor private final class HostState {
        var undoCount = 0

        func registerUndo(with undoManager: UndoManager) {
            undoManager.registerUndo(withTarget: self) { host in
                MainActor.assumeIsolated {
                    host.undoCount += 1
                    host.registerUndo(with: undoManager)
                }
            }
        }
    }
#endif
