import Foundation

/// The position of the contents along the horizontal axis in a table column.
@frozen public enum TextTableColumnAlignment {
    /// Aligns the header and cells to the leading edge, which is also how a column with no alignment is displayed.
    case leading
    /// Centers the header and cells.
    case center
    /// Aligns the header and cells to the trailing edge.
    case trailing
}
