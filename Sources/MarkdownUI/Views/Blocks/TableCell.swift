import SwiftUI

@available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, *) struct TableCell: View {
    @Environment(\.theme.tableCell) private var tableCell

    private let row: Int
    private let column: Int
    private let cell: RawTableCell
    private let width: CGFloat?
    private let alignment: RawTableColumnAlignment
    private let boundsRow: Int

    init(
        row: Int, column: Int, cell: RawTableCell,
        width: CGFloat? = nil, alignment: RawTableColumnAlignment, boundsRow: Int? = nil
    ) {
        self.row = row
        self.column = column
        self.cell = cell
        self.width = width
        self.alignment = alignment
        self.boundsRow = boundsRow ?? row
    }

    var body: some View {
        if self.row == 0, !self.cell.content.isEmpty {
            self.styledCell
                .accessibilityAddTraits(self.representsLinks ? [] : .isHeader)
        } else {
            self.styledCell
        }
    }

    private var styledCell: some View {
        self.alignedCell
            .frame(width: self.width, alignment: Alignment(horizontal: .init(self.alignment), vertical: .center))
            .tableCellBounds(forRow: self.boundsRow, column: self.column)
    }

    @ViewBuilder private var alignedCell: some View {
        let cell = self.tableCell.makeBody(
            configuration: .init(
                row: self.row,
                column: self.column,
                label: .init(self.label),
                content: .init(configurationBlock: .paragraph(content: self.cell.content))
            )
        )
        if let textAlignment = TextAlignment(self.alignment) {
            cell.multilineTextAlignment(textAlignment)
        } else {
            cell
        }
    }

    @ViewBuilder private var label: some View {
        #if os(macOS)
            if self.representsLinks {
                self.text.accessibilityRepresentation {
                    LinkedTableHeaderElements(content: self.cell.content)
                }
            } else {
                self.text
            }
        #else
            self.text
        #endif
    }

    @ViewBuilder private var text: some View {
        if let imageFlow = ImageFlow(self.cell.content) {
            imageFlow
        } else {
            InlineText(self.cell.content)
        }
    }

    /// Whether the cell is a header that needs its own elements for its links.
    private var representsLinks: Bool {
        #if os(macOS)
            self.row == 0 && !self.cell.content.linkElements.isEmpty
        #else
            false
        #endif
    }
}

#if os(macOS)
    /// The accessibility elements of a header cell with links: its text as a header, then each link.
    ///
    /// On macOS, the links in text with the header trait have no label.
    private struct LinkedTableHeaderElements: View {
        @Environment(\.baseURL) private var baseURL

        let content: [InlineNode]

        var body: some View {
            Text(verbatim: self.content.renderPlainText())
                .accessibilityAddTraits(.isHeader)
                // Elements are read from the leading edge. Each link starts a point after the previous element,
                // so it is read after that and before the next cell.
                .overlay {
                    let links = self.content.linkElements
                    ForEach(links.indices, id: \.self) { index in
                        if let url = URL(string: links[index].destination, relativeTo: self.baseURL) {
                            Link(destination: url) {
                                Color.clear
                            }
                            .accessibilityLabel(Text(verbatim: links[index].label))
                            .padding(.leading, CGFloat(index + 1))
                        }
                    }
                }
        }
    }

    private struct LinkElement {
        let destination: String
        let label: String
    }

    private extension [InlineNode] {
        var linkElements: [LinkElement] {
            self.collect { inline in
                if case let .link(destination, _, children) = inline {
                    [LinkElement(destination: destination, label: children.renderPlainText())]
                } else {
                    []
                }
            }
        }
    }
#endif
