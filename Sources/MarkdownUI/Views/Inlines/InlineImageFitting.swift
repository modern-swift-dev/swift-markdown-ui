import SwiftUI

/// Scales down the images of a text that are wider than the space for its lines, which `Text` would crop.
struct InlineImageFitting: View {
    let images: [RawImageData: LoadedInlineImage]
    @ViewBuilder let text: ([RawImageData: Image]) -> Text

    /// The space for a line, or the width of the widest image if that is smaller.
    @State private var lineWidth: CGFloat = 0

    var body: some View {
        let widestImage = self.images.values.map(\.size.width).max() ?? 0
        let isFitted = self.lineWidth > 0 && self.lineWidth < widestImage
        InlineImageFittingLayout(widestImage: widestImage) {
            Color.clear
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { self.lineWidth = $0 }
            // Also measures the text for proposals that all images fit in, so its ideal size doesn't
            // depend on its current one.
            self.text(self.images.mapValues(\.image))
                .opacity(isFitted ? 0 : 1)
                .accessibilityHidden(isFitted)
                .allowsHitTesting(!isFitted)
                .transformPreference(Text.LayoutKey.self) { layouts in
                    if isFitted {
                        layouts = []
                    }
                }
            if isFitted {
                self.text(self.images.reduce(into: [:]) { images, image in
                    images[image.key] = image.value.fitting(self.lineWidth, label: image.key.alt)
                })
            }
        }
    }
}

/// Lays out a probe for the line width, a text with images at their natural size and, if some don't fit,
/// the same text with fitted images.
private struct InlineImageFittingLayout: Layout {
    let widestImage: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        self.text(for: proposal, in: subviews).sizeThatFits(proposal)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let lineWidth = min(proposal.width ?? self.widestImage, self.widestImage)
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: lineWidth, height: 0))
        for text in subviews.dropFirst() {
            text.place(at: bounds.origin, proposal: proposal)
        }
    }

    func explicitAlignment(
        of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGFloat? {
        self.text(for: proposal, in: subviews).dimensions(in: proposal)[explicit: guide]
    }

    func explicitAlignment(
        of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGFloat? {
        self.text(for: proposal, in: subviews).dimensions(in: proposal)[explicit: guide]
    }

    private func text(for proposal: ProposedViewSize, in subviews: Subviews) -> LayoutSubview {
        (proposal.width ?? .infinity) < self.widestImage ? subviews[subviews.count - 1] : subviews[1]
    }
}
