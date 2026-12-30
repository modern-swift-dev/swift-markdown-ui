import Foundation
import MarkdownUICore
@testable import MarkdownUIEditor
import UniformTypeIdentifiers
import XCTest

#if os(macOS)
    import AppKit

    private typealias PlatformView = NSView
    private typealias PlatformFont = NSFont
    private typealias PlatformColor = NSColor
#elseif canImport(UIKit)
    import UIKit

    private typealias PlatformView = UIView
    private typealias PlatformFont = UIFont
    private typealias PlatformColor = UIColor
#endif

@MainActor final class MarkdownTableAttachmentTests: XCTestCase {
    #if os(macOS)
        private var shownWindows: [NSWindow] = []
    #else
        private var shownWindows: [UIWindow] = []
    #endif

    func testCellLayoutMeasuresOnlyEditedCellWhenColumnMaximumIsUnchanged() {
        let positions = (0 ..< 100).flatMap { row in
            (0 ..< 4).map { MarkdownTableCellPosition(section: .body(row: row), column: $0) }
        }
        let edited = positions[0]
        var layout = MarkdownTableCellLayoutCache(positions: positions, columnCount: 4)
        var measured: [MarkdownTableCellPosition] = []
        XCTAssertEqual(layout.update(availableWidth: nil) { position in
            measured.append(position)
            return position == edited ? 50 : 100
        }, Set(positions))
        XCTAssertEqual(measured.count, 400)

        for width in [CGFloat(60), 70, 55] {
            measured.removeAll()
            let affected = layout.update(changedCells: [edited], availableWidth: nil) { position in
                measured.append(position)
                return width
            }
            XCTAssertEqual(measured, [edited])
            XCTAssertEqual(affected, [edited], "Only the edited cell should need height measurement or intrinsic-size invalidation")
            XCTAssertEqual(layout.widths, [100, 100, 100, 100])
        }
    }

    func testCellLayoutShrinkingWidestCellReflowsOnlyItsColumn() {
        let header = MarkdownTableCellPosition(section: .header, column: 0)
        let body = MarkdownTableCellPosition(section: .body(row: 0), column: 0)
        let other = MarkdownTableCellPosition(section: .header, column: 1)
        var layout = MarkdownTableCellLayoutCache(positions: [header, body, other], columnCount: 2)
        _ = layout.update(availableWidth: nil) { position in position == header ? 200 : 100 }

        var measured: [MarkdownTableCellPosition] = []
        let affected = layout.update(changedCells: [header], availableWidth: nil) { position in
            measured.append(position)
            return 50
        }
        XCTAssertEqual(measured, [header])
        XCTAssertEqual(layout.widths, [100, 100])
        XCTAssertEqual(affected, [header, body], "Cached peers must determine the new maximum and rewrap when their column shrinks")
    }

    func testCellLayoutSharesTheAvailableWidthInWholePoints() {
        let positions = (0 ..< 4).map { MarkdownTableCellPosition(section: .header, column: $0) }
        var layout = MarkdownTableCellLayoutCache(positions: positions, columnCount: 4)
        _ = layout.update(availableWidth: 250) { position in position.column == 3 ? 50 : 150 }
        XCTAssertEqual(layout.widths, [66, 67, 67, 50])
    }

    func testCellLayoutRedistributesConstrainedWidthsAndRefreshesForConfigurationChanges() {
        let first = MarkdownTableCellPosition(section: .header, column: 0)
        let second = MarkdownTableCellPosition(section: .header, column: 1)
        var layout = MarkdownTableCellLayoutCache(positions: [first, second], columnCount: 2)
        _ = layout.update(availableWidth: 200) { _ in 150 }
        XCTAssertEqual(layout.widths, [100, 100])

        let affected = layout.update(changedCells: [first], availableWidth: 200) { _ in 50 }
        XCTAssertEqual(layout.widths, [50, 150])
        XCTAssertEqual(affected, [first, second], "A change in one column can release width for other columns")

        var measured: [MarkdownTableCellPosition] = []
        let refreshed = layout.update(availableWidth: 100) { position in
            measured.append(position)
            return position == first ? 50 : 150
        }
        XCTAssertEqual(Set(measured), [first, second])
        XCTAssertEqual(refreshed, [first, second])
        XCTAssertEqual(layout.widths, [50, 50])
    }

    func testNavigationVisitsHeaderThenBody() {
        let controller = MarkdownTableController(table: makeTable())

        let headerEnd = MarkdownTableCellPosition(section: .header, column: 1)
        XCTAssertEqual(
            controller.moveForward(from: headerEnd),
            MarkdownTableCellPosition(section: .body(row: 0), column: 0)
        )
        XCTAssertEqual(
            controller.moveBackward(from: MarkdownTableCellPosition(section: .body(row: 0), column: 0)),
            headerEnd
        )
        XCTAssertEqual(
            controller.moveDown(from: MarkdownTableCellPosition(section: .header, column: 1)),
            MarkdownTableCellPosition(section: .body(row: 0), column: 1)
        )
    }

    func testMovingForwardFromFinalCellAppendsRow() {
        var changes: [MarkdownTable] = []
        let controller = MarkdownTableController(table: makeTable()) { changes.append($0) }

        let destination = controller.moveForward(
            from: MarkdownTableCellPosition(section: .body(row: 0), column: 1)
        )

        XCTAssertEqual(destination, MarkdownTableCellPosition(section: .body(row: 1), column: 0))
        XCTAssertEqual(controller.table.rows.count, 2)
        XCTAssertEqual(controller.table.rows[1].cells.count, 2)
        XCTAssertEqual(changes.last, controller.table)
    }

    func testNavigationPreservesReadingOrderForRaggedTablesAndInvalidPositions() {
        let cell = MarkdownTableCell(content: [])
        let table = MarkdownTable(
            alignments: [.left, .right],
            header: .init(cells: [cell]),
            rows: [.init(cells: [cell, cell, cell]), .init(cells: []), .init(cells: [cell])]
        )
        var changes = 0
        let controller = MarkdownTableController(table: table) { _ in changes += 1 }
        let sections: [MarkdownTableCellPosition.Section] = [.header, .body(row: 0), .body(row: 1), .body(row: 2)]
        let positions = sections.flatMap { section in
            (0 ..< 3).map { MarkdownTableCellPosition(section: section, column: $0) }
        }
        for index in positions.indices {
            XCTAssertEqual(controller.moveBackward(from: positions[index]), index > 0 ? positions[index - 1] : nil)
            if index + 1 < positions.count {
                XCTAssertEqual(controller.moveForward(from: positions[index]), positions[index + 1])
            }
        }
        let invalid: [MarkdownTableCellPosition] = [
            .init(section: .header, column: -1),
            .init(section: .header, column: 3),
            .init(section: .body(row: -1), column: 0),
            .init(section: .body(row: 3), column: 0),
            .init(section: .body(row: Int.max), column: 0),
            .init(section: .body(row: 0), column: Int.max)
        ]
        for position in invalid {
            XCTAssertEqual(controller.moveForward(from: position), positions.first)
            XCTAssertNil(controller.moveBackward(from: position))
            XCTAssertNil(controller.moveDown(from: position))
        }
        XCTAssertEqual(controller.table, table)
        XCTAssertEqual(changes, 0)
    }

    func testNavigationFromEmptyHeaderCreatesFirstBodyRow() {
        var changes = 0
        let table = MarkdownTable(alignments: [], header: .init(cells: []), rows: [])
        let controller = MarkdownTableController(table: table) { _ in changes += 1 }
        let header = MarkdownTableCellPosition(section: .header, column: 0)
        XCTAssertNil(controller.moveBackward(from: header))
        XCTAssertEqual(controller.moveForward(from: header), .init(section: .body(row: 0), column: 0))
        XCTAssertEqual(controller.table.header.cells.count, 1)
        XCTAssertEqual(controller.table.rows.map(\.cells.count), [1])
        XCTAssertEqual(changes, 1)
    }

    func testNavigationWithinTallWideTableDoesNotChangeItsStructure() {
        let row = MarkdownTableRow(cells: Array(repeating: .init(content: []), count: 64))
        let table = MarkdownTable(alignments: [], header: row, rows: Array(repeating: row, count: 4096))
        let controller = MarkdownTableController(table: table)
        XCTAssertEqual(
            controller.moveForward(from: .init(section: .body(row: 2048), column: 63)),
            .init(section: .body(row: 2049), column: 0)
        )
        XCTAssertEqual(
            controller.moveBackward(from: .init(section: .body(row: 2048), column: 0)),
            .init(section: .body(row: 2047), column: 63)
        )
        XCTAssertEqual(controller.table, table)
    }

    func testCellAndStructuralChangesReturnTypedTable() {
        var changes: [MarkdownTable] = []
        let controller = MarkdownTableController(table: makeTable()) { changes.append($0) }
        let position = MarkdownTableCellPosition(section: .body(row: 0), column: 0)

        controller.updateCell(at: position, source: "**changed**")
        controller.insertColumn(at: 1, alignment: .center)
        controller.setAlignment(.right, forColumn: 0)

        XCTAssertEqual(controller.table.rows[0].cells[0].content, [.strong([.text("changed")])])
        XCTAssertEqual(controller.table.alignments, [.right, .center, .right])
        XCTAssertEqual(changes.count, 3)
        XCTAssertEqual(changes.last, controller.table)
    }

    func testDeletingTheOnlyColumnLeavesTheTableUnchanged() {
        var changes = 0
        let controller = MarkdownTableController(table: makeTable()) { _ in changes += 1 }
        controller.deleteColumn(at: 1)
        let single = controller.table
        XCTAssertEqual(single.alignments.count, 1)
        XCTAssertEqual(changes, 1)

        controller.deleteColumn(at: 0)
        XCTAssertEqual(controller.table, single, "A table keeps its last column, as table commands do")
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(MarkdownDocument(markdown: MarkdownDocument(blocks: [.table(controller.table)]).markdown).blocks, [.table(single)])
    }

    func testPositionsOutsideWhatATableSupportsLeaveItUnchanged() {
        let table = makeTable()
        let controller = MarkdownTableController(table: table)
        controller.updateCell(at: .init(section: .header, column: .max), source: "x")
        controller.updateCell(at: .init(section: .header, column: 65534), source: "x")
        controller.updateCell(at: .init(section: .body(row: .max), column: 0), source: "x")
        XCTAssertNil(controller.source(at: .init(section: .body(row: .max), column: 0)))
        XCTAssertNil(controller.source(at: .init(section: .header, column: .max)))
        XCTAssertEqual(controller.table, table)
    }

    func testAColumnIsNotAddedToTheWidestSupportedTable() {
        let cells = [MarkdownTableCell](repeating: MarkdownTableCell(content: []), count: 65534)
        let controller = MarkdownTableController(table: MarkdownTable(alignments: [], header: MarkdownTableRow(cells: cells), rows: []))
        controller.insertColumn(at: 0)
        XCTAssertEqual(controller.columnCount, 65534)
    }

    func testCellNewlinesRoundTripAsCanonicalHTMLBreaks() {
        let controller = MarkdownTableController(table: makeTable())
        let position = MarkdownTableCellPosition(section: .body(row: 0), column: 0)

        controller.updateCell(at: position, source: "First\n**Second**\n")

        XCTAssertEqual(controller.table.rows[0].cells[0].content, [
            .text("First"),
            .html("<br />"),
            .strong([.text("Second")]),
            .html("<br />")
        ])
        XCTAssertEqual(controller.source(at: position), "First\n**Second**\n")
        let markdown = MarkdownDocument(blocks: [.table(controller.table)]).markdown
        XCTAssertTrue(markdown.contains("First<br />**Second**<br />"))
        XCTAssertEqual(MarkdownDocument(markdown: markdown).blocks, [.table(controller.table)])
    }

    func testCellSourceRoundTripsBreaksInsideStyles() {
        let controller = MarkdownTableController(table: makeTable())
        let position = MarkdownTableCellPosition(section: .body(row: 0), column: 0)
        for content: MarkdownInline in [
            .strong([.text("one"), .html("<br />"), .text("two")]),
            .link(destination: "u", title: nil, children: [.text("a"), .html("<br>"), .text("b")])
        ] {
            controller.updateCell(at: position, content: [content, .html("<br />"), .text("c")])
            let source = controller.source(at: position)
            controller.updateCell(at: position, source: source ?? "")
            XCTAssertEqual(controller.table.rows[0].cells[0].content, [content, .html("<br />"), .text("c")], source ?? "")
        }
    }

    func testCellSourceAcceptsEveryLineEnding() {
        let controller = MarkdownTableController(table: makeTable())
        let position = MarkdownTableCellPosition(section: .body(row: 0), column: 0)
        controller.updateCell(at: position, source: "a\r\nb\rc\u{2028}d")
        XCTAssertEqual(controller.table.rows[0].cells[0].content, [
            .text("a"), .html("<br />"), .text("b"), .html("<br />"), .text("c"), .html("<br />"), .text("d")
        ])
    }

    func testLineEndingsTypedIntoACellBecomeLineBreaks() throws {
        for content in ["ab", "`ab`"] {
            let editor = MarkdownTextView(usingTextLayoutManager: true)
            editor.document = MarkdownDocument(markdown: "| A | B |\n| - | - |\n| \(content) | c |")
            let window = show(editor)
            defer { hide(window) }
            layout(editor)
            let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
            focus(cell, selecting: NSRange(location: 1, length: 0))
            typeText("\r\nx\ry\u{2028}z\r\n", into: cell)
            // UIKit doesn't style text as code after a line break, so this ignores the code marks.
            let markdown = editor.document.markdown.replacing("`", with: "")
            XCTAssertEqual(markdown, "|A|B|\n| --- | --- |\n|a<br />x<br />y<br />z<br />b|c|\n")
        }
    }

    func testTypingInACellKeepsALineBreakInAlternativeTextInItsRow() throws {
        let editor = MarkdownTextView(usingTextLayoutManager: true)
        editor.document = MarkdownDocument(markdown: "| A |\n| - |\n| x ![p<br>q](x.png) |\n| b |")
        let window = show(editor)
        defer { hide(window) }
        layout(editor)
        let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
        focus(cell, selecting: NSRange(location: 0, length: 0))
        typeText("z", into: cell)
        XCTAssertEqual(editor.document.markdown, "|A|\n| --- |\n|zx ![p<br>q](x.png)|\n|b|\n")
    }

    func testColumnWidthsFollowContentUntilTheyReachAvailableWidth() {
        XCTAssertEqual(
            MarkdownTableColumnLayout.widths(preferredWidths: [60, 180], availableWidth: 300),
            [60, 180]
        )

        let compressed = MarkdownTableColumnLayout.widths(
            preferredWidths: [60, 240],
            availableWidth: 180
        )

        XCTAssertEqual(compressed.reduce(0, +), 180, accuracy: 0.001)
        XCTAssertGreaterThan(compressed[1], compressed[0])
        XCTAssertGreaterThanOrEqual(compressed[0], MarkdownTableColumnLayout.minimumColumnWidth)
    }

    func testColumnsShareVeryNarrowAvailableWidthWithoutOverflowing() {
        let widths = MarkdownTableColumnLayout.widths(
            preferredWidths: [100, 200, 300],
            availableWidth: 90
        )

        XCTAssertEqual(widths, [30, 30, 30])
        XCTAssertEqual(widths.reduce(0, +), 90, accuracy: 0.001)
    }

    func testColumnCompressionPreservesNearEqualPlateauBehavior() {
        let preferred: [CGFloat] = [100, 99.9995, 99.9989, 80]
        for overflow: CGFloat in [0.0005, 0.001, 0.0015, 0.0025, 0.00322, 20, 100] {
            let available = preferred.reduce(0, +) - overflow
            XCTAssertEqual(
                MarkdownTableColumnLayout.widths(preferredWidths: preferred, availableWidth: available),
                legacyColumnWidths(preferredWidths: preferred, availableWidth: available),
                "Overflow: \(overflow)"
            )
        }
    }

    func testColumnCompressionMatchesLegacyAcrossDeterministicFixtures() {
        var seed: UInt64 = 0xB4A7
        func next() -> UInt64 {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return seed
        }
        for iteration in 0 ..< 512 {
            let count = Int(next() % 33)
            let preferred: [CGFloat] = (0 ..< count).map { column in
                switch column % 3 {
                    case 0: CGFloat(next() % 100_000) / 100
                    case 1: 100 + CGFloat(Int(next() % 21) - 10) / 10000
                    default: 44 + CGFloat(next() % 30) / 10000
                }
            }
            let total = preferred.reduce(0) { $0 + max($1, 44) }
            let available: CGFloat? = switch iteration % 7 {
                case 0: nil
                case 1: .infinity
                case 2: 0
                case 3: CGFloat(count) * 22
                case 4: total + 1
                case 5: total - CGFloat(next() % 40) / 10000
                default: total * CGFloat(next() % 1000) / 1000
            }
            XCTAssertEqual(
                MarkdownTableColumnLayout.widths(preferredWidths: preferred, availableWidth: available),
                legacyColumnWidths(preferredWidths: preferred, availableWidth: available),
                "Fixture \(iteration): \(preferred), available: \(String(describing: available))"
            )
        }
    }

    func testManyDistinctColumnsCompressToTheSharedPlateau() {
        let count = 1024
        let preferred = (0 ..< count).map { CGFloat(44 + $0) }
        let available = CGFloat(count * 44 + 1)
        let widths = MarkdownTableColumnLayout.widths(preferredWidths: preferred, availableWidth: available)
        XCTAssertEqual(widths.first, 44)
        for width in widths.dropFirst() {
            XCTAssertEqual(width, 44 + 1 / CGFloat(count - 1), accuracy: 0.000001)
        }
        XCTAssertEqual(widths.reduce(0, +), available, accuracy: 0.001)
    }

    /// Preserve the original scan-based solver as a regression oracle: a simple
    /// final cap differs when widths join a plateau within the 0.001 tolerance.
    private func legacyColumnWidths(preferredWidths: [CGFloat], availableWidth: CGFloat?) -> [CGFloat] {
        guard !preferredWidths.isEmpty else {
            return []
        }
        let preferred = preferredWidths.map { max($0, MarkdownTableColumnLayout.minimumColumnWidth) }
        guard let availableWidth, availableWidth.isFinite, availableWidth > 0 else {
            return preferred
        }
        let minimum = min(MarkdownTableColumnLayout.minimumColumnWidth, availableWidth / CGFloat(preferred.count))
        guard preferred.reduce(0, +) > availableWidth else {
            return preferred
        }
        guard availableWidth > minimum * CGFloat(preferred.count) else {
            return Array(repeating: availableWidth / CGFloat(preferred.count), count: preferred.count)
        }
        var widths = preferred
        var overflow = widths.reduce(0, +) - availableWidth
        while overflow > 0.001 {
            guard let widest = widths.max() else {
                break
            }
            let indices = widths.indices.filter { abs(widths[$0] - widest) < 0.001 }
            let nextWidth = widths.indices.filter { !indices.contains($0) }.map { widths[$0] }.max() ?? minimum
            let lowerBound = max(nextWidth, minimum)
            let reducible = (widest - lowerBound) * CGFloat(indices.count)
            if reducible >= overflow {
                let reduction = overflow / CGFloat(indices.count)
                for index in indices {
                    widths[index] -= reduction
                }
                overflow = 0
            } else {
                for index in indices {
                    widths[index] = lowerBound
                }
                overflow -= reducible
            }
        }
        return widths
    }

    func testCellTextIsProjectedOncePerContentAndStyle() {
        let content: [MarkdownInline] = [.text(UUID().uuidString)]
        var projections = 0
        let basic = MarkdownEditorTheme.basic
        let provider = RecordingImageProvider()
        func text(
            _ content: [MarkdownInline],
            isHeader: Bool = false,
            alignment: NSTextAlignment = .left,
            theme: MarkdownEditorTheme? = nil,
            configuration: MarkdownTableCellConfiguration = .init()
        ) -> NSAttributedString {
            MarkdownTableCellTextCache.text(
                for: content,
                isHeader: isHeader,
                alignment: alignment,
                theme: configuration.theme ?? theme ?? basic,
                configuration: configuration
            ) {
                projections += 1
                return NSAttributedString(string: "\(projections)")
            }
        }

        let first = text(content)
        XCTAssertTrue(text(content) === first, "Unchanged cells reuse their projected text")
        XCTAssertEqual(projections, 1)
        XCTAssertFalse(text(content, isHeader: true) === first)
        XCTAssertFalse(text(content, alignment: .center) === first)
        XCTAssertEqual(projections, 3)
        #if canImport(UIKit)
            let largerFont = UIFont.systemFont(ofSize: 40)
        #elseif os(macOS)
            let largerFont = NSFont.systemFont(ofSize: 40)
        #endif
        let larger = MarkdownEditorTheme(
            bodyAttributes: [.font: largerFont], headingAttributes: [:], codeAttributes: [:],
            sourceAttributes: [:], linkAttributes: [:], objectPlaceholderAttributes: [:]
        )
        XCTAssertFalse(text(content, theme: larger) === first, "Text in another body font, such as a larger text size, is projected again")
        XCTAssertEqual(projections, 4)
        let themed = text(content, configuration: .init(theme: basic))
        XCTAssertFalse(themed === first, "Text projected under another theme is never reused")
        XCTAssertTrue(text(content, configuration: .init(theme: basic)) === themed)
        XCTAssertFalse(text(content, configuration: .init(theme: .basic)) === themed, "Themes are told apart by identity")
        XCTAssertFalse(text(content, configuration: .init(theme: basic, baseURL: URL(string: "https://example.com/"))) === themed)
        XCTAssertFalse(text(content, configuration: .init(theme: basic, imageProvider: provider)) === themed)
        XCTAssertEqual(projections, 8)

        for index in 0 ..< MarkdownTableCellTextCache.capacity {
            _ = text([.text("\(content) \(index)")])
        }
        XCTAssertFalse(text(content) === first, "A full cache starts over")
    }

