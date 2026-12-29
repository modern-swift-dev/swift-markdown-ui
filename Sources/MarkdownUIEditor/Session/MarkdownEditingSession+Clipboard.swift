import Foundation

#if os(iOS) || os(visionOS)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

#if os(iOS) || os(visionOS) || canImport(AppKit)
    /// Converting between the clipboard and blocks.
    extension MarkdownEditingSession {
        /// Treats every platform line and paragraph separator as a newline, so none reaches the document.
        static func normalizingLineEndings(_ text: String) -> String {
            text.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .replacingOccurrences(of: "\u{2029}", with: "\n")
        }

        /// Paragraphs of plain text separated by blank lines, or nil when the text is
        /// one paragraph or is pasted into a code or HTML block, which keep raw text.
        ///
        /// Soft breaks would keep a blank line only until the document is saved and
        /// parsed again, where it separates two paragraphs. A blank line at the start or
        /// end of the text is a boundary too, so it adds an empty paragraph there that the
        /// text before or after the paste fills.
        func plainTextParagraphs(_ text: String, at location: Int) -> MarkdownDocument? {
            switch projection.index.unit(atProjectionUTF16Offset: location)?.kind {
                case .codeBlock,
                     .htmlBlock:
                    return nil
                default:
                    break
            }
            var paragraphs = Self.plainTextBlocks(text)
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

        func pasteBlockFragment(_ fragment: MarkdownDocument, replacing range: NSRange) -> Bool {
            let units = replacementUnits(in: range)
            guard let bridge, !fragment.blocks.isEmpty, let first = units.first, let last = units.last,
                  let logical = logicalPath(for: first.path) else {
                return false
            }
            let firstStart = first.projectionRange.location
            let firstEnd = max(firstStart, first.projectionRange.upperBound - 1)
            let lastEnd = max(last.projectionRange.location, last.projectionRange.upperBound - 1)
            let beforeEnd = min(max(range.location, firstStart), firstEnd)
            let afterStart = min(max(NSMaxRange(range), last.projectionRange.location), lastEnd)
            let before = MarkdownAttributedInlineDecoder.decode(bridge.markdownTextStorage.attributedSubstring(from: NSRange(location: firstStart, length: beforeEnd - firstStart)))
            let after = MarkdownAttributedInlineDecoder.decode(bridge.markdownTextStorage.attributedSubstring(from: NSRange(location: afterStart, length: lastEnd - afterStart)))
            var blocks = fragment.blocks
            if !before.isEmpty {
                if let content = MarkdownEditingEngine.inlineContent(of: blocks[0]) {
                    blocks[0] = replacingInlineContent(of: blocks[0], with: before + content)
                } else {
                    blocks.insert(.paragraph(before), at: 0)
                }
            }
            let insertedCaretOffset: Int
            if let content = MarkdownEditingEngine.inlineContent(of: blocks[blocks.count - 1]) {
                insertedCaretOffset = plainTextLength(content)
                blocks[blocks.count - 1] = replacingInlineContent(of: blocks[blocks.count - 1], with: content + after)
            } else {
                insertedCaretOffset = 0
                blocks.append(.paragraph(after))
            }
            var replacements = Dictionary(uniqueKeysWithValues: units.map { ($0.path, [MarkdownBlock]()) })
            replacements[first.path] = blocks
            applyStructuralReplacement(rewritingDocument(replacements), selection: MarkdownLogicalSelection(path: siblingPath(logical, offset: blocks.count - 1), utf16Offset: insertedCaretOffset))
            return true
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
                        if case let .ordered(start) = list.kind {
                            list.kind = .ordered(start: start + (firstItem ?? 0))
                        }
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
                        return replacingRichContent(in: block, with: bridge.markdownTextStorage.attributedSubstring(from: selected))
                }
            }
            return MarkdownDocument(blocks: document.blocks.enumerated().compactMap { visit($0.element, at: EditorNodePath([.block($0.offset)])) })
        }
    }
#endif
