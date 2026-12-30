import Foundation
internal import MarkdownUICore

#if os(iOS) || os(visionOS)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

#if os(iOS) || os(visionOS) || canImport(AppKit)
    /// A line of a leaf in a list or quote, which TextKit lays out as a paragraph of its own.
    struct LeafLine {
        var range: NSRange
        /// How many list indents TextKit needs for the list marker of the line, or 0 without a marker.
        var markerLevels: Int
        var isRightToLeft: Bool
    }

    extension NSAttributedString {
        /// The lines of a leaf. The first one shows `marker`, unless that is empty.
        func lines(ofLeaf range: NSRange, marker: String) -> [LeafLine] {
            let text = string as NSString
            var lines: [LeafLine] = []
            var end = range.location
            while end < NSMaxRange(range) {
                let line = text.paragraphRange(for: NSRange(location: end, length: 0))
                end = NSMaxRange(line)
                let isRightToLeft = text.isRightToLeftLine(line)
                let markerLevels = lines.isEmpty && !marker.isEmpty
                    ? NSParagraphStyle.levels(ofMarker: marker, attributes: attributes(at: line.location, effectiveRange: nil), isRightToLeft: isRightToLeft)
                    : 0
                lines.append(LeafLine(range: line, markerLevels: markerLevels, isRightToLeft: isRightToLeft))
            }
            return lines
        }
    }

    extension NSString {
        /// Whether the first letter with a direction in a line is right-to-left, which makes the line right-to-left.
        func isRightToLeftLine(_ line: NSRange) -> Bool {
            range(
                of: #"[^\p{bc=L}\p{bc=R}\p{bc=AL}]*+[\p{bc=R}\p{bc=AL}]"#,
                options: [.regularExpression, .anchored],
                range: line
            ).location != NSNotFound
        }
    }

    /// A list whose numbers repeat once they reach the maximum of Markdown, like in the saved text.
    final class LimitedNumberTextList: NSTextList, @unchecked Sendable {
        override func marker(forItemNumber number: Int) -> String {
            super.marker(forItemNumber: min(number, MarkdownWriter.maximumListNumber))
        }
    }

    /// A list whose marker is the same for every item, for a line that shows the markers of several items.
    final class FixedMarkerTextList: NSTextList, @unchecked Sendable {
        private let marker: String

        init(marker: String) {
            self.marker = marker
            super.init(markerFormat: .disc, options: [], startingItemNumber: 1)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            nil
        }

        override func marker(forItemNumber _: Int) -> String {
            marker
        }
    }

    extension NSParagraphStyle {
        /// The indent TextKit gives the text of an item for each text list it is in. TextKit
        /// ignores the paragraph style's own indents on lines with a list marker.
        static let listIndent: CGFloat = 36

        /// How many list indents a list marker takes. TextKit gives the marker the attributes of the line's first
        /// character, and moves the text after a marker that is too wide for one indent to the next tab stop.
        static func levels(ofMarker marker: String, attributes: [NSAttributedString.Key: Any], isRightToLeft: Bool) -> Int {
            let style = NSMutableParagraphStyle()
            // Where TextKit starts the marker and the text of a first-level item.
            style.tabStops = [11, listIndent].map { NSTextTab(textAlignment: .left, location: $0) }
            style.defaultTabInterval = listIndent
            style.baseWritingDirection = isRightToLeft ? .rightToLeft : .leftToRight
            let line = CTLineCreateWithAttributedString(NSAttributedString(
                string: "\t\(marker)\t",
                attributes: attributes.merging([.paragraphStyle: style]) { _, replacement in replacement }
            ))
            return Int((CTLineGetTypographicBounds(line, nil, nil, nil) / listIndent).rounded())
        }

        /// How many list indents the marker of an item's first line has, or 0 without a marker.
        var markerLevels: Int {
            textLists.isEmpty ? 0 : Int(headIndent / Self.listIndent) - textLists.count + 1
        }
    }
#endif
