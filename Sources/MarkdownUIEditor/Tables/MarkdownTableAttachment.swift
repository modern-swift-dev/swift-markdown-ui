import Foundation
internal import MarkdownUICore
import UniformTypeIdentifiers

#if os(iOS) || os(visionOS)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

private let tableContextCommands: [(String, MarkdownEditorCommand)] = [
    (localized("Add row"), .insertTableRow),
    (localized("Delete row"), .deleteTableRow),
    (localized("Move row up"), .moveTableRow(.backward)),
    (localized("Move row down"), .moveTableRow(.forward)),
    (localized("Add column"), .insertTableColumn),
    (localized("Delete column"), .deleteTableColumn),
    (localized("Move column left"), .moveTableColumn(.backward)),
    (localized("Move column right"), .moveTableColumn(.forward)),
    (localized("Align left"), .setTableColumnAlignment(.left)),
    (localized("Align center"), .setTableColumnAlignment(.center)),
    (localized("Align right"), .setTableColumnAlignment(.right))
]

/// The address of a cell in a rendered table attachment.
public struct MarkdownTableCellPosition: Hashable, Sendable {
    /// Chooses the header or a zero-based body row.
    public enum Section: Hashable, Sendable {
        /// The table header.
        case header
        /// A zero-based body row.
        case body(row: Int)
    }

    /// Header or body row containing the cell.
    public var section: Section
    /// Zero-based column index.
    public var column: Int

    /// Creates a cell address.
    public init(section: Section, column: Int) {
        self.section = section
        self.column = column
    }
}

/// The visual role of a row in a table attachment.
public enum MarkdownTableRowKind: Hashable, Sendable {
    /// The header row.
    case header
    /// A body row.
    case body
}

/// The cells a table mutation changed, so a grid can update only those cells.
enum MarkdownTablePresentationChange: Equatable {
    case cell(MarkdownTableCellPosition)
    case insertedRow(Int)
    case removedRow(Int)
    case insertedColumn(Int)
    case removedColumn(Int)
    case reload

    /// The one cell, row, or column change that turns `old` into `new`, or `.reload`.
    static func difference(from old: MarkdownTable, to new: MarkdownTable) -> Self {
        guard old.isRectangular, new.isRectangular else {
            return .reload
        }
        switch (new.rows.count - old.rows.count, new.alignments.count - old.alignments.count) {
            case (0, 0):
                guard old.alignments == new.alignments else {
                    return .reload
                }
                let rows = [old.header] + old.rows
                let changed = zip(rows, [new.header] + new.rows).enumerated().flatMap { row, pair in
                    pair.0.cells.indices.filter { pair.0.cells[$0] != pair.1.cells[$0] }.map { column in
                        MarkdownTableCellPosition(section: row == 0 ? .header : .body(row: row - 1), column: column)
                    }
                }
                return changed.count == 1 ? .cell(changed[0]) : .reload
            case (1, 0) where old.header == new.header && old.alignments == new.alignments:
                return insertedIndex(in: new.rows, comparedTo: old.rows).map(insertedRow) ?? .reload
            case (-1, 0) where old.header == new.header && old.alignments == new.alignments:
                return insertedIndex(in: old.rows, comparedTo: new.rows).map(removedRow) ?? .reload
            case (0, 1):
                return insertedIndex(in: new.columns, comparedTo: old.columns).map(insertedColumn) ?? .reload
            case (0, -1):
                return insertedIndex(in: old.columns, comparedTo: new.columns).map(removedColumn) ?? .reload
            default:
                return .reload
        }
    }

    /// The index of the one element `longer` adds to `shorter`, if that is their only difference.
    private static func insertedIndex<Element: Equatable>(in longer: [Element], comparedTo shorter: [Element]) -> Int? {
        let index = zip(longer, shorter).prefix { $0 == $1 }.count
        guard longer.count == shorter.count + 1,
              longer[(index + 1)...].elementsEqual(shorter[index...]) else {
            return nil
        }
        return index
    }
}

/// The texts of some table cells without regard to case, which tell how alike rows, columns or tables are.
struct MarkdownTableCellTexts {
    private let counts: [String: Int]
    private let total: Int

    init(_ cells: [MarkdownTableCell]) {
        self.counts = cells.reduce(into: [:]) { $0[MarkdownEditingEngine.plainText($1.content).lowercased(), default: 0] += 1 }
        self.total = cells.count
    }

    init(_ table: MarkdownTable) {
        self.init(table.header.cells + table.rows.flatMap(\.cells))
    }

    private func sharedCount(with other: Self) -> Int {
        counts.reduce(0) { $0 + min($1.value, other.counts[$1.key] ?? 0) }
    }

    func isMostly(in other: Self) -> Bool {
        total > 0 && sharedCount(with: other) * 2 >= total
    }

    func similarity(to other: Self) -> Int {
        max(PairSimilarity.weak, PairSimilarity.partial(sharedCount(with: other), of: max(total, other.total)))
    }
}

extension MarkdownTable {
    /// Where a cell of this table is in a changed version of the table, or nil when it was removed.
    func position(of position: MarkdownTableCellPosition, in changed: Self) -> MarkdownTableCellPosition? {
        var table = self
        var changed = changed
        table.pad(toColumnCount: columnCount)
        changed.pad(toColumnCount: changed.columnCount)
        guard table.content(at: position) != nil,
              let column = Self.paired(table.columns, changed.columns, cells: \.cells)[position.column] else {
            return nil
        }
        switch position.section {
            case .header:
                return MarkdownTableCellPosition(section: .header, column: column)
            case let .body(row):
                return Self.paired(table.rows, changed.rows, cells: \.cells)[row].map {
                    MarkdownTableCellPosition(section: .body(row: $0), column: column)
                }
        }
    }

    private static func paired<Part: Equatable>(_ old: [Part], _ new: [Part], cells: (Part) -> [MarkdownTableCell]) -> [Int?] {
        let oldTexts = old.map { MarkdownTableCellTexts(cells($0)) }
        let newTexts = new.map { MarkdownTableCellTexts(cells($0)) }
        return pairedIndices(old.count, new.count) {
            old[$0] == new[$1] ? PairSimilarity.same : oldTexts[$0].similarity(to: newTexts[$1])
        }
    }
}

private struct MarkdownTableColumn: Equatable {
    var alignment: MarkdownTableAlignment
    var cells: [MarkdownTableCell]
}

private extension MarkdownTable {
    /// Whether every row has one cell per column, as grids show it.
    var isRectangular: Bool {
        !alignments.isEmpty && header.cells.count == alignments.count
            && rows.allSatisfy { $0.cells.count == alignments.count }
    }

    var columns: [MarkdownTableColumn] {
        alignments.indices.map { column in
            MarkdownTableColumn(alignment: alignments[column], cells: [header.cells[column]] + rows.map { $0.cells[column] })
        }
    }
}

/// The native caret or selection owned by one editable table cell.
struct MarkdownTableCellSelection: Equatable, Sendable {
    var position: MarkdownTableCellPosition
    var range: NSRange
}

func clamped(_ range: NSRange, toUTF16Length length: Int) -> NSRange {
    let location = min(max(0, range.location), length)
    return NSRange(location: location, length: min(max(0, range.length), length - location))
}

/// Mutable table state shared by an attachment and its native view provider.
@MainActor public final class MarkdownTableController {
    /// Current table model. Mutations preserve rectangular cell arrays.
    public private(set) var table: MarkdownTable
    /// Callback invoked after a table mutation.
    public var onChange: ((MarkdownTable) -> Void)?
    /// Current nested text selection, when a table cell owns first responder.
    private(set) var activeSelection: MarkdownTableCellSelection?
    /// Reports nested focus changes to the enclosing editor session.
    var onSelectionChange: ((MarkdownTableCellSelection?) -> Void)?

    /// The levels of nesting that the table has left where it is in its document.
    var remainingNestingLevels = MarkdownCMark.maximumNestingDepth

    // The grid owns presentation updates; the document owner retains onChange.
    var onPresentationChange: ((MarkdownTablePresentationChange) -> Void)?
    var activeTypingAttributes: [NSAttributedString.Key: Any] = [:]
    var onTypingAttributesChange: (([NSAttributedString.Key: Any]) -> Void)?
    /// Focuses the active selection's cell in a grid that stayed on screen.
    var onFocusRequest: (() -> Void)?
    /// Commits text that an input method is composing in a cell of the grid.
    var commitComposition: (() -> Void)?
    /// Whether an input method is composing text in a cell of the grid.
    var isComposing: (() -> Bool)?
    /// The texts that the cells of the grid show.
    var cellTexts: (() -> [NSAttributedString])?
    /// Runs once, after the text being composed in a cell is committed or cancelled.
    var onCompositionEnd: (() -> Void)?
    /// Whether the grid's cells accept edits, following the enclosing text view.
    var isEditable = true {
        didSet {
            if isEditable != oldValue {
                onEditabilityChange?()
            }
        }
    }

    var onEditabilityChange: (() -> Void)?
    /// Moves keyboard focus into a cell of a grid on screen, to the start of its text or, moving
    /// backward, to the end.
    var onCellEntry: ((MarkdownTableCellPosition, MarkdownMoveDirection) -> Void)?
    /// Whether a presented table still needs its owner's cell selection focused.
    private var needsFocusAfterPresentation = false
    /// Cells whose text is replaced move their carets, which is not a user selection.
    fileprivate private(set) var isPresenting = false
    /// The grid most recently loaded for this table and the layout showing it.
    private var loadedGrid: (view: AnyObject, textLayoutManager: ObjectIdentifier)?
    #if os(iOS) || os(visionOS) || canImport(AppKit)
        /// The editor theme and image loading that cell text is projected with.
        fileprivate(set) var cellConfiguration = MarkdownTableCellConfiguration()
        /// The link set at a cell's caret, until the caret moves away.
        var caretLink: (position: MarkdownTableCellPosition, link: CaretLink)?
        /// The selection that undoing the cell edit being stored restores. The cell's selection has already moved by then.
        private(set) var selectionBeforeEdit: MarkdownTableCellSelection?
    #endif

    /// Creates a controller with an optional change callback.
    public init(table: MarkdownTable, onChange: ((MarkdownTable) -> Void)? = nil) {
        self.table = table
        self.onChange = onChange
    }

    func configureSelection(
        _ selection: MarkdownTableCellSelection?,
        onChange: @escaping (MarkdownTableCellSelection?) -> Void
    ) {
        activeSelection = selection
        onSelectionChange = onChange
        focusAfterPresentation()
    }

    /// Returns the grid last loaded for this table into a text layout manager, or a new one.
    ///
    /// TextKit loads a new view whenever an attachment's text is replaced, even
    /// with the same attachment, so an unchanged table kept by a projection
    /// update keeps its grid, measured cells, and editing state.
    func grid<Grid: AnyObject>(in textLayoutManager: ObjectIdentifier?, make: () -> Grid) -> Grid {
        guard let textLayoutManager else {
            return make()
        }
        if let loadedGrid, loadedGrid.textLayoutManager == textLayoutManager, let grid = loadedGrid.view as? Grid {
            return grid
        }
        let grid = make()
        loadedGrid = (grid, textLayoutManager)
        return grid
    }

    /// Shows a table its document owner changed, as after a table command or undo,
    /// updating only the cells that differ. The owner already has the table, so the
    /// change is not reported, and the owner sets the cell selection afterward.
    func present(_ updated: MarkdownTable) {
        let change = MarkdownTablePresentationChange.difference(from: table, to: updated)
        activeSelection = nil
        table = updated
        isPresenting = true
        onPresentationChange?(change)
        isPresenting = false
        needsFocusAfterPresentation = true
    }

    /// Renders every cell of a loaded grid again, keeping the table and selection.
    private func presentCells() {
        guard onPresentationChange != nil else {
            return
        }
        isPresenting = true
        onPresentationChange?(.reload)
        isPresenting = false
        needsFocusAfterPresentation = true
    }

    /// Replaces the remembered nested selection without reporting it.
    func restoreSelection(_ selection: MarkdownTableCellSelection?) {
        activeSelection = selection
        focusAfterPresentation()
    }

    /// A new grid focuses the selected cell when it enters the window, so a kept
    /// grid does once its owner sets the selection.
    private func focusAfterPresentation() {
        guard needsFocusAfterPresentation else {
            return
        }
        needsFocusAfterPresentation = false
        onFocusRequest?()
    }

    func updateSelection(at position: MarkdownTableCellPosition, range: NSRange) {
        let selection = MarkdownTableCellSelection(position: position, range: range)
        guard !isPresenting, selection != activeSelection else {
            return
        }
        activeSelection = selection
        onSelectionChange?(selection)
    }

    /// Clears the selection of a cell that lost focus. A cell whose grid is being
    /// presented keeps it, since its owner restores the selection afterwards.
    func endSelection(at position: MarkdownTableCellPosition) {
        guard !isPresenting, activeSelection?.position == position else {
            return
        }
        activeSelection = nil
        onSelectionChange?(nil)
    }

    /// Reports that a cell holds no text being composed.
    func compositionDidEnd() {
        let action = onCompositionEnd
        onCompositionEnd = nil
        action?()
    }

    /// Number of columns after considering every row and alignment marker.
    public var columnCount: Int {
        table.columnCount
    }

    /// Returns normalized Markdown source for one cell.
    public func source(at position: MarkdownTableCellPosition) -> String? {
        table.content(at: position).map(MarkdownTableCellSourceCodec.source)
    }

    /// Parses and stores one cell's Markdown source, then notifies the owner.
    ///
    /// Columns that the table lacks up to the cell are added, up to the 65,534 that Markdown supports.
    public func updateCell(at position: MarkdownTableCellPosition, source: String) {
        guard (0 ..< MarkdownWriter.maximumTableColumnCount).contains(position.column) else {
            return
        }
        if case let .body(row) = position.section, !table.rows.indices.contains(row) {
            return
        }
        ensureColumnCount(atLeast: position.column + 1)
        updateCell(at: position, content: MarkdownTableCellSourceCodec.inlines(from: source))
    }

