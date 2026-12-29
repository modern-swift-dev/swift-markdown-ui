#if os(macOS) || os(iOS) || os(visionOS)
    import Foundation
    @testable import MarkdownUIEditor
    import XCTest

    #if os(macOS)
        import AppKit

        typealias CellTextView = NSTextView
        private typealias PlatformView = NSView
    #else
        import UIKit

        typealias CellTextView = UITextView
        private typealias PlatformView = UIView
    #endif

    /// Delivers key presses to a text view the way each platform's keyboard does.
    @MainActor extension MarkdownTextView {
        #if os(macOS)
            /// Creates an editor showing a document.
            static func editing(_ markdown: String, in _: XCTestCase) -> MarkdownTextView {
                let editor = MarkdownTextView(usingTextLayoutManager: true)
                editor.document = MarkdownDocument(markdown: markdown)
                return editor
            }

            var projectedText: String {
                string
            }

            func pressBackspace() {
                deleteBackward(nil)
            }

            func pressForwardDelete() {
                deleteForward(nil)
            }

            func pressReturn() {
                insertNewline(nil)
            }

            func type(_ text: String) {
                insertText(text, replacementRange: selectedRange)
            }

            /// Shows each step of an input method composition as marked text.
            func compose(_ steps: [String]) {
                for step in steps {
                    setMarkedText(
                        step,
                        selectedRange: NSRange(location: step.utf16.count, length: 0),
                        replacementRange: NSRange(location: NSNotFound, length: 0)
                    )
                }
            }

            /// Replaces the marked text with the text the input method commits.
            func commitComposition(_ text: String) {
                insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            }

            /// The range of the marked text, or nil when nothing is being composed.
            var composedRange: NSRange? {
                hasMarkedText() ? markedRange() : nil
            }
        #else
            /// Creates a first-responder editor in a window, showing a document.
            static func editing(_ markdown: String, in testCase: XCTestCase) -> MarkdownTextView {
                let editor = MarkdownTextView(usingTextLayoutManager: true)
                let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 480))
                window.rootViewController = UIViewController()
                editor.frame = window.bounds
                window.rootViewController?.view.addSubview(editor)
                window.makeKeyAndVisible()
                testCase.addTeardownBlock { @MainActor in window.isHidden = true }
                editor.document = MarkdownDocument(markdown: markdown)
                XCTAssertTrue(editor.becomeFirstResponder())
                return editor
            }

            var projectedText: String {
                text
            }

            func pressBackspace() {
                deleteBackward()
            }

            /// UIKit has no public forward-delete action; hardware keyboards ask the
            /// delegate to remove the character after a collapsed caret.
            func pressForwardDelete() {
                guard selectedRange.length == 0 else {
                    deleteBackward()
                    return
                }
                let range = NSRange(location: selectedRange.location, length: 1)
                let allowed = delegate?.textView?(self, shouldChangeTextIn: range, replacementText: "") ?? true
                XCTAssertFalse(allowed, "Forward delete was expected to be handled by the editing session")
            }

            func pressReturn() {
                insertText("\n")
            }

            func type(_ text: String) {
                insertText(text)
            }

            /// Shows each step of an input method composition as marked text.
            func compose(_ steps: [String]) {
                for step in steps {
                    setMarkedText(step, selectedRange: NSRange(location: step.utf16.count, length: 0))
                }
            }

            /// Replaces the marked text with the text the input method commits.
            func commitComposition(_ text: String) {
                insertText(text)
            }

            /// The range of the marked text, or nil when nothing is being composed.
            var composedRange: NSRange? {
                markedTextRange.map { range in
                    NSRange(
                        location: offset(from: beginningOfDocument, to: range.start),
                        length: offset(from: range.start, to: range.end)
                    )
                }
            }
        #endif

        /// Cancels a composition the way deleting all of its marked text does.
        func cancelComposition() {
            compose([""])
        }

        /// Asserts that the native text is the projection of the document, without stray object characters.
        func assertProjectsDocument(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
            let expected = MarkdownProjectionBuilder().build(document: document, theme: editorTheme)
            XCTAssertEqual(projectedText, expected.attributedString.string, message, file: file, line: line)
            XCTAssertFalse(document.markdown.contains("\u{fffc}"), message, file: file, line: line)
        }
    }

    @MainActor extension MarkdownTextView {
        /// The table cells that the editor shows, in reading order.
        func cells() -> [CellTextView] {
            if let textLayoutManager {
                textLayoutManager.ensureLayout(for: textLayoutManager.documentRange)
            }
            #if os(macOS)
                layoutSubtreeIfNeeded()
            #else
                layoutIfNeeded()
            #endif
            func cells(in view: PlatformView) -> [CellTextView] {
                view.subviews.flatMap { subview in
                    ((subview as? CellTextView).map { [$0] } ?? []) + cells(in: subview)
                }
            }
            return cells(in: self)
        }

        /// The first body cell of a table with two columns.
        func firstCell() throws -> CellTextView {
            let cells = cells()
            return try XCTUnwrap(cells.count > 2 ? cells[2] : nil)
        }

        /// Focuses the first body cell of a table with two columns, with the caret at the end.
        func focusFirstCell() throws -> CellTextView {
            let cell = try firstCell()
            cell.focusCell()
            return cell
        }

        /// The table cell that has keyboard focus.
        var focusedCell: CellTextView? {
            cells().first { cell in
                #if os(macOS)
                    window?.firstResponder === cell
                #else
                    cell.isFirstResponder
                #endif
            }
        }

        // Whether the editor or one of its cells has keyboard focus in a window that may no longer show it.
        #if os(macOS)
            func isFirstResponderInWindow(_ window: NSWindow) -> Bool {
                (window.firstResponder as? NSView)?.isDescendant(of: self) ?? false
            }
        #else
            func isFirstResponderInWindow(_: UIWindow) -> Bool {
                isFirstResponder || focusedCell != nil
            }
        #endif

        /// Asserts that the grids show the text of the document's tables.
        func assertCellsShowDocument(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
            func contents(of blocks: [MarkdownBlock]) -> [[MarkdownInline]] {
                blocks.flatMap { block -> [[MarkdownInline]] in
                    switch block {
                        case let .table(table): ([table.header] + table.rows).flatMap { $0.cells.map(\.content) }
                        case let .blockquote(children): contents(of: children)
                        case let .list(list): list.items.flatMap { contents(of: $0.blocks) }
                        default: []
                    }
                }
            }
            let expected = contents(of: document.blocks).map { content in
                String(MarkdownProjectionBuilder().build(document: MarkdownDocument(blocks: [.paragraph(content)])).string.dropLast())
            }
            XCTAssertEqual(cells().map(\.cellText).sorted(), expected.sorted(), message, file: file, line: line)
        }
    }

    /// Delivers key presses to a table cell. The names differ from the editor's, which is a text view too.
    @MainActor extension CellTextView {
        #if os(macOS)
            var cellText: String {
                string
            }

            var cellStorage: NSTextStorage? {
                textStorage
            }

            var isComposing: Bool {
                hasMarkedText()
            }

            func typeInCell(_ text: String) {
                insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
            }

            func deleteInCell() {
                deleteBackward(nil)
            }

            /// Replaces a word that is not selected, as automatic spelling correction does.
            func correctText(in range: NSRange, to correction: String) {
                if shouldChangeText(in: range, replacementString: correction) {
                    textStorage?.replaceCharacters(in: range, with: correction)
                    didChangeText()
                }
            }

            func composeInCell(_ text: String) {
                setMarkedText(
                    text,
                    selectedRange: NSRange(location: text.utf16.count, length: 0),
                    replacementRange: NSRange(location: NSNotFound, length: 0)
                )
            }
        #else
            var cellText: String {
                text
            }

            var cellStorage: NSTextStorage? {
                textStorage
            }

            var isComposing: Bool {
                markedTextRange != nil
            }

            func typeInCell(_ text: String) {
                insertText(text)
            }

            func deleteInCell() {
                deleteBackward()
            }

            func composeInCell(_ text: String) {
                setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0))
            }
        #endif

        /// Focuses the cell with the caret at the end.
        func focusCell() {
            #if os(macOS)
                window?.makeFirstResponder(self)
            #else
                becomeFirstResponder()
            #endif
            selectedRange = NSRange(location: cellText.utf16.count, length: 0)
        }
    }

    /// Keeps every document that the host receives.
    @MainActor final class RecordingHost: MarkdownTextViewDelegate {
        var published: [MarkdownDocument] = []

        func markdownTextView(_ textView: MarkdownTextView, didChange document: MarkdownDocument) {
            published.append(document)
        }
    }
#endif
