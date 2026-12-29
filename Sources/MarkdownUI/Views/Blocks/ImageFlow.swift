import SwiftUI

@available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, *) struct ImageFlow: View {
    private struct Item {
        let image: RawImageData
        let followsLineBreak: Bool
    }

    private let items: [Item]

    var body: some View {
        TextStyleAttributesReader { attributes in
            let spacing = RelativeSize.rem(0.25).points(relativeTo: attributes.fontProperties)

            FlowLayout(horizontalSpacing: spacing, verticalSpacing: spacing) {
                ForEach(self.items.indices, id: \.self) { index in
                    ImageView(data: self.items[index].image)
                        .layoutValue(key: FlowLayout.StartsRow.self, value: self.items[index].followsLineBreak)
                }
            }
        }
    }
}

@available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, *) extension ImageFlow {
    init?(_ inlines: [InlineNode]) {
        var items: [Item] = []
        var followsLineBreak = false

        for inline in inlines {
            switch inline {
                case let .text(text) where text.isEmpty:
                    continue
                case .softBreak:
                    continue
                case .lineBreak:
                    followsLineBreak = true
                default:
                    guard let data = inline.imageData else {
                        return nil
                    }
                    items.append(Item(image: data, followsLineBreak: followsLineBreak))
                    followsLineBreak = false
            }
        }

        self.items = items
    }
}
