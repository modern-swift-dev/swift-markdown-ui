package import cmark_gfm
internal import cmark_gfm_extensions
import Foundation

/// Parses Markdown with the GitHub extensions both libraries support.
package enum MarkdownCMark {
    /// Calls `body` with the parsed document, which is only valid during the call.
    ///
    /// `blockExtension` can open blocks before the other extensions do. The caller frees it.
    package static func withDocument<Result>(
        _ markdown: String,
        blockExtension: UnsafeMutablePointer<cmark_syntax_extension>? = nil,
        body: (UnsafeMutablePointer<cmark_node>) throws -> Result
    ) rethrows -> Result? {
        cmark_gfm_core_extensions_ensure_registered()

        let taskListExtension = TaskListSyntaxExtension.make()
        defer {
            if let taskListExtension {
                cmark_syntax_extension_free(cmark_get_default_mem_allocator(), taskListExtension)
            }
        }
        let escapedAtSignExtension = EscapedAtSignExtension.make(for: markdown)
        defer {
            if let escapedAtSignExtension {
                cmark_syntax_extension_free(cmark_get_default_mem_allocator(), escapedAtSignExtension)
            }
        }
        guard let parser = cmark_parser_new(CMARK_OPT_DEFAULT) else {
            return nil
        }
        defer { cmark_parser_free(parser) }

        if let blockExtension {
            cmark_parser_attach_syntax_extension(parser, blockExtension)
        }
        if let escapedAtSignExtension {
            // It must see the text before the autolink extension does.
            cmark_parser_attach_syntax_extension(parser, escapedAtSignExtension)
        }
        for name in ["autolink", "strikethrough", "tagfilter", "tasklist", "table"] {
            if let syntaxExtension = name == "tasklist" ? taskListExtension : cmark_find_syntax_extension(name) {
                cmark_parser_attach_syntax_extension(parser, syntaxExtension)
            }
        }

        let hasCaretBrackets = markdown.containsBytes(of: CaretBrackets.syntax)
        let source = hasCaretBrackets ? CaretBrackets.separating(markdown) : markdown
        cmark_parser_feed(parser, source, source.utf8.count)
        guard let document = cmark_parser_finish(parser) else {
            return nil
        }
        defer { cmark_node_free(document) }
        if escapedAtSignExtension != nil {
            EscapedAtSignExtension.restoreEscapedAtSigns(in: document)
        }
        if hasCaretBrackets {
            document.replaceStrings(containing: CaretBrackets.separated, with: CaretBrackets.joining)
        }
        limitNodes(in: document)
        return try body(document)
    }

    /// The deepest level at which a quote, list, emphasis, link or image is kept.
    ///
    /// Converting, comparing and rendering a document recurse once per level. cmark limits only
    /// lists, so a few hundred `>` characters could overflow a background thread's 512 KB stack.
    package static let maximumNestingDepth = 100

    /// The number of levels that a quote counts as, while each other block or inline is one.
    ///
    /// SwiftUI needs several times the stack for a quote that it needs for the rest, and the main thread has 1 MB on iOS.
    package static let quoteNestingLevels = 3

    /// Replaces containers nested deeper than ``maximumNestingDepth``, and nodes that the libraries have
    /// no model for, with their contents.
    private static func limitNodes(in document: UnsafeMutablePointer<cmark_node>) {
        // The levels that the ancestors of the next node take up.
        var depth = 0
        var flattenedLists: Set<UnsafeMutablePointer<cmark_node>> = []
        var next = cmark_node_first_child(document)
        while let node = next {
            var ancestor = cmark_node_parent(node)
            // Resolving the extension types parses a shallow sample, so only look them up once this deep.
            if hasNoModel(node) || (depth + nestingLevels(of: node) > maximumNestingDepth && isNestingContainer(node)) {
                if let item = ancestor, cmark_node_get_type(item) == CMARK_NODE_ITEM, let list = cmark_node_parent(item) {
                    flattenedLists.insert(list)
                }
                next = replaceWithContents(node)
            } else if let child = cmark_node_first_child(node) {
                depth += nestingLevels(of: node)
                next = child
            } else {
                next = cmark_node_next(node)
            }
            while next == nil, let parent = ancestor, parent != document {
                depth -= nestingLevels(of: parent)
                next = cmark_node_next(parent)
                ancestor = cmark_node_parent(parent)
            }
        }
        // An item can have several paragraphs now, which the HTML of a tight list would join.
        for list in flattenedLists where !MarkdownWriter.canBeTight(list.childNodes) {
            cmark_node_set_list_tight(list, 0)
        }
    }

    private static func nestingLevels(of node: UnsafeMutablePointer<cmark_node>) -> Int {
        cmark_node_get_type(node) == CMARK_NODE_BLOCK_QUOTE ? quoteNestingLevels : 1
    }

    /// Returns the node that takes the container's place: its first child, or the node after it.
    private static func replaceWithContents(_ container: UnsafeMutablePointer<cmark_node>) -> UnsafeMutablePointer<cmark_node>? {
        // Only lists can hold items, so a list is replaced with the contents of its items.
        let isList = cmark_node_get_type(container) == CMARK_NODE_LIST
        let following = cmark_node_next(container)
        var first: UnsafeMutablePointer<cmark_node>?
        while let child = cmark_node_first_child(container) {
            if isList, cmark_node_first_child(child) == nil {
                cmark_node_free(child)
                continue
            }
            guard let content = isList ? cmark_node_first_child(child) : child,
                  cmark_node_insert_before(container, content) != 0 else {
                break
            }
            first = first ?? content
        }
        cmark_node_free(container)
        return first ?? following
    }

    /// Whether this is a node of a type that the parser isn't set up to produce.
    private static func hasNoModel(_ node: UnsafeMutablePointer<cmark_node>) -> Bool {
        switch cmark_node_get_type(node) {
            case CMARK_NODE_CUSTOM_BLOCK,
                 CMARK_NODE_FOOTNOTE_DEFINITION,
                 CMARK_NODE_CUSTOM_INLINE,
                 CMARK_NODE_FOOTNOTE_REFERENCE,
                 CMARK_NODE_ATTRIBUTE:
                true
            default:
                false
        }
    }

    private static func isNestingContainer(_ node: UnsafeMutablePointer<cmark_node>) -> Bool {
        switch cmark_node_get_type(node) {
            case CMARK_NODE_BLOCK_QUOTE,
                 CMARK_NODE_LIST,
                 CMARK_NODE_EMPH,
                 CMARK_NODE_STRONG,
                 CMARK_NODE_LINK,
                 CMARK_NODE_IMAGE,
                 CMarkExtensionNodeTypes.shared.strikethrough:
                true
            default:
                false
        }
    }
}

