import CoreGraphics

#if os(iOS) || os(visionOS) || canImport(AppKit)
    extension MarkdownTableColumnLayout {
        /// Moves the edges between columns to whole points, so that cells are measured at the width they are shown at.
        static func aligned(_ widths: [CGFloat]) -> [CGFloat] {
            var total: CGFloat = 0
            return widths.map { width in
                let start = (total + 0.001).rounded(.down)
                total += width
                return (total + 0.001).rounded(.down) - start
            }
        }

        /// The frames of the cells of each row, from top to bottom, with the first column at the right in a right-to-left layout.
        static func cellFrames(columnWidths: [CGFloat], rowHeights: [CGFloat], isRightToLeft: Bool) -> [CGRect] {
            var y: CGFloat = 0
            return rowHeights.flatMap { height in
                defer { y += height }
                var edge = isRightToLeft ? columnWidths.reduce(0, +) : 0
                return columnWidths.map { width in
                    edge -= isRightToLeft ? width : 0
                    defer { edge += isRightToLeft ? 0 : width }
                    return CGRect(x: edge, y: y, width: width, height: height)
                }
            }
        }
    }
#endif
