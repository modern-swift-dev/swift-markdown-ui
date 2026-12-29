import Foundation
import QuartzCore

#if os(iOS) || os(visionOS)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

#if os(iOS) || os(visionOS) || canImport(AppKit)
    /// Draws task markers sized to the theme's body font.
    @MainActor final class MarkdownTaskCheckboxLayer: CAShapeLayer {
        private struct ShapeConfiguration: Equatable {
            let size: CGFloat
            let checked: Bool
        }

        private var shapeConfiguration: ShapeConfiguration?

        struct Metrics {
            let boxSize: CGFloat
            var gutterWidth: CGFloat {
                max(44, boxSize + 16)
            }

            var paragraphSpacing: CGFloat {
                boxSize / 4
            }

            @MainActor init(theme: MarkdownEditorTheme) {
                #if os(iOS) || os(visionOS)
                    let font = theme.bodyAttributes[.font] as? UIFont ?? UIFont.preferredFont(forTextStyle: .body)
                #else
                    let font = theme.bodyAttributes[.font] as? NSFont ?? NSFont.preferredFont(forTextStyle: .body)
                #endif
                boxSize = font.pointSize * 1.2
            }
        }

        /// Where a task's text starts, which its checkbox is placed beside.
        struct Anchor {
            /// The start of the text's first line.
            var textRect: CGRect
            /// The right edge of the first line of right-to-left text, which can start with digits at its left edge.
            var rightToLeftEdge: CGFloat?

            /// The space for the checkbox beside the text.
            @MainActor func gutter(theme: MarkdownEditorTheme) -> CGRect {
                let width = Metrics(theme: theme).gutterWidth
                return CGRect(x: rightToLeftEdge ?? textRect.minX - width, y: textRect.midY - width / 2, width: width, height: width)
            }
        }

        func update(anchor: Anchor, checked: Bool, color: CGColor, theme: MarkdownEditorTheme) {
            if shapeConfiguration == nil {
                actions = ["position": NSNull(), "bounds": NSNull(), "path": NSNull(), "strokeColor": NSNull()]
                fillColor = nil
                lineCap = .round
                lineJoin = .round
            }
            let size = Metrics(theme: theme).boxSize
            let gutter = anchor.gutter(theme: theme)
            frame = CGRect(x: gutter.midX - size / 2, y: gutter.midY - size / 2, width: size, height: size)
            strokeColor = color
            let configuration = ShapeConfiguration(size: size, checked: checked)
            guard shapeConfiguration != configuration else {
                return
            }
            shapeConfiguration = configuration
            let scale = size / 24
            let shape = CGMutablePath()
            shape.addRoundedRect(in: CGRect(x: scale, y: scale, width: size - 2 * scale, height: size - 2 * scale), cornerWidth: 4 * scale, cornerHeight: 4 * scale)
            if checked {
                shape.move(to: CGPoint(x: 6 * scale, y: 12 * scale))
                shape.addLine(to: CGPoint(x: 10 * scale, y: 16 * scale))
                shape.addLine(to: CGPoint(x: 18 * scale, y: 8 * scale))
            }
            path = shape
            lineWidth = 2 * scale
        }
    }
#endif
