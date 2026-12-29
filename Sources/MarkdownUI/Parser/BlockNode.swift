import Foundation

enum BlockNode: Hashable, Sendable {
    case blockquote(children: [BlockNode])
    case bulletedList(isTight: Bool, items: [RawListItem])
    case numberedList(isTight: Bool, start: Int, items: [RawListItem])
    case taskList(isTight: Bool, items: [RawTaskListItem])
    case codeBlock(fenceInfo: String?, content: String)
    case htmlBlock(content: String)
    case paragraph(content: [InlineNode])
    /// `identifier` is the heading's anchor in its document, assigned before rendering.
    case heading(level: Int, content: [InlineNode], identifier: String? = nil)
    case table(columnAlignments: [RawTableColumnAlignment], rows: [RawTableRow])
    case thematicBreak
}

extension BlockNode {
    /// Compares strings byte for byte, so that the caches and SwiftUI see every change to a source.
    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
            case (.thematicBreak, .thematicBreak):
                true
            case let (.blockquote(lhs), .blockquote(rhs)):
                lhs == rhs
            case let (.bulletedList(lhsIsTight, lhsItems), .bulletedList(rhsIsTight, rhsItems)):
                lhsIsTight == rhsIsTight && lhsItems == rhsItems
            case let (.numberedList(lhsIsTight, lhsStart, lhsItems), .numberedList(rhsIsTight, rhsStart, rhsItems)):
                lhsIsTight == rhsIsTight && lhsStart == rhsStart && lhsItems == rhsItems
            case let (.taskList(lhsIsTight, lhsItems), .taskList(rhsIsTight, rhsItems)):
                lhsIsTight == rhsIsTight && lhsItems == rhsItems
            case let (.codeBlock(lhsFenceInfo, lhsContent), .codeBlock(rhsFenceInfo, rhsContent)):
                lhsFenceInfo.map(ByteExactString.init) == rhsFenceInfo.map(ByteExactString.init)
                    && ByteExactString(lhsContent) == ByteExactString(rhsContent)
            case let (.htmlBlock(lhs), .htmlBlock(rhs)):
                ByteExactString(lhs) == ByteExactString(rhs)
            case let (.paragraph(lhs), .paragraph(rhs)):
                lhs == rhs
            case let (.heading(lhsLevel, lhsContent, lhsIdentifier), .heading(rhsLevel, rhsContent, rhsIdentifier)):
                lhsLevel == rhsLevel && lhsContent == rhsContent
                    && lhsIdentifier.map(ByteExactString.init) == rhsIdentifier.map(ByteExactString.init)
            case let (.table(lhsAlignments, lhsRows), .table(rhsAlignments, rhsRows)):
                lhsAlignments == rhsAlignments && lhsRows == rhsRows
            case (.blockquote, _),
                 (.bulletedList, _),
                 (.numberedList, _),
                 (.taskList, _),
                 (.codeBlock, _),
                 (.htmlBlock, _),
                 (.paragraph, _),
                 (.heading, _),
                 (.table, _),
                 (.thematicBreak, _):
                false
        }
    }

    var children: [BlockNode] {
        switch self {
            case let .blockquote(children):
                children
            case let .bulletedList(_, items):
                items.map(\.children).flatMap(\.self)
            case let .numberedList(_, _, items):
                items.map(\.children).flatMap(\.self)
            case let .taskList(_, items):
                items.map(\.children).flatMap(\.self)
            default:
                []
        }
    }

    var isParagraph: Bool {
        guard case .paragraph = self else {
            return false
        }
        return true
    }
}

struct RawListItem: Hashable, Sendable {
    let children: [BlockNode]
    let isCompleted: Bool?

    init(children: [BlockNode], isCompleted: Bool? = nil) {
        self.children = children
        self.isCompleted = isCompleted
    }
}

struct RawTaskListItem: Hashable, Sendable {
    let isCompleted: Bool
    let children: [BlockNode]
}

enum RawTableColumnAlignment: Character {
    case none = "\0"
    case left = "l"
    case center = "c"
    case right = "r"
}

struct RawTableRow: Hashable, Sendable {
    let cells: [RawTableCell]
}

struct RawTableCell: Hashable, Sendable {
    let content: [InlineNode]
}
