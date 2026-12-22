import SwiftUI

@available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, *) struct ImageFlow: View {
    private enum Item {
        case image(RawImageData)
        case lineBreak
    }

    private let items: [Item]

    var body: some View {
        TextStyleAttributesReader { attributes in
            let spacing = RelativeSize.rem(0.25).points(relativeTo: attributes.fontProperties)

            FlowLayout(horizontalSpacing: spacing, verticalSpacing: spacing) {
                ForEach(self.items.indices, id: \.self) { index in
                    switch self.items[index] {
                        case let .image(data):
                            ImageView(data: data)
                        case .lineBreak:
                            Spacer()
                    }
                }
            }
        }
    }
}

@available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, *) extension ImageFlow {
    init?(_ inlines: [InlineNode]) {
        var items: [Item] = []

        for inline in inlines {
            switch inline {
                case let .text(text) where text.isEmpty:
                    continue
                case .softBreak:
                    continue
                case .lineBreak:
                    items.append(.lineBreak)
                default:
                    guard let data = inline.imageData else {
                        return nil
                    }
                    items.append(.image(data))
            }
        }

        self.items = items
    }
}
