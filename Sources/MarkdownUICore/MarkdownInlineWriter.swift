internal import cmark_gfm
import Foundation

/// Writes the inline content of a paragraph, heading or table cell as Markdown.
///
/// The result has no indentation; ``MarkdownWriter`` adds it to each line.
struct MarkdownInlineWriter {
    /// What a line break in the content is written as.
    enum Breaks {
        case lines
        /// For content that must stay on one line.
        case spaces
    }

    static func markdown(from node: CMarkNode, style: MarkdownWriter.Style, breaks: Breaks) -> String {
        var writer = MarkdownInlineWriter(style: style, breaks: breaks)
        writer.writeChildren(of: node)
        return writer.text
    }

    private let style: MarkdownWriter.Style
    private let breaks: Breaks
    private var text = ""

    private mutating func writeChildren(of node: CMarkNode) {
        for child in node.childNodes {
            write(child)
        }
    }

    private mutating func write(_ node: CMarkNode) {
        switch cmark_node_get_type(node) {
            case CMARK_NODE_TEXT:
                writeLiteral(node.literal)
            case CMARK_NODE_SOFTBREAK:
                text += breaks == .lines ? "\n" : " "
            case CMARK_NODE_LINEBREAK:
                switch breaks {
                    // Spaces at the start of a line are dropped, with the break they stand for.
                    case .lines: text += (isAtLineStart ? .backslash : style.hardBreak).rawValue + "\n"
                    case .spaces: text += " "
                }
            case CMARK_NODE_CODE:
                writeCode(node.literal)
            case CMARK_NODE_HTML_INLINE:
                if text.last == "\n", node.literal.interruptsParagraphAsHTML {
                    // Only an indented line can start with this HTML and still continue the paragraph.
                    text += "    "
                }
                text += node.literal
            case CMARK_NODE_EMPH:
                // Emphasis alone in emphasis needs the other delimiter, because "**x**" is strong.
                let parent = cmark_node_parent(node)
                let isNested = parent.map(cmark_node_get_type) == CMARK_NODE_EMPH
                    && cmark_node_next(node) == nil && cmark_node_previous(node) == nil
                write(node, delimiter: isNested ? "_" : "*")
            case CMARK_NODE_STRONG:
                if cmark_node_parent(node).map(cmark_node_get_type) == CMARK_NODE_STRONG {
                    writeChildren(of: node)
                } else {
                    write(node, delimiter: "**")
                }
            case CMarkExtensionNodeTypes.shared.strikethrough:
                write(node, delimiter: "~~")
            case CMARK_NODE_LINK:
                if let address = node.autolinkAddress {
                    text += "<\(address)>"
                } else {
                    text += "["
                    writeChildren(of: node)
                    writeDestination(of: node)
                }
            case CMARK_NODE_IMAGE:
                text += "!["
                writeChildren(of: node)
                writeDestination(of: node)
            default:
                break
        }
    }

    private mutating func write(_ node: CMarkNode, delimiter: String) {
        text += delimiter
        writeChildren(of: node)
        text += delimiter
    }

    private var isAtLineStart: Bool {
        text.isEmpty || text.last == "\n"
    }

    private mutating func writeCode(_ code: String) {
        var used: Set<Int> = []
        var run = 0
        for character in code + " " {
            if character == "`" {
                run += 1
            } else {
                used.insert(run)
                run = 0
            }
        }
        let fence = String(repeating: "`", count: (1...).first { !used.contains($0) } ?? 1)
        // The parser strips one space from both ends, unless the code is only spaces.
        let isStripped = code.first == " " && code.last == " " && !code.allSatisfy { $0 == " " }
        let padding = code.isEmpty || code.first == "`" || code.last == "`" || isStripped ? " " : ""
        text += fence + padding + code + padding + fence
    }

    /// Writes text so that none of it is read as Markdown.
    private mutating func writeLiteral(_ literal: String) {
        // Digits at the start of a line can make a list marker with what follows.
        var startsLine = isAtLineStart
        var scalars = literal.unicodeScalars[...]
        while let scalar = scalars.popFirst() {
            let next = scalars.first
            let followsDigit = text.unicodeScalars.last.map { ("0" ... "9").contains($0) } ?? false
            let needsEscape = switch scalar {
                case "*",
                     "_",
                     "[",
                     "]",
                     "#",
                     "<",
                     ">",
                     "\\",
                     "`",
                     "~",
                     "!":
                    true
                case "&":
                    next.map { ("a" ... "z").contains($0) || ("A" ... "Z").contains($0) } ?? false
                case "-",
                     "+",
                     "=":
                    startsLine && !followsDigit
                case ".",
                     ")":
                    startsLine && followsDigit && next?.properties.isWhitespace != false
                default:
                    false
            }
            if needsEscape {
                text.unicodeScalars.append("\\")
                text.unicodeScalars.append(scalar)
            } else if scalar.value < 0x20 {
                text += "&#\(scalar.value);"
            } else {
                text.unicodeScalars.append(scalar)
            }
            startsLine = startsLine && ("0" ... "9").contains(scalar)
        }
    }

    private mutating func writeDestination(of node: CMarkNode) {
        text += "]("
        for scalar in node.url.unicodeScalars {
            switch scalar {
                case "`",
                     "<",
                     ">",
                     "\\",
                     "(",
                     ")":
                    text += "\\\(scalar)"
                case " ",
                     "\t" ... "\r":
                    text += (scalar.value < 0x10 ? "%0" : "%") + String(scalar.value, radix: 16, uppercase: true)
                default:
                    text.unicodeScalars.append(scalar)
            }
        }
        if !node.title.isEmpty {
            text += " \""
            for scalar in node.title.unicodeScalars {
                switch scalar {
                    case "`",
                         "<",
                         ">",
                         "\"",
                         "\\": text += "\\\(scalar)"
                    default: text.unicodeScalars.append(scalar)
                }
            }
            text += "\""
        }
        text += ")"
    }
}

private extension CMarkNode {
    /// The text between angle brackets when this link can be written as an autolink.
    var autolinkAddress: String? {
        guard title.isEmpty, let child = cmark_node_first_child(self),
              cmark_node_get_type(child) == CMARK_NODE_TEXT, cmark_node_next(child) == nil else {
            return nil
        }
        let address = url.hasPrefix("mailto:") ? String(url.dropFirst(7)) : url
        return url.contains(/^[A-Za-z][A-Za-z0-9.+\-]{1,31}:/) && child.literal == address ? address : nil
    }
}
