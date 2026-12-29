#if os(macOS) && canImport(AppKit)
    import AppKit
    @testable import MarkdownUIEditor
    import XCTest

    /// AppKit applies one edit across several ranges, for example typing with a column selection.
    @MainActor final class AppKitMultiRangeEditTests: XCTestCase {
        /// Projected as "one\n\u{fffc}\ntwo\nthree\n".
        private static let markdown = "one\n\n---\n\ntwo\n\nthree"

        func testMultiRangeTypingWithRangeCrossingRuleIsRejectedAsAGroup() {
            assertGroupIsRejected(ranges: [
                NSRange(location: 0, length: 0),
                NSRange(location: 2, length: 6),
                NSRange(location: 11, length: 0)
            ])
        }

        func testMultiRangeTypingWithRangeInsideRuleIsRejectedAsAGroup() {
            assertGroupIsRejected(ranges: [
                NSRange(location: 0, length: 0),
                NSRange(location: 4, length: 1),
                NSRange(location: 11, length: 0)
            ])
        }

        func testMultiRangeTypingInsideTextBlocksAppliesEveryRange() {
            let editor = MarkdownTextView(usingTextLayoutManager: true)
            editor.document = MarkdownDocument(markdown: Self.markdown)

            type("X", in: [NSRange(location: 1, length: 0), NSRange(location: 11, length: 0)], of: editor)

            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "oXne\n\n---\n\ntwo\n\ntXhree"))
            XCTAssertEqual(editor.string, "oXne\n\u{fffc}\ntwo\ntXhree\n")
        }

        func testUndoAndRedoOfReplaceAllAcrossParagraphsRestoreTheDocument() throws {
            let source = "hello world\n\nfoo bar\n\nfoo again foo\n"
            let (editor, undoManager, window) = try makeEditorInWindow(source)
            defer { window.contentView = nil }
            // Replace All in the find bar edits the text through these methods.
            let client: any NSTextFinderClient = unsafeBitCast(editor, to: (any NSTextFinderClient).self)
            let ranges = [12, 20, 30].map { NSRange(location: $0, length: 3) }
            XCTAssertEqual(client.shouldReplaceCharacters?(inRanges: ranges.map(NSValue.init(range:)), with: ["quux", "quux", "quux"]), true)
            for range in ranges.reversed() {
                client.replaceCharacters?(in: range, with: "quux")
            }
            client.didReplaceCharacters?()
            let replaced = "hello world\n\nquux bar\n\nquux again quux\n"
            XCTAssertEqual(editor.document.markdown, replaced)

            for _ in 0 ..< 2 {
                undoManager.undo()
                XCTAssertEqual(editor.document.markdown, source)
                XCTAssertEqual(editor.string, "hello world\nfoo bar\nfoo again foo\n")
                undoManager.redo()
                XCTAssertEqual(editor.document.markdown, replaced)
                XCTAssertEqual(editor.string, "hello world\nquux bar\nquux again quux\n")
            }
        }

        func testUndoAndRedoOfDeletingSeveralSelectionsRestoreTheDocument() throws {
            let (editor, undoManager, window) = try makeEditorInWindow(Self.markdown)
            defer { window.contentView = nil }
            let original = editor.document
            editor.selectedRanges = [NSRange(location: 0, length: 2), NSRange(location: 7, length: 1), NSRange(location: 11, length: 3)].map(NSValue.init(range:))
            editor.deleteBackward(nil)
            let deleted = editor.document
            XCTAssertEqual(deleted, MarkdownDocument(markdown: "e\n\n---\n\nto\n\nte"))

            for _ in 0 ..< 2 {
                undoManager.undo()
                XCTAssertEqual(editor.document, original)
                XCTAssertEqual(editor.string, "one\n\u{fffc}\ntwo\nthree\n")
                undoManager.redo()
                XCTAssertEqual(editor.document, deleted)
                XCTAssertEqual(editor.string, "e\n\u{fffc}\nto\nte\n")
            }
        }

        func testEditRejectedWhileReconcilingRejectsItsWholeGroup() throws {
            let editor = MarkdownTextView(usingTextLayoutManager: true)
            editor.document = MarkdownDocument(markdown: Self.markdown)
            let original = editor.document
            let text = editor.string
            let ranges = [NSRange(location: 1, length: 0), NSRange(location: 11, length: 0)]
            XCTAssertTrue(editor.shouldChangeText(
                inRanges: ranges.map(NSValue.init(range:)),
                replacementStrings: ["X", "a replacement longer than the text it leaves"]
            ))
            let storage = try XCTUnwrap(editor.textStorage)

            // The second edit's text does not match its announced length, so it is rejected.
            storage.replaceCharacters(in: ranges[1], with: NSAttributedString(string: "Y", attributes: editor.typingAttributes))
            storage.replaceCharacters(in: ranges[0], with: NSAttributedString(string: "X", attributes: editor.typingAttributes))
            editor.didChangeText()

            XCTAssertEqual(editor.document, original)
            XCTAssertEqual(editor.string, text)
        }

        /// An AppKit text view gets its undo manager from its window.
        private func makeEditorInWindow(_ markdown: String) throws -> (MarkdownTextView, UndoManager, NSWindow) {
            let editor = MarkdownTextView(usingTextLayoutManager: true)
            let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = editor
            window.makeFirstResponder(editor)
            editor.document = MarkdownDocument(markdown: markdown)
            return (editor, try XCTUnwrap(editor.undoManager), window)
        }

        /// Delivers typing into several ranges the way NSTextView does for a column selection.
        private func type(_ text: String, in ranges: [NSRange], of editor: MarkdownTextView) {
            editor.selectedRanges = ranges.map(NSValue.init(range:))
            let replacements = Array(repeating: text, count: ranges.count)
            guard editor.shouldChangeText(inRanges: ranges.map(NSValue.init(range:)), replacementStrings: replacements),
                  let storage = editor.textStorage else {
                return
            }
            storage.beginEditing()
            for range in ranges.sorted(by: { $0.location > $1.location }) {
                storage.replaceCharacters(in: range, with: NSAttributedString(string: text, attributes: editor.typingAttributes))
            }
            storage.endEditing()
            editor.didChangeText()
        }

        private func assertGroupIsRejected(ranges: [NSRange], file: StaticString = #filePath, line: UInt = #line) {
            let editor = MarkdownTextView(usingTextLayoutManager: true)
            editor.document = MarkdownDocument(markdown: Self.markdown)
            let original = editor.document
            let text = editor.string

            type("X", in: ranges, of: editor)

            XCTAssertEqual(editor.document, original, file: file, line: line)
            XCTAssertEqual(editor.string, text, file: file, line: line)
        }
    }
#endif