    func updateCell(at position: MarkdownTableCellPosition, content: [MarkdownInline]) {
        guard table.content(at: position) != nil else {
            return
        }
        // The table, its row and the cell are a level each.
        table.setContent(content.limitingNesting(to: remainingNestingLevels - 3), at: position)
        notifyChange(.cell(position))
    }

    /// Returns the next editable cell in reading order, appending a row at the end.
    @discardableResult public func moveForward(from position: MarkdownTableCellPosition) -> MarkdownTableCellPosition? {
        let count = columnCount
        guard position.column >= 0, position.column < count else {
            return .init(section: .header, column: 0)
        }
        if case let .body(row) = position.section, !table.rows.indices.contains(row) {
            return .init(section: .header, column: 0)
        }
        if position.column + 1 < count {
            return .init(section: position.section, column: position.column + 1)
        }
        let nextRow = switch position.section {
            case .header: 0
            case let .body(row): row + 1
        }
        if nextRow == table.rows.count {
            appendRow()
        }
        return .init(section: .body(row: nextRow), column: 0)
    }

    /// Returns the preceding editable cell in reading order.
    public func moveBackward(from position: MarkdownTableCellPosition) -> MarkdownTableCellPosition? {
        let count = columnCount
        guard position.column >= 0, position.column < count else {
            return nil
        }
        if case let .body(row) = position.section, !table.rows.indices.contains(row) {
            return nil
        }
        if position.column > 0 {
            return .init(section: position.section, column: position.column - 1)
        }
        switch position.section {
            case .header:
                return nil
            case .body(row: 0):
                return .init(section: .header, column: count - 1)
            case let .body(row):
                return .init(section: .body(row: row - 1), column: count - 1)
        }
    }

    /// Returns the cell below the supplied position, appending a row if needed.
    @discardableResult public func moveDown(from position: MarkdownTableCellPosition) -> MarkdownTableCellPosition? {
        guard position.column >= 0, position.column < columnCount else {
            return nil
        }
        switch position.section {
            case .header:
                if table.rows.isEmpty {
                    appendRow()
                }
                return MarkdownTableCellPosition(section: .body(row: 0), column: position.column)
            case let .body(row):
                guard table.rows.indices.contains(row) else {
                    return nil
                }
                if row + 1 == table.rows.count {
                    appendRow()
                }
                return MarkdownTableCellPosition(section: .body(row: row + 1), column: position.column)
        }
    }

    /// Appends an empty body row.
    public func appendRow() {
        let count = max(columnCount, 1)
        ensureColumnCount(atLeast: count)
        table.rows.append(MarkdownTableRow(cells: emptyCells(count: count)))
        notifyChange(.insertedRow(table.rows.count - 1))
    }

    /// Inserts an empty body row at a zero-based index.
    public func insertRow(at index: Int) {
        guard index >= 0, index <= table.rows.count else {
            return
        }
        let count = max(columnCount, 1)
        ensureColumnCount(atLeast: count)
        table.rows.insert(MarkdownTableRow(cells: emptyCells(count: count)), at: index)
        notifyChange(.insertedRow(index))
    }

    /// Deletes the body row at a zero-based index.
    public func deleteRow(at index: Int) {
        guard table.rows.indices.contains(index) else {
            return
        }
        table.rows.remove(at: index)
        notifyChange(.removedRow(index))
    }

    /// Moves a body row to another zero-based index.
    public func moveRow(from sourceIndex: Int, to destinationIndex: Int) {
        guard table.rows.indices.contains(sourceIndex), destinationIndex >= 0,
              destinationIndex < table.rows.count, sourceIndex != destinationIndex else {
            return
        }
        let row = table.rows.remove(at: sourceIndex)
        table.rows.insert(row, at: destinationIndex)
        notifyChange()
    }

    /// Inserts an empty column with the requested alignment, unless the table has the 65,534 that Markdown supports.
    public func insertColumn(at index: Int, alignment: MarkdownTableAlignment = .none) {
        guard index >= 0, index <= columnCount, columnCount < MarkdownWriter.maximumTableColumnCount else {
            return
        }
        ensureColumnCount(atLeast: columnCount)
        table.header.cells.insert(MarkdownTableCell(content: []), at: index)
        for rowIndex in table.rows.indices {
            table.rows[rowIndex].cells.insert(MarkdownTableCell(content: []), at: index)
        }
        table.alignments.insert(alignment, at: index)
        notifyChange(.insertedColumn(index))
    }

    /// Deletes a column from the header, body rows, and alignment list.
    ///
    /// A table keeps its last column, as the delete column command does: a table
    /// without columns would be read back as a paragraph.
    public func deleteColumn(at index: Int) {
        guard index >= 0, index < columnCount, columnCount > 1 else {
            return
        }
        if table.header.cells.indices.contains(index) {
            table.header.cells.remove(at: index)
        }
        for rowIndex in table.rows.indices where table.rows[rowIndex].cells.indices.contains(index) {
            table.rows[rowIndex].cells.remove(at: index)
        }
        if table.alignments.indices.contains(index) {
            table.alignments.remove(at: index)
        }
        notifyChange(.removedColumn(index))
    }

    /// Moves a column in the header, body rows, and alignment list.
    public func moveColumn(from sourceIndex: Int, to destinationIndex: Int) {
        guard sourceIndex >= 0, destinationIndex >= 0, sourceIndex < columnCount,
              destinationIndex < columnCount, sourceIndex != destinationIndex else {
            return
        }
        ensureColumnCount(atLeast: columnCount)
        moveElement(in: &table.header.cells, from: sourceIndex, to: destinationIndex)
        for rowIndex in table.rows.indices {
            moveElement(in: &table.rows[rowIndex].cells, from: sourceIndex, to: destinationIndex)
        }
        moveElement(in: &table.alignments, from: sourceIndex, to: destinationIndex)
        notifyChange()
    }

    /// Updates one column's alignment marker.
    public func setAlignment(_ alignment: MarkdownTableAlignment, forColumn index: Int) {
        guard index >= 0, index < columnCount else {
            return
        }
        ensureColumnCount(atLeast: columnCount)
        table.alignments[index] = alignment
        notifyChange()
    }

    /// Returns whether a cell belongs to the header or a body row.
    public func rowKind(at position: MarkdownTableCellPosition) -> MarkdownTableRowKind {
        switch position.section {
            case .header: .header
            case .body: .body
        }
    }

    private func ensureColumnCount(atLeast requestedCount: Int) {
        table.pad(toColumnCount: max(requestedCount, columnCount))
    }

    private func emptyCells(count: Int) -> [MarkdownTableCell] {
        (0 ..< count).map { _ in MarkdownTableCell(content: []) }
    }

    private func moveElement(in values: inout [some Any], from sourceIndex: Int, to destinationIndex: Int) {
        let value = values.remove(at: sourceIndex)
        values.insert(value, at: destinationIndex)
    }

    private func notifyChange(_ change: MarkdownTablePresentationChange = .reload) {
        onPresentationChange?(change)
        onChange?(table)
    }
}

/// Converts between a cell's stored content, whose line breaks are `<br />`, and its editable text.
enum MarkdownTableCellSourceCodec {
    static let lineBreakHTML = "<br />"

    static func source(for inlines: [MarkdownInline]) -> String {
        guard !inlines.isEmpty else {
            return ""
        }
        var lines: [[MarkdownInline]] = [[]]
        for inline in inlines {
            if isEditableLineBreak(inline) {
                lines.append([])
            } else {
                // Breaks inside styles stay HTML, because each line is parsed on its own.
                lines[lines.count - 1].append(inline)
            }
        }
        return lines.map(serializedLine).joined(separator: "\n")
    }

    private static func serializedLine(_ inlines: [MarkdownInline]) -> String {
        guard !inlines.isEmpty else {
            return ""
        }
        var source = MarkdownDocument(blocks: [.paragraph(inlines)]).markdown
        if source.hasSuffix("\n") {
            source.removeLast()
        }
        return source
    }

    static func inlines(from source: String) -> [MarkdownInline] {
        guard !source.isEmpty else {
            return []
        }
        var inlines: [MarkdownInline] = []
        for (index, line) in source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            if index > 0 {
                inlines.append(.html(lineBreakHTML))
            }
            inlines.append(contentsOf: parsedInlines(from: String(line)))
        }
        return inlines
    }

    private static func parsedInlines(from source: String) -> [MarkdownInline] {
        guard !source.isEmpty else {
            return []
        }
        let document = MarkdownDocument(markdown: source)
        guard document.blocks.count == 1 else {
            return [.text(source)]
        }
        switch document.blocks[0] {
            case let .paragraph(content),
                 let .heading(_, content):
                return content
            default:
                return [.text(source)]
        }
    }

    static func editableInline(_ inline: MarkdownInline) -> MarkdownInline {
        switch inline {
            case let .html(value) where isLineBreakHTML(value):
                .softBreak
            case .softBreak,
                 .lineBreak:
                .softBreak
            case let .emphasis(children):
                .emphasis(children.map(editableInline))
            case let .strong(children):
                .strong(children.map(editableInline))
            case let .strikethrough(children):
                .strikethrough(children.map(editableInline))
            case let .link(destination, title, children):
                .link(destination: destination, title: title, children: children.map(editableInline))
            // An image's alternative text isn't edited in its cell.
            default:
                inline
        }
    }

    private static func isLineBreakHTML(_ value: String) -> Bool {
        let compact = value.lowercased().filter { !$0.isWhitespace }
        return compact == "<br>" || compact == "<br/>"
    }

    private static func isEditableLineBreak(_ inline: MarkdownInline) -> Bool {
        switch inline {
            case .softBreak,
                 .lineBreak:
                true
            case let .html(value):
                isLineBreakHTML(value)
            default:
                false
        }
    }
}

