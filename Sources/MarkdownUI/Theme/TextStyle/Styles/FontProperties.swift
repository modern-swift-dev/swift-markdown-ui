import SwiftUI

/// The characteristics of a font.
public struct FontProperties: Hashable, Sendable {
    /// The font family.
    public enum Family: Hashable, Sendable {
        /// The system font family.
        case system(Font.Design = .default)

        /// A custom font family with the given name.
        case custom(String)
    }

    /// The font family variant.
    public enum FamilyVariant: Hashable, Sendable {
        /// No variant. Use the current font family.
        case normal

        /// A fixed-width font from the current family, if available.
        case monospaced
    }

    /// The font caps variant.
    public enum CapsVariant: Hashable, Sendable {
        /// Don't use a font caps variant.
        case normal

        /// Enable all small capitals.
        case smallCaps

        /// Enable lowercase small capitals.
        case lowercaseSmallCaps

        /// Enable uppercase small capitals.
        case uppercaseSmallCaps
    }

    /// The font digit variant.
    public enum DigitVariant: Hashable, Sendable {
        /// Don't use a font digit variant.
        case normal

        /// Enable monospaced digits.
        case monospaced
    }

    /// The font style.
    public enum Style: Sendable {
        /// Don't use a font style.
        case normal

        /// Select an italic font.
        case italic
    }

    /// A platform-dependent default font size.
    public static var defaultSize: CGFloat {
        #if os(macOS)
            13
        #elseif os(iOS)
            17
        #elseif os(tvOS)
            29
        #elseif os(watchOS)
            16
        #elseif os(visionOS)
            17
        #else
            16
        #endif
    }

    /// A platform-dependent default font weight.
    public static var defaultWeight: Font.Weight {
        #if os(tvOS)
            .medium
        #else
            .regular
        #endif
    }

    /// The font family.
    public var family: Family = .system()

    /// The font family variant.
    public var familyVariant: FamilyVariant = .normal

    /// The font caps variant.
    public var capsVariant: CapsVariant = .normal

    /// The font digit variant.
    public var digitVariant: DigitVariant = .normal

    /// The font style.
    public var style: Style = .normal

    /// The font weight.
    public var weight: Font.Weight = Self.defaultWeight

    /// The font width.
    public var width: Font.Width = .standard

    /// The font size.
    public var size: CGFloat = Self.defaultSize

    /// The font scale.
    public var scale: CGFloat = 1

    /// The scaled font size.
    public var scaledSize: CGFloat {
        round(self.size * self.scale)
    }

    /// The size a Markdown view's text starts from, set once by the outermost view.
    struct Root: Hashable, Sendable {
        /// The size that `rem` values are relative to.
        let size: CGFloat
        /// The factor that Dynamic Type applies to point sizes.
        let dynamicTypeScale: CGFloat
    }

    /// `nil` outside a Markdown view, and while the view collects its own text style.
    var root: Root?

    var rootSize: CGFloat {
        self.root?.size ?? self.size
    }

    /// Sets a size given in points, which Dynamic Type scales inside a Markdown view.
    mutating func setPointSize(_ points: CGFloat) {
        self.size = points * (self.root?.dynamicTypeScale ?? 1)
        self.scale = 1
    }

    /// Makes the current size the root size of a Markdown view.
    ///
    /// A view nested in another Markdown view ignores both parameters, because its size is already scaled.
    /// - Parameters:
    ///   - scaledSize: The current size after Dynamic Type scaling.
    ///   - dynamicTypeScale: The factor to apply to the point sizes that later styles set.
    mutating func makeRoot(scaledSize: CGFloat, dynamicTypeScale: CGFloat) {
        let inherited = self.root?.dynamicTypeScale
        self.size = inherited == nil ? scaledSize : self.size * self.scale
        self.scale = 1
        self.root = Root(size: self.size, dynamicTypeScale: inherited ?? dynamicTypeScale)
    }

    /// Creates a font  properties value.
    /// - Parameters:
    ///   - family: The font family.
    ///   - familyVariant: The font family variant.
    ///   - capsVariant: The font caps variant.
    ///   - digitVariant: The font digit variant.
    ///   - style: The font style.
    ///   - weight: The font weight.
    ///   - width: The font width
    ///   - size: The font size.
    ///   - scale: The font scale.
    @available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, *) public init(
        family: FontProperties.Family = .system(),
        familyVariant: FontProperties.FamilyVariant = .normal,
        capsVariant: FontProperties.CapsVariant = .normal,
        digitVariant: FontProperties.DigitVariant = .normal,
        style: FontProperties.Style = .normal,
        weight: Font.Weight = Self.defaultWeight,
        width: Font.Width,
        size: CGFloat = Self.defaultSize,
        scale: CGFloat = 1
    ) {
        self.init(
            family: family,
            familyVariant: familyVariant,
            capsVariant: capsVariant,
            digitVariant: digitVariant,
            style: style,
            weight: weight,
            size: size,
            scale: scale
        )
        self.width = width
    }

    /// Creates a font  properties value.
    /// - Parameters:
    ///   - family: The font family.
    ///   - familyVariant: The font family variant.
    ///   - capsVariant: The font caps variant.
    ///   - digitVariant: The font digit variant.
    ///   - style: The font style.
    ///   - weight: The font weight.
    ///   - size: The font size.
    ///   - scale: The font scale.
    public init(
        family: FontProperties.Family = .system(),
        familyVariant: FontProperties.FamilyVariant = .normal,
        capsVariant: FontProperties.CapsVariant = .normal,
        digitVariant: FontProperties.DigitVariant = .normal,
        style: FontProperties.Style = .normal,
        weight: Font.Weight = Self.defaultWeight,
        size: CGFloat = Self.defaultSize,
        scale: CGFloat = 1
    ) {
        self.family = family
        self.familyVariant = familyVariant
        self.capsVariant = capsVariant
        self.digitVariant = digitVariant
        self.style = style
        self.weight = weight
        self.size = size
        self.scale = scale
    }
}

extension FontProperties: TextStyle {
    public func _collectAttributes(in attributes: inout AttributeContainer) {
        var properties = self
        // Replacing the properties inside a Markdown view sets a point size like `FontSize` does.
        if let root = attributes.fontProperties?.root {
            properties.root = root
            properties.setPointSize(self.size)
            properties.scale = self.scale
        }
        attributes.fontProperties = properties
    }
}
