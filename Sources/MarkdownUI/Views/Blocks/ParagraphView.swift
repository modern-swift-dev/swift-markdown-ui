import SwiftUI

struct ParagraphView: View {
    @Environment(\.theme.paragraph) private var paragraph

    private let content: [InlineNode]

    /// Shows an HTML block verbatim, except that a line of only `<br>` tags is that many line breaks.
    init(content: String) {
        let lines = (content.hasSuffix("\n") ? content.dropLast() : content[...])
            .split(separator: "\n", omittingEmptySubsequences: false)
        var text = lines
            .map { line in
                HTMLTag.lineBreakCount(ofLine: line).map { String(repeating: "\n", count: $0 - 1) } ?? String(line)
            }
            .joined(separator: "\n")
        // The no-break space gives a last blank line its height.
        if let last = lines.last, HTMLTag.lineBreakCount(ofLine: last) != nil {
            text += "\u{A0}"
        }
        self.init(content: [.text(text)])
    }

    init(content: [InlineNode]) {
        self.content = content
    }

    var body: some View {
        self.paragraph.makeBody(
            configuration: .init(
                label: .init(self.label),
                content: .init(configurationBlock: .paragraph(content: self.content))
            )
        )
    }

    @ViewBuilder private var label: some View {
        if let imageView = ImageView(content) {
            imageView
        } else if let imageFlow = ImageFlow(content) {
            imageFlow
        } else {
            InlineText(content)
        }
    }
}
