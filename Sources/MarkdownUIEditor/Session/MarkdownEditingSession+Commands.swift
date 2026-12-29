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
            if case .toggleInline = command {
                return activeTableSelection != nil || selectedUnits(in: range).contains { $0.kind != .table && $0.kind != .thematicBreak && $0.kind != .codeBlock && $0.kind != .htmlBlock }
            }
            if case .setLink = command {
                return canPerform(.toggleInline(.strong))
            }
            if case .removeLink = command, range.length == 0 {
                return isActive(command)
            }
            guard let selection = activeTableSelection.flatMap({ logicalSelection(for: $0) }) ?? logicalSelection(for: range) else {
                return false
            }
            switch command {
                case .convertBlock(.code):
                    // Tables and rules have no text to show as code.
                    return activeTableSelection == nil
                        && selectedUnits(in: range).contains { $0.kind != .table && $0.kind != .thematicBreak }
                case .convertBlock,
                     .convertList,
                     .insertImage,
                     .insertTable,
                     .insertThematicBreak:
                    return activeTableSelection == nil
                default:
                    return MarkdownEditingEngine.mayChange(command, selection: selection)
                        && MarkdownEditingEngine.apply(command, to: document, selection: selection).document != document
            }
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
                    return (activeTableController?.activeTypingAttributes ?? bridge.markdownTypingAttributes)[.markdownEditorLinkDestination] != nil
                case .convertBlock(.heading),
                     .convertBlock(.blockquote),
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

        func blockStyleIsActive(_ style: MarkdownBlockStyle, range: NSRange) -> Bool {
            guard let unit = projection.index.unit(atProjectionUTF16Offset: range.location),
                  let block = leafBlock(at: unit.path) else {
                return false
            }
            switch (style, block) {
                case (.paragraph, .paragraph): return true
                case (.code, .codeBlock): return true
                default: return false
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
                let row: MarkdownTableRow
                switch active.cell.position.section {
                    case .header: row = controller.table.header
                    case let .body(index):
                        guard controller.table.rows.indices.contains(index) else {
                            return false
                        }
                        row = controller.table.rows[index]
                }
                guard row.cells.indices.contains(active.cell.position.column) else {
                    return false
                }
                return hasAttribute(key, in: projectedText(of: row.cells[active.cell.position.column].content), range: active.cell.range)
            }
            guard let bridge else {
                return false
            }
            if range.length == 0 {
                return (bridge.markdownTypingAttributes[key] as? NSNumber)?.boolValue == true
            }
            let units = selectedUnits(in: range)
            return !units.isEmpty && units.allSatisfy { unit in
                let content = NSRange(location: unit.projectionRange.location, length: max(0, unit.projectionRange.length - 1))
                let intersection = NSIntersectionRange(content, range)
                return intersection.length == 0 || hasAttribute(key, in: bridge.markdownTextStorage, range: intersection)
            }
        }

        func hasAttribute(_ key: NSAttributedString.Key, in text: NSAttributedString, range: NSRange) -> Bool {
            guard range.length > 0, NSMaxRange(range) <= text.length else {
                return false
            }
            let string = text.string as NSString
            var enabled = true
            text.enumerateAttribute(key, in: range) { value, run, stop in
                // Whitespace-only runs do not count. Scan in place instead of copying each run.
                if (value as? NSNumber)?.boolValue != true,
                   string.rangeOfCharacter(from: Self.nonWhitespaceCharacters, range: run).location != NSNotFound {
                    enabled = false
                    stop.pointee = true
                }
            }
            return enabled
        }

        func selectedUnits(in range: NSRange) -> [ProjectionUnit] {
            if range.length == 0 {
                return projection.index.unit(atProjectionUTF16Offset: range.location).map { [$0] } ?? []
            }
            return projection.index.units(intersecting: ProjectionUTF16Range(range))
        }

        func performAcrossBlocks(_ command: MarkdownEditorCommand, selection: NSRange) -> Bool {
            let units = selectedUnits(in: selection)
            guard units.count > 1 else {
                return false
            }
            switch command {
                case .toggleInline,
                     .setLink,
                     .removeLink,
                     .convertBlock,
                     .convertList: break
                default: return false
            }
            guard let bridge else {
                return false
            }
            if case let .convertBlock(.code(info)) = command {
                replaceWithCodeBlocks(units, info: info, selection: selection)
                return true
            }
            var replacement = document
            if case let .convertList(style) = command, units.allSatisfy({ $0.path.components.count == 1 }),
               case let .block(firstIndex) = units[0].path.components[0], case let .block(lastIndex) = units[units.count - 1].path.components[0] {
                let items = replacement.blocks[firstIndex ... lastIndex].map { MarkdownListItem(taskState: style == .task ? .unchecked : nil, blocks: [$0]) }
                let kind: MarkdownListKind = if case let .ordered(start) = style {
                    .ordered(start: start)
                } else {
                    .unordered
                }
                replacement.blocks.replaceSubrange(firstIndex ... lastIndex, with: [.list(MarkdownList(kind: kind, isTight: true, items: items))])
            } else {
                let allStyled = if case let .toggleInline(style) = command {
                    inlineStyleIsActive(style, range: selection)
                } else {
                    logicalSelections(in: selection).allSatisfy { MarkdownEditingEngine.styleIsActive(command, in: document, selection: $0) }
                }
                for unit in units.reversed() {
                    let start = max(selection.location, unit.projectionRange.location)
                    let end = min(NSMaxRange(selection), unit.projectionRange.upperBound - 1)
                    guard end >= start, let path = logicalPath(for: unit.path) else {
                        continue
                    }
                    if case let .toggleInline(style) = command, !allStyled, inlineStyleIsActive(style, range: NSRange(location: start, length: end - start)) {
                        continue
                    }
                    let logical = MarkdownLogicalSelection(path: path, utf16Offset: start - unit.projectionRange.location, utf16Length: end - start)
                    // A mixed selection applies the style only where it is missing, instead of removing it elsewhere.
                    if !allStyled, MarkdownEditingEngine.styleIsActive(command, in: replacement, selection: logical) {
                        continue
                    }
                    replacement = MarkdownEditingEngine.apply(command, to: replacement, selection: logical).document
                }
            }
            guard replacement != document else {
                return true
            }
            commit(replacement, selectedRanges: bridge.markdownSelectedRanges)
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
#endif
