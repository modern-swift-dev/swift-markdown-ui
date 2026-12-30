internal import MarkdownUICore
import SwiftUI

struct InlineText: View {
    @Environment(\.inlineImageProvider) private var inlineImageProvider
    @Environment(\.imageLoadingPolicy) private var imageLoadingPolicy
    @Environment(\.baseURL) private var baseURL
    @Environment(\.imageBaseURL) private var imageBaseURL
    @Environment(\.softBreakMode) private var softBreakMode
    @Environment(\.theme) private var theme

    /// `nil` until the text has an image to load.
    @State private var imageLoads: InlineImageLoads?

    private let inlines: [InlineNode]
    private let imageData: Set<RawImageData>
    private let hasLinkedImages: Bool

    private struct ImageLoadID: Equatable {
        /// The images that the policy allows.
        let images: Set<RawImageData>
        let baseURL: URL?
        let providerID: InlineImageProviderContext.ID
    }

    init(_ inlines: [InlineNode]) {
        self.inlines = inlines
        self.imageData = inlines.inlineImageDataSet()
        self.hasLinkedImages = Self.containsLinkedImage(inlines)
    }

    var body: some View {
        let loadID = self.currentImageLoadID
        let images = self.imageLoads?.images ?? [:]
        // Policies can't be compared, and the task below restarts only when other images are allowed.
        self.imageLoads?.updateRedirectPolicy(self.imageLoadingPolicy)
        return TextStyleAttributesReader { attributes in
            if self.imageData.isEmpty {
                self.text(images: [:], attributes: attributes)
            } else {
                InlineImageFitting(images: images) { images in
                    self.text(images: images, attributes: attributes)
                }
            }
        }
        .modifier(InlineImageLinksOverlay(isEnabled: self.hasLinkedImages))
        .task(id: loadID) {
            guard !Task.isCancelled else {
                return
            }
            if self.imageLoads == nil, !loadID.images.isEmpty {
                self.imageLoads = InlineImageLoads()
            }
            self.imageLoads?.load(
                loadID.images,
                baseURL: self.imageBaseURL,
                provider: self.inlineImageProvider,
                policy: self.imageLoadingPolicy
            )
        }
        .onDisappear {
            self.imageLoads?.cancel()
        }
    }

    private func text(images: [RawImageData: Image], attributes: AttributeContainer) -> Text {
        self.inlines.renderText(
            baseURL: self.baseURL,
            textStyles: .init(
                code: self.theme.code,
                emphasis: self.theme.emphasis,
                strong: self.theme.strong,
                strikethrough: self.theme.strikethrough,
                link: self.theme.link
            ),
            images: images,
            softBreakMode: self.softBreakMode,
            attributes: attributes
        )
    }

    private var currentImageLoadID: ImageLoadID {
        ImageLoadID(
            images: self.imageData.filter { image in
                URL(markdownDestination: image.source, relativeTo: self.imageBaseURL).map(self.imageLoadingPolicy.allows) ?? false
            },
            baseURL: self.imageBaseURL,
            providerID: self.inlineImageProvider.id
        )
    }

    private static func containsLinkedImage(_ inlines: [InlineNode], insideLink: Bool = false) -> Bool {
        inlines.contains { inline in
            switch inline {
                case .image:
                    insideLink
                case let .link(_, _, children):
                    containsLinkedImage(children, insideLink: true)
                default:
                    containsLinkedImage(inline.children, insideLink: insideLink)
            }
        }
    }
}

/// Text drops link attributes from images, so loaded images inside links get a link button on top.
private struct InlineImageLinksOverlay: ViewModifier {
    let isEnabled: Bool

    func body(content: Content) -> some View {
        if self.isEnabled {
            content.overlayPreferenceValue(Text.LayoutKey.self) { layouts in
                InlineImageLinks(layouts: layouts)
                    // Text layouts use left-to-right coordinates in both layout directions.
                    .environment(\.layoutDirection, .leftToRight)
            }
        } else {
            content
        }
    }
}

private struct InlineImageLinks: View {
    private struct Placement {
        let link: InlineImageLink
        let frame: CGRect
    }

    @Environment(\.openURL) private var openURL

    let layouts: Text.LayoutKey.Value

    var body: some View {
        GeometryReader { proxy in
            let placements = self.placements(in: proxy)
            ForEach(placements.indices, id: \.self) { index in
                let placement = placements[index]
                Button {
                    self.openURL(placement.link.url)
                } label: {
                    Color.clear.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(placement.link.label)
                .accessibilityAddTraits(.isLink)
                .frame(width: placement.frame.width, height: placement.frame.height)
                .position(x: placement.frame.midX, y: placement.frame.midY)
            }
        }
    }

    private func placements(in proxy: GeometryProxy) -> [Placement] {
        self.layouts.flatMap { anchoredLayout in
            let origin = proxy[anchoredLayout.origin]
            return anchoredLayout.layout.flatMap { line in
                line.compactMap { run in
                    run[InlineImageLink.self].map {
                        Placement(link: $0, frame: run.typographicBounds.rect.offsetBy(dx: origin.x, dy: origin.y))
                    }
                }
            }
        }
    }
}