#if os(iOS) || os(visionOS) || canImport(AppKit)
    /// The editor theme and image loading that cell text is projected with.
    ///
    /// Equal configurations hold the same theme, image provider and policy store objects, so
    /// one of them is never mistaken for another one created at its address.
    struct MarkdownTableCellConfiguration: Hashable {
        /// The editor theme, already scaled to the editor's text size, or nil for the
        /// basic theme of a table outside an editor.
        var theme: MarkdownEditorTheme?
        var baseURL: URL?
        var imageProvider: any MarkdownEditorImageProvider?
        /// Images follow changes of its policy themselves.
        var imagePolicyStore: MarkdownEditorImagePolicyStore?

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.theme === rhs.theme && lhs.baseURL == rhs.baseURL && lhs.imageProvider === rhs.imageProvider
                && lhs.imagePolicyStore === rhs.imagePolicyStore
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(theme.map(ObjectIdentifier.init))
            hasher.combine(baseURL)
            hasher.combine(imageProvider.map(ObjectIdentifier.init))
            hasher.combine(imagePolicyStore.map(ObjectIdentifier.init))
        }
    }

    @MainActor extension MarkdownTableController {
        /// Projects cell text with an editor's theme and image loading, re-rendering
        /// the cells of a loaded grid when the configuration changed.
        func configureCells(_ configuration: MarkdownTableCellConfiguration) {
            let changed = cellConfiguration != configuration
            cellConfiguration = configuration
            if changed {
                presentCells()
            }
        }

        /// Sets the attributes of the next text typed in the active cell.
        func setTypingAttributes(_ attributes: [NSAttributedString.Key: Any]) {
            var attributes = attributes
            if activeSelection?.position.section == .header {
                attributes[.font] = Self.headerFont(attributes[.font])
            }
            onTypingAttributesChange?(attributes)
            activeTypingAttributes = attributes
        }
    }

    @MainActor extension MarkdownTableController {
        /// Projects a cell with the editor's theme, or with `defaultTheme` for a table outside an editor.
        ///
        /// Images keep the attachments in `images` that show them unchanged, so they are not requested again.
        func richText(
            at position: MarkdownTableCellPosition,
            defaultTheme: MarkdownEditorTheme,
            reusing images: MarkdownProjectionBuilder.ReusableAttachments?
        ) -> NSAttributedString {
            let content = table.content(at: position) ?? []
            // Image attachments belong to one cell, so they can't be cached.
            guard !content.contains(where: \.containsImage) else {
                return projectRichText(content, at: position, defaultTheme: defaultTheme, reusing: images)
            }
            return cachedRichText(content, at: position, defaultTheme: defaultTheme)
        }

        func cachedRichText(
            _ content: [MarkdownInline],
            at position: MarkdownTableCellPosition,
            defaultTheme: MarkdownEditorTheme
        ) -> NSAttributedString {
            MarkdownTableCellTextCache.text(
                for: content,
                isHeader: position.section == .header,
                alignment: alignment(at: position),
                theme: cellConfiguration.theme ?? defaultTheme,
                configuration: cellConfiguration,
                project: { projectRichText(content, at: position, defaultTheme: defaultTheme, reusing: nil) }
            )
        }

        func projectRichText(
            _ content: [MarkdownInline],
            at position: MarkdownTableCellPosition,
            defaultTheme: MarkdownEditorTheme,
            reusing images: MarkdownProjectionBuilder.ReusableAttachments?
        ) -> NSAttributedString {
            Self.projectRichText(
                content,
                isHeader: position.section == .header,
                alignment: alignment(at: position),
                theme: cellConfiguration.theme ?? defaultTheme,
                configuration: cellConfiguration,
                reusing: images
            )
        }

        /// Ends the link set at a cell's caret once the user moves the caret away.
        func caretDidMove(to selection: NSRange, in text: NSAttributedString, of position: MarkdownTableCellPosition) {
            if !isPresenting, let caretLink, caretLink.position != position || !caretLink.link.isAt(selection, in: text) {
                self.caretLink = nil
            }
        }

        /// Keeps the link that `attributes` set open for the text typed at a cell's caret.
        func caretLinkDidChange(_ attributes: [NSAttributedString.Key: Any], caret: Int, in text: NSAttributedString, of position: MarkdownTableCellPosition) {
            caretLink = CaretLink(attributes, caret: caret, in: text).map { (position, $0) }
        }

        #if os(iOS) || os(visionOS)
            static func headerFont(_ value: Any?) -> UIFont {
                let font = value as? UIFont ?? .preferredFont(forTextStyle: .body)
                return font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(.traitBold))
                    .map { UIFont(descriptor: $0, size: font.pointSize) } ?? font
            }
        #elseif canImport(AppKit)
            static func headerFont(_ value: Any?) -> NSFont {
                NSFontManager.shared.convert(value as? NSFont ?? .preferredFont(forTextStyle: .body), toHaveTrait: .boldFontMask)
            }
        #endif

        private static func projectRichText(
            _ content: [MarkdownInline],
            isHeader: Bool,
            alignment: NSTextAlignment,
            theme: MarkdownEditorTheme,
            configuration: MarkdownTableCellConfiguration,
            reusing images: MarkdownProjectionBuilder.ReusableAttachments?
        ) -> NSAttributedString {
            let content = content.map(MarkdownTableCellSourceCodec.editableInline)
            let projection = MarkdownProjectionBuilder().build(
                document: MarkdownDocument(blocks: [.paragraph(content)]),
                theme: theme,
                baseURL: configuration.baseURL,
                imageProvider: configuration.imageProvider,
                imagePolicyStore: configuration.imagePolicyStore,
                callbacks: .init(),
                reusing: images
            )
            let result = NSMutableAttributedString(attributedString: projection.attributedString)
            if result.string.hasSuffix("\n") {
                result.deleteCharacters(in: NSRange(location: result.length - 1, length: 1))
            }
            if isHeader {
                result.enumerateAttribute(.font, in: NSRange(location: 0, length: result.length)) { value, range, _ in
                    result.addAttribute(.font, value: headerFont(value), range: range)
                }
            }
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = alignment
            result.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: result.length))
            return NSAttributedString(attributedString: result)
        }

        func alignment(at position: MarkdownTableCellPosition) -> NSTextAlignment {
            switch table.alignments.indices.contains(position.column) ? table.alignments[position.column] : .none {
                case .none: .natural
                case .left: .left
                case .center: .center
                case .right: .right
            }
        }

        /// Stores an edited cell's text. `previousSelection` is the selection before the edit.
        func updateRichCell(at position: MarkdownTableCellPosition, text: NSAttributedString, previousSelection: NSRange) {
            selectionBeforeEdit = MarkdownTableCellSelection(position: position, range: previousSelection)
            defer { selectionBeforeEdit = nil }
            let text = NSMutableAttributedString(attributedString: text)
            for lineEnding in ["\r\n", "\r", "\u{2028}", "\u{2029}"] {
                let range = NSRange(location: 0, length: text.length)
                text.mutableString.replaceOccurrences(of: lineEnding, with: "\n", options: .literal, range: range)
            }
            let content = MarkdownAttributedInlineDecoder.decode(text)
            updateCell(at: position, content: content.flatMap(MarkdownTableCellSourceCodec.storedInlines))
        }
    }

    private extension MarkdownInline {
        /// Whether this inline is or contains an image.
        var containsImage: Bool {
            switch self {
                case .image:
                    true
                case let .emphasis(children),
                     let .strong(children),
                     let .strikethrough(children),
                     let .link(_, _, children):
                    children.contains(where: \.containsImage)
                case .text,
                     .softBreak,
                     .lineBreak,
                     .code,
                     .html:
                    false
            }
        }
    }

    /// Keeps projected cell text by content, style, and configuration. Every cell is projected when a
    /// grid loads, including the grid for a table a command changed, whose cells are
    /// mostly unchanged.
    @MainActor enum MarkdownTableCellTextCache {
        private struct Key: Hashable {
            var content: [MarkdownInline]
            var isHeader: Bool
            var alignment: NSTextAlignment
            var configuration: MarkdownTableCellConfiguration
            /// The projecting theme's body font. Without an editor theme, the basic theme's
            /// other fonts scale with it for Dynamic Type.
            var bodyFont: NSObject?
        }

        /// The number of texts kept before the cache starts over.
        static let capacity = 512
        private static var texts: [Key: NSAttributedString] = [:]

        static func text(
            for content: [MarkdownInline],
            isHeader: Bool,
            alignment: NSTextAlignment,
            theme: MarkdownEditorTheme,
            configuration: MarkdownTableCellConfiguration,
            project: () -> NSAttributedString
        ) -> NSAttributedString {
            let key = Key(
                content: content,
                isHeader: isHeader,
                alignment: alignment,
                configuration: configuration,
                bodyFont: theme.bodyAttributes[.font] as? NSObject
            )
            if let text = texts[key] {
                return text
            }
            if texts.count >= capacity {
                texts.removeAll(keepingCapacity: true)
            }
            let text = project()
            texts[key] = text
            return text
        }
    }

    /// Retains cell measurements between native edits. Width changes can affect other
    /// columns when the table is constrained, so resolve all columns from cached maxima.
    struct MarkdownTableCellLayoutCache {
        private var positionsByColumn: [[MarkdownTableCellPosition]]
        private var preferredCellWidths: [MarkdownTableCellPosition: CGFloat] = [:]
        private var preferredColumnWidths: [CGFloat]
        private(set) var widths: [CGFloat] = []

        init(positions: [MarkdownTableCellPosition], columnCount: Int) {
            var columns = Array(repeating: [MarkdownTableCellPosition](), count: columnCount)
            for position in positions {
                columns[position.column].append(position)
            }
            positionsByColumn = columns
            preferredColumnWidths = Array(repeating: MarkdownTableColumnLayout.minimumColumnWidth, count: columnCount)
        }

        /// Carries measurements over after rows or columns were inserted or removed.
        ///
        /// `previousPositions` maps each kept cell to its former position and
        /// `previousColumns` each column to its former index, or nil for a new column.
        /// New cells have no measurement until they are passed to the next update.
        mutating func reindex(
            positions: [MarkdownTableCellPosition],
            columnCount: Int,
            previousPositions: [MarkdownTableCellPosition: MarkdownTableCellPosition],
            previousColumns: [Int?]
        ) {
            var columns = Array(repeating: [MarkdownTableCellPosition](), count: columnCount)
            var cellWidths: [MarkdownTableCellPosition: CGFloat] = [:]
            for position in positions {
                columns[position.column].append(position)
                if let previous = previousPositions[position], let width = preferredCellWidths[previous] {
                    cellWidths[position] = width
                }
            }
            positionsByColumn = columns
            preferredCellWidths = cellWidths
            preferredColumnWidths = columns.map { column in
                column.compactMap { cellWidths[$0] }.max() ?? MarkdownTableColumnLayout.minimumColumnWidth
            }
            // New columns have no resolved width yet, so the next update lays out their cells.
            widths = previousColumns.map { previous in
                previous.flatMap { widths.indices.contains($0) ? widths[$0] : nil } ?? -1
            }
        }

        /// Returns only cells whose content or resolved column width needs layout.
        /// Nil changed cells refresh every measurement after a configuration change.
        mutating func update(
            changedCells: [MarkdownTableCellPosition]? = nil,
            availableWidth: CGFloat?,
            measure: (MarkdownTableCellPosition) -> CGFloat
        ) -> Set<MarkdownTableCellPosition> {
            let measuredPositions = changedCells ?? positionsByColumn.flatMap(\.self)
            for position in measuredPositions {
                preferredCellWidths[position] = measure(position)
            }
            let changedColumns = changedCells.map { Set($0.map(\.column)).sorted() } ?? Array(positionsByColumn.indices)
            for column in changedColumns {
                preferredColumnWidths[column] = positionsByColumn[column]
                    .compactMap { preferredCellWidths[$0] }.max() ?? MarkdownTableColumnLayout.minimumColumnWidth
            }
            let resolvedWidths = MarkdownTableColumnLayout.aligned(MarkdownTableColumnLayout.widths(
                preferredWidths: preferredColumnWidths,
                availableWidth: availableWidth
            ))
            var affected = Set(measuredPositions)
            for column in resolvedWidths.indices where !widths.indices.contains(column) || widths[column] != resolvedWidths[column] {
                affected.formUnion(positionsByColumn[column])
            }
            widths = resolvedWidths
            return affected
        }
    }

    enum MarkdownTableColumnLayout {
        static let minimumColumnWidth: CGFloat = 44

        static func widths(preferredWidths: [CGFloat], availableWidth: CGFloat?) -> [CGFloat] {
            guard !preferredWidths.isEmpty else {
                return []
            }
            let preferred = preferredWidths.map { max($0, minimumColumnWidth) }
            guard let availableWidth, availableWidth.isFinite, availableWidth > 0 else {
                return preferred
            }

            let minimum = min(minimumColumnWidth, availableWidth / CGFloat(preferred.count))
            let minimumTotal = minimum * CGFloat(preferred.count)
            guard preferred.reduce(0, +) > availableWidth else {
                return preferred
            }
            guard availableWidth > minimumTotal else {
                return Array(repeating: availableWidth / CGFloat(preferred.count), count: preferred.count)
            }

            var widths = preferred
            var overflow = widths.reduce(0, +) - availableWidth
            guard overflow > 0.001 else {
                return widths
            }
            let descendingColumns = widths.indices.sorted { preferred[$0] > preferred[$1] }
            var widest = preferred[descendingColumns[0]]
            var activeCount = 0
            var leveledCount = 0
            while overflow > 0.001 {
                while activeCount < descendingColumns.count,
                      abs(preferred[descendingColumns[activeCount]] - widest) < 0.001 {
                    activeCount += 1
                }
                let nextWidth = activeCount < descendingColumns.count
                    ? preferred[descendingColumns[activeCount]] : minimum
                let lowerBound = max(nextWidth, minimum)
                let reducible = (widest - lowerBound) * CGFloat(activeCount)
                if reducible >= overflow {
                    let reduction = overflow / CGFloat(activeCount)
                    for position in 0 ..< activeCount {
                        let column = descendingColumns[position]
                        // Newly joined widths retain their sub-tolerance differences
                        // unless the whole group reached a lower plateau previously.
                        widths[column] = (position < leveledCount ? widest : preferred[column]) - reduction
                    }
                    return widths
                }
                // Track complete plateau reductions without rewriting the prefix on
                // every step. Each column joins the active prefix only once.
                widest = lowerBound
                leveledCount = activeCount
                overflow -= reducible
            }
            for position in 0 ..< leveledCount {
                widths[descendingColumns[position]] = widest
            }
            return widths
        }
    }

    private func markdownTableAvailableWidth(
        parentWidth: CGFloat,
        textContainer: NSTextContainer?
    ) -> CGFloat? {
        if let textContainer {
            let width = textContainer.size.width - 2 * textContainer.lineFragmentPadding
            if width.isFinite, width > 0 {
                return width
            }
        }
        if parentWidth.isFinite, parentWidth > 0 {
            return parentWidth
        }
        return nil
    }

    /// The width of a cell's widest line, including the padding TextKit lays out on both sides of each image view.
    private func markdownTableCellTextWidth(_ text: NSAttributedString) -> CGFloat {
        var imagePadding: CGFloat = 0
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, _, _ in
            if let image = value as? MarkdownImageAttachment {
                imagePadding += 2 * image.lineLayoutPadding
            }
        }
        return ceil(text.size().width + imagePadding)
    }

    /// The image attachments in cell texts, which the cells' next projections take again.
    @MainActor func markdownTableReusableImages(in texts: [NSAttributedString]) -> MarkdownProjectionBuilder.ReusableAttachments {
        let text = NSMutableAttributedString()
        texts.forEach(text.append)
        return MarkdownProjectionBuilder.ReusableAttachments(in: text, range: NSRange(location: 0, length: text.length))
    }

    /// Lays out the fragment holding a table again, which moves the later ones, and returns the table's range.
    /// Without a table in the storage, everything is laid out again.
    @MainActor private func invalidateMarkdownTableLayout(
        of controller: MarkdownTableController?,
        in storage: NSTextStorage,
        manager: NSTextLayoutManager
    ) -> NSRange? {
        var attachmentRange: NSRange?
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            if let controller, (value as? MarkdownTableAttachment)?.controller === controller {
                attachmentRange = NSRange(location: range.location, length: 1)
                stop.pointee = true
            }
        }
        guard let attachmentRange,
              let contentManager = manager.textContentManager,
              let start = contentManager.location(manager.documentRange.location, offsetBy: attachmentRange.location),
              let end = contentManager.location(start, offsetBy: attachmentRange.length),
              let textRange = NSTextRange(location: start, end: end) else {
            manager.invalidateLayout(for: manager.documentRange)
            return nil
        }
        manager.invalidateLayout(for: textRange)
        return attachmentRange
    }

    private func markdownTableAccessibilityLabel(for position: MarkdownTableCellPosition) -> String {
        switch position.section {
            case .header: localized("Table header, column \(position.column + 1)")
            case let .body(row): localized("Table row \(row + 1), column \(position.column + 1)")
        }
    }
#endif

