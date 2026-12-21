package import cmark_gfm
internal import cmark_gfm_extensions
import Foundation

/// Parses Markdown with the GitHub extensions both libraries support.
package enum MarkdownCMark {
    /// Calls `body` with the parsed document, which is only valid during the call.
    package static func withDocument<Result>(
        _ markdown: String,
        body: (UnsafeMutablePointer<cmark_node>) throws -> Result
    ) rethrows -> Result? {
        cmark_gfm_core_extensions_ensure_registered()

        let taskListExtension = TaskListSyntaxExtension.make()
        defer {
            if let taskListExtension {
                cmark_syntax_extension_free(cmark_get_default_mem_allocator(), taskListExtension)
            }
        }
        guard let parser = cmark_parser_new(CMARK_OPT_DEFAULT) else {
            return nil
        }
        defer { cmark_parser_free(parser) }

        for name in ["autolink", "strikethrough", "tagfilter", "tasklist", "table"] {
            if let syntaxExtension = name == "tasklist" ? taskListExtension : cmark_find_syntax_extension(name) {
                cmark_parser_attach_syntax_extension(parser, syntaxExtension)
            }
        }

        cmark_parser_feed(parser, markdown, markdown.utf8.count)
        guard let document = cmark_parser_finish(parser) else {
            return nil
        }
        defer { cmark_node_free(document) }
        return try body(document)
    }
}

/// Corrects cmark's task opener, which scans the whole line instead of the
/// current item content and therefore misses markers inside blockquotes.
private enum TaskListSyntaxExtension {
    static func make() -> UnsafeMutablePointer<cmark_syntax_extension>? {
        guard let canonical = cmark_find_syntax_extension("tasklist"),
              let syntaxExtension = cmark_syntax_extension_new("markdown-tasklist") else {
            return nil
        }
        // The registry owns the canonical extension. This local extension only
        // borrows it; recognized nodes use its existing continuation/render hooks.
        cmark_syntax_extension_set_private(syntaxExtension, canonical, nil)
        cmark_syntax_extension_set_open_block_func(syntaxExtension) { syntaxExtension, indented, parser, parent, input, length in
            guard indented == 0, let syntaxExtension, let parser, let parent, let input,
                  cmark_node_get_type(parent) == CMARK_NODE_ITEM,
                  cmark_node_first_child(parent) == nil else {
                return nil
            }
            let start = Int(cmark_parser_get_first_nonspace(parser))
            let offset = Int(cmark_parser_get_offset(parser))
            guard start >= offset, start >= 0, start <= Int(length) - 4,
                  input[start] == 0x5B, input[start + 2] == 0x5D,
                  TaskListSyntaxExtension.isWhitespace(input[start + 3]) else {
                return nil
            }
            let marker = input[start + 1]
            guard marker == 0x20 || marker == 0x78 || marker == 0x58,
                  let canonical = cmark_syntax_extension_get_private(syntaxExtension)?
                  .assumingMemoryBound(to: cmark_syntax_extension.self) else {
                return nil
            }
            cmark_node_set_syntax_extension(parent, canonical)
            cmark_gfm_extensions_set_tasklist_item_checked(parent, marker != 0x20)
            cmark_parser_advance_offset(
                parser, UnsafeRawPointer(input).assumingMemoryBound(to: CChar.self),
                Int32(start - offset + 3), 0
            )
            return nil
        }
        return syntaxExtension
    }

    private static func isWhitespace(_ byte: UInt8) -> Bool {
        switch byte {
            case 0x09 ... 0x0D,
                 0x20:
                true
            default:
                false
        }
    }
}

/// The node types cmark's extensions register at run time.
///
/// `cmark_gfm_extensions` doesn't declare them in its public headers. Looking them up by symbol
/// name fails in archived apps, whose symbols are stripped, so they are read from parsed nodes.
package struct CMarkExtensionNodeTypes: Sendable {
    package let table: cmark_node_type
    package let tableRow: cmark_node_type
    package let tableCell: cmark_node_type
    package let strikethrough: cmark_node_type

    package static let shared: Self = {
        let types = MarkdownCMark.withDocument("| a |\n| - |\n\n~~b~~\n") { document -> Self? in
            guard let table = cmark_node_first_child(document),
                  let row = cmark_node_first_child(table),
                  let cell = cmark_node_first_child(row),
                  let paragraph = cmark_node_next(table),
                  let strikethrough = cmark_node_first_child(paragraph) else {
                return nil
            }
            return Self(
                table: cmark_node_get_type(table),
                tableRow: cmark_node_get_type(row),
                tableCell: cmark_node_get_type(cell),
                strikethrough: cmark_node_get_type(strikethrough)
            )
        }
        guard let types = types.flatMap(\.self) else {
            preconditionFailure("cmark did not parse a table and strikethrough with its own extensions.")
        }
        return types
    }()
}
