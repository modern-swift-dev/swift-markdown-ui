import Foundation

#if os(iOS) || os(visionOS)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

#if os(iOS) || os(visionOS) || canImport(AppKit)
    /// Selection and edits inside table cells.
    extension MarkdownEditingSession {
        /// Gives kept tables the cell focus a full projection would give their new attachments.
        func restoreTableSelections(in textStorage: NSTextStorage) {
            let range = NSRange(location: 0, length: textStorage.length)
            textStorage.enumerateAttribute(.attachment, in: range) { value, _, _ in
                guard let attachment = value as? MarkdownTableAttachment,
                      let path = attachment.pathReference?.path else {
                    return
                }
                attachment.controller.restoreSelection(activeTableSelection?.path == path ? activeTableSelection?.cell : nil)
            }
        }

        /// Gives table cells the text view's editability. New table attachments start editable.
        func updateTableEditability() {
            guard let textStorage = bridge?.markdownTextStorage else {
                return
            }
            let isEditable = isEditable
            textStorage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: textStorage.length)) { value, _, _ in
                (value as? MarkdownTableAttachment)?.controller.isEditable = isEditable
            }
        }

        func logicalSelection(for active: ActiveTableSelection) -> MarkdownLogicalSelection? {
            guard let tablePath = logicalPath(for: active.path) else {
                return nil
            }
            let row = switch active.cell.position.section {
                case .header: 0
                case let .body(row): row + 1
            }
            return MarkdownLogicalSelection(
                path: .tableCell(table: tablePath, row: row, column: active.cell.position.column),
                utf16Offset: active.cell.range.location,
                utf16Length: active.cell.range.length
            )
        }

        func tableSelection(for logical: MarkdownLogicalSelection) -> ActiveTableSelection? {
            guard case let .tableCell(tablePath, row, column) = logical.path else {
                return nil
            }
            let section: MarkdownTableCellPosition.Section = row == 0 ? .header : .body(row: row - 1)
            return ActiveTableSelection(
                path: editorPath(for: tablePath),
                cell: MarkdownTableCellSelection(
                    position: MarkdownTableCellPosition(section: section, column: column),
                    range: NSRange(location: logical.utf16Offset, length: logical.utf16Length)
                )
            )
        }

        func validated(
            _ active: ActiveTableSelection?,
            in document: MarkdownDocument
        ) -> ActiveTableSelection? {
            guard let active,
                  case let .table(table)? = leafBlock(at: active.path, in: document) else {
                return nil
            }
            let hasCell = switch active.cell.position.section {
                case .header:
                    table.header.cells.indices.contains(active.cell.position.column)
                case let .body(row):
                    table.rows.indices.contains(row)
                        && table.rows[row].cells.indices.contains(active.cell.position.column)
            }
            return hasCell ? active : nil
        }

        func replaceTable(at path: EditorNodePath, with table: MarkdownTable) {
            // Composed text that the session discards still changes its cell.
            guard isEditable, !isUpdatingBridge, let replacement = replacingBlock(at: path, with: .table(table)) else {
                return
            }
            var editedCell: MarkdownTableCellPosition?
            if case let .table(previous)? = blockAtPath(path),
               case let .cell(position) = MarkdownTablePresentationChange.difference(from: previous, to: table) {
                editedCell = position
            }
            applyTableReplacement(replacement, at: path, editedCell: editedCell)
        }

        var activeTableController: MarkdownTableController? {
            guard let active = activeTableSelection,
                  let unit = projection.index.unit(at: active.path), let storage = bridge?.markdownTextStorage,
                  unit.projectionRange.location < storage.length else {
                return nil
            }
            return (storage.attribute(.attachment, at: unit.projectionRange.location, effectiveRange: nil) as? MarkdownTableAttachment)?.controller
        }

        func updateTableTypingAttributes(for command: MarkdownEditorCommand) -> Bool {
            guard let controller = activeTableController, let bridge else {
                return false
            }
            let saved = bridge.markdownTypingAttributes
            bridge.markdownTypingAttributes = controller.activeTypingAttributes
            let handled = updateTypingAttributes(for: command, bridge: bridge)
            if handled {
                controller.setTypingAttributes(bridge.markdownTypingAttributes)
            }
            bridge.markdownTypingAttributes = saved
            return handled
        }
    }
#endif
