import SwiftUI

struct TableBounds: Sendable {
    var rowCount: Int {
        self.rows.count
    }

    var columnCount: Int {
        self.columns.count
    }

    let bounds: CGRect

    /// The vertical extent of each row, or `nil` for a row without cells.
    private let rows: [Extent?]
    /// The horizontal extent of each column, or `nil` for a column without cells.
    private let columns: [Extent?]
    private let rowsExtent: Extent?
    private let columnsExtent: Extent?

    fileprivate init(
        rowCount: Int,
        columnCount: Int,
        anchors: [TableCellIndex: Anchor<CGRect>],
        proxy: GeometryProxy
    ) {
        self.init(rowCount: rowCount, columnCount: columnCount, bounds: proxy.frame(in: .local)) { row, column in
            anchors[TableCellIndex(row: row, column: column)].map { proxy[$0] }
        }
    }

    init(
        rowCount: Int,
        columnCount: Int,
        bounds: CGRect,
        cellBounds: (_ row: Int, _ column: Int) -> CGRect?
    ) {
        var rows = [Extent?](repeating: nil, count: rowCount)
        var columns = [Extent?](repeating: nil, count: columnCount)

        for row in 0 ..< rowCount {
            for column in 0 ..< columnCount {
                guard let bounds = cellBounds(row, column) else {
                    continue
                }

                let vertical = Extent(min: bounds.minY, length: bounds.height)
                rows[row] = rows[row]?.fitting(vertical) ?? vertical

                let horizontal = Extent(min: bounds.minX, length: bounds.width)
                columns[column] = columns[column]?.fitting(horizontal) ?? horizontal
            }
        }

        self.bounds = bounds
        self.rows = rows
        self.columns = columns
        self.rowsExtent = Extent(containing: rows.compactMap(\.self))
        self.columnsExtent = Extent(containing: columns.compactMap(\.self))
    }

    /// The bounds of a cell, or `CGRect.null` if its row or column has no cells.
    func bounds(forRow row: Int, column: Int) -> CGRect {
        CGRect(horizontal: self.columns[column], vertical: self.rows[row])
    }

    /// The bounds of a row, or `CGRect.null` if it has no cells.
    func bounds(forRow row: Int) -> CGRect {
        CGRect(horizontal: self.columnsExtent, vertical: self.rows[row])
    }

    /// The bounds of a column, or `CGRect.null` if it has no cells.
    func bounds(forColumn column: Int) -> CGRect {
        CGRect(horizontal: self.columns[column], vertical: self.rowsExtent)
    }
}

/// The range that a row or column covers along one axis.
private struct Extent {
    var min: CGFloat
    var length: CGFloat

    /// The extent of a row or column that also has a cell with another extent.
    func fitting(_ other: Extent) -> Extent {
        Extent(min: Swift.min(self.min, other.min), length: Swift.max(self.length, other.length))
    }
}

private extension Extent {
    init?(containing extents: [Extent]) {
        guard let min = extents.map(\.min).min(), let max = extents.map({ $0.min + $0.length }).max() else {
            return nil
        }
        self.init(min: min, length: max - min)
    }
}

private extension CGRect {
    init(horizontal: Extent?, vertical: Extent?) {
        if let horizontal, let vertical {
            self.init(x: horizontal.min, y: vertical.min, width: horizontal.length, height: vertical.length)
        } else {
            self = .null
        }
    }
}

extension View {
    func tableCellBounds(forRow row: Int, column: Int) -> some View {
        self.anchorPreference(key: TableCellBoundsPreference.self, value: .bounds) { anchor in
            [TableCellIndex(row: row, column: column): anchor]
        }
    }

    func tableDecoration(
        rowCount: Int,
        columnCount: Int,
        background: @escaping (TableBounds) -> some View,
        overlay: @escaping (TableBounds) -> some View
    ) -> some View {
        self
            .backgroundPreferenceValue(TableCellBoundsPreference.self) { anchors in
                GeometryReader { proxy in
                    let bounds = TableBounds(
                        rowCount: rowCount,
                        columnCount: columnCount,
                        anchors: anchors,
                        proxy: proxy
                    )
                    background(bounds)
                        .preference(key: ResolvedTableBoundsPreference.self, value: bounds)
                }
            }
            .overlayPreferenceValue(ResolvedTableBoundsPreference.self) { bounds in
                if let bounds {
                    GeometryReader { _ in
                        overlay(bounds)
                    }
                }
            }
            // Resolved coordinates belong to this table, not an enclosing decoration.
            .transformPreference(ResolvedTableBoundsPreference.self) { $0 = nil }
    }

    /// Fills the table so that offsets place views at resolved bounds.
    ///
    /// Resolved bounds are measured from the left edge in every layout direction.
    func tableDecorationFrame() -> some View {
        self
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .environment(\.layoutDirection, .leftToRight)
    }
}

private struct TableCellIndex: Hashable {
    var row: Int
    var column: Int
}

private struct ResolvedTableBoundsPreference: PreferenceKey {
    static let defaultValue: TableBounds? = nil

    static func reduce(value: inout TableBounds?, nextValue: () -> TableBounds?) {
        if let next = nextValue() {
            value = next
        }
    }
}

private struct TableCellBoundsPreference: PreferenceKey {
    static let defaultValue: [TableCellIndex: Anchor<CGRect>] = [:]

    static func reduce(
        value: inout [TableCellIndex: Anchor<CGRect>],
        nextValue: () -> [TableCellIndex: Anchor<CGRect>]
    ) {
        value.merge(nextValue()) { $1 }
    }
}
