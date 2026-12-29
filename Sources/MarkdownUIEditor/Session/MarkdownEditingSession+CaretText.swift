import Foundation
internal import MarkdownUICore

#if os(iOS) || os(visionOS)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

#if os(iOS) || os(visionOS) || canImport(AppKit)
    /// The text that holds the caret.
    struct CaretText {
        let path: EditorNodePath
        /// The cell that holds it, when the block is a table.
        let cell: MarkdownTableCellPosition?
        let block: MarkdownBlock
        /// The inline content of the block or cell, as it is edited.
        let content: [MarkdownInline]
        /// Where the block is in the projected text.
        let projectionRange: NSRange
        /// The UTF-16 offset of the caret in the content.
        let offset: Int

        /// Whether this is a paragraph without text, which Markdown source has no form for.
        var isBlankParagraph: Bool {
            guard case .paragraph = block else {
                return false
            }
            return MarkdownEditingEngine.plainText(content).allSatisfy(\.isMarkdownWhiteSpace)
        }
    }

    private extension Character {
        var isMarkdownWhiteSpace: Bool {
            self == " " || self == "\t"
        }
    }

    /// Text at the caret that a rewritten document lacks only because Markdown source can't hold it.
    extension MarkdownEditingSession {
        /// The text that holds the caret, or nil when text is selected or the caret isn't in text.
        var caretText: CaretText? {
            if let active = activeTableSelection {
                guard active.cell.range.length == 0, let unit = projection.index.unit(at: active.path),
                      let block = blockAtPath(active.path), case let .table(table) = block,
                      let content = table.content(at: active.cell.position) else {
                    return nil
                }
                return CaretText(
                    path: active.path,
                    cell: active.cell.position,
                    block: block,
                    content: content.map(MarkdownTableCellSourceCodec.editableInline),
                    projectionRange: unit.projectionRange.nsRange,
                    offset: active.cell.range.location
                )
            }
            guard let ranges = bridge?.markdownSelectedRanges, ranges.count == 1, let caret = ranges.first, caret.length == 0,
                  let unit = projection.index.unit(atProjectionUTF16Offset: caret.location),
                  let block = blockAtPath(unit.path), let content = MarkdownEditingEngine.inlineContent(of: block) else {
                return nil
            }
            return CaretText(
                path: unit.path,
                cell: nil,
                block: block,
                content: content,
                projectionRange: unit.projectionRange.nsRange,
                offset: caret.location - unit.projectionRange.location
            )
        }

        /// The document with the white space or empty paragraph that was at the caret, and the caret in it.
        /// Returns nil when nothing is missing, or when Markdown source could have held it, so the owner
        /// removed it.
        ///
        /// - Parameters:
        ///   - old: The text at the caret before the owner replaced the document.
        ///   - position: Finds places of the projected text from before in the current one.
        ///   - onlyInSameText: Whether the text at the caret must still be recognizable.
        func documentKeeping(_ old: CaretText, movedBy position: TextPositionMap, onlyInSameText: Bool) -> MarkdownEditingResult? {
            let new = caretText
            let kept = if old.isBlankParagraph, new?.isBlankParagraph != true {
                insertingBlankParagraph(old, movedBy: position, onlyInSameText: onlyInSameText)
            } else {
                new.flatMap { insertingWhiteSpace(of: old, into: $0, onlyInSameText: onlyInSameText) }
            }
            guard let kept, Self.editableDocument(MarkdownDocument(markdown: kept.document.markdown)) == document else {
                return nil
            }
            return kept
        }

        private func insertingWhiteSpace(of old: CaretText, into new: CaretText, onlyInSameText: Bool) -> MarkdownEditingResult? {
            let oldText = projectedText(of: old.content)
            let text = NSMutableAttributedString(attributedString: projectedText(of: new.content))
            let oldSpace = Self.whiteSpace(around: old.offset, in: oldText.string)
            let space = Self.whiteSpace(around: new.offset, in: text.string)
            guard (old.cell == nil) == (new.cell == nil), oldSpace.length > space.length, let path = logicalPath(for: new.path),
                  !onlyInSameText || TextPositionMap(from: oldText.string, to: text.string).recognizesLine(at: old.offset) else {
                return nil
            }
            text.replaceCharacters(in: space, with: oldText.attributedSubstring(from: oldSpace))
            // Projected text ends with a line break that isn't part of the content.
            text.deleteCharacters(in: NSRange(location: text.length - 1, length: 1))
            let content = MarkdownAttributedInlineDecoder.decode(text)
            var caret = MarkdownLogicalSelection(path: path, utf16Offset: space.location + old.offset - oldSpace.location)
            let block: MarkdownBlock
            if let cell = new.cell, case var .table(table) = new.block {
                table.setContent(content.flatMap(MarkdownTableCellSourceCodec.storedInlines), at: cell)
                block = .table(table)
                caret.path = .tableCell(table: path, row: cell.row, column: cell.column)
            } else if case let .heading(level, _) = new.block {
                block = .heading(level: level, content: content)
            } else {
                block = .paragraph(content)
            }
            return replacingBlock(at: new.path, with: block).map { MarkdownEditingResult(document: $0, selection: caret) }
        }

        /// Puts the paragraph after the block it followed, or before the one it preceded. A paragraph
        /// that was alone goes to the end.
        private func insertingBlankParagraph(_ old: CaretText, movedBy position: TextPositionMap, onlyInSameText: Bool) -> MarkdownEditingResult? {
            let isFirst = switch old.path.components.last {
                case .block(0),
                     .blockquoteBlock(0),
                     .itemBlock(0): true
                default: false
            }
            let neighbor = isFirst ? NSMaxRange(old.projectionRange) : old.projectionRange.location - 1
            let place = position(NSRange(location: neighbor, length: 0)).location
            let hasNeighbor = place < projection.index.projectionUTF16Length
            let goesBefore = isFirst && hasNeighbor
            guard !onlyInSameText || hasNeighbor && position.recognizesLine(at: neighbor),
                  let unit = projection.index.unit(atProjectionUTF16Offset: place) else {
                return nil
            }
            // The neighbor may hold the unit deeper inside, such as in a list.
            let path = EditorNodePath(Array(unit.path.components.prefix(old.path.components.count)))
            guard let block = blockAtPath(path), let logical = logicalPath(for: path) else {
                return nil
            }
            return MarkdownEditingResult(
                document: rewritingDocument([path: goesBefore ? [old.block, block] : [block, old.block]]),
                selection: MarkdownLogicalSelection(path: goesBefore ? logical : siblingPath(logical, offset: 1), utf16Offset: old.offset)
            )
        }

        /// The spaces and tabs before and after an offset.
        private static func whiteSpace(around offset: Int, in text: String) -> NSRange {
            let caret = String.Index(utf16Offset: offset, in: text)
            let before = text[..<caret].reversed().prefix(while: \.isMarkdownWhiteSpace).count
            let after = text[caret...].prefix(while: \.isMarkdownWhiteSpace).count
            return NSRange(location: offset - before, length: before + after)
        }
    }
#endif