/// Keeps a caret before a bracket as text, like in `^[text](url)`, where GitHub shows a caret and a link.
///
/// cmark has its own syntax for attributed text there, which no option turns off. So it gets the source
/// with a separator between the two.
private enum CaretBrackets {
    static let syntax = "^["
    static let separated = "^\(separator)"
    /// A character from a private use area, because cmark doesn't allow control characters in addresses.
    private static let separator: Unicode.Scalar = "\u{10FFF4}"

    static func separating(_ markdown: String) -> String {
        let separator = Array(String(separator).utf8)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(markdown.utf8.count + 64)
        for byte in markdown.utf8 {
            // A separator that the source has itself gets another one, so that joining keeps it.
            if bytes.last == UInt8(ascii: "^"), byte == UInt8(ascii: "[") || byte == separator[0] {
                bytes += separator
            }
            bytes.append(byte)
        }
        return String(bytes: bytes, encoding: .utf8) ?? markdown
    }

    static func joining(_ text: String) -> String {
        var joined = String.UnicodeScalarView()
        var previous: Unicode.Scalar?
        for scalar in text.unicodeScalars {
            if scalar != separator || previous != "^" {
                joined.append(scalar)
            }
            previous = scalar
        }
        return String(joined)
    }
}

/// Keeps e-mail addresses whose at sign is escaped, like `me\@example.com`, from becoming links.
///
/// cmark looks for e-mail addresses in the finished text, which no longer has the backslashes. So
/// this extension puts a placeholder in place of the escaped at signs until that search is done.
private enum EscapedAtSignExtension {
    private static let atSign: Unicode.Scalar = "@"
    private static let unescaped: Unicode.Scalar = "\u{1}"
    private static let escaped: Unicode.Scalar = "\u{2}"

    /// Creates the extension if the Markdown needs it.
    static func make(for markdown: String) -> UnsafeMutablePointer<cmark_syntax_extension>? {
        guard markdown.containsBytes(of: "\\@"), !markdown.unicodeScalars.contains(where: { $0 == unescaped || $0 == escaped }),
              let syntaxExtension = cmark_syntax_extension_new("markdown-escaped-at-sign") else {
            return nil
        }
        let characters = cmark_llist_append(
            cmark_get_default_mem_allocator(), nil, UnsafeMutableRawPointer(bitPattern: UInt(atSign.value))
        )
        cmark_syntax_extension_set_special_inline_chars(syntaxExtension, characters)
        // cmark handles backslashes itself, so this never sees an escaped at sign.
        cmark_syntax_extension_set_match_inline_func(syntaxExtension) { _, _, _, character, inlineParser in
            guard Unicode.Scalar(character) == EscapedAtSignExtension.atSign, let node = cmark_node_new(CMARK_NODE_TEXT) else {
                return nil
            }
            cmark_node_set_literal(node, String(EscapedAtSignExtension.unescaped))
            cmark_inline_parser_advance_offset(inlineParser)
            return node
        }
        cmark_syntax_extension_set_postprocess_func(syntaxExtension) { _, _, document in
            if let document {
                EscapedAtSignExtension.replaceText(in: document) { scalar in
                    switch scalar {
                        case EscapedAtSignExtension.atSign: EscapedAtSignExtension.escaped
                        case EscapedAtSignExtension.unescaped: EscapedAtSignExtension.atSign
                        default: scalar
                    }
                }
            }
            return nil
        }
        return syntaxExtension
    }

    static func restoreEscapedAtSigns(in document: UnsafeMutablePointer<cmark_node>) {
        replaceText(in: document) { $0 == escaped ? atSign : $0 }
    }

    private static func replaceText(
        in document: UnsafeMutablePointer<cmark_node>,
        with replacement: (Unicode.Scalar) -> Unicode.Scalar
    ) {
        guard let iterator = cmark_iter_new(document) else {
            return
        }
        defer { cmark_iter_free(iterator) }
        while cmark_iter_next(iterator) != CMARK_EVENT_DONE {
            guard let node = cmark_iter_get_node(iterator), cmark_node_get_type(node) == CMARK_NODE_TEXT else {
                continue
            }
            let text = node.literal
            var replaced = String.UnicodeScalarView()
            replaced.append(contentsOf: text.unicodeScalars.lazy.map(replacement))
            if String(replaced) != text {
                cmark_node_set_literal(node, String(replaced))
            }
        }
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
