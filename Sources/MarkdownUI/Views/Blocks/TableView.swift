import SwiftUI

@available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, *) struct TableView: View {
    @Environment(\.theme.table) private var table

    private let columnAlignments: [RawTableColumnAlignment]
    private let rows: [RawTableRow]

    init(columnAlignments: [RawTableColumnAlignment], rows: [RawTableRow]) {
        self.columnAlignments = columnAlignments
        self.rows = rows
    }

    var body: some View {
        self.table.makeBody(
            configuration: .init(
                label: .init(TableLayout(columnAlignments: self.columnAlignments, rows: self.rows)),
                content: .init(configurationBlock: .table(columnAlignments: self.columnAlignments, rows: self.rows))
            )
        )
    }

}

private struct TableLayout: View {
    @Environment(\.tableBorderStyle) private var borderStyle
    @Environment(\.markdownBlockRenderingMode) private var renderingMode
    @Environment(\.tableColumnWidths) private var tableColumnWidths

    let columnAlignments: [RawTableColumnAlignment]
    let rows: [RawTableRow]

    var body: some View {
        if case .lazyContainers = self.renderingMode,
           let widths = self.columnWidths,
           self.supportsLazyRows {
            LazyTableView(columnAlignments: self.columnAlignments, rows: self.rows, columnWidths: widths)
        } else if self.columnWidths != nil {
            self.eagerLabel
        } else {
            TextStyleAttributesReader { attributes in
                ReadableTableWidth(
                    fontSize: RelativeSize.em(1).points(relativeTo: attributes.fontProperties),
                    columnCount: self.columnCount,
                    filledColumnCount: self.filledColumnCount
                ) {
                    self.eagerLabel
                }
            }
        }
    }

    private var eagerLabel: some View {
        Grid(horizontalSpacing: self.borderWidth, verticalSpacing: self.borderWidth) {
            ForEach(0 ..< self.rowCount, id: \.self) { row in
                GridRow {
                    ForEach(0 ..< self.columnCount, id: \.self) { column in
                        TableCell(
                            row: row, column: column, cell: self.rows[row].cells[column],
                            width: self.columnWidths?[column], alignment: self.columnAlignments[column]
                        )
                        .gridColumnAlignment(.init(self.columnAlignments[column]))
                    }
                }
            }
        }
        .padding(self.borderWidth)
        .tableDecoration(
            rowCount: self.rowCount,
            columnCount: self.columnCount,
            background: TableBackgroundView.init,
            overlay: TableBorderView.init
        )
    }

    private var borderWidth: CGFloat {
        self.borderStyle.strokeStyle.lineWidth
    }

    private var supportsLazyRows: Bool {
        self.borderStyle.visibleBorders.components != nil
            && self.borderWidth.isFinite && self.borderWidth > 0
            && self.borderWidth.rounded() == self.borderWidth
            && self.borderStyle.strokeStyle == StrokeStyle(lineWidth: self.borderWidth)
    }

    private var columnWidths: [CGFloat]? {
        guard let widths = self.tableColumnWidths, widths.count == self.columnCount else {
            return nil
        }
        return widths
    }

    private var rowCount: Int {
        self.rows.count
    }

    private var columnCount: Int {
        self.columnAlignments.count
    }

    private var filledColumnCount: Int {
        (0 ..< self.columnCount).count { column in
            self.rows.contains { !$0.cells[column].content.isEmpty }
        }
    }
}

/// Lets a table outgrow a narrow container where the text of its columns would disappear.
///
/// Text accepts any width and draws nothing when it is too narrow. Such a table still reports the proposed
/// width and continues past the trailing edge, so it doesn't widen or move the blocks around it. All other
/// tables keep their layout and report their own size.
private struct ReadableTableWidth: Layout {
    struct Cache {
        /// The width of the borders and the padding of the cells.
        var emptyWidth: CGFloat?
        /// The width of the table without wrapped text.
        var idealWidth: CGFloat?
    }

    /// The font size of the text in the table.
    let fontSize: CGFloat
    let columnCount: Int
    /// The number of columns that have a cell with content.
    let filledColumnCount: Int

    func makeCache(subviews _: Subviews) -> Cache {
        Cache()
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        guard let table = subviews.first else {
            return .zero
        }
        guard let width = proposal.width,
              let readableWidth = self.readableWidth(for: proposal, table: table, cache: &cache) else {
            return table.sizeThatFits(proposal)
        }
        return CGSize(
            width: width, height: table.sizeThatFits(.init(width: readableWidth, height: proposal.height)).height
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        guard let table = subviews.first else {
            return
        }
        let readableWidth = self.readableWidth(for: proposal, table: table, cache: &cache)
        table.place(at: bounds.origin, proposal: .init(width: readableWidth ?? proposal.width, height: proposal.height))
    }

    /// The width that a table needs to show its text, or `nil` if it shows its text at the proposed width.
    private func readableWidth(for proposal: ProposedViewSize, table: LayoutSubview, cache: inout Cache) -> CGFloat? {
        // Containers also propose no width at all, to learn how narrow the table can become.
        guard let width = proposal.width, width.isFinite, width > 0 else {
            return nil
        }
        // Wide columns have room for text unless their padding alone overflows. Knowing that saves
        // measuring every cell again.
        if width >= self.fontSize * 4 * CGFloat(self.columnCount), table.sizeThatFits(proposal).width <= width {
            return nil
        }
        let emptyWidth = cache.emptyWidth ?? table.sizeThatFits(.init(width: 0, height: nil)).width
        cache.emptyWidth = emptyWidth
        // A glyph is mostly visible down to this width.
        let leastTextWidth = self.fontSize * 0.4 * CGFloat(self.filledColumnCount)
        guard width - emptyWidth < leastTextWidth else {
            return nil
        }
        let idealWidth = cache.idealWidth ?? table.sizeThatFits(.unspecified).width
        cache.idealWidth = idealWidth
        let readableWidth = min(emptyWidth + self.fontSize * 1.5 * CGFloat(self.filledColumnCount), idealWidth)
        // Cells with a fixed size are as wide without a proposed width, so they have no text to make room for.
        return readableWidth > max(width, emptyWidth) ? readableWidth : nil
    }
}

extension HorizontalAlignment {
    init(_ rawTableColumnAlignment: RawTableColumnAlignment) {
        switch rawTableColumnAlignment {
            case .none,
                 .left:
                self = .leading
            case .center:
                self = .center
            case .right:
                self = .trailing
        }
    }
}

extension TextAlignment {
    /// The alignment that a column specifies, or `nil` if its text keeps the inherited alignment.
    init?(_ rawTableColumnAlignment: RawTableColumnAlignment) {
        switch rawTableColumnAlignment {
            case .none:
                return nil
            case .left:
                self = .leading
            case .center:
                self = .center
            case .right:
                self = .trailing
        }
    }
}
