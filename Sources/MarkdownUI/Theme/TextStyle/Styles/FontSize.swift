import Foundation

/// A text style that sets the font size.
public struct FontSize: TextStyle {
    private enum Size: Sendable {
        case points(CGFloat)
        case relative(RelativeSize)
    }

    private let size: Size

    /// Creates a font size text style that sets the size to a relative value.
    ///
    /// An ``RelativeSize/em(_:)`` value is relative to the size set so far, and a ``RelativeSize/rem(_:)`` value
    /// to the root size: the size of the Markdown view's text, as set by the theme's text style and the styles
    /// around the view.
    /// - Parameter relativeSize: The relative size of the font.
    public init(_ relativeSize: RelativeSize) {
        self.size = .relative(relativeSize)
    }

    /// Creates a font size text style that sets the size to a given value.
    ///
    /// Inside a Markdown view, Dynamic Type scales the size, wherever the style is applied.
    /// - Parameter size: The size of the font measured in points.
    public init(_ size: CGFloat) {
        self.size = .points(size)
    }

    public func _collectAttributes(in attributes: inout AttributeContainer) {
        switch self.size {
            case let .points(value):
                attributes.fontProperties?.setPointSize(value)
            case let .relative(relativeSize):
                switch relativeSize.unit {
                    case .em:
                        attributes.fontProperties?.scale *= relativeSize.value
                    case .rem:
                        if let rootSize = attributes.fontProperties?.rootSize {
                            attributes.fontProperties?.size = rootSize
                        }
                        attributes.fontProperties?.scale = relativeSize.value
                }
        }
    }
}
