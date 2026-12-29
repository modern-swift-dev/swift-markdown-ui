import SwiftUI

struct BlockquoteView: View {
    @Environment(\.theme.blockquote) private var blockquote
    @Environment(\.markdownBlockRenderingMode) private var blockRenderingMode

    private let children: [BlockNode]

    init(children: [BlockNode]) {
        self.children = children
    }

    var body: some View {
        self.blockquote.makeBody(
            configuration: .init(
                label: .init(self.label),
                content: .init(configurationBlock: .blockquote(children: self.children))
            )
        )
    }

    private var label: some View {
        BlockSequence(self.children, renderingMode: self.blockRenderingMode.nestedRenderingMode)
            // An enclosing tight list doesn't affect the paragraphs of a quote.
            .environment(\.tightSpacingEnabled, false)
    }
}