    func testTableDifferenceFindsOneChangedCellRowOrColumn() {
        let table = makeTable()
        func difference(_ mutate: (MarkdownTableController) -> Void) -> MarkdownTablePresentationChange {
            let controller = MarkdownTableController(table: table)
            mutate(controller)
            return .difference(from: table, to: controller.table)
        }
        let cell = MarkdownTableCellPosition(section: .body(row: 0), column: 1)

        XCTAssertEqual(difference { $0.updateCell(at: cell, source: "changed") }, .cell(cell))
        XCTAssertEqual(difference { $0.insertRow(at: 0) }, .insertedRow(0))
        XCTAssertEqual(difference { $0.appendRow() }, .insertedRow(1))
        XCTAssertEqual(difference { $0.deleteRow(at: 0) }, .removedRow(0))
        XCTAssertEqual(difference { $0.insertColumn(at: 1, alignment: .center) }, .insertedColumn(1))
        XCTAssertEqual(difference { $0.deleteColumn(at: 0) }, .removedColumn(0))
        XCTAssertEqual(difference {
            $0.updateCell(at: cell, source: "changed")
            $0.updateCell(at: .init(section: .header, column: 0), source: "changed")
        }, .reload)
        XCTAssertEqual(difference { $0.setAlignment(.center, forColumn: 0) }, .reload)
        XCTAssertEqual(difference { $0.moveColumn(from: 0, to: 1) }, .reload)
        XCTAssertEqual(difference {
            $0.appendRow()
            $0.updateCell(at: cell, source: "changed")
        }, .reload)

        var ragged = table
        ragged.rows[0].cells.removeLast()
        XCTAssertEqual(MarkdownTablePresentationChange.difference(from: table, to: ragged), .reload)
    }

    func testGridUpdatesChangedCellsRowsAndColumnsInPlace() throws {
        let attachment = MarkdownTableAttachment(table: sizingTable())
        let controller = attachment.controller
        let grid = try makeGrid(for: attachment)
        var previousCells = gridCells(in: grid).joined().map(ObjectIdentifier.init)

        func assertUpdate(
            reusing reusedCount: Int,
            file: StaticString = #filePath,
            line: UInt = #line,
            _ change: () -> Void
        ) throws {
            change()
            let cells = gridCells(in: grid).joined().map(ObjectIdentifier.init)
            XCTAssertEqual(Set(cells).intersection(previousCells).count, reusedCount, "Kept cells keep their views", file: file, line: line)
            let rebuilt = try makeGrid(for: MarkdownTableAttachment(table: controller.table))
            XCTAssertEqual(gridDescription(grid), gridDescription(rebuilt), "An updated grid matches a new one", file: file, line: line)
            XCTAssertEqual(gridText(in: grid), gridText(in: rebuilt), file: file, line: line)
            previousCells = cells
        }

        try assertUpdate(reusing: 4) {
            controller.updateCell(at: .init(section: .body(row: 0), column: 0), source: "A wider **body** cell")
        }
        controller.updateSelection(at: .init(section: .body(row: 0), column: 1), range: NSRange(location: 1, length: 0))
        try assertUpdate(reusing: 4) { controller.insertRow(at: 0) }
        XCTAssertEqual(controller.activeSelection?.position, .init(section: .body(row: 1), column: 1), "Selection follows its moved cell")
        try assertUpdate(reusing: 6) { controller.appendRow() }
        try assertUpdate(reusing: 6) { controller.deleteRow(at: 0) }
        try assertUpdate(reusing: 6) { controller.insertColumn(at: 1, alignment: .center) }
        XCTAssertEqual(controller.activeSelection?.position, .init(section: .body(row: 0), column: 2))
        try assertUpdate(reusing: 6) { controller.deleteColumn(at: 0) }
        try assertUpdate(reusing: 6) {
            controller.updateCell(at: .init(section: .header, column: 1), source: "Short")
        }
        try assertUpdate(reusing: 0) { controller.moveRow(from: 0, to: 1) }
    }

