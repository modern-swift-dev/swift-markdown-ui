import Foundation

struct RawImageData: Hashable {
    var source: String
    var alt: String
    var title = ""
    var destination: String?
    var destinationTitle = ""
}

extension InlineNode {
    var imageData: RawImageData? {
        switch self {
            case let .image(source, title, children):
                return .init(source: source, alt: children.renderPlainText(), title: title)
            case let .link(destination, title, children) where children.count == 1:
                guard var imageData = children.first?.imageData else {
                    return nil
                }
                imageData.destination = destination
                imageData.destinationTitle = title
                return imageData
            default:
                return nil
        }
    }
}

extension Sequence<InlineNode> {
    func inlineImageData() -> [RawImageData] {
        var images: [RawImageData] = []
        self.forEachInlineImage { images.append($0) }
        return images
    }

    /// The images that a text with these inlines shows once they are loaded.
    func inlineImageDataSet() -> Set<RawImageData> {
        var images: Set<RawImageData> = []
        var count = 0
        self.forEachInlineImage { image in
            count += 1
            if count <= TextInlineRenderer.maximumImageCount {
                images.insert(image)
            }
        }
        return images
    }

    private func forEachInlineImage(_ visit: (RawImageData) -> Void) {
        for inline in self {
            switch inline {
                case let .image(source, title, children):
                    visit(.init(source: source, alt: children.renderPlainText(), title: title))
                default:
                    inline.children.forEachInlineImage(visit)
            }
        }
    }
}
