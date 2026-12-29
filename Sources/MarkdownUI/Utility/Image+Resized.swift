import SwiftUI

extension Image {
    /// The size of the image where nothing scales it.
    @MainActor var naturalSize: CGSize {
        var size = CGSize.zero
        ImageRenderer(content: self).render { rendered, _ in size = rendered }
        return size
    }

    /// An image that draws this one at another size, also inside `Text`, where `resizable()` has no effect.
    func resized(to size: CGSize, label: String) -> Image {
        Image(size: size, label: Text(label)) { context in
            context.draw(self, in: CGRect(origin: .zero, size: size))
        }
    }
}