#if os(iOS) || os(visionOS) || canImport(AppKit)
    /// An attachment that renders an editable native grid for a Markdown table.
    public final class MarkdownTableAttachment: NSTextAttachment, @unchecked Sendable {
        /// Controller shared with the platform-specific attachment view.
        public let controller: MarkdownTableController

        /// The table as it currently is, including edits made in the grid.
        @MainActor public var table: MarkdownTable {
            controller.table
        }

        /// Called with the updated table after each change.
        ///
        /// An editor sets this on the attachments it creates to keep its document current. Set it only on an
        /// attachment you create yourself.
        @MainActor public var onChange: ((MarkdownTable) -> Void)? {
            get { controller.onChange }
            set { controller.onChange = newValue }
        }

        /// The editor path reported by table callbacks, updated when earlier blocks change.
        @MainActor var pathReference: EditorPathReference?

        /// Creates an attachment that shows an editable grid for a table.
        /// - Parameters:
        ///   - table: The initial table.
        ///   - onChange: Called with the updated table after each change.
        @MainActor public init(table: MarkdownTable, onChange: ((MarkdownTable) -> Void)? = nil) {
            self.controller = MarkdownTableController(table: table, onChange: onChange)
            super.init(data: nil, ofType: "com.modernswiftdev.markdown-ui-editor.table")
            allowsTextAttachmentView = true
            lineLayoutPadding = 4
        }

        /// Restores an attachment without a table controller from an archive.
        public required init?(coder: NSCoder) {
            self.controller = MainActor.assumeIsolated {
                MarkdownTableController(
                    table: MarkdownTable(alignments: [], header: MarkdownTableRow(cells: []), rows: [])
                )
            }
            super.init(coder: coder)
            allowsTextAttachmentView = true
        }

        #if os(iOS) || os(visionOS)
            /// Returns the UIKit grid provider for this attachment.
            override public func viewProvider(
                for parentView: UIView?,
                location: any NSTextLocation,
                textContainer: NSTextContainer?
            ) -> NSTextAttachmentViewProvider? {
                let provider = MarkdownTableAttachmentViewProvider(
                    textAttachment: self,
                    parentView: parentView,
                    textLayoutManager: textContainer?.textLayoutManager,
                    location: location
                )
                provider.availableWidth = markdownTableAvailableWidth(
                    parentWidth: 0,
                    textContainer: textContainer
                )
                provider.tracksTextAttachmentViewBounds = true
                return provider
            }

        #elseif canImport(AppKit)
            /// Returns the AppKit grid provider for this attachment.
            override public func viewProvider(
                for parentView: NSView?,
                location: any NSTextLocation,
                textContainer: NSTextContainer?
            ) -> NSTextAttachmentViewProvider? {
                let provider = MarkdownTableAttachmentViewProvider(
                    textAttachment: self,
                    parentView: parentView,
                    textLayoutManager: textContainer?.textLayoutManager,
                    location: location
                )
                provider.availableWidth = markdownTableAvailableWidth(
                    parentWidth: 0,
                    textContainer: textContainer
                )
                provider.tracksTextAttachmentViewBounds = true
                return provider
            }
        #endif
    }
#endif

