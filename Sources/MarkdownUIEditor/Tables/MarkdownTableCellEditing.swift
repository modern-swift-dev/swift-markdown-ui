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

#if os(iOS) || os(visionOS) || canImport(AppKit)
    @MainActor extension MarkdownTableController {
        /// Attributes for text typed over a selection in a cell: those of its first character or, at a
        /// caret, of the character before it, except for a link or inline HTML that ends or starts there.
        ///
        /// Native typing attributes don't do: UIKit's leave out the editor's own attributes.
        func typingAttributes(for selection: NSRange, in text: NSAttributedString, defaultTheme: MarkdownEditorTheme) -> [NSAttributedString.Key: Any] {
            let index = selection.length > 0 ? selection.location : max(0, selection.location - 1)
            let base = cellTypingAttributes(defaultTheme: defaultTheme)
            guard index < text.length else {
                return base
            }
            var attributes = text.attributes(at: index, effectiveRange: nil)
            attributes.removeValue(forKey: .attachment)
            attributes.removeValue(forKey: .markdownEditorNodeID)
            attributes.removeValue(forKey: .markdownEditorObjectKind)
            guard selection.length == 0 else {
                return attributes
            }
            let isInside = selection.location > 0 && selection.location < text.length
            let next = isInside ? text.attributes(at: selection.location, effectiveRange: nil) : [:]
            if let destination = attributes[.markdownEditorLinkDestination] as? String,
               next[.markdownEditorLinkDestination] as? String != destination {
                attributes.removeValue(forKey: .markdownEditorLinkDestination)
                attributes.removeValue(forKey: .markdownEditorLinkTitle)
                attributes.removeValue(forKey: .link)
                let isCode = (attributes[.markdownEditorCode] as? NSNumber)?.boolValue == true
                attributes[.foregroundColor] = (isCode ? (cellConfiguration.theme ?? defaultTheme).codeAttributes : base)[.foregroundColor]
            }
            if (next[.markdownEditorInlineHTML] as? NSNumber)?.boolValue != true {
                attributes.removeValue(forKey: .markdownEditorInlineHTML)
            }
            return attributes
        }
    }
#endif
