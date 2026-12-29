import SwiftUI

struct CodeBlockView: View {
    @Environment(\.theme.codeBlock) private var codeBlock
    @Environment(\.codeSyntaxHighlighter) private var codeSyntaxHighlighter

    // Byte-exact, so that SwiftUI updates the view for canonically equivalent code.
    private let fenceInfo: ByteExactString?
    private let content: ByteExactString

    init(fenceInfo: String?, content: String) {
        self.fenceInfo = fenceInfo.map(ByteExactString.init)
        // A CR LF pair is a single character, which `hasSuffix("\n")` doesn't match.
        let endsWithNewline = content.last == "\n" || content.last == "\r\n" || content.last == "\r"
        self.content = ByteExactString(endsWithNewline ? String(content.dropLast()) : content)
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
            text.styled(with: attributes)
                .font(attributes.fontProperties.map(Font.withProperties))
                .background(attributes.backgroundColor ?? .clear, ignoresSafeAreaEdges: [])
        }
        // Indentation is part of the code, so it never mirrors.
        .environment(\.layoutDirection, .leftToRight)
    }
}
