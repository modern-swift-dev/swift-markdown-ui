internal import MarkdownUICore
import SwiftUI

struct ListItemSequence: View {
    @Environment(\.markdownBlockRenderingMode) private var blockRenderingMode

    private let items: [RawListItem]
    private let start: Int
    private let markerStyle: BlockStyle<ListMarkerConfiguration>
    private let markerWidth: CGFloat?
    private let markerKind: ListMarkerKind

    /// Creates a list item sequence.
    ///
    /// Numbers are aligned to `markerWidth`.
    init(
        items: [RawListItem],
        start: Int = 1,
        markerStyle: BlockStyle<ListMarkerConfiguration>,
        markerWidth: CGFloat? = nil,
        markerKind: ListMarkerKind = .bullet
    ) {
        self.items = items
        self.start = start
        self.markerStyle = markerStyle
        self.markerWidth = markerWidth
        self.markerKind = markerKind
    }

    var body: some View {
        BlockSequence(self.items, renderingMode: self.blockRenderingMode.nestedRenderingMode) { index, item in
            ListItemView(
                item: item,
                number: MarkdownWriter.listNumber(start: self.start, index: index),
                markerStyle: self.markerStyle,
                markerWidth: self.markerWidth,
                markerKind: self.markerKind
            )
        }
        .labelStyle(.titleAndIcon)
    }
}
