import Foundation

#if os(iOS) || os(visionOS)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

#if os(iOS) || os(visionOS) || canImport(AppKit)
    /// Converting between the clipboard and blocks.
    extension MarkdownEditingSession {
        /// Builds Markdown and plain-text clipboard representations for the selection, or for other text.
        ///
        /// Text from inside one block is copied without the block's kind, and code or HTML source only as
        /// plain text. Several selections become separate paragraphs.
        func clipboardPayload(for ranges: [NSRange]? = nil) -> MarkdownClipboardPayload? {
            guard let bridge else {
                return nil
            }
            let text = bridge.markdownTextStorage
            let ranges = (ranges ?? bridge.markdownSelectedRanges)
                .filter { $0.length > 0 && NSMaxRange($0) <= text.length }
                .map(withoutPrecedingLineEnds)
            guard !ranges.isEmpty else {
                return nil
            }
            let plainText = ranges.map { Self.plainText(of: text.attributedSubstring(from: $0)) }
            if ranges.count == 1 {
                return MarkdownClipboardPayload(markdown: selectedMarkdown(in: ranges[0]), plainText: plainText[0])
            }
            let markdown = zip(ranges, plainText).map { range, plainText in
                let markdown = selectedMarkdown(in: range) ?? MarkdownDocument(blocks: Self.plainTextBlocks(plainText)).markdown
                return markdown.trimmingCharacters(in: .newlines)
            }
            return MarkdownClipboardPayload(markdown: markdown.joined(separator: "\n\n"), plainText: plainText.joined(separator: "\n"))
        }

        /// A selection without the line ends it starts with, which contain nothing of their lines.
        func withoutPrecedingLineEnds(_ range: NSRange) -> NSRange {
            var range = range
            while range.length > 1, let unit = projection.index.unit(atProjectionUTF16Offset: range.location), !unit.kind.isAtomic,
                  unit.projectionRange.length > 1, range.location == unit.projectionRange.upperBound - 1 {
                range = NSRange(location: range.location + 1, length: range.length - 1)
            }
            return range
        }

        /// Projected text with readable text in place of objects: an image's alternative text, or its source
        /// without one, a table's cells separated by tabs, and `---` for a rule.
        static func plainText(of text: NSAttributedString) -> String {
            let result = NSMutableString(string: text.string)
            text.enumerateAttributes(in: NSRange(location: 0, length: text.length), options: .reverse) { attributes, range, _ in
                if let replacement = readableText(ofObjectWith: attributes) {
                    result.replaceCharacters(in: range, with: replacement)
                }
            }
            return result as String
        }

        /// The text that stands for an object character in plain text, or nil for other text.
        static func readableText(ofObjectWith attributes: [NSAttributedString.Key: Any]) -> String? {
            if let image = attributes[.attachment] as? MarkdownImageAttachment {
                return image.metadata.altText.isEmpty ? image.metadata.source : image.metadata.altText
            }
            if let table = attributes[.attachment] as? MarkdownTableAttachment {
                return plainText(of: table.table)
            }
            return attributes[.markdownEditorObjectKind] as? String == MarkdownEditorObjectKind.thematicBreak.rawValue ? "---" : nil
        }

        private static func plainText(of table: MarkdownTable) -> String {
            ([table.header] + table.rows).map { row in
                row.cells.map { cell in
                    let content = cell.content.map(MarkdownTableCellSourceCodec.editableInline)
                    let text = plainText(of: MarkdownProjectionBuilder().build(document: MarkdownDocument(blocks: [.paragraph(content)])).attributedString)
                    return text.dropLast().replacingOccurrences(of: "\n", with: " ")
                }.joined(separator: "\t")
            }.joined(separator: "\n")
        }

        /// The Markdown of a selection, or nil when it is part of a code or HTML block, or only a line break.
        private func selectedMarkdown(in range: NSRange) -> String? {
            guard let bridge, let last = projection.index.unit(atProjectionUTF16Offset: NSMaxRange(range) - 1) else {
                return nil
            }
            let endsLine = NSMaxRange(range) == last.projectionRange.upperBound
            var fragment = selectedDocument(in: range)
            let units = selectedUnits(in: range)
            if units.count == 1, !last.kind.isAtomic || last.kind == .htmlBlock, !covers(range, last) {
                guard last.kind != .codeBlock, last.kind != .htmlBlock else {
                    return nil
                }
                let content = MarkdownAttributedInlineDecoder.decode(bridge.markdownTextStorage.attributedSubstring(
                    from: NSRange(location: range.location, length: range.length - (endsLine ? 1 : 0))
                ))
                fragment = MarkdownDocument(blocks: [.paragraph(MarkdownEditingEngine.trimmingTrailingBreaks(content))])
            }
            let markdown = fragment.markdown
            guard !markdown.isEmpty else {
                return nil
            }
            // Pasting tells a line break that ends the text from the end of its line by this ending. A hard
            // break has no Markdown form at the end of a paragraph, so the two spaces mark it: without them,
            // it would come back from the pasteboard as a soft break.
            if endsLine, !last.kind.isAtomic {
                return markdown
            }
            let endsWithHardBreak = bridge.markdownTextStorage.attribute(.markdownEditorHardBreak, at: NSMaxRange(range) - 1, effectiveRange: nil) != nil
            return markdown.trimmingCharacters(in: .newlines) + (endsWithHardBreak ? Self.hardBreakSpaces : "")
        }

        private static let hardBreakSpaces = "  "

        /// Inserts Markdown, or literal plain text, in place of the selection.
        ///
        /// One paragraph joins the text at the caret, where typed text would go. Several blocks keep the blocks
        /// around the caret: text joins the first and last of them, and other blocks stay whole. Whole lines
        /// pasted where a line starts stay apart from it. Everything is rendered from the changed document, so
        /// it looks as it does when the document is opened again.
        ///
        /// A read-only session handles the paste by leaving its document unchanged.
        ///
        /// - Parameters:
        ///   - payload: The text to insert.
        ///   - replacedRange: The text to replace, or `nil` for the selection.
        ///   - asLines: Whether the blocks also stay apart from the text of the line that they are pasted in, and
        ///     list items join the list around them.
        @discardableResult func paste(_ payload: MarkdownClipboardPayload, replacing replacedRange: NSRange? = nil, asLines: Bool = false) -> Bool {
            let wasPasting = isPasting
            isPasting = true
            defer { isPasting = wasPasting }
            guard isEditable else {
                return true
            }
            commitComposition()
            guard let bridge, var range = replacedRange ?? bridge.markdownSelectedRanges.first,
                  let unit = projection.index.unit(atProjectionUTF16Offset: range.location),
                  let plainText = (payload.plainText ?? payload.markdown).map(Self.normalizingSeparators) else {
                return false
            }
            let blocks = markdownBlocks(of: payload)
            // A paste at the start of a table or rule line goes before it, like typed text.
            if isAtStartOfTableOrRule(range, unit) {
                let blocks = blocks.isEmpty ? Self.plainTextBlocks(plainText) : blocks
                return blocks.isEmpty || insertBlocks(blocks, before: unit)
            }
            let staysApart = !blocks.isEmpty && (asLines || (payload.endsWithLineEnd && isWholeLines(range, in: unit)))
            // One paragraph joins the text around it, and other blocks don't.
            let areBlocks = !blocks.isEmpty && (staysApart || blocks.count > 1 || !isParagraph(blocks[0]))
            if unit.kind == .htmlBlock, areBlocks, range.length == 0 {
                let end = unit.projectionRange.upperBound - 1
                // Blocks pasted at an edge of an HTML block go beside it, but not before front matter, which
                // is only front matter at the start of the document.
                if range.location == unit.projectionRange.location {
                    guard isFrontMatter(unit) else {
                        return insertBlocks(blocks, before: unit)
                    }
                    range.location = end
                }
                if range.location == end {
                    return pasteBlocks(blocks, replacing: range)
                }
            }
            if pasteSource(plainText, replacing: range, in: unit) {
                return true
            }
            guard !plainText.isEmpty || !blocks.isEmpty else {
                return true
            }
            if areBlocks {
                return pasteBlocks(blocks, replacing: range, staysApart: staysApart, splitsItem: asLines)
            }
            if blocks.isEmpty, let paragraphs = plainTextParagraphs(plainText, replacing: range) {
                return pasteBlocks(paragraphs.blocks, replacing: range)
            }
            // A caret at the end of the document is on its last line.
            let lineRange = range.location == projection.index.projectionUTF16Length && !unit.kind.isAtomic
                ? NSRange(location: max(0, range.location - 1), length: 0) : range
            guard let target = replacementUnits(in: lineRange).first(where: { !$0.kind.isAtomic || covers(lineRange, $0) }) else {
                let blocks = blocks.isEmpty ? Self.plainTextBlocks(plainText) : blocks
                return blocks.isEmpty || pasteBlocks(blocks, replacing: range)
            }
            let insertion = if blocks.isEmpty || target.kind == .codeBlock {
                NSAttributedString(
                    string: plainText,
                    attributes: range.length > 0
                        ? bridge.markdownTextStorage.typingAttributes(ofTextAt: range.location) : bridge.markdownTypingAttributes
                )
            } else {
                attributedContent(of: blocks)
            }
            return replaceProjectedRange(lineRange, with: insertion) != .native
        }

        /// Whether a range takes up whole lines, up to where another line starts, or is a caret before a line's text.
        func isWholeLines(_ range: NSRange, in unit: ProjectionUnit) -> Bool {
            guard range.location == unit.projectionRange.location else {
                return false
            }
            return range.length == 0
                ? unit.projectionRange.length > 1
                : projection.index.unit(atProjectionUTF16Offset: NSMaxRange(range) - 1)?.projectionRange.upperBound == NSMaxRange(range)
        }

        private func isFrontMatter(_ unit: ProjectionUnit) -> Bool {
            guard unit.path.components == [.block(0)], case let .html(source)? = document.blocks.first else {
                return false
            }
            return source.separatingFrontMatter.frontMatter != nil
        }

        /// Moves text to another place of the document as one edit, as cutting and pasting it would, leaving
        /// the caret after it. Text dropped on itself stays, and whole lines stay blocks of their own.
        func moveText(in ranges: [NSRange], to location: Int) {
            commitComposition()
            guard isEditable, let bridge, !ranges.contains(where: { $0.location <= location && location <= NSMaxRange($0) }) else {
                return
            }
            let ranges = ranges.map(withoutPartsOfHTML).filter { $0.length > 0 }
            guard let payload = clipboardPayload(for: ranges) else {
                return
            }
            let areLines = ranges.allSatisfy(movesAsLines)
            let delete = areLines ? deleteLines : deleteText
            // From the end to the start, so each edit leaves the offsets before it alone.
            let reversed = ranges.sorted { $0.location > $1.location }
            performAsOneEdit {
                guard reversed.filter({ $0.location > location }).allSatisfy(delete),
                      paste(payload, replacing: NSRange(location: location, length: 0), asLines: areLines) else {
                    return false
                }
                let textAfterCaret = bridge.markdownTextStorage.length - (bridge.markdownSelectedRanges.first?.location ?? 0)
                guard reversed.filter({ $0.location < location }).allSatisfy(delete) else {
                    return false
                }
                bridge.markdownSelectedRanges = [NSRange(location: bridge.markdownTextStorage.length - textAfterCaret, length: 0)]
                return true
            }
        }

        /// A range over several blocks without the HTML blocks that it covers only partly, which stay whole, or
        /// a range in one HTML block without the end of that block.
        private func withoutPartsOfHTML(_ range: NSRange) -> NSRange {
            let units = selectedUnits(in: range)
            guard units.count > 1 else {
                guard let unit = units.first, unit.kind == .htmlBlock, !covers(range, unit) else {
                    return range
                }
                return NSRange(location: range.location, length: min(range.length, unit.projectionRange.upperBound - 1 - range.location))
            }
            let parts = units.filter { $0.kind == .htmlBlock && !covers(range, $0) }
            let start = parts.first { $0.path == units[0].path }?.projectionRange.upperBound ?? range.location
            let end = parts.last { $0.path == units[units.count - 1].path }?.projectionRange.location ?? NSMaxRange(range)
            return NSRange(location: start, length: max(0, end - start))
        }

        /// Whether a range holds all of its lines and copying it keeps their blocks, as it does for a paragraph
        /// only with its line break.
        private func movesAsLines(_ range: NSRange) -> Bool {
            let units = selectedUnits(in: range)
            guard let first = units.first, let last = units.last, first.projectionRange.location == range.location, covers(range, last) else {
                return false
            }
            return NSMaxRange(range) == last.projectionRange.upperBound
                || units.contains { $0.kind != .paragraph || $0.path.components.count > 1 }
        }

        /// Removes the blocks of whole lines.
        private func deleteLines(in range: NSRange) -> Bool {
            let removed = selectedUnits(in: range).map { ($0.path, [MarkdownBlock]()) }
            applyStructuralReplacement(rewritingDocument(Dictionary(uniqueKeysWithValues: removed))) {
                NSRange(location: range.location, length: 0)
            }
            return true
        }

        /// Deletes exactly this text, as one edit that leaves a caret in its place. Returns whether the text could go.
        @discardableResult func deleteText(in range: NSRange) -> Bool {
            bridge?.markdownSelectedRanges = [range]
            switch resolveEdit(replacing: range, with: "") {
                case .native:
                    bridge?.replaceAttributedCharacters(in: range, with: NSAttributedString())
                    bridge?.markdownSelectedRanges = [NSRange(location: range.location, length: 0)]
                    storageDidChange()
                    return true
                case .handled:
                    return true
                case .rejected:
                    return false
            }
        }

        /// The blocks of a payload's Markdown, with the white space around its text, or none without Markdown.
        private func markdownBlocks(of payload: MarkdownClipboardPayload) -> [MarkdownBlock] {
            guard let markdown = payload.markdown else {
                return []
            }
            var blocks = MarkdownDocument(markdown: markdown.replacingOccurrences(of: "\u{FFFC}", with: "")).blocks
            guard let first = blocks.first else {
                return []
            }
            let space = payload.missingOuterSpace(of: attributedContent(of: blocks).string)
            func inlines(_ space: String, lineBreak: MarkdownInline) -> [MarkdownInline] {
                Array(space.components(separatedBy: "\n").map { $0.isEmpty ? [] : [.text($0)] }.joined(separator: [lineBreak]))
            }
            if let content = MarkdownEditingEngine.inlineContent(of: first) {
                blocks[0] = replacingInlineContent(of: first, with: MarkdownEditingEngine.normalized(inlines(space.leading, lineBreak: .softBreak) + content))
            }
            let last = blocks[blocks.count - 1]
            if let content = MarkdownEditingEngine.inlineContent(of: last) {
                let trailing = inlines(space.trailing, lineBreak: markdown.hasSuffix(Self.hardBreakSpaces) ? .lineBreak : .softBreak)
                blocks[blocks.count - 1] = replacingInlineContent(of: last, with: MarkdownEditingEngine.normalized(content + trailing))
            }
            return blocks
        }

        /// The projected text of blocks, without the end of the last line.
        private func attributedContent(of blocks: [MarkdownBlock]) -> NSAttributedString {
            let text = makeProjection(document: MarkdownDocument(blocks: blocks)).attributedString
            return text.attributedSubstring(from: NSRange(location: 0, length: max(0, text.length - 1)))
        }

        /// Treats every platform line and paragraph separator as a newline, so none reaches the document.
        /// Object replacement characters go, because they stand for objects that plain text can't hold.
        static func normalizingSeparators(_ text: String) -> String {
            text.normalizingLineEndings
                .replacingOccurrences(of: "\u{2028}", with: "\n")
                .replacingOccurrences(of: "\u{2029}", with: "\n")
                .replacingOccurrences(of: "\u{FFFC}", with: "")
        }

        /// Paragraphs of plain text separated by blank lines, or nil when the text is
        /// one paragraph or is pasted into a code or HTML block, which keep raw text. A whole HTML block
        /// gives its place to the paragraphs.
        ///
        /// Soft breaks would keep a blank line only until the document is saved and
        /// parsed again, where it separates two paragraphs. A blank line at the start or
        /// end of the text is a boundary too, so it adds an empty paragraph there that the
        /// text before or after the paste fills.
        func plainTextParagraphs(_ text: String, replacing range: NSRange) -> MarkdownDocument? {
            var paragraphs = Self.plainTextBlocks(text)
            let unit = projection.index.unit(atProjectionUTF16Offset: range.location)
            if let unit, unit.kind == .htmlBlock, range.length > 0, covers(range, unit) {
                return MarkdownDocument(blocks: paragraphs.isEmpty ? [.paragraph([])] : paragraphs)
            }
            guard unit?.kind != .codeBlock, unit?.kind != .htmlBlock else {
                return nil
            }
            let lines = text.components(separatedBy: "\n")
            let isBlank = { (line: String) in line.trimmingCharacters(in: .whitespaces).isEmpty }
            // The text before the first newline and after the last joins the text around
            // the caret, so a blank line needs a newline on each side: `foo\n` has none.
            let leadingLines = lines.firstIndex { !isBlank($0) } ?? lines.count - 1
            let trailingLines = lines.count - 1 - (lines.lastIndex { !isBlank($0) } ?? 0)
            if leadingLines >= 2 {
                paragraphs.insert(.paragraph([]), at: 0)
            }
            if trailingLines >= 2 {
                paragraphs.append(.paragraph([]))
            }
            guard paragraphs.count > 1 else {
                return nil
            }
            return MarkdownDocument(blocks: paragraphs)
        }

        /// Paragraphs of plain text separated by blank lines, with soft breaks between the lines of each.
        static func plainTextBlocks(_ text: String) -> [MarkdownBlock] {
            var paragraphs: [[String]] = [[]]
            for line in text.components(separatedBy: "\n") {
                if !line.trimmingCharacters(in: .whitespaces).isEmpty {
                    paragraphs[paragraphs.count - 1].append(line)
                } else if !paragraphs[paragraphs.count - 1].isEmpty {
                    paragraphs.append([])
                }
            }
            paragraphs.removeAll { $0.isEmpty }
            return paragraphs.map { lines in
                .paragraph(Array(lines.map { [MarkdownInline.text($0)] }.joined(separator: [.softBreak])))
            }
        }

        /// Inserts plain text inside a code or HTML block, whose content is source. Returns false for a range
        /// that isn't inside one, or that covers an HTML block.
        private func pasteSource(_ text: String, replacing range: NSRange, in unit: ProjectionUnit) -> Bool {
            let contentRange = NSRange(location: unit.projectionRange.location, length: unit.projectionRange.length - 1)
            guard let bridge, NSMaxRange(range) <= NSMaxRange(contentRange),
                  unit.kind == .codeBlock || (unit.kind == .htmlBlock && (range.length == 0 || !covers(range, unit))),
                  let logical = logicalPath(for: unit.path), let block = leafBlock(at: unit.path) else {
                return false
            }
            let content = NSMutableAttributedString(attributedString: bridge.markdownTextStorage.attributedSubstring(from: contentRange))
            let start = range.location - contentRange.location
            content.replaceCharacters(in: NSRange(location: start, length: range.length), with: text)
            guard let replacement = replacingRichContent(in: block, with: content).flatMap({ replacingBlock(at: unit.path, with: $0) }) else {
                return false
            }
            applyStructuralReplacement(replacement, selection: MarkdownLogicalSelection(path: logical, utf16Offset: start + text.utf16.count))
            return true
        }

        /// Replaces a range with blocks. The text before and after it joins the first and last of them, unless
        /// those hold no text or the blocks stay apart. Tables, rules, HTML blocks and code that the range doesn't
        /// cover stay beside them. With `splitsItem`, a list adds its items to the list around it instead of being nested.
        func pasteBlocks(_ pasted: [MarkdownBlock], replacing range: NSRange, staysApart: Bool = false, splitsItem: Bool = false) -> Bool {
            let units = replacementUnits(in: range)
            guard let bridge, let first = units.first, let last = units.last,
                  let firstBlock = leafBlock(at: first.path), let lastBlock = leafBlock(at: last.path),
                  let logical = logicalPath(for: first.path) else {
                return false
            }
            let pasted = pasted.limitingNesting(to: first.path.remainingNestingLevels)
            guard !pasted.isEmpty else {
                return false
            }
            let isOneLeaf = first.path == last.path
            let firstStart = first.projectionRange.location
            let lastStart = last.projectionRange.location
            let lastEnd = max(lastStart, last.projectionRange.upperBound - 1)
            let beforeEnd = min(max(range.location, firstStart), max(firstStart, first.projectionRange.upperBound - 1))
            var afterStart = min(max(NSMaxRange(range), lastStart), lastEnd)
            // The line break that a line is split at ends the first part.
            while staysApart, beforeEnd > firstStart, last.kind != .codeBlock, afterStart < lastEnd,
                  (bridge.markdownTextStorage.string as NSString).character(at: afterStart) == 0x0A {
                afterStart += 1
            }
            let before = bridge.markdownTextStorage.attributedSubstring(from: NSRange(location: firstStart, length: beforeEnd - firstStart))
            let after = bridge.markdownTextStorage.attributedSubstring(from: NSRange(location: afterStart, length: lastEnd - afterStart))
            let isReplaced = { [self] (unit: ProjectionUnit) in range.length > 0 && covers(range, unit) }

            var blocks = pasted
            // The text before the caret in the last pasted block, which is all of it when it has no inline text.
            var caret = MarkdownEditingEngine.inlineContent(of: pasted[pasted.count - 1]).map(plainTextLength)
            // Pasting at the start of a line adds lines above it, as Return does.
            let addsLinesAbove = isOneLeaf && before.length == 0 && after.length > 0
            let splitItem = splitsItem ? itemToSplit(pasting: pasted, in: first, isAtEnd: before.length > 0 && after.length == 0) : nil
            if MarkdownEditingEngine.inlineContent(of: firstBlock) == nil {
                if !isReplaced(first) {
                    let kept = first.kind == .codeBlock ? replacingRichContent(in: firstBlock, with: before) : firstBlock
                    blocks.insert(kept ?? firstBlock, at: 0)
                }
            } else {
                let content = MarkdownAttributedInlineDecoder.decode(before)
                if !staysApart, let pastedContent = MarkdownEditingEngine.inlineContent(of: pasted[0]) {
                    let joined = isParagraph(pasted[0]) && !addsLinesAbove ? firstBlock : pasted[0]
                    blocks[0] = replacingInlineContent(of: joined, with: MarkdownEditingEngine.normalized(content + pastedContent))
                    if pasted.count == 1 {
                        caret = caret.map { $0 + before.length }
                    }
                } else if !content.isEmpty {
                    blocks.insert(replacingInlineContent(of: firstBlock, with: MarkdownEditingEngine.trimmingTrailingBreaks(content)), at: 0)
                }
            }

            var replacements = Dictionary(uniqueKeysWithValues: units.map { ($0.path, [MarkdownBlock]()) })
            var caretIndex = blocks.count - 1
            // The text from the start of the line kept after the pasted blocks, or from the end of their last line.
            var textAfterCaret = bridge.markdownTextStorage.length - last.projectionRange.upperBound + 1
            if MarkdownEditingEngine.inlineContent(of: lastBlock) == nil {
                if !isOneLeaf, !isReplaced(last) {
                    replacements[last.path] = [last.kind == .codeBlock ? replacingRichContent(in: lastBlock, with: after) ?? lastBlock : lastBlock]
                    textAfterCaret = bridge.markdownTextStorage.length - (last.kind == .codeBlock ? afterStart : lastStart)
                }
            } else {
                let content = MarkdownAttributedInlineDecoder.decode(after)
                let line = isOneLeaf && !addsLinesAbove ? MarkdownBlock.paragraph(content) : replacingInlineContent(of: lastBlock, with: content)
                let keepsLine = !content.isEmpty || (!isOneLeaf && NSMaxRange(range) == lastStart)
                if keepsLine {
                    textAfterCaret = bridge.markdownTextStorage.length - afterStart
                }
                if !staysApart, let pastedContent = MarkdownEditingEngine.inlineContent(of: blocks[caretIndex]) {
                    let joined = isParagraph(blocks[caretIndex]) && !content.isEmpty ? line : blocks[caretIndex]
                    blocks[caretIndex] = replacingInlineContent(of: joined, with: MarkdownEditingEngine.normalized(pastedContent + content))
                } else if isOneLeaf, keepsLine || !staysApart {
                    blocks.append(line)
                    caretIndex += 1
                    caret = 0
                } else if !isOneLeaf, keepsLine {
                    replacements[last.path] = [line]
                }
            }
            replacements[first.path] = blocks
            let caretPath = siblingPath(logical, offset: caretIndex)
            applyStructuralReplacement(rewritingDocument(replacements, splittingItem: splitItem)) {
                if staysApart {
                    return NSRange(location: projection.index.projectionUTF16Length - textAfterCaret, length: 0)
                }
                if let caret, let range = projectionRange(for: MarkdownLogicalSelection(path: caretPath, utf16Offset: caret)) {
                    return range
                }
                // The end of the last line of a pasted list, quote, table or code.
                let path = editorPath(for: caretPath).components
                let end = projection.index.units.last { $0.path.components.starts(with: path) }?.projectionRange.upperBound ?? 1
                return NSRange(location: end - 1, length: 0)
            }
            return true
        }

        /// The path of the list item whose list takes in the items of a list pasted in the item's first line.
        /// Between that line and more blocks of the item, a pasted list is nested instead.
        private func itemToSplit(pasting blocks: [MarkdownBlock], in unit: ProjectionUnit, isAtEnd: Bool) -> EditorNodePath? {
            let item = EditorNodePath(unit.path.components.dropLast())
            guard blocks.count == 1, case .list = blocks[0], unit.path == item.appending(.itemBlock(0)),
                  !isAtEnd || blockAtPath(item.appending(.itemBlock(1)), in: document) == nil else {
                return nil
            }
            return item
        }

        func isParagraph(_ block: MarkdownBlock) -> Bool {
            if case .paragraph = block {
                return true
            }; return false
        }

        func selectedDocument(in range: NSRange) -> MarkdownDocument {
            guard let bridge else {
                return MarkdownDocument()
            }
            func visit(_ block: MarkdownBlock, at path: EditorNodePath) -> MarkdownBlock? {
                switch block {
                    case let .blockquote(children):
                        let selected = children.enumerated().compactMap { visit($0.element, at: path.appending(.blockquoteBlock($0.offset))) }
                        return selected.isEmpty ? nil : .blockquote(selected)
                    case var .list(list):
                        var firstItem: Int?
                        list.items = list.items.enumerated().compactMap { index, item in
                            let selected = item.blocks.enumerated().compactMap { visit($0.element, at: path.appending(.listItem(index)).appending(.itemBlock($0.offset))) }
                            guard !selected.isEmpty else {
                                return nil
                            }
                            if firstItem == nil {
                                firstItem = index
                            }
                            return MarkdownListItem(taskState: item.taskState, blocks: selected)
                        }
                        list.kind = list.kind.starting(atItem: firstItem ?? 0)
                        // Items whose text isn't selected give their place to their nested items.
                        if list.items.count == 1, list.items[0].blocks.count == 1, case .list = list.items[0].blocks[0] {
                            return list.items[0].blocks[0]
                        }
                        list.items = list.items.flatMap(MarkdownEditingEngine.promotingChildren)
                        return list.items.isEmpty ? nil : .list(list)
                    default:
                        guard let unit = projection.index.unit(at: path), NSIntersectionRange(unit.projectionRange.nsRange, range).length > 0 else {
                            return nil
                        }
                        let contentRange = NSRange(location: unit.projectionRange.location, length: max(0, unit.projectionRange.length - 1))
                        let selected = NSIntersectionRange(contentRange, range)
                        if selected.length == contentRange.length {
                            return block
                        }
                        guard selected.length > 0 else {
                            return nil
                        }
                        return replacingRichContent(in: block, with: bridge.markdownTextStorage.attributedSubstring(from: selected))
                }
            }
            return MarkdownDocument(blocks: document.blocks.enumerated().compactMap { visit($0.element, at: EditorNodePath([.block($0.offset)])) })
        }
    }
#endif
