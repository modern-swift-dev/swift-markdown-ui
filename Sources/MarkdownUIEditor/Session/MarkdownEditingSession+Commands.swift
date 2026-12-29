import Foundation

#if os(iOS) || os(visionOS)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

#if os(iOS) || os(visionOS) || canImport(AppKit)
    /// Which commands apply to the selection, and commands that span blocks.
    extension MarkdownEditingSession {
        func canPerform(_ command: MarkdownEditorCommand) -> Bool {
            guard isEditable, let bridge, let range = bridge.markdownSelectedRanges.first else {
                return false
            }
            let isCaret = (activeTableSelection?.cell.range ?? range).length == 0
            switch command {
                case let .setLink(destination, title) where isCaret
                && linkAtSelection == MarkdownEditorLink(destination: destination, title: title):
                    return false
                case .toggleInline where isCaret,
                     .setLink where isCaret:
                    // The next typed text gets the style.
                    return activeTableSelection != nil || selectedUnits(in: range).contains(where: \.kind.holdsInlineStyles)
                case .removeLink where isCaret:
                    return isActive(command)
                case .convertBlock where activeTableSelection != nil,
                     .convertList where activeTableSelection != nil,
                     .insertTable where activeTableSelection != nil,
                     .insertThematicBreak where activeTableSelection != nil:
                    return false
                default:
                    break
            }
            if activeTableSelection == nil, command.spansBlocks, let selections = selectionsAcrossBlocks(in: range) {
                let removesStyle = isActive(command)
                return selections.contains {
                    (removesStyle || !hasStyle(of: command, at: $0, in: document))
                        && MarkdownEditingEngine.changesDocument(command, in: document, selection: $0)
                }
            }
            guard let selection = activeTableSelection.flatMap({ logicalSelection(for: $0) }) ?? logicalSelection(for: range) else {
                return false
            }
            return MarkdownEditingEngine.changesDocument(command, in: document, selection: selection)
        }

        /// Whether the selection can become a link or has one, which the link dialog edits.
        var canEditLink: Bool {
            canPerform(.setLink(destination: "", title: nil)) || canPerform(.removeLink)
        }

        /// The link at the selection, which the link dialog edits. A caret at a link's edge is outside it,
        /// and a selected range is in the link its first character is in.
        var linkAtSelection: MarkdownEditorLink? {
            guard let bridge else {
                return nil
            }
            let attributes = if let controller = activeTableController {
                controller.activeTypingAttributes
            } else if let range = bridge.markdownSelectedRanges.first, range.length > 0,
                      range.location < bridge.markdownTextStorage.length {
                bridge.markdownTextStorage.attributes(at: range.location, effectiveRange: nil)
            } else {
                bridge.markdownTypingAttributes
            }
            guard let destination = attributes[.markdownEditorLinkDestination] as? String else {
                return nil
            }
            return MarkdownEditorLink(destination: destination, title: attributes[.markdownEditorLinkTitle] as? String)
        }

        func isActive(_ command: MarkdownEditorCommand) -> Bool {
            guard let bridge, let range = bridge.markdownSelectedRanges.first else {
                return false
            }
            switch command {
                case let .toggleInline(style):
                    return inlineStyleIsActive(style, range: range)
                case .setLink,
                     .removeLink:
                    return linkAtSelection != nil
                case .convertBlock(.blockquote),
                     .convertList:
                    let selections = logicalSelections(in: range)
                    return !selections.isEmpty && selections.allSatisfy {
                        MarkdownEditingEngine.styleIsActive(command, in: document, selection: $0)
                    }
                case let .convertBlock(style):
                    return blockStyleIsActive(style, range: range)
                case let .setTableColumnAlignment(alignment):
                    guard let active = activeTableSelection, let controller = activeTableController,
                          controller.table.alignments.indices.contains(active.cell.position.column) else {
                        return false
                    }
                    return controller.table.alignments[active.cell.position.column] == alignment
                default: return false
            }
        }

        /// Whether every selected block has a style. Tables and rules can't have one, so they don't count.
        func blockStyleIsActive(_ style: MarkdownBlockStyle, range: NSRange) -> Bool {
            let units = selectedUnits(in: range).filter { $0.kind != .table && $0.kind != .thematicBreak }
            return !units.isEmpty && units.allSatisfy { unit in
                switch (style, unit.kind) {
                    case (.paragraph, .paragraph),
                         (.code, .codeBlock): true
                    case let (.heading(level), .heading(current)): level == current
                    default: false
                }
            }
        }

        /// The logical selection in each block a range touches, or at the caret.
        func logicalSelections(in range: NSRange) -> [MarkdownLogicalSelection] {
            guard range.length > 0 else {
                return logicalSelection(for: range).map { [$0] } ?? []
            }
            return selectedUnits(in: range).compactMap { unit in
                let start = max(range.location, unit.projectionRange.location)
                let end = min(NSMaxRange(range), unit.projectionRange.upperBound - 1)
                guard end >= start, let path = logicalPath(for: unit.path) else {
                    return nil
                }
                return MarkdownLogicalSelection(path: path, utf16Offset: start - unit.projectionRange.location, utf16Length: end - start)
            }
        }

        func inlineStyleIsActive(_ style: MarkdownInlineStyle, range: NSRange) -> Bool {
            let key: NSAttributedString.Key = switch style {
                case .strong: .markdownEditorStrong
                case .emphasis: .markdownEditorEmphasis
                case .strikethrough: .markdownEditorStrikethrough
                case .code: .markdownEditorCode
            }
            if let active = activeTableSelection, let controller = activeTableController {
                if active.cell.range.length == 0 {
                    return (controller.activeTypingAttributes[key] as? NSNumber)?.boolValue == true
                }
                guard let content = controller.table.content(at: active.cell.position) else {
                    return false
                }
                let cellContent = content.map(MarkdownTableCellSourceCodec.editableInline)
                return hasAttribute(key, in: projectedText(of: cellContent), ranges: [stylableRange(active.cell.range, in: cellContent)])
            }
            guard let bridge else {
                return false
            }
            let units = selectedUnits(in: range).filter(\.kind.holdsInlineStyles)
            if range.length == 0 {
                return !units.isEmpty && (bridge.markdownTypingAttributes[key] as? NSNumber)?.boolValue == true
            }
            return hasAttribute(key, in: bridge.markdownTextStorage, ranges: units.map { unit in
                let start = unit.projectionRange.location
                let selected = NSIntersectionRange(NSRange(location: start, length: max(0, unit.projectionRange.length - 1)), range)
                guard selected.length > 0, let content = leafBlock(at: unit.path).flatMap(MarkdownEditingEngine.inlineContent) else {
                    return selected
                }
                let stylable = stylableRange(NSRange(location: selected.location - start, length: selected.length), in: content)
                return NSRange(location: start + stylable.location, length: stylable.length)
            })
        }

        /// The part of a range in inline content that commands style.
        private func stylableRange(_ range: NSRange, in content: [MarkdownInline]) -> NSRange {
            NSRange(MarkdownEditingEngine.withoutPartialHTML(range.location ..< NSMaxRange(range), in: content))
        }

        /// Whether text in the ranges has an inline style, and all of it that can have the style does.
        func hasAttribute(_ key: NSAttributedString.Key, in text: NSAttributedString, ranges: [NSRange]) -> Bool {
            let string = text.string as NSString
            // Whitespace does not count, and neither do images for code, which can't hold them.
            let counted = key == .markdownEditorCode ? Self.nonWhitespaceCharacters.subtracting(["\u{FFFC}"]) : Self.nonWhitespaceCharacters
            var isFound = false
            for range in ranges where range.length > 0 {
                guard NSMaxRange(range) <= text.length else {
                    return false
                }
                var isMissing = false
                text.enumerateAttribute(key, in: range) { value, run, stop in
                    if (value as? NSNumber)?.boolValue == true {
                        isFound = true
                    } else if string.rangeOfCharacter(from: counted, range: run).location != NSNotFound {
                        // Scans in place instead of copying each run.
                        isMissing = true
                        stop.pointee = true
                    }
                }
                if isMissing {
                    return false
                }
            }
            return isFound
        }

        func selectedUnits(in range: NSRange) -> [ProjectionUnit] {
            if range.length == 0 {
                return projection.index.unit(atProjectionUTF16Offset: range.location).map { [$0] } ?? []
            }
            return projection.index.units(intersecting: ProjectionUTF16Range(range))
        }

        /// The selection in each block of a range over several blocks, or nil for a range in one block.
        private func selectionsAcrossBlocks(in range: NSRange) -> [MarkdownLogicalSelection]? {
            let selections = logicalSelections(in: range)
            return selections.count > 1 ? selections : nil
        }

        /// Whether one block of a selection already has a command's style. A command that adds its style to a
        /// mixed selection skips such blocks, instead of removing the style there.
        private func hasStyle(of command: MarkdownEditorCommand, at selection: MarkdownLogicalSelection, in document: MarkdownDocument) -> Bool {
            if case let .toggleInline(style) = command {
                return projectionRange(for: selection).map { $0.length > 0 && inlineStyleIsActive(style, range: $0) } ?? false
            }
            return MarkdownEditingEngine.styleIsActive(command, in: document, selection: selection)
        }

        func performAcrossBlocks(_ command: MarkdownEditorCommand, selection: NSRange) -> Bool {
            guard command.spansBlocks, let bridge, let selections = selectionsAcrossBlocks(in: selection) else {
                return false
            }
            if case let .convertBlock(.code(info)) = command {
                replaceWithCodeBlocks(selectedUnits(in: selection), info: info, selection: selection)
                return true
            }
            let removesStyle = isActive(command)
            var replacement = document
            if case let .convertList(style) = command, !removesStyle {
                replacement = MarkdownEditingEngine.convertToOneList(style, document, leaves: selections.map(\.path))
            } else {
                for selection in selections.reversed() where removesStyle || !hasStyle(of: command, at: selection, in: replacement) {
                    replacement = MarkdownEditingEngine.apply(command, to: replacement, selection: selection).document
                }
            }
            guard replacement != document else {
                return true
            }
            // Converted text can be shorter, so the selection keeps its distance from the end of the document.
            let trailing = projection.index.projectionUTF16Length - NSMaxRange(selection)
            commit(replacement, selectedRanges: [NSRange(
                location: selection.location,
                length: max(0, projection.index.projectionUTF16Length - trailing - selection.location)
            )])
            return true
        }

        /// Turns the text blocks among `units` into code blocks, keeping the same text selected.
        ///
        /// Neighbours in one container become one block with a line for each. Existing code blocks stay
        /// separate and take at most a new language, and tables and rules stay as they are.
        private func replaceWithCodeBlocks(_ units: [ProjectionUnit], info: String?, selection: NSRange) {
            var replacements: [EditorNodePath: [MarkdownBlock]] = [:]
            var run: (first: EditorNodePath, last: MarkdownLogicalPath, contents: [String])?
            // How far the converted text before the current unit moved, and the moved selection ends.
            var shift = 0
            let ends = [selection.location, NSMaxRange(selection)]
            var movedEnds = ends

            func finishRun() {
                guard let finished = run else {
                    return
                }
                var content = finished.contents.joined(separator: "\n")
                // Several lines end with a line break, as in a code block read from Markdown.
                if finished.contents.count > 1, !content.hasSuffix("\n") {
                    content += "\n"
                    shift += 1
                }
                replacements[finished.first] = [.codeBlock(info: info, content: content)]
                run = nil
            }

            for unit in units {
                guard let block = leafBlock(at: unit.path), let path = logicalPath(for: unit.path) else {
                    continue
                }
                let converted = MarkdownEditingEngine.codeBlock(from: block, info: info)
                let joins = unit.kind != .codeBlock && converted != nil && run.map { siblingPath($0.last, offset: 1) == path } == true
                if !joins {
                    finishRun()
                }
                let start = unit.projectionRange.location
                let length = unit.projectionRange.length - 1
                for index in ends.indices where ends[index] >= start {
                    let local = min(ends[index] - start, length)
                    movedEnds[index] = ends[index] + shift + MarkdownEditingEngine.codeOffset(local, in: block) - local
                }
                guard let converted, case let .codeBlock(_, content) = converted else {
                    continue
                }
                if unit.kind == .codeBlock {
                    replacements[unit.path] = [converted]
                    continue
                }
                if joins {
                    run?.contents.append(content)
                    run?.last = path
                    replacements[unit.path] = []
                } else {
                    run = (unit.path, path, [content])
                }
                shift += content.utf16.count - length
            }
            finishRun()
            let replacement = rewritingDocument(replacements)
            guard replacement != document else {
                return
            }
            commit(replacement, selectedRanges: [NSRange(location: movedEnds[0], length: movedEnds[1] - movedEnds[0])])
        }
    }

    private extension MarkdownEditorCommand {
        /// Whether the command changes every block of a selection over several blocks, not just the first.
        var spansBlocks: Bool {
            switch self {
                case .toggleInline,
                     .setLink,
                     .removeLink,
                     .convertBlock,
                     .convertList: true
                case .toggleTask,
                     .indent,
                     .outdent,
                     .insertThematicBreak,
                     .insertTable,
                     .insertTableRow,
                     .deleteTableRow,
                     .moveTableRow,
                     .insertTableColumn,
                     .deleteTableColumn,
                     .moveTableColumn,
                     .setTableColumnAlignment,
                     .insertImage: false
            }
        }
    }

    private extension ProjectionUnit.Kind {
        /// Paragraphs and headings: the blocks whose text can have inline styles and links.
        var holdsInlineStyles: Bool {
            switch self {
                case .paragraph,
                     .heading: true
                case .codeBlock,
                     .table,
                     .thematicBreak,
                     .htmlBlock: false
            }
        }
    }
#endif