    func testGridIsReusedInItsLayoutAndReleasedWithItsAttachment() throws {
        let textLayoutManager = NSTextLayoutManager()
        let textContainer = NSTextContainer(size: CGSize(width: 260, height: 1000))
        textLayoutManager.textContainer = textContainer
        weak var controller: MarkdownTableController?
        weak var grid: AnyObject?
        weak var cell: AnyObject?
        try autoreleasepool {
            let attachment = MarkdownTableAttachment(table: makeTable())
            func loadGrid() throws -> AnyObject {
                let provider = try XCTUnwrap(attachment.viewProvider(
                    for: nil,
                    location: NSTextContentStorage().documentRange.location,
                    textContainer: textContainer
                ))
                return try XCTUnwrap(provider.view)
            }
            let loaded = try loadGrid()
            XCTAssertTrue(try loadGrid() === loaded, "The same attachment keeps its grid in the same layout")
            controller = attachment.controller
            grid = loaded
            cell = gridCells(in: try XCTUnwrap(loaded as? PlatformView)).first?.first
        }
        // A table deleted from the document, or dropped with a replaced document, releases its attachment.
        XCTAssertNil(controller, "A table's controller is released with its attachment")
        XCTAssertNil(grid, "A table's grid is released with its attachment")
        // AppKit's deferred main-queue work holds new text views until the queue drains.
        let deadline = Date(timeIntervalSinceNow: 2)
        while cell != nil, Date() < deadline {
            autoreleasepool { _ = RunLoop.current.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05)) }
        }
        XCTAssertNil(cell, "A table's cell views are released with its attachment")
    }

    func testCellsUseTheEditorThemeAndFollowItsChanges() throws {
        let editor = MarkdownTextView(usingTextLayoutManager: true)
        editor.editorTheme = cellTheme(fontName: "Courier", size: 19, color: .systemRed)
        editor.document = MarkdownDocument(markdown: "| A | B |\n| - | - |\n| a | b |")
        let window = show(editor)
        defer { hide(window) }
        func bodyCellAttributes() throws -> (font: PlatformFont, color: PlatformColor) {
            layout(editor)
            let text = try XCTUnwrap(cellText("Table row 1, column 2", in: editor))
            XCTAssertEqual(text.string, "b")
            return try (
                XCTUnwrap(text.attribute(.font, at: 0, effectiveRange: nil) as? PlatformFont),
                XCTUnwrap(text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? PlatformColor)
            )
        }
        let themed = try bodyCellAttributes()
        XCTAssertEqual(themed.font.familyName, "Courier")
        XCTAssertEqual(themed.font.pointSize, 19)
        XCTAssertEqual(themed.color, .systemRed)
        let grid = try XCTUnwrap(tableGrids(in: editor).first)

        editor.editorTheme = cellTheme(fontName: "Georgia", size: 23, color: .systemGreen)
        let switched = try bodyCellAttributes()
        XCTAssertEqual(switched.font.familyName, "Georgia")
        XCTAssertEqual(switched.font.pointSize, 23)
        XCTAssertEqual(switched.color, .systemGreen)
        XCTAssertTrue(tableGrids(in: editor).first === grid, "A theme change re-renders the cells of the kept grid")
    }

    func testOneUndoAndRedoRevertAndReapplyTypingInACell() throws {
        let editor = MarkdownTextView(usingTextLayoutManager: true)
        let original = MarkdownDocument(markdown: "| A | B |\n| - | - |\n| a | b |")
        editor.document = original
        let window = show(editor)
        defer { hide(window) }
        layout(editor)
        let undoManager = try XCTUnwrap(editor.undoManager)
        while undoManager.groupingLevel > 0 {
            undoManager.endUndoGrouping()
        }
        undoManager.removeAllActions()
        let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
        focus(cell, selecting: NSRange(location: 1, length: 0))
        // Undo groups changes by run loop event, so each character is typed in its own event.
        for character in " word" {
            RunLoop.current.run(until: Date())
            typeText(String(character), into: cell)
        }
        RunLoop.current.run(until: Date())
        let typed = editor.document
        XCTAssertEqual(typed, MarkdownDocument(markdown: "| A | B |\n| - | - |\n| a word | b |"))

        undoManager.undo()
        layout(editor)
        XCTAssertEqual(editor.document, original)
        XCTAssertEqual(cellText("Table row 1, column 1", in: editor)?.string, "a")
        XCTAssertFalse(undoManager.canUndo, "Typing in a cell records one undo step")

        undoManager.redo()
        layout(editor)
        XCTAssertEqual(editor.document, typed)
        XCTAssertEqual(cellText("Table row 1, column 1", in: editor)?.string, "a word")
        XCTAssertFalse(undoManager.canRedo)
    }

    func testATableCommandKeepsEarlierUndoSteps() throws {
        for command in [MarkdownEditorCommand.insertTableRow, .setTableColumnAlignment(.right), .toggleInline(.strong)] {
            let editor = MarkdownTextView(usingTextLayoutManager: true)
            let original = MarkdownDocument(markdown: "| A | B |\n| - | - |\n| a | b |")
            editor.document = original
            let window = show(editor)
            defer { hide(window) }
            layout(editor)
            let undoManager = try XCTUnwrap(editor.undoManager)
            focus(try XCTUnwrap(cellView("Table row 1, column 1", in: editor)), selecting: NSRange(location: 1, length: 0))
            typeText("x", into: try XCTUnwrap(cellView("Table row 1, column 1", in: editor)))
            RunLoop.current.run(until: Date())
            let typed = editor.document
            focus(try XCTUnwrap(cellView("Table row 1, column 1", in: editor)), selecting: NSRange(location: 0, length: 2))
            editor.perform(command)
            RunLoop.current.run(until: Date())
            layout(editor)
            XCTAssertNotEqual(editor.document, typed, "\(command)")

            undoManager.undo()
            layout(editor)
            XCTAssertEqual(editor.document, typed, "\(command)")
            XCTAssertTrue(undoManager.canUndo, "\(command)")
            undoManager.undo()
            layout(editor)
            XCTAssertEqual(editor.document, original, "\(command)")
        }
    }

    func testBodyTextAndCellsShareOneUndoHistory() throws {
        let editor = MarkdownTextView(usingTextLayoutManager: true)
        editor.document = MarkdownDocument(markdown: "text\n\n| A | B |\n| - | - |\n| a | b |")
        let original = editor.document
        let window = show(editor)
        defer { hide(window) }
        layout(editor)
        makeFirstResponder(editor)
        editor.selectedRange = NSRange(location: 4, length: 0)
        #if os(macOS)
            editor.insertText("x", replacementRange: editor.selectedRange)
        #else
            editor.insertText("x")
        #endif
        RunLoop.current.run(until: Date())
        let typed = editor.document
        let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
        focus(cell, selecting: NSRange(location: 1, length: 0))
        typeText("y", into: cell)
        RunLoop.current.run(until: Date())

        // The system undoes through the undo manager of the first responder.
        #if os(macOS)
            let undoManager = try XCTUnwrap(editor.undoManager)
        #else
            let undoManager = try XCTUnwrap(cell.undoManager)
            XCTAssertTrue(undoManager === editor.undoManager)
        #endif
        undoManager.undo()
        XCTAssertEqual(editor.document, typed)
        undoManager.undo()
        XCTAssertEqual(editor.document, original)
        XCTAssertFalse(undoManager.canUndo)
    }

    func testUndoingAndRedoingATextEditFromACellMovesTheKeyboardToTheText() throws {
        // The table is redrawn after an edit right above it, but not after one further away.
        for (name, markdown) in [
            ("right above", "text\n\n| A |\n| - |\n| a |"),
            ("further above", "text\n\nbetween\n\nmore\n\n| A |\n| - |\n| a |"),
            ("below", "| A |\n| - |\n| a |\n\ntext")
        ] {
            let editor = MarkdownTextView(usingTextLayoutManager: true)
            editor.document = MarkdownDocument(markdown: markdown)
            let original = editor.document
            let window = show(editor)
            defer { hide(window) }
            layout(editor)
            let undoManager = try XCTUnwrap(editor.undoManager)
            makeFirstResponder(editor)
            #if os(macOS)
                let text = editor.string as NSString
            #else
                let text = editor.text as NSString
            #endif
            let end = NSMaxRange(text.range(of: "text"))
            editor.selectedRange = NSRange(location: end, length: 0)
            editor.type("x")
            RunLoop.current.run(until: Date())
            let typed = editor.document

            for (step, act, expected, caret) in [
                ("undo", { undoManager.undo() }, original, end),
                ("redo", { undoManager.redo() }, typed, end + 1)
            ] as [(String, () -> Void, MarkdownDocument, Int)] {
                let message = "\(name), \(step)"
                let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
                focus(cell, selecting: NSRange(location: 1, length: 0))
                XCTAssertTrue(editor.canPerform(.insertTableRow), message)

                act()
                layout(editor)
                RunLoop.current.run(until: Date())

                XCTAssertEqual(editor.document, expected, message)
                XCTAssertTrue(isFirstResponder(editor), message)
                XCTAssertEqual(editor.selectedRange, NSRange(location: caret, length: 0), message)
                XCTAssertFalse(editor.canPerform(.insertTableRow), message)
            }
            editor.type("y")
            XCTAssertTrue(editor.document.blocks.contains(.paragraph([.text("textxy")])), name)
        }
    }

    #if os(macOS)
        func testUndoingATextEditWhileACellHasFocusKeepsTheKeyboardInTheEditor() throws {
            let editor = MarkdownTextView(usingTextLayoutManager: true)
            editor.document = MarkdownDocument(markdown: "text\n\n| A |\n| - |\n| a |")
            let original = editor.document
            let window = show(editor)
            defer { hide(window) }
            layout(editor)
            makeFirstResponder(editor)
            editor.selectedRange = NSRange(location: 4, length: 0)
            editor.insertText("x", replacementRange: editor.selectedRange)
            RunLoop.current.run(until: Date())
            let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
            focus(cell, selecting: NSRange(location: 1, length: 0))
            XCTAssertTrue(editor.canPerform(.insertTableRow))

            try XCTUnwrap(editor.undoManager).undo()
            layout(editor)

            XCTAssertEqual(editor.document, original)
            let responder = try XCTUnwrap(window.firstResponder as? NSTextView, "\(String(describing: window.firstResponder))")
            responder.insertText("y", replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertNotEqual(editor.document, original)
        }
    #endif

    func testUndoingATableFromItsCellMovesTheKeyboardToTheText() throws {
        let editor = MarkdownTextView(usingTextLayoutManager: true)
        editor.document = MarkdownDocument(markdown: "text")
        let original = editor.document
        let window = show(editor)
        defer { hide(window) }
        makeFirstResponder(editor)
        editor.selectedRange = NSRange(location: 4, length: 0)
        editor.perform(.insertTable(columns: 1, bodyRows: 1))
        layout(editor)
        RunLoop.current.run(until: Date())
        XCTAssertTrue(isFirstResponder(try XCTUnwrap(cellView("Table header, column 1", in: editor))))

        try XCTUnwrap(editor.undoManager).undo()
        layout(editor)

        XCTAssertEqual(editor.document, original)
        XCTAssertTrue(isFirstResponder(editor))
        editor.type("x")
        XCTAssertEqual(editor.document, MarkdownDocument(markdown: "textx"))
    }

    func testTypingInACellAfterAnExternalChangeIsItsOwnUndoStep() throws {
        let editor = MarkdownTextView(usingTextLayoutManager: true)
        editor.document = MarkdownDocument(markdown: "| A | B |\n| - | - |\n| a | b |")
        let window = show(editor)
        defer { hide(window) }
        layout(editor)
        let undoManager = try XCTUnwrap(editor.undoManager)
        focus(try XCTUnwrap(cellView("Table row 1, column 1", in: editor)), selecting: NSRange(location: 1, length: 0))
        typeText("1", into: try XCTUnwrap(cellView("Table row 1, column 1", in: editor)))
        RunLoop.current.run(until: Date())

        let external = MarkdownDocument(markdown: "| A | B |\n| - | - |\n| a1 | b |\n\nexternal")
        editor.document = external
        layout(editor)
        XCTAssertFalse(undoManager.canUndo)
        typeText("2", into: try XCTUnwrap(cellView("Table row 1, column 1", in: editor)))
        RunLoop.current.run(until: Date())
        XCTAssertNotEqual(editor.document, external)

        undoManager.undo()
        XCTAssertEqual(editor.document, external)
    }

    func testTypingInACellAfterTheHostClearsTheHistoryCanBeUndone() throws {
        let editor = MarkdownTextView(usingTextLayoutManager: true)
        editor.document = MarkdownDocument(markdown: "| A | B |\n| - | - |\n| a | b |")
        let window = show(editor)
        defer { hide(window) }
        layout(editor)
        let undoManager = try XCTUnwrap(editor.undoManager)
        let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
        focus(cell, selecting: NSRange(location: 1, length: 0))
        typeText("1", into: cell)
        RunLoop.current.run(until: Date())
        let typed = editor.document

        undoManager.removeAllActions()
        typeText("2", into: cell)
        RunLoop.current.run(until: Date())
        XCTAssertNotEqual(editor.document, typed)

        XCTAssertTrue(undoManager.canUndo)
        undoManager.undo()
        XCTAssertEqual(editor.document, typed)
    }

    func testTypingNextToALinkInACell() throws {
        let cases: [(source: String, location: Int, expected: String)] = [
            ("[ab](/u) c", 0, "xy[ab](/u) c"),
            ("[ab](/u) c", 1, "[axyb](/u) c"),
            ("[ab](/u) c", 2, "[ab](/u)xy c"),
            ("z[ab](/u)", 1, "zxy[ab](/u)"),
            ("z[ab](/u)", 3, "z[ab](/u)xy"),
            ("[a<br />b](/u) c [](/v)", 5, "[a<br />b](/u) cxy [](/v)")
        ]
        for (source, location, expected) in cases {
            for (table, label) in [("| \(source) |\n| - |\n| z |", "Table header, column 1"), ("| z |\n| - |\n| \(source) |", "Table row 1, column 1")] {
                let editor = MarkdownTextView(usingTextLayoutManager: true)
                editor.document = MarkdownDocument(markdown: table)
                let window = show(editor)
                defer { hide(window) }
                layout(editor)
                let cell = try XCTUnwrap(cellView(label, in: editor))
                focus(cell, selecting: NSRange(location: location, length: 0))
                typeText("x", into: cell)
                typeText("y", into: cell)
                XCTAssertEqual(editor.document, MarkdownDocument(markdown: table.replacingOccurrences(of: source, with: expected)), table)
            }
        }
    }

    func testTypingOverALinkInACellKeepsTheLink() throws {
        let editor = MarkdownTextView(usingTextLayoutManager: true)
        editor.document = MarkdownDocument(markdown: "| z |\n| - |\n| x[ab](/u)y |")
        let window = show(editor)
        defer { hide(window) }
        layout(editor)
        let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
        focus(cell, selecting: NSRange(location: 1, length: 2))
        typeText("c", into: cell)
        typeText("d", into: cell)
        XCTAssertEqual(editor.document, MarkdownDocument(markdown: "| z |\n| - |\n| x[cd](/u)y |"))
    }

    func testStylesThatNestTooDeeplyAreLeftOutOfACell() throws {
        let limit = MarkdownCMark.maximumNestingDepth / MarkdownCMark.quoteNestingLevels
        for (quotes, expected) in [(limit - 1, "**z** [l](https://example.invalid/a)"), (limit, "z l")] {
            let prefix = String(repeating: ">", count: quotes) + " "
            func table(_ cell: String) -> MarkdownDocument {
                MarkdownDocument(markdown: ["| a |", "| - |", "| \(cell) |"].map { prefix + $0 }.joined(separator: "\n"))
            }
            let editor = MarkdownTextView(usingTextLayoutManager: true)
            editor.document = table("b")
            let window = show(editor)
            defer { hide(window) }
            layout(editor)
            let controller = try XCTUnwrap(editor.editingSession.projection.index.units.first.flatMap(editor.editingSession.tableController))
            let position = MarkdownTableCellPosition(section: .body(row: 0), column: 0)
            controller.updateCell(at: position, source: "**z** [l](https://example.invalid/a)")
            XCTAssertEqual(controller.source(at: position), expected)
            XCTAssertEqual(editor.document, table(expected))
            XCTAssertEqual(MarkdownDocument(markdown: editor.document.markdown), editor.document)

            layout(editor)
            let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
            focus(cell, selecting: NSRange(location: 3, length: 0))
            editor.perform(.setLink(destination: "https://example.invalid/b", title: nil))
            typeText("c", into: cell)
            XCTAssertEqual(editor.document.markdown.contains("[c](https://example.invalid/b)"), quotes < limit)
            XCTAssertEqual(editor.document.markdown, MarkdownDocument(markdown: editor.document.markdown).markdown)
            let link = cellText("Table row 1, column 1", in: editor).flatMap { MarkdownEditorLink($0.attributes(at: 3, effectiveRange: nil)) }
            XCTAssertEqual(link?.destination, quotes < limit ? "https://example.invalid/b" : nil)
        }
    }

    func testLinkSetAtTheCaretInACellCoversEverythingTypedNext() throws {
        let editor = MarkdownTextView(usingTextLayoutManager: true)
        editor.document = MarkdownDocument(markdown: "| z |\n| - |\n| a |")
        let window = show(editor)
        defer { hide(window) }
        layout(editor)
        let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
        focus(cell, selecting: NSRange(location: 1, length: 0))
        editor.perform(.setLink(destination: "/u", title: nil))
        "bcd".forEach { typeText(String($0), into: cell) }
        XCTAssertEqual(editor.document, MarkdownDocument(markdown: "| z |\n| - |\n| a[bcd](/u) |"))

        focus(cell, selecting: NSRange(location: 0, length: 0))
        focus(cell, selecting: NSRange(location: 4, length: 0))
        typeText("e", into: cell)
        XCTAssertEqual(editor.document, MarkdownDocument(markdown: "| z |\n| - |\n| a[bcd](/u)e |"))
    }

    func testUndoingTextTypedInACellKeepsTheLinkSetAtItsCaret() throws {
        for (location, expected) in [(0, "[de](/u)zw"), (1, "z[de](/u)w"), (2, "zw[de](/u)")] {
            for (label, table) in [("Table header, column 1", "| # |\n| - |\n| a |"), ("Table row 1, column 1", "| a |\n| - |\n| # |")] {
                try closingWindows {
                    let source = MarkdownDocument(markdown: table.replacingOccurrences(of: "#", with: "zw"))
                    let editor = showEditor(source)
                    focus(try XCTUnwrap(cellView(label, in: editor)), selecting: NSRange(location: location, length: 0))
                    editor.perform(.setLink(destination: "/u", title: nil))
                    "bc".forEach { character in cellView(label, in: editor).map { typeText(String(character), into: $0) } }
                    RunLoop.current.run(until: Date())

                    try XCTUnwrap(editor.undoManager).undo()
                    layout(editor)
                    XCTAssertEqual(editor.document, source)
                    "de".forEach { character in cellView(label, in: editor).map { typeText(String(character), into: $0) } }
                    XCTAssertEqual(editor.document, MarkdownDocument(markdown: table.replacingOccurrences(of: "#", with: expected)), "\(label) \(location)")
                }
            }
        }
    }

    func testUndoAndRedoInACellRestoreItsSelection() throws {
        let cases: [(name: String, selection: NSRange, edit: @MainActor (CellTextView) -> Void, caret: Int)] = [
            ("typing", NSRange(location: 1, length: 0), { cell in "xy".forEach { cell.typeInCell(String($0)) } }, 3),
            ("typing over text", NSRange(location: 1, length: 2), { $0.typeInCell("xy") }, 3),
            ("deleting", NSRange(location: 1, length: 2), { $0.deleteInCell() }, 1),
            ("Backspace", NSRange(location: 2, length: 0), { $0.deleteInCell() }, 1),
            ("a composition", NSRange(location: 1, length: 0), { cell in
                cell.composeInCell("k")
                cell.composeInCell("ka")
                cell.unmarkText()
            }, 3)
        ]
        for (name, selection, edit, caret) in cases {
            for label in ["Table header, column 1", "Table row 1, column 1"] {
                try closingWindows {
                    let editor = showEditor("| abcd |\n| - |\n| abcd |")
                    let undoManager = try XCTUnwrap(editor.undoManager)
                    let cell = try XCTUnwrap(cellView(label, in: editor))
                    focus(cell, selecting: selection)
                    edit(cell)
                    RunLoop.current.run(until: Date())
                    let edited = editor.document

                    for pass in 1 ... 2 {
                        undoManager.undo()
                        layout(editor)
                        XCTAssertEqual(cellView(label, in: editor)?.selectedRange, selection, "undo \(pass) \(name) \(label)")
                        undoManager.redo()
                        layout(editor)
                        XCTAssertEqual(editor.document, edited, name)
                        XCTAssertEqual(cellView(label, in: editor)?.selectedRange, NSRange(location: caret, length: 0), "redo \(pass) \(name) \(label)")
                    }
                }
            }
        }
    }

    func testOpenLinkInACellFollowsTheRulesOfTheDocument() throws {
        let link = MarkdownEditorCommand.setLink(destination: "/u", title: nil)
        let relink = MarkdownEditorCommand.setLink(destination: "/v", title: nil)
        typealias Steps = @MainActor (_ editor: MarkdownTextView, _ cell: () throws -> CellTextView) throws -> Void
        let cases: [(name: String, content: String, steps: Steps, expected: String)] = [
            ("another link", "[abc](/w)", { editor, cell in
                try cell().selectedRange = NSRange(location: 1, length: 1)
                try cell().typeInCell("x")
                editor.perform(relink)
                try cell().typeInCell("y")
            }, "[axyc](/v)"),
            ("removed link", "[abc](/w)", { editor, cell in
                try cell().selectedRange = NSRange(location: 1, length: 1)
                try cell().typeInCell("x")
                editor.perform(.removeLink)
                try cell().typeInCell("y")
            }, "axyc"),
            ("theme change", "a", { editor, cell in
                editor.perform(link)
                try cell().typeInCell("b")
                editor.editorTheme = .docC
                try cell().typeInCell("c")
            }, "a[bc](/u)"),
            ("removed after Undo and a theme change", "a", { editor, cell in
                editor.perform(link)
                try cell().typeInCell("b")
                RunLoop.current.run(until: Date())
                try XCTUnwrap(editor.undoManager).undo()
                editor.editorTheme = .docC
                XCTAssertTrue(editor.canPerform(.removeLink))
                editor.perform(.removeLink)
                try cell().typeInCell("c")
            }, "ac"),
            ("composition", "a", { editor, cell in
                editor.perform(link)
                try cell().composeInCell("\u{306B}")
                try cell().unmarkText()
                try cell().typeInCell("c")
            }, "a[\u{306B}c](/u)"),
            ("typing over a link", "[a](/w)", { _, cell in
                try cell().selectedRange = NSRange(location: 0, length: 1)
                try cell().typeInCell("b")
                try cell().typeInCell("c")
            }, "[bc](/w)"),
            ("composing over a link", "[a](/w)", { _, cell in
                try cell().selectedRange = NSRange(location: 0, length: 1)
                try cell().composeInCell("\u{306B}")
                try cell().unmarkText()
                try cell().typeInCell("c")
            }, "[\u{306B}c](/w)"),
            ("pasting over a link", "[a](/w)", { _, cell in
                try cell().selectedRange = NSRange(location: 0, length: 1)
                try self.paste(MarkdownClipboardPayload(markdown: "**b**", plainText: "b"), into: cell())
                try cell().typeInCell("c")
            }, "**bc**"),
            ("pasting where a link was set", "a", { editor, cell in
                editor.perform(link)
                try self.paste(MarkdownClipboardPayload(markdown: "b", plainText: "b"), into: cell())
                try cell().typeInCell("c")
            }, "abc")
        ]
        for (name, content, steps, expected) in cases {
            for (label, table) in [("Table header, column 1", "| # |\n| - |\n| z |"), ("Table row 1, column 1", "| z |\n| - |\n| # |")] {
                try closingWindows {
                    let editor = showEditor(table.replacingOccurrences(of: "#", with: content))
                    let cell = {
                        self.layout(editor)
                        return try XCTUnwrap(self.cellView(label, in: editor))
                    }
                    focus(try cell(), selecting: NSRange(location: 1, length: 0))
                    try steps(editor, cell)
                    XCTAssertEqual(editor.document, MarkdownDocument(markdown: table.replacingOccurrences(of: "#", with: expected)), "\(name), \(label)")
                }
            }
        }
    }

    func testTextWithALinkSetInAHeaderCellIsBold() throws {
        for composes in [false, true] {
            try closingWindows {
                let editor = showEditor("| a |\n| - |\n| z |")
                let cell = try XCTUnwrap(cellView("Table header, column 1", in: editor))
                focus(cell, selecting: NSRange(location: 1, length: 0))
                editor.perform(.setLink(destination: "/u", title: nil))
                if composes {
                    cell.composeInCell("bc")
                } else {
                    cell.typeInCell("b")
                    cell.typeInCell("c")
                }
                let text = try XCTUnwrap(cell.cellStorage)
                let fonts = (0 ..< 3).map { text.attribute(.font, at: $0, effectiveRange: nil) as? NSObject }
                XCTAssertEqual(text.string, "abc")
                XCTAssertEqual(fonts, Array(repeating: fonts[0], count: 3), "\(composes)")
                cell.unmarkText()
            }
        }
    }

    func testImagesInCellsLoadThroughTheEditorProviderAndBaseURL() throws {
        let provider = RecordingImageProvider()
        let editor = MarkdownTextView(usingTextLayoutManager: true)
        editor.imageProvider = provider
        editor.baseURL = URL(string: "https://example.com/docs/")
        editor.document = MarkdownDocument(markdown: "| Image |\n| - |\n| ![chart](images/chart.png) |")
        let window = show(editor)
        defer { hide(window) }
        layout(editor)
        waitForLoadedImage(in: editor)
        XCTAssertEqual(provider.requests, [try XCTUnwrap(URL(string: "https://example.com/docs/images/chart.png"))], "The image is requested once")
        XCTAssertEqual(loadedImageCount(in: editor), 1, "The cell shows the loaded image")
    }

    func testCellImageIsRequestedOnceAfterAGridReloadAndEditingAnotherCell() throws {
        let provider = RecordingImageProvider()
        let editor = MarkdownTextView(usingTextLayoutManager: true)
        editor.imageProvider = provider
        editor.document = MarkdownDocument(markdown: "| Image | Text |\n| - | - |\n| ![chart](https://example.com/chart.png) | a |")
        let window = show(editor)
        defer { hide(window) }
        waitForLoadedImage(in: editor)
        let requests = [try XCTUnwrap(URL(string: "https://example.com/chart.png"))]
        XCTAssertEqual(provider.requests, requests)

        // A column alignment change renders every cell of the grid again.
        focus(try XCTUnwrap(cellView("Table row 1, column 2", in: editor)), selecting: NSRange(location: 1, length: 0))
        editor.perform(.setTableColumnAlignment(.center))
        XCTAssertEqual(editor.document, MarkdownDocument(markdown: "| Image | Text |\n| - | :-: |\n| ![chart](https://example.com/chart.png) | a |"))
        settle(editor)
        XCTAssertEqual(provider.requests, requests, "Grid reload")
        XCTAssertEqual(loadedImageCount(in: editor), 1)

        let other = try XCTUnwrap(cellView("Table row 1, column 2", in: editor))
        focus(other, selecting: NSRange(location: 1, length: 0))
        typeText("b", into: other)
        XCTAssertEqual(editor.document, MarkdownDocument(markdown: "| Image | Text |\n| - | :-: |\n| ![chart](https://example.com/chart.png) | ab |"))
        settle(editor)
        XCTAssertEqual(provider.requests, requests, "Editing another cell")
        XCTAssertEqual(loadedImageCount(in: editor), 1)
    }

    func testCellImageIsRequestedOnceAfterTypingInItsCell() throws {
        let provider = RecordingImageProvider()
        let editor = MarkdownTextView(usingTextLayoutManager: true)
        editor.imageProvider = provider
        editor.document = MarkdownDocument(markdown: "| Image |\n| - |\n| ![chart](https://example.com/chart.png) |")
        let window = show(editor)
        defer { hide(window) }
        waitForLoadedImage(in: editor)

        let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
        focus(cell, selecting: NSRange(location: 1, length: 0))
        for character in " big" {
            typeText(String(character), into: cell)
            settle(editor)
        }
        XCTAssertEqual(editor.document, MarkdownDocument(markdown: "| Image |\n| - |\n| ![chart](https://example.com/chart.png) big |"))
        XCTAssertEqual(provider.requests, [try XCTUnwrap(URL(string: "https://example.com/chart.png"))])
        XCTAssertEqual(loadedImageCount(in: editor), 1)
    }

    func testBlockedImagesInCellsAreNeverRequested() throws {
        let provider = RecordingImageProvider()
        let editor = MarkdownTextView(usingTextLayoutManager: true)
        editor.imageProvider = provider
        editor.editingSession.imageLoadingPolicy = .allowing(schemes: ["https"], hosts: ["images.example.com"])
        editor.document = MarkdownDocument(markdown: """
        | Allowed | Blocked |
        | - | - |
        | ![allowed](https://images.example.com/a.png) | ![tracker](https://tracker.example.net/pixel.gif) |
        """)
        let window = show(editor)
        defer { hide(window) }
        layout(editor)
        // Waiting gives a blocked request the same chance to start as the allowed one.
        waitForLoadedImage(in: editor)
        XCTAssertEqual(provider.requests, [try XCTUnwrap(URL(string: "https://images.example.com/a.png"))])
        XCTAssertEqual(loadedImageCount(in: editor), 1, "The blocked image keeps showing its alt text")
    }

    func testFocusLeavingTheEditorEndsTheCellSelection() throws {
        let editor = MarkdownTextView(usingTextLayoutManager: true)
        let original = MarkdownDocument(markdown: "Before\n\n| A | B |\n| - | - |\n| a | b |")
        editor.document = original
        let (window, other) = showBesideOtherTextView(editor)
        defer { hide(window) }
        layout(editor)
        let controller = try XCTUnwrap(tableAttachments(in: editor).first).controller
        var reported: [MarkdownTableCellSelection?] = []
        let reportToEditor = controller.onSelectionChange
        controller.onSelectionChange = { selection in
            reported.append(selection)
            reportToEditor?(selection)
        }
        let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
        focus(cell, selecting: NSRange(location: 1, length: 0))
        XCTAssertNotNil(controller.activeSelection)
        XCTAssertTrue(editor.editingSession.hasActiveTableSelection)

        makeFirstResponder(other)
        XCTAssertEqual(reported.last, .some(nil), "Leaving the cell reports no selection")
        XCTAssertNil(controller.activeSelection)
        XCTAssertFalse(editor.editingSession.hasActiveTableSelection)

        // A command after focus left applies to the editor's text, and undoing it leaves the cell unfocused.
        editor.selectedRange = NSRange(location: 0, length: 6)
        editor.perform(.toggleInline(.strong))
        XCTAssertEqual(editor.document, MarkdownDocument(markdown: "**Before**\n\n| A | B |\n| - | - |\n| a | b |"))
        try XCTUnwrap(editor.undoManager).undo()
        layout(editor)
        XCTAssertEqual(editor.document, original)
        XCTAssertFalse(editor.editingSession.hasActiveTableSelection)
        XCTAssertNil(try XCTUnwrap(tableAttachments(in: editor).first).controller.activeSelection)
        XCTAssertFalse(isFirstResponder(try XCTUnwrap(cellView("Table row 1, column 1", in: editor))), "Undo does not focus the cell")
    }

    func testAnotherTableEndingItsSelectionKeepsTheFocusedCellSelection() throws {
        let editor = MarkdownTextView(usingTextLayoutManager: true)
        editor.document = MarkdownDocument(markdown: "| A |\n| - |\n| a |\n\nBetween\n\n| B |\n| - |\n| b |")
        let window = show(editor)
        defer { hide(window) }
        layout(editor)
        let tables = tableAttachments(in: editor)
        XCTAssertEqual(tables.count, 2)
        let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
        focus(cell, selecting: NSRange(location: 1, length: 0))
        let unfocused = try XCTUnwrap(tables.first { $0.controller.activeSelection == nil })
        XCTAssertTrue(editor.editingSession.hasActiveTableSelection)

        // A grid that is no longer the focused one, such as one a projection dropped, ends its selection late.
        unfocused.controller.onSelectionChange?(nil)

        XCTAssertTrue(editor.editingSession.hasActiveTableSelection)
    }

    func testTableCommandsAndUndoKeepTheFocusedCellSelection() throws {
        let editor = MarkdownTextView(usingTextLayoutManager: true)
        editor.document = MarkdownDocument(markdown: "| A | B |\n| - | - |\n| a | b |")
        let window = show(editor)
        defer { hide(window) }
        layout(editor)
        let undoManager = try XCTUnwrap(editor.undoManager)
        while undoManager.groupingLevel > 0 {
            undoManager.endUndoGrouping()
        }
        undoManager.removeAllActions()
        focus(try XCTUnwrap(cellView("Table row 1, column 2", in: editor)), selecting: NSRange(location: 1, length: 0))

        // The command's cell keeps focus, ending with its selection active.
        func assertSelection(inRow row: Int, _ name: String, file: StaticString = #filePath, line: UInt = #line) throws {
            layout(editor)
            RunLoop.current.run(until: Date())
            layout(editor)
            let position = MarkdownTableCellPosition(section: .body(row: row), column: 1)
            XCTAssertTrue(editor.editingSession.hasActiveTableSelection, name, file: file, line: line)
            let controller = try XCTUnwrap(tableAttachments(in: editor).first).controller
            XCTAssertEqual(controller.activeSelection?.position, position, name, file: file, line: line)
            let cell = try XCTUnwrap(cellView("Table row \(row + 1), column 2", in: editor))
            XCTAssertTrue(isFirstResponder(cell), name, file: file, line: line)
        }
        undoManager.beginUndoGrouping()
        editor.perform(.insertTableRow)
        undoManager.endUndoGrouping()
        XCTAssertEqual(editor.document, MarkdownDocument(markdown: "| A | B |\n| - | - |\n| a | b |\n|  |  |"))
        try assertSelection(inRow: 1, "insert row")
        undoManager.undo()
        try assertSelection(inRow: 0, "undo")
        undoManager.redo()
        try assertSelection(inRow: 1, "redo")
    }

    func testTabbingToAnotherCellEndsWithItsSelection() throws {
        let editor = MarkdownTextView(usingTextLayoutManager: true)
        editor.document = MarkdownDocument(markdown: "| A | B |\n| - | - |\n| a | b |")
        let window = show(editor)
        defer { hide(window) }
        layout(editor)
        let controller = try XCTUnwrap(tableAttachments(in: editor).first).controller
        focus(try XCTUnwrap(cellView("Table header, column 1", in: editor)), selecting: NSRange(location: 1, length: 0))

        pressTab(in: try XCTUnwrap(cellView("Table header, column 1", in: editor)))
        layout(editor)
        let next = MarkdownTableCellSelection(position: .init(section: .header, column: 1), range: NSRange(location: 0, length: 0))
        XCTAssertEqual(controller.activeSelection, next)
        XCTAssertTrue(editor.editingSession.hasActiveTableSelection)
        XCTAssertTrue(isFirstResponder(try XCTUnwrap(cellView("Table header, column 2", in: editor))))
    }

    func testFormattingAfterALineBreakInACellHitsTheSelectedWord() throws {
        let source = "| A |\n| - |\n| one<br />two three four [six](u) five |"
        let bold = MarkdownEditorCommand.toggleInline(.strong)
        let commands: [(MarkdownEditorCommand, String, String)] = [
            (bold, "five", "one<br />two three four [six](u) **five**"),
            (bold, "two", "one<br />**two** three four [six](u) five"),
            (bold, "one\ntwo", "**one<br />two** three four [six](u) five"),
            (.toggleInline(.emphasis), "three", "one<br />two *three* four [six](u) five"),
            (.toggleInline(.code), "one\ntwo", "`one`<br />`two` three four [six](u) five"),
            (.setLink(destination: "new", title: nil), "five", "one<br />two three four [six](u) [five](new)"),
            (.setLink(destination: "new", title: nil), "six", "one<br />two three four [six](new) five"),
            (.removeLink, "six", "one<br />two three four six five")
        ]
        for (command, word, expected) in commands {
            try closingWindows {
                let editor = showEditor(source)
                let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
                let range = (try XCTUnwrap(cellText("Table row 1, column 1", in: editor)?.string) as NSString).range(of: word)
                focus(cell, selecting: range)
                editor.perform(command)
                XCTAssertEqual(editor.document.markdown, MarkdownDocument(markdown: "| A |\n| - |\n| \(expected) |").markdown, "\(command) \(word)")
                XCTAssertEqual(editor.editingSession.activeTableSelection?.cell.range, range, "The same text stays selected")
                guard case .toggleInline = command else {
                    return
                }
                XCTAssertTrue(editor.editingSession.isActive(command), "\(command) \(word)")
                editor.perform(command)
                XCTAssertEqual(editor.document.markdown, MarkdownDocument(markdown: source).markdown, "\(command) \(word) again")
            }
        }
    }

    func testTableCommandsCanBeRepeatedWithoutMovingTheCaret() throws {
        let commands: [(MarkdownEditorCommand, String)] = [
            (.insertTableRow, "| A | B |\n| - | - |\n| x | b |\n| apple | b |\n| | |\n| | |"),
            (.insertTableColumn, "| A | | | B |\n| - | - | - | - |\n| x | | | b |\n| apple | | | b |"),
            (.deleteTableRow, "| A | B |\n| - | - |")
        ]
        for (command, expected) in commands {
            try closingWindows {
                let editor = showEditor("| A | B |\n| - | - |\n| x | b |\n| apple | b |")
                focus(try XCTUnwrap(cellView("Table row 2, column 1", in: editor)), selecting: NSRange(location: 5, length: 0))
                editor.perform(command)
                settle(editor)
                XCTAssertEqual(editor.editingSession.activeTableSelection?.cell.range, NSRange(location: 0, length: 0), "\(command)")
                XCTAssertTrue(editor.canPerform(command), "\(command)")
                XCTAssertTrue(editor.canPerform(.insertTableRow), "\(command)")
                editor.perform(command)
                XCTAssertEqual(editor.document, MarkdownDocument(markdown: expected), "\(command)")
            }
        }
    }

    func testTableCommandsStayAvailableAfterTheHostShortensTheFocusedCell() throws {
        let editor = showEditor("| A | B |\n| - | - |\n| apple | b |")
        focus(try XCTUnwrap(cellView("Table row 1, column 1", in: editor)), selecting: NSRange(location: 5, length: 0))
        editor.document = MarkdownDocument(markdown: "| A | B |\n| - | - |\n| a | b |")
        settle(editor)
        XCTAssertEqual(editor.editingSession.activeTableSelection?.cell.range, NSRange(location: 1, length: 0))
        XCTAssertTrue(editor.canPerform(.insertTableRow))
    }

    func testEditingALinkAtTheCaretInACell() throws {
        let source = "| A | B |\n| - | - |\n| a<br />[link](http://x.y) | b |"
        for (command, expected) in [
            (MarkdownEditorCommand.setLink(destination: "http://new", title: nil), "a<br />[link](http://new)"),
            (.removeLink, "a<br />link")
        ] {
            try closingWindows {
                let editor = showEditor(source)
                focus(try XCTUnwrap(cellView("Table row 1, column 1", in: editor)), selecting: NSRange(location: 4, length: 0))
                XCTAssertEqual(editor.editingSession.linkAtSelection?.destination, "http://x.y")
                XCTAssertTrue(editor.canPerform(command))
                editor.perform(command)
                XCTAssertEqual(editor.document.markdown, MarkdownDocument(markdown: "| A | B |\n| - | - |\n| \(expected) | b |").markdown)
                XCTAssertEqual(editor.editingSession.activeTableSelection?.cell.range, NSRange(location: 4, length: 0))
            }
        }
    }

    func testASelectedLinkInACellIsTheLinkToEdit() throws {
        let editor = showEditor("| A |\n| - |\n| go [link](http://x.y) on |")
        let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
        for (range, destination) in [
            (NSRange(location: 3, length: 4), "http://x.y"),
            (NSRange(location: 5, length: 0), "http://x.y"),
            (NSRange(location: 3, length: 0), nil),
            (NSRange(location: 7, length: 0), nil),
            (NSRange(location: 0, length: 5), nil)
        ] {
            focus(cell, selecting: range)
            XCTAssertEqual(editor.editingSession.linkAtSelection?.destination, destination, "\(range)")
        }
    }

    func testAStyleChosenAtTheCaretAppliesToEveryCharacterTypedNext() throws {
        let editor = showEditor("| A |\n| - |\n| a |")
        focus(try XCTUnwrap(cellView("Table row 1, column 1", in: editor)), selecting: NSRange(location: 1, length: 0))
        editor.perform(.toggleInline(.strong))
        for character in "bcd" {
            typeText(String(character), into: try XCTUnwrap(cellView("Table row 1, column 1", in: editor)))
        }
        XCTAssertEqual(editor.document, MarkdownDocument(blocks: [.table(MarkdownTable(
            alignments: [.none],
            header: .init(cells: [.init(content: [.text("A")])]),
            rows: [.init(cells: [.init(content: [.text("a"), .strong([.text("bcd")])])])]
        ))]))
    }

    func testRemovingALinkFromASelectionThatStartsBeforeIt() throws {
        let editor = showEditor("| A |\n| - |\n| go [link](http://x.y) |")
        focus(try XCTUnwrap(cellView("Table row 1, column 1", in: editor)), selecting: NSRange(location: 0, length: 7))
        XCTAssertTrue(editor.canPerform(.removeLink))
        editor.perform(.removeLink)
        XCTAssertEqual(editor.document, MarkdownDocument(markdown: "| A |\n| - |\n| go link |"))
    }

    func testTypingInACellMissingFromAnUnevenRow() throws {
        let editor = showEditor(unevenDocument())
        let cell = try XCTUnwrap(cellView("Table row 1, column 2", in: editor))
        focus(cell, selecting: NSRange(location: 0, length: 0))
        typeText("found", into: cell)
        XCTAssertEqual(cellText("Table row 1, column 2", in: editor)?.string, "found")
        XCTAssertEqual(editor.document.markdown, MarkdownDocument(markdown: "| A | B |\n| :- | :- |\n| a | found |").markdown)

        try XCTUnwrap(editor.undoManager).undo()
        layout(editor)
        XCTAssertEqual(editor.document, unevenDocument())
        XCTAssertEqual(cellText("Table row 1, column 2", in: editor)?.string, "")
    }

    func testTableCommandsWorkInAnUnevenTable() throws {
        for label in ["Table row 1, column 1", "Table row 1, column 2"] {
            try closingWindows {
                let editor = showEditor(unevenDocument())
                focus(try XCTUnwrap(cellView(label, in: editor)), selecting: NSRange(location: 0, length: 0))
                XCTAssertTrue(editor.canPerform(.insertTableRow), label)
                editor.perform(.insertTableRow)
                XCTAssertEqual(editor.document.markdown, MarkdownDocument(markdown: "| A | B |\n| :- | :- |\n| a | |\n| | |").markdown, label)
            }
        }
    }

    #if os(macOS)
        /// Performs key commands as the focused view gets them, and names the view that has focus afterwards.
        private func press(_ commands: Selector..., in editor: MarkdownTextView) -> String {
            for command in commands {
                editor.window?.firstResponder?.doCommand(by: command)
                layout(editor)
            }
            guard let view = editor.window?.firstResponder as? NSTextView else {
                return "nothing"
            }
            return view === editor ? "editor \(editor.selectedRange.location)" : "\(view.accessibilityLabel() ?? "") at \(view.selectedRange().location)"
        }

        func testArrowKeysMoveThroughATableAndLeaveItInBothDirections() {
            // The table is the character at 7, between "before" and "after".
            let editor = showEditor("before\n\n| A | B |\n| - | - |\n| a | b |\n\nafter")
            let original = editor.document
            makeFirstResponder(editor)
            editor.setSelectedRange(NSRange(location: 6, length: 0))
            let right = #selector(NSResponder.moveRight(_:)), left = #selector(NSResponder.moveLeft(_:))
            let up = #selector(NSResponder.moveUp(_:)), down = #selector(NSResponder.moveDown(_:))

            XCTAssertEqual(press(right, in: editor), "editor 7")
            XCTAssertEqual(press(right, in: editor), "Table header, column 1 at 0")
            XCTAssertEqual(press(right, right, in: editor), "Table header, column 2 at 0")
            XCTAssertEqual(press(right, right, in: editor), "Table row 1, column 1 at 0")
            XCTAssertEqual(press(right, right, right, in: editor), "Table row 1, column 2 at 1")
            XCTAssertEqual(press(right, in: editor), "editor 8")
            XCTAssertEqual(press(right, in: editor), "editor 9")

            XCTAssertEqual(press(left, left, in: editor), "Table row 1, column 2 at 1")
            XCTAssertEqual(press(left, left, in: editor), "Table row 1, column 1 at 1")
            XCTAssertEqual(press(left, left, left, left, left, in: editor), "Table header, column 1 at 0")
            XCTAssertEqual(press(left, in: editor), "editor 7")
            XCTAssertEqual(press(left, in: editor), "editor 6")

            XCTAssertEqual(press(down, in: editor), "Table header, column 1 at 0")
            XCTAssertEqual(press(down, in: editor), "Table row 1, column 1 at 0")
            XCTAssertEqual(press(down, in: editor), "editor 8")
            XCTAssertTrue(press(down, in: editor).hasPrefix("editor "))
            XCTAssertGreaterThanOrEqual(editor.selectedRange().location, 9)

            XCTAssertEqual(press(up, in: editor), "Table row 1, column 1 at 1")
            XCTAssertEqual(press(up, in: editor), "Table header, column 1 at 1")
            XCTAssertEqual(press(up, in: editor), "editor 7")
            XCTAssertTrue(press(up, in: editor).hasPrefix("editor "))
            XCTAssertLessThanOrEqual(editor.selectedRange().location, 6)
            XCTAssertEqual(editor.document, original)
            XCTAssertFalse(editor.editingSession.hasActiveTableSelection)
        }

        func testArrowKeysCrossNeighbouringTablesAtTheDocumentsEdges() throws {
            let editor = showEditor("| A |\n| - |\n| a |\n\n| B |\n| - |\n| b |")
            let original = editor.document
            focus(try XCTUnwrap(cellView("Table header, column 1", in: editor)), selecting: NSRange(location: 0, length: 0))
            let tables = tableAttachments(in: editor).map(\.controller)
            XCTAssertEqual(tables.count, 2)
            let right = #selector(NSResponder.moveRight(_:)), left = #selector(NSResponder.moveLeft(_:))
            let up = #selector(NSResponder.moveUp(_:)), down = #selector(NSResponder.moveDown(_:))

            XCTAssertEqual(press(up, in: editor), "editor 0")
            XCTAssertTrue(press(up, left, in: editor).hasPrefix("editor 0"))
            XCTAssertEqual(press(down, down, down, in: editor), "editor 1")
            XCTAssertEqual(press(down, in: editor), "Table header, column 1 at 0")
            XCTAssertNil(tables[0].activeSelection)
            XCTAssertNotNil(tables[1].activeSelection)
            XCTAssertEqual(press(down, down, in: editor), "editor 3")
            XCTAssertTrue(press(down, right, in: editor).hasPrefix("editor "))

            editor.setSelectedRange(NSRange(location: 3, length: 0))
            XCTAssertEqual(press(up, in: editor), "Table row 1, column 1 at 1")
            XCTAssertNotNil(tables[1].activeSelection)
            XCTAssertEqual(press(up, up, in: editor), "editor 2")
            XCTAssertEqual(press(up, in: editor), "Table row 1, column 1 at 1")
            XCTAssertNotNil(tables[0].activeSelection)
            XCTAssertNil(tables[1].activeSelection)
            XCTAssertEqual(editor.document, original)

            // Text typed beside a table starts a paragraph there, so nothing typed after leaving is lost.
            XCTAssertEqual(press(down, in: editor), "editor 1")
            editor.insertText("x", replacementRange: editor.selectedRange())
            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "| A |\n| - |\n| a |\n\nx\n\n| B |\n| - |\n| b |"))
        }

        func testUpBelowATableAtTheEndOfTheDocumentEntersItsLastRow() {
            let up = #selector(NSResponder.moveUp(_:)), end = #selector(NSResponder.moveToEndOfDocument(_:))
            for text in ["ab\n\n", ""] {
                closingWindows {
                    let editor = showEditor(text + "| A | B |\n| - | - |\n| a | b |")
                    makeFirstResponder(editor)
                    XCTAssertEqual(press(end, up, in: editor), "Table row 1, column 1 at 1", text)
                    XCTAssertEqual(press(up, up, in: editor), "editor \(text.isEmpty ? 0 : 3)", text)
                }
            }
        }

        func testArrowKeysKeepMovingInsideAMultilineCell() throws {
            let editor = showEditor("| A |\n| - |\n| one<br />two |\n| b |")
            focus(try XCTUnwrap(cellView("Table header, column 1", in: editor)), selecting: NSRange(location: 1, length: 0))
            let up = #selector(NSResponder.moveUp(_:)), down = #selector(NSResponder.moveDown(_:))
            XCTAssertEqual(press(down, in: editor), "Table row 1, column 1 at 0")
            XCTAssertEqual(press(down, in: editor), "Table row 1, column 1 at 4")
            XCTAssertEqual(press(down, in: editor), "Table row 2, column 1 at 0")
            XCTAssertEqual(press(up, in: editor), "Table row 1, column 1 at 7")
            XCTAssertEqual(press(up, in: editor), "Table row 1, column 1 at 3")
            XCTAssertEqual(press(up, in: editor), "Table header, column 1 at 1")
        }

        func testTheCaretOfALongTableStaysInView() throws {
            let editor = showInScrollView("before\n\n| A | B |\n| - | - |\n" + String(repeating: "| a | b |\n", count: 40) + "\nafter")
            func assertCaretIsVisible(_ message: String, sourceLine: UInt = #line) throws {
                layout(editor)
                let cell = try XCTUnwrap(editor.window?.firstResponder as? NSTextView)
                // Every cell has one line of text.
                let line = cell.convert(cell.bounds.insetBy(dx: 0, dy: cell.textContainerInset.height), to: editor)
                XCTAssertTrue(editor.visibleRect.contains(line), "\(message): \(line) in \(editor.visibleRect)", line: sourceLine)
            }
            focus(try XCTUnwrap(cellView("Table header, column 1", in: editor)), selecting: NSRange(location: 0, length: 0))
            for row in 1 ... 40 {
                XCTAssertEqual(press(#selector(NSResponder.moveDown(_:)), in: editor), "Table row \(row), column 1 at 0")
                try assertCaretIsVisible("Down to row \(row)")
            }
            XCTAssertEqual(press(#selector(NSResponder.insertTab(_:)), in: editor), "Table row 40, column 2 at 0")
            XCTAssertEqual(press(#selector(NSResponder.insertTab(_:)), in: editor), "Table row 41, column 1 at 0")
            try assertCaretIsVisible("A row added with Tab")
            editor.scroll(.zero)
            typeText("x", into: try XCTUnwrap(cellView("Table row 41, column 1", in: editor)))
            try assertCaretIsVisible("Typing in a cell that was scrolled away")
            for row in (1 ... 40).reversed() {
                _ = press(#selector(NSResponder.moveUp(_:)), in: editor)
                try assertCaretIsVisible("Up to row \(row)")
            }
        }

        func testTheCaretStaysInViewWhenACommandAddsRows() throws {
            let editor = showInScrollView("| A | B |\n| - | - |\n" + String(repeating: "| a | b |\n", count: 15) + "\nafter")
            focus(try XCTUnwrap(cellView("Table row 15, column 1", in: editor)), selecting: NSRange(location: 0, length: 0))
            for row in 16 ... 35 {
                editor.perform(.insertTableRow)
                layout(editor)
                let cell = try XCTUnwrap(editor.window?.firstResponder as? NSTextView)
                XCTAssertEqual(cell.accessibilityLabel(), "Table row \(row), column 1")
                let line = cell.convert(cell.bounds.insetBy(dx: 0, dy: cell.textContainerInset.height), to: editor)
                XCTAssertTrue(editor.visibleRect.contains(line), "Row \(row): \(line) in \(editor.visibleRect)")
            }
        }

        func testTextBelowATableMovesWhenTypingMakesTheTableHigher() throws {
            let editor = showEditor("before\n\n| A | B |\n| - | - |\n| a | b |\n\nafter")
            let length = editor.string.utf16.count
            focus(try XCTUnwrap(cellView("Table row 1, column 2", in: editor)), selecting: NSRange(location: 1, length: 0))
            for command in [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:))] {
                _ = press(command, in: editor)
                let grid = try XCTUnwrap(tableGrids(in: editor).first)
                let after = editor.firstRect(forCharacterRange: NSRange(location: length - 1, length: 1), actualRange: nil)
                let table = try XCTUnwrap(editor.window).convertToScreen(grid.convert(grid.bounds, to: nil))
                XCTAssertLessThanOrEqual(after.maxY, table.minY, "\(command)")
            }
        }

        func testCellsHiddenWhileTheirColumnGrowsAreLaidOutWhenTheyAppear() throws {
            let editor = showInScrollView("| A | B |\n| - | -: |\n" + String(repeating: "| a | b |\n", count: 40))
            let last = try XCTUnwrap(cellView("Table row 40, column 2", in: editor))
            let cell = try XCTUnwrap(cellView("Table row 1, column 2", in: editor))
            focus(cell, selecting: NSRange(location: 1, length: 0))
            typeText(" and more text", into: cell)
            layout(editor)
            XCTAssertEqual(last.frame.width, cell.frame.width)

            last.scrollToVisible(last.bounds)
            editor.window?.layoutIfNeeded()
            XCTAssertFalse(last.visibleRect.isEmpty)
            XCTAssertEqual(last.subviews.map(\.frame.width), last.subviews.map { _ in cell.frame.width }, "The views that show the text are as wide as the cell")
        }

        func testLeftAndRightArrowsFollowRightToLeftText() throws {
            let editor = showEditor("before\n\n| A | \u{5D0}\u{5D1} | C |\n| - | - | - |\n\nafter")
            focus(try XCTUnwrap(cellView("Table header, column 1", in: editor)), selecting: NSRange(location: 1, length: 0))
            let right = #selector(NSResponder.moveRight(_:)), left = #selector(NSResponder.moveLeft(_:))
            // The visual left edge of right-to-left text is its end.
            XCTAssertEqual(press(right, in: editor), "Table header, column 2 at 2")
            XCTAssertEqual(press(right, right, in: editor), "Table header, column 2 at 0")
            XCTAssertEqual(press(right, in: editor), "Table header, column 3 at 0")
            XCTAssertEqual(press(left, in: editor), "Table header, column 2 at 0")
            XCTAssertEqual(press(left, left, left, in: editor), "Table header, column 1 at 1")
        }

        func testShiftTabLeavesATableFromItsFirstCell() throws {
            let editor = showEditor("before\n\n| A | B |\n| - | - |\n| a | b |\n\nafter")
            focus(try XCTUnwrap(cellView("Table header, column 2", in: editor)), selecting: NSRange(location: 1, length: 0))
            let backtab = #selector(NSResponder.insertBacktab(_:))
            XCTAssertEqual(press(backtab, in: editor), "Table header, column 1 at 0")
            XCTAssertEqual(press(backtab, in: editor), "editor 7")
        }

        func testArrowKeysLeaveATableInAReadOnlyEditor() throws {
            let editor = showEditor("before\n\n| A |\n| - |\n\nafter")
            editor.isEditable = false
            focus(try XCTUnwrap(cellView("Table header, column 1", in: editor)), selecting: NSRange(location: 1, length: 0))
            XCTAssertEqual(press(#selector(NSResponder.moveDown(_:)), in: editor), "editor 8")
        }
    #endif

    func testTheTimeForAKeyThatResizesATableGrowsNoFasterThanItsRows() throws {
        let rowCounts = [40, 160]
        let editors = rowCounts.map { rows in
            showEditor("| a | b | c | d | e |\n| - | - | - | - | - |\n" + String(repeating: "| alpha | beta | gamma | delta | epsilon |\n", count: rows))
        }
        let cells = try editors.map { try XCTUnwrap(cellView("Table row 1, column 2", in: $0)) }
        for (key, name) in [("i", "wider column"), ("\n", "higher row")] {
            var fastest = rowCounts.map { _ in Duration.seconds(60) }
            // Taking turns, and the fastest key of each table, leaves out what else the computer does.
            for _ in 0 ..< 8 {
                for (index, (editor, cell)) in zip(editors, cells).enumerated() {
                    focus(cell, selecting: NSRange(location: 1, length: 0))
                    let grid = try XCTUnwrap(tableGrids(in: editor).first)
                    let size = grid.frame.size
                    let duration = ContinuousClock().measure {
                        typeText(key, into: cell)
                        layout(editor)
                    }
                    XCTAssertNotEqual(grid.frame.size, size, "The key resizes the table: \(name)")
                    fastest[index] = min(fastest[index], duration)
                    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01))
                }
            }
            // Four times the rows take up to four times as long, or sixteen times when growing with their square.
            XCTAssertLessThan(fastest[1] / fastest[0], 8, "\(name): \(fastest)")
        }
    }

    func testCellsFillTheTableFromTheSideWhereTheLayoutStarts() throws {
        let source = "| A | Longer | C |\n| - | - | - |\n| a | b<br>b<br>b | c |\n| d | e | f |"
        let grid = try XCTUnwrap(tableGrids(in: showEditor(source)).first)
        for isRightToLeft in [false, true] {
            #if os(macOS)
                grid.userInterfaceLayoutDirection = isRightToLeft ? .rightToLeft : .leftToRight
            #else
                grid.semanticContentAttribute = isRightToLeft ? .forceRightToLeft : .forceLeftToRight
                grid.setNeedsLayout()
            #endif
            let texts = gridText(in: grid).map { row in row.map(\.string) }
            XCTAssertEqual(texts.map { isRightToLeft ? $0.reversed() : $0 }, [["A", "Longer", "C"], ["a", "b\nb\nb", "c"], ["d", "e", "f"]])
            let rows = gridCells(in: grid).map { isRightToLeft ? $0.reversed() : $0 }
            var top: CGFloat = 0
            for row in rows {
                var edge = isRightToLeft ? grid.bounds.maxX : 0
                for cell in row {
                    XCTAssertEqual(isRightToLeft ? cell.frame.maxX : cell.frame.minX, edge)
                    XCTAssertEqual(cell.frame.minY, top)
                    XCTAssertEqual(cell.frame.height, row[0].frame.height)
                    edge += isRightToLeft ? -cell.frame.width : cell.frame.width
                }
                XCTAssertEqual(edge, isRightToLeft ? 0 : grid.bounds.maxX)
                top += row[0].frame.height
            }
            XCTAssertEqual(top, grid.bounds.maxY)
        }
    }

    func testCellsAreReadInOrderAfterInsertingAndRemovingRowsAndColumns() throws {
        let editor = showEditor("| A | B |\n| - | - |\n| a | b |\n| c | d |")
        let commands: [MarkdownEditorCommand] = [
            .insertTableRow, .insertTableColumn, .deleteTableRow, .insertTableColumn, .deleteTableColumn, .insertTableRow
        ]
        for command in commands {
            focus(try XCTUnwrap(cellView("Table row 1, column 1", in: editor)), selecting: NSRange(location: 0, length: 0))
            editor.perform(command)
            layout(editor)
            let grid = try XCTUnwrap(tableGrids(in: editor).first)
            let newGrid = try makeGrid(for: MarkdownTableAttachment(table: tableAttachments(in: editor)[0].controller.table))
            XCTAssertEqual(cellLabels(in: grid), cellLabels(in: newGrid), "\(command)")
        }
    }

    func testALineBreakTypedIntoAnEmptyCellMakesItAsHighAsANewOne() throws {
        let editor = showEditor("| A | B |\n| - | - |\n| | b |")
        typeText("\n", into: try XCTUnwrap(cellView("Table row 1, column 1", in: editor)))
        layout(editor)
        let newEditor = showEditor(editor.document)
        XCTAssertEqual(tableGrids(in: editor).map(gridDescription), tableGrids(in: newEditor).map(gridDescription))
    }

    func testTypingInACellThatEndsWithLineBreaksMakesItAsHighAsANewOne() throws {
        for (source, caret) in [("<br />", 0), ("<br />", 1), ("<br /><br />", 0), ("<br /><br />", 1), ("<br /><br />", 2), ("a<br />", 1)] {
            for text in ["\n", "x"] {
                try closingWindows {
                    let editor = showEditor("| A | B |\n| - | - |\n| \(source) | b |")
                    let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
                    focus(cell, selecting: NSRange(location: caret, length: 0))
                    typeText(text, into: cell)
                    layout(editor)
                    XCTAssertEqual(selectedRange(of: cell), NSRange(location: caret + 1, length: 0))
                    let newEditor = showEditor(editor.document)
                    XCTAssertEqual(
                        tableGrids(in: editor).map(gridDescription), tableGrids(in: newEditor).map(gridDescription),
                        "\(text.debugDescription) at \(caret) in \(source)"
                    )
                }
            }
        }
    }

    func testTypedCellTextLooksAsItDoesAfterAReload() throws {
        let theme = cellTheme(fontName: "Helvetica", size: 21, color: .systemRed)
        let toggle = { (style: MarkdownInlineStyle) in [MarkdownEditorCommand.toggleInline(style)] }
        let cases: [(source: String, cell: String, caret: Int, commands: [MarkdownEditorCommand], saved: String)] = [
            ("| A | B |\n| - | - |\n| | |", "Table row 1, column 1", 0, [.setTableColumnAlignment(.right)], "| A | B |\n| -: | - |\n| ty | |"),
            ("| A | |\n| - | :-: |", "Table header, column 2", 0, [], "| A | ty |\n| - | :-: |"),
            ("| A | B |\n| - | - |", "Table header, column 2", 1, [], "| A | Bty |\n| - | - |"),
            ("| A | B |\n| - | - |", "Table header, column 2", 0, [], "| A | tyB |\n| - | - |"),
            ("| A |\n| - |", "Table header, column 1", 1, toggle(.code), "| A`ty` |\n| - |"),
            ("| A `co` |\n| - |", "Table header, column 1", 4, toggle(.code), "| A `co`ty |\n| - |"),
            ("| **A** |\n| - |", "Table header, column 1", 1, toggle(.strong), "| **A**ty |\n| - |"),
            ("| A |\n| - |\n| **bold** |", "Table row 1, column 1", 4, [], "| A |\n| - |\n| **boldty** |"),
            ("| A |\n| - |\n| **bold** *it* |", "Table row 1, column 1", 5, [], "| A |\n| - |\n| **bold** ty*it* |"),
            ("| A |\n| - |\n| [link](u) |", "Table row 1, column 1", 4, [], "| A |\n| - |\n| [link](u)ty |"),
            ("| A |\n| - |\n| [link](u) |", "Table row 1, column 1", 0, [], "| A |\n| - |\n| ty[link](u) |"),
            ("| A |\n| - |\n| [link](u) |", "Table row 1, column 1", 2, [], "| A |\n| - |\n| [litynk](u) |")
        ]
        for (source, label, caret, commands, saved) in cases {
            try closingWindows {
                let editor = showEditor(source)
                editor.editorTheme = theme
                layout(editor)
                focus(try XCTUnwrap(cellView(label, in: editor)), selecting: NSRange(location: caret, length: 0))
                for command in commands {
                    editor.perform(command)
                    settle(editor)
                }
                for character in "ty" {
                    typeText(String(character), into: try XCTUnwrap(cellView(label, in: editor)))
                }
                XCTAssertEqual(editor.document.markdown, MarkdownDocument(markdown: saved).markdown)
                let reloaded = showEditor(editor.document)
                reloaded.editorTheme = theme
                layout(reloaded)
                XCTAssertEqual(
                    withoutNodeIDs(try XCTUnwrap(cellText(label, in: editor))),
                    withoutNodeIDs(try XCTUnwrap(cellText(label, in: reloaded))),
                    saved
                )
            }
        }
    }

    func testTextTypedInAStandaloneTableHasAColor() throws {
        let attachment = MarkdownTableAttachment(table: MarkdownTable(alignments: [.none], header: .init(cells: [.init(content: [])]), rows: []))
        let cell = try XCTUnwrap(gridCells(in: makeGrid(for: attachment)).first?.first)
        typeText("x", into: cell)
        let storage: NSTextStorage? = cell.textStorage
        XCTAssertEqual(
            storage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? PlatformColor,
            MarkdownEditorTheme.basic.bodyAttributes[.foregroundColor] as? PlatformColor
        )
        XCTAssertNotNil(MarkdownEditorTheme.basic.bodyAttributes[.foregroundColor])
    }

    func testAColumnWithoutAlignmentFollowsTheWritingDirection() throws {
        let editor = showEditor("| \u{627}\u{633}\u{645} | L |\n| --- | :-- |\n| \u{645}\u{631} | l |\n| | |")
        func alignment(_ label: String) throws -> NSTextAlignment? {
            (try XCTUnwrap(cellText(label, in: editor)).attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.alignment
        }
        XCTAssertEqual(try alignment("Table row 1, column 1"), .natural)
        XCTAssertEqual(try alignment("Table row 1, column 2"), .left)
        let empty = try XCTUnwrap(cellView("Table row 2, column 1", in: editor))
        focus(empty, selecting: NSRange(location: 0, length: 0))
        typeText("\u{645}", into: empty)
        XCTAssertEqual(try alignment("Table row 2, column 1"), .natural)
    }

    func testPastingIntoACellKeepsTheFormattingItSaves() throws {
        let cases: [(MarkdownClipboardPayload, String)] = [
            (.init(markdown: "**bold** [link](u)", plainText: "bold link"), "a**bold** [link](u)c"),
            (.init(markdown: "*one*\\\ntwo", plainText: "one\ntwo"), "a*one*<br />twoc"),
            (.init(markdown: "one\n\n**two**", plainText: "one\n\ntwo"), "aone<br /><br />**two**c"),
            (.init(markdown: "# `Title`", plainText: "Title"), "a`Title`c"),
            // Blocks that a cell can't hold are pasted as their text.
            (.init(markdown: "- one\n- two", plainText: "one\ntwo"), "aone<br />twoc"),
            (.init(plainText: "one\r\ntwo\rthree"), "aone<br />two<br />threec"),
            (.init(plainText: "**plain**"), "a\\*\\*plain\\*\\*c")
        ]
        for (payload, expected) in cases {
            try closingWindows {
                let editor = showEditor("| A |\n| - |\n| abc |")
                let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
                focus(cell, selecting: NSRange(location: 1, length: 1))
                try paste(payload, into: cell)
                XCTAssertEqual(editor.document.markdown, MarkdownDocument(markdown: "| A |\n| - |\n| \(expected) |").markdown, "\(payload)")
                XCTAssertEqual(selectedRange(of: cell), NSRange(location: cellLength(cell) - 1, length: 0), "The caret is after the paste")
                let reloaded = showEditor(editor.document)
                XCTAssertEqual(
                    withoutNodeIDs(try XCTUnwrap(cellText("Table row 1, column 1", in: editor))),
                    withoutNodeIDs(try XCTUnwrap(cellText("Table row 1, column 1", in: reloaded))),
                    "\(payload)"
                )
                try XCTUnwrap(editor.undoManager).undo()
                layout(editor)
                XCTAssertEqual(editor.document, MarkdownDocument(markdown: "| A |\n| - |\n| abc |"))
                XCTAssertEqual(cellText("Table row 1, column 1", in: editor)?.string, "abc")
            }
        }
    }

    func testCopyingFromACellKeepsItsFormatting() throws {
        let editor = showEditor("| A | B |\n| - | - |\n| one **bold**<br />[link](u) | b |")
        let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
        focus(cell, selecting: NSRange(location: 4, length: 4))
        XCTAssertEqual(try copiedPayload(from: cell), MarkdownClipboardPayload(markdown: "**bold**", plainText: "bold"))
        focus(cell, selecting: NSRange(location: 4, length: 9))
        let payload = try copiedPayload(from: cell)
        XCTAssertEqual(payload.plainText, "bold\nlink")

        let other = try XCTUnwrap(cellView("Table row 1, column 2", in: editor))
        focus(other, selecting: NSRange(location: 0, length: 1))
        try paste(payload, into: other)
        XCTAssertEqual(
            editor.document.markdown,
            MarkdownDocument(markdown: "| A | B |\n| - | - |\n| one **bold**<br />[link](u) | **bold**<br />[link](u) |").markdown
        )

        let paragraph = showEditor("")
        XCTAssertTrue(paragraph.editingSession.paste(payload))
        XCTAssertEqual(paragraph.document, MarkdownDocument(markdown: "**bold**\\\n[link](u)"))
    }

    func testAGridStaysOnScreenWhenAnOlderViewProviderGoesAway() throws {
        let attachment = MarkdownTableAttachment(table: sizingTable())
        let storage = NSTextContentStorage()
        let container = NSTextContainer(size: CGSize(width: 240, height: 1000))
        let manager = NSTextLayoutManager()
        storage.addTextLayoutManager(manager)
        manager.textContainer = container
        func makeProvider() throws -> NSTextAttachmentViewProvider {
            try XCTUnwrap(attachment.viewProvider(for: nil, location: storage.documentRange.location, textContainer: container))
        }
        #if os(macOS)
            let line = NSView()
        #else
            let line = UIView()
        #endif
        var newest: NSTextAttachmentViewProvider?
        try autoreleasepool {
            let older = try makeProvider()
            let grid = try XCTUnwrap(older.view)
            newest = try makeProvider()
            XCTAssertTrue(newest?.view === grid)
            line.addSubview(grid)
        }
        XCTAssertEqual(line.subviews, [try XCTUnwrap(newest?.view)])
        newest = nil
        XCTAssertEqual(line.subviews, [])
    }

    func testSameDocumentLinksInCellsScrollToTheirHeading() throws {
        let table = "| A |\n| - |\n| [go](#hello) [out](https://example.com) |\n\n"
        #if os(macOS)
            let editor = showEditor(table + "# Hello")
            let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
            XCTAssertEqual(cell.delegate?.textView?(cell, clickedOnLink: "#hello", at: 0), true)
            XCTAssertEqual(cell.delegate?.textView?(cell, clickedOnLink: "#missing", at: 0), false)
            XCTAssertEqual(cell.delegate?.textView?(cell, clickedOnLink: "https://example.com", at: 3), false)
        #else
            let editor = showEditor(table + String(repeating: "text\n\n", count: 60) + "# Hello")
            let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
            // UIKit's text items can't be created here, so this asks for the action of their address.
            let grid = try XCTUnwrap(cell.delegate as? UIKitMarkdownTableGridView)
            XCTAssertNil(grid.headingAction(for: try XCTUnwrap(URL(string: "#missing")), in: cell))
            XCTAssertNil(grid.headingAction(for: try XCTUnwrap(URL(string: "https://example.com")), in: cell))
            let action = try XCTUnwrap(grid.headingAction(for: try XCTUnwrap(URL(string: "#hello")), in: cell))
            XCTAssertEqual(editor.contentOffset.y, 0)
            action.performWithSender(nil, target: nil)
            XCTAssertGreaterThan(editor.contentOffset.y, 0)
            let heading = try XCTUnwrap(editor.position(from: editor.endOfDocument, offset: -1))
            XCTAssertTrue(editor.bounds.contains(editor.caretRect(for: heading)))
        #endif
    }

    func testTextMovedInsideACellKeepsTheWhiteSpaceAtItsEnds() throws {
        // The cell, the selection to move, the text that the caret goes behind, and the cell afterwards.
        let moves: [(cell: String, selection: NSRange, target: String, text: String, stored: String)] = [
            ("hello big world", NSRange(location: 0, length: 6), "big ", "big hello world", "big hello world"),
            ("hello big world", NSRange(location: 9, length: 6), "hello", "hello world big", "hello world big"),
            ("a **bold** b c", NSRange(location: 1, length: 5), " b", "a b bold c", "a b **bold** c"),
            ("a `code` b c", NSRange(location: 1, length: 5), " b", "a b code c", "a b `code` c"),
            ("a b c", NSRange(location: 1, length: 1), "b", "ab  c", "ab  c"),
            ("one<br />two three", NSRange(location: 0, length: 4), "two", "twoone\n three", "twoone<br /> three")
        ]
        for move in moves {
            try closingWindows {
                let editor = showEditor("| A |\n| - |\n| \(move.cell) |")
                let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
                focus(cell, selecting: move.selection)
                let payload = try copiedPayload(from: cell)
                typeText("", into: cell)
                let rest = try XCTUnwrap(cellText("Table row 1, column 1", in: editor)).string as NSString
                focus(cell, selecting: NSRange(location: NSMaxRange(rest.range(of: move.target)), length: 0))
                try paste(payload, into: cell)
                XCTAssertEqual(cellText("Table row 1, column 1", in: editor)?.string, move.text)
                XCTAssertEqual(editor.document, MarkdownDocument(markdown: "| A |\n| - |\n| \(move.stored) |"))
            }
        }
    }

    func testPastedMarkdownKeepsTheSpacesAtItsEnds() throws {
        let payloads = [
            MarkdownClipboardPayload(markdown: "big ", plainText: "big "),
            MarkdownClipboardPayload(markdown: "big "),
            MarkdownClipboardPayload(markdown: "big \n"),
            MarkdownClipboardPayload(plainText: "big ")
        ]
        for payload in payloads {
            try closingWindows {
                let editor = showEditor("| A |\n| - |\n| world |")
                let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
                focus(cell, selecting: NSRange(location: 0, length: 0))
                try paste(payload, into: cell)
                XCTAssertEqual(editor.document, MarkdownDocument(markdown: "| A |\n| - |\n| big world |"), "\(payload)")
            }
        }
    }

    #if os(macOS)
        func testSeveralSelectedRangesOfACellAreCopiedAndReplacedTogether() throws {
            let editor = showEditor("| A |\n| - |\n| **hello** big world |")
            let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
            focus(cell, selecting: NSRange(location: 0, length: 0))
            cell.selectedRanges = [NSRange(location: 0, length: 6), NSRange(location: 10, length: 5)].map(NSValue.init(range:))
            XCTAssertEqual(try copiedPayload(from: cell), MarkdownClipboardPayload(markdown: "**hello** world", plainText: "hello world"))
            try paste(MarkdownClipboardPayload(plainText: "x "), into: cell)
            XCTAssertEqual(cell.string, "x big ")
            XCTAssertEqual(cell.selectedRange(), NSRange(location: 2, length: 0))
        }

        func testPastingALinkIntoACellAddsItsAddress() throws {
            let editor = showEditor("| A |\n| - |\n| see |")
            let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
            focus(cell, selecting: NSRange(location: 0, length: 3))
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            pasteboard.clearContents()
            pasteboard.setString("https://example.com/page", forType: .URL)
            XCTAssertTrue(cell.readSelection(from: pasteboard))
            XCTAssertEqual(cell.string, "https://example.com/page")
        }

        func testACellShowsWhatAPasteStored() throws {
            let editor = showEditor("| A | B |\n| - | - |\n| a | b |")
            let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
            focus(cell, selecting: NSRange(location: 0, length: 1))
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            pasteboard.clearContents()
            pasteboard.writeObjects([NSAttributedString(string: "BIG", attributes: [
                .font: NSFont.boldSystemFont(ofSize: 48), .foregroundColor: NSColor.red, .link: try XCTUnwrap(URL(string: "http://x.y"))
            ])])
            XCTAssertTrue(cell.readSelection(from: pasteboard))
            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "| A | B |\n| - | - |\n| BIG | b |"))
            let saved = try XCTUnwrap(cellText("Table row 1, column 1", in: showEditor(editor.document)))
            XCTAssertEqual(withoutNodeIDs(try XCTUnwrap(cellText("Table row 1, column 1", in: editor))), withoutNodeIDs(saved))
        }

        func testAReadOnlyCellIgnoresAPasteAndStillCopies() throws {
            let editor = showEditor("| A |\n| - |\n| **a** |")
            editor.isEditable = false
            let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
            focus(cell, selecting: NSRange(location: 0, length: 1))
            XCTAssertEqual(try copiedPayload(from: cell).markdown, "**a**")
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            MarkdownEditorClipboard.write(markdown: "x", plainText: "x", to: pasteboard)
            XCTAssertFalse(cell.readSelection(from: pasteboard))
            XCTAssertEqual(cell.string, "a")
        }
    #else
        func testCuttingFromACellKeepsItsFormattingOnThePasteboard() throws {
            let editor = showEditor("| A |\n| - |\n| one **bold** |")
            let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
            focus(cell, selecting: NSRange(location: 4, length: 4))
            let pasteboard = try usePrivatePasteboard(for: cell)
            cell.cut(nil)
            XCTAssertEqual(MarkdownEditorClipboard.read(from: pasteboard)?.markdown, "**bold**")
            XCTAssertEqual(MarkdownDocument(markdown: editor.document.markdown), MarkdownDocument(markdown: "| A |\n| - |\n| one |"))
            focus(cell, selecting: NSRange(location: 0, length: 0))
            editor.isEditable = false
            cell.cut(nil)
            cell.paste(nil)
            XCTAssertEqual(cell.text, "one ")
        }
    #endif

    #if os(macOS)
        private var textSettings: [ReferenceWritableKeyPath<NSTextView, Bool>] {
            [
                \.isAutomaticQuoteSubstitutionEnabled, \.isAutomaticDashSubstitutionEnabled,
                \.isAutomaticSpellingCorrectionEnabled, \.isAutomaticTextReplacementEnabled,
                \.isAutomaticTextCompletionEnabled, \.isAutomaticDataDetectionEnabled,
                \.isAutomaticLinkDetectionEnabled, \.isContinuousSpellCheckingEnabled,
                \.isGrammarCheckingEnabled, \.smartInsertDeleteEnabled
            ]
        }

        func testSettingsChangedInACellApplyToTheEditorAndItsOtherCells() throws {
            let editor = MarkdownTextView(usingTextLayoutManager: true)
            editor.document = MarkdownDocument(markdown: "| a |\n| - |\n| b |")
            textSettings.forEach { editor[keyPath: $0] = true }
            let window = show(editor)
            defer { hide(window) }
            layout(editor)
            let cell = try XCTUnwrap(cellView("Table header, column 1", in: editor) as? NSTextView)
            focus(cell, selecting: NSRange(location: 0, length: 0))

            // What the commands of Edit > Substitutions and Edit > Spelling and Grammar change.
            textSettings.forEach { cell[keyPath: $0] = false }

            XCTAssertEqual(textSettings.map { editor[keyPath: $0] }, textSettings.map { _ in false })
            let other = try XCTUnwrap(cellView("Table row 1, column 1", in: editor) as? NSTextView)
            focus(other, selecting: NSRange(location: 0, length: 0))
            XCTAssertEqual(textSettings.map { other[keyPath: $0] }, textSettings.map { _ in false })
        }

        func testSettingsChangedInTheEditorApplyToTheFocusedCell() throws {
            let editor = showEditor("| a |\n| - |\n| b |")
            textSettings.forEach { editor[keyPath: $0] = false }
            let cell = try XCTUnwrap(cellView("Table header, column 1", in: editor))
            focus(cell, selecting: NSRange(location: 0, length: 0))
            for isEnabled in [true, false] {
                textSettings.forEach { editor[keyPath: $0] = isEnabled }
                XCTAssertEqual(textSettings.map { cell[keyPath: $0] }, textSettings.map { _ in isEnabled })
            }

            // The commands of the Edit menu.
            let commands: [(ReferenceWritableKeyPath<NSTextView, Bool>, @MainActor (NSTextView) -> Void)] = [
                (\.isAutomaticQuoteSubstitutionEnabled, { $0.toggleAutomaticQuoteSubstitution(nil) }),
                (\.isAutomaticDashSubstitutionEnabled, { $0.toggleAutomaticDashSubstitution(nil) }),
                (\.isAutomaticSpellingCorrectionEnabled, { $0.toggleAutomaticSpellingCorrection(nil) }),
                (\.isAutomaticTextReplacementEnabled, { $0.toggleAutomaticTextReplacement(nil) }),
                (\.isAutomaticDataDetectionEnabled, { $0.toggleAutomaticDataDetection(nil) }),
                (\.isAutomaticLinkDetectionEnabled, { $0.toggleAutomaticLinkDetection(nil) }),
                (\.isContinuousSpellCheckingEnabled, { $0.toggleContinuousSpellChecking(nil) }),
                (\.isGrammarCheckingEnabled, { $0.toggleGrammarChecking(nil) }),
                (\.smartInsertDeleteEnabled, { $0.toggleSmartInsertDelete(nil) })
            ]
            for (setting, toggle) in commands {
                toggle(cell)
                XCTAssertTrue(cell[keyPath: setting], "\(setting)")
                XCTAssertTrue(editor[keyPath: setting], "\(setting)")
            }

            // A cell without focus takes the settings over when it gets it.
            editor.window?.makeFirstResponder(editor)
            textSettings.forEach { editor[keyPath: $0] = false }
            focus(cell, selecting: NSRange(location: 0, length: 0))
            XCTAssertEqual(textSettings.map { cell[keyPath: $0] }, textSettings.map { _ in false })
        }

        func testChangingCaseInACellKeepsInlineStyles() throws {
            let cases: [(source: String, selection: NSRange, change: @MainActor (NSTextView) -> Void, expected: String)] = [
                ("**ΑΣ** [ΟΣ](/u)", NSRange(location: 0, length: 5), { $0.lowercaseWord(nil) }, "**ας** [ος](/u)"),
                ("a **b** [l](/u) `c`", NSRange(location: 0, length: 7), { $0.uppercaseWord(nil) }, "A **B** [L](/u) `C`"),
                ("a **b** [l](/u)", NSRange(location: 2, length: 3), { $0.uppercaseWord(nil) }, "a **B** [L](/u)"),
                ("stra\u{DF}e *c*<br>**d**", NSRange(location: 0, length: 10), { $0.uppercaseWord(nil) }, "STRASSE *C*<br />**D**"),
                ("plain", NSRange(location: 0, length: 5), { $0.capitalizeWord(nil) }, "Plain")
            ]
            for (source, selection, change, expected) in cases {
                for (label, table) in [("Table header, column 1", "| # |\n| - |\n| z |"), ("Table row 1, column 1", "| z |\n| - |\n| # |")] {
                    try closingWindows {
                        let editor = showEditor(table.replacingOccurrences(of: "#", with: source))
                        let cell = try XCTUnwrap(cellView(label, in: editor))
                        focus(cell, selecting: selection)
                        change(cell)
                        let changed = MarkdownDocument(markdown: table.replacingOccurrences(of: "#", with: expected))
                        XCTAssertEqual(editor.document, changed, source)
                        let reloaded = try XCTUnwrap(cellText(label, in: showEditor(changed)))
                        XCTAssertEqual(withoutNodeIDs(cell.attributedString()), withoutNodeIDs(reloaded), source)
                        // The text stays selected, so the command can be repeated.
                        XCTAssertEqual(cell.selectedRange().location, selection.location, source)
                        XCTAssertGreaterThanOrEqual(cell.selectedRange().length, selection.length, source)

                        editor.undoManager?.undo()
                        layout(editor)
                        XCTAssertEqual(editor.document, MarkdownDocument(markdown: table.replacingOccurrences(of: "#", with: source)), source)
                        XCTAssertEqual(cellView(label, in: editor)?.selectedRange(), selection, source)
                    }
                }
            }
        }

        func testPastingTextThatDiffersOnlyInCaseIntoACellKeepsThePastedFormatting() throws {
            let editor = showEditor("| a |\n| - |\n| **b**c |")
            let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
            focus(cell, selecting: NSRange(location: 0, length: 2))
            try paste(MarkdownClipboardPayload(markdown: "B*C*", plainText: "BC"), into: cell)
            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "| a |\n| - |\n| B*C* |"))
        }

        func testCorrectingTheCaseOfAStyledWordInACellKeepsTheCaretAfterIt() throws {
            let editor = showEditor("| a |\n| - |\n| pa**ris** x |")
            let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
            focus(cell, selecting: NSRange(location: 6, length: 0))
            cell.correctText(in: NSRange(location: 0, length: 5), to: "Paris")
            cell.typeInCell("y")
            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "| a |\n| - |\n| Pa**ris** yx |"))
        }

        func testCellsUseTheSubstitutionSettingsOfTheEditorOutsideCode() throws {
            for isEnabled in [true, false] {
                let editor = MarkdownTextView(usingTextLayoutManager: true)
                editor.document = MarkdownDocument(markdown: "| ab `cd` |\n| - |")
                textSettings.forEach { editor[keyPath: $0] = isEnabled }
                let window = show(editor)
                defer { hide(window) }
                layout(editor)
                let cell = try XCTUnwrap(cellView("Table header, column 1", in: editor) as? NSTextView)
                focus(cell, selecting: NSRange(location: 0, length: 0))
                XCTAssertEqual(textSettings.map { cell[keyPath: $0] }, textSettings.map { _ in isEnabled })

                let results: [NSTextCheckingResult] = [
                    .dashCheckingResult(range: NSRange(location: 0, length: 2), replacementString: "x"),
                    .dashCheckingResult(range: NSRange(location: 3, length: 2), replacementString: "x")
                ]
                XCTAssertEqual(cell.delegate?.textView?(
                    cell,
                    didCheckTextIn: NSRange(location: 0, length: 5),
                    types: NSTextCheckingAllTypes,
                    options: [:],
                    results: results,
                    orthography: NSOrthography(dominantScript: "Latn", languageMap: [:]),
                    wordCount: 2
                ), [results[0]])
            }
        }

        func testResigningKeyKeepsTheCellSelection() throws {
            let editor = MarkdownTextView(usingTextLayoutManager: true)
            editor.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
            editor.document = MarkdownDocument(markdown: "| A | B |\n| - | - |\n| a | b |")
            let window = TestWindow(contentRect: editor.frame, styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = editor
            window.makeKeyAndOrderFront(nil)
            defer { window.orderOut(nil) }
            layout(editor)
            let controller = try XCTUnwrap(tableAttachments(in: editor).first).controller
            let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
            focus(cell, selecting: NSRange(location: 1, length: 0))
            let selection = controller.activeSelection
            XCTAssertNotNil(selection)

            window.resignKey()
            let otherWindow = TestWindow(contentRect: editor.frame, styleMask: [.titled], backing: .buffered, defer: false)
            otherWindow.makeKeyAndOrderFront(nil)
            defer { otherWindow.orderOut(nil) }
            XCTAssertFalse(window.isKeyWindow)
            XCTAssertTrue(window.firstResponder === cell)
            XCTAssertEqual(controller.activeSelection, selection)
            XCTAssertTrue(editor.editingSession.hasActiveTableSelection)
        }

        func testStableCellEditsSkipAttachmentFittingUntilRowHeightChanges() throws {
            let attachment = MarkdownTableAttachment(table: sizingTable())
            let storage = NSTextContentStorage()
            let container = NSTextContainer(size: NSSize(width: 240, height: 1000))
            let provider = try XCTUnwrap(attachment.viewProvider(for: nil, location: storage.documentRange.location, textContainer: container))
            let view = try XCTUnwrap(provider.view as? AppKitMarkdownTableGridView)
            let cell = gridCells(in: view)[1][0]
            let initialResizeCount = view.attachmentResizeCount
            let initialHeight = view.frame.height

            for text in ["a", "ab", "abc", "a\nb"] {
                cell.string = text
                view.textDidChange(Notification(name: NSText.didChangeNotification, object: cell))
                XCTAssertEqual(view.attachmentResizeCount, initialResizeCount, "Unchanged column widths and row heights must skip full grid fitting")
            }

            cell.string = "a\nb\nc\nd\ne\nf\ng"
            view.textDidChange(Notification(name: NSText.didChangeNotification, object: cell))
            XCTAssertEqual(view.attachmentResizeCount, initialResizeCount + 1)
            XCTAssertGreaterThan(view.frame.height, initialHeight)
        }

        func testTableContextMenuTargetsClickedCellAndSupportsUndo() throws {
            let editor = MarkdownTextView(usingTextLayoutManager: true)
            editor.frame = NSRect(x: 0, y: 0, width: 620, height: 400)
            let original = MarkdownDocument(markdown: "| A | B |\n| - | - |\n| a | b |")
            editor.document = original
            let window = TestWindow(contentRect: editor.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = editor
            window.makeKeyAndOrderFront(nil)
            defer { window.orderOut(nil) }

            func tableMenu(_ section: String = "Table", selection: NSRange = NSRange(location: 0, length: 0)) throws -> NSMenu {
                if let manager = editor.textLayoutManager {
                    manager.ensureLayout(for: manager.documentRange)
                }
                editor.layoutSubtreeIfNeeded()
                let cells = gridCells(in: editor)
                let first = cells[0][0]
                let second = cells[0][1]
                window.makeFirstResponder(first)
                if selection.length > 0 {
                    window.makeFirstResponder(second)
                    second.setSelectedRange(selection)
                }
                let event = try XCTUnwrap(NSEvent.mouseEvent(
                    with: .rightMouseDown,
                    location: second.convert(NSPoint(x: 5, y: 5), to: nil),
                    modifierFlags: [],
                    timestamp: 0,
                    windowNumber: window.windowNumber,
                    context: nil,
                    eventNumber: 0,
                    clickCount: 1,
                    pressure: 1
                ))
                let menu = try XCTUnwrap(second.menu(for: event))
                XCTAssertTrue(window.firstResponder === second)
                XCTAssertEqual(menu.items.count(where: { $0.title == "Table" }), 1)
                return try XCTUnwrap(menu.items.first { $0.title == section }?.submenu)
            }
            let menu = try tableMenu()
            XCTAssertFalse(try XCTUnwrap(menu.item(withTitle: "Delete row")).isEnabled)
            let addColumn = try XCTUnwrap(menu.item(withTitle: "Add column"))
            XCTAssertTrue(addColumn.isEnabled)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(addColumn.action), to: addColumn.target, from: addColumn))
            guard case let .table(table) = editor.document.blocks[0] else {
                return XCTFail("Missing table")
            }
            XCTAssertEqual(table.header.cells.map(\.content), [[.text("A")], [.text("B")], []])
            editor.undoManager?.undo()
            XCTAssertEqual(editor.document, original)
            let rowMenu = try tableMenu()
            let addRow = try XCTUnwrap(rowMenu.item(withTitle: "Add row"))
            XCTAssertTrue(addRow.isEnabled)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(addRow.action), to: addRow.target, from: addRow))
            guard case let .table(expanded) = editor.document.blocks[0] else {
                return XCTFail("Missing table")
            }
            XCTAssertEqual(expanded.rows.count, 2)
            let style = try tableMenu("Style", selection: NSRange(location: 0, length: 1))
            let bold = try XCTUnwrap(style.item(withTitle: "Bold"))
            XCTAssertTrue(bold.isEnabled)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(bold.action), to: bold.target, from: bold))
            guard case let .table(formatted) = editor.document.blocks[0] else {
                return XCTFail("Missing table")
            }
            XCTAssertEqual(formatted.header.cells[1].content, [.strong([.text("B")])])

        }

        func testHostedTableInsertionFormattingNavigationAndUndo() throws {
            let editor = MarkdownTextView(usingTextLayoutManager: true)
            editor.frame = NSRect(x: 0, y: 0, width: 620, height: 400)
            editor.document = MarkdownDocument(markdown: "Before")
            let window = TestWindow(contentRect: editor.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = editor
            window.makeKeyAndOrderFront(nil)
            defer { window.orderOut(nil) }
            window.makeFirstResponder(editor)
            editor.selectedRange = NSRange(location: 6, length: 0)
            editor.perform(.insertTable(columns: 2, bodyRows: 1))

            func layout() {
                if let manager = editor.textLayoutManager {
                    manager.ensureLayout(for: manager.documentRange)
                }
                editor.layoutSubtreeIfNeeded()
            }
            func firstCell() throws -> NSTextView {
                layout()
                return try XCTUnwrap(gridCells(in: editor).first?.first)
            }
            func table() throws -> MarkdownTable {
                try XCTUnwrap(editor.document.blocks.compactMap { block -> MarkdownTable? in
                    if case let .table(table) = block {
                        return table
                    }
                    return nil
                }.first)
            }
            var cell = try firstCell()
            XCTAssertTrue(window.firstResponder === cell)
            XCTAssertEqual(cell.selectedRange(), NSRange(location: 0, length: 0))
            cell.insertText("bold tail", replacementRange: cell.selectedRange())
            cell.setSelectedRange(NSRange(location: 0, length: 4))
            let boldKey = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: .command,
                timestamp: 0,
                windowNumber: window.windowNumber,
                context: nil,
                characters: "b",
                charactersIgnoringModifiers: "b",
                isARepeat: false,
                keyCode: 11
            ))
            XCTAssertTrue(cell.performKeyEquivalent(with: boldKey))
            cell = try firstCell()
            XCTAssertTrue(window.firstResponder === cell)
            XCTAssertEqual(cell.selectedRange(), NSRange(location: 0, length: 4))
            cell.setSelectedRange(NSRange(location: 5, length: 4))
            editor.perform(.toggleInline(.emphasis))
            cell = try firstCell()
            XCTAssertEqual(cell.string, "bold tail")
            XCTAssertEqual(cell.selectedRange(), NSRange(location: 5, length: 4))
            XCTAssertEqual(try table().header.cells[0].content, [.strong([.text("bold")]), .text(" "), .emphasis([.text("tail")])])

            cell.setSelectedRange(NSRange(location: 9, length: 0))
            editor.perform(.toggleInline(.strong))
            XCTAssertTrue(window.firstResponder === cell)
            cell.insertText("!", replacementRange: cell.selectedRange())
            XCTAssertTrue(editor.document.markdown.contains("!"))
            XCTAssertEqual(cell.attributedString().attribute(.markdownEditorStrong, at: 9, effectiveRange: nil) as? NSNumber, true)
            let beforeRow = editor.document
            let undoManager = try XCTUnwrap(editor.undoManager)
            while undoManager.groupingLevel > 0 {
                undoManager.endUndoGrouping()
            }
            undoManager.removeAllActions()
            let grid = try XCTUnwrap(firstSubview(of: AppKitMarkdownTableGridView.self, in: editor))
            undoManager.beginUndoGrouping()
            editor.perform(.insertTableRow)
            undoManager.endUndoGrouping()
            layout()
            XCTAssertEqual(try table().rows.count, 2)
            XCTAssertTrue(window.firstResponder is NSTextView)
            XCTAssertFalse(window.firstResponder === editor)
            let afterRow = editor.document
            undoManager.undo()
            layout()
            XCTAssertEqual(editor.document, beforeRow)
            undoManager.redo()
            layout()
            XCTAssertEqual(editor.document, afterRow)
            XCTAssertTrue(subviews(of: AppKitMarkdownTableGridView.self, in: editor) == [grid], "Table commands and undo update the grid in place")

            window.makeFirstResponder(editor)
            editor.selectedRange = NSRange(location: 0, length: 0)
            XCTAssertFalse(editor.editingSession.hasActiveTableSelection)
            editor.perform(.toggleInline(.strong))
            editor.insertText("X", replacementRange: editor.selectedRange)
            XCTAssertEqual(try table(), try XCTUnwrap(afterRow.blocks.compactMap { block -> MarkdownTable? in
                if case let .table(table) = block {
                    return table
                }
                return nil
            }.first))
        }

        func testAppKitCellHandlesKeyEquivalentsOnlyWhenFocused() throws {
            let editor = MarkdownTextView(usingTextLayoutManager: true)
            editor.frame = NSRect(x: 0, y: 100, width: 600, height: 300)
            let original = MarkdownDocument(markdown: "| A | B |\n| - | - |\n| a | b |")
            editor.document = original
            let other = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 100))
            other.string = "other"
            let content = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
            content.addSubview(other)
            content.addSubview(editor)
            let window = TestWindow(contentRect: content.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = content
            window.makeKeyAndOrderFront(nil)
            defer { window.orderOut(nil) }
            layout(editor)
            let cell = try XCTUnwrap(cellView("Table row 1, column 1", in: editor))
            focus(cell, selecting: NSRange(location: 0, length: 1))
            func keyEquivalent(_ characters: String, _ modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
                try XCTUnwrap(NSEvent.keyEvent(
                    with: .keyDown,
                    location: .zero,
                    modifierFlags: modifiers,
                    timestamp: 0,
                    windowNumber: window.windowNumber,
                    context: nil,
                    characters: characters,
                    charactersIgnoringModifiers: characters,
                    isARepeat: false,
                    keyCode: 0
                ))
            }

            window.makeFirstResponder(other)
            other.setSelectedRange(NSRange(location: 0, length: 5))
            for event in try [keyEquivalent("b", .command), keyEquivalent("i", .command), keyEquivalent("X", [.command, .shift])] {
                _ = content.performKeyEquivalent(with: event)
                XCTAssertEqual(editor.document, original, "\(event.charactersIgnoringModifiers ?? "")")
                XCTAssertTrue(window.firstResponder === other, "Focus stays in the other view")
            }

            focus(cell, selecting: NSRange(location: 0, length: 1))
            XCTAssertTrue(content.performKeyEquivalent(with: try keyEquivalent("b", .command)))
            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "| A | B |\n| - | - |\n| **a** | b |"))
        }

        func testRichCellEditsPreserveStylesAndUseVisibleOffsets() throws {
            let attachment = MarkdownTableAttachment(table: MarkdownTable(
                alignments: [.right],
                header: MarkdownTableRow(cells: [MarkdownTableCell(content: [.strong([.text("bold")]), .text(" tail")])]),
                rows: []
            ))
            let storage = NSTextContentStorage()
            let provider = try XCTUnwrap(attachment.viewProvider(for: nil, location: storage.documentRange.location, textContainer: nil))
            let root = try XCTUnwrap(provider.view)
            let field = try XCTUnwrap(firstSubview(of: NSTextView.self, in: root))
            XCTAssertEqual(field.string, "bold tail")
            XCTAssertEqual(field.alignment, .right)
            XCTAssertEqual(field.attributedString().attribute(.markdownEditorStrong, at: 0, effectiveRange: nil) as? NSNumber, true)
            field.setSelectedRange(NSRange(location: 5, length: 4))
            field.insertText("ending", replacementRange: field.selectedRange())
            XCTAssertEqual(attachment.controller.table.header.cells[0].content, [.strong([.text("bold")]), .text(" ending")])
            XCTAssertEqual(attachment.controller.activeSelection?.range, NSRange(location: 11, length: 0))
        }

        func testAttachmentBoundsFollowCellGrowthRowsAndContainerWidth() throws {
            let attachment = MarkdownTableAttachment(table: MarkdownTable(
                alignments: [.left], header: MarkdownTableRow(cells: [MarkdownTableCell(content: [.text("A")])]), rows: []
            ))
            let storage = NSTextContentStorage()
            let location = storage.documentRange.location
            let container = NSTextContainer(size: NSSize(width: 100, height: 1000))
            let provider = try XCTUnwrap(attachment.viewProvider(for: nil, location: location, textContainer: container))
            func bounds() -> CGRect {
                provider.attachmentBounds(
                    for: [:],
                    location: location,
                    textContainer: container,
                    proposedLineFragment: CGRect(x: 0, y: 0, width: container.size.width, height: 1000),
                    position: .zero
                )
            }
            let initial = bounds()
            attachment.controller.updateCell(at: .init(section: .header, column: 0), source: "A long sentence that wraps into multiple lines in a narrow table column")
            let grown = bounds()
            XCTAssertGreaterThan(grown.height, initial.height)
            XCTAssertEqual(provider.view?.frame.size, grown.size)
            attachment.controller.appendRow()
            let withRow = bounds()
            XCTAssertGreaterThan(withRow.height, grown.height)
            container.size.width = 300
            let widened = bounds()
            XCTAssertGreaterThan(widened.width, withRow.width)
            XCTAssertLessThan(widened.height, withRow.height)
        }

        func testAppKitViewProviderConstructsNativeGrid() throws {
            let attachment = MarkdownTableAttachment(table: makeTable())
            let contentStorage = NSTextContentStorage()
            let provider = try XCTUnwrap(
                attachment.viewProvider(
                    for: nil,
                    location: contentStorage.documentRange.location,
                    textContainer: nil
                )
            )

            XCTAssertTrue(provider is MarkdownTableAttachmentViewProvider)
            XCTAssertNotNil(provider.view)
            XCTAssertTrue(provider.tracksTextAttachmentViewBounds)
        }

        func testAppKitGridUsesContentWidthsAndWrapsWithinTextContainer() throws {
            let table = MarkdownTable(
                alignments: [.left, .left],
                header: MarkdownTableRow(cells: [
                    MarkdownTableCell(content: [.text("A")]),
                    MarkdownTableCell(content: [.text("A substantially longer heading that needs wrapping")])
                ]),
                rows: [MarkdownTableRow(cells: [
                    MarkdownTableCell(content: [.text("1")]),
                    MarkdownTableCell(content: [.text("2")])
                ])]
            )
            let attachment = MarkdownTableAttachment(table: table)
            let contentStorage = NSTextContentStorage()
            let textContainer = NSTextContainer(size: NSSize(width: 180, height: 1000))
            let provider = try XCTUnwrap(
                attachment.viewProvider(
                    for: nil,
                    location: contentStorage.documentRange.location,
                    textContainer: textContainer
                )
            )
            let rootView = try XCTUnwrap(provider.view)
            rootView.frame.size = rootView.intrinsicContentSize
            rootView.layoutSubtreeIfNeeded()

            let shortField = gridCells(in: rootView)[0][0]
            let wrappingField = gridCells(in: rootView)[0][1]
            let firstWidth = shortField.frame.width
            let secondWidth = wrappingField.frame.width
            XCTAssertLessThanOrEqual(firstWidth + secondWidth, 180.001)
            XCTAssertGreaterThan(secondWidth, firstWidth)

            XCTAssertGreaterThan(wrappingField.intrinsicContentSize.height, shortField.intrinsicContentSize.height)
        }

        func testAppKitUnchangedTableKeepsItsGridWhenRenderedAgain() throws {
            let editor = MarkdownTextView(usingTextLayoutManager: true)
            editor.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
            editor.document = MarkdownDocument(markdown: "> Before\n>\n> | A | B |\n> | - | - |\n> | a | b |\n\nAfter")
            let window = TestWindow(contentRect: editor.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = editor
            window.makeKeyAndOrderFront(nil)
            defer { window.orderOut(nil) }
            let manager = try XCTUnwrap(editor.textLayoutManager)
            func layout() -> [AppKitMarkdownTableGridView] {
                manager.ensureLayout(for: manager.documentRange)
                editor.layoutSubtreeIfNeeded()
                return subviews(of: AppKitMarkdownTableGridView.self, in: editor)
            }
            let grid = try XCTUnwrap(layout().first)

            // Styling the quoted paragraph renders its whole block, table included, again.
            editor.setSelectedRange(NSRange(location: 0, length: 6))
            editor.editingSession.perform(.toggleInline(.strong))
            XCTAssertTrue(editor.document.markdown.contains("**Before**"))
            XCTAssertTrue(try XCTUnwrap(layout().first) === grid)
            XCTAssertEqual(layout().count, 1)

            editor.editorTheme = .gitHub
            XCTAssertTrue(try XCTUnwrap(layout().first) === grid)
            XCTAssertEqual(layout().count, 1)
            XCTAssertNotNil(grid.window)
            XCTAssertGreaterThan(grid.frame.height, 0)
        }

        func testAppKitTextViewLaysOutEveryTableCell() throws {
            let textView = MarkdownTextView(usingTextLayoutManager: true)
            textView.frame = NSRect(x: 0, y: 0, width: 620, height: 300)
            textView.textContainerInset = NSSize(width: 16, height: 20)
            textView.document = MarkdownDocument(markdown: """
            | Format | Editing behavior |
            | --- | --- |
            | Strong | Bold text |
            | Link | A longer destination label that wraps when the available editor width cannot fit the complete cell content on one line |
            """)
            let window = TestWindow(
                contentRect: textView.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.contentView = textView
            window.makeKeyAndOrderFront(nil)
            if let textLayoutManager = textView.textLayoutManager {
                textLayoutManager.ensureLayout(for: textLayoutManager.documentRange)
            }
            textView.layoutSubtreeIfNeeded()

            let grid = try XCTUnwrap(firstSubview(of: AppKitMarkdownTableGridView.self, in: textView))
            XCTAssertEqual(gridCells(in: grid).map(\.count), [2, 2, 2])
            let cellFrames = gridCells(in: grid).joined().map(\.frame)
            XCTAssertTrue(cellFrames.allSatisfy(grid.bounds.contains))
            XCTAssertEqual(Set(cellFrames.map(\.origin)).count, 6)
            XCTAssertTrue(cellFrames.allSatisfy { $0.width > 0 && $0.height > 0 })
        }

        func testAppKitReturnInsertsLineBreakInCell() throws {
            let attachment = MarkdownTableAttachment(table: makeTable())
            let contentStorage = NSTextContentStorage()
            let provider = try XCTUnwrap(
                attachment.viewProvider(
                    for: nil,
                    location: contentStorage.documentRange.location,
                    textContainer: nil
                )
            )
            let rootView = try XCTUnwrap(provider.view)
            let window = TestWindow(
                contentRect: NSRect(origin: .zero, size: rootView.intrinsicContentSize),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.contentView = rootView
            window.makeKeyAndOrderFront(nil)
            let firstCell = gridCells(in: rootView)[0][0]
            firstCell.setSelectedRange(NSRange(location: firstCell.string.utf16.count, length: 0))
            window.makeFirstResponder(firstCell)

            firstCell.doCommand(by: #selector(NSResponder.insertNewline(_:)))

            XCTAssertTrue(window.firstResponder === firstCell)
            XCTAssertEqual(firstCell.string, "A\n")
            XCTAssertEqual(
                attachment.controller.table.header.cells[0].content,
                [.text("A"), .html("<br />")]
            )
        }

    #elseif canImport(UIKit)
        func testStableCellEditsSkipAttachmentFittingUntilRowHeightChanges() throws {
            let attachment = MarkdownTableAttachment(table: sizingTable())
            let storage = NSTextContentStorage()
            let container = NSTextContainer(size: CGSize(width: 240, height: 1000))
            let provider = try XCTUnwrap(attachment.viewProvider(for: nil, location: storage.documentRange.location, textContainer: container))
            let view = try XCTUnwrap(provider.view as? UIKitMarkdownTableGridView)
            let cell = try XCTUnwrap(subviews(of: UITextView.self, in: view).first { $0.accessibilityLabel == "Table row 1, column 1" })
            let initialResizeCount = view.attachmentResizeCount
            let initialHeight = view.frame.height

            for text in ["a", "ab", "abc", "a\nb"] {
                cell.text = text
                view.textViewDidChange(cell)
                XCTAssertEqual(view.attachmentResizeCount, initialResizeCount, "Unchanged column widths and row heights must skip full grid fitting")
            }

            cell.text = "a\nb\nc\nd\ne\nf\ng"
            view.textViewDidChange(cell)
            XCTAssertEqual(view.attachmentResizeCount, initialResizeCount + 1)
            XCTAssertGreaterThan(view.frame.height, initialHeight)
        }

        func testTableEditMenuTargetsItsCellAndSupportsUndo() throws {
            let editor = MarkdownTextView(usingTextLayoutManager: true)
            editor.frame = CGRect(x: 0, y: 0, width: 358, height: 600)
            let original = MarkdownDocument(markdown: "| A | B |\n| - | - |\n| a | b |")
            editor.document = original
            let window = UIWindow(frame: editor.frame)
            window.rootViewController = UIViewController()
            window.rootViewController?.view.addSubview(editor)
            window.makeKeyAndVisible()
            defer { window.isHidden = true }

            func tableMenu(_ section: String = "Table", selection: NSRange = NSRange(location: 0, length: 0)) throws -> UIMenu {
                if let manager = editor.textLayoutManager {
                    manager.ensureLayout(for: manager.documentRange)
                }
                editor.layoutIfNeeded()
                let cells = subviews(of: UITextView.self, in: editor).filter { $0 !== editor }
                let first = try XCTUnwrap(cells.first { $0.text == "A" })
                let second = try XCTUnwrap(cells.first { $0.text == "B" })
                first.becomeFirstResponder()
                let suggested = UIAction(title: "Copy") { _ in }
                let menu = try XCTUnwrap(second.delegate?.textView?(second, editMenuForTextIn: selection, suggestedActions: [suggested]))
                XCTAssertTrue(menu.children.contains { $0 === suggested })
                return try XCTUnwrap(menu.children.compactMap { $0 as? UIMenu }.first { $0.title == section })
            }
            func invoke(_ title: String, in menu: UIMenu) throws {
                let action = try XCTUnwrap(menu.children.compactMap { $0 as? UIAction }.first { $0.title == title })
                let button = UIButton(type: .system)
                button.addAction(action, for: .touchUpInside)
                button.sendActions(for: .touchUpInside)
            }
            let menu = try tableMenu()
            let deleteRow = try XCTUnwrap(menu.children.compactMap { $0 as? UIAction }.first { $0.title == "Delete row" })
            XCTAssertTrue(deleteRow.attributes.contains(.disabled))
            try invoke("Add column", in: menu)
            guard case let .table(table) = editor.document.blocks[0] else {
                return XCTFail("Missing table")
            }
            XCTAssertEqual(table.header.cells.map(\.content), [[.text("A")], [.text("B")], []])
            editor.undoManager?.undo()
            XCTAssertEqual(editor.document, original)
            try invoke("Add row", in: tableMenu())
            guard case let .table(expanded) = editor.document.blocks[0] else {
                return XCTFail("Missing table")
            }
            XCTAssertEqual(expanded.rows.count, 2)
            try invoke("Bold", in: tableMenu("Style", selection: NSRange(location: 0, length: 1)))
            guard case let .table(formatted) = editor.document.blocks[0] else {
                return XCTFail("Missing table")
            }
            XCTAssertEqual(formatted.header.cells[1].content, [.strong([.text("B")])])

        }

        func testUIKitHostedTableFormattingFocusGrowthAndUndo() throws {
            let editor = MarkdownTextView(usingTextLayoutManager: true)
            editor.frame = CGRect(x: 0, y: 0, width: 358, height: 600)
            editor.document = MarkdownDocument(markdown: "Before")
            let window = UIWindow(frame: editor.frame)
            window.rootViewController = UIViewController()
            window.rootViewController?.view.addSubview(editor)
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            XCTAssertTrue(editor.becomeFirstResponder())
            editor.selectedRange = NSRange(location: 6, length: 0)
            editor.perform(.insertTable(columns: 2, bodyRows: 1))

            func layout() {
                if let manager = editor.textLayoutManager {
                    manager.ensureLayout(for: manager.documentRange)
                }
                editor.layoutIfNeeded()
            }
            func firstCell() throws -> UITextView {
                layout()
                return try XCTUnwrap(subviews(of: UITextView.self, in: editor).first { $0 !== editor && $0.accessibilityLabel == "Table header, column 1" })
            }
            func table() throws -> MarkdownTable {
                try XCTUnwrap(editor.document.blocks.compactMap { block -> MarkdownTable? in
                    if case let .table(table) = block {
                        return table
                    }
                    return nil
                }.first)
            }
            var cell = try firstCell()
            XCTAssertTrue(cell.isFirstResponder)
            XCTAssertEqual(cell.selectedRange, NSRange(location: 0, length: 0))
            cell.insertText("bold tail")
            cell.selectedRange = NSRange(location: 0, length: 4)
            editor.perform(.toggleInline(.strong))
            cell = try firstCell()
            XCTAssertTrue(cell.isFirstResponder)
            XCTAssertEqual(cell.selectedRange, NSRange(location: 0, length: 4))
            cell.selectedRange = NSRange(location: 5, length: 4)
            editor.perform(.toggleInline(.emphasis))
            cell = try firstCell()
            XCTAssertEqual(cell.text, "bold tail")
            XCTAssertEqual(cell.selectedRange, NSRange(location: 5, length: 4))
            XCTAssertEqual(try table().header.cells[0].content, [.strong([.text("bold")]), .text(" "), .emphasis([.text("tail")])])
            cell.selectedRange = NSRange(location: 9, length: 0)
            editor.perform(.toggleInline(.strong))
            cell.insertText("!")
            XCTAssertTrue(cell.isFirstResponder)
            XCTAssertEqual(cell.selectedRange, NSRange(location: 10, length: 0))
            XCTAssertEqual(cell.textStorage.attribute(.markdownEditorStrong, at: 9, effectiveRange: nil) as? NSNumber, true)

            let beforeRow = editor.document
            let undoManager = try XCTUnwrap(cell.undoManager)
            XCTAssertTrue(undoManager === editor.undoManager, "Cell undo must use the enclosing editor history")
            while undoManager.groupingLevel > 0 {
                undoManager.endUndoGrouping()
            }
            undoManager.removeAllActions()
            let grid = try XCTUnwrap(subviews(of: UIKitMarkdownTableGridView.self, in: editor).first)
            undoManager.beginUndoGrouping()
            editor.perform(.insertTableRow)
            undoManager.endUndoGrouping()
            layout()
            XCTAssertEqual(try table().rows.count, 2)
            XCTAssertTrue(subviews(of: UITextView.self, in: editor).contains { $0 !== editor && $0.isFirstResponder })
            XCTAssertTrue(subviews(of: UIKitMarkdownTableGridView.self, in: editor) == [grid], "Table commands update the grid in place")
            let afterRow = editor.document
            undoManager.undo()
            XCTAssertTrue(undoManager.canRedo, "Undo must register redo before layout")
            XCTAssertTrue(editor.undoManager === undoManager, "Outer editor undo manager identity must remain stable")
            layout()
            XCTAssertTrue(undoManager.canRedo, "Nested cell layout must retain redo")
            XCTAssertEqual(editor.document, beforeRow)
            undoManager.redo()
            layout()
            XCTAssertEqual(editor.document, afterRow)

            cell = try firstCell()
            cell.becomeFirstResponder()
            cell.selectedRange = NSRange(location: cell.textStorage.length, length: 0)
            XCTAssertTrue(subviews(of: UIKitMarkdownTableGridView.self, in: editor) == [grid], "Undo updates the grid in place")
            let initialHeight = grid.bounds.height
            cell.insertText(String(repeating: " wrapping content", count: 12))
            layout()
            XCTAssertGreaterThan(grid.bounds.height, initialHeight)
            XCTAssertGreaterThanOrEqual(grid.bounds.height, grid.intrinsicContentSize.height)
            XCTAssertTrue(editor.becomeFirstResponder())
            editor.selectedRange = NSRange(location: 0, length: 0)
            XCTAssertFalse(editor.editingSession.hasActiveTableSelection)
        }

        func testUIKitTableGrowthInvalidatesOnlyItsAttachmentAndMovesLaterText() throws {
            let editor = MarkdownTextView(usingTextLayoutManager: true)
            editor.frame = CGRect(x: 0, y: 0, width: 358, height: 800)
            editor.document = MarkdownDocument(markdown: "Before\n\n| A | B |\n| - | - |\n| a | b |\n\nAfter")
            let window = UIWindow(frame: editor.frame)
            window.rootViewController = UIViewController()
            window.rootViewController?.view.addSubview(editor)
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            let manager = try XCTUnwrap(editor.textLayoutManager)
            let contentManager = try XCTUnwrap(manager.textContentManager)
            func layout() {
                manager.ensureLayout(for: manager.documentRange)
                editor.layoutIfNeeded()
            }
            func afterTop() throws -> CGFloat {
                let offset = (editor.textStorage.string as NSString).range(of: "After").location
                let location = try XCTUnwrap(contentManager.location(manager.documentRange.location, offsetBy: offset))
                return try XCTUnwrap(manager.textLayoutFragment(for: location)).layoutFragmentFrame.minY
            }
            layout()
            let grid = try XCTUnwrap(subviews(of: UIKitMarkdownTableGridView.self, in: editor).first)
            let cell = try XCTUnwrap(subviews(of: UITextView.self, in: grid).first { $0.accessibilityLabel == "Table row 1, column 1" })
            let attachmentLocation = (editor.textStorage.string as NSString).range(of: "\u{FFFC}").location
            let initialHeight = grid.bounds.height
            let initialAfterTop = try afterTop()

            cell.becomeFirstResponder()
            cell.selectedRange = NSRange(location: cell.textStorage.length, length: 0)
            cell.insertText(String(repeating: " wrapping content", count: 12))
            layout()

            XCTAssertGreaterThan(grid.bounds.height, initialHeight)
            XCTAssertEqual(grid.invalidatedAttachmentRange, NSRange(location: attachmentLocation, length: 1))
            XCTAssertGreaterThanOrEqual(try afterTop() - initialAfterTop, grid.bounds.height - initialHeight - 1)
        }

        func testUIKitUnchangedTableKeepsItsGridWhenRenderedAgain() throws {
            let editor = MarkdownTextView(usingTextLayoutManager: true)
            editor.frame = CGRect(x: 0, y: 0, width: 358, height: 600)
            editor.document = MarkdownDocument(markdown: "> Before\n>\n> | A | B |\n> | - | - |\n> | a | b |\n\nAfter")
            let window = UIWindow(frame: editor.frame)
            window.rootViewController = UIViewController()
            window.rootViewController?.view.addSubview(editor)
            window.makeKeyAndVisible()
            defer { window.isHidden = true }
            let manager = try XCTUnwrap(editor.textLayoutManager)
            func layout() -> [UIKitMarkdownTableGridView] {
                manager.ensureLayout(for: manager.documentRange)
                editor.layoutIfNeeded()
                return subviews(of: UIKitMarkdownTableGridView.self, in: editor)
            }
            let grid = try XCTUnwrap(layout().first)

            // Styling the quoted paragraph renders its whole block, table included, again.
            editor.selectedRange = NSRange(location: 0, length: 6)
            editor.editingSession.perform(.toggleInline(.strong))
            XCTAssertTrue(editor.document.markdown.contains("**Before**"))
            XCTAssertTrue(try XCTUnwrap(layout().first) === grid)
            XCTAssertEqual(layout().count, 1)

            editor.editorTheme = .gitHub
            XCTAssertTrue(try XCTUnwrap(layout().first) === grid)
            XCTAssertEqual(layout().count, 1)
            XCTAssertNotNil(grid.window)
            XCTAssertGreaterThan(grid.bounds.height, 0)
        }

        func testUIKitViewProviderConstructsNativeGrid() throws {
            let attachment = MarkdownTableAttachment(table: makeTable())
            let contentStorage = NSTextContentStorage()
            let provider = try XCTUnwrap(
                attachment.viewProvider(
                    for: nil,
                    location: contentStorage.documentRange.location,
                    textContainer: nil
                )
            )

            XCTAssertTrue(provider is MarkdownTableAttachmentViewProvider)
            XCTAssertNotNil(provider.view)
            XCTAssertTrue(provider.tracksTextAttachmentViewBounds)
        }

        func testUIKitGridMeasuresWrappedHeightBeforeAttachmentLayout() throws {
            let table = MarkdownTable(
                alignments: [.left, .left],
                header: MarkdownTableRow(cells: [
                    MarkdownTableCell(content: [.text("Format")]),
                    MarkdownTableCell(content: [.text("Editing behavior")])
                ]),
                rows: [
                    MarkdownTableRow(cells: [
                        MarkdownTableCell(content: [.text("Strong")]),
                        MarkdownTableCell(content: [.text("Bold text")])
                    ]),
                    MarkdownTableRow(cells: [
                        MarkdownTableCell(content: [.text("Link")]),
                        MarkdownTableCell(content: [.text("A longer destination label that wraps when the available editor width cannot fit the complete cell content on one line")])
                    ])
                ]
            )
            let attachment = MarkdownTableAttachment(table: table)
            let contentStorage = NSTextContentStorage()
            let textContainer = NSTextContainer(size: CGSize(width: 358, height: 1000))
            let provider = try XCTUnwrap(
                attachment.viewProvider(
                    for: nil,
                    location: contentStorage.documentRange.location,
                    textContainer: textContainer
                )
            )
            let rootView = try XCTUnwrap(provider.view)
            rootView.bounds.size = rootView.intrinsicContentSize
            rootView.layoutIfNeeded()

            let cells = subviews(of: UITextView.self, in: rootView)
            XCTAssertEqual(cells.count, 6)
            let formatCell = try XCTUnwrap(cells.first { $0.text == "Format" })
            let wrappingCell = try XCTUnwrap(cells.first { $0.text.hasPrefix("A longer destination") })
            let neighboringCell = try XCTUnwrap(cells.first { $0.text == "Link" })
            XCTAssertGreaterThan(wrappingCell.bounds.width, formatCell.bounds.width)
            XCTAssertGreaterThan(wrappingCell.intrinsicContentSize.height, formatCell.intrinsicContentSize.height)
            XCTAssertEqual(
                wrappingCell.bounds.height,
                wrappingCell.intrinsicContentSize.height,
                accuracy: 0.001
            )
            XCTAssertEqual(neighboringCell.frame.minY, wrappingCell.frame.minY)
            XCTAssertEqual(neighboringCell.bounds.height, wrappingCell.bounds.height, accuracy: 0.001)
            XCTAssertGreaterThan(wrappingCell.bounds.height, formatCell.bounds.height)
            XCTAssertGreaterThan(rootView.intrinsicContentSize.height, formatCell.intrinsicContentSize.height * 3)
            XCTAssertEqual(rootView.bounds.height, rootView.intrinsicContentSize.height, accuracy: 0.001)
        }

        func testUIKitCellTypingKeepsNestedFocusAndSelection() throws {
            let attachment = MarkdownTableAttachment(table: makeTable())
            var reportedSelections: [MarkdownTableCellSelection?] = []
            attachment.controller.configureSelection(nil) { reportedSelections.append($0) }
            let contentStorage = NSTextContentStorage()
            let provider = try XCTUnwrap(
                attachment.viewProvider(
                    for: nil,
                    location: contentStorage.documentRange.location,
                    textContainer: nil
                )
            )
            let rootView = try XCTUnwrap(provider.view)
            rootView.frame.size = rootView.intrinsicContentSize
            let window = UIWindow(frame: CGRect(origin: .zero, size: rootView.frame.size))
            window.rootViewController = UIViewController()
            window.rootViewController?.view.addSubview(rootView)
            window.makeKeyAndVisible()
            rootView.layoutIfNeeded()
            let cell = try XCTUnwrap(
                subviews(of: UITextView.self, in: rootView).first { $0.text == "A" }
            )
            cell.selectedRange = NSRange(location: cell.textStorage.length, length: 0)
            XCTAssertTrue(cell.becomeFirstResponder())

            cell.insertText("2")
            rootView.layoutIfNeeded()

            XCTAssertTrue(cell.isFirstResponder)
            XCTAssertEqual(cell.selectedRange, NSRange(location: 2, length: 0))
            XCTAssertEqual(attachment.controller.source(at: .init(section: .header, column: 0)), "A2")
            XCTAssertEqual(reportedSelections.compactMap(\.self).last?.range, cell.selectedRange)
        }

        func testUIKitReturnInsertsLineBreakInCell() throws {
            let attachment = MarkdownTableAttachment(table: makeTable())
            let contentStorage = NSTextContentStorage()
            let provider = try XCTUnwrap(
                attachment.viewProvider(
                    for: nil,
                    location: contentStorage.documentRange.location,
                    textContainer: nil
                )
            )
            let rootView = try XCTUnwrap(provider.view)
            rootView.frame.size = rootView.intrinsicContentSize
            let window = UIWindow(frame: CGRect(origin: .zero, size: rootView.frame.size))
            window.rootViewController = UIViewController()
            window.rootViewController?.view.addSubview(rootView)
            window.makeKeyAndVisible()
            rootView.layoutIfNeeded()
            let firstCell = try XCTUnwrap(
                subviews(of: UITextView.self, in: rootView).first { $0.text == "A" }
            )
            firstCell.selectedRange = NSRange(location: firstCell.textStorage.length, length: 0)
            XCTAssertTrue(firstCell.becomeFirstResponder())

            firstCell.insertText("\n")

            XCTAssertTrue(firstCell.isFirstResponder)
            XCTAssertEqual(firstCell.text, "A\n")
            XCTAssertEqual(firstCell.selectedRange, NSRange(location: 2, length: 0))
            XCTAssertEqual(
                attachment.controller.table.header.cells[0].content,
                [.text("A"), .html("<br />")]
            )
        }
    #endif

    /// Shows an editor in a window until the test ends.
    private func showEditor(_ markdown: String) -> MarkdownTextView {
        showEditor(MarkdownDocument(markdown: markdown))
    }

    private func showEditor(_ document: MarkdownDocument) -> MarkdownTextView {
        let editor = MarkdownTextView(usingTextLayoutManager: true)
        editor.document = document
        shownWindows.append(show(editor))
        addTeardownBlock { @MainActor in self.closeWindows() }
        layout(editor)
        return editor
    }

    /// Runs one pass of a loop that shows editors, so that their windows don't pile up until the test ends.
    private func closingWindows(_ pass: () throws -> Void) rethrows {
        try autoreleasepool {
            defer { closeWindows() }
            try pass()
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.001))
    }

    private func closeWindows() {
        shownWindows.forEach(hide)
        shownWindows.removeAll()
    }

    /// A two-column table whose only body row has one cell, which parsed Markdown never has.
    private func unevenDocument() -> MarkdownDocument {
        MarkdownDocument(blocks: [.table(MarkdownTable(
            alignments: [.left, .left],
            header: .init(cells: [.init(content: [.text("A")]), .init(content: [.text("B")])]),
            rows: [.init(cells: [.init(content: [.text("a")])])]
        ))])
    }

    /// Waits for a cell image to load, then gives any further request time to start.
    private func waitForLoadedImage(in editor: MarkdownTextView, file: StaticString = #filePath, line: UInt = #line) {
        layout(editor)
        let deadline = Date(timeIntervalSinceNow: 2)
        while loadedImageCount(in: editor) == 0, Date() < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
            layout(editor)
        }
        XCTAssertEqual(loadedImageCount(in: editor), 1, "A cell shows the loaded image", file: file, line: line)
        settle(editor)
    }

    /// Lays out the editor and gives any image request time to start.
    private func settle(_ editor: MarkdownTextView) {
        for _ in 0 ..< 5 {
            layout(editor)
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
        }
        layout(editor)
    }

    private func tableAttachments(in editor: MarkdownTextView) -> [MarkdownTableAttachment] {
        let storage: NSTextStorage? = editor.textStorage
        var attachments: [MarkdownTableAttachment] = []
        storage?.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage?.length ?? 0)) { value, _, _ in
            if let attachment = value as? MarkdownTableAttachment {
                attachments.append(attachment)
            }
        }
        return attachments
    }

    private func cellTheme(fontName: String, size: CGFloat, color: PlatformColor) -> MarkdownEditorTheme {
        let font = PlatformFont(name: fontName, size: size) ?? .systemFont(ofSize: size)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        return MarkdownEditorTheme(
            bodyAttributes: attributes,
            headingAttributes: [:],
            codeAttributes: attributes,
            sourceAttributes: attributes,
            linkAttributes: [:],
            objectPlaceholderAttributes: attributes
        )
    }

    private func sizingTable() -> MarkdownTable {
        MarkdownTable(
            alignments: [.left, .left],
            header: .init(cells: [.init(content: [.text("A wide header")]), .init(content: [.text("Another wide header")])]),
            rows: [.init(cells: [.init(content: [.text("a")]), .init(content: [.text("a"), .html("<br />"), .text("b"), .html("<br />"), .text("c")])])]
        )
    }

    private func makeTable() -> MarkdownTable {
        MarkdownTable(
            alignments: [.left, .right],
            header: MarkdownTableRow(cells: [
                MarkdownTableCell(content: [.text("A")]),
                MarkdownTableCell(content: [.text("B")])
            ]),
            rows: [MarkdownTableRow(cells: [
                MarkdownTableCell(content: [.text("1")]),
                MarkdownTableCell(content: [.text("2")])
            ])]
        )
    }

    /// Cells in the order they are shown, row by row.
    private func rowsFromTheTop<Cell: PlatformView>(of cells: [Cell]) -> [[Cell]] {
        Dictionary(grouping: cells, by: \.frame.minY)
            .sorted { $0.key < $1.key }
            .map { $0.value.sorted { $0.frame.minX < $1.frame.minX } }
    }

    /// Removes the node identifiers each projection assigns, which differ between grids.
    private func withoutNodeIDs(_ text: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        result.removeAttribute(.markdownEditorNodeID, range: NSRange(location: 0, length: result.length))
        return result
    }

    #if os(macOS)
        private func makeGrid(for attachment: MarkdownTableAttachment) throws -> NSView {
            let provider = try XCTUnwrap(attachment.viewProvider(
                for: nil,
                location: NSTextContentStorage().documentRange.location,
                textContainer: NSTextContainer(size: NSSize(width: 260, height: 1000))
            ))
            return try XCTUnwrap(provider.view)
        }

        private func gridCells(in rootView: NSView) -> [[NSTextView]] {
            guard let grid = firstSubview(of: AppKitMarkdownTableGridView.self, in: rootView) else {
                return []
            }
            grid.layoutSubtreeIfNeeded()
            return rowsFromTheTop(of: grid.subviews.compactMap { $0 as? NSTextView })
        }

        private func gridText(in rootView: NSView) -> [[NSAttributedString]] {
            gridCells(in: rootView).map { $0.map { withoutNodeIDs($0.attributedString()) } }
        }

        private func gridDescription(_ rootView: NSView) -> [String] {
            rootView.frame.size = rootView.intrinsicContentSize
            rootView.layoutSubtreeIfNeeded()
            return ["\(rootView.frame.size)"] + gridCells(in: rootView).map { row in
                row.map { cell in
                    "\(cell.string) \(cell.alignment.rawValue) \(cell.accessibilityLabel() ?? "") \(cell.frame)"
                }.joined(separator: " | ")
            }
        }

        /// The labels of a grid's cells in the order that assistive technologies read them.
        private func cellLabels(in grid: NSView) -> [String?] {
            grid.subviews.map { $0.accessibilityLabel() }
        }

        /// Shows an editor in a scroll view as high as a few rows of a table.
        private func showInScrollView(_ markdown: String) -> MarkdownTextView {
            let frame = NSRect(x: 0, y: 0, width: 400, height: 200)
            let editor = MarkdownTextView(usingTextLayoutManager: true)
            editor.frame = frame
            editor.isVerticallyResizable = true
            editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            let scrollView = NSScrollView(frame: frame)
            scrollView.documentView = editor
            let window = TestWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = scrollView
            window.makeKeyAndOrderFront(nil)
            addTeardownBlock { @MainActor in window.orderOut(nil) }
            editor.document = MarkdownDocument(markdown: markdown)
            layout(editor)
            return editor
        }

        private func show(_ editor: MarkdownTextView) -> NSWindow {
            editor.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
            let window = TestWindow(contentRect: editor.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = editor
            window.makeKeyAndOrderFront(nil)
            return window
        }

        private func hide(_ window: NSWindow) {
            window.orderOut(nil)
            window.contentView = nil
        }

        private func layout(_ editor: MarkdownTextView) {
            if let manager = editor.textLayoutManager {
                manager.ensureLayout(for: manager.documentRange)
            }
            editor.layoutSubtreeIfNeeded()
        }

        private func tableGrids(in editor: MarkdownTextView) -> [NSView] {
            subviews(of: AppKitMarkdownTableGridView.self, in: editor)
        }

        private func cellView(_ label: String, in editor: MarkdownTextView) -> NSTextView? {
            subviews(of: NSTextView.self, in: editor).first { $0 !== editor && $0.accessibilityLabel() == label }
        }

        private func cellText(_ label: String, in editor: MarkdownTextView) -> NSAttributedString? {
            cellView(label, in: editor)?.attributedString()
        }

        private func focus(_ cell: NSTextView, selecting range: NSRange) {
            cell.window?.makeFirstResponder(cell)
            cell.setSelectedRange(range)
        }

        private func typeText(_ text: String, into cell: NSTextView) {
            cell.insertText(text, replacementRange: cell.selectedRange())
        }

        /// Shows the editor below another text view in the same window.
        private func showBesideOtherTextView(_ editor: MarkdownTextView) -> (NSWindow, NSTextView) {
            editor.frame = NSRect(x: 0, y: 100, width: 600, height: 400)
            let other = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 100))
            other.string = "other"
            let content = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 500))
            content.addSubview(other)
            content.addSubview(editor)
            let window = TestWindow(contentRect: content.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = content
            window.makeKeyAndOrderFront(nil)
            return (window, other)
        }

        private func makeFirstResponder(_ view: NSView) {
            view.window?.makeFirstResponder(view)
        }

        private func isFirstResponder(_ view: NSView) -> Bool {
            view.window?.firstResponder === view
        }

        private func selectedRange(of cell: NSTextView) -> NSRange {
            cell.selectedRange()
        }

        private func cellLength(_ cell: NSTextView) -> Int {
            cell.string.utf16.count
        }

        /// Pastes from a private pasteboard, as the paste command does from the general one.
        private func paste(_ payload: MarkdownClipboardPayload, into cell: NSTextView) throws {
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            pasteboard.clearContents()
            if let markdown = payload.markdown {
                pasteboard.setString(markdown, forType: NSPasteboard.PasteboardType("net.daringfireball.markdown"))
            }
            if let plainText = payload.plainText {
                pasteboard.setString(plainText, forType: .string)
            }
            XCTAssertTrue(cell.readSelection(from: pasteboard))
        }

        /// Copies to a private pasteboard, as the copy command does to the general one.
        private func copiedPayload(from cell: NSTextView) throws -> MarkdownClipboardPayload {
            let pasteboard = NSPasteboard.withUniqueName()
            defer { pasteboard.releaseGlobally() }
            XCTAssertTrue(cell.writeSelection(to: pasteboard, types: cell.writablePasteboardTypes))
            return try XCTUnwrap(MarkdownEditorClipboard.read(from: pasteboard))
        }

        private func pressTab(in cell: NSTextView) {
            cell.doCommand(by: #selector(NSResponder.insertTab(_:)))
        }

        private func loadedImageCount(in editor: MarkdownTextView) -> Int {
            tableGrids(in: editor).flatMap { subviews(of: NSImageView.self, in: $0) }.count { $0.image != nil }
        }

        private func subviews<View: NSView>(of type: View.Type, in rootView: NSView) -> [View] {
            let current = (rootView as? View).map { [$0] } ?? []
            return current + rootView.subviews.flatMap { self.subviews(of: type, in: $0) }
        }

        private func firstSubview<View: NSView>(of type: View.Type, in rootView: NSView) -> View? {
            if let view = rootView as? View {
                return view
            }
            return rootView.subviews.lazy.compactMap { self.firstSubview(of: type, in: $0) }.first
        }

    #elseif canImport(UIKit)
        private func makeGrid(for attachment: MarkdownTableAttachment) throws -> UIView {
            let provider = try XCTUnwrap(attachment.viewProvider(
                for: nil,
                location: NSTextContentStorage().documentRange.location,
                textContainer: NSTextContainer(size: CGSize(width: 260, height: 1000))
            ))
            return try XCTUnwrap(provider.view)
        }

        private func gridCells(in rootView: UIView) -> [[UITextView]] {
            guard let grid = subviews(of: UIKitMarkdownTableGridView.self, in: rootView).first else {
                return []
            }
            grid.layoutIfNeeded()
            return rowsFromTheTop(of: grid.subviews.compactMap { $0 as? UITextView })
        }

        private func gridText(in rootView: UIView) -> [[NSAttributedString]] {
            gridCells(in: rootView).map { $0.map { withoutNodeIDs($0.attributedText) } }
        }

        private func gridDescription(_ rootView: UIView) -> [String] {
            rootView.bounds.size = rootView.intrinsicContentSize
            rootView.layoutIfNeeded()
            return ["\(rootView.bounds.size)"] + gridCells(in: rootView).map { row in
                row.map { cell in
                    "\(cell.text ?? "") \(cell.textAlignment.rawValue) \(cell.accessibilityLabel ?? "") \(cell.frame)"
                }.joined(separator: " | ")
            }
        }

        /// The labels of a grid's cells in the order that assistive technologies read them.
        private func cellLabels(in grid: UIView) -> [String?] {
            grid.subviews.map(\.accessibilityLabel)
        }

        private func show(_ editor: MarkdownTextView) -> UIWindow {
            editor.frame = CGRect(x: 0, y: 0, width: 358, height: 600)
            let window = UIWindow(frame: editor.frame)
            window.rootViewController = UIViewController()
            window.rootViewController?.view.addSubview(editor)
            window.makeKeyAndVisible()
            return window
        }

        private func hide(_ window: UIWindow) {
            window.isHidden = true
        }

        private func layout(_ editor: MarkdownTextView) {
            if let manager = editor.textLayoutManager {
                manager.ensureLayout(for: manager.documentRange)
            }
            editor.layoutIfNeeded()
        }

        private func tableGrids(in editor: MarkdownTextView) -> [UIView] {
            subviews(of: UIKitMarkdownTableGridView.self, in: editor)
        }

        private func cellView(_ label: String, in editor: MarkdownTextView) -> UITextView? {
            subviews(of: UITextView.self, in: editor).first { $0 !== editor && $0.accessibilityLabel == label }
        }

        private func cellText(_ label: String, in editor: MarkdownTextView) -> NSAttributedString? {
            cellView(label, in: editor)?.attributedText
        }

        private func focus(_ cell: UITextView, selecting range: NSRange) {
            cell.becomeFirstResponder()
            cell.selectedRange = range
        }

        private func typeText(_ text: String, into cell: UITextView) {
            cell.insertText(text)
        }

        /// Shows the editor below another text view in the same window.
        private func showBesideOtherTextView(_ editor: MarkdownTextView) -> (UIWindow, UITextView) {
            editor.frame = CGRect(x: 0, y: 100, width: 358, height: 500)
            let other = UITextView(frame: CGRect(x: 0, y: 0, width: 358, height: 100))
            other.text = "other"
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 358, height: 600))
            window.rootViewController = UIViewController()
            window.rootViewController?.view.addSubview(other)
            window.rootViewController?.view.addSubview(editor)
            window.makeKeyAndVisible()
            return (window, other)
        }

        private func makeFirstResponder(_ view: UIView) {
            view.becomeFirstResponder()
        }

        private func isFirstResponder(_ view: UIView) -> Bool {
            view.isFirstResponder
        }

        private func selectedRange(of cell: UITextView) -> NSRange {
            cell.selectedRange
        }

        private func cellLength(_ cell: UITextView) -> Int {
            cell.textStorage.length
        }

        private func paste(_ payload: MarkdownClipboardPayload, into cell: UITextView) throws {
            let pasteboard = try usePrivatePasteboard(for: cell)
            pasteboard.items = [
                [UTType.markdown.identifier: payload.markdown, UTType.plainText.identifier: payload.plainText].compactMapValues(\.self)
            ]
            cell.paste(nil)
        }

        private func copiedPayload(from cell: UITextView) throws -> MarkdownClipboardPayload {
            let pasteboard = try usePrivatePasteboard(for: cell)
            cell.copy(nil)
            return try XCTUnwrap(MarkdownEditorClipboard.read(from: pasteboard))
        }

        /// Makes a cell's editor copy to and paste from a new pasteboard until the test ends.
        private func usePrivatePasteboard(for cell: UITextView) throws -> UIPasteboard {
            let pasteboard = UIPasteboard.withUniqueName()
            let name = pasteboard.name
            addTeardownBlock { @MainActor in UIPasteboard.remove(withName: name) }
            let editor = sequence(first: cell as UIView, next: \.superview).lazy.compactMap { $0 as? MarkdownTextView }.first
            try XCTUnwrap(editor).pasteboard = pasteboard
            return pasteboard
        }

        private func pressTab(in cell: UITextView) {
            let tab = cell.keyCommands?.first { $0.input == "\t" && $0.modifierFlags.isEmpty }
            if let action = tab?.action {
                cell.perform(action)
            }
        }

        private func loadedImageCount(in editor: MarkdownTextView) -> Int {
            tableGrids(in: editor).flatMap { subviews(of: UIImageView.self, in: $0) }.count { $0.image != nil }
        }

        private func subviews<View: UIView>(of type: View.Type, in rootView: UIView) -> [View] {
            let current = (rootView as? View).map { [$0] } ?? []
            return current + rootView.subviews.flatMap { self.subviews(of: type, in: $0) }
        }

    #endif

}

@MainActor private final class RecordingImageProvider: MarkdownEditorImageProvider {
    private(set) var requests: [URL] = []

    func image(for url: URL) async throws -> MarkdownEditorPlatformImage {
        requests.append(url)
        #if os(macOS)
            return NSImage(size: NSSize(width: 4, height: 4), flipped: false) { rect in
                NSColor.systemBlue.setFill()
                rect.fill()
                return true
            }
        #else
            return UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { context in
                UIColor.systemBlue.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
            }
        #endif
    }
}
