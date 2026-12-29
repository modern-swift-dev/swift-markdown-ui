import Foundation

/// A result builder you can use to compose text styles.
@resultBuilder public enum TextStyleBuilder {
    /// Returns a text style that changes nothing, for an empty closure.
    public static func buildBlock() -> some TextStyle {
        EmptyTextStyle()
    }

    /// Returns a single text style unchanged.
    public static func buildBlock(_ component: some TextStyle) -> some TextStyle {
        component
    }

    /// Wraps the text style of the first branch of an `if`-`else` or `switch` statement.
    public static func buildEither<S0: TextStyle, S1: TextStyle>(
        first component: S0
    ) -> _Conditional<S0, S1> {
        _Conditional<S0, S1>.first(component)
    }

    /// Wraps the text style of the second branch of an `if`-`else` or `switch` statement.
    public static func buildEither<S0: TextStyle, S1: TextStyle>(
        second component: S1
    ) -> _Conditional<S0, S1> {
        _Conditional<S0, S1>.second(component)
    }

    /// Erases the type of a text style created inside an `if #available` check.
    public static func buildLimitedAvailability(
        _ component: some TextStyle
    ) -> _LimitedAvailability {
        _LimitedAvailability(base: component)
    }

    /// Supports an `if` without `else`, changing nothing when the condition is false.
    public static func buildOptional(_ component: some TextStyle?) -> some TextStyle {
        component
    }

    /// Starts the combined text style with the closure's first one.
    public static func buildPartialBlock(first: some TextStyle) -> some TextStyle {
        first
    }

    /// Combines two text styles, applying `accumulated` and then `next`.
    ///
    /// When both set the same attribute, `next` wins. A relative size such as `FontSize(.em(2))` instead
    /// multiplies the scale set before it.
    public static func buildPartialBlock(
        accumulated: some TextStyle,
        next: some TextStyle
    ) -> some TextStyle {
        Pair(accumulated, next)
    }

    public enum _Conditional<First: TextStyle, Second: TextStyle>: TextStyle {
        case first(First)
        case second(Second)

        public func _collectAttributes(in attributes: inout AttributeContainer) {
            switch self {
                case let .first(first):
                    first._collectAttributes(in: &attributes)
                case let .second(second):
                    second._collectAttributes(in: &attributes)
            }
        }
    }

    /// A text style from an `if #available` check, whose own type may not be available outside it.
    public struct _LimitedAvailability: TextStyle {
        let base: any TextStyle

        public func _collectAttributes(in attributes: inout AttributeContainer) {
            self.base._collectAttributes(in: &attributes)
        }
    }

    private struct Pair<S0: TextStyle, S1: TextStyle>: TextStyle {
        let s0: S0
        let s1: S1

        init(_ s0: S0, _ s1: S1) {
            self.s0 = s0
            self.s1 = s1
        }

        func _collectAttributes(in attributes: inout AttributeContainer) {
            s0._collectAttributes(in: &attributes)
            s1._collectAttributes(in: &attributes)
        }
    }
}

extension Optional: TextStyle where Wrapped: TextStyle {
    public func _collectAttributes(in attributes: inout AttributeContainer) {
        self?._collectAttributes(in: &attributes)
    }
}
