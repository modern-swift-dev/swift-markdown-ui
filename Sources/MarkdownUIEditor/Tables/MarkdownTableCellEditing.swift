import Foundation
internal import MarkdownUICore

#if os(iOS) || os(visionOS)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

extension MarkdownTableCellSourceCodec {
    /// The stored form of an inline from an edited cell. Code spans end at a line break, as they
    /// can't contain one.
    static func storedInlines(_ inline: MarkdownInline) -> [MarkdownInline] {
        switch inline {
            case .softBreak,
                 .lineBreak:
                [.html(lineBreakHTML)]
            case let .code(text) where text.contains("\n"):
                Array(text.components(separatedBy: "\n").map { $0.isEmpty ? [] : [.code($0)] }.joined(separator: [.html(lineBreakHTML)]))
            case let .emphasis(children):
                [.emphasis(children.flatMap(storedInlines))]
            case let .strong(children):
                [.strong(children.flatMap(storedInlines))]
            case let .strikethrough(children):
                [.strikethrough(children.flatMap(storedInlines))]
            case let .link(destination, title, children):
                [.link(destination: destination, title: title, children: children.flatMap(storedInlines))]
            default:
                [inline]
        }
    }
}

/// A cell's text as its table stores it, with the last selection in that text.
struct MarkdownTableStoredCell {
    let text: String
    private(set) var selection: NSRange

    /// Records a selection that the user made. An edit also moves the selection, but changes the text first.
    mutating func selectionDidChange(to selection: NSRange, in text: String) {
        if text == self.text {
            self.selection = selection
        }
    }
}

#if os(iOS) || os(visionOS) || canImport(AppKit)
    @MainActor extension MarkdownTableController {
        /// Makes an edited cell's text look as it does when the table is loaded again, because a paste, or a
        /// style chosen at the caret, can show more than the cell stores. Returns whether that changed the text's look.
        func showStoredStyle(in textStorage: NSTextStorage, at position: MarkdownTableCellPosition, defaultTheme: MarkdownEditorTheme) -> Bool {
            let stored = projectRichText(
                table.content(at: position) ?? [],
                at: position,
                defaultTheme: defaultTheme,
                reusing: markdownTableReusableImages(in: [textStorage])
            )
            let texts = [textStorage, stored].map { text in
                let text = NSMutableAttributedString(attributedString: text)
                text.removeAttribute(.markdownEditorNodeID, range: NSRange(location: 0, length: text.length))
                return text
            }
            guard texts[0].string == texts[1].string, !texts[0].isEqual(to: texts[1]) else {
                return false
            }
            textStorage.beginEditing()
            stored.enumerateAttributes(in: NSRange(location: 0, length: stored.length)) { attributes, range, _ in
                textStorage.setAttributes(attributes, range: range)
            }
            textStorage.endEditing()
            return true
        }

        /// The text that a paste adds to a cell, or nil for none. Markdown keeps the inline formatting that a
        /// cell can hold. Plain text, and blocks such as lists, are added as text in the style at the caret.
        func insertion(
            for payload: MarkdownClipboardPayload,
            at position: MarkdownTableCellPosition,
            defaultTheme: MarkdownEditorTheme
        ) -> NSAttributedString? {
            let contents = payload.markdown.map { MarkdownDocument(markdown: $0).blocks.map(MarkdownEditingEngine.inlineContent) } ?? []
            let paragraphs = contents.compactMap(\.self)
            if !paragraphs.isEmpty, paragraphs.count == contents.count {
                let content = Array(paragraphs.joined(separator: [.softBreak, .softBreak]))
                let text = projectRichText(content, at: position, defaultTheme: defaultTheme, reusing: nil)
                let space = Self.missingOuterSpace(of: text.string, in: payload)
                guard !space.leading.isEmpty || !space.trailing.isEmpty else {
                    return text
                }
                return projectRichText([.text(space.leading)] + content + [.text(space.trailing)], at: position, defaultTheme: defaultTheme, reusing: nil)
            }
            guard let text = payload.plainText ?? payload.markdown, !text.isEmpty else {
                return nil
            }
            return NSAttributedString(string: MarkdownEditingSession.normalizingSeparators(text), attributes: activeTypingAttributes)
        }

        /// The white space at the ends of a pasteboard's text that `text`, read from its Markdown, lacks,
        /// because a Markdown document has none there.
        private static func missingOuterSpace(of text: String, in payload: MarkdownClipboardPayload) -> (leading: String, trailing: String) {
            // Markdown source commonly ends with a line break that is not part of its text. UIKit also offers it as plain text.
            let source = payload.plainText.flatMap { $0 == payload.markdown ? nil : MarkdownEditingSession.normalizingSeparators($0) }
                ?? payload.markdown?.trimmingCharacters(in: .newlines) ?? ""
            let start = source.prefix(while: \.isWhitespace)
            let end = source.dropFirst(start.count).reversed().prefix(while: \.isWhitespace)
            return (
                String(start.dropLast(text.prefix(while: \.isWhitespace).count)),
                String(end.dropLast(text.reversed().prefix(while: \.isWhitespace).count).reversed())
            )
        }

        /// Attributes for text typed at a cell's selection, by the same rule as in the rest of the document.
        ///
        /// Native typing attributes don't do: UIKit's leave out the editor's own attributes.
        func typingAttributes(
            for selection: NSRange,
            in text: NSAttributedString,
            at position: MarkdownTableCellPosition,
            defaultTheme: MarkdownEditorTheme
        ) -> [NSAttributedString.Key: Any] {
            let theme = cellConfiguration.theme ?? defaultTheme
            let openLink = caretLink.flatMap { $0.position == position ? $0.link : nil }
            var attributes: [NSAttributedString.Key: Any]
            if text.length > 0 {
                attributes = theme.typingAttributes(replacing: selection, in: text, leafStart: 0, leaf: .paragraph, caretLink: openLink)
            } else {
                attributes = cachedRichText([.text("x")], at: position, defaultTheme: defaultTheme).typingAttributes(ofTextAt: 0)
                if let openLink {
                    theme.setLink(openLink.link, in: &attributes, leaf: .paragraph)
                }
            }
            if position.section == .header {
                attributes[.font] = Self.headerFont(attributes[.font])
            }
            return attributes
        }
    }

    /// The selected ranges of a cell's text, joined, as Markdown and plain text, or nil without a selection.
    func markdownTableClipboardPayload(for selection: [NSRange], in text: NSAttributedString) -> MarkdownClipboardPayload? {
        let selected = NSMutableAttributedString()
        for range in selection where NSMaxRange(range) <= text.length {
            selected.append(text.attributedSubstring(from: range))
        }
        guard selected.length > 0 else {
            return nil
        }
        // A line break in a cell is a hard one, which has no Markdown form at the end of the text.
        let content = MarkdownEditingEngine.trimmingTrailingBreaks(MarkdownAttributedInlineDecoder.decode(selected).map { $0 == .softBreak ? .lineBreak : $0 })
        return MarkdownClipboardPayload(
            markdown: MarkdownDocument(blocks: [.paragraph(content)]).markdown.trimmingCharacters(in: .newlines),
            plainText: selected.string
        )
    }
#endif
