import Foundation

#if os(iOS) || os(visionOS)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

#if os(iOS) || os(visionOS) || canImport(AppKit)
    /// Edits that add, remove, split or join blocks.
    extension MarkdownEditingSession {
        func handleReturn(in unit: ProjectionUnit, replacing range: NSRange) -> Bool {
            let effectiveRange: NSRange = if range.length == 0,
                                             range.location == unit.projectionRange.upperBound {
                NSRange(location: range.location - 1, length: 0)
            } else {
                range
            }
            guard let bridge,
                  effectiveRange.location >= unit.projectionRange.location,
                  NSMaxRange(effectiveRange) <= unit.projectionRange.upperBound - 1 else {
                return false
            }
            let localRange = NSRange(
                location: effectiveRange.location - unit.projectionRange.location,
                length: effectiveRange.length
            )
            let contentLength = unit.projectionRange.length - 1
            let beforeRange = NSRange(location: unit.projectionRange.location, length: localRange.location)
            let afterRange = NSRange(
                location: NSMaxRange(effectiveRange),
                length: contentLength - NSMaxRange(localRange)
            )
            let before = MarkdownEditingEngine.trimmingTrailingBreaks(MarkdownAttributedInlineDecoder.decode(
                bridge.markdownTextStorage.attributedSubstring(from: beforeRange)
            ))
            let after = MarkdownAttributedInlineDecoder.decode(
                bridge.markdownTextStorage.attributedSubstring(from: afterRange)
            )

            if handleListReturn(path: unit.path, before: before, after: after) {
                return true
            }
            if handleBlockquoteReturn(path: unit.path, before: before, after: after) {
                return true
            }
            guard let current = leafBlock(at: unit.path), let logical = logicalPath(for: unit.path) else {
                return false
            }
            let first: MarkdownBlock
            switch current {
                case .paragraph: first = .paragraph(before)
                case let .heading(level, _): first = .heading(level: level, content: before)
                default: return false
            }
            let replacement = rewritingDocument([unit.path: [first, .paragraph(after)]])
            applyStructuralReplacement(replacement, selection: MarkdownLogicalSelection(path: siblingPath(logical, offset: 1)))
            return true
        }

        func handleListReturn(
            path: EditorNodePath,
            before: [MarkdownInline],
            after: [MarkdownInline]
        ) -> Bool {
            guard path.components.count >= 3,
                  case let .listItem(itemIndex) = path.components[path.components.count - 2],
                  case let .itemBlock(itemBlockIndex) = path.components.last,
                  itemBlockIndex == 0 else {
                return false
            }
            let listPath = EditorNodePath(Array(path.components.dropLast(2)))
            guard case var .list(list)? = blockAtPath(listPath), list.items.indices.contains(itemIndex),
                  let logicalList = logicalPath(for: listPath) else {
                return false
            }
            if before.isEmpty, after.isEmpty, list.items[itemIndex].blocks.count == 1 {
                if case .listItemBlock = logicalList {
                    let result = MarkdownEditingEngine.apply(.outdent, to: document, selection: MarkdownLogicalSelection(path: .listItemBlock(list: logicalList, item: itemIndex, block: 0)))
                    if result.document != document {
                        applyStructuralReplacement(result.document, selection: result.selection); return true
                    }
                }
                let precedingItems = Array(list.items[..<itemIndex])
                let followingItems = Array(list.items[(itemIndex + 1)...])
                var blocks: [MarkdownBlock] = []
                if !precedingItems.isEmpty {
                    var precedingList = list
                    precedingList.items = precedingItems
                    blocks.append(.list(precedingList))
                }
                let paragraphOffset = blocks.count
                blocks.append(.paragraph([]))
                if !followingItems.isEmpty {
                    var followingList = list
                    followingList.items = followingItems
                    if case let .ordered(start) = list.kind {
                        followingList.kind = .ordered(start: start + itemIndex + 1)
                    }
                    blocks.append(.list(followingList))
                }
                let replacement = rewritingDocument([listPath: blocks])
                applyStructuralReplacement(replacement, selection: MarkdownLogicalSelection(path: siblingPath(logicalList, offset: paragraphOffset)))
                return true
            }
            let remaining = Array(list.items[itemIndex].blocks.dropFirst())
            list.items[itemIndex].blocks = [.paragraph(before)]
            var taskState: MarkdownTaskState? = list.items[itemIndex].taskState == nil ? nil : .unchecked
            if before.isEmpty {
                // Return at the start adds an empty item above; the check stays with the text.
                swap(&taskState, &list.items[itemIndex].taskState)
            }
            list.items.insert(MarkdownListItem(taskState: taskState, blocks: [.paragraph(after)] + remaining), at: itemIndex + 1)
            guard let replacement = replacingBlock(at: listPath, with: .list(list)) else {
                return false
            }
            applyStructuralReplacement(replacement, selection: MarkdownLogicalSelection(path: .listItemBlock(list: logicalList, item: itemIndex + 1, block: 0)))
            return true
        }

        func siblingPath(_ path: MarkdownLogicalPath, offset: Int) -> MarkdownLogicalPath {
            switch path {
                case let .block(index): .block(index + offset)
                case let .blockquote(parent, child): .blockquote(parent: parent, child: child + offset)
                case let .listItemBlock(list, item, block): .listItemBlock(list: list, item: item, block: block + offset)
                case .tableCell: path
            }
        }

        func handleBlockquoteReturn(path: EditorNodePath, before: [MarkdownInline], after: [MarkdownInline]) -> Bool {
            guard case let .blockquoteBlock(childIndex)? = path.components.last else {
                return false
            }
            let quotePath = EditorNodePath(Array(path.components.dropLast()))
            guard case var .blockquote(children)? = blockAtPath(quotePath), children.indices.contains(childIndex),
                  let logicalQuote = logicalPath(for: quotePath) else {
                return false
            }
            let first: MarkdownBlock
            switch children[childIndex] {
                case .paragraph: first = .paragraph(before)
                case let .heading(level, _): first = .heading(level: level, content: before)
                default: return false
            }
            children.replaceSubrange(childIndex ... childIndex, with: [first, .paragraph(after)])
            guard let replacement = replacingBlock(at: quotePath, with: .blockquote(children)) else {
                return false
            }
            applyStructuralReplacement(replacement, selection: MarkdownLogicalSelection(path: .blockquote(parent: logicalQuote, child: childIndex + 1)))
            return true
        }

        func handleBackwardBoundaryDeletion(after unit: ProjectionUnit) -> Bool {
            guard let next = projection.index.unit(after: unit.path) else {
                return false
            }
            if handleTopLevelJoin(first: unit.path, second: next.path) {
                return true
            }
            if handleListToTopLevelJoin(first: unit.path, second: next.path) {
                return true
            }
            return handleListItemJoin(first: unit.path, second: next.path)
        }

        func handleTopLevelJoin(first: EditorNodePath, second: EditorNodePath) -> Bool {
            guard first.components.count == 1,
                  second.components.count == 1,
                  case let .block(firstIndex) = first.components[0],
                  case let .block(secondIndex) = second.components[0],
                  secondIndex == firstIndex + 1,
                  document.blocks.indices.contains(secondIndex),
                  let firstContent = inlineContent(of: document.blocks[firstIndex]),
                  let secondContent = inlineContent(of: document.blocks[secondIndex]) else {
                return false
            }
            let joined: MarkdownBlock = switch document.blocks[firstIndex] {
                case let .heading(level, _): .heading(level: level, content: firstContent + secondContent)
                default: .paragraph(firstContent + secondContent)
            }
            var replacement = document
            replacement.blocks.replaceSubrange(firstIndex ... secondIndex, with: [joined])
            applyStructuralReplacement(
                replacement,
                selection: MarkdownLogicalSelection(
                    path: .block(firstIndex),
                    utf16Offset: plainTextLength(firstContent)
                )
            )
            return true
        }

        func handleListToTopLevelJoin(first: EditorNodePath, second: EditorNodePath) -> Bool {
            guard first.components.count == 3,
                  second.components.count == 1,
                  case let .block(firstBlockIndex) = first.components[0],
                  case let .block(secondBlockIndex) = second.components[0],
                  secondBlockIndex == firstBlockIndex + 1,
                  case let .listItem(itemIndex) = first.components[1],
                  case let .itemBlock(itemBlockIndex) = first.components[2],
                  document.blocks.indices.contains(secondBlockIndex),
                  case var .list(list) = document.blocks[firstBlockIndex],
                  itemIndex == list.items.indices.last,
                  itemBlockIndex == list.items[itemIndex].blocks.indices.last,
                  let firstContent = inlineContent(of: list.items[itemIndex].blocks[itemBlockIndex]),
                  let secondContent = inlineContent(of: document.blocks[secondBlockIndex]) else {
                return false
            }
            let caretOffset = plainTextLength(firstContent)
            let joined: MarkdownBlock = switch list.items[itemIndex].blocks[itemBlockIndex] {
                case let .heading(level, _): .heading(level: level, content: firstContent + secondContent)
                default: .paragraph(firstContent + secondContent)
            }
            list.items[itemIndex].blocks[itemBlockIndex] = joined
            var replacement = document
            replacement.blocks[firstBlockIndex] = .list(list)
            replacement.blocks.remove(at: secondBlockIndex)
            applyStructuralReplacement(
                replacement,
                selection: MarkdownLogicalSelection(
                    path: .listItemBlock(
                        list: .block(firstBlockIndex),
                        item: itemIndex,
                        block: itemBlockIndex
                    ),
                    utf16Offset: caretOffset
                )
            )
            return true
        }

        func handleListItemJoin(first: EditorNodePath, second: EditorNodePath) -> Bool {
            guard first.components.count >= 3, second.components.count == first.components.count,
                  Array(first.components.dropLast(2)) == Array(second.components.dropLast(2)),
                  case let .listItem(firstItem) = first.components[first.components.count - 2],
                  case let .listItem(secondItem) = second.components[second.components.count - 2],
                  secondItem == firstItem + 1,
                  case .itemBlock(0) = first.components.last, case .itemBlock(0) = second.components.last else {
                return false
            }
            let listPath = EditorNodePath(Array(first.components.dropLast(2)))
            guard case var .list(list)? = blockAtPath(listPath), list.items.indices.contains(secondItem),
                  case let .paragraph(firstContent) = list.items[firstItem].blocks.first,
                  case let .paragraph(secondContent) = list.items[secondItem].blocks.first,
                  let logicalList = logicalPath(for: listPath) else {
                return false
            }
            list.items[firstItem].blocks[0] = .paragraph(firstContent + secondContent)
            list.items[firstItem].blocks.append(contentsOf: list.items[secondItem].blocks.dropFirst())
            list.items.remove(at: secondItem)
            guard let replacement = replacingBlock(at: listPath, with: .list(list)) else {
                return false
            }
            applyStructuralReplacement(replacement, selection: MarkdownLogicalSelection(path: .listItemBlock(list: logicalList, item: firstItem, block: 0), utf16Offset: plainTextLength(firstContent)))
            return true
        }

        func inlineContent(of block: MarkdownBlock) -> [MarkdownInline]? {
            switch block {
                case let .paragraph(content),
                     let .heading(_, content): content
                default: nil
            }
        }

        func plainTextLength(_ inlines: [MarkdownInline]) -> Int {
            inlines.reduce(into: 0) { length, inline in
                switch inline {
                    case let .text(value),
                         let .code(value),
                         let .html(value):
                        length += value.utf16.count
                    case .softBreak,
                         .lineBreak,
                         .image:
                        length += 1
                    case let .emphasis(children),
                         let .strong(children),
                         let .strikethrough(children),
                         let .link(_, _, children):
                        length += plainTextLength(children)
                }
            }
        }

        func applyStructuralReplacement(
            _ replacement: MarkdownDocument,
            selection: MarkdownLogicalSelection
        ) {
            applyStructuralReplacement(replacement) { [self] in
                projectionRange(for: selection) ?? NSRange(location: 0, length: 0)
            }
        }

        /// Applies a structural edit, resolving the selection against the refreshed projection.
        func applyStructuralReplacement(
            _ replacement: MarkdownDocument,
            selectedRange: () -> NSRange
        ) {
            guard bridge != nil else {
                return
            }
            commit(replacement, selectedRanges: [selectedRange()])
        }

        /// Applies the atomic-block rule to an edit that starts in `unit` and ends within it.
        ///
        /// Tables, horizontal rules and HTML blocks are atomic: an edit removes the whole
        /// block or leaves it unchanged, and their text is never decoded as inline content.
        /// Only an edit strictly inside an HTML block's text changes it, as HTML text.
        /// Returns whether the edit was handled, so the platform must not apply it.
        func handleAtomicBlockEdit(in range: NSRange, with replacement: String, startingIn unit: ProjectionUnit) -> Bool {
            let contentEnd = unit.projectionRange.upperBound - 1
            // Text typed after an atomic block, or at the end of a document ending with one, starts a paragraph.
            if !replacement.isEmpty, startsParagraphAfter(range, unit) {
                return insertParagraph(replacement, after: unit)
            }
            // Text typed, or Return pressed, at the start of a table or rule line starts a paragraph before it.
            if !replacement.isEmpty, isAtStartOfTableOrRule(range, unit) {
                return insertBlocks([.paragraph(replacement == "\n" ? [] : [.text(replacement)])], before: unit)
            }
            // Deleting the line break next to an atomic block selects the block, so a second press removes it.
            if replacement.isEmpty, range.length == 1, range.location == contentEnd,
               let next = projection.index.unit(after: unit.path),
               unit.kind.isAtomic || next.kind.isAtomic, let bridge {
                let deletesForward = bridge.markdownSelectedRanges == [NSRange(location: range.location, length: 0)]
                let (toward, away) = deletesForward ? (next, unit) : (unit, next)
                let block = toward.kind.isAtomic ? toward : away
                bridge.markdownSelectedRanges = [
                    NSRange(location: block.projectionRange.location, length: block.projectionRange.length - 1)
                ]
                return true
            }
            guard unit.kind.isAtomic else {
                return false
            }
            if covers(range, unit) {
                replaceProjectedRange(range, with: attributedInsertion(replacement))
                return true
            }
            return unit.kind != .htmlBlock
        }

        /// Applies the code-block rule to an edit at a code block's edge.
        ///
        /// A code block is a text container: its content is plain text, and edits at its
        /// edges never change its kind. Deleting the line break between a code block and
        /// an empty paragraph or heading removes that block; with any other neighbour the
        /// caret moves across the edge. Return on an empty last line leaves the block and
        /// starts a paragraph after it. Returns whether the edit was handled.
        func handleCodeBlockEdgeEdit(in range: NSRange, with replacement: String, startingIn unit: ProjectionUnit) -> Bool {
            guard let bridge else {
                return false
            }
            let contentEnd = unit.projectionRange.upperBound - 1
            if replacement == "\n", range.length == 0, unit.kind == .codeBlock,
               range.location >= unit.projectionRange.location, range.location <= contentEnd,
               case let .codeBlock(info, content)? = leafBlock(at: unit.path) {
                let text = bridge.markdownTextStorage.string as NSString
                let before = text.substring(with: NSRange(
                    location: unit.projectionRange.location,
                    length: range.location - unit.projectionRange.location
                ))
                let after = text.substring(with: NSRange(location: range.location, length: contentEnd - range.location))
                guard before.hasSuffix("\n"), after.isEmpty || after == "\n" else {
                    return false
                }
                let kept = MarkdownBlock.codeBlock(info: info, content: content.isEmpty ? content : before)
                guard let logical = logicalPath(for: unit.path) else {
                    return false
                }
                applyStructuralReplacement(
                    rewritingDocument([unit.path: [kept, .paragraph([])]]),
                    selection: MarkdownLogicalSelection(path: siblingPath(logical, offset: 1))
                )
                return true
            }
            guard replacement.isEmpty, range.length == 1, range.location == contentEnd,
                  let next = projection.index.unit(after: unit.path),
                  unit.kind == .codeBlock || next.kind == .codeBlock else {
                return false
            }
            if let empty = [unit, next].first(where: { $0.kind != .codeBlock && $0.projectionRange.length == 1 }) {
                let caret = empty.path == unit.path ? unit.projectionRange.location : range.location
                applyStructuralReplacement(rewritingDocument([empty.path: []])) {
                    NSRange(location: caret, length: 0)
                }
                return true
            }
            let deletesForward = bridge.markdownSelectedRanges == [NSRange(location: range.location, length: 0)]
            bridge.markdownSelectedRanges = [NSRange(location: deletesForward ? NSMaxRange(range) : range.location, length: 0)]
            return true
        }

        /// Whether a range includes all of a leaf's content, so an edit replaces the leaf as a whole.
        func covers(_ range: NSRange, _ unit: ProjectionUnit) -> Bool {
            range.location <= unit.projectionRange.location
                && NSMaxRange(range) >= unit.projectionRange.upperBound - 1
        }

        /// Inserts a paragraph holding typed text, or an empty one for Return, after a leaf.
        func insertParagraph(_ insertion: String, after unit: ProjectionUnit) -> Bool {
            guard let block = leafBlock(at: unit.path), let logical = logicalPath(for: unit.path) else {
                return false
            }
            let content: [MarkdownInline] = insertion == "\n" ? [] : [.text(insertion)]
            applyStructuralReplacement(
                rewritingDocument([unit.path: [block, .paragraph(content)]]),
                selection: MarkdownLogicalSelection(
                    path: siblingPath(logical, offset: 1),
                    utf16Offset: plainTextLength(content)
                )
            )
            return true
        }

        /// Whether a range is a caret where typed text starts a paragraph after an atomic block: right
        /// after a table or rule, or at the end of a document ending with an atomic block.
        func startsParagraphAfter(_ range: NSRange, _ unit: ProjectionUnit) -> Bool {
            unit.kind.isAtomic && range.length == 0
                && (range.location == projection.index.projectionUTF16Length
                    || (unit.kind != .htmlBlock && range.location == unit.projectionRange.upperBound - 1))
        }

        /// Whether a range is a caret at the start of a table or rule line, where edits go before the block.
        func isAtStartOfTableOrRule(_ range: NSRange, _ unit: ProjectionUnit) -> Bool {
            unit.kind.isAtomic && unit.kind != .htmlBlock && range.length == 0
                && range.location == unit.projectionRange.location
        }

        /// Inserts blocks before a table or rule, with the caret at the end of the last block's text,
        /// or at the start of the table or rule when the last block has no inline text.
        func insertBlocks(_ blocks: [MarkdownBlock], before unit: ProjectionUnit) -> Bool {
            guard let last = blocks.last, let block = leafBlock(at: unit.path), let logical = logicalPath(for: unit.path) else {
                return false
            }
            let selection = if let content = inlineContent(of: last) {
                MarkdownLogicalSelection(path: siblingPath(logical, offset: blocks.count - 1), utf16Offset: plainTextLength(content))
            } else {
                MarkdownLogicalSelection(path: siblingPath(logical, offset: blocks.count))
            }
            applyStructuralReplacement(rewritingDocument([unit.path: blocks + [block]]), selection: selection)
            return true
        }

        func replacementUnits(in range: NSRange) -> [ProjectionUnit] {
            var units = selectedUnits(in: range)
            if range.length > 0, let last = units.last, NSMaxRange(range) == last.projectionRange.upperBound,
               let next = projection.index.unit(atProjectionUTF16Offset: NSMaxRange(range)), next.path != last.path {
                units.append(next)
            }
            return units
        }

        /// Replaces a projected selection without guessing a single leaf from the resulting caret.
        @discardableResult func replaceProjectedRange(_ range: NSRange, with insertion: NSAttributedString) -> Bool {
            // Atomic blocks the range covers are replaced; the others stay unchanged.
            let touchedUnits = replacementUnits(in: range)
            let units = touchedUnits.filter { !$0.kind.isAtomic || covers(range, $0) }
            if units.isEmpty, !touchedUnits.isEmpty {
                return true
            }
            guard let bridge, let first = units.first,
                  let last = units.last, let firstBlock = leafBlock(at: first.path) else {
                return false
            }
            let firstStart = first.projectionRange.location
            let firstEnd = max(firstStart, first.projectionRange.upperBound - 1)
            let lastStart = last.projectionRange.location
            let lastEnd = max(lastStart, last.projectionRange.upperBound - 1)
            let beforeEnd = min(max(range.location, firstStart), firstEnd)
            let afterStart = min(max(NSMaxRange(range), lastStart), lastEnd)
            let before = bridge.markdownTextStorage.attributedSubstring(from: NSRange(location: firstStart, length: beforeEnd - firstStart))
            let after = bridge.markdownTextStorage.attributedSubstring(from: NSRange(location: afterStart, length: lastEnd - afterStart))
            let joined = NSMutableAttributedString(attributedString: before)
            joined.append(insertion)
            joined.append(after)
            if first.path != last.path, first.kind == .codeBlock || last.kind == .codeBlock,
               let lastBlock = leafBlock(at: last.path), let logical = logicalPath(for: first.path) {
                // A code block's text never merges with a neighbouring block's text.
                let leading = NSMutableAttributedString(attributedString: before)
                leading.append(insertion)
                var blocks: [MarkdownBlock] = []
                if first.kind.isAtomic {
                    if leading.length > 0 {
                        blocks.append(.paragraph(MarkdownAttributedInlineDecoder.decode(leading)))
                    }
                } else if let block = replacingRichContent(in: firstBlock, with: leading) {
                    blocks.append(block)
                }
                if !last.kind.isAtomic, let block = replacingRichContent(in: lastBlock, with: after) {
                    blocks.append(block)
                }
                var replacements = Dictionary(uniqueKeysWithValues: units.map { ($0.path, [MarkdownBlock]()) })
                replacements[first.path] = blocks
                applyStructuralReplacement(
                    rewritingDocument(replacements),
                    selection: MarkdownLogicalSelection(path: logical, utf16Offset: leading.length)
                )
                return true
            }
            if insertion.string == "\n", first.kind != .codeBlock {
                let leading = MarkdownAttributedInlineDecoder.decode(before)
                let trailing = MarkdownAttributedInlineDecoder.decode(after)
                let firstReplacement = replacingInlineContent(of: firstBlock, with: leading)
                let leadingBlock = inlineContent(of: firstReplacement) == nil ? MarkdownBlock.paragraph(leading) : firstReplacement
                var replacements = Dictionary(uniqueKeysWithValues: units.map { ($0.path, [MarkdownBlock]()) })
                replacements[first.path] = [leadingBlock, .paragraph(trailing)]
                guard let logical = logicalPath(for: first.path) else {
                    return false
                }
                applyStructuralReplacement(rewritingDocument(replacements), selection: MarkdownLogicalSelection(path: siblingPath(logical, offset: 1)))
                return true
            }
            if joined.length == 0, first.kind.isAtomic, last.kind.isAtomic {
                // Deleting only atomic blocks removes them without leaving an empty paragraph.
                let caret = projection.index.unit(after: last.path) == nil
                    ? max(0, first.projectionRange.location - 1)
                    : first.projectionRange.location
                applyStructuralReplacement(rewritingDocument(Dictionary(uniqueKeysWithValues: units.map { ($0.path, []) }))) {
                    NSRange(location: caret, length: 0)
                }
                return true
            }
            let content = MarkdownAttributedInlineDecoder.decode(joined)
            let block: MarkdownBlock = switch firstBlock {
                case let .heading(level, _): .heading(level: level, content: content)
                case let .codeBlock(info, _) where first.path == last.path: .codeBlock(info: info, content: joined.string)
                default: .paragraph(content)
            }
            var replacements = Dictionary(uniqueKeysWithValues: units.map { ($0.path, [MarkdownBlock]()) })
            replacements[first.path] = [block]
            let replacement = rewritingDocument(replacements)
            guard let logical = logicalPath(for: first.path) else {
                return false
            }
            applyStructuralReplacement(replacement, selection: MarkdownLogicalSelection(path: logical, utf16Offset: before.length + insertion.length))
            return true
        }
    }

    extension ProjectionUnit.Kind {
        /// Tables, horizontal rules and HTML blocks: an edit removes the whole block or leaves it unchanged.
        var isAtomic: Bool {
            switch self {
                case .table,
                     .thematicBreak,
                     .htmlBlock: true
                case .paragraph,
                     .heading,
                     .codeBlock: false
            }
        }
    }
#endif
