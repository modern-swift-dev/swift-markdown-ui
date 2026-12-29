import SwiftUI

struct BlockSequence<Data: Sequence, Content: View>: View {
    @Environment(\.multilineTextAlignment) private var textAlignment
    @Environment(\.tightSpacingEnabled) private var tightSpacingEnabled

    @State private var blockMargins: [Int: BlockMargin] = [:]

    private let data: [Data.Element]
    private let renderingMode: MarkdownBlockRenderingMode
    private let scrollTarget: (Int, Data.Element) -> BlockScrollTarget?
    private let losesBottomMargin: (Data.Element) -> Bool
    private let content: (Int, Data.Element) -> Content

    /// Creates a sequence of blocks or list items.
    ///
    /// Pass `losesBottomMarginInTightLists` to choose the elements that a tight list moves next to their successor.
    ///
    /// - Parameter scrollTarget: What a scroll view can find a row by before a lazy stack creates it.
    init(
        _ data: Data,
        renderingMode: MarkdownBlockRenderingMode = .eager,
        scrollTarget: @escaping (_ index: Int, _ element: Data.Element) -> BlockScrollTarget? = { _, _ in nil },
        losesBottomMarginInTightLists losesBottomMargin: @escaping (Data.Element) -> Bool = { _ in true },
        @ViewBuilder content: @escaping (_ index: Int, _ element: Data.Element) -> Content
    ) {
        self.data = Array(data)
        self.renderingMode = renderingMode
        self.scrollTarget = scrollTarget
        self.losesBottomMargin = losesBottomMargin
        self.content = content
    }

    var body: some View {
        Group {
            switch self.renderingMode {
                case .eager:
                    VStack(alignment: self.textAlignment.alignment.horizontal, spacing: 0) {
                        ForEach(self.data.indices, id: \.self) { index in
                            self.row(at: index)
                        }
                    }
                case .lazy,
                     .lazyContainers:
                    LazyVStack(alignment: self.textAlignment.alignment.horizontal, spacing: 0) {
                        ForEach(self.data.indices, id: \.self) { index in
                            self.scrollTargetView(at: index)
                            self.row(at: index)
                        }
                    }
                    .modifier(HeadingAnchorsModifier(source: .lazyStack(self.headingIdentifiers)))
            }
        }
        .onChange(of: self.data.count) { _, count in
            self.blockMargins = self.blockMargins.filter { $0.key < count }
        }
    }

    private var headingIdentifiers: [String] {
        self.data.indices.compactMap { index in
            guard case let .heading(identifier) = self.scrollTarget(index, self.data[index]) else {
                return nil
            }
            return identifier
        }
    }

    /// A row of its own, so that a changed identifier doesn't discard the state of the block.
    @ViewBuilder private func scrollTargetView(at index: Int) -> some View {
        // A lazy stack doesn't scroll all the way to a row without a height.
        let target = Color.clear.frame(width: 0, height: 0.001)
        switch self.scrollTarget(index, self.data[index]) {
            case let .heading(identifier):
                target.id(identifier)
            case let .container(row):
                target.id(row)
            case nil:
                EmptyView()
        }
    }

    private func row(at index: Int) -> some View {
        self.content(index, self.data[index])
            .onPreferenceChange(BlockMarginsPreference.self) { value in
                if self.blockMargins[index] != value {
                    self.blockMargins[index] = value
                }
            }
            .padding(.top, self.topPaddingLength(at: index))
    }

    private func topPaddingLength(at index: Int) -> CGFloat? {
        guard index > 0 else {
            return 0
        }

        let topSpacing = self.blockMargins[index]?.top
        let predecessorBottomSpacing = self.tightSpacingEnabled && self.losesBottomMargin(self.data[index - 1])
            ? 0 : self.blockMargins[index - 1]?.bottom

        return BlockMargin.maximum(topSpacing, predecessorBottomSpacing)
    }
}

/// What a scroll view can find a row of a lazy block sequence by.
enum BlockScrollTarget {
    case heading(identifier: String)
    case container(ContainerRowID)
}

extension BlockSequence where Data == [BlockNode], Content == BlockNode {
    /// - Parameter document: The document whose top-level blocks these are, if links need to find its quotes and lists.
    init(_ blocks: [BlockNode], renderingMode: MarkdownBlockRenderingMode = .eager, document: HeadingAnchors? = nil) {
        self.init(blocks, renderingMode: renderingMode) { index, block in
            switch block {
                case let .heading(_, _, identifier):
                    identifier.map { .heading(identifier: $0) }
                case .blockquote,
                     .bulletedList,
                     .numberedList,
                     .taskList:
                    document.map { .container(ContainerRowID(document: $0, index: index)) }
                case .codeBlock,
                     .htmlBlock,
                     .paragraph,
                     .table,
                     .thematicBreak:
                    nil
            }
        } losesBottomMarginInTightLists: {
            $0.isParagraphOrList
        } content: { $1 }
    }
}

private extension BlockNode {
    /// Tight lists only remove the spacing of paragraphs, and of the lists nested between them.
    var isParagraphOrList: Bool {
        switch self {
            case .paragraph,
                 .htmlBlock,
                 .bulletedList,
                 .numberedList,
                 .taskList:
                true
            case .blockquote,
                 .codeBlock,
                 .heading,
                 .table,
                 .thematicBreak:
                false
        }
    }
}

private extension TextAlignment {
    var alignment: Alignment {
        switch self {
            case .leading:
                .leading
            case .center:
                .center
            case .trailing:
                .trailing
        }
    }
}
