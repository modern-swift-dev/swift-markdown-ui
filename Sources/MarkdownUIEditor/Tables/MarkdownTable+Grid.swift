internal import MarkdownUICore

extension MarkdownTableCellPosition {
    /// Creates a cell address from a row number, where row zero is the header.
    init(row: Int, column: Int) {
        self.init(section: row == 0 ? .header : .body(row: row - 1), column: column)
    }

    /// The row number, where row zero is the header.
    var row: Int {
        switch section {
            case .header: 0
            case let .body(row): row + 1
        }
    }
}

extension MarkdownTable {
    /// Number of columns after considering every row and alignment marker.
    var columnCount: Int {
        max(1, alignments.count, header.cells.count, rows.lazy.map(\.cells.count).max() ?? 0)
    }

    /// A cell's content, which is empty for a cell that a shorter row lacks, or nil outside the grid.
    func content(at position: MarkdownTableCellPosition) -> [MarkdownInline]? {
        guard (0 ..< columnCount).contains(position.column) else {
            return nil
        }
        let cells: [MarkdownTableCell]
        switch position.section {
            case .header:
                cells = header.cells
            case let .body(row):
                guard rows.indices.contains(row) else {
                    return nil
                }
                cells = rows[row].cells
        }
        return cells.indices.contains(position.column) ? cells[position.column].content : []
    }

    /// Stores a cell's content, first adding the cells that its row lacks. Does nothing outside the grid.
    mutating func setContent(_ content: [MarkdownInline], at position: MarkdownTableCellPosition) {
        guard self.content(at: position) != nil else {
            return
        }
        pad(toColumnCount: columnCount)
        switch position.section {
            case .header: header.cells[position.column].content = content
            case let .body(row): rows[row].cells[position.column].content = content
        }
    }

    /// Adds empty cells and alignment markers until every row has `count` columns.
    mutating func pad(toColumnCount count: Int) {
        func missingCells(_ row: MarkdownTableRow) -> [MarkdownTableCell] {
            Array(repeating: MarkdownTableCell(content: []), count: max(0, count - row.cells.count))
        }
        header.cells += missingCells(header)
        for index in rows.indices where rows[index].cells.count < count {
            rows[index].cells += missingCells(rows[index])
        }
        alignments += Array(repeating: .none, count: max(0, count - alignments.count))
    }
}
