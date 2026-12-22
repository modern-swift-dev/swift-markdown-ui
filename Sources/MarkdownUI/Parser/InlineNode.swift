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