#if os(iOS) || os(visionOS)
    /// Creates the UIKit view used to edit a `MarkdownTableAttachment`.
    public final class MarkdownTableAttachmentViewProvider: NSTextAttachmentViewProvider {
        var availableWidth: CGFloat?
        private var grid: UIKitMarkdownTableGridView?

        deinit {
            // UIKit removes the view of a provider that goes away from its superview, even if a newer provider shows it.
            let id = ObjectIdentifier(self)
            if let grid, MainActor.assumeIsolated({ grid.providerID != id }) {
                view = nil
            }
        }

        /// Returns the grid's size for the available line width, or zero before the grid is loaded.
        override public func attachmentBounds(
            for attributes: [NSAttributedString.Key: Any],
            location: any NSTextLocation,
            textContainer: NSTextContainer?,
            proposedLineFragment: CGRect,
            position: CGPoint
        ) -> CGRect {
            let width = markdownTableAvailableWidth(parentWidth: proposedLineFragment.width, textContainer: textContainer)
            guard let grid = view as? UIKitMarkdownTableGridView else {
                return .zero
            }
            let resolvedWidth = width ?? availableWidth
            return MainActor.assumeIsolated {
                grid.updateAvailableWidth(resolvedWidth)
                return CGRect(origin: .zero, size: grid.intrinsicContentSize)
            }
        }

        /// Creates the native UIKit table grid.
        override public func loadView() {
            guard let attachment = textAttachment as? MarkdownTableAttachment else {
                view = nil
                return
            }
            let controller = attachment.controller
            let maximumWidth = availableWidth
            let textLayoutManager = textLayoutManager.map(ObjectIdentifier.init)
            let grid = MainActor.assumeIsolated {
                controller.grid(in: textLayoutManager) {
                    UIKitMarkdownTableGridView(controller: controller, maximumWidth: maximumWidth)
                }
            }
            MainActor.assumeIsolated {
                let size = grid.intrinsicContentSize
                grid.bounds.size = size
                grid.layoutIfNeeded()
            }
            tracksTextAttachmentViewBounds = true
            let id = ObjectIdentifier(self)
            MainActor.assumeIsolated { grid.providerID = id }
            self.grid = grid
            view = grid
        }
    }

    @MainActor final class UIKitMarkdownTableGridView: UIView, UITextViewDelegate {
        private(set) var attachmentResizeCount = 0
        /// Character range whose layout the most recent resize invalidated.
        private(set) var invalidatedAttachmentRange: NSRange?
        /// Identifies the newest of the attachment's view providers, which all show this grid.
        var providerID: ObjectIdentifier?
        /// The attachment owns the controller, which keeps this grid for reuse.
        private weak var controller: MarkdownTableController?
        private var maximumWidth: CGFloat?
        /// The cells of each row, starting with the header. Subviews have the same order.
        private var rows: [[MarkdownTableCellTextView]] = []
        private var fields: [MarkdownTableCellPosition: MarkdownTableCellTextView] = [:]
        private var isEditingCell = false
        private var cellLayout = MarkdownTableCellLayoutCache(positions: [], columnCount: 0)
        private var cellHeights: [MarkdownTableCellPosition: CGFloat] = [:]
        private var rowHeights: [MarkdownTableCellPosition.Section: CGFloat] = [:]
        /// Projects cell text at this grid's text size when the table has no editor theme.
        /// An editor's theme comes already scaled to the editor's text size.
        private lazy var cellTheme = MarkdownEditorTheme.basic.scaled(to: traitCollection.preferredContentSizeCategory)

        init(controller: MarkdownTableController, maximumWidth: CGFloat?) {
            self.controller = controller
            self.maximumWidth = maximumWidth
            super.init(frame: .zero)
            registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (grid: UIKitMarkdownTableGridView, _) in
                grid.contentSizeCategoryDidChange()
            }
            registerForTraitChanges([UITraitLayoutDirection.self]) { (grid: UIKitMarkdownTableGridView, _) in
                grid.setNeedsLayout()
            }
            rebuild()
            controller.onPresentationChange = { [weak self] change in
                // The grid already shows its own edit, but not a table its owner presents during it.
                guard let self, !self.isEditingCell || self.controller?.isPresenting == true else {
                    return
                }
                self.apply(change)
                self.resizeAttachment()
            }
            controller.onFocusRequest = { [weak self] in
                self?.focusActiveSelection()
            }
            controller.commitComposition = { [weak self] in
                self?.fields.values.forEach { $0.unmarkText() }
            }
            controller.isComposing = { [weak self] in
                self?.fields.values.contains { $0.markedTextRange != nil } ?? false
            }
            controller.cellTexts = { [weak self] in
                self?.fields.values.map(\.textStorage) ?? []
            }
            controller.onEditabilityChange = { [weak self] in
                guard let self, let controller = self.controller else {
                    return
                }
                for field in self.fields.values {
                    field.isEditable = controller.isEditable
                }
            }
            controller.onTypingAttributesChange = { [weak self] attributes in
                guard let self, let selection = self.controller?.activeSelection, let field = self.fields[selection.position] else {
                    return
                }
                field.selectedRange = clamped(selection.range, toUTF16Length: field.textStorage.length)
                field.becomeFirstResponder()
                field.typingAttributes = attributes
                self.controller?.caretLinkDidChange(attributes, caret: field.selectedRange.location, in: field.textStorage, of: field.position)
            }
        }

        required init?(coder: NSCoder) {
            nil
        }

        override var intrinsicContentSize: CGSize {
            CGSize(width: cellLayout.widths.reduce(0, +), height: rowHeights.values.reduce(0, +))
        }

        /// Places the cells. Their sizes are known, and Auto Layout takes too long in tables with many rows.
        override func layoutSubviews() {
            super.layoutSubviews()
            var widths = cellLayout.widths
            // The last column fills a view that is wider than the table.
            widths[widths.count - 1] += max(0, bounds.width - intrinsicContentSize.width)
            let frames = MarkdownTableColumnLayout.cellFrames(
                columnWidths: widths,
                rowHeights: rows.indices.map { rowHeights[MarkdownTableCellPosition(row: $0, column: 0).section] ?? 0 },
                isRightToLeft: effectiveUserInterfaceLayoutDirection == .rightToLeft
            )
            for (field, frame) in zip(rows.joined(), frames) where field.frame != frame {
                field.frame = frame
            }
        }

        func textViewDidChange(_ textView: UITextView) {
            guard let field = textView as? MarkdownTableCellTextView, let controller else {
                return
            }
            selectionDidChange(in: field)
            if field.markedTextRange == nil {
                isEditingCell = true
                controller.updateRichCell(at: field.position, text: field.textStorage, previousSelection: field.stored.selection)
                isEditingCell = false
                field.stored = MarkdownTableStoredCell(text: field.text, selection: field.selectedRange)
                // The owner may have replaced the table, and this cell with it, during the edit.
                if fields[field.position] === field, controller.showStoredStyle(in: field.textStorage, at: field.position, defaultTheme: cellTheme) {
                    selectionDidChange(in: field)
                }
            }
            // UIKit measures an empty last line in its default font, until the cell was laid out for a line break typed
            // into an empty cell, and until its text changes after that for text typed before other line breaks.
            field.layoutIfNeeded()
            if field.markedTextRange == nil, field.textStorage.string.hasSuffix("\n") {
                field.textStorage.edited(.editedCharacters, range: NSRange(location: 0, length: field.textStorage.length), changeInLength: 0)
            }
            if fields[field.position] === field, updateColumnWidths(changedCells: [field.position]) {
                resizeAttachment()
            }
            if field.markedTextRange == nil {
                controller.compositionDidEnd()
            }
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            guard let field = textView as? MarkdownTableCellTextView else {
                return
            }
            selectionDidChange(in: field)
        }

        /// Makes text typed next take the style around it, and reports the selection.
        private func selectionDidChange(in field: MarkdownTableCellTextView) {
            guard let controller else {
                return
            }
            field.stored.selectionDidChange(to: field.selectedRange, in: field.text)
            if field.markedTextRange == nil {
                controller.caretDidMove(to: field.selectedRange, in: field.textStorage, of: field.position)
                field.typingAttributes = controller.typingAttributes(for: field.selectedRange, in: field.textStorage, at: field.position, defaultTheme: cellTheme)
            }
            controller.activeTypingAttributes = field.typingAttributes
            controller.updateSelection(at: field.position, range: field.selectedRange)
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            guard let field = textView as? MarkdownTableCellTextView else {
                return
            }
            field.unmarkText()
            controller?.endSelection(at: field.position)
        }

        func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
            guard case let .link(url) = textItem.content else {
                return defaultAction
            }
            return headingAction(for: url, in: textView) ?? defaultAction
        }

        /// The action of a cell's link that scrolls to a heading of the document, or nil for any other link.
        func headingAction(for url: URL, in cell: UITextView) -> UIAction? {
            (cell as? MarkdownTableCellTextView)?.markdownEditor?.headingAction(for: url)
        }

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard let field = textView as? MarkdownTableCellTextView,
                  let editor = field.markdownEditor, let controller else {
                return nil
            }
            controller.updateSelection(at: field.position, range: range)
            let groups = [
                (localized("Style"), range.length > 0 ? MarkdownEditorCommand.contextualInlineCommands : []),
                (localized("Table"), tableContextCommands)
            ]
            let menus = groups.filter { !$0.1.isEmpty }.map { title, commands in
                UIMenu(title: title, children: commands.map { title, command in
                    UIAction(title: title, attributes: editor.canPerform(command) ? [] : [.disabled]) { [weak self, weak field] _ in
                        guard let self, let field, let editor = field.markdownEditor else {
                            return
                        }
                        field.becomeFirstResponder()
                        field.selectedRange = range
                        self.controller?.updateSelection(at: field.position, range: range)
                        editor.perform(command)
                    }
                })
            }
            return UIMenu(children: suggestedActions + menus)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard let field = textView as? MarkdownTableCellTextView, field.isFirstResponder else {
                return
            }
            selectionDidChange(in: field)
        }

        private func rebuild() {
            guard let controller else {
                return
            }
            let images = markdownTableReusableImages(in: fields.values.map(\.attributedText))
            fields.values.forEach { $0.removeFromSuperview() }
            fields.removeAll()
            cellHeights.removeAll()
            rowHeights.removeAll()
            let count = max(controller.columnCount, 1)
            rows = (0 ... controller.table.rows.count).map { row in
                makeRow(row, columnCount: count, reusing: images)
            }
            for field in rows.joined() {
                addSubview(field)
                fields[field.position] = field
            }
            cellLayout = MarkdownTableCellLayoutCache(positions: Array(fields.keys), columnCount: count)
            updateColumnWidths()
        }

        /// Updates only the cells a table mutation changed, rebuilding when the change
        /// does not describe the difference between the grid and the table.
        private func apply(_ change: MarkdownTablePresentationChange) {
            guard let controller else {
                return
            }
            let columnCount = cellLayout.widths.count
            let rowCount = rows.count
            let rowDelta = controller.table.rows.count + 1 - rowCount
            let columnDelta = max(controller.columnCount, 1) - columnCount
            switch change {
                case let .cell(position) where rowDelta == 0 && columnDelta == 0 && fields[position] != nil:
                    if let field = fields[position] {
                        configureText(of: field, reusing: markdownTableReusableImages(in: [field.attributedText]))
                    }
                    updateColumnWidths(changedCells: [position])
                case let .insertedRow(row) where rowDelta == 1 && columnDelta == 0 && row >= 0 && row < rowCount:
                    rows.insert(makeRow(row + 1, columnCount: columnCount), at: row + 1)
                    reindex(previousColumns: Array(0 ..< columnCount))
                case let .removedRow(row) where rowDelta == -1 && columnDelta == 0 && row >= 0 && row + 1 < rowCount:
                    rows.remove(at: row + 1).forEach { $0.removeFromSuperview() }
                    reindex(previousColumns: Array(0 ..< columnCount))
                case let .insertedColumn(column) where rowDelta == 0 && columnDelta == 1 && column >= 0 && column <= columnCount:
                    for row in rows.indices {
                        rows[row].insert(makeField(at: MarkdownTableCellPosition(row: row, column: column)), at: column)
                    }
                    reindex(previousColumns: (0 ... columnCount).map { $0 < column ? $0 : $0 == column ? nil : $0 - 1 })
                case let .removedColumn(column) where rowDelta == 0 && columnDelta == -1 && column >= 0 && column < columnCount:
                    for row in rows.indices {
                        rows[row].remove(at: column).removeFromSuperview()
                    }
                    reindex(previousColumns: (0 ..< columnCount - 1).map { $0 < column ? $0 : $0 + 1 })
                default:
                    rebuild()
            }
        }

        /// Renumbers cells after rows or columns were inserted or removed, keeping the
        /// measurements of moved cells and measuring only the new ones.
        private func reindex(previousColumns: [Int?]) {
            var updatedFields: [MarkdownTableCellPosition: MarkdownTableCellTextView] = [:]
            var previousPositions: [MarkdownTableCellPosition: MarkdownTableCellPosition] = [:]
            var updatedHeights: [MarkdownTableCellPosition: CGFloat] = [:]
            var newCells: [MarkdownTableCellPosition] = []
            for (row, cells) in rows.enumerated() {
                for (column, field) in cells.enumerated() {
                    let position = MarkdownTableCellPosition(row: row, column: column)
                    if fields[field.position] === field {
                        previousPositions[position] = field.position
                        updatedHeights[position] = cellHeights[field.position]
                        if controller?.activeSelection?.position == field.position, field.position != position {
                            controller?.updateSelection(at: position, range: field.selectedRange)
                        }
                    } else {
                        insertSubview(field, at: updatedFields.count)
                        newCells.append(position)
                    }
                    field.position = position
                    field.accessibilityLabel = markdownTableAccessibilityLabel(for: position)
                    updatedFields[position] = field
                }
            }
            fields = updatedFields
            cellHeights = updatedHeights
            rowHeights.removeAll()
            cellLayout.reindex(
                positions: Array(updatedFields.keys),
                columnCount: previousColumns.count,
                previousPositions: previousPositions,
                previousColumns: previousColumns
            )
            updateColumnWidths(changedCells: newCells, remeasuringAllRows: true)
        }

        /// Makes the cells of a row, where row zero is the header. Their images keep the attachments in
        /// `images` that show them.
        private func makeRow(
            _ row: Int,
            columnCount: Int,
            reusing images: MarkdownProjectionBuilder.ReusableAttachments? = nil
        ) -> [MarkdownTableCellTextView] {
            (0 ..< columnCount).map { column in
                makeField(at: MarkdownTableCellPosition(row: row, column: column), reusing: images)
            }
        }

        private func makeField(
            at position: MarkdownTableCellPosition,
            reusing images: MarkdownProjectionBuilder.ReusableAttachments? = nil
        ) -> MarkdownTableCellTextView {
            let field = MarkdownTableCellTextView(position: position)
            configureText(of: field, reusing: images)
            field.delegate = self
            field.linkTextAttributes = MarkdownEditorTheme.linkTextAttributes
            field.updateBorderColor()
            field.layer.borderWidth = 1 / max(field.traitCollection.displayScale, 1)
            field.backgroundColor = position.section == .header ? .secondarySystemBackground : .systemBackground
            field.isScrollEnabled = false
            field.textContainerInset = UIEdgeInsets(top: 4, left: 8, bottom: 4, right: 8)
            field.textContainer.lineFragmentPadding = 0
            field.accessibilityLabel = markdownTableAccessibilityLabel(for: position)
            field.isEditable = controller?.isEditable ?? false
            field.grid = self
            field.onTypeOverSelection = { [weak self, weak field] in
                guard let field else {
                    return
                }
                self?.controller?.caretLinkDidChange(
                    field.typingAttributes,
                    caret: NSMaxRange(field.selectedRange),
                    in: field.textStorage,
                    of: field.position
                )
            }
            field.onTab = { [weak self, weak field] backwards in
                // Tabbing from the last cell appends a row.
                guard let self, let field, field.isEditable, let controller = self.controller else {
                    return
                }
                let destination = backwards
                    ? controller.moveBackward(from: field.position)
                    : controller.moveForward(from: field.position)
                if let destination {
                    self.rebuildIfNeededAndFocus(destination)
                }
            }
            return field
        }

        /// Projects every cell again at the new text size, keeping each cell's selection.
        private func contentSizeCategoryDidChange() {
            cellTheme = MarkdownEditorTheme.basic.scaled(to: traitCollection.preferredContentSizeCategory)
            for field in fields.values {
                let selection = field.selectedRange
                configureText(of: field, reusing: markdownTableReusableImages(in: [field.attributedText]))
                field.selectedRange = clamped(selection, toUTF16Length: field.textStorage.length)
            }
            updateColumnWidths(remeasuringAllRows: true)
            resizeAttachment()
        }

        /// Sets a cell's text the same way for new and updated cells.
        private func configureText(of field: MarkdownTableCellTextView, reusing images: MarkdownProjectionBuilder.ReusableAttachments?) {
            guard let controller else {
                return
            }
            field.attributedText = controller.richText(at: field.position, defaultTheme: cellTheme, reusing: images)
            field.stored = MarkdownTableStoredCell(text: field.text, selection: field.selectedRange)
            field.textAlignment = controller.alignment(at: field.position)
            field.typingAttributes = controller.typingAttributes(for: field.selectedRange, in: field.textStorage, at: field.position, defaultTheme: cellTheme)
        }

        /// Lays out changed cells, or every cell when nil. Removing cells can lower
        /// any row's height, so structural changes check every row.
        @discardableResult private func updateColumnWidths(
            changedCells: [MarkdownTableCellPosition]? = nil,
            remeasuringAllRows: Bool = false
        ) -> Bool {
            let fields = self.fields
            let previousWidths = cellLayout.widths
            let affected = cellLayout.update(changedCells: changedCells, availableWidth: maximumWidth) { position in
                guard let field = fields[position] else {
                    return MarkdownTableColumnLayout.minimumColumnWidth
                }
                return markdownTableCellTextWidth(field.attributedText) + field.textContainerInset.left + field.textContainerInset.right + 2
            }
            let widths = cellLayout.widths
            var affectedRows = remeasuringAllRows ? Set(rows.compactMap(\.first?.position.section)) : []
            for position in affected {
                guard let field = fields[position] else {
                    continue
                }
                field.layoutWidth = widths[position.column]
                cellHeights[position] = field.intrinsicContentSize.height
                affectedRows.insert(position.section)
            }
            var heightChanged = false
            for section in affectedRows {
                let height = widths.indices.compactMap { cellHeights[.init(section: section, column: $0)] }.max() ?? 28
                if rowHeights[section] != height {
                    rowHeights[section] = height
                    heightChanged = true
                }
            }
            let dimensionsChanged = previousWidths != widths || heightChanged
            if dimensionsChanged {
                setNeedsLayout()
            }
            return dimensionsChanged
        }

        func updateAvailableWidth(_ width: CGFloat?) {
            guard maximumWidth != width else {
                return
            }
            maximumWidth = width
            updateColumnWidths()
            resizeAttachment()
        }

        private func resizeAttachment() {
            attachmentResizeCount += 1
            invalidateIntrinsicContentSize()
            let size = intrinsicContentSize
            if frame.size != size {
                frame.size = size
                // UIKit does not consistently invalidate the containing text fragment
                // when an attachment view grows during a nested text edit.
                var ancestor = superview
                while let view = ancestor {
                    if let editor = view as? MarkdownTextView {
                        if let manager = editor.textLayoutManager {
                            invalidatedAttachmentRange = invalidateMarkdownTableLayout(of: controller, in: editor.textStorage, manager: manager)
                        }
                        editor.setNeedsLayout()
                        break
                    }
                    ancestor = view.superview
                }
            }
        }

        /// Ends a link open at the caret, since pasted text brings its own formatting, and returns the text
        /// that pasting a pasteboard's contents adds to a cell.
        func beginPaste(of payload: MarkdownClipboardPayload, at position: MarkdownTableCellPosition) -> NSAttributedString? {
            controller?.caretLink = nil
            return controller?.insertion(for: payload, at: position, defaultTheme: cellTheme)
        }

        private func rebuildIfNeededAndFocus(_ position: MarkdownTableCellPosition) {
            if fields[position] == nil {
                rebuild()
            }
            guard let field = fields[position] else {
                return
            }
            field.selectedRange = NSRange(location: 0, length: 0)
            controller?.updateSelection(at: position, range: field.selectedRange)
            field.becomeFirstResponder()
            invalidateIntrinsicContentSize()
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            focusActiveSelection()
        }

        private func focusActiveSelection() {
            guard let selection = controller?.activeSelection,
                  let field = fields[selection.position] else {
                return
            }
            field.selectedRange = clamped(selection.range, toUTF16Length: field.textStorage.length)
            field.becomeFirstResponder()
        }
    }

    @MainActor private final class MarkdownTableCellTextView: UITextView, MarkdownDraggingTextView {
        var position: MarkdownTableCellPosition
        var onTab: ((Bool) -> Void)?
        weak var grid: UIKitMarkdownTableGridView?
        /// Called before typed text replaces selected text.
        var onTypeOverSelection: (() -> Void)?
        /// The text that the table stores for this cell.
        var stored = MarkdownTableStoredCell(text: "", selection: NSRange())
        var layoutWidth: CGFloat = MarkdownTableColumnLayout.minimumColumnWidth

        init(position: MarkdownTableCellPosition) {
            self.position = position
            super.init(frame: .zero, textContainer: nil)
            textDragDelegate = MarkdownTextDragging.shared
            textDropDelegate = MarkdownTextDragging.shared
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (field: MarkdownTableCellTextView, _) in
                field.updateBorderColor()
            }
        }

        /// Resolves the border with this view's traits, since layers keep a fixed color.
        func updateBorderColor() {
            layer.borderColor = UIColor.opaqueSeparator.resolvedColor(with: traitCollection).cgColor
        }

        required init?(coder: NSCoder) {
            nil
        }

        override var intrinsicContentSize: CGSize {
            let height = sizeThatFits(CGSize(width: layoutWidth, height: .greatestFiniteMagnitude)).height
            return CGSize(width: UIView.noIntrinsicMetric, height: ceil(height))
        }

        /// UIKit applies text input to a text view that is not editable.
        override func insertText(_ text: String) {
            guard isEditable else {
                return
            }
            guard markedTextRange == nil else {
                commitMarkedText(as: text)
                return
            }
            typeOverSelection()
            super.insertText(text)
        }

        override func deleteBackward() {
            if isEditable {
                super.deleteBackward()
            }
        }

        override func replace(_ range: UITextRange, withText text: String) {
            if isEditable {
                super.replace(range, withText: text)
            }
        }

        /// UIKit would insert a placeholder into the text, which would become part of the document. The
        /// caret stands in for it until the dictated text is inserted, as in the enclosing editor.
        override var insertDictationResultPlaceholder: Any {
            NSObject()
        }

        override func removeDictationResultPlaceholder(_ placeholder: Any, willInsertResult: Bool) {}

        override func frame(forDictationResultPlaceholder placeholder: Any) -> CGRect {
            caretRect(for: selectedTextRange?.start ?? endOfDocument)
        }

        /// Like dictation, a placeholder for other expected text stays out of the document.
        override func insertTextPlaceholder(with size: CGSize) -> UITextPlaceholder {
            UITextPlaceholder()
        }

        override func remove(_ textPlaceholder: UITextPlaceholder) {}

        private func typeOverSelection() {
            if markedTextRange == nil, selectedRange.length > 0 {
                onTypeOverSelection?()
            }
        }

        override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
            if isEditable {
                typeOverSelection()
                super.setMarkedText(markedText, selectedRange: selectedRange)
            }
        }

        override func setAttributedMarkedText(_ markedText: NSAttributedString?, selectedRange: NSRange) {
            if isEditable {
                typeOverSelection()
                super.setAttributedMarkedText(markedText, selectedRange: selectedRange)
            }
        }

        /// Stores committed marked text, for which UIKit doesn't report a text change.
        override func unmarkText() {
            let hadMarkedText = markedTextRange != nil
            super.unmarkText()
            if hadMarkedText {
                delegate?.textViewDidChange?(self)
            }
        }

        /// Commits a composition still in progress when the cell leaves its window.
        override func willMove(toWindow newWindow: UIWindow?) {
            if newWindow !== window {
                unmarkText()
            }
            super.willMove(toWindow: newWindow)
        }

        /// Copies the selection as Markdown and plain text, as the editor does.
        override func copy(_ sender: Any?) {
            guard let pasteboard = markdownEditor?.pasteboard,
                  let payload = markdownTableClipboardPayload(for: [selectedRange], in: textStorage),
                  let markdown = payload.markdown, let plainText = payload.plainText else {
                return
            }
            MarkdownEditorClipboard.write(markdown: markdown, plainText: plainText, to: pasteboard)
        }

        override func cut(_ sender: Any?) {
            guard isEditable, selectedRange.length > 0 else {
                return
            }
            copy(sender)
            replaceSelection(with: NSAttributedString())
        }

        override func paste(_ sender: Any?) {
            if let pasteboard = markdownEditor?.pasteboard, let payload = MarkdownEditorClipboard.read(from: pasteboard) {
                insert(payload)
            }
        }

        override func pasteAndMatchStyle(_ sender: Any?) {
            pastePlainText()
        }

        override func paste(itemProviders: [NSItemProvider]) {
            paste(contentsOf: itemProviders)
        }

        func clipboardPayload(in range: NSRange) -> MarkdownClipboardPayload? {
            markdownTableClipboardPayload(for: [range], in: textStorage)
        }

        func insert(_ payload: MarkdownClipboardPayload) {
            if isEditable, let insertion = grid?.beginPaste(of: payload, at: position) {
                replaceSelection(with: insertion)
            }
        }

        func moveText(in range: NSRange, to offset: Int) {
            guard isEditable, offset < range.location || offset > NSMaxRange(range) else {
                return
            }
            unmarkText()
            let text = textStorage.attributedSubstring(from: range)
            textStorage.replaceCharacters(in: range, with: "")
            let start = offset < range.location ? offset : offset - range.length
            textStorage.insert(text, at: start)
            selectedRange = NSRange(location: start + range.length, length: 0)
            delegate?.textViewDidChange?(self)
        }

        private func replaceSelection(with text: NSAttributedString) {
            if markedTextRange != nil {
                unmarkText()
            }
            let range = selectedRange
            textStorage.replaceCharacters(in: range, with: text)
            selectedRange = NSRange(location: range.location + text.length, length: 0)
            delegate?.textViewDidChange?(self)
        }

        override var undoManager: UndoManager? {
            var ancestor = superview
            while let view = ancestor {
                if let editor = view as? MarkdownTextView {
                    return editor.undoManager
                }
                ancestor = view.superview
            }
            return super.undoManager
        }

        override var keyCommands: [UIKeyCommand]? {
            [
                UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(tabForward)),
                UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(tabBackward)),
                UIKeyCommand(input: "b", modifierFlags: .command, action: #selector(toggleStrong)),
                UIKeyCommand(input: "i", modifierFlags: .command, action: #selector(toggleEmphasis)),
                UIKeyCommand(input: "x", modifierFlags: [.command, .shift], action: #selector(toggleStrikethrough))
            ]
        }

        @objc private func toggleStrong() {
            performMarkdownCommand(.toggleInline(.strong))
        }

        @objc private func toggleEmphasis() {
            performMarkdownCommand(.toggleInline(.emphasis))
        }

        @objc private func toggleStrikethrough() {
            performMarkdownCommand(.toggleInline(.strikethrough))
        }

        var markdownEditor: MarkdownTextView? {
            var ancestor = superview
            while let view = ancestor {
                if let editor = view as? MarkdownTextView {
                    return editor
                }
                ancestor = view.superview
            }
            return nil
        }

        private func performMarkdownCommand(_ command: MarkdownEditorCommand) {
            markdownEditor?.perform(command)
        }

        @objc private func tabForward() {
            onTab?(false)
        }

        @objc private func tabBackward() {
            onTab?(true)
        }
    }

