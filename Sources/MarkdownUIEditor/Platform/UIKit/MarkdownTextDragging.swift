#if os(iOS) || os(visionOS)
    import UIKit
    import UniformTypeIdentifiers

    /// A text view that drags and drops its text as Markdown.
    @MainActor protocol MarkdownDraggingTextView: UITextView {
        /// The editor that shows this text, whose pasteboard it uses.
        var markdownEditor: MarkdownTextView? { get }
        /// What copying a range of the text puts on the pasteboard.
        func clipboardPayload(in range: NSRange) -> MarkdownClipboardPayload?
        /// Replaces the selection, as pasting does.
        func insert(_ payload: MarkdownClipboardPayload)
        /// Moves text to another place in this view, as one undo step.
        func moveText(in range: NSRange, to offset: Int)
    }

    extension MarkdownDraggingTextView {
        /// Pastes only the plain text of the pasteboard.
        func pastePlainText() {
            if let pasteboard = markdownEditor?.pasteboard, let payload = MarkdownEditorClipboard.read(from: pasteboard),
               let text = payload.plainText ?? payload.markdown {
                insert(MarkdownClipboardPayload(plainText: text))
            }
        }

        /// Pastes what a paste button provides, as the paste command does.
        func paste(contentsOf itemProviders: [NSItemProvider]) {
            Task {
                if let payload = await MarkdownClipboardPayload(loading: itemProviders) {
                    insert(payload)
                }
            }
        }
    }

    /// Drags and drops the text of the editor and of its table cells, in place of UIKit, which knows no Markdown.
    @MainActor final class MarkdownTextDragging: NSObject, UITextDragDelegate, UITextDropDelegate {
        static let shared = MarkdownTextDragging()

        /// The text of a drag that started in this app.
        struct DraggedText {
            weak var textView: any MarkdownDraggingTextView?
            let range: NSRange
            let payload: MarkdownClipboardPayload
        }

        func textDraggableView(_ textDraggableView: UIView & UITextDraggable, itemsForDrag dragRequest: any UITextDragRequest) -> [UIDragItem] {
            guard let textView = textDraggableView as? any MarkdownDraggingTextView else {
                return dragRequest.suggestedItems
            }
            let range = textView.nsRange(of: dragRequest.dragRange)
            guard let payload = textView.clipboardPayload(in: range) else {
                return dragRequest.suggestedItems
            }
            // A link or image that is dragged without selecting it also stays a URL or an image for other apps.
            let provider = dragRequest.isSelected ? NSItemProvider() : dragRequest.suggestedItems.first?.itemProvider ?? NSItemProvider()
            for (type, text) in [(UTType.markdown, payload.markdown), (.utf8PlainText, payload.plainText)] {
                guard let text else {
                    continue
                }
                provider.registerDataRepresentation(for: type, visibility: .all) { completion in
                    completion(Data(text.utf8), nil)
                    return nil
                }
            }
            let item = UIDragItem(itemProvider: provider)
            item.localObject = DraggedText(textView: textView, range: range, payload: payload)
            return [item]
        }

        func textDroppableView(_ textDroppableView: UIView & UITextDroppable, proposalForDrop drop: any UITextDropRequest) -> UITextDropProposal {
            let proposal = drop.suggestedProposal
            if textDroppableView is any MarkdownDraggingTextView,
               drop.dropSession.items.contains(where: { MarkdownClipboardPayload.canLoad(from: $0.itemProvider) }) {
                proposal.dropPerformer = .delegate
            }
            return proposal
        }

        func textDroppableView(_ textDroppableView: UIView & UITextDroppable, willPerformDrop drop: any UITextDropRequest) {
            guard let textView = textDroppableView as? any MarkdownDraggingTextView, textView.isEditable else {
                return
            }
            let items = drop.dropSession.items
            guard items.contains(where: { MarkdownClipboardPayload.canLoad(from: $0.itemProvider) }) else {
                return
            }
            let offset = textView.offset(from: textView.beginningOfDocument, to: drop.dropPosition)
            let dragged = items.compactMap { $0.localObject as? DraggedText }
            guard dragged.count == items.count else {
                Task {
                    if let payload = await MarkdownClipboardPayload(loading: items.map(\.itemProvider)) {
                        Self.insert(payload, at: offset, in: textView)
                    }
                }
                return
            }
            // Text that changed since the drag started is no longer the dragged text.
            if dragged.count == 1, dragged[0].textView === textView, drop.suggestedProposal.operation == .move,
               textView.clipboardPayload(in: dragged[0].range) == dragged[0].payload {
                textView.moveText(in: dragged[0].range, to: offset)
            } else if let payload = MarkdownClipboardPayload(joining: dragged.map(\.payload)) {
                Self.insert(payload, at: offset, in: textView)
            }
        }

        private static func insert(_ payload: MarkdownClipboardPayload, at offset: Int, in textView: any MarkdownDraggingTextView) {
            textView.selectedRange = clamped(NSRange(location: offset, length: 0), toUTF16Length: textView.textStorage.length)
            textView.insert(payload)
        }
    }

    extension UITextView {
        func nsRange(of range: UITextRange) -> NSRange {
            NSRange(
                location: offset(from: beginningOfDocument, to: range.start),
                length: offset(from: range.start, to: range.end)
            )
        }
    }

    extension MarkdownClipboardPayload {
        static func canLoad(from provider: NSItemProvider) -> Bool {
            provider.hasItemConformingToTypeIdentifier(UTType.markdown.identifier)
                || [NSString.self, NSAttributedString.self, NSURL.self].contains { provider.canLoadObject(ofClass: $0) }
        }

        /// Several texts as one, each starting a paragraph. It has Markdown only when all of them do.
        init?(joining payloads: [MarkdownClipboardPayload]) {
            guard payloads.count != 1 else {
                self = payloads[0]
                return
            }
            let markdown = payloads.compactMap(\.markdown)
            let plainText = payloads.compactMap { $0.plainText ?? $0.markdown }
            guard !payloads.isEmpty else {
                return nil
            }
            self.init(
                markdown: markdown.count == payloads.count ? markdown.map { $0.trimmingCharacters(in: .newlines) }.joined(separator: "\n\n") : nil,
                plainText: plainText.joined(separator: "\n")
            )
        }

        /// Loads the Markdown and the plain text of dropped or pasted items. Rich text gives its text and a URL
        /// its address.
        @MainActor init?(loading providers: [NSItemProvider]) async {
            var payloads: [MarkdownClipboardPayload] = []
            for provider in providers {
                let markdown = await withCheckedContinuation { continuation in
                    _ = provider.loadDataRepresentation(for: .markdown) { data, _ in
                        continuation.resume(returning: data.flatMap { String(data: $0, encoding: .utf8) })
                    }
                }
                var plainText: String?
                for type in [NSString.self, NSAttributedString.self, NSURL.self] as [any NSItemProviderReading.Type]
                    where plainText == nil && provider.canLoadObject(ofClass: type) {
                    plainText = await withCheckedContinuation { continuation in
                        _ = provider.loadObject(ofClass: type) { object, _ in
                            continuation.resume(returning: object as? String ?? (object as? NSAttributedString)?.string ?? (object as? URL)?.pastedText)
                        }
                    }
                }
                if markdown != nil || plainText != nil {
                    payloads.append(MarkdownClipboardPayload(markdown: markdown, plainText: plainText))
                }
            }
            self.init(joining: payloads)
        }
    }
#endif
