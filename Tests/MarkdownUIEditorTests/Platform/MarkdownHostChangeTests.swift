#if os(macOS) || os(iOS)
    @testable import MarkdownUIEditor
    import SwiftUI
    import XCTest

    #if os(macOS)
        import AppKit

        private typealias CellView = NSTextView
        private typealias NativeView = NSView
    #else
        import UIKit

        private typealias CellView = UITextView
        private typealias NativeView = UIView
    #endif

    /// Documents the host app changes: while an edit is reported, by not storing it, or later.
    @MainActor final class MarkdownHostChangeTests: XCTestCase {
        private let table = "| A | B |\n| - | - |\n| a | b |"

        // MARK: Bindings

        func testEditorShowsWhatTheHostStoredAndFollowsLaterHostChanges() async throws {
            let filters: [(String, (String) -> String?)] = [("reject", { _ in nil }), ("uppercase", { $0.uppercased() })]
            for (name, filter) in filters {
                let store = SourceStore("hell")
                let editor = try show(store)
                editor.selectedRange = NSRange(location: 4, length: 0)
                editor.type("o") // stored, so the binding is known to store right away
                store.filter = filter
                for character in " big" {
                    editor.type(String(character))
                    XCTAssertEqual(
                        MarkdownDocument(markdown: editor.document.markdown), // which can't hold a space at the end
                        MarkdownDocument(markdown: store.text),
                        "\(name): stored \(store.text), shown \(editor.projectedText)"
                    )
                }
                XCTAssertEqual(editor.selectedRange.location, editor.projectedText.utf16.count - 1, name)
                store.text = name == "reject" ? "hello b" : "hello bi" // equal to an earlier draft
                try await waitUntil { editor.projectedText == store.text + "\n" }
            }
        }

        func testMovedTextReachesTheHostOnceAndIsKeptOrTakenBackAsAWhole() throws {
            // Moving "one " behind "two " fits, although the text is too long while it is in both places.
            let store = SourceStore("ne two three fours")
            store.filter = { $0.count > 21 ? nil : $0 }
            let editor = try show(store)
            editor.selectedRange = NSRange(location: 0, length: 0)
            editor.type("o") // stored, so the binding is known to store right away
            editor.editingSession.moveText(in: [NSRange(location: 0, length: 4)], to: 8)
            XCTAssertEqual(store.received, ["one two three fours\n", "two one three fours\n"])
            XCTAssertEqual(store.text, "two one three fours\n")
            XCTAssertEqual(editor.projectedText, "two one three fours\n")

            // A host that takes the move back.
            store.filter = { _ in nil }
            let selection = NSRange(location: 4, length: 4)
            editor.selectedRange = selection
            editor.editingSession.moveText(in: [selection], to: 0)
            XCTAssertEqual(store.received.suffix(1), ["one two three fours\n"])
            XCTAssertEqual(store.text, "two one three fours\n")
            XCTAssertEqual(editor.projectedText, "two one three fours\n")
            XCTAssertEqual(editor.selectedRange, selection)
        }

        func testABindingThatNeverStoredAnEditKeepsShowingTheText() async throws {
            let store = SourceStore("hello")
            store.filter = { _ in nil }
            let editor = try show(store)
            editor.selectedRange = NSRange(location: 5, length: 0)
            editor.type("a")
            try await updateView(of: store)
            editor.type("b")
            XCTAssertEqual(editor.projectedText, "helloab\n")
            store.filter = { $0 }
            editor.type("c")
            XCTAssertEqual(store.text, "helloabc\n")
            XCTAssertEqual(store.received, ["helloa\n", "helloab\n", "helloabc\n"])
        }

        func testAnEditOverALengthLimitIsTakenBackAtOnceAndEarlierEditsCanBeUndone() throws {
            let store = SourceStore("hello")
            store.filter = { $0.count > 11 ? nil : $0 }
            let editor = try show(store)
            editor.selectedRange = NSRange(location: 5, length: 0)
            for character in " keptxyz" {
                editor.type(String(character))
            }
            XCTAssertEqual(editor.projectedText, "hello kept\n")
            XCTAssertEqual(editor.selectedRange, NSRange(location: 10, length: 0))
            editor.perform(.convertBlock(.heading(.one)))
            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "hello kept"))
            editor.pressBackspace()
            editor.type("s")
            XCTAssertEqual(store.text, "hello keps\n")
            let undoManager = try XCTUnwrap(editor.undoManager)
            while undoManager.canUndo {
                undoManager.undo()
            }
            XCTAssertEqual(editor.projectedText, "hello\n")
            XCTAssertEqual(store.text, "hello\n")
        }

        func testARejectedEditInACellIsTakenBackAtOnce() throws {
            let store = SourceStore(table)
            let editor = try show(store)
            settle(editor)
            focus(cell(editor, 1, 1), at: 1)
            typeInFocusedCell("x", of: editor)
            store.filter = { $0.contains("y") || MarkdownDocument(markdown: $0).markdown.split(separator: "\n").count > 3 ? nil : $0 }
            typeInFocusedCell("y", of: editor)
            settle(editor)
            XCTAssertEqual(cellTexts(editor), ["A", "B", "ax", "b"])
            editor.perform(.insertTableRow)
            settle(editor)
            XCTAssertEqual(cellTexts(editor), ["A", "B", "ax", "b"])
            typeInFocusedCell("z", of: editor)
            settle(editor)
            XCTAssertEqual(cellTexts(editor), ["A", "B", "axz", "b"])
            XCTAssertEqual(MarkdownDocument(markdown: store.text), editor.document)
        }

        func testARejectedCompositionNextToATableIsTakenBack() throws {
            let store = SourceStore("hello\n\n---")
            let editor = try show(store)
            editor.selectedRange = NSRange(location: 5, length: 0)
            editor.type("a")
            store.filter = { _ in nil }
            let shown = editor.document
            editor.selectedRange = NSRange(location: 7, length: 0)
            editor.compose(["か"])
            editor.commitComposition("か")
            XCTAssertEqual(editor.document, shown)
            editor.assertProjectsDocument("after a rejected composition")
        }

        func testAHostCanAssignAnEarlierStoredEditAndStillRejectOthers() async throws {
            let store = SourceStore("hello")
            let editor = try show(store)
            editor.selectedRange = NSRange(location: 5, length: 0)
            editor.type("a")
            editor.type("b")
            store.text = "helloa\n" // like the host's own undo
            try await waitUntil { editor.projectedText == "helloa\n" }
            store.filter = { _ in nil }
            editor.type("c")
            XCTAssertEqual(editor.projectedText, "helloa\n")
        }

        func testABindingThatStoresATakenBackEditLaterKeepsWhatIsTypedFromThenOn() async throws {
            let store = SourceStore("hello")
            let editor = try show(store)
            editor.selectedRange = NSRange(location: 5, length: 0)
            editor.type("a")
            store.isHeld = true
            editor.type("b")
            store.storeLast()
            try await waitUntil { editor.projectedText == "helloab\n" }
            for character in "cde" {
                editor.type(String(character))
            }
            try await updateView(of: store)
            XCTAssertEqual(editor.projectedText, "helloabcde\n")
            store.storeLast()
            try await updateView(of: store)
            XCTAssertEqual(editor.projectedText, "helloabcde\n")
            XCTAssertEqual(store.text, "helloabcde\n")
        }

        func testEditsABindingRewritesAreShownRightAwayAndPublishedOnce() throws {
            let store = SourceStore("hello")
            store.filter = { $0.uppercased() }
            let editor = try show(store)
            editor.selectedRange = NSRange(location: 5, length: 0)
            editor.type("a")
            XCTAssertEqual(editor.projectedText, "HELLOA\n")
            XCTAssertEqual(editor.selectedRange, NSRange(location: 6, length: 0))
            editor.type("b")
            XCTAssertEqual(editor.projectedText, "HELLOAB\n")
            XCTAssertEqual(store.received, ["helloa\n", "HELLOAb\n"])
        }

        func testTypingIsKeptUntilAHostThatWaitsForAPauseStoresIt() async throws {
            // An update for another reason, such as a "changed" flag, and time don't mean the host rejected the text.
            for (updatesView, pause) in [(false, nil), (true, nil), (true, Duration.milliseconds(1100))] {
                let store = SourceStore("hello")
                store.isHeld = true
                let editor = try show(store)
                editor.selectedRange = NSRange(location: 5, length: 0)
                var expected = "hello"
                for character in "abcdef" {
                    editor.type(String(character))
                    expected.append(character)
                    if updatesView {
                        try await updateView(of: store)
                    }
                    if let pause, character == "c" {
                        try await Task.sleep(for: pause)
                    }
                    XCTAssertEqual(editor.projectedText, expected + "\n", "The host had not stored the edit yet")
                }
                store.storeLast()
                try await updateView(of: store)
                XCTAssertEqual(store.text, "helloabcdef\n")
                XCTAssertEqual(editor.projectedText, "helloabcdef\n")
                XCTAssertEqual(editor.selectedRange, NSRange(location: 11, length: 0))
                XCTAssertTrue(try XCTUnwrap(editor.undoManager).canUndo)

                editor.type("g")
                try await updateView(of: store)
                XCTAssertEqual(editor.projectedText, "helloabcdefg\n", "The host stored an earlier edit, but not this one yet")
            }
        }

        func testTypingIsKeptWhileAHostStoresEveryEditLate() async throws {
            let store = SourceStore("hello")
            store.isHeld = true
            let editor = try show(store)
            editor.selectedRange = NSRange(location: 5, length: 0)
            editor.type("a")
            editor.type("b")
            store.storeFirst()
            try await updateView(of: store)
            editor.type("c")
            XCTAssertEqual(editor.projectedText, "helloabc\n")
            store.storeFirst()
            editor.type("d")
            XCTAssertEqual(editor.projectedText, "helloabcd\n")
            store.storeFirst()
            store.storeFirst()
            try await updateView(of: store)
            XCTAssertEqual(editor.projectedText, "helloabcd\n")
            XCTAssertEqual(store.text, "helloabcd\n")
            XCTAssertEqual(store.received, ["helloa\n", "helloab\n", "helloabc\n", "helloabcd\n"])
        }

        func testTextDeletedBeforeTheHostStoresItStaysDeleted() async throws {
            for storesEachEdit in [true, false] {
                let name = storesEachEdit ? "stores each edit" : "waits for a pause"
                let store = SourceStore("hello\n")
                store.isHeld = true
                let editor = try show(store)
                editor.selectedRange = NSRange(location: 5, length: 0)
                editor.type("a")
                editor.pressBackspace()
                XCTAssertEqual(store.received, ["helloa\n", "hello\n"], name)
                if storesEachEdit {
                    editor.type("wor")
                    store.storeFirst()
                    try await updateView(of: store)
                    editor.type("ld")
                    XCTAssertEqual(editor.projectedText, "helloworld\n", name)
                    while store.hasHeldEdit {
                        store.storeFirst()
                        try await updateView(of: store)
                    }
                } else {
                    store.storeLast()
                    try await updateView(of: store)
                    XCTAssertEqual(editor.projectedText, "hello\n", name)
                    editor.type("world")
                    store.storeLast()
                    try await updateView(of: store)
                }
                XCTAssertEqual(editor.projectedText, "helloworld\n", name)
                XCTAssertEqual(store.text, "helloworld\n", name)
            }
        }

        func testTypingTheSameTextAgainIsKeptWhileAHostStoresEveryEditLate() async throws {
            let store = SourceStore("t")
            store.isHeld = true
            let editor = try show(store)
            editor.selectedRange = NSRange(location: 1, length: 0)
            editor.type("h")
            editor.type("a")
            editor.pressBackspace()
            editor.type("e")
            while store.hasHeldEdit {
                store.storeFirst()
                try await updateView(of: store)
                XCTAssertEqual(editor.projectedText, "the\n", "The host stored \(store.text)")
            }
            XCTAssertEqual(store.text, "the\n")
        }

        func testTypingIsKeptAfterAHostStoredASpaceMarkdownCannotHoldLate() async throws {
            let store = SourceStore("hello")
            store.isHeld = true
            let editor = try show(store)
            editor.selectedRange = NSRange(location: 5, length: 0)
            editor.type(" ")
            editor.pressBackspace()
            store.storeFirst()
            try await updateView(of: store)
            for character in ["a", " "] {
                editor.type(character)
                editor.pressBackspace()
            }
            editor.type("b")
            editor.type("c")
            store.storeFirst()
            try await updateView(of: store)
            editor.type("d")
            XCTAssertEqual(store.text, "helloa\n")
            XCTAssertEqual(editor.projectedText, "hellobcd\n")
        }

        func testAnEditMarkdownCannotHoldDoesNotShowThatTheHostStores() async throws {
            let starts: [(String, (MarkdownTextView) -> Void, String)] = [
                ("Return", { $0.pressReturn() }, "hello\na\n"),
                ("typing and deleting", { $0.type("x"); $0.pressBackspace() }, "helloa\n")
            ]
            for (name, start, expected) in starts {
                let store = SourceStore("hello")
                store.isHeld = true
                let editor = try show(store)
                editor.selectedRange = NSRange(location: 5, length: 0)
                start(editor)
                editor.type("a")
                try await updateView(of: store)
                XCTAssertEqual(editor.projectedText, expected, name)
                store.storeLast()
                try await updateView(of: store)
                XCTAssertEqual(editor.projectedText, expected, name)
                XCTAssertEqual(MarkdownDocument(markdown: store.text), editor.document, name)
            }
        }

        func testTypingInACellIsKeptUntilTheHostStoresIt() async throws {
            let store = SourceStore(table)
            store.isHeld = true
            let editor = try show(store)
            settle(editor)
            focus(cell(editor, 1, 1), at: 1)
            for character in "xyz" {
                typeInFocusedCell(String(character), of: editor)
                try await updateView(of: store)
            }
            XCTAssertEqual(cellTexts(editor), ["A", "B", "axyz", "b"])
            store.storeLast()
            try await updateView(of: store)
            XCTAssertEqual(cellTexts(editor), ["A", "B", "axyz", "b"])
            XCTAssertEqual(MarkdownDocument(markdown: store.text), editor.document)
        }

        func testACompositionIsKeptWhileTheHostHasNotStoredTheEditBeforeIt() async throws {
            let store = SourceStore("hello")
            store.isHeld = true
            let editor = try show(store)
            editor.selectedRange = NSRange(location: 5, length: 0)
            editor.type("a")
            editor.compose(["k", "か"])
            try await updateView(of: store)
            XCTAssertEqual(editor.composedRange, NSRange(location: 6, length: 1))
            store.storeLast()
            try await updateView(of: store)
            XCTAssertEqual(editor.composedRange, NSRange(location: 6, length: 1))
            editor.commitComposition("か")
            XCTAssertEqual(editor.projectedText, "helloaか\n")
            store.storeLast()
            try await updateView(of: store)
            XCTAssertEqual(editor.projectedText, "helloaか\n")
            XCTAssertEqual(store.text, "helloaか\n")
        }

        func testABindingThatStoresLaterKeepsTextTypedAfterReturn() async throws {
            let store = SourceStore("hello")
            store.isHeld = true
            let editor = try show(store)
            editor.selectedRange = NSRange(location: 5, length: 0)
            editor.type("a")
            store.storeLast()
            try await updateView(of: store)
            editor.pressReturn()
            editor.type("b")
            XCTAssertEqual(editor.projectedText, "helloa\nb\n")
            store.storeLast()
            try await updateView(of: store)
            XCTAssertEqual(editor.projectedText, "helloa\nb\n")
            XCTAssertEqual(store.received, ["helloa\n", "helloa\n\nb\n"])
        }

        func testARewritingBindingKeepsTheEmptyParagraphOfReturn() throws {
            let store = SourceStore("hello")
            store.filter = { $0.uppercased() }
            let editor = try show(store)
            editor.selectedRange = NSRange(location: 5, length: 0)
            editor.type("a")
            editor.pressReturn()
            XCTAssertEqual(editor.document.blocks, [.paragraph([.text("HELLOA")]), .paragraph([])])
            editor.type("b")
            XCTAssertEqual(editor.document.blocks, [.paragraph([.text("HELLOA")]), .paragraph([.text("B")])])
            XCTAssertEqual(store.received, ["helloa\n", "HELLOA\n\nb\n"])
        }

        func testTwoEditorsOfOneRewritingBindingShowTheSameDocument() async throws {
            let store = SourceStore("hello")
            store.filter = { $0.uppercased() }
            let editors = try showTwo(store)
            editors[0].selectedRange = NSRange(location: 5, length: 0)
            editors[0].type("a")
            try await waitUntil { editors[1].projectedText == "HELLOA\n" }
            editors[1].selectedRange = NSRange(location: 6, length: 0)
            editors[1].type("b")
            try await waitUntil { editors[0].projectedText == "HELLOAB\n" }
            XCTAssertEqual(editors.map(\.projectedText), ["HELLOAB\n", "HELLOAB\n"])
            XCTAssertEqual(store.received, ["helloa\n", "HELLOAb\n"])
        }

        // MARK: Typed text that Markdown source can't hold

        func testASpaceIsKeptWhenTheHostRewritesTheEditThatTypedIt() throws {
            let cases: [(name: String, start: String, stored: String, filter: (String) -> String?)] = [
                ("paragraph", "hello", "hello the cat\n", Self.fixTypo),
                ("paragraph before another", "hello\n\nworld", "hello the cat\n\nworld\n", Self.fixTypo),
                ("list item", "- hello", "  - hello the cat\n", Self.fixTypo),
                ("heading", "# hello", "# hello the cat\n", Self.fixTypo),
                ("quote", "> hello", "> hello the cat\n", Self.fixTypo),
                ("revision", "hello", "revision 7\n\nhello teh cat\n", Self.countRevisions()),
                ("last edited", "hello", "hello teh cat\n\nedited 7\n", Self.countEdits())
            ]
            for (name, start, stored, filter) in cases {
                let store = SourceStore(start)
                store.filter = filter
                let editor = try show(store)
                editor.selectedRange = NSRange(location: 5, length: 0)
                for character in " teh cat" {
                    editor.type(String(character))
                }
                XCTAssertEqual(store.text, stored, name)
                XCTAssertEqual(editor.document, MarkdownDocument(markdown: stored), name)
                editor.assertProjectsDocument(name)
            }
        }

        func testASpaceIsKeptInACellWhenTheHostRewritesTheEditThatTypedIt() throws {
            let store = SourceStore(table)
            store.filter = Self.countRevisions()
            let editor = try show(store)
            settle(editor)
            focus(cell(editor, 1, 1), at: 1)
            for character in " big cat" {
                typeInFocusedCell(String(character), of: editor)
                settle(editor)
            }
            XCTAssertEqual(cellTexts(editor), ["A", "B", "a big cat", "b"])
            XCTAssertEqual(MarkdownDocument(markdown: store.text), editor.document)
        }

        func testASpaceIsKeptWhenTheDelegateReplacesTheDocument() {
            let editor = MarkdownTextView.editing("hello", in: self)
            let countRevision = Self.countRevisions()
            let host = ReplacingHost { countRevision($0.markdown).map(MarkdownDocument.init(markdown:)) }
            editor.markdownDelegate = host
            editor.selectedRange = NSRange(location: 5, length: 0)
            for character in " big cat" {
                editor.type(String(character))
            }
            XCTAssertEqual(editor.projectedText, "revision 8\nhello big cat\n")
        }

        func testABoldSpaceStaysBoldWhenTheHostRewritesIt() throws {
            let store = SourceStore("hello **big**")
            store.filter = Self.countRevisions()
            let editor = try show(store)
            editor.selectedRange = NSRange(location: 9, length: 0)
            for character in " cat" {
                editor.type(String(character))
            }
            XCTAssertEqual(store.text, "revision 4\n\nhello **big cat**\n")
        }

        func testTheEmptyParagraphOfReturnIsKeptWhenTheHostRewritesTheEdit() throws {
            let cases: [(name: String, start: String, stored: String, filter: (String) -> String?)] = [
                ("revision", "hello", "revision 3\n\nhello\n\nab\n", Self.countRevisions()),
                ("last edited", "hello", "hello\n\nab\n\nedited 3\n", Self.countEdits()),
                ("before another", "hello\n\nworld", "revision 3\n\nhello\n\nab\n\nworld\n", Self.countRevisions()),
                ("quote", "> hello\n\nworld", "revision 3\n\n> hello\n> \n> ab\n\nworld\n", Self.countRevisions())
            ]
            for (name, start, stored, filter) in cases {
                let store = SourceStore(start)
                store.filter = filter
                let editor = try show(store)
                editor.selectedRange = NSRange(location: 5, length: 0)
                editor.pressReturn()
                editor.type("a")
                editor.type("b")
                XCTAssertEqual(store.text, stored, name)
                editor.assertProjectsDocument(name)
            }
        }

        func testAnEmptiedParagraphIsKeptWhenTheHostRewritesTheEdit() throws {
            for (start, caret, stored) in [
                ("a", 1, "revision 2\n\nb\n"),
                ("a\n\nworld", 1, "revision 2\n\nb\n\nworld\n"),
                ("- hello\n\na", 7, "revision 2\n\n  - hello\n\nb\n")
            ] {
                let store = SourceStore(start)
                store.filter = Self.countRevisions()
                let editor = try show(store)
                editor.selectedRange = NSRange(location: caret, length: 0)
                editor.pressBackspace()
                editor.type("b")
                XCTAssertEqual(store.text, stored, start)
            }
        }

        func testASpaceIsKeptWhenTheHostStoresARewriteLater() async throws {
            let store = SourceStore("hello")
            store.filter = Self.countRevisions()
            store.isHeld = true
            let editor = try show(store)
            editor.selectedRange = NSRange(location: 5, length: 0)
            editor.type(" ")
            store.storeLast()
            try await waitUntil { editor.projectedText.hasPrefix("revision") }
            editor.type("a")
            XCTAssertEqual(editor.projectedText, "revision 1\nhello a\n")
        }

        func testNothingTypedIsAddedToAnotherDocument() async throws {
            let edits: [(String, String, (MarkdownTextView) -> Void)] = [
                ("space", "hello", { $0.type(" ") }),
                ("Return", "hello", { $0.pressReturn() }),
                ("no edit", "", { _ in })
            ]
            for (name, start, edit) in edits {
                let store = SourceStore(start)
                let editor = try show(store)
                editor.selectedRange = NSRange(location: start.utf16.count, length: 0)
                edit(editor)
                store.text = "Another note"
                try await waitUntil { editor.projectedText.hasPrefix("Another") }
                XCTAssertEqual(editor.document, MarkdownDocument(markdown: "Another note"), name)
            }
        }

        func testSpacesThatMarkdownCanHoldAreRemovedWithTheHost() {
            let editor = MarkdownTextView.editing("hello world", in: self)
            let host = ReplacingHost { document in
                MarkdownDocument(markdown: document.markdown.replacingOccurrences(of: "  ", with: " "))
            }
            editor.markdownDelegate = host
            editor.selectedRange = NSRange(location: 6, length: 0)
            editor.type(" ")
            XCTAssertEqual(editor.projectedText, "hello world\n")
        }

        // MARK: The caret in rewritten documents

        func testTypingContinuesWhereItWasWhenTheHostRewritesText() throws {
            let store = SourceStore("hello\n\nworld")
            store.filter = { $0.replacingOccurrences(of: "(c)", with: "©") }
            let editor = try show(store)
            editor.selectedRange = NSRange(location: 5, length: 0)
            for character in "(c) xy" {
                editor.type(String(character))
            }
            XCTAssertEqual(store.text, "hello© xy\n\nworld\n")
            XCTAssertEqual(editor.projectedText, "hello© xy\nworld\n")
        }

        func testTypingContinuesWhereItWasWhenTheHostDropsAnEmptyParagraph() throws {
            let store = SourceStore("hello\n\nworld")
            store.filter = { $0.uppercased() }
            let editor = try show(store)
            editor.selectedRange = NSRange(location: 5, length: 0)
            editor.pressReturn()
            editor.pressReturn()
            for character in "bcd" {
                editor.type(String(character))
            }
            XCTAssertEqual(editor.projectedText, "HELLO\nBCD\nWORLD\n")
            XCTAssertEqual(store.text, "HELLO\n\nBCD\n\nWORLD\n")
        }

        func testTheSelectionKeepsItsPlaceInAReplacedDocument() {
            // | marks an end of the selection.
            let cases = [
                ("one|", "NOTE\n\none|"),
                ("one\n\ntw|o", "zero\n\none\n\ntw|o"),
                ("one\n\n(c)|\n\nthree", "one\n\n©|\n\nthree"),
                ("one\n\n©|\n\nthree", "one\n\n(c)|\n\nthree"),
                ("(c) or (c)| or", "© or ©| or"),
                ("teh cat saw teh| dog", "the cat saw the| dog"),
                ("so (|", "so (|)"),
                ("so  |much", "so |much"),
                ("one\n\ntwo|\n\nthree", "one|\n\nthree"),
                ("one\n\n|two| three\n\nfour", "NOTE\n\nONE\n\n|TWO| THREE\n\nFOUR"),
                ("a |b c\n\nd| e", "a |b (c)\n\nd| e"),
                ("|one", "|other\n\ntext"),
                ("e\u{301}t|o", "ét|o and more")
            ]
            for (before, after) in cases {
                let editor = MarkdownTextView.editing(before.replacingOccurrences(of: "|", with: ""), in: self)
                editor.selectedRange = Self.markedRange(in: before)
                editor.document = MarkdownDocument(markdown: after.replacingOccurrences(of: "|", with: ""))
                XCTAssertEqual(editor.selectedRange, Self.markedRange(in: after), "\(before) became \(after)")
            }
        }

        func testTypingContinuesWhereItWasInACellTheHostRewrites() {
            let editor = makeEditor(table)
            let host = ReplacingHost { document in
                let markdown = document.markdown.replacingOccurrences(of: "(c)", with: "©")
                return markdown == document.markdown ? nil : MarkdownDocument(markdown: markdown)
            }
            editor.markdownDelegate = host
            focus(cell(editor, 1, 1), at: 0)
            for character in "(c) x" {
                typeInFocusedCell(String(character), of: editor)
                settle(editor)
            }
            XCTAssertEqual(cellTexts(editor), ["A", "B", "© xa", "b"])
        }

        func testTheFocusedCellKeepsItsPlaceAroundLineBreaksAndInUnevenRows() {
            func cells(_ texts: String...) -> MarkdownTableRow {
                MarkdownTableRow(cells: texts.map { MarkdownTableCell(content: MarkdownTableCellSourceCodec.inlines(from: $0)) })
            }
            func document(_ rows: [MarkdownTableRow]) -> MarkdownDocument {
                MarkdownDocument(blocks: [.table(MarkdownTable(alignments: [.none, .none], header: cells("A", "B"), rows: rows))])
            }
            let changes: [(String, [MarkdownTableRow], caret: (column: Int, offset: Int), [MarkdownTableRow], String)] = [
                ("a line break before the caret", [cells("a<br />b", "c")], (0, 2), [cells("n", "n"), cells("A one<br />b", "c")], "A one\nXb"),
                ("a row without the cell", [cells("a"), cells("b", "c")], (1, 0), [cells("n", "n"), cells("a"), cells("b", "d")], "X")
            ]
            for (name, before, caret, after, expected) in changes {
                let editor = makeEditor(document(before))
                focus(cell(editor, 1, caret.column + 1), at: caret.offset)
                settle(editor)
                editor.document = document(after)
                settle(editor)
                typeInFocusedCell("X", of: editor)
                settle(editor)
                XCTAssertEqual(focusedCell(of: editor).map(text), expected, name)
                guard case let .table(table) = editor.document.blocks[0] else {
                    return XCTFail(name)
                }
                let content = table.content(at: MarkdownTableCellPosition(row: 2, column: caret.column)) ?? []
                XCTAssertEqual(MarkdownEditingEngine.plainText(content.map(MarkdownTableCellSourceCodec.editableInline)), expected, name)
            }
        }

        // MARK: Documents replaced while an edit is reported

        func testTextTypedIntoADocumentReplacedFromTheDelegateIsKept() {
            let editor = MarkdownTextView.editing("hello\n\nworld", in: self)
            let host = ReplacingHost { MarkdownDocument(markdown: $0.markdown.uppercased()) }
            editor.markdownDelegate = host
            editor.selectedRange = NSRange(location: 5, length: 0)
            for character in "abc" {
                editor.type(String(character))
            }
            XCTAssertEqual(editor.projectedText, "HELLOABC\nWORLD\n")
            XCTAssertEqual(editor.selectedRange, NSRange(location: 8, length: 0))
            XCTAssertEqual(host.received.map(\.markdown), ["helloa\n\nworld\n", "HELLOAb\n\nWORLD\n", "HELLOABc\n\nWORLD\n"])
            editor.assertProjectsDocument("after replacing each edit")
        }

        func testAnEditTheHostRewritesInTheDelegateIsOneUndoStep() throws {
            let edits: [(String, (MarkdownTextView) -> Void)] = [
                ("typing", { $0.type("x") }),
                ("a command", { $0.perform(.convertBlock(.heading(.one))) }),
                ("Return", { $0.pressReturn() })
            ]
            for (name, edit) in edits {
                let editor = makeEditor("HELLO")
                let original = editor.document
                let host = ReplacingHost { MarkdownDocument(blocks: [.paragraph([.text("NOTE")])] + $0.blocks) }
                editor.markdownDelegate = host
                editor.selectedRange = NSRange(location: 5, length: 0)
                edit(editor)
                let rewritten = editor.document
                XCTAssertEqual(host.received.count, 1, name)
                XCTAssertEqual(rewritten.blocks.first, .paragraph([.text("NOTE")]), name)
                settle(editor)

                host.replacement = { _ in nil }
                let undoManager = try XCTUnwrap(editor.undoManager)
                undoManager.undo()
                XCTAssertEqual(editor.document, original, name)
                editor.assertProjectsDocument("Undo of \(name)")
                undoManager.redo()
                XCTAssertEqual(editor.document, rewritten, name)
                editor.assertProjectsDocument("Redo of \(name)")
                XCTAssertEqual(host.received.dropFirst(), [original, rewritten], name)
            }
        }

        func testAnEditTheHostTakesBackInTheDelegateLeavesNothingToUndo() throws {
            let edits: [(String, (MarkdownTextView) -> Void)] = [
                ("typing", { $0.type("x") }),
                ("a command", { $0.perform(.convertBlock(.heading(.one))) }),
                ("typing in a cell", { [self] editor in
                    focus(cell(editor, 1, 1), at: 1)
                    typeInFocusedCell("X", of: editor)
                })
            ]
            for (name, edit) in edits {
                let editor = makeEditor("hello\n\n" + table)
                let original = editor.document
                let host = ReplacingHost { _ in original }
                editor.markdownDelegate = host
                editor.selectedRange = NSRange(location: 5, length: 0)
                edit(editor)
                settle(editor)
                XCTAssertEqual(editor.document, original, name)
                XCTAssertEqual(cellTexts(editor), ["A", "B", "a", "b"], name)
                XCTAssertFalse(try XCTUnwrap(editor.undoManager).canUndo, name)
                XCTAssertEqual(host.received.count, 1, name)
            }
        }

        #if os(macOS)
            func testAnEditOfSeveralBlocksIsReportedOnce() {
                let editor = MarkdownTextView.editing("one\n\ntwo\n\nthree", in: self)
                let host = ReplacingHost { document in
                    MarkdownDocument(blocks: [.paragraph([.text("note")])] + document.blocks)
                }
                editor.markdownDelegate = host
                let ranges = [0, 4, 8].map { NSRange(location: $0, length: 1) }
                XCTAssertTrue(editor.shouldChangeText(inRanges: ranges.map(NSValue.init(range:)), replacementStrings: ["", "", ""]))
                for range in ranges.reversed() {
                    editor.textStorage?.replaceCharacters(in: range, with: "")
                }
                editor.didChangeText()
                XCTAssertEqual(host.received.map(\.markdown), ["ne\n\nwo\n\nhree\n"])
                XCTAssertEqual(editor.projectedText, "note\nne\nwo\nhree\n")
                editor.assertProjectsDocument("after replacing an edit of several blocks")
            }
        #endif

        func testAGridShowsADocumentReplacedFromTheDelegate() {
            let editor = makeEditor(table)
            let host = ReplacingHost { document in
                guard case var .table(table) = document.blocks[0], table.rows.count == 1 else {
                    return nil
                }
                table.rows.insert(MarkdownTableRow(cells: [.init(content: [.text("new1")]), .init(content: [.text("new2")])]), at: 0)
                return MarkdownDocument(blocks: [.table(table)])
            }
            editor.markdownDelegate = host
            focus(cell(editor, 1, 1), at: 1)
            typeInFocusedCell("X", of: editor)
            settle(editor)
            XCTAssertEqual(cellTexts(editor), ["A", "B", "new1", "new2", "aX", "b"])
            typeInFocusedCell("Y", of: editor)
            settle(editor)
            XCTAssertEqual(cellTexts(editor), ["A", "B", "new1", "new2", "aXY", "b"])
            XCTAssertEqual(host.received, ["| A | B |\n| - | - |\n| aX | b |", "| A | B |\n| - | - |\n| new1 | new2 |\n| aXY | b |"].map(MarkdownDocument.init(markdown:)))
        }

        func testACellShowsItsTextAsTheHostRewritesIt() {
            let editor = makeEditor(table)
            let host = ReplacingHost { MarkdownDocument(markdown: $0.markdown.uppercased()) }
            editor.markdownDelegate = host
            focus(cell(editor, 1, 1), at: 1)
            for character in "xyz" {
                typeInFocusedCell(String(character), of: editor)
            }
            settle(editor)
            XCTAssertEqual(cellTexts(editor), ["A", "B", "AXYZ", "B"])
            XCTAssertEqual(host.received, ["ax | b", "AXy | B", "AXYz | B"].map { MarkdownDocument(markdown: "| A | B |\n| - | - |\n| \($0) |") })
            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "| A | B |\n| - | - |\n| AXYZ | B |"))
        }

        func testTheHostCanRemoveTheEditedCellFromTheDelegate() {
            for replacement in ["| A |\n| - |\n| n |", "| A | B |\n| - | - |", "intro"] {
                let editor = makeEditor(table)
                let host = ReplacingHost { _ in MarkdownDocument(markdown: replacement) }
                editor.markdownDelegate = host
                focus(cell(editor, 1, 2), at: 1)
                typeInFocusedCell("X", of: editor)
                settle(editor)
                XCTAssertEqual(editor.document, MarkdownDocument(markdown: replacement))
                XCTAssertEqual(cellTexts(editor), replacement == "intro" ? [] : replacement.contains("B") ? ["A", "B"] : ["A", "n"])
                XCTAssertFalse(editor.editingSession.hasActiveTableSelection)
                XCTAssertEqual(host.received.count, 1)
            }
        }

        func testACellKeepsItsFocusWhenTheHostRewritesItsTableAndTheBlocksAboveIt() {
            let title = MarkdownBlock.paragraph([.text("TITLE")])
            let blocksAbove: [(String, [MarkdownBlock], [MarkdownBlock])] = [
                ("added", [], [title]),
                ("removed", [title, .paragraph([])], [title])
            ]
            for (name, before, after) in blocksAbove {
                let tables = MarkdownDocument(markdown: table + "\n\n" + table).blocks
                let editor = makeEditor(MarkdownDocument(blocks: before + tables))
                let host = ReplacingHost { document in
                    MarkdownDocument(blocks: after + MarkdownDocument(markdown: document.markdown.uppercased()).blocks.suffix(2))
                }
                editor.markdownDelegate = host
                focus(cells(editor)[6], at: 1)
                for character in "xyz" {
                    typeInFocusedCell(String(character), of: editor)
                    settle(editor)
                }
                XCTAssertEqual(cellTexts(editor), ["A", "B", "A", "B", "A", "B", "AXYZ", "B"], name)
                XCTAssertEqual(host.received.count, 3, name)
            }
        }

        // MARK: Documents replaced while a cell has focus

        func testACommandFollowsTheFocusedCellAfterAnInsertionAboveItsTable() {
            for above in ["| X | Y |\n| - | - |\n| x | y |", "intro", "# a\n\nb\n\n- c"] {
                let editor = makeEditor(table)
                let host = ReplacingHost { _ in nil }
                editor.markdownDelegate = host
                focus(cell(editor, 1, 1), at: 1)
                settle(editor)
                editor.document = MarkdownDocument(markdown: above + "\n\n" + table)
                settle(editor)
                XCTAssertTrue(editor.canPerform(.insertTableRow), "The cell is still being edited below \(above)")
                XCTAssertEqual(focusedCell(of: editor).map(text), "a", "The cell lost its focus below \(above)")
                typeInFocusedCell("X", of: editor)
                editor.perform(.insertTableRow)
                settle(editor)
                let blocks = MarkdownDocument(markdown: above).blocks
                XCTAssertEqual(host.received, ["| aX | b |", "| aX | b |\n|  |  |"].map {
                    MarkdownDocument(blocks: blocks + MarkdownDocument(markdown: "| A | B |\n| - | - |\n\($0)").blocks)
                }, above)
            }
        }

        func testTheFocusedCellStaysInItsTableWhenTheHostAlsoChangesTheTable() {
            let other = "| X | Y |\n| - | - |\n| x | y |"
            for replacement in [
                other + "\n\n" + table.replacingOccurrences(of: "B", with: "C"),
                table.replacingOccurrences(of: "B", with: "C") + "\n\n" + other,
                other + "\n\n" + table.uppercased(),
                "intro\n\n" + other + "\n\n" + table + "\n| c | d |\n\n" + other
            ] {
                let editor = makeEditor(table)
                focus(cell(editor, 1, 1), at: 1)
                settle(editor)
                editor.document = MarkdownDocument(markdown: replacement)
                settle(editor)
                typeInFocusedCell("1", of: editor)
                XCTAssertEqual(editor.document, MarkdownDocument(
                    markdown: replacement
                        .replacingOccurrences(of: "| a |", with: "| a1 |").replacingOccurrences(of: "| A | B |\n| - | - |\n| A |", with: "| A | B |\n| - | - |\n| A1 |")
                ))
                editor.perform(.insertTableRow)
                settle(editor)
                let tables = editor.document.blocks.compactMap { block in
                    if case let .table(table) = block {
                        table
                    } else {
                        nil
                    }
                }
                for table in tables {
                    let isOther = table.header.cells.first?.content == [.text("X")]
                    XCTAssertEqual(table.rows.contains { $0.cells.allSatisfy(\.content.isEmpty) }, !isOther, replacement)
                }
            }
        }

        func testTheFocusedCellFollowsRowsAndColumnsTheHostAddsAndRemoves() {
            let replacements = [
                ("a row above", "| A | B |\n| - | - |\n| n | n |\n| a | b |\n| c | d |"),
                ("a column before", "| N | A | B |\n| - | - | - |\n| n | a | b |\n| n | c | d |"),
                ("no row above", "| A | B |\n| - | - |\n| c | d |"),
                ("a row above and other text", "| A | C |\n| - | - |\n| n | n |\n| a | b |\n| c | e |")
            ]
            for (name, markdown) in replacements {
                let editor = makeEditor("| A | B |\n| - | - |\n| a | b |\n| c | d |")
                focus(cell(editor, 2, 1), at: 1)
                settle(editor)
                editor.document = MarkdownDocument(markdown: markdown)
                settle(editor)
                typeInFocusedCell("X", of: editor)
                XCTAssertEqual(editor.document, MarkdownDocument(markdown: markdown.replacingOccurrences(of: "| c |", with: "| cX |")), name)
            }
        }

        func testRemovingTheTableOfTheFocusedCellEndsItsSelection() {
            let editor = makeEditor("intro\n\n" + table)
            focus(cell(editor, 1, 1), at: 1)
            settle(editor)
            editor.document = MarkdownDocument(markdown: "intro")
            settle(editor)
            XCTAssertFalse(editor.editingSession.hasActiveTableSelection)
            XCTAssertFalse(editor.canPerform(.insertTableRow))
        }

        func testExternalChangeWhileACellIsActiveNotifiesTheContext() async throws {
            let context = MarkdownEditorContext()
            let editor = makeEditor("| A | B |\n|---|---|\n| 1 | 2 |")
            context.setTextView(editor)
            focus(cell(editor, 0, 1), at: 0)
            settle(editor)
            try await waitUntil { context.commandState.canPerform(.setTableColumnAlignment(.center)) }
            XCTAssertFalse(context.commandState.isActive(.setTableColumnAlignment(.center)))
            var notifications = 0
            let subscription = context.objectWillChange.sink { notifications += 1 }
            editor.document = MarkdownDocument(markdown: "| A | B |\n|:-:|---|\n| 1 | 2 |")
            try await Task.sleep(for: .milliseconds(50))
            XCTAssertTrue(context.isActive(.setTableColumnAlignment(.center)))
            XCTAssertTrue(context.commandState.isActive(.setTableColumnAlignment(.center)))
            XCTAssertEqual(notifications, 1)
            subscription.cancel()
        }

        // MARK: Helpers

        private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
            for _ in 0 ..< 150 where !condition() {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertTrue(condition(), file: file, line: line)
        }

        /// Updates the view without changing the text, and returns when the editor had its update.
        private func updateView(of store: SourceStore) async throws {
            store.tick += 1
            try await waitUntil { store.shownTick == store.tick }
        }

        /// The range between two | marks, or the place of a single one, as the text without them has it.
        private static func markedRange(in markdown: String) -> NSRange {
            let marks = MarkdownDocument(markdown: markdown)
            let text = MarkdownProjectionBuilder().build(document: marks).attributedString.string.utf16
            let start = text.prefix { $0 != 124 }.count
            let end = text.dropFirst(start + 1).firstIndex(of: 124).map { text.distance(from: text.startIndex, to: $0) - 1 } ?? start
            return NSRange(location: start, length: end - start)
        }

        private func show(_ store: SourceStore) throws -> MarkdownTextView {
            try XCTUnwrap(show(SourceScreen(store: store, editors: 1)).first)
        }

        private func showTwo(_ store: SourceStore) throws -> [MarkdownTextView] {
            let editors = show(SourceScreen(store: store, editors: 2))
            XCTAssertEqual(editors.count, 2)
            return editors
        }

        private static func fixTypo(_ text: String) -> String {
            text.replacingOccurrences(of: "teh ", with: "the ")
        }

        /// A host that writes the number of edits above the text.
        private static func countRevisions() -> (String) -> String? {
            var revision = 0
            return { text in
                revision += 1
                return "revision \(revision)\n\n" + text.replacingOccurrences(of: #"^revision \d+\n\n"#, with: "", options: .regularExpression)
            }
        }

        /// A host that writes the number of edits below the text.
        private static func countEdits() -> (String) -> String? {
            var edit = 0
            return { text in
                edit += 1
                return text.replacingOccurrences(of: #"\n\nedited \d+\n$"#, with: "\n", options: .regularExpression) + "\nedited \(edit)\n"
            }
        }

        /// Shows a view in a window and focuses its first editor.
        private func show(_ screen: some View) -> [MarkdownTextView] {
            #if os(macOS)
                let view = NSHostingView(rootView: screen)
                let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = view
                window.orderFront(nil)
                addTeardownBlock { @MainActor in
                    window.orderOut(nil)
                    window.contentView = nil
                }
                view.layoutSubtreeIfNeeded()
                let editors = subviews(MarkdownTextView.self, of: view)
                window.makeFirstResponder(editors.first)
            #else
                let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
                let controller = UIHostingController(rootView: screen)
                window.rootViewController = controller
                window.makeKeyAndVisible()
                addTeardownBlock { @MainActor in window.isHidden = true }
                controller.view.layoutIfNeeded()
                let editors = subviews(MarkdownTextView.self, of: controller.view)
                editors.first?.becomeFirstResponder()
            #endif
            return editors
        }

        /// An editor laid out in a window, so its tables have grids.
        private func makeEditor(_ markdown: String) -> MarkdownTextView {
            makeEditor(MarkdownDocument(markdown: markdown))
        }

        private func makeEditor(_ document: MarkdownDocument) -> MarkdownTextView {
            let editor = MarkdownTextView(usingTextLayoutManager: true)
            editor.document = document
            editor.frame = CGRect(x: 0, y: 0, width: 600, height: 600)
            #if os(macOS)
                let window = TestWindow(contentRect: editor.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = editor
                window.makeKeyAndOrderFront(nil)
                addTeardownBlock { @MainActor in
                    window.orderOut(nil)
                    window.contentView = nil
                }
            #else
                let window = UIWindow(frame: editor.frame)
                window.rootViewController = UIViewController()
                window.rootViewController?.view.addSubview(editor)
                window.makeKeyAndVisible()
                addTeardownBlock { @MainActor in window.isHidden = true }
            #endif
            settle(editor)
            return editor
        }

        /// Lays out, then lets the run loop close the current undo group.
        private func settle(_ editor: MarkdownTextView) {
            if let manager = editor.textLayoutManager {
                manager.ensureLayout(for: manager.documentRange)
            }
            #if os(macOS)
                editor.layoutSubtreeIfNeeded()
            #else
                editor.layoutIfNeeded()
            #endif
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.03))
        }

        private func subviews<Subview: NativeView>(_ type: Subview.Type, of root: NativeView) -> [Subview] {
            ((root as? Subview).map { [$0] } ?? []) + root.subviews.flatMap { subviews(type, of: $0) }
        }

        private func cells(_ editor: MarkdownTextView) -> [CellView] {
            subviews(CellView.self, of: editor).filter { !($0 is MarkdownTextView) }
        }

        private func cellTexts(_ editor: MarkdownTextView) -> [String] {
            cells(editor).map(text)
        }

        /// The cell of the only table. Row 0 is the header and columns start at 1.
        private func cell(_ editor: MarkdownTextView, _ row: Int, _ column: Int) -> CellView {
            let label = row == 0 ? "Table header, column \(column)" : "Table row \(row), column \(column)"
            return cells(editor).first { cell in
                #if os(macOS)
                    cell.accessibilityLabel() == label
                #else
                    cell.accessibilityLabel == label
                #endif
            } ?? CellView()
        }

        private func focusedCell(of editor: MarkdownTextView) -> CellView? {
            #if os(macOS)
                cells(editor).first { $0.window?.firstResponder === $0 }
            #else
                cells(editor).first { $0.isFirstResponder }
            #endif
        }

        private func text(_ cell: CellView) -> String {
            #if os(macOS)
                cell.string
            #else
                cell.text
            #endif
        }

        private func focus(_ cell: CellView, at location: Int) {
            #if os(macOS)
                cell.window?.makeFirstResponder(cell)
                cell.setSelectedRange(NSRange(location: location, length: 0))
            #else
                cell.becomeFirstResponder()
                cell.selectedRange = NSRange(location: location, length: 0)
            #endif
        }

        /// Types where the keyboard would.
        private func typeInFocusedCell(_ string: String, of editor: MarkdownTextView, file: StaticString = #filePath, line: UInt = #line) {
            guard let cell = focusedCell(of: editor) else {
                return XCTFail("No cell has focus", file: file, line: line)
            }
            #if os(macOS)
                cell.insertText(string, replacementRange: cell.selectedRange())
            #else
                cell.insertText(string)
            #endif
        }
    }

    /// Records every reported document and may replace it in the same call.
    @MainActor private final class ReplacingHost: MarkdownTextViewDelegate {
        private(set) var received: [MarkdownDocument] = []
        var replacement: (MarkdownDocument) -> MarkdownDocument?

        init(replacement: @escaping (MarkdownDocument) -> MarkdownDocument?) {
            self.replacement = replacement
        }

        func markdownTextView(_ textView: MarkdownTextView, didChange document: MarkdownDocument) {
            received.append(document)
            if let replacement = replacement(document) {
                textView.document = replacement
            }
        }
    }

    /// Markdown source that a host filters, or stores late.
    @MainActor private final class SourceStore: ObservableObject {
        @Published var text: String
        @Published var tick = 0
        var filter: (String) -> String? = { $0 }
        /// Whether edits wait until the test stores them.
        var isHeld = false
        private var held: [String] = []
        private(set) var received: [String] = []
        /// The tick that the view was last updated for.
        var shownTick = 0

        init(_ text: String) {
            self.text = text
        }

        var binding: Binding<String> {
            Binding(get: { self.text }, set: { self.store($0) })
        }

        private func store(_ value: String) {
            received.append(value)
            guard let value = filter(value) else {
                return
            }
            guard !isHeld else {
                held.append(value)
                return
            }
            text = value
        }
    }

    extension SourceStore {
        var hasHeldEdit: Bool {
            !held.isEmpty
        }

        /// Stores the oldest held edit, like a host that saves each one.
        func storeFirst() {
            text = held.removeFirst()
        }

        /// Stores the newest held edit only, like a host that waits for a pause.
        func storeLast() {
            if let last = held.last {
                text = last
            }
            held = []
        }
    }

    private struct SourceScreen: View {
        @ObservedObject var store: SourceStore
        let editors: Int

        var body: some View {
            VStack {
                Text("\(store.tick)")
                ForEach(0 ..< editors, id: \.self) { _ in
                    MarkdownEditor(markdown: store.binding)
                }
                UpdateProbe(tick: store.tick) { store.shownTick = $0 }
            }
        }
    }

    /// Reports when SwiftUI updated the native views of a screen. It comes after the editors.
    private struct UpdateProbe {
        let tick: Int
        let onUpdate: (Int) -> Void
    }

    #if os(macOS)
        extension UpdateProbe: NSViewRepresentable {
            func makeNSView(context _: Context) -> NSView {
                NSView(frame: .zero)
            }

            func updateNSView(_: NSView, context _: Context) {
                onUpdate(tick)
            }
        }
    #else
        extension UpdateProbe: UIViewRepresentable {
            func makeUIView(context _: Context) -> UIView {
                UIView(frame: .zero)
            }

            func updateUIView(_: UIView, context _: Context) {
                onUpdate(tick)
            }
        }
    #endif
#endif