#elseif canImport(AppKit)
    /// Creates the AppKit view used to edit a `MarkdownTableAttachment`.
    public final class MarkdownTableAttachmentViewProvider: NSTextAttachmentViewProvider {
        var availableWidth: CGFloat?
        private var grid: AppKitMarkdownTableGridView?

        deinit {
            // AppKit removes the view of a provider that goes away from its superview, even if a newer provider shows it.
            let id = ObjectIdentifier(self)
            if let grid, MainActor.assumeIsolated({ grid.providerID != id }) {
                view = nil
            }
        }

        /// Returns the grid's size for the available line width, or zero before the grid is loaded.
        override public func attachmentBounds(
            for attributes: [NSAttributedString.Key: Any],
            location: any NSTextLocation,
            textContainer: NSTextContainer?,
            proposedLineFragment: CGRect,
            position: CGPoint
        ) -> CGRect {
            let width = markdownTableAvailableWidth(parentWidth: proposedLineFragment.width, textContainer: textContainer)
            guard let grid = view as? AppKitMarkdownTableGridView else {
                return .zero
            }
            let resolvedWidth = width ?? availableWidth
            return MainActor.assumeIsolated {
                grid.updateAvailableWidth(resolvedWidth)
                return CGRect(origin: .zero, size: grid.intrinsicContentSize)
            }
        }

        /// Creates the native AppKit table grid.
        override public func loadView() {
            guard let attachment = textAttachment as? MarkdownTableAttachment else {
                view = nil
                return
            }
            let controller = attachment.controller
            let maximumWidth = availableWidth
            let textLayoutManager = textLayoutManager.map(ObjectIdentifier.init)
            let grid = MainActor.assumeIsolated {
                controller.grid(in: textLayoutManager) {
                    AppKitMarkdownTableGridView(controller: controller, maximumWidth: maximumWidth)
                }
            }
            MainActor.assumeIsolated {
                let size = grid.intrinsicContentSize
                grid.frame.size = size
                grid.layoutSubtreeIfNeeded()
            }
            tracksTextAttachmentViewBounds = true
            let id = ObjectIdentifier(self)
            MainActor.assumeIsolated { grid.providerID = id }
            self.grid = grid
            view = grid
        }
    }

    @MainActor final class AppKitMarkdownTableGridView: NSView, NSTextViewDelegate {
        private(set) var attachmentResizeCount = 0
        /// Identifies the newest of the attachment's view providers, which all show this grid.
        var providerID: ObjectIdentifier?
        /// The attachment owns the controller, which keeps this grid for reuse.
        private weak var controller: MarkdownTableController?
        private var maximumWidth: CGFloat?
        /// The cells of each row, starting with the header. Subviews have the same order.
        private var rows: [[AppKitMarkdownTableCellTextView]] = []
        private var fields: [MarkdownTableCellPosition: AppKitMarkdownTableCellTextView] = [:]
        private var isEditingCell = false
        private var cellLayout = MarkdownTableCellLayoutCache(positions: [], columnCount: 0)
        private var cellHeights: [MarkdownTableCellPosition: CGFloat] = [:]
        private var rowHeights: [MarkdownTableCellPosition.Section: CGFloat] = [:]

        init(controller: MarkdownTableController, maximumWidth: CGFloat?) {
            self.controller = controller
            self.maximumWidth = maximumWidth
            super.init(frame: .zero)
            rebuild()
            controller.onPresentationChange = { [weak self] change in
                // The grid already shows its own edit, but not a table its owner presents during it.
                guard let self, !self.isEditingCell || self.controller?.isPresenting == true else {
                    return
                }
                self.apply(change)
                self.resizeAttachment()
            }
            controller.onFocusRequest = { [weak self] in
                self?.focusActiveSelection()
            }
            controller.commitComposition = { [weak self] in
                self?.fields.values.forEach { $0.unmarkText() }
            }
            controller.isComposing = { [weak self] in
                self?.fields.values.contains { $0.hasMarkedText() } ?? false
            }
            controller.cellTexts = { [weak self] in
                self?.fields.values.map { $0.attributedString() } ?? []
            }
            controller.onEditabilityChange = { [weak self] in
                guard let self, let controller = self.controller else {
                    return
                }
                for field in self.fields.values {
                    field.isEditable = controller.isEditable
                }
            }
            controller.onTypingAttributesChange = { [weak self] attributes in
                guard let self, let selection = self.controller?.activeSelection, let field = self.fields[selection.position] else {
                    return
                }
                field.setSelectedRange(clamped(selection.range, toUTF16Length: field.string.utf16.count))
                self.window?.makeFirstResponder(field)
                field.typingAttributes = attributes
                self.controller?.caretLinkDidChange(attributes, caret: field.selectedRange().location, in: field.attributedString(), of: field.position)
            }
            controller.onCellEntry = { [weak self] position, direction in
                self?.enterCell(at: position, moving: direction)
            }
        }

        required init?(coder: NSCoder) {
            nil
        }

        override var intrinsicContentSize: NSSize {
            CGSize(width: cellLayout.widths.reduce(0, +), height: rowHeights.values.reduce(0, +))
        }

        /// Places the cells. Their sizes are known, and Auto Layout takes too long in tables with many rows.
        override func layout() {
            super.layout()
            let frames = MarkdownTableColumnLayout.cellFrames(
                columnWidths: cellLayout.widths,
                rowHeights: rows.indices.map { rowHeights[MarkdownTableCellPosition(row: $0, column: 0).section] ?? 0 },
                isRightToLeft: userInterfaceLayoutDirection == .rightToLeft
            )
            for (field, frame) in zip(rows.joined(), frames) where field.frame != frame {
                field.frame = frame
            }
        }

        /// Rows run from the top.
        override var isFlipped: Bool { true }

        override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
            didSet { needsLayout = true }
        }

        func textDidChange(_ notification: Notification) {
            guard let field = notification.object as? AppKitMarkdownTableCellTextView, let controller else {
                return
            }
            selectionDidChange(in: field)
            if !field.hasMarkedText() {
                isEditingCell = true
                controller.updateRichCell(at: field.position, text: field.attributedString(), previousSelection: field.stored.selection)
                isEditingCell = false
                field.stored = MarkdownTableStoredCell(text: field.string, selection: field.selectedRange())
                // The owner may have replaced the table, and this cell with it, during the edit.
                if fields[field.position] === field, let textStorage = field.textStorage, controller.showStoredStyle(in: textStorage, at: field.position, defaultTheme: .basic) {
                    selectionDidChange(in: field)
                }
            }
            if fields[field.position] === field, updateColumnWidths(changedCells: [field.position]) {
                resizeAttachment()
            }
            if !field.hasMarkedText() {
                controller.compositionDidEnd()
            }
        }

        func textDidBeginEditing(_ notification: Notification) {
            guard let field = notification.object as? AppKitMarkdownTableCellTextView, let controller else {
                return
            }
            // AppKit posts this right before the first change, which keeps a style chosen at the caret.
            controller.activeTypingAttributes = field.typingAttributes
            controller.updateSelection(at: field.position, range: field.selectedRange())
        }

        /// Makes text typed next take the style around it, and reports the selection.
        private func selectionDidChange(in field: AppKitMarkdownTableCellTextView) {
            guard let controller else {
                return
            }
            field.stored.selectionDidChange(to: field.selectedRange(), in: field.string)
            if !field.hasMarkedText() {
                controller.caretDidMove(to: field.selectedRange(), in: field.attributedString(), of: field.position)
                field.typingAttributes = controller.typingAttributes(for: field.selectedRange(), in: field.attributedString(), at: field.position, defaultTheme: .basic)
            }
            controller.activeTypingAttributes = field.typingAttributes
            controller.updateSelection(at: field.position, range: field.selectedRange())
        }

        func textDidEndEditing(_ notification: Notification) {
            // A cell resigning first responder ends editing while it still is one. AppKit
            // also ends the edits of a cell that was never focused, which had no selection.
            guard let field = notification.object as? AppKitMarkdownTableCellTextView,
                  window?.firstResponder === field else {
                return
            }
            field.unmarkText()
            controller?.endSelection(at: field.position)
        }

        func textView(_ textView: NSTextView, shouldChangeTextInRanges ranges: [NSValue], replacementStrings: [String]?) -> Bool {
            guard let field = textView as? AppKitMarkdownTableCellTextView, ranges.count == 1, let replacement = replacementStrings?.first else {
                return true
            }
            return !field.changeCase(in: ranges[0].rangeValue, to: replacement)
        }

        func textView(
            _ textView: NSTextView,
            didCheckTextIn range: NSRange,
            types checkingTypes: NSTextCheckingTypes,
            options: [NSSpellChecker.OptionKey: Any],
            results: [NSTextCheckingResult],
            orthography: NSOrthography,
            wordCount: Int
        ) -> [NSTextCheckingResult] {
            textView.resultsThatKeepCode(results)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let field = notification.object as? AppKitMarkdownTableCellTextView,
                  window?.firstResponder === field else {
                return
            }
            selectionDidChange(in: field)
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            (textView as? AppKitMarkdownTableCellTextView)?.markdownEditor?.scrollToHeading(link: link) ?? false
        }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard let field = textView as? AppKitMarkdownTableCellTextView, field.isEditable, let controller else {
                return false
            }
            switch commandSelector {
                case #selector(NSResponder.insertTab(_:)):
                    // Tabbing from the last cell appends a row.
                    if let destination = controller.moveForward(from: field.position) {
                        rebuildIfNeededAndFocus(destination)
                    }
                case #selector(NSResponder.insertBacktab(_:)):
                    if let destination = controller.moveBackward(from: field.position) {
                        rebuildIfNeededAndFocus(destination)
                    } else {
                        field.markdownEditor?.leaveTable(moving: .backward)
                    }
                default:
                    return false
            }
            return true
        }

        /// Moves the caret to the neighbouring cell, or out of the table when there is none.
        private func moveCaret(from field: AppKitMarkdownTableCellTextView, past edge: MarkdownTableCellEdge) {
            guard let controller else {
                return
            }
            let step: Int
            let position: MarkdownTableCellPosition?
            switch edge {
                case .top,
                     .bottom:
                    step = edge == .top ? -1 : 1
                    position = MarkdownTableCellPosition(row: field.position.row + step, column: field.position.column)
                case .left,
                     .right:
                    // Columns run from the right in a right-to-left layout.
                    step = (edge == .left) == (userInterfaceLayoutDirection == .leftToRight) ? -1 : 1
                    let index = field.position.row * controller.columnCount + field.position.column + step
                    position = index < 0
                        ? nil
                        : MarkdownTableCellPosition(row: index / controller.columnCount, column: index % controller.columnCount)
            }
            guard let destination = position.flatMap({ fields[$0] }) else {
                field.markdownEditor?.leaveTable(moving: step < 0 ? .backward : .forward)
                return
            }
            let isAtStart = switch edge {
                case .top: false
                case .bottom: true
                case .left: destination.isRightToLeft
                case .right: !destination.isRightToLeft
            }
            focus(destination, at: isAtStart ? 0 : destination.string.utf16.count)
        }

        private func enterCell(at position: MarkdownTableCellPosition, moving direction: MarkdownMoveDirection) {
            if let field = fields[position] {
                focus(field, at: direction == .forward ? 0 : field.string.utf16.count)
            }
        }

        private func focus(_ field: AppKitMarkdownTableCellTextView, at offset: Int) {
            field.setSelectedRange(NSRange(location: offset, length: 0))
            selectionDidChange(in: field)
            window?.makeFirstResponder(field)
            field.scrollRangeToVisible(field.selectedRange())
        }

        private func rebuild() {
            guard let controller else {
                return
            }
            let images = markdownTableReusableImages(in: fields.values.map { $0.attributedString() })
            fields.removeAll()
            cellHeights.removeAll()
            rowHeights.removeAll()
            let count = max(controller.columnCount, 1)
            rows = (0 ... controller.table.rows.count).map { row in
                makeRow(row, columnCount: count, reusing: images)
            }
            for field in rows.joined() {
                fields[field.position] = field
            }
            subviews = Array(rows.joined())
            cellLayout = MarkdownTableCellLayoutCache(positions: Array(fields.keys), columnCount: count)
            updateColumnWidths()
            invalidateIntrinsicContentSize()
        }

        /// Updates only the cells a table mutation changed, rebuilding when the change
        /// does not describe the difference between the grid and the table.
        private func apply(_ change: MarkdownTablePresentationChange) {
            guard let controller else {
                return
            }
            let columnCount = cellLayout.widths.count
            let rowCount = rows.count
            let rowDelta = controller.table.rows.count + 1 - rowCount
            let columnDelta = max(controller.columnCount, 1) - columnCount
            switch change {
                case let .cell(position) where rowDelta == 0 && columnDelta == 0 && fields[position] != nil:
                    if let field = fields[position] {
                        configureText(of: field, reusing: markdownTableReusableImages(in: [field.attributedString()]))
                    }
                    updateColumnWidths(changedCells: [position])
                case let .insertedRow(row) where rowDelta == 1 && columnDelta == 0 && row >= 0 && row < rowCount:
                    rows.insert(makeRow(row + 1, columnCount: columnCount), at: row + 1)
                    reindex(previousColumns: Array(0 ..< columnCount))
                case let .removedRow(row) where rowDelta == -1 && columnDelta == 0 && row >= 0 && row + 1 < rowCount:
                    rows.remove(at: row + 1)
                    reindex(previousColumns: Array(0 ..< columnCount))
                case let .insertedColumn(column) where rowDelta == 0 && columnDelta == 1 && column >= 0 && column <= columnCount:
                    for row in rows.indices {
                        rows[row].insert(makeField(at: MarkdownTableCellPosition(row: row, column: column)), at: column)
                    }
                    reindex(previousColumns: (0 ... columnCount).map { $0 < column ? $0 : $0 == column ? nil : $0 - 1 })
                case let .removedColumn(column) where rowDelta == 0 && columnDelta == -1 && column >= 0 && column < columnCount:
                    for row in rows.indices {
                        rows[row].remove(at: column)
                    }
                    reindex(previousColumns: (0 ..< columnCount - 1).map { $0 < column ? $0 : $0 + 1 })
                default:
                    rebuild()
            }
        }

        /// Renumbers cells after rows or columns were inserted or removed, keeping the
        /// measurements of moved cells and measuring only the new ones.
        private func reindex(previousColumns: [Int?]) {
            var updatedFields: [MarkdownTableCellPosition: AppKitMarkdownTableCellTextView] = [:]
            var previousPositions: [MarkdownTableCellPosition: MarkdownTableCellPosition] = [:]
            var updatedHeights: [MarkdownTableCellPosition: CGFloat] = [:]
            var newCells: [MarkdownTableCellPosition] = []
            subviews = Array(rows.joined())
            for (row, cells) in rows.enumerated() {
                for (column, field) in cells.enumerated() {
                    let position = MarkdownTableCellPosition(row: row, column: column)
                    if fields[field.position] === field {
                        previousPositions[position] = field.position
                        updatedHeights[position] = cellHeights[field.position]
                        if controller?.activeSelection?.position == field.position, field.position != position {
                            controller?.updateSelection(at: position, range: field.selectedRange())
                        }
                    } else {
                        newCells.append(position)
                    }
                    field.position = position
                    field.setAccessibilityLabel(markdownTableAccessibilityLabel(for: position))
                    updatedFields[position] = field
                }
            }
            fields = updatedFields
            cellHeights = updatedHeights
            rowHeights.removeAll()
            cellLayout.reindex(
                positions: Array(updatedFields.keys),
                columnCount: previousColumns.count,
                previousPositions: previousPositions,
                previousColumns: previousColumns
            )
            updateColumnWidths(changedCells: newCells, remeasuringAllRows: true)
            invalidateIntrinsicContentSize()
        }

        /// Makes the cells of a row, where row zero is the header. Their images keep the attachments in
        /// `images` that show them.
        private func makeRow(
            _ row: Int,
            columnCount: Int,
            reusing images: MarkdownProjectionBuilder.ReusableAttachments? = nil
        ) -> [AppKitMarkdownTableCellTextView] {
            (0 ..< columnCount).map { column in
                makeField(at: MarkdownTableCellPosition(row: row, column: column), reusing: images)
            }
        }

        private func makeField(
            at position: MarkdownTableCellPosition,
            reusing images: MarkdownProjectionBuilder.ReusableAttachments? = nil
        ) -> AppKitMarkdownTableCellTextView {
            let field = AppKitMarkdownTableCellTextView(position: position)
            field.onCaretPastEdge = { [weak self, weak field] edge in
                if let field {
                    self?.moveCaret(from: field, past: edge)
                }
            }
            field.onTypeOverSelection = { [weak controller, weak field] in
                guard let field else {
                    return
                }
                controller?.caretLinkDidChange(
                    field.typingAttributes,
                    caret: NSMaxRange(field.selectedRange()),
                    in: field.attributedString(),
                    of: field.position
                )
            }
            field.insertionForPaste = { [weak controller, weak field] payload in
                // Pasted text brings its own formatting, so a link open at the caret ends.
                controller?.caretLink = nil
                return field.flatMap { controller?.insertion(for: payload, at: $0.position, defaultTheme: .basic) }
            }
            field.onContextSelection = { [weak controller, weak field] range in
                guard let field else {
                    return
                }
                controller?.updateSelection(at: field.position, range: range)
            }
            configureText(of: field, reusing: images)
            field.delegate = self
            field.isEditable = controller?.isEditable ?? false
            field.backgroundColor = position.section == .header ? .controlBackgroundColor : .textBackgroundColor
            field.drawsBackground = true
            field.isRichText = true
            field.linkTextAttributes = MarkdownEditorTheme.linkTextAttributes
            field.allowsUndo = false
            field.isHorizontallyResizable = false
            field.isVerticallyResizable = false
            field.textContainerInset = NSSize(width: 8, height: 4)
            field.textContainer?.lineFragmentPadding = 0
            field.textContainer?.widthTracksTextView = true
            field.wantsLayer = true
            field.updateBorderColor()
            field.layer?.borderWidth = 0.5
            field.setAccessibilityLabel(markdownTableAccessibilityLabel(for: position))
            return field
        }

        /// Sets a cell's text the same way for new and updated cells.
        private func configureText(of field: AppKitMarkdownTableCellTextView, reusing images: MarkdownProjectionBuilder.ReusableAttachments?) {
            guard let controller else {
                return
            }
            field.textStorage?.setAttributedString(controller.richText(at: field.position, defaultTheme: .basic, reusing: images))
            field.stored = MarkdownTableStoredCell(text: field.string, selection: field.selectedRange())
            field.alignment = controller.alignment(at: field.position)
            field.typingAttributes = controller.typingAttributes(for: field.selectedRange(), in: field.attributedString(), at: field.position, defaultTheme: .basic)
        }

        /// Lays out changed cells, or every cell when nil. Removing cells can lower
        /// any row's height, so structural changes check every row.
        @discardableResult private func updateColumnWidths(
            changedCells: [MarkdownTableCellPosition]? = nil,
            remeasuringAllRows: Bool = false
        ) -> Bool {
            let fields = self.fields
            let previousWidths = cellLayout.widths
            let affected = cellLayout.update(changedCells: changedCells, availableWidth: maximumWidth) { position in
                guard let field = fields[position] else {
                    return MarkdownTableColumnLayout.minimumColumnWidth
                }
                return markdownTableCellTextWidth(field.attributedString()) + 16
            }
            let widths = cellLayout.widths
            var affectedRows = remeasuringAllRows ? Set(rows.compactMap(\.first?.position.section)) : []
            for position in affected {
                guard let field = fields[position] else {
                    continue
                }
                field.layoutWidth = widths[position.column]
                cellHeights[position] = field.intrinsicContentSize.height
                affectedRows.insert(position.section)
            }
            var heightChanged = false
            for section in affectedRows {
                let height = widths.indices.compactMap { cellHeights[.init(section: section, column: $0)] }.max() ?? 28
                if rowHeights[section] != height {
                    rowHeights[section] = height
                    heightChanged = true
                }
            }
            let dimensionsChanged = previousWidths != widths || heightChanged
            if dimensionsChanged {
                needsLayout = true
            }
            return dimensionsChanged
        }

        func updateAvailableWidth(_ width: CGFloat?) {
            guard maximumWidth != width else {
                return
            }
            maximumWidth = width
            updateColumnWidths()
            // TextKit asks for the new size with the width, so it knows it already.
            resizeAttachment(invalidatingLayout: false)
        }

        private func resizeAttachment(invalidatingLayout: Bool = true) {
            attachmentResizeCount += 1
            invalidateIntrinsicContentSize()
            let size = intrinsicContentSize
            guard frame.size != size else {
                return
            }
            frame.size = size
            // AppKit does not move the text below when an attachment view grows during a nested text edit.
            if invalidatingLayout, let editor = rows.first?.first?.markdownEditor,
               let storage = editor.textStorage, let manager = editor.textLayoutManager {
                _ = invalidateMarkdownTableLayout(of: controller, in: storage, manager: manager)
                editor.needsLayout = true
            }
        }

        private func rebuildIfNeededAndFocus(_ position: MarkdownTableCellPosition) {
            if fields[position] == nil {
                rebuild()
            }
            guard let field = fields[position] else {
                return
            }
            focus(field, at: 0)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            focusActiveSelection()
        }

        private func focusActiveSelection() {
            guard let selection = controller?.activeSelection,
                  let field = fields[selection.position] else {
                return
            }
            field.setSelectedRange(clamped(selection.range, toUTF16Length: field.string.utf16.count))
            window?.makeFirstResponder(field)
            selectionDidChange(in: field)
        }
    }

    /// The side of a cell's text that an arrow key moves the caret past.
    private enum MarkdownTableCellEdge {
        case top
        case bottom
        case left
        case right
    }

    @MainActor private final class AppKitMarkdownTableCellTextView: NSTextView {
        var position: MarkdownTableCellPosition
        /// Called when an arrow key can't move the caret any further inside the cell.
        var onCaretPastEdge: ((MarkdownTableCellEdge) -> Void)?
        /// Called before typed text replaces selected text.
        var onTypeOverSelection: (() -> Void)?
        /// The text that pasting or dropping a pasteboard's contents adds to the cell.
        var insertionForPaste: ((MarkdownClipboardPayload) -> NSAttributedString?)?
        var onContextSelection: ((NSRange) -> Void)?
        /// Whether AppKit is committing marked text, which it first replaces with empty marked text.
        private var isUnmarkingText = false
        /// Whether text is pasted or dropped, which brings its own formatting.
        private var isPasting = false
        /// Whether the text that AppKit is dragging was already moved, so AppKit doesn't delete it.
        private var movedDraggedText = false
        private var settingObservations: [NSKeyValueObservation] = []
        /// The text that the table stores for this cell.
        var stored = MarkdownTableStoredCell(text: "", selection: NSRange())
        var layoutWidth: CGFloat = MarkdownTableColumnLayout.minimumColumnWidth
        private let cellContentStorage: NSTextContentStorage

        /// Uses TextKit 2, which shows attachment views such as images loading in the cell.
        init(position: MarkdownTableCellPosition) {
            self.position = position
            let contentStorage = NSTextContentStorage()
            let layoutManager = NSTextLayoutManager()
            let textContainer = NSTextContainer()
            contentStorage.addTextLayoutManager(layoutManager)
            layoutManager.textContainer = textContainer
            self.cellContentStorage = contentStorage
            super.init(frame: .zero, textContainer: textContainer)
            postsFrameChangedNotifications = false
            // Without clipping, the visible rectangle of a cell outside the visible part of the table is not empty.
            clipsToBounds = true
        }

        required init?(coder: NSCoder) {
            nil
        }

        /// Cells that a scroll view hides wait, because AppKit asks for their layout again when they appear.
        override func layout() {
            if !visibleRect.isEmpty {
                super.layout()
            }
        }

        /// Every text view observes the frame changes of all views, so resizing a table whose cells, and
        /// the views AppKit adds to them, posted theirs would take time with the square of its rows.
        override func didAddSubview(_ subview: NSView) {
            super.didAddSubview(subview)
            subview.postsFrameChangedNotifications = false
        }

        /// Always `nil`, so AppKit's own formatting, such as underline, colors and fonts, changes nothing.
        override var rangesForUserCharacterAttributeChange: [NSValue]? { nil }
        /// Always `nil`, because Markdown doesn't store paragraph styles such as alignment.
        override var rangesForUserParagraphAttributeChange: [NSValue]? { nil }

        // AppKit applies writing directions without asking for the ranges above.
        override func makeBaseWritingDirectionNatural(_ sender: Any?) {}
        override func makeBaseWritingDirectionLeftToRight(_ sender: Any?) {}
        override func makeBaseWritingDirectionRightToLeft(_ sender: Any?) {}
        override func makeTextWritingDirectionNatural(_ sender: Any?) {}
        override func makeTextWritingDirectionLeftToRight(_ sender: Any?) {}
        override func makeTextWritingDirectionRightToLeft(_ sender: Any?) {}

        override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
            super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
            if stillSelecting {
                NotificationCenter.default.post(name: .markdownSelectionIsChanging, object: self)
            }
        }

        override func insertText(_ string: Any, replacementRange: NSRange) {
            typeOverSelection()
            super.insertText(string, replacementRange: replacementRange)
        }

        private func typeOverSelection() {
            if !hasMarkedText(), selectedRange().length > 0 {
                onTypeOverSelection?()
            }
        }

        /// Deleting all of its marked text cancels a composition. AppKit reports that text change while
        /// the cell still counts as composing.
        override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
            typeOverSelection()
            super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
            if !isUnmarkingText, !hasMarkedText() {
                didChangeText()
            }
        }

        /// Stores committed marked text, for which AppKit doesn't report a text change.
        override func unmarkText() {
            let hadMarkedText = hasMarkedText()
            isUnmarkingText = true
            super.unmarkText()
            isUnmarkingText = false
            if hadMarkedText {
                didChangeText()
            }
        }

        /// Commits a composition still in progress when the cell leaves its window.
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== window {
                unmarkText()
            }
            super.viewWillMove(toWindow: newWindow)
        }

        /// Copies the selection as Markdown and plain text, as the editor does. Cutting copies the same way.
        override func copy(_ sender: Any?) {
            if let pasteboard = markdownEditor?.pasteboard,
               let payload = markdownTableClipboardPayload(for: selectedRanges.map(\.rangeValue), in: attributedString()) {
                MarkdownEditorClipboard.write(payload, to: pasteboard)
            }
        }

        override func paste(_ sender: Any?) {
            if let pasteboard = markdownEditor?.pasteboard, readSelection(from: pasteboard) {
                scrollRangeToVisible(selectedRange())
            }
        }

        /// Copying and dragging offer Markdown and plain text, as the editor's text does.
        override var writablePasteboardTypes: [NSPasteboard.PasteboardType] {
            [NSPasteboard.PasteboardType(UTType.markdown.identifier), .string]
        }

        override func writeSelection(to pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
            let payload = markdownTableClipboardPayload(for: selectedRanges.map(\.rangeValue), in: attributedString())
            guard let text = type == .string ? payload?.plainText : payload?.markdown else {
                return false
            }
            return pasteboard.setString(text, forType: type)
        }

        /// Pasting and dropping read only what a cell can store, which for a URL alone is its address.
        override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
            writablePasteboardTypes + [.URL]
        }

        override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
            readablePasteboardTypes
        }

        override func readSelection(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
            let url = NSURL(from: pasteboard).map { ($0 as URL).pastedText }
            guard isEditable, var payload = MarkdownEditorClipboard.read(from: pasteboard) ?? url.map({ MarkdownClipboardPayload(plainText: $0) }) else {
                return false
            }
            if type == .string, payload.plainText != nil {
                payload.markdown = nil
            }
            guard let insertion = insertionForPaste?(payload) else {
                return false
            }
            if hasMarkedText() {
                unmarkText()
            }
            let ranges = selectedRanges
            let first = selectedRange()
            let emptied = ranges.dropFirst()
            isPasting = true
            defer { isPasting = false }
            guard let textStorage, shouldChangeText(inRanges: ranges, replacementStrings: [insertion.string] + emptied.map { _ in "" }) else {
                return false
            }
            for range in emptied.reversed() {
                textStorage.deleteCharacters(in: range.rangeValue)
            }
            textStorage.replaceCharacters(in: first, with: insertion)
            setSelectedRange(NSRange(location: first.location + insertion.length, length: 0))
            didChangeText()
            return true
        }

        /// Moves the selection when it is dropped inside this cell, as one edit. AppKit would make two, and the
        /// document would hold the text twice between them.
        override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
            guard isEditable, sender.draggingSource as? NSTextView === self, selectedRanges.count == 1,
                  !sender.draggingSourceOperationMask.isDisjoint(with: [.move, .generic]), let textStorage else {
                return super.performDragOperation(sender)
            }
            movedDraggedText = true
            let range = selectedRange()
            let offset = characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil))
            let changed = NSUnionRange(range, NSRange(location: offset, length: 0))
            let text = NSMutableAttributedString(attributedString: textStorage.attributedSubstring(from: changed))
            text.deleteCharacters(in: NSRange(location: range.location - changed.location, length: range.length))
            let start = offset < range.location ? offset : offset - range.length
            guard changed != range, !hasMarkedText() else {
                return true
            }
            text.insert(textStorage.attributedSubstring(from: range), at: start - changed.location)
            isPasting = true
            defer { isPasting = false }
            guard shouldChangeText(in: changed, replacementString: text.string) else {
                return false
            }
            textStorage.replaceCharacters(in: changed, with: text)
            setSelectedRange(NSRange(location: start + range.length, length: 0))
            didChangeText()
            return true
        }

        /// Ends a drag. Text that `performDragOperation(_:)` moved is not deleted once more.
        override func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            super.draggingSession(session, endedAt: screenPoint, operation: movedDraggedText ? .copy : operation)
            movedDraggedText = false
        }

        /// Makes an edit that only changes the case of text in several styles, such as Edit > Transformations >
        /// Make Upper Case, for which TextKit would use the first style for all of the text. Returns false for other edits.
        func changeCase(in range: NSRange, to replacement: String) -> Bool {
            guard !isPasting, !hasMarkedText(), let textStorage, range.length > 0, NSMaxRange(range) <= textStorage.length else {
                return false
            }
            let text = textStorage.attributedSubstring(from: range)
            guard !text.isTextInOneStyle, let changed = text.changingCase(to: replacement) else {
                return false
            }
            let selection = selectedRange().afterReplacing(range, withLength: changed.length)
            textStorage.replaceCharacters(in: range, with: changed)
            setSelectedRange(selection)
            didChangeText()
            return true
        }

        /// Control-Return adds a line like Return, because AppKit's line separator isn't Markdown.
        override func insertLineBreak(_ sender: Any?) {
            insertNewline(sender)
        }

        override func moveLeft(_ sender: Any?) {
            moveCaret(past: .left) { super.moveLeft(sender) }
        }

        override func moveRight(_ sender: Any?) {
            moveCaret(past: .right) { super.moveRight(sender) }
        }

        override func moveUp(_ sender: Any?) {
            moveCaret(past: .top) { super.moveUp(sender) }
        }

        override func moveDown(_ sender: Any?) {
            moveCaret(past: .bottom) { super.moveDown(sender) }
        }

        /// Moves the caret natively, or out of the cell when it is at that edge already.
        private func moveCaret(past edge: MarkdownTableCellEdge, natively: () -> Void) {
            let selection = selectedRange()
            guard selection.length == 0, !hasMarkedText() else {
                return natively()
            }
            switch edge {
                case .top where lineFrame(at: selection.location, affinity: selectionAffinity)?.minY == lineFrame(at: 0)?.minY,
                     .bottom where lineFrame(at: selection.location, affinity: selectionAffinity)?.maxY == lineFrame(at: string.utf16.count)?.maxY:
                    onCaretPastEdge?(edge)
                case .top,
                     .bottom:
                    natively()
                case .left,
                     .right:
                    // The caret stops at the edge that the text's direction puts there.
                    natively()
                    if selectedRange() == selection {
                        onCaretPastEdge?(edge)
                    }
            }
        }

        /// The frame of the caret at an offset, which is as high as its line.
        private func lineFrame(at offset: Int, affinity: NSSelectionAffinity = .downstream) -> CGRect? {
            guard let textLayoutManager,
                  let location = cellContentStorage.location(cellContentStorage.documentRange.location, offsetBy: offset) else {
                return nil
            }
            textLayoutManager.ensureLayout(for: cellContentStorage.documentRange)
            var frame: CGRect?
            textLayoutManager.enumerateTextSegments(
                in: NSTextRange(location: location),
                type: .selection,
                options: affinity == .upstream ? .upstreamAffinity : []
            ) { _, segment, _, _ in
                frame = segment
                return false
            }
            return frame
        }

        /// Scrolls the views around the cell, because AppKit only scrolls the document of a scroll view this way.
        override func scrollRangeToVisible(_ range: NSRange) {
            guard let start = lineFrame(at: range.location), let end = lineFrame(at: NSMaxRange(range)) else {
                return
            }
            let lines = start.union(end).offsetBy(dx: textContainerInset.width, dy: textContainerInset.height)
            guard !visibleRect.contains(lines) else {
                return
            }
            // A cell that was just added, or that grew, gets its place in a layout pass.
            markdownEditor?.layoutSubtreeIfNeeded()
            scrollToVisible(lines.insetBy(dx: -textContainerInset.width, dy: -textContainerInset.height))
        }

        /// Whether the cell's text starts at the right.
        var isRightToLeft: Bool {
            textLayoutManager?.baseWritingDirection(at: cellContentStorage.documentRange.location) == .rightToLeft
        }

        /// The settings of Edit > Substitutions and Edit > Spelling and Grammar, which cells share with the editor.
        private static let textSettings: [ReferenceWritableKeyPath<NSTextView, Bool>] = [
            \.isAutomaticQuoteSubstitutionEnabled,
            \.isAutomaticDashSubstitutionEnabled,
            \.isAutomaticSpellingCorrectionEnabled,
            \.isAutomaticTextReplacementEnabled,
            \.isAutomaticTextCompletionEnabled,
            \.isAutomaticDataDetectionEnabled,
            \.isAutomaticLinkDetectionEnabled,
            \.isContinuousSpellCheckingEnabled,
            \.isGrammarCheckingEnabled,
            \.smartInsertDeleteEnabled
        ]

        /// Shares the text settings with the editor while the cell has focus, because the user can change them in
        /// the cell, and the host or the user in the editor.
        override func becomeFirstResponder() -> Bool {
            settingObservations = markdownEditor.map { editor in
                Self.textSettings.flatMap { setting in
                    [copy(setting, from: editor, to: self, options: .initial), copy(setting, from: self, to: editor)]
                }
            } ?? []
            return super.becomeFirstResponder()
        }

        override func resignFirstResponder() -> Bool {
            let resigns = super.resignFirstResponder()
            if resigns {
                settingObservations = []
            }
            return resigns
        }

        private func copy(
            _ setting: ReferenceWritableKeyPath<NSTextView, Bool>,
            from source: NSTextView,
            to destination: NSTextView,
            options: NSKeyValueObservingOptions = []
        ) -> NSKeyValueObservation {
            // A key path never changes, but one to a property of the main actor isn't Sendable.
            nonisolated(unsafe) let setting = setting
            return source.observe(setting, options: options) { [weak destination] source, _ in
                if let destination, destination[keyPath: setting] != source[keyPath: setting] {
                    destination[keyPath: setting] = source[keyPath: setting]
                }
            }
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateBorderColor()
        }

        /// Resolves the border in this view's appearance, since layers keep a fixed color.
        func updateBorderColor() {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                layer?.borderColor = NSColor.gridColor.cgColor
            }
        }

        override func menu(for event: NSEvent) -> NSMenu? {
            if window?.firstResponder !== self {
                setSelectedRange(NSRange(location: characterIndexForInsertion(at: convert(event.locationInWindow, from: nil)), length: 0))
                window?.makeFirstResponder(self)
            }
            let selection = selectedRange()
            let menu = (super.menu(for: event)?.copy() as? NSMenu) ?? NSMenu()
            if selection.length > 0 {
                setSelectedRange(selection)
            }
            guard let editor = markdownEditor else {
                return menu
            }
            onContextSelection?(selectedRange())
            let groups = [
                (localized("Style"), selectedRange().length > 0 ? MarkdownEditorCommand.contextualInlineCommands : []),
                (localized("Table"), tableContextCommands)
            ]
            if !menu.items.isEmpty {
                menu.addItem(.separator())
            }
            for (title, commands) in groups where !commands.isEmpty {
                let submenu = NSMenu(title: title)
                submenu.autoenablesItems = false
                for (title, command) in commands {
                    let item = NSMenuItem(title: title, action: #selector(performContextCommand(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = command
                    item.isEnabled = editor.canPerform(command)
                    submenu.addItem(item)
                }
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.submenu = submenu
                menu.addItem(item)
            }
            return menu
        }

        var markdownEditor: MarkdownTextView? {
            var ancestor = superview
            while let view = ancestor {
                if let editor = view as? MarkdownTextView {
                    return editor
                }
                ancestor = view.superview
            }
            return nil
        }

        @objc private func performContextCommand(_ sender: NSMenuItem) {
            guard let command = sender.representedObject as? MarkdownEditorCommand else {
                return
            }
            window?.makeFirstResponder(self)
            onContextSelection?(selectedRange())
            markdownEditor?.perform(command)
        }

        /// AppKit offers key equivalents to every view in the window, so only the
        /// focused cell turns them into formatting commands.
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard window?.firstResponder === self else {
                return super.performKeyEquivalent(with: event)
            }
            let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
            let style: MarkdownInlineStyle? = switch (event.charactersIgnoringModifiers?.lowercased(), modifiers) {
                case ("b", .command): .strong
                case ("i", .command): .emphasis
                case ("x", [.command, .shift]): .strikethrough
                default: nil
            }
            if let style {
                var ancestor = superview
                while let view = ancestor {
                    if let editor = view as? MarkdownTextView {
                        editor.perform(.toggleInline(style)); return true
                    }
                    ancestor = view.superview
                }
            }
            return super.performKeyEquivalent(with: event)
        }

        override var intrinsicContentSize: NSSize {
            let bounds = attributedString().boundingRect(
                with: NSSize(width: max(1, layoutWidth - 16), height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            )
            return NSSize(width: NSView.noIntrinsicMetric, height: max(ceil(bounds.height) + 8, 28))
        }
    }
#endif
