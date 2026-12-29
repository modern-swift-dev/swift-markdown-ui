import SwiftUI

struct TableBorderView: View {
    @Environment(\.tableBorderStyle) private var tableBorderStyle
    @Environment(\.self) private var environment

    private let tableBounds: TableBounds

    init(tableBounds: TableBounds) {
        self.tableBounds = tableBounds
    }

    var body: some View {
        let color = self.tableBorderStyle.color.resolve(in: self.environment)

        Group {
            if color.opacity < 1 {
                // Applying the opacity to all borders at once gives them the same tone where they meet.
                self.borders(color: Color(color.opaque))
                    .compositingGroup()
                    .opacity(Double(color.opacity))
            } else {
                self.borders(color: self.tableBorderStyle.color)
            }
        }
        .tableDecorationFrame()
    }

    private func borders(color: Color) -> some View {
        ZStack(alignment: .topLeading) {
            let rectangles = self.tableBorderStyle.visibleBorders.rectangles(
                self.tableBounds, self.borderWidth
            )
            // Each border has its own view because SwiftUI aligns views, not paths, to whole pixels.
            ForEach(0 ..< rectangles.count, id: \.self) {
                let rectangle = rectangles[$0]
                TableBorderShape(rectangle: rectangle, strokeStyle: self.tableBorderStyle.strokeStyle)
                    .stroke(color, style: self.tableBorderStyle.strokeStyle)
                    .offset(x: rectangle.minX, y: rectangle.minY)
                    .frame(width: rectangle.width, height: rectangle.height)
            }
        }
    }

    private var borderWidth: CGFloat {
        self.tableBorderStyle.strokeStyle.lineWidth
    }
}

/// The path to stroke so that a border fills its rectangle.
///
/// A border as thin as its stroke is an open line. Stroking the outline of such a rectangle would paint
/// over the gaps of a dashed stroke, and paint nothing in an exported image.
private struct TableBorderShape: Shape {
    private enum Kind {
        case horizontalLine
        case verticalLine
        case outline
    }

    private let kind: Kind
    private let inset: CGFloat

    init(rectangle: CGRect, strokeStyle: StrokeStyle) {
        if rectangle.height <= strokeStyle.lineWidth {
            self.kind = .horizontalLine
        } else if rectangle.width <= strokeStyle.lineWidth {
            self.kind = .verticalLine
        } else {
            self.kind = .outline
        }
        // Round and square caps extend a line by half its width.
        self.inset = self.kind != .outline && strokeStyle.lineCap == .butt ? 0 : strokeStyle.lineWidth / 2
    }

    func path(in rect: CGRect) -> Path {
        Path { path in
            switch self.kind {
                case .horizontalLine:
                    path.move(to: CGPoint(x: rect.minX + self.inset, y: rect.midY))
                    path.addLine(to: CGPoint(x: rect.maxX - self.inset, y: rect.midY))
                case .verticalLine:
                    path.move(to: CGPoint(x: rect.midX, y: rect.minY + self.inset))
                    path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - self.inset))
                case .outline:
                    path.addRect(rect.insetBy(dx: self.inset, dy: self.inset))
            }
        }
    }
}

private extension Color.Resolved {
    var opaque: Self {
        var color = self
        color.opacity = 1
        return color
    }
}
