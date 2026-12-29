import Foundation

enum InlineNode: Hashable, Sendable {
    case text(String)
    case softBreak
    case lineBreak
    case code(String)
    case html(String)
    case emphasis(children: [InlineNode])
    case strong(children: [InlineNode])
    case strikethrough(children: [InlineNode])
    case link(destination: String, title: String = "", children: [InlineNode])
    case image(source: String, title: String = "", children: [InlineNode])
}

extension InlineNode {
    /// Compares strings byte for byte, so that the caches and SwiftUI see every change to a source.
    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
            case (.softBreak, .softBreak),
                 (.lineBreak, .lineBreak):
                true
            case let (.text(lhs), .text(rhs)),
                 let (.code(lhs), .code(rhs)),
                 let (.html(lhs), .html(rhs)):
                ByteExactString(lhs) == ByteExactString(rhs)
            case let (.emphasis(lhs), .emphasis(rhs)),
                 let (.strong(lhs), .strong(rhs)),
                 let (.strikethrough(lhs), .strikethrough(rhs)):
                lhs == rhs
            case let (.link(lhsDestination, lhsTitle, lhsChildren), .link(rhsDestination, rhsTitle, rhsChildren)):
                ByteExactString(lhsDestination) == ByteExactString(rhsDestination)
                    && ByteExactString(lhsTitle) == ByteExactString(rhsTitle) && lhsChildren == rhsChildren
            case let (.image(lhsSource, lhsTitle, lhsChildren), .image(rhsSource, rhsTitle, rhsChildren)):
                ByteExactString(lhsSource) == ByteExactString(rhsSource)
                    && ByteExactString(lhsTitle) == ByteExactString(rhsTitle) && lhsChildren == rhsChildren
            case (.text, _),
                 (.softBreak, _),
                 (.lineBreak, _),
                 (.code, _),
                 (.html, _),
                 (.emphasis, _),
                 (.strong, _),
                 (.strikethrough, _),
                 (.link, _),
                 (.image, _):
                false
        }
    }

    var children: [InlineNode] {
        get {
            switch self {
                case let .emphasis(children):
                    children
                case let .strong(children):
                    children
                case let .strikethrough(children):
                    children
                case let .link(_, _, children):
                    children
                case let .image(_, _, children):
                    children
                default:
                    []
            }
        }

        set {
            switch self {
                case .emphasis:
                    self = .emphasis(children: newValue)
                case .strong:
                    self = .strong(children: newValue)
                case .strikethrough:
                    self = .strikethrough(children: newValue)
                case let .link(destination, title, _):
                    self = .link(destination: destination, title: title, children: newValue)
                case let .image(source, title, _):
                    self = .image(source: source, title: title, children: newValue)
                default:
                    break
            }
        }
    }
}
