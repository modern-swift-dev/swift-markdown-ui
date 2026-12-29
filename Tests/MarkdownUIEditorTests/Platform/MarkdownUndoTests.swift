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

        #if os(macOS)
            func testOpeningADocumentKeepsTheUndoStepsOfTheHost() throws {
                let (editor, undoManager) = try makeEditor("hello")
                let host = HostState()
                event(undoManager) {
                    undoManager.registerUndo(withTarget: host) { host in
                        MainActor.assumeIsolated { host.undoCount += 1 }
                    }
                }
                editor.selectedRange = NSRange(location: 0, length: 5)
                event(undoManager) { editor.perform(.toggleInline(.strong)) }

                editor.document = MarkdownDocument(markdown: "other")
                undoManager.undo()

                XCTAssertEqual(host.undoCount, 1)
                XCTAssertEqual(editor.document.markdown, "other\n")
            }
        #endif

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

        /// Creates a focused editor in a window whose undo steps are grouped by `event(_:_:)`.
        private func makeEditor(_ markdown: String) throws -> (MarkdownTextView, UndoManager) {
            let editor = MarkdownTextView.editing(markdown, in: self)
            #if os(macOS)
                // An AppKit text view gets its undo manager from its window.
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = editor
                window.makeFirstResponder(editor)
                addTeardownBlock { @MainActor in window.contentView = nil }
            #endif
            let undoManager = try XCTUnwrap(editor.undoManager)
            undoManager.groupsByEvent = false
            return (editor, undoManager)
        }

        /// Performs one user event, which is one undo group.
        private func event(_ undoManager: UndoManager, _ action: () -> Void) {
            undoManager.beginUndoGrouping()
            action()
            undoManager.endUndoGrouping()
        }
    }

    #if os(macOS)
        @MainActor private final class HostState {
            var undoCount = 0
        }
    #endif
#endif
