@testable import MarkdownUI
import SwiftUI
import XCTest

@MainActor final class ListMarkerStyleTests: XCTestCase {
    private struct Marker: Hashable {
        let level: Int
        let number: Int
    }

    private final class Recorder: @unchecked Sendable {
        var markers: Set<Marker> = []

        func tag<Content: View>(_ configuration: ListMarkerConfiguration, _ view: Content) -> Content {
            self.markers.insert(.init(level: configuration.listLevel, number: configuration.itemNumber))
            return view
        }
    }

    func testMarkerConfigurationReportsLevelAndItemNumber() throws {
        let recorder = Recorder()
        let style = BlockStyle<ListMarkerConfiguration> { configuration in
            recorder.tag(configuration, Text("*"))
        }
        _ = try RenderedImage.render(
            MarkdownView("3. a\n4. b\n   1. c\n   2. d\n5. e").markdownNumberedListMarker(style), width: 200
        )
        XCTAssertEqual(recorder.markers, [
            .init(level: 1, number: 3), .init(level: 1, number: 4), .init(level: 1, number: 5),
            .init(level: 2, number: 1), .init(level: 2, number: 2)
        ])
    }

    func testUpperRomanMarkersUseUppercaseNumeralsWithTheDecimalLayout() throws {
        let numerals = ["I.", "II.", "III.", "IV."]
        let expected = BlockStyle<ListMarkerConfiguration> { configuration in
            Text(numerals[configuration.itemNumber - 1]).relativeFrame(minWidth: .em(1.5), alignment: .trailing)
        }
        XCTAssertTrue(try RenderedImage.rendersIdentically(
            MarkdownView(self.numberedList).markdownNumberedListMarker(.upperRoman),
            MarkdownView(self.numberedList).markdownNumberedListMarker(expected), width: 200
        ))
        XCTAssertFalse(try RenderedImage.rendersIdentically(
            MarkdownView(self.numberedList).markdownNumberedListMarker(.upperRoman),
            MarkdownView(self.numberedList).markdownNumberedListMarker(.lowerRoman), width: 200
        ))
    }

    func testLowerRomanMarkersUseLowercaseNumeralsAndHonorMinWidthAndAlignment() throws {
        let numerals = ["i.", "ii.", "iii.", "iv."]
        let expected = BlockStyle<ListMarkerConfiguration> { configuration in
            Text(numerals[configuration.itemNumber - 1]).relativeFrame(minWidth: .em(3), alignment: .leading)
        }
        XCTAssertTrue(try RenderedImage.rendersIdentically(
            MarkdownView(self.numberedList).markdownNumberedListMarker(.lowerRoman(minWidth: .em(3), alignment: .leading)),
            MarkdownView(self.numberedList).markdownNumberedListMarker(expected), width: 200
        ))
        XCTAssertFalse(try RenderedImage.rendersIdentically(
            MarkdownView(self.numberedList).markdownNumberedListMarker(.lowerRoman(minWidth: .em(3), alignment: .leading)),
            MarkdownView(self.numberedList).markdownNumberedListMarker(.lowerRoman), width: 200
        ))
    }

    func testRomanMarkersContinueFromTheListStart() throws {
        let expected = BlockStyle<ListMarkerConfiguration> { configuration in
            Text(configuration.itemNumber == 9 ? "ix." : "x.").relativeFrame(minWidth: .em(1.5), alignment: .trailing)
        }
        XCTAssertTrue(try RenderedImage.rendersIdentically(
            MarkdownView("9. a\n10. b").markdownNumberedListMarker(.lowerRoman),
            MarkdownView("9. a\n10. b").markdownNumberedListMarker(expected), width: 200
        ))
    }

    func testDecimalMarkersMatchTheMinWidthAndAlignmentOverload() throws {
        XCTAssertTrue(try RenderedImage.rendersIdentically(
            MarkdownView(self.numberedList).markdownNumberedListMarker(.decimal),
            MarkdownView(self.numberedList)
                .markdownNumberedListMarker(.decimal(minWidth: .em(1.5), alignment: .trailing)), width: 200
        ))
        XCTAssertFalse(try RenderedImage.rendersIdentically(
            MarkdownView(self.numberedList).markdownNumberedListMarker(.decimal),
            MarkdownView(self.numberedList)
                .markdownNumberedListMarker(.decimal(minWidth: .em(1.5), alignment: .leading)), width: 200
        ))
    }

    func testBulletStylesAreDistinctAndDefaultOverloadsUseTheTrailingMinWidth() throws {
        let styles: [(String, BlockStyle<ListMarkerConfiguration>, BlockStyle<ListMarkerConfiguration>)] = [
            ("dash", .dash, .dash(minWidth: .em(1.5), alignment: .trailing)),
            ("disc", .disc, .disc(minWidth: .em(1.5), alignment: .trailing)),
            ("circle", .circle, .circle(minWidth: .em(1.5), alignment: .trailing)),
            ("square", .square, .square(minWidth: .em(1.5), alignment: .trailing))
        ]
        var bitmaps: [[UInt8]] = []
        for (name, style, explicit) in styles {
            XCTAssertTrue(try RenderedImage.rendersIdentically(
                MarkdownView(self.bulletedList).markdownBulletedListMarker(style),
                MarkdownView(self.bulletedList).markdownBulletedListMarker(explicit), width: 200
            ), name)
            bitmaps.append(try RenderedImage.bytes(of: RenderedImage.render(
                MarkdownView(self.bulletedList).markdownBulletedListMarker(style), width: 200
            )))
        }
        XCTAssertEqual(Set(bitmaps).count, styles.count, "Dash, disc, circle and square must look different")
    }

