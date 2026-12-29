import Foundation
internal import MarkdownUICore

/// A document's blocks with each heading carrying its unique GitHub-compatible identifier.
struct HeadingIdentifiers {
    let blocks: [BlockNode]
    /// The heading identifiers in document order.
    let identifiers: [String]

    init(_ blocks: [BlockNode]) {
        var slugger = HeadingSlugger()
        var identifiers: [String] = []
        self.blocks = blocks.rewrite { (block: BlockNode) -> [BlockNode] in
            guard case let .heading(level, content, existingIdentifier) = block else {
                return [block]
            }
            // The content of a block style's configuration already has the identifiers of the whole document.
            let identifier = existingIdentifier ?? slugger.identifier(for: content.renderHeadingText())
            identifiers.append(identifier)
            return [.heading(level: level, content: content, identifier: identifier)]
        }
        self.identifiers = identifiers
    }

    /// The index of the top-level block that is or contains a heading.
    func blockIndex(ofHeading identifier: String) -> Int? {
        self.blocks.firstIndex { [$0].containsHeading(identifier) }
    }
}

private extension [BlockNode] {
    func containsHeading(_ identifier: String) -> Bool {
        self.contains { block in
            if case .heading(_, _, identifier) = block {
                return true
            }
            return block.children.containsHeading(identifier)
        }
    }
}

/// Retains the identified blocks for one mounted Markdown view while its blocks are unchanged.
@MainActor final class HeadingIdentifierCache {
    private var last: (blocks: [BlockNode], headings: HeadingIdentifiers)?

    func headings(in blocks: [BlockNode]) -> HeadingIdentifiers {
        if let last = self.last, last.blocks == blocks {
            return last.headings
        }
        let headings = HeadingIdentifiers(blocks)
        self.last = (blocks, headings)
        return headings
    }
}
