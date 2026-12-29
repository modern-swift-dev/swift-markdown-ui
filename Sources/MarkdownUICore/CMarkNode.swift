package import cmark_gfm

package typealias CMarkNode = UnsafeMutablePointer<cmark_node>

extension CMarkNode {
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

    /// Whether this inline shows anything. Line breaks and empty text don't on their own.
    var hasInlineContent: Bool {
        switch cmark_node_get_type(self) {
            case CMARK_NODE_TEXT,
                 CMARK_NODE_CODE,
                 CMARK_NODE_HTML_INLINE:
                !literal.isEmpty
            case CMARK_NODE_LINK,
                 CMARK_NODE_IMAGE:
                true
            default:
                childNodes.contains(where: \.hasInlineContent)
        }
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

extension UInt8 {
    var endsMarkdownLine: Bool {
        self == UInt8(ascii: "\n") || self == UInt8(ascii: "\r")
    }
}
