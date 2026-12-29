import SwiftUI

extension View {
    /// Sets the default text style for the Markdown inlines in a view hierarchy.
    ///
    /// Use this modifier inside a ``BlockStyle`` `body` block to customize
    /// the default text style for the block's Markdown inlines.
    ///
    /// - Parameter textStyle: A text style builder that returns the text style to use.
    public func markdownTextStyle(
        @TextStyleBuilder textStyle: @escaping () -> some TextStyle
    ) -> some View {
        self.transformEnvironment(\.textStyle) {
            $0 = $0.appending(textStyle())
        }
    }

    func textStyleFont() -> some View {
        TextStyleAttributesReader { attributes in
            self.font(attributes.fontProperties.map(Font.withProperties))
        }
    }

    func textStyleForegroundColor() -> some View {
        TextStyleAttributesReader { attributes in
            self.textStyleForegroundColor(attributes.foregroundColor)
        }
    }

    /// Gives a list marker the font and the color of the text around it.
    func markerTextStyle() -> some View {
        TextStyleAttributesReader { attributes in
            // Without a theme color the marker keeps any inherited style, including a level such as `.secondary`.
            if let color = attributes.foregroundColor {
                self.foregroundStyle(color)
            } else {
                self
            }
        }
        .textStyleFont()
    }

    /// Applies the color of a text style. Without one, `.primary` keeps the inherited color or
    /// gradient, though not an inherited level such as `.secondary`: `foregroundColor(nil)` would
    /// reset the style. The modifier is applied either way, because adding or removing it would
    /// reset the state of every view below.
    func textStyleForegroundColor(_ color: Color?) -> some View {
        self.foregroundStyle(color.map(AnyShapeStyle.init) ?? AnyShapeStyle(.primary))
    }

    func textStyle(_ textStyle: TextStyle) -> some View {
        self.transformEnvironment(\.textStyle) {
            $0 = $0.appending(textStyle)
        }
    }
}

private extension TextStyle {
    @TextStyleBuilder func appending(
        _ textStyle: some TextStyle
    ) -> some TextStyle {
        self
        textStyle
    }
}

extension EnvironmentValues {
    @Entry fileprivate(set) var textStyle: TextStyle = FontProperties()
}