    func testDiscCircleSquareFollowsTheListLevelAndStaysOnSquareBeyondThree() throws {
        let nested = "- a\n  - b\n    - c\n      - d\n        - e"
        let expected = BlockStyle<ListMarkerConfiguration> { configuration in
            switch configuration.listLevel {
                case 1: BlockStyle<ListMarkerConfiguration>.disc.makeBody(configuration: configuration)
                case 2: BlockStyle<ListMarkerConfiguration>.circle.makeBody(configuration: configuration)
                default: BlockStyle<ListMarkerConfiguration>.square.makeBody(configuration: configuration)
            }
        }
        XCTAssertTrue(try RenderedImage.rendersIdentically(
            MarkdownView(nested).markdownBulletedListMarker(.discCircleSquare),
            MarkdownView(nested).markdownBulletedListMarker(expected), width: 300
        ))
        XCTAssertFalse(try RenderedImage.rendersIdentically(
            MarkdownView(nested).markdownBulletedListMarker(.discCircleSquare),
            MarkdownView(nested).markdownBulletedListMarker(.disc), width: 300
        ))
    }

    func testDecimalMarkersHaveNoGroupingSeparator() throws {
        for locale in ["en_US", "de_DE", "fr_FR", "en_IN"] {
            let expected = BlockStyle<ListMarkerConfiguration> { _ in
                Text(verbatim: "2024.").monospacedDigit().relativeFrame(minWidth: .em(1.5), alignment: .trailing)
            }
            XCTAssertTrue(try RenderedImage.rendersIdentically(
                MarkdownView("2024. Great year").environment(\.locale, Locale(identifier: locale)),
                MarkdownView("2024. Great year").markdownNumberedListMarker(expected), width: 200
            ), locale)
        }
    }

    func testTaskItemInAMixedBulletedListHasOnlyItsCheckbox() throws {
        let recorder = Recorder()
        let bullet = BlockStyle<ListMarkerConfiguration> { configuration in
            recorder.tag(configuration, Color.clear.frame(width: 20, height: 1))
        }
        let bitmap = try Bitmap(RenderedImage.render(
            MarkdownView("- [x] item\n- item").markdownBulletedListMarker(bullet)
                .markdownBlockStyle(\.taskListMarker) { _ in Color.clear.frame(width: 20, height: 1) }
                .frame(width: 200, alignment: .leading)
                .background(Color.white)
        ))
        XCTAssertEqual(recorder.markers, [.init(level: 1, number: 2)], "The task has a checkbox in place of its bullet")
        let (task, plain) = (bitmap.ink(0 ..< 200, 0 ..< bitmap.height / 2), bitmap.ink(0 ..< 200, bitmap.height / 2 ..< bitmap.height))
        XCTAssertFalse(plain.isEmpty)
        XCTAssertEqual(task, plain, "Both items are at the same level")
    }

    func testMarkersTakeTheColorOfTheSurroundingBlock() throws {
        // The GitHub theme's quotes use 0x6B6E7B and its other text 0x060606.
        for list in ["8. &nbsp;", "- &nbsp;", "- [ ] &nbsp;", "- &nbsp;\n- [ ] &nbsp;"] {
            let bitmap = try Bitmap(RenderedImage.render(
                MarkdownView("> \(list.replacingOccurrences(of: "\n", with: "\n> "))")
                    .markdownTheme(Theme.gitHub.taskListMarker { _ in Text(verbatim: "x") })
                    .frame(width: 200, height: 80, alignment: .topLeading)
                    .background(Color.white)
            ))
            let darkest = (0 ..< bitmap.width).flatMap { x in (0 ..< bitmap.height).map { bitmap.rgb(x, $0)[0] } }.min()
            XCTAssertEqual(Double(try XCTUnwrap(darkest)), 0x6B, accuracy: 12, list)
        }
    }

    func testMarkersKeepTheirOwnColorAndAnInheritedStyle() throws {
        let red = BlockStyle<ListMarkerConfiguration> { _ in Color.clear.frame(width: 9, height: 9).overlay(.foreground).foregroundStyle(Color.pureRed) }
        let inherited = BlockStyle<ListMarkerConfiguration> { _ in Rectangle().frame(width: 9, height: 9) }
        let quote = { (marker: BlockStyle<ListMarkerConfiguration>) in
            MarkdownView("> - &nbsp;").markdownBulletedListMarker(marker)
                .markdownBlockStyle(\.blockquote) { $0.label.foregroundStyle(Color.pureBlue) }
        }
        for (marker, color) in [(red, RenderedImage.Pixel.pureRed), (inherited, .pureBlue)] {
            let image = try RenderedImage.render(quote(marker).frame(width: 200, alignment: .leading))
            let pixels = try (0 ..< 20).flatMap { try RenderedImage.column($0, in: image) }
            XCTAssertTrue(pixels.contains(color))
        }
    }

    private let numberedList = "1. a\n2. b\n3. c\n4. d"
    private let bulletedList = "- a\n- b"
}
