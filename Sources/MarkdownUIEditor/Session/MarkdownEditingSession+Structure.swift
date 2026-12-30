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

            if handleListReturn(path: unit.path, before: before, after: after, replacesText: range.length > 0) {
                return true
            }
            if handleBlockquoteReturn(path: unit.path, before: before, after: after) {
                return true
            }
            guard let current = leafBlock(at: unit.path), let logical = logicalPath(for: unit.path),
                  let lines = MarkdownEditingEngine.split(current, before: before, after: after) else {
                return false
            }
            let replacement = rewritingDocument([unit.path: [lines.first, lines.second]])
            applyStructuralReplacement(replacement, selection: MarkdownLogicalSelection(path: siblingPath(logical, offset: 1)))
            return true
        }

        func handleListReturn(
            path: EditorNodePath,
            before: [MarkdownInline],
            after: [MarkdownInline],
            replacesText: Bool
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
            if before.isEmpty, after.isEmpty, !replacesText, list.items[itemIndex].blocks.count == 1 {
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
                    followingList.kind = list.kind.starting(atItem: itemIndex + 1)
                    blocks.append(.list(followingList))
                }
                let replacement = rewritingDocument([listPath: blocks])
                applyStructuralReplacement(replacement, selection: MarkdownLogicalSelection(path: siblingPath(logicalList, offset: paragraphOffset)))
                return true
            }
            guard let lines = MarkdownEditingEngine.split(list.items[itemIndex].blocks[0], before: before, after: after) else {
                return false
            }
            let remaining = Array(list.items[itemIndex].blocks.dropFirst())
            list.items[itemIndex].blocks = [lines.first]
            var taskState: MarkdownTaskState? = list.items[itemIndex].taskState == nil ? nil : .unchecked
            if before.isEmpty {
                // Return at the start adds an empty item above; the check stays with the text.
                swap(&taskState, &list.items[itemIndex].taskState)
            }
            list.items.insert(MarkdownListItem(taskState: taskState, blocks: [lines.second] + remaining), at: itemIndex + 1)
            applyStructuralReplacement(rewritingDocument([listPath: [.list(list)]]), selection: MarkdownLogicalSelection(path: .listItemBlock(list: logicalList, item: itemIndex + 1, block: 0)))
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
                  let logicalQuote = logicalPath(for: quotePath),
                  let lines = MarkdownEditingEngine.split(children[childIndex], before: before, after: after) else {
                return false
            }
            children.replaceSubrange(childIndex ... childIndex, with: [lines.first, lines.second])
            guard let replacement = replacingBlock(at: quotePath, with: .blockquote(children)) else {
                return false
            }
            applyStructuralReplacement(replacement, selection: MarkdownLogicalSelection(path: .blockquote(parent: logicalQuote, child: childIndex + 1)))
            return true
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
        func resolveAtomicBlockEdit(in range: NSRange, with replacement: String, startingIn unit: ProjectionUnit) -> EditResolution {
            let contentEnd = unit.projectionRange.upperBound - 1
            // Text typed after an atomic block, or at the end of a document ending with one, starts a paragraph.
            if !replacement.isEmpty, startsParagraphAfter(range, unit) {
                return insertParagraph(replacement, after: unit) ? handledEdit : .native
            }
            // Text typed, or Return pressed, at the start of a table or rule line starts a paragraph before it.
            if !replacement.isEmpty, isAtStartOfTableOrRule(range, unit) {
                return insertBlocks([.paragraph(replacement == "\n" ? [] : [.text(replacement)])], before: unit) ? handledEdit : .native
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
                return handledEdit
            }
            guard unit.kind.isAtomic else {
                return .native
            }
            if covers(range, unit) {
                return replaceProjectedRange(range, with: attributedInsertion(replacement))
            }
            return unit.kind == .htmlBlock ? .native : .rejected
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
               case let .codeBlock(info, _)? = leafBlock(at: unit.path) {
                let text = bridge.markdownTextStorage.string as NSString
                let before = text.substring(with: NSRange(
                    location: unit.projectionRange.location,
                    length: range.location - unit.projectionRange.location
                ))
                let after = text.substring(with: NSRange(location: range.location, length: contentEnd - range.location))
                guard before.hasSuffix("\n"), after.isEmpty || after == "\n" else {
                    return false
                }
                let kept = MarkdownBlock.codeBlock(info: info, content: before == "\n" ? "" : before)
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

        /// Whether an edit inside a list item's leaf adds, joins or empties lines. UIKit's own list handling
        /// adds spaces to the text then, so the session makes these edits instead.
        func changesListItemLines(in range: NSRange, with replacement: String, unit: ProjectionUnit) -> Bool {
            guard unit.path.isInListItem, NSMaxRange(range) < unit.projectionRange.upperBound, let bridge else {
                return false
            }
            let text = bridge.markdownTextStorage.string as NSString
            let emptiesLine = replacement.isEmpty && text.paragraphRange(for: range) == NSRange(location: range.location, length: range.length + 1)
            return emptiesLine || replacement.contains("\n") || text.substring(with: range).contains("\n")
        }

        /// Replaces text inside one leaf as one undo step.
        func replaceText(in range: NSRange, of unit: ProjectionUnit, with insertion: NSAttributedString) -> Bool {
            guard let bridge, let block = leafBlock(at: unit.path) else {
                return false
            }
            let start = unit.projectionRange.location
            let content = NSMutableAttributedString(attributedString: bridge.markdownTextStorage.attributedSubstring(
                from: NSRange(location: start, length: unit.projectionRange.length - 1)
            ))
            content.replaceCharacters(in: NSRange(location: range.location - start, length: range.length), with: insertion)
            guard let edited = replacingRichContent(in: block, with: content), let replacement = replacingBlock(at: unit.path, with: edited) else {
                return false
            }
            commit(replacement, keepsCaretLink: true, selectedRanges: [NSRange(location: range.location + insertion.length, length: 0)])
            return true
        }

        /// Replaces selected text that AppKit or a service hands back changed as one plain string.
        ///
        /// Text in several blocks is replaced line by line when it has as many lines as before, so each
        /// block stays. A change of case, such as Edit > Transformations > Make Upper Case, also keeps
        /// inline styles and the selection. Returns false when the replacement is neither.
        ///
        /// - Parameters:
        ///   - range: The selected text.
        ///   - replacement: The changed text.
        ///   - objects: Where the images, tables and rules that the replacement has object characters for are now.
        func replaceLines(in range: NSRange, with replacement: String, objects: [Int] = []) -> Bool {
            guard let bridge, replacement != "\n", NSMaxRange(range) <= bridge.markdownTextStorage.length else {
                return false
            }
            let storage = bridge.markdownTextStorage
            let units = replacementUnits(in: range)
            let selected = storage.attributedSubstring(from: range)
            let oldLines = selected.string.components(separatedBy: "\n")
            let newLines = replacement.components(separatedBy: "\n")
            guard let first = units.first, let last = units.last, oldLines.count == newLines.count else {
                return false
            }
            let changedCase = selected.changingCase(to: replacement)
            // TextKit replaces text of one line and style by itself, such as a letter typed over another one.
            guard units.count > 1 || !objects.isEmpty || changedCase != nil && (oldLines.count > 1 || first.kind.isAtomic || !selected.isTextInOneStyle) else {
                return false
            }
            let insertion = NSMutableAttributedString()
            if let changedCase {
                insertion.append(changedCase)
            } else {
                var location = range.location
                for (index, line) in newLines.enumerated() {
                    if index > 0 {
                        insertion.append(storage.attributedSubstring(from: NSRange(location: location - 1, length: 1)))
                    }
                    let style = typingAttributes(replacing: NSRange(location: location, length: 1), in: storage)
                    insertion.append(NSAttributedString(string: line, attributes: style))
                    location += oldLines[index].utf16.count + 1
                }
            }
            restoreObjects(at: objects, in: insertion)
            let movesObjects = objects != objects.sorted()
            let start = first.projectionRange.location
            let edited = NSMutableAttributedString(attributedString: storage.attributedSubstring(
                from: NSRange(location: start, length: last.projectionRange.upperBound - start)
            ))
            edited.replaceCharacters(in: NSRange(location: range.location - start, length: range.length), with: insertion)

            var replacements: [EditorNodePath: [MarkdownBlock]] = [:]
            var location = 0
            for unit in units {
                let old = (storage.string as NSString).substring(with: unit.projectionRange.nsRange)
                // Every line of a leaf, also its last one, ends with a line break.
                var end = location
                for _ in 1 ..< old.components(separatedBy: "\n").count {
                    let rest = NSRange(location: end, length: edited.length - end)
                    end = NSMaxRange((edited.string as NSString).range(of: "\n", range: rest))
                }
                let content = edited.attributedSubstring(from: NSRange(location: location, length: end - location - 1))
                location = end
                guard content.string != old.dropLast() || (movesObjects && !unit.kind.isAtomic) else {
                    continue
                }
                // Code and HTML hold only text.
                guard unit.kind != .codeBlock && unit.kind != .htmlBlock || !content.string.contains("\u{FFFC}"),
                      let block = leafBlock(at: unit.path), let changed = replacingRichContent(in: block, with: content) else {
                    return false
                }
                replacements[unit.path] = [changed]
            }
            guard location == edited.length else {
                return false
            }
            guard !replacements.isEmpty else {
                return true
            }
            let selection = bridge.markdownSelectedRanges.first ?? range
            applyStructuralReplacement(rewritingDocument(replacements)) {
                changedCase == nil
                    ? NSRange(location: range.location + insertion.length, length: 0)
                    : selection.afterReplacing(range, withLength: insertion.length)
            }
            return true
        }

        /// Puts the objects of the projected text at some locations in place of the object characters in other text.
        func restoreObjects(at locations: [Int], in text: NSMutableAttributedString) {
            guard let bridge else {
                return
            }
            var rest = NSRange(location: 0, length: text.length)
            for location in locations {
                let character = (text.string as NSString).range(of: "\u{FFFC}", range: rest)
                guard character.location != NSNotFound else {
                    return
                }
                text.replaceCharacters(in: character, with: bridge.markdownTextStorage.attributedSubstring(from: NSRange(location: location, length: 1)))
                rest = NSRange(location: NSMaxRange(character), length: text.length - NSMaxRange(character))
            }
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
            let blocks = blocks.limitingNesting(to: unit.path.remainingNestingLevels)
            guard let last = blocks.last, let block = leafBlock(at: unit.path), let logical = logicalPath(for: unit.path) else {
                return false
            }
            let selection = if let content = MarkdownEditingEngine.inlineContent(of: last) {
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
        func replaceProjectedRange(_ range: NSRange, with insertion: NSAttributedString) -> EditResolution {
            // Atomic blocks the range covers are replaced; the others stay unchanged.
            let touchedUnits = replacementUnits(in: range)
            let units = touchedUnits.filter { !$0.kind.isAtomic || covers(range, $0) }
            if units.isEmpty, !touchedUnits.isEmpty {
                return .rejected
            }
            guard let bridge, let first = units.first,
                  let last = units.last, let firstBlock = leafBlock(at: first.path) else {
                return .native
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
            // The last line survives with its text, or with its line break when the range ends at its start.
            let keepsLastLine = after.length > 0 || NSMaxRange(range) == lastStart
            if first.path != last.path, before.length == 0, insertion.length == 0, keepsLastLine, !last.kind.isAtomic,
               let lastBlock = leafBlock(at: last.path), let kept = replacingRichContent(in: lastBlock, with: after) {
                // No text of the first line is left, so the last line stays as it is.
                var replacements = Dictionary(uniqueKeysWithValues: units.map { ($0.path, [MarkdownBlock]()) })
                replacements[last.path] = [kept]
                applyStructuralReplacement(rewritingDocument(replacements)) {
                    NSRange(location: firstStart, length: 0)
                }
                return handledEdit
            }
            if first.path != last.path, first.kind == .codeBlock || last.kind == .codeBlock,
               let lastBlock = leafBlock(at: last.path), let logical = logicalPath(for: first.path) {
                // A code block's text never merges with a neighbouring block's text.
                if insertion.string == "\n", first.kind != .codeBlock, let code = replacingRichContent(in: lastBlock, with: after) {
                    // Return only splits the text from the code, since a paragraph can't end with a line break.
                    let content = MarkdownEditingEngine.trimmingTrailingBreaks(MarkdownAttributedInlineDecoder.decode(before))
                    let split = first.kind.isAtomic || content.isEmpty ? .paragraph(content) : replacingInlineContent(of: firstBlock, with: content)
                    var replacements = Dictionary(uniqueKeysWithValues: units.map { ($0.path, [MarkdownBlock]()) })
                    replacements[first.path] = [split, code]
                    applyStructuralReplacement(rewritingDocument(replacements), selection: MarkdownLogicalSelection(path: siblingPath(logical, offset: 1)))
                    return handledEdit
                }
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
                return handledEdit
            }
            if insertion.string == "\n", first.path == last.path,
               handleReturn(in: first, replacing: NSRange(location: beforeEnd, length: afterStart - beforeEnd)) {
                return handledEdit
            }
            if insertion.string == "\n", first.kind != .codeBlock {
                let leading = MarkdownAttributedInlineDecoder.decode(before)
                let trailing = MarkdownAttributedInlineDecoder.decode(after)
                // Each line stays where it is, so a list item stays an item. A heading stays one while it has text.
                let isBlank = leading.isEmpty && !trailing.isEmpty
                let leadingBlock = isBlank || MarkdownEditingEngine.inlineContent(of: firstBlock) == nil
                    ? MarkdownBlock.paragraph(leading) : replacingInlineContent(of: firstBlock, with: leading)
                let trailingBlock = leafBlock(at: last.path).flatMap { block in
                    trailing.isEmpty || MarkdownEditingEngine.inlineContent(of: block) == nil ? nil : replacingInlineContent(of: block, with: trailing)
                } ?? .paragraph(trailing)
                var replacements = Dictionary(uniqueKeysWithValues: units.map { ($0.path, [MarkdownBlock]()) })
                replacements[first.path] = [leadingBlock]
                replacements[last.path, default: []].append(trailingBlock)
                applyStructuralReplacement(rewritingDocument(replacements)) {
                    NSRange(location: firstStart + before.length + 1, length: 0)
                }
                return handledEdit
            }
            if joined.length == 0, first.kind.isAtomic, last.kind.isAtomic {
                // Deleting only atomic blocks removes them without leaving an empty paragraph.
                let caret = projection.index.unit(after: last.path) == nil
                    ? max(0, first.projectionRange.location - 1)
                    : first.projectionRange.location
                applyStructuralReplacement(rewritingDocument(Dictionary(uniqueKeysWithValues: units.map { ($0.path, []) }))) {
                    NSRange(location: caret, length: 0)
                }
                return handledEdit
            }
            let content = MarkdownAttributedInlineDecoder.decode(joined)
            let block: MarkdownBlock = switch firstBlock {
                case let .heading(level, _): .heading(level: level, content: content)
                case let .codeBlock(info, _) where first.path == last.path: .codeBlock(info: info, content: joined.string)
                default: .paragraph(content)
            }
            var replacements = Dictionary(uniqueKeysWithValues: units.map { ($0.path, [MarkdownBlock]()) })
            let children = childBlocks(after: last.path, outside: first.path)
            for path in children.paths {
                replacements[path] = []
            }
            replacements[first.path] = [block] + children.blocks
            let replacement = rewritingDocument(replacements)
            guard let logical = logicalPath(for: first.path) else {
                return .native
            }
            applyStructuralReplacement(replacement, selection: MarkdownLogicalSelection(path: logical, utf16Offset: before.length + insertion.length))
            return handledEdit
        }

        /// The blocks after a leaf in the list items it starts, which move with its text when it joins a
        /// leaf outside those items, and their paths.
        private func childBlocks(after leaf: EditorNodePath, outside other: EditorNodePath) -> (blocks: [MarkdownBlock], paths: [EditorNodePath]) {
            // Holds the blocks only so that following items can join a list among them.
            var carrierItem = MarkdownListItem(blocks: [])
            var paths: [EditorNodePath] = []
            var path = leaf
            while case let .itemBlock(blockIndex)? = path.components.last,
                  case let .listItem(itemIndex)? = path.components.dropLast().last,
                  !other.components.starts(with: path.components.dropLast()) {
                let listPath = EditorNodePath(Array(path.components.dropLast(2)))
                guard case let .list(list)? = blockAtPath(listPath), list.items.indices.contains(itemIndex) else {
                    break
                }
                func collect(_ item: Int, from start: Int) {
                    paths += (start ..< list.items[item].blocks.count).map { listPath.appending(.listItem(item)).appending(.itemBlock($0)) }
                }
                collect(itemIndex, from: blockIndex + 1)
                carrierItem.blocks += list.items[itemIndex].blocks[(blockIndex + 1)...]
                // Items after this one stay in the list, unless its parent item gives its text away too.
                path = listPath
                guard case .itemBlock? = path.components.last, !other.components.starts(with: path.components.dropLast()),
                      itemIndex + 1 < list.items.count else {
                    continue
                }
                (itemIndex + 1 ..< list.items.count).forEach { collect($0, from: 0) }
                carrierItem = MarkdownEditingEngine.adopting(Array(list.items[(itemIndex + 1)...]), of: list, into: carrierItem)
            }
            return (carrierItem.blocks, paths)
        }
    }

    extension NSRange {
        /// This selection after the case of the text in `range` changed. Selected text stays selected, and a caret after
        /// the text, as when a typed word is corrected, stays after it.
        func afterReplacing(_ range: NSRange, withLength length: Int) -> NSRange {
            if self == range {
                return NSRange(location: range.location, length: length)
            }
            return location < NSMaxRange(range) ? self : NSRange(location: location + length - range.length, length: self.length)
        }
    }

    extension NSAttributedString {
        /// Whether all of this is text with the same attributes, without images.
        var isTextInOneStyle: Bool {
            var range = NSRange()
            let attributes = attributes(at: 0, longestEffectiveRange: &range, in: NSRange(location: 0, length: length))
            return range.length == length && attributes[.attachment] == nil
        }

        /// This text with the letters of `changed`, or nil when they differ in more than their case.
        func changingCase(to changed: String) -> NSAttributedString? {
            let result = NSMutableAttributedString()
            var rest = changed[...]
            var location = 0
            for character in string {
                let letters = String(character)
                // A letter can turn into several, such as ß into SS.
                let forms = [letters, letters.uppercased(), letters.lowercased(), letters.capitalized]
                // Others, such as Σ, have another lowercase form at the end of a word.
                let sameLetter = rest.first.map(String.init).flatMap { $0.uppercased() == letters.uppercased() ? $0 : nil }
                guard let form = forms.first(where: { rest.hasPrefix($0) }) ?? sameLetter else {
                    return nil
                }
                result.append(NSAttributedString(string: form, attributes: attributes(at: location, effectiveRange: nil)))
                rest = rest.dropFirst(form.count)
                location += letters.utf16.count
            }
            return rest.isEmpty ? result : nil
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
