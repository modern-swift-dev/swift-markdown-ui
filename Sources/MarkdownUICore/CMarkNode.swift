package import cmark_gfm
import Foundation

package typealias CMarkNode = UnsafeMutablePointer<cmark_node>

package extension CMarkNode {
    var childNodes: some Sequence<CMarkNode> {
        sequence(state: cmark_node_first_child(self)) { next in
            defer { next = next.flatMap { cmark_node_next($0) } }
            return next
        }
    }

    var literal: String {
        cmark_node_get_literal(self).map(String.init(cString:)) ?? ""
    }

    var url: String {
        cmark_node_get_url(self).map(String.init(cString:)) ?? ""
    }

    var title: String {
        cmark_node_get_title(self).map(String.init(cString:)) ?? ""
    }
}

/// Setters for text from outside the parser.
///
/// cmark reads C strings, which end at a NUL character. In Markdown source it replaces that
/// character with U+FFFD, so these do too.
package extension CMarkNode {
    func setLiteral(_ literal: String) {
        cmark_node_set_literal(self, literal.replacingNULCharacters)
    }

    func setURL(_ url: String) {
        cmark_node_set_url(self, url.replacingNULCharacters)
    }

    func setTitle(_ title: String) {
        cmark_node_set_title(self, title.replacingNULCharacters)
    }

    func setFenceInfo(_ info: String) {
        cmark_node_set_fence_info(self, info.replacingNULCharacters)
    }
}

package extension CMarkNode {
    /// Transforms the text, addresses, titles and code languages in this tree that contain `pattern`, byte for byte.
    func replaceStrings(containing pattern: String, with transform: (String) -> String) {
        guard let iterator = cmark_iter_new(self) else {
            return
        }
        defer { cmark_iter_free(iterator) }
        while case let event = cmark_iter_next(iterator), event != CMARK_EVENT_DONE {
            // A node with contents has a second event, when the iterator leaves it.
            guard event == CMARK_EVENT_ENTER, let node = cmark_iter_get_node(iterator) else {
                continue
            }
            for (get, set) in [
                (cmark_node_get_literal, cmark_node_set_literal),
                (cmark_node_get_url, cmark_node_set_url),
                (cmark_node_get_title, cmark_node_set_title),
                (cmark_node_get_fence_info, cmark_node_set_fence_info)
            ] {
                if let value = get(node), strstr(value, pattern) != nil {
                    _ = set(node, transform(String(cString: value)))
                }
            }
        }
    }
}

// MARK: - Inline content

extension CMarkNode {
    /// Whether HTML in this node contains a line break.
    var hasMultilineHTML: Bool {
        cmark_node_get_type(self) == CMARK_NODE_HTML_INLINE
            ? literal.utf8.contains(where: \.endsMarkdownLine)
            : childNodes.contains(where: \.hasMultilineHTML)
    }

    /// Whether this inline shows anything. Line breaks and spaces don't on their own.
    var hasInlineContent: Bool {
        switch cmark_node_get_type(self) {
            case CMARK_NODE_TEXT:
                hasLiteral { $0 != UInt8(ascii: " ") && $0 != UInt8(ascii: "\t") }
            case CMARK_NODE_CODE,
                 CMARK_NODE_HTML_INLINE:
                hasLiteral { _ in true }
            case CMARK_NODE_LINK,
                 CMARK_NODE_IMAGE:
                true
            default:
                childNodes.contains(where: \.hasInlineContent)
        }
    }

    /// Whether the literal has a byte that satisfies the predicate.
    private func hasLiteral(where predicate: (UInt8) -> Bool) -> Bool {
        guard var byte = cmark_node_get_literal(self) else {
            return false
        }
        while byte.pointee != 0 {
            if predicate(UInt8(bitPattern: byte.pointee)) {
                return true
            }
            byte += 1
        }
        return false
    }
}

extension String {
    /// Whether a line that starts with this HTML ends the paragraph above it.
    var interruptsParagraphAsHTML: Bool {
        MarkdownCMark.withDocument("text\n" + self) { document in
            cmark_node_last_child(document).map(cmark_node_get_type) == CMARK_NODE_HTML_BLOCK
        } ?? false
    }
}

// MARK: - Bytes

// Markdown is defined by code points, but a `Character` can hold more than one: a pipe followed by
// a combining mark isn't equal to a pipe. So everything that looks for syntax compares bytes.

package extension String {
    /// Whether this contains the pattern, byte for byte.
    func containsBytes(of pattern: String) -> Bool {
        var text = self
        var pattern = pattern
        return text.withUTF8 { text in
            pattern.withUTF8 { memmem(text.baseAddress, text.count, $0.baseAddress, $0.count) != nil }
        }
    }

    internal var replacingNULCharacters: String {
        utf8.contains(0) ? replacing("\0", with: "\u{FFFD}") : self
    }
}

extension UInt8 {
    var endsMarkdownLine: Bool {
        self == UInt8(ascii: "\n") || self == UInt8(ascii: "\r")
    }

    var isASCIIDigit: Bool {
        (UInt8(ascii: "0") ... UInt8(ascii: "9")).contains(self)
    }

    var isASCIILetter: Bool {
        // The case of a letter is a single bit.
        (UInt8(ascii: "a") ... UInt8(ascii: "z")).contains(self | 0x20)
    }

    var isASCIIAlphanumeric: Bool {
        isASCIILetter || isASCIIDigit
    }
}
