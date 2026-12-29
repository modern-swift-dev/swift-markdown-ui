internal import MarkdownUICore
import SwiftUI

struct ImageView: View {
    @Environment(\.theme.image) private var image
    @Environment(\.imageProvider) private var imageProvider
    @Environment(\.imageLoadingPolicy) private var imageLoadingPolicy
    @Environment(\.imageBaseURL) private var baseURL

    private let data: RawImageData

    init(data: RawImageData) {
        self.data = data
    }

    var body: some View {
        self.image.makeBody(
            configuration: .init(
                label: .init(self.label),
                content: .init(configurationBlock: self.content)
            )
        )
    }

    private var label: some View {
        self.loadableImage
            .link(destination: self.data.destination)
            .accessibilityLabel(self.data.alt)
    }

    /// Checks the policy before the provider sees the URL, so custom providers never request blocked images.
    @ViewBuilder private var loadableImage: some View {
        if let url = self.url, !self.imageLoadingPolicy.allows(url) {
            Text(self.data.alt)
        } else {
            self.imageProvider.makeImage(url: self.url)
        }
    }

    private var content: BlockNode {
        let image = InlineNode.image(source: self.data.source, title: self.data.title, children: [.text(self.data.alt)])
        if let destination = self.data.destination {
            return .paragraph(content: [.link(destination: destination, title: self.data.destinationTitle, children: [image])])
        } else {
            return .paragraph(content: [image])
        }
    }

    private var url: URL? {
        URL(markdownDestination: self.data.source, relativeTo: self.baseURL)
    }
}

extension ImageView {
    init?(_ inlines: [InlineNode]) {
        guard inlines.count == 1, let data = inlines.first?.imageData else {
            return nil
        }
        self.init(data: data)
    }
}

private extension View {
    func link(destination: String?) -> some View {
        self.modifier(LinkModifier(destination: destination))
    }
}

private struct LinkModifier: ViewModifier {
    @Environment(\.baseURL) private var baseURL
    @Environment(\.openURL) private var openURL

    let destination: String?

    var url: URL? {
        self.destination.flatMap {
            URL(markdownDestination: $0, relativeTo: self.baseURL)
        }
    }

    func body(content: Content) -> some View {
        if let url {
            Button {
                self.openURL(url)
            } label: {
                content
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isLink)
            .accessibilityRemoveTraits(.isButton)
        } else {
            content
        }
    }
}
