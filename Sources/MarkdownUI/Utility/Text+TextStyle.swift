import SwiftUI

#if canImport(UIKit)
    import UIKit
#else
    import AppKit
#endif

extension Text {
    /// Applies the color and decorations of a text style to a whole text, such as highlighted code.
    ///
    /// Inline text carries these as attributes of its runs. Parts of the text that already have one of
    /// their own keep it, and whatever the style doesn't set is inherited.
    func styled(with attributes: AttributeContainer) -> Text {
        var text = self
        if let color = attributes.foregroundColor {
            text = text.foregroundStyle(color)
        }
        if let kern = attributes.kern {
            text = text.kerning(kern)
        }
        if let tracking = attributes.tracking {
            text = text.tracking(tracking)
        }
        if let line = attributes.underlineStyle {
            text = text.underline(pattern: line.pattern, color: line.color)
        }
        if let line = attributes.strikethroughStyle {
            text = text.strikethrough(pattern: line.pattern, color: line.color)
        }
        return text
    }
}

extension Text.LineStyle {
    /// SwiftUI has no accessor for the color, which `Text` needs to draw the line.
    var color: Color? {
        Mirror(reflecting: self).descendant("color") as? Color
    }

    var pattern: Text.LineStyle.Pattern {
        let patterns: [(NSUnderlineStyle, Text.LineStyle.Pattern)] = [
            (.patternDot, .dot), (.patternDash, .dash), (.patternDashDot, .dashDot), (.patternDashDotDot, .dashDotDot)
        ]
        // The bits of the patterns overlap, so all of them have to be compared.
        let mask = patterns.reduce(0) { $0 | $1.0.rawValue }
        let bits = NSUnderlineStyle(self).rawValue & mask
        return patterns.first { $0.0.rawValue == bits }?.1 ?? .solid
    }
}
