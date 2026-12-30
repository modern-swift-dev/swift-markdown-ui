import Foundation
import UniformTypeIdentifiers

public extension UTType {
    /// GitHub Flavored Markdown carried as a UTF-8 string on the pasteboard.
    static let markdown = UTType(importedAs: "net.daringfireball.markdown")
}

#if os(iOS) || os(visionOS)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

/// The text of a pasteboard, as Markdown source, plain text, or both.
public struct MarkdownClipboardPayload: Hashable, Sendable {
    /// The Markdown source representation, when available.
    public var markdown: String?
    /// The plain-text fallback representation, when available.
    public var plainText: String?

    /// Creates a pasteboard payload from Markdown, plain text, or both.
    public init(markdown: String? = nil, plainText: String? = nil) {
        self.markdown = markdown
        self.plainText = plainText
    }

    /// The text an editor should insert. Markdown wins when both representations exist.
    public var preferredText: String? {
        markdown ?? plainText
    }

    /// Whether the payload contains a Markdown representation.
    public var prefersMarkdown: Bool {
        markdown != nil
    }
}

extension URL {
    /// What pasting or dropping a URL adds: the path of a file, or the whole address.
    var pastedText: String {
        isFileURL ? path : absoluteString
    }
}

#if os(iOS) || os(visionOS) || canImport(AppKit)
    @MainActor
    extension MarkdownClipboardPayload {
        /// Whether the text ends with the end of its last line, such as a line copied with its line break.
        var endsWithLineEnd: Bool {
            let hasLineEnd = { (text: String) in MarkdownEditingSession.normalizingSeparators(text).hasSuffix("\n") }
            return markdown.map(hasLineEnd) == true && plainText.map(hasLineEnd) != false
        }

        /// The white space at the ends of a pasteboard's text that `text`, read from its Markdown, lacks,
        /// because a Markdown document has none there.
        func missingOuterSpace(of text: String) -> (leading: String, trailing: String) {
            // Markdown source commonly ends with a line break that is not part of its text. UIKit also offers it as plain text.
            var source = MarkdownEditingSession.normalizingSeparators(plainText ?? markdown ?? "")
            if plainText == nil || plainText == markdown {
                source = source.trimmingCharacters(in: .newlines)
            } else if markdown?.hasSuffix("\n") == true {
                source = String(source.reversed().drop { $0 == "\n" }.reversed())
            }
            let start = source.prefix(while: \.isWhitespace)
            let end = source.dropFirst(start.count).reversed().prefix(while: \.isWhitespace)
            return (
                String(start.dropLast(text.prefix(while: \.isWhitespace).count)),
                String(end.dropLast(text.reversed().prefix(while: \.isWhitespace).count).reversed())
            )
        }
    }
#endif

#if os(iOS) || os(visionOS)
    /// Reads and writes the Markdown and plain-text representations of a pasteboard.
    ///
    /// Editors use it to copy and paste.
    @MainActor public enum MarkdownEditorClipboard {
        /// Writes Markdown and a plain-text fallback to a UIKit pasteboard.
        public static func write(
            markdown: String,
            plainText: String,
            to pasteboard: UIPasteboard = .general
        ) {
            write(MarkdownClipboardPayload(markdown: markdown, plainText: plainText), to: pasteboard)
        }

        /// Writes the representations that a payload has to a UIKit pasteboard.
        static func write(_ payload: MarkdownClipboardPayload, to pasteboard: UIPasteboard) {
            pasteboard.setItems([[
                UTType.markdown.identifier: payload.markdown,
                UTType.plainText.identifier: payload.plainText
            ].compactMapValues(\.self)])
        }

        /// Reads Markdown and plain text from a UIKit pasteboard.
        public static func read(from pasteboard: UIPasteboard = .general) -> MarkdownClipboardPayload? {
            let markdown = string(forType: UTType.markdown.identifier, from: pasteboard)
            let plainText = string(forType: UTType.plainText.identifier, from: pasteboard) ?? pasteboard.string
            guard markdown != nil || plainText != nil else {
                return nil
            }
            return MarkdownClipboardPayload(markdown: markdown, plainText: plainText)
        }

        private static func string(forType type: String, from pasteboard: UIPasteboard) -> String? {
            for item in pasteboard.items {
                if let value = item[type] as? String {
                    return value
                }
                if let data = item[type] as? Data, let value = String(data: data, encoding: .utf8) {
                    return value
                }
            }
            return nil
        }
    }
#elseif canImport(AppKit)
    /// Reads and writes the Markdown and plain-text representations of a pasteboard.
    ///
    /// Editors use it to copy and paste.
    @MainActor public enum MarkdownEditorClipboard {
        /// Writes Markdown and a plain-text fallback to an AppKit pasteboard.
        public static func write(
            markdown: String,
            plainText: String,
            to pasteboard: NSPasteboard = .general
        ) {
            write(MarkdownClipboardPayload(markdown: markdown, plainText: plainText), to: pasteboard)
        }

        /// Writes the representations that a payload has to an AppKit pasteboard.
        static func write(_ payload: MarkdownClipboardPayload, to pasteboard: NSPasteboard) {
            pasteboard.clearContents()
            if let markdown = payload.markdown {
                pasteboard.setString(markdown, forType: NSPasteboard.PasteboardType(UTType.markdown.identifier))
            }
            if let plainText = payload.plainText {
                pasteboard.setString(plainText, forType: .string)
            }
        }

        /// Reads Markdown and plain text from an AppKit pasteboard.
        public static func read(from pasteboard: NSPasteboard = .general) -> MarkdownClipboardPayload? {
            let markdown = pasteboard.string(forType: NSPasteboard.PasteboardType(UTType.markdown.identifier))
            let plainText = pasteboard.string(forType: .string)
            guard markdown != nil || plainText != nil else {
                return nil
            }
            return MarkdownClipboardPayload(markdown: markdown, plainText: plainText)
        }
    }
#endif
