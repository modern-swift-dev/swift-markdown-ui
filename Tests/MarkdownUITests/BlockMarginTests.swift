@testable import MarkdownUI
import SwiftUI
import XCTest

final class BlockMarginTests: XCTestCase {
    func testCollapsedMarginsPreserveUnspecifiedAndNegativeSpacing() {
        let values: [CGFloat?] = [nil, -20, -1, 0, 12, 48]
        for lhs in values {
            for rhs in values {
                XCTAssertEqual(BlockMargin.maximum(lhs, rhs), [lhs, rhs].compactMap(\.self).max())
            }
        }
    }

    func testPreferenceReductionKeepsTopAndBottomIndependentAndCanShrink() {
        var margin = BlockMarginsPreference.defaultValue
        for next in [BlockMargin(top: 12), BlockMargin(bottom: -4), BlockMargin(top: 6, bottom: -2)] {
            BlockMarginsPreference.reduce(value: &margin) { next }
        }
        XCTAssertEqual(margin, BlockMargin(top: 12, bottom: -2))
        margin = BlockMarginsPreference.defaultValue
        BlockMarginsPreference.reduce(value: &margin) { BlockMargin(top: 3) }
        XCTAssertEqual(margin, BlockMargin(top: 3))
        margin = BlockMarginsPreference.defaultValue
        BlockMarginsPreference.reduce(value: &margin) { .unspecified }
        XCTAssertEqual(margin, .unspecified)
    }

    #if os(macOS) || os(iOS)
        @MainActor func testTightListKeepsTheSpacingInsideItsBlockquotes() async throws {
            for theme in [Theme.basic, .gitHub] {
                let gap = try await height("> a\n>\n> b", theme) - 2 * height("> a", theme)
                let gapInTightList = try await height("- > a\n  >\n  > b", theme) - 2 * height("- > a", theme)
                XCTAssertGreaterThan(gap, 0)
                XCTAssertEqual(gapInTightList, gap, accuracy: 1)
            }
        }

        @MainActor func testTightListKeepsTheSpacingAfterCodeHeadingsQuotesAndRules() async throws {
            for theme in [Theme.basic, .gitHub, .docC] {
                for block in ["```\ncode\n```", "# heading", "***"] {
                    let item = "- " + block.replacingOccurrences(of: "\n", with: "\n  ")
                    let expected = try await height("\(block)\ntext", theme)
                    let actual = try await height("\(item)\n  text", theme)
                    XCTAssertEqual(actual, expected, accuracy: 1, block)
                }
            }
        }

        @MainActor func testTightListKeepsItsParagraphsAndNestedListsTogether() async throws {
            let line = try await height("- a", .basic)
            let items = try await height("- a\n- b\n- c", .basic)
            XCTAssertEqual(items, 3 * line, accuracy: 1)
            let nested = try await height("- a\n  - b\n- c", .basic)
            XCTAssertEqual(nested, 3 * line, accuracy: 1)
        }

        @MainActor private func height(_ markdown: String, _ theme: Theme) async throws -> CGFloat {
            try await RenderedImage.settledHeight(of: MarkdownView(markdown).markdownTheme(theme), width: 400)
        }
    #endif
}
