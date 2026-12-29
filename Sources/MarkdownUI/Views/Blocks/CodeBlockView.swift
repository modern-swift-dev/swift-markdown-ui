import SwiftUI

struct CodeBlockView: View {
    @Environment(\.theme.codeBlock) private var codeBlock
    @Environment(\.codeSyntaxHighlighter) private var codeSyntaxHighlighter

    // Byte-exact, so that SwiftUI updates the view for canonically equivalent code.
    private let fenceInfo: ByteExactString?
    private let content: ByteExactString

    init(fenceInfo: String?, content: String) {
        self.fenceInfo = fenceInfo.map(ByteExactString.init)
        self.content = ByteExactString(content.hasSuffix("\n") ? String(content.dropLast()) : content)
    }

    var body: some View {
        self.codeBlock.makeBody(
            configuration: .init(
                language: self.fenceInfo?.string,
                content: self.content.string,
                label: .init(self.label)
            )
        )
    }

    private var label: some View {
        let text = self.codeSyntaxHighlighter.highlightCode(self.content.string, language: self.fenceInfo?.string)
        return TextStyleAttributesReader { attributes in
            Group { text }
                .font(attributes.fontProperties.map(Font.withProperties))
                .foregroundColor(attributes.foregroundColor)
        }
    }
}
