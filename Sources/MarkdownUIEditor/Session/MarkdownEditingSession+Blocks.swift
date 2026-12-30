import Foundation

#if os(iOS) || os(visionOS)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

#if os(iOS) || os(visionOS) || canImport(AppKit)
    /// Finding and replacing blocks by path.
    extension MarkdownEditingSession {
        func replaceImage(at path: EditorNodePath, with metadata: MarkdownImageMetadata) {
            guard case let .block(rootIndex)? = path.components.first,
                  document.blocks.indices.contains(rootIndex),
                  let block = replacingImage(
                      in: document.blocks[rootIndex],
                      components: Array(path.components.dropFirst()),
                      metadata: metadata
                  ) else {
                return
            }
            var replacement = document
            replacement.blocks[rootIndex] = block
            applyObjectReplacement(replacement)
        }

        /// Returns the document with another block at a path, without the inline styles that nest too deeply there.
        func replacingBlock(at path: EditorNodePath, with replacement: MarkdownBlock) -> MarkdownDocument? {
            let replacement = [replacement].limitingNesting(to: path.remainingNestingLevels).first ?? replacement
            guard case let .block(rootIndex)? = path.components.first,
                  document.blocks.indices.contains(rootIndex) else {
                return nil
            }
            var updated = document
            let remaining = Array(path.components.dropFirst())
            if remaining.isEmpty {
                updated.blocks[rootIndex] = replacement
            } else {
                guard let root = replacingNestedLeaf(
                    in: updated.blocks[rootIndex],
                    components: remaining,
                    with: replacement
                ) else {
                    return nil
                }
                updated.blocks[rootIndex] = root
            }
            return updated
        }

        func applyObjectReplacement(_ replacement: MarkdownDocument) {
            guard replacement != document else {
                return
            }
            commit(replacement, selectedRanges: bridge?.markdownSelectedRanges ?? [])
        }

        func replacingRichContent(
            in block: MarkdownBlock,
            with attributedContent: NSAttributedString
        ) -> MarkdownBlock? {
            switch block {
                case .paragraph:
                    .paragraph(MarkdownAttributedInlineDecoder.decode(attributedContent))
                case let .heading(level, _):
                    .heading(level: level, content: MarkdownAttributedInlineDecoder.decode(attributedContent))
                case let .codeBlock(info, _):
                    .codeBlock(info: info, content: attributedContent.string)
                case .html:
                    .html(attributedContent.string)
                case .blockquote,
                     .list,
                     .table,
                     .thematicBreak:
                    nil
            }
        }

        func replacingInlineContent(
            of block: MarkdownBlock,
            with content: [MarkdownInline]
        ) -> MarkdownBlock {
            switch block {
                case .paragraph:
                    .paragraph(content)
                case let .heading(level, _):
                    .heading(level: level, content: content)
                default:
                    block
            }
        }

        func replacingNestedLeaf(
            in block: MarkdownBlock,
            components: [EditorNodePath.Component],
            with replacement: MarkdownBlock
        ) -> MarkdownBlock? {
            guard let first = components.first else {
                return replacement
            }
            switch first {
                case let .blockquoteBlock(child):
                    guard case var .blockquote(children) = block, children.indices.contains(child),
                          let nested = replacingNestedLeaf(
                              in: children[child],
                              components: Array(components.dropFirst()),
                              with: replacement
                          ) else {
                        return nil
                    }
                    children[child] = nested
                    return .blockquote(children)
                case let .listItem(item):
                    guard components.count >= 2, case let .itemBlock(blockIndex) = components[1],
                          case var .list(list) = block, list.items.indices.contains(item),
                          list.items[item].blocks.indices.contains(blockIndex),
                          let nested = replacingNestedLeaf(
                              in: list.items[item].blocks[blockIndex],
                              components: Array(components.dropFirst(2)),
                              with: replacement
                          ) else {
                        return nil
                    }
                    list.items[item].blocks[blockIndex] = nested
                    return .list(list)
                default:
                    return nil
            }
        }

        func replacingImage(
            in block: MarkdownBlock,
            components: [EditorNodePath.Component],
            metadata: MarkdownImageMetadata
        ) -> MarkdownBlock? {
            guard let first = components.first else {
                return nil
            }
            switch first {
                case let .blockquoteBlock(child):
                    guard case var .blockquote(children) = block,
                          children.indices.contains(child),
                          let updated = replacingImage(
                              in: children[child],
                              components: Array(components.dropFirst()),
                              metadata: metadata
                          ) else {
                        return nil
                    }
                    children[child] = updated
                    return .blockquote(children)
                case let .listItem(item):
                    guard components.count >= 2,
                          case let .itemBlock(blockIndex) = components[1],
                          case var .list(list) = block,
                          list.items.indices.contains(item),
                          list.items[item].blocks.indices.contains(blockIndex),
                          let updated = replacingImage(
                              in: list.items[item].blocks[blockIndex],
                              components: Array(components.dropFirst(2)),
                              metadata: metadata
                          ) else {
                        return nil
                    }
                    list.items[item].blocks[blockIndex] = updated
                    return .list(list)
                case let .inline(index):
                    switch block {
                        case let .paragraph(existingContent):
                            var content = existingContent
                            guard let updated = replacingImage(
                                in: content,
                                index: index,
                                components: Array(components.dropFirst()),
                                metadata: metadata
                            ) else {
                                return nil
                            }
                            content = updated
                            return .paragraph(content)
                        case let .heading(level, content):
                            guard let updated = replacingImage(
                                in: content,
                                index: index,
                                components: Array(components.dropFirst()),
                                metadata: metadata
                            ) else {
                                return nil
                            }
                            return .heading(level: level, content: updated)
                        default:
                            return nil
                    }
                default:
                    return nil
            }
        }

        func replacingImage(
            in inlines: [MarkdownInline],
            index: Int,
            components: [EditorNodePath.Component],
            metadata: MarkdownImageMetadata
        ) -> [MarkdownInline]? {
            guard inlines.indices.contains(index) else {
                return nil
            }
            var updated = inlines
            if components.isEmpty {
                guard case let .image(_, _, children) = updated[index] else {
                    return nil
                }
                updated[index] = .image(
                    source: metadata.source,
                    title: metadata.title,
                    children: MarkdownImageMetadata.altText(for: children) == metadata.altText ? children : [.text(metadata.altText)]
                )
                return updated
            }
            guard case let .inlineChild(childIndex) = components[0],
                  let replacement = replacingImage(
                      in: updated[index],
                      childIndex: childIndex,
                      components: Array(components.dropFirst()),
                      metadata: metadata
                  ) else {
                return nil
            }
            updated[index] = replacement
            return updated
        }

        func replacingImage(
            in inline: MarkdownInline,
            childIndex: Int,
            components: [EditorNodePath.Component],
            metadata: MarkdownImageMetadata
        ) -> MarkdownInline? {
            func replace(in children: [MarkdownInline]) -> [MarkdownInline]? {
                replacingImage(in: children, index: childIndex, components: components, metadata: metadata)
            }
            switch inline {
                case let .emphasis(children):
                    return replace(in: children).map(MarkdownInline.emphasis)
                case let .strong(children):
                    return replace(in: children).map(MarkdownInline.strong)
                case let .strikethrough(children):
                    return replace(in: children).map(MarkdownInline.strikethrough)
                case let .link(destination, title, children):
                    return replace(in: children).map {
                        .link(destination: destination, title: title, children: $0)
                    }
                default:
                    return nil
            }
        }

        func projectionKind(at path: EditorNodePath, in document: MarkdownDocument) -> ProjectionUnit.Kind? {
            guard let block = leafBlock(at: path, in: document) else {
                return nil
            }
            return switch block {
                case .paragraph: .paragraph
                case let .heading(level, _): .heading(level)
                case .codeBlock: .codeBlock
                case .html: .htmlBlock
                case .table: .table
                case .thematicBreak: .thematicBreak
                case .blockquote,
                     .list: nil
            }
        }

        func leafBlock(at path: EditorNodePath) -> MarkdownBlock? {
            leafBlock(at: path, in: document)
        }

        func leafBlock(at path: EditorNodePath, in document: MarkdownDocument) -> MarkdownBlock? {
            guard let block = blockAtPath(path, in: document) else {
                return nil
            }
            switch block {
                case .paragraph,
                     .heading,
                     .codeBlock,
                     .html,
                     .table,
                     .thematicBreak:
                    return block
                case .blockquote,
                     .list:
                    return nil
            }
        }

        func logicalSelection(for range: NSRange) -> MarkdownLogicalSelection? {
            guard let unit = projection.index.unit(atProjectionUTF16Offset: range.location),
                  let path = logicalPath(for: unit.path) else {
                return nil
            }
            let contentEnd = max(unit.projectionRange.location, unit.projectionRange.upperBound - 1)
            let relativeLocation = max(0, min(range.location, contentEnd) - unit.projectionRange.location)
            let relativeEnd = max(relativeLocation, min(NSMaxRange(range), contentEnd) - unit.projectionRange.location)
            return MarkdownLogicalSelection(
                path: path,
                utf16Offset: relativeLocation,
                utf16Length: relativeEnd - relativeLocation
            )
        }

        func logicalPath(for path: EditorNodePath) -> MarkdownLogicalPath? {
            guard case let .block(index)? = path.components.first else {
                return nil
            }
            var result = MarkdownLogicalPath.block(index)
            var componentIndex = 1
            while componentIndex < path.components.count {
                switch path.components[componentIndex] {
                    case let .blockquoteBlock(child):
                        result = .blockquote(parent: result, child: child)
                        componentIndex += 1
                    case let .listItem(item):
                        guard componentIndex + 1 < path.components.count,
                              case let .itemBlock(block) = path.components[componentIndex + 1] else {
                            return nil
                        }
                        result = .listItemBlock(list: result, item: item, block: block)
                        componentIndex += 2
                    default:
                        return nil
                }
            }
            return result
        }

        func projectionRange(for selection: MarkdownLogicalSelection) -> NSRange? {
            let projectedPath = switch selection.path {
                case let .tableCell(table, _, _): table
                default: selection.path
            }
            // Logical and editor paths convert one-to-one, so a direct lookup finds the same leaf.
            guard let unit = projection.index.unit(at: editorPath(for: projectedPath)) else {
                return nil
            }
            if case .tableCell = selection.path {
                return NSRange(location: unit.projectionRange.location, length: 0)
            }
            let location = min(unit.projectionRange.location + selection.utf16Offset, unit.projectionRange.upperBound)
            let length = min(selection.utf16Length, unit.projectionRange.upperBound - location)
            return NSRange(location: location, length: length)
        }

        func editorPath(for path: MarkdownLogicalPath) -> EditorNodePath {
            switch path {
                case let .block(index): EditorNodePath([.block(index)])
                case let .blockquote(parent, child): editorPath(for: parent).appending(.blockquoteBlock(child))
                case let .listItemBlock(list, item, block): editorPath(for: list).appending(.listItem(item)).appending(.itemBlock(block))
                case let .tableCell(table, _, _): editorPath(for: table)
            }
        }

        func blockAtPath(_ path: EditorNodePath) -> MarkdownBlock? {
            blockAtPath(path, in: document)
        }

        func blockAtPath(_ path: EditorNodePath, in document: MarkdownDocument) -> MarkdownBlock? {
            guard case let .block(index)? = path.components.first, document.blocks.indices.contains(index) else {
                return nil
            }
            var block = document.blocks[index]
            var offset = 1
            while offset < path.components.count {
                switch path.components[offset] {
                    case let .blockquoteBlock(child):
                        guard case let .blockquote(children) = block, children.indices.contains(child) else {
                            return nil
                        }
                        block = children[child]; offset += 1
                    case let .listItem(item):
                        guard case let .list(list) = block, list.items.indices.contains(item), offset + 1 < path.components.count,
                              case let .itemBlock(child) = path.components[offset + 1], list.items[item].blocks.indices.contains(child) else {
                            return nil
                        }
                        block = list.items[item].blocks[child]; offset += 2
                    default: return nil
                }
            }
            return block
        }

        /// Applies replacements to original structural paths, pruning only removed containers. An item whose
        /// text is removed before a nested list gives its place to the nested items, so no bullet stays without text.
        ///
        /// A list that replaces text of `splitItem` adds its items to the list around that item, instead of
        /// staying nested in it.
        func rewritingDocument(_ replacements: [EditorNodePath: [MarkdownBlock]], splittingItem splitItem: EditorNodePath? = nil) -> MarkdownDocument {
            func visit(_ block: MarkdownBlock, at path: EditorNodePath) -> [MarkdownBlock] {
                if let replacement = replacements[path] {
                    return replacement
                }
                switch block {
                    case let .blockquote(children):
                        let updated = children.enumerated().flatMap { visit($0.element, at: path.appending(.blockquoteBlock($0.offset))) }
                        return updated.isEmpty ? [] : [.blockquote(updated)]
                    case var .list(list):
                        list.items = list.items.enumerated().flatMap { index, item -> [MarkdownListItem] in
                            let blocks = item.blocks.enumerated().map { visit($0.element, at: path.appending(.listItem(index)).appending(.itemBlock($0.offset))) }
                            guard let firstKept = blocks.firstIndex(where: { !$0.isEmpty }) else {
                                return []
                            }
                            let updated = MarkdownListItem(taskState: item.taskState, blocks: Array(blocks.joined()))
                            if path.appending(.listItem(index)) == splitItem {
                                return MarkdownEditingEngine.splittingAtFirstList(updated)
                            }
                            // A list that replaced the item's text, such as a pasted one, stays nested.
                            return firstKept > 0 ? MarkdownEditingEngine.promotingChildren(of: updated) : [updated]
                        }
                        return list.items.isEmpty ? [] : [.list(list)]
                    default: return [block]
                }
            }
            let blocks = document.blocks.enumerated().flatMap { visit($0.element, at: EditorNodePath([.block($0.offset)])) }
            return Self.editableDocument(MarkdownEditingEngine.loosened(MarkdownDocument(blocks: blocks)))
        }
    }
#endif
