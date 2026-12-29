@testable import MarkdownUI
import SwiftUI
import XCTest

@MainActor final class ThematicBreakAndSoftBreakTests: XCTestCase {
    func testThematicBreakViewRendersTheThemeBlockStyle() throws {
        let view = ThematicBreakView()
            .markdownBlockStyle(\.thematicBreak) { Color.pureRed.frame(height: 7) }
        let image = try RenderedImage.render(view, width: 120)
        XCTAssertEqual(RenderedImage.size(of: image), CGSize(width: 120, height: 7))
        XCTAssertEqual(try RenderedImage.pixel(in: image, x: 60, y: 3), .pureRed)
    }

    func testThematicBreakViewFollowsAThemeChange() throws {
        let tall = ThematicBreakView().markdownTheme(Theme().thematicBreak { Color.pureBlue.frame(height: 12) })
        let short = ThematicBreakView().markdownTheme(Theme().thematicBreak { Color.pureGreen.frame(height: 3) })
        let tallImage = try RenderedImage.render(tall, width: 40)
        let shortImage = try RenderedImage.render(short, width: 40)
        XCTAssertEqual(RenderedImage.size(of: tallImage).height, 12)
        XCTAssertEqual(try RenderedImage.pixel(in: tallImage, x: 20, y: 6), .pureBlue)
        XCTAssertEqual(RenderedImage.size(of: shortImage).height, 3)
        XCTAssertEqual(try RenderedImage.pixel(in: shortImage, x: 20, y: 1), .pureGreen)
    }

    func testMarkdownThematicBreakBetweenParagraphsUsesTheThemeBlockStyle() throws {
        let view = MarkdownView("above\n\n---\n\nbelow")
            .markdownBlockStyle(\.thematicBreak) { Color.pureRed.frame(height: 6) }
        let image = try RenderedImage.render(view, width: 120)
        let column = try RenderedImage.column(60, in: image)
        let redRows = column.indices.filter { column[$0] == .pureRed }
        XCTAssertEqual(redRows.count, 6, "Exactly the 6pt styled break must be red")
        XCTAssertEqual(redRows.last.map { $0 - redRows[0] }, 5, "The break must be a contiguous band")
    }

    func testABreakThatIsAListItemsOnlyBlockIsDrawnAcrossTheItem() throws {
        for theme in [Theme.basic, .gitHub, .docC] {
            let bitmap = try Bitmap(RenderedImage.render(
                MarkdownView("- ***").markdownTheme(theme).frame(width: 200, alignment: .leading).background(Color.white)
            ))
            let rule = (0 ..< bitmap.height).filter { bitmap.rgb(150, $0) != bitmap.rgb(150, 0) }
            XCTAssertFalse(rule.isEmpty, "Only a horizontal rule can draw in the right half of the item")
            XCTAssertLessThan(rule.count, 6)
        }
    }

    func testABreakTagOnItsOwnLineIsABlankLine() throws {
        func size(_ markdown: String) throws -> CGSize {
            try RenderedImage.size(of: RenderedImage.render(MarkdownView(markdown), width: 300))
        }

        for breaks in ["<br>", "<br/>", "<BR />", "</br>"] {
            XCTAssert(try RenderedImage.rendersIdentically(
                MarkdownView("one\n\n\(breaks)\n\ntwo"), MarkdownView("one\n\n&nbsp;\n\ntwo"), width: 300
            ), breaks)
        }
        // Several tags are that many blank lines, whether cmark reads them as an HTML block or a paragraph.
        let line = try size("one").height
        let pair = try size("one\n\ntwo").height
        XCTAssertEqual(try size("one\n\n<br>\n<br>\n<br>\n\ntwo").height, try size("one\n\na\\\nb\\\nc\n\ntwo").height)
        XCTAssertEqual(try size("one\n\n<br><br>\n\ntwo").height, try size("one\n\na\\\nb\n\ntwo").height)
        XCTAssertGreaterThan(pair, line)
    }

    func testABreakTagOnItsOwnLineNextToTextIsABlankLine() throws {
        for (markdown, expected) in [
            ("<br>\ntwo", "&nbsp;\\\ntwo"),
            ("one\n\n<br>\ntwo", "one\n\n&nbsp;\\\ntwo"),
            ("<br><br>\ntwo", "&nbsp;\\\n&nbsp;\\\ntwo"),
            ("<br>\ntwo\n<br>", "&nbsp;\\\ntwo\\\n&nbsp;"),
            ("<br>\ntwo\n<br/>\nthree", "&nbsp;\\\ntwo\\\n&nbsp;\\\nthree")
        ] {
            XCTAssert(try RenderedImage.rendersIdentically(
                MarkdownView(markdown), MarkdownView(expected), width: 300
            ), markdown)
        }
    }

    func testABreakTagAtTheEndOfAParagraphAddsNoLine() throws {
        for theme in [Theme.basic, .gitHub] {
            XCTAssert(try RenderedImage.rendersIdentically(
                MarkdownView("one<br>\n\ntwo").markdownTheme(theme), MarkdownView("one\n\ntwo").markdownTheme(theme),
                width: 300
            ))
        }
    }

    func testSoftBreakModeDefaultsToSpace() throws {
        var captured: SoftBreak.Mode?
        let probe = SoftBreakModeProbe { captured = $0 }
        _ = try RenderedImage.render(probe, width: 10)
        XCTAssertEqual(captured, .space)
    }

    func testSoftBreakModeModifierSetsTheEnvironment() throws {
        for mode in [SoftBreak.Mode.lineBreak, .space] {
            var captured: SoftBreak.Mode?
            let probe = SoftBreakModeProbe { captured = $0 }.markdownSoftBreakMode(mode)
            _ = try RenderedImage.render(probe, width: 10)
            XCTAssertEqual(captured, mode)
        }
    }

    func testSoftBreakModeChangesHowSourceLinesAreLaidOut() throws {
        let source = "first\nsecond\nthird"
        let spaced = try RenderedImage.render(MarkdownView(source).markdownSoftBreakMode(.space), width: 300)
        let broken = try RenderedImage.render(MarkdownView(source).markdownSoftBreakMode(.lineBreak), width: 300)
        let single = try RenderedImage.render(MarkdownView("first").markdownSoftBreakMode(.lineBreak), width: 300)
        XCTAssertEqual(RenderedImage.size(of: spaced).height, RenderedImage.size(of: single).height)
        XCTAssertGreaterThan(RenderedImage.size(of: broken).height, RenderedImage.size(of: single).height * 2.5)
    }
}

private struct SoftBreakModeProbe: View {
    @Environment(\.softBreakMode) private var mode
    let record: @MainActor (SoftBreak.Mode) -> Void

    var body: some View {
        self.record(self.mode)
        return Color.clear.frame(width: 1, height: 1)
    }
}
