import Foundation

#if os(iOS) || os(visionOS)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

#if os(iOS) || os(visionOS) || canImport(AppKit)
    /// The small platform-specific interface consumed by `MarkdownEditingSession`.
    ///
    /// AppKit and UIKit adapters keep their native view code out of the session.
    @MainActor protocol TextViewBridge: AnyObject {
        /// Native storage containing the current rich-text projection.
        var markdownTextStorage: NSTextStorage { get }
        /// Native selections, expressed in projection UTF-16 offsets.
        var markdownSelectedRanges: [NSRange] { get set }
        /// Native attributes used by TextKit for text inserted at a collapsed selection.
        var markdownTypingAttributes: [NSAttributedString.Key: Any] { get set }
        /// Whether the platform currently owns an IME composition.
        var markdownHasMarkedText: Bool { get }
        /// Whether the text view accepts edits.
        var markdownIsEditable: Bool { get }
        /// Whether the outer editor currently owns keyboard focus.
        var markdownIsFirstResponder: Bool { get }
        /// The TextKit 2 layout of the text.
        var textLayoutManager: NSTextLayoutManager? { get }
        /// Native undo manager used to group document changes.
        var undoManager: UndoManager? { get }

        /// Gives the outer editor keyboard focus, keeping its selection.
        func takeKeyboardFocus()
        /// Commits marked text as it is.
        func unmarkText()
        /// Replaces projection text while the session restores its own state.
        func replaceAttributedCharacters(in range: NSRange, with replacement: NSAttributedString)
    }

    extension TextViewBridge {
        var markdownIsEditable: Bool {
            true
        }

        var markdownIsFirstResponder: Bool {
            false
        }

        var textLayoutManager: NSTextLayoutManager? {
            nil
        }

        func takeKeyboardFocus() {}

        /// Makes TextKit know every paragraph in a range that is about to be replaced. Call it before each
        /// replacement, including those that the platform makes itself.
        ///
        /// This works around a bug of TextKit 2 on macOS and iOS 27.3. TextKit keeps its layout fragments by
        /// text position. When it has none for some of the replaced paragraphs, because they changed since the
        /// last layout or were never laid out, it moves the fragments after them by the wrong distance. A later
        /// edit then finds the wrong fragment at the end of the text and throws an `NSRangeException`.
        /// Enumerating makes the missing fragments without laying them out, so it takes little time.
        func prepareLayout(forReplacing range: NSRange) {
            // Without text after the range, TextKit has no fragments to move.
            guard range.length > 0, NSMaxRange(range) < markdownTextStorage.length,
                  let textLayoutManager, let content = textLayoutManager.textContentManager,
                  let start = content.location(content.documentRange.location, offsetBy: range.location),
                  let end = content.location(start, offsetBy: range.length) else {
                return
            }
            textLayoutManager.enumerateTextLayoutFragments(from: start, options: []) { fragment in
                fragment.rangeInElement.endLocation.compare(end) == .orderedAscending
            }
        }
    }
#endif
