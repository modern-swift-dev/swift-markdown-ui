#if os(iOS) || os(macOS)
    @testable import MarkdownUI
    import SwiftUI
    import XCTest

    @MainActor final class TableDecorationTests: XCTestCase {
        func testCachedExtentsMatchCellUnionsIncludingReversedColumnsAndGaps() {
            for reversed in [false, true] {
                var resolutions = 0
                let bounds = TableBounds(rowCount: 40, columnCount: 8, bounds: CGRect(x: 0, y: 0, width: 500, height: 1000)) { row, column in
                    resolutions += 1
                    let x = CGFloat(reversed ? 7 - column : column) * 60 + 2
                    return CGRect(x: x, y: CGFloat(row) * 25 + 2, width: CGFloat(40 + column), height: CGFloat(15 + row % 4))
                }
                XCTAssertEqual(resolutions, 320)
                for _ in 0 ..< 10 {
                    for row in 0 ..< bounds.rowCount {
                        let legacy = (0 ..< bounds.columnCount).map { bounds.bounds(forRow: row, column: $0) }.reduce(.null, CGRectUnion)
                        XCTAssertEqual(bounds.bounds(forRow: row), legacy)
                    }
                    for column in 0 ..< bounds.columnCount {
                        let legacy = (0 ..< bounds.rowCount).map { bounds.bounds(forRow: $0, column: column) }.reduce(.null, CGRectUnion)
                        XCTAssertEqual(bounds.bounds(forColumn: column), legacy)
                    }
                }
                XCTAssertEqual(resolutions, 320, "Row and column queries must reuse the resolved cell geometry")
            }
        }

        func testEmptyExtentsRemainNull() {
            let noColumns = TableBounds(rowCount: 1, columnCount: 0, bounds: .zero) { _, _ in nil }
            let noRows = TableBounds(rowCount: 0, columnCount: 1, bounds: .zero) { _, _ in nil }
            XCTAssertTrue(noColumns.bounds(forRow: 0).isNull)
            XCTAssertTrue(noRows.bounds(forColumn: 0).isNull)
        }

        func testEmptyTableDimensionsHaveNoInternalBorders() {
            for (rowCount, columnCount) in [(0, 0), (0, 3), (3, 0), (1, 1)] {
                let bounds = TableBounds(rowCount: rowCount, columnCount: columnCount, bounds: .zero) { _, _ in .zero }
                XCTAssertTrue(TableBorderSelector.insideHorizontalBorders.rectangles(bounds, 1).isEmpty)
                XCTAssertTrue(TableBorderSelector.insideVerticalBorders.rectangles(bounds, 1).isEmpty)
                XCTAssertTrue(TableBorderSelector.insideBorders.rectangles(bounds, 1).isEmpty)
            }
        }

        func testPublicTableBuilderAcceptsNoColumns() throws {
            let view = MarkdownView {
                TextTable([1, 2, 3]) {
                    if false {
                        TextTableColumn(title: "Value") { (value: Int) in String(value) }
                    }
                }
            }
            _ = try render(view)
        }

        func testOnlyBuiltInClearSkipsCellBackgrounds() {
            guard case .clear = TableBackgroundStyle.clear.background else {
                return XCTFail("The built-in clear style must bypass cell background construction")
            }
            let customClear = TableBackgroundStyle { _, _ in Color.clear }
            guard case .custom = customClear.background else {
                return XCTFail("Custom closures must retain per-cell evaluation")
            }
            let alternatingClear = TableBackgroundStyle.alternatingRows(Color.clear, Color.clear)
            guard case .custom = alternatingClear.background else {
                return XCTFail("Alternating styles must retain their custom rendering semantics")
            }
        }

        func testBuiltInClearMatchesTransparentCustomBackgroundPixels() throws {
            let actual = try render(
                DecorationFixture(legacy: false)
                    .markdownTableBackgroundStyle(.clear)
            )
            let expected = try render(
                DecorationFixture(legacy: false)
                    .markdownTableBackgroundStyle(TableBackgroundStyle { _, _ in Color.clear })
            )
            XCTAssertEqual(actual.width, expected.width)
            XCTAssertEqual(actual.height, expected.height)
            let actualData = try pixels(actual)
            let expectedData = try pixels(expected)
            XCTAssertTrue(actualData.contains { $0 != 0 }, "Clear cell backgrounds must preserve the table's visible borders")
            XCTAssertEqual(actualData, expectedData)
        }

        func testSharedBoundsMatchLegacyDecorationPixelsWithCustomStylesAndRTL() throws {
            let selectors: [TableBorderSelector] = [.allBorders, .insideBorders, .horizontalBorders, .outsideBorders]
            let strokes = [StrokeStyle(lineWidth: 1), StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round, dash: [4, 2], dashPhase: 1)]
            let background = TableBackgroundStyle { row, column in
                LinearGradient(
                    colors: [Color.blue.opacity(row == 0 ? 0.8 : 0.3), Color.orange.opacity(column == 0 ? 0.8 : 0.2)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
            for direction in [LayoutDirection.leftToRight, .rightToLeft] {
                for selector in selectors {
                    for stroke in strokes {
                        let border = TableBorderStyle(selector, color: .purple.opacity(0.55), strokeStyle: stroke)
                        let actual = try render(
                            DecorationFixture(legacy: false)
                                .markdownTableBackgroundStyle(background)
                                .markdownTableBorderStyle(border)
                                .environment(\.layoutDirection, direction)
                        )
                        let expected = try render(
                            DecorationFixture(legacy: true)
                                .markdownTableBackgroundStyle(background)
                                .markdownTableBorderStyle(border)
                                .environment(\.layoutDirection, direction)
                        )
                        XCTAssertEqual(actual.width, expected.width)
                        XCTAssertEqual(actual.height, expected.height)
                        let actualData = try pixels(actual)
                        let expectedData = try pixels(expected)
                        XCTAssertTrue(actualData.contains { $0 != 0 }, "The comparison must render visible decoration, not two transparent images")
                        XCTAssertEqual(actualData, expectedData)
                    }
                }
            }
        }

        func testRightToLeftBackgroundsAndDividersFollowTheirColumns() async throws {
            let colors = TableBackgroundStyle { _, column in [Color.pureRed, .pureGreen, .pureBlue][column] }
            // Mirrored table: column 2 (80 points) is leftmost at x 2...82, column 0 (20 points) is at 126...146.
            let backgrounds = try await RenderedImage.hosted(
                boxes(.init(.outsideBorders, color: .black, width: 2), background: colors)
                    .environment(\.layoutDirection, .rightToLeft),
                width: 148, height: 60
            )
            XCTAssertEqual(backgrounds.rgb(10, 10), [0, 0, 255])
            XCTAssertEqual(backgrounds.rgb(100, 10), [0, 255, 0])
            XCTAssertEqual(backgrounds.rgb(136, 10), [255, 0, 0], "Column 0's background must be behind column 0")

            let dividers = try await RenderedImage.hosted(
                boxes(.init(.insideVerticalBorders, color: .black, width: 2)).environment(\.layoutDirection, .rightToLeft),
                width: 148, height: 60
            )
            XCTAssertEqual(dividers.ink(0 ..< 148, 10 ..< 11), [82, 83, 124, 125], "Dividers belong between the columns")
        }

        func testWrappedLinesFollowTheColumnAlignment() async throws {
            let recorder = BorderRecorder()
            let bitmap = try await RenderedImage.hosted(
                MarkdownView("| C | R |\n|:---:|---:|\n| aaaaaaaaaaaaaaaaaaa b | aaaaaaaaaaaaaaaaaaa b |")
                    .markdownBlockStyle(\.table) { $0.label.fixedSize(horizontal: false, vertical: true) }
                    .markdownTextStyle(\.text) { FontSize(13) }
                    .markdownTableBorderStyle(.init(recording(.outsideBorders, recorder), color: .white))
                    .frame(width: 280, alignment: .leading),
                width: 280, height: 120
            )
            for column in 0 ... 1 {
                let cell = try XCTUnwrap(recorder.bounds).bounds(forRow: 1, column: column)
                let x = Int(cell.minX) + 1 ..< Int(cell.maxX) - 1
                let first = bitmap.ink(x, Int(cell.minY) ..< Int(cell.midY))
                let last = bitmap.ink(x, Int(cell.midY) ..< Int(cell.maxY))
                XCTAssertGreaterThan(
                    try XCTUnwrap(last.first), try XCTUnwrap(first.first) + 10,
                    "The short last line of column \(column) must not be left aligned"
                )
            }
        }

        func testInnerBordersAppearInExportedImagesAndPDFs() throws {
            // The table is 144 points wide, 43 high, and has two columns of dividers and one line below the header.
            let borders: [(String, TableBorderSelector, inkCount: Int)] = [
                ("inside horizontal", .insideHorizontalBorders, 144), ("inside vertical", .insideVerticalBorders, 2 * 43),
                ("horizontal", .horizontalBorders, 3 * 144), ("outside", .outsideBorders, 2 * 144 + 2 * 41)
            ]
            for (name, selector, inkCount) in borders {
                let view = boxes(.init(selector, color: .black, width: 1))
                XCTAssertEqual(try Bitmap(RenderedImage.render(view.background(Color.white))).inkCount, inkCount, name)
                XCTAssertEqual(try Bitmap(printed(view, width: 148, height: 60)).inkCount, inkCount, name)
            }
        }

        func testTextStaysVisibleInTablesWithManyColumns() async throws {
            for theme in [Theme.basic, .gitHub, .docC] {
                for columns in [6, 13, 20] {
                    let bitmap = try await RenderedImage.hosted(
                        MarkdownView(table(columns: columns, header: "Col", cell: "value")).markdownTheme(theme)
                            .markdownTableBorderStyle(.init(color: .white))
                            .frame(width: 340, alignment: .leading),
                        width: 340, height: 500
                    )
                    XCTAssertGreaterThan(bitmap.inkCount, 500, "\(columns) columns")
                }
            }
        }

        func testTablesOnlyOutgrowTheirContainerWhenTheirTextWouldDisappear() throws {
            /// Whether a table fits, except for the few points that glyphs take beyond their share when text wraps.
            func fits(
                _ markdown: String, _ theme: Theme, width: CGFloat = 340, size: DynamicTypeSize = .large
            ) throws -> Bool {
                let recorder = BorderRecorder()
                let view = recordedTable(markdown, theme, recorder).dynamicTypeSize(size)
                _ = try RenderedImage.render(view, width: width)
                return try XCTUnwrap(recorder.bounds).bounds.width <= width + 5
            }
            XCTAssertTrue(try fits(table(columns: 7, header: "Col", cell: "value"), .gitHub))
            XCTAssertTrue(try fits(table(columns: 8, header: "Col", cell: "value"), .gitHub))
            XCTAssertTrue(try fits(table(columns: 10, header: "", cell: ""), .gitHub))
            XCTAssertFalse(try fits(table(columns: 13, header: "Col", cell: "value"), .gitHub))
            // Empty columns leave their share to the others.
            let halfEmpty = "|" + String(repeating: " 12 | |", count: 5) + " |\n|" + String(repeating: "---|", count: 11)
            XCTAssertTrue(try fits(halfEmpty, .gitHub))
            // Large text needs more space than its share of a narrow container long before it disappears.
            let short = { self.table(columns: $0, header: "Col", cell: "value") }
            XCTAssertTrue(try fits(short(3), .basic, width: 361, size: .accessibility5))
            XCTAssertTrue(try fits(short(4), .basic, width: 342, size: .accessibility3))
        }

        func testTablesWithManyColumnsDoNotMoveTheRestOfTheDocument() async throws {
            let paragraph = "A paragraph before the table."
            for theme in [Theme.basic, .gitHub, .docC] {
                for direction in [LayoutDirection.leftToRight, .rightToLeft] {
                    let views = [paragraph, paragraph + "\n\n" + table(columns: 20, header: "Col", cell: "value")].map {
                        // The frame centers content that is wider, like a vertical scroll view.
                        MarkdownView($0).markdownTheme(theme)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(width: 340)
                            .environment(\.layoutDirection, direction)
                    }
                    let alone = try await RenderedImage.hosted(views[0], width: 340, height: 500)
                    let document = try await RenderedImage.hosted(views[1], width: 340, height: 500)
                    let paragraphInk = alone.ink(0 ..< 340, 0 ..< 18)
                    XCTAssertFalse(paragraphInk.isEmpty)
                    XCTAssertEqual(document.ink(0 ..< 340, 0 ..< 18), paragraphInk, "\(direction)")

                    let firstColumn = direction == .leftToRight ? 8 ..< 36 : 304 ..< 332
                    XCTAssertGreaterThan(document.ink(firstColumn, 40 ..< 500).count, 8, "\(direction)")
                }
            }
        }

        func testExportedTablesWithFixedSizeCellsKeepAllTheirColumns() throws {
            let boxes = MarkdownView(table(columns: 5, header: "A", cell: "1"))
                .markdownBlockStyle(\.table) { $0.label }
                .markdownBlockStyle(\.tableCell) { _ in Color.clear.frame(width: 100, height: 20) }
            XCTAssertEqual(try RenderedImage.render(boxes, width: 340).width, 5 * 100 + 6)
        }

        func testTablesWithoutAProposedWidthShowTheTextOfAllColumns() throws {
            for theme in [Theme.basic, .gitHub, .docC] {
                let recorder = BorderRecorder()
                let view = recordedTable(table(columns: 20, header: "Col", cell: "value"), theme, recorder)
                let bitmap = try Bitmap(RenderedImage.render(view.background(Color.white)))
                let bounds = try XCTUnwrap(recorder.bounds)
                for column in 0 ..< 20 {
                    for row in 0 ..< 2 {
                        let cell = bounds.bounds(forRow: row, column: column)
                        XCTAssertLessThanOrEqual(cell.maxX, CGFloat(bitmap.width))
                        let ink = bitmap.ink(Int(cell.minX) + 2 ..< Int(cell.maxX) - 2, Int(cell.minY) + 2 ..< Int(cell.maxY) - 2)
                        XCTAssertGreaterThan(ink.count, 15, "Row \(row), column \(column)")
                    }
                }
            }
        }

        func testColumnsWithoutAnAlignmentInheritTheTextAlignment() async throws {
            let recorder = BorderRecorder()
            let bitmap = try await RenderedImage.hosted(
                MarkdownView("| A | B |\n|---|:---|\n| aaaaaaaaaaaaaaaaaaa b | aaaaaaaaaaaaaaaaaaa b |")
                    .markdownBlockStyle(\.table) { $0.label.fixedSize(horizontal: false, vertical: true) }
                    .markdownTextStyle(\.text) { FontSize(13) }
                    .markdownTableBorderStyle(.init(recording(.outsideBorders, recorder), color: .white))
                    .multilineTextAlignment(.center),
                width: 280, height: 120
            )
            let indents = try (0 ... 1).map { column in
                let cell = try XCTUnwrap(recorder.bounds).bounds(forRow: 1, column: column)
                let x = Int(cell.minX) + 1 ..< Int(cell.maxX) - 1
                let first = bitmap.ink(x, Int(cell.minY) ..< Int(cell.midY))
                let last = bitmap.ink(x, Int(cell.midY) ..< Int(cell.maxY))
                return try XCTUnwrap(last.first) - XCTUnwrap(first.first)
            }
            XCTAssertGreaterThan(indents[0], 10, "A plain column keeps the inherited alignment")
            XCTAssertLessThan(indents[1], 5, "A left-aligned column doesn't")
        }

        func testBorderWidthSetInTheThemeDoesNotCoverTheCells() async throws {
            let recorder = BorderRecorder()
            _ = try await RenderedImage.hosted(
                MarkdownView("| A | B |\n|---|---|\n| 1 | 2 |")
                    .markdownBlockStyle(\.tableCell) { _ in Color.clear.frame(width: 40, height: 20) }
                    .markdownBlockStyle(\.table) { configuration in
                        configuration.label
                            .markdownTableBorderStyle(.init(self.recording(.allBorders, recorder), color: .blue, width: 8))
                    },
                width: 160, height: 90
            )
            let bounds = try XCTUnwrap(recorder.bounds)
            XCTAssertEqual(bounds.bounds(forRow: 0, column: 0).origin, CGPoint(x: 8, y: 8))
            XCTAssertEqual(bounds.bounds.size, CGSize(width: 104, height: 64))
            XCTAssertTrue(recorder.rectangles.allSatisfy(bounds.bounds.contains), "Borders must not stick out of the table")
        }

        func testDashedInnerBordersKeepTheirGaps() async throws {
            for size in [CGFloat(50), 53, 56] {
                let recorder = BorderRecorder()
                let border = TableBorderStyle(
                    recording(.insideHorizontalBorders, recorder), color: .black, strokeStyle: .init(lineWidth: 2, dash: [8, 8])
                )
                let bitmap = try await RenderedImage.hosted(
                    MarkdownView("| A | B |\n|---|---|\n| 1 | 2 |")
                        .markdownBlockStyle(\.table) { $0.label }
                        .markdownBlockStyle(\.tableCell) { _ in Color.clear.frame(width: size, height: size) }
                        .markdownTableBorderStyle(border),
                    width: 140, height: 140
                )
                let line = try XCTUnwrap(recorder.rectangles.first)
                let painted = bitmap.ink(0 ..< Int(line.width), Int(line.midY) ..< Int(line.midY) + 1).count
                XCTAssertEqual(Double(painted) / line.width, 0.5, accuracy: 0.1, "8 points on and 8 off paint half of the line")
            }
        }

        func testRemovingTheCellsOfARowOrColumnKeepsTheOtherDividers() async throws {
            let hidden: [(String, @Sendable (Int, Int) -> Bool, lines: Int)] = [
                ("none", { _, _ in false }, 4), ("header", { row, _ in row == 0 }, 3), ("last column", { _, column in column == 2 }, 3)
            ]
            for (name, isHidden, lines) in hidden {
                let recorder = BorderRecorder()
                let bitmap = try await RenderedImage.hosted(
                    MarkdownView("| A | B | C |\n|---|---|---|\n| 1 | 2 | 3 |\n| 4 | 5 | 6 |")
                        .markdownBlockStyle(\.table) { $0.label }
                        .markdownBlockStyle(\.tableCell) { configuration in
                            if !isHidden(configuration.row, configuration.column) {
                                Color.clear.frame(width: 40, height: 20)
                            }
                        }
                        .markdownTableBackgroundStyle(TableBackgroundStyle { _, _ in Color.white })
                        .markdownTableBorderStyle(.init(recording(.insideBorders, recorder), color: .black, width: 2)),
                    width: 160, height: 100
                )
                XCTAssertEqual(recorder.rectangles.count, lines, name)
                XCTAssertTrue(recorder.rectangles.allSatisfy { $0.width < 160 && $0.height < 100 }, name)
                XCTAssertGreaterThan(bitmap.inkCount, 0, name)
            }
        }

        func testTranslucentBordersHaveOneTone() async throws {
            let bitmap = try await RenderedImage.hosted(
                MarkdownView("| A | B |\n|---|---|\n| 1 | 2 |")
                    .markdownBlockStyle(\.table) { $0.label }
                    .markdownBlockStyle(\.tableCell) { _ in Color.clear.frame(width: 40, height: 40) }
                    .markdownTableBorderStyle(.init(color: .black.opacity(0.5))),
                width: 100, height: 100
            )
            let line = bitmap.rgb(20, 41)
            XCTAssertNotEqual(line, [255, 255, 255])
            XCTAssertEqual(bitmap.rgb(41, 41), line, "crossing")
            XCTAssertEqual(bitmap.rgb(0, 20), line, "outside border")
            XCTAssertEqual(bitmap.rgb(0, 41), line, "junction with the outside border")
        }

        /// A table with the cells of a theme that records its bounds.
        private func recordedTable(_ markdown: String, _ theme: Theme, _ recorder: BorderRecorder) -> some View {
            MarkdownView(markdown)
                .markdownBlockStyle(\.table) { $0.label.fixedSize(horizontal: false, vertical: true) }
                .markdownTableBorderStyle(.init(recording(.allBorders, recorder), color: .white))
                .markdownTheme(theme)
        }

        /// A header and one row with numbered cells, such as `| Col1 | Col2 |`.
        private func table(columns: Int, header: String, cell: String) -> String {
            let row = { (text: String) in "|" + (1 ... columns).map { " \(text)\($0) |" }.joined() }
            return row(header) + "\n|" + String(repeating: "---|", count: columns) + "\n" + row(cell)
        }

        /// A header and one row whose cells are empty boxes 20, 40 and 80 points wide and 20 points high.
        private func boxes(_ border: TableBorderStyle, background: TableBackgroundStyle = .clear) -> some View {
            MarkdownView("| A | B | C |\n|---|---|---|\n| 1 | 2 | 3 |")
                .markdownBlockStyle(\.table) { $0.label }
                .markdownBlockStyle(\.tableCell) { configuration in
                    Color.clear.frame(width: [20, 40, 80][configuration.column], height: 20)
                }
                .markdownTableBorderStyle(border)
                .markdownTableBackgroundStyle(background)
        }

        private func recording(_ selector: TableBorderSelector, _ recorder: BorderRecorder) -> TableBorderSelector {
            TableBorderSelector(components: selector.components) { bounds, width in
                recorder.bounds = bounds
                recorder.rectangles = selector.rectangles(bounds, width)
                return recorder.rectangles
            }
        }

        /// Renders a view to a PDF page and draws the page on white at scale 1.
        private func printed(_ view: some View, width: Int, height: Int) throws -> CGImage {
            let data = NSMutableData()
            var page = CGRect(x: 0, y: 0, width: width, height: height)
            let document = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &page, nil))
            ImageRenderer(content: view).render { _, draw in
                document.beginPDFPage(nil)
                draw(document)
                document.endPDFPage()
                document.closePDF()
            }
            let canvas = try XCTUnwrap(CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            canvas.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            canvas.fill(page)
            canvas.drawPDFPage(try XCTUnwrap(CGPDFDocument(XCTUnwrap(CGDataProvider(data: data)))?.page(at: 1)))
            return try XCTUnwrap(canvas.makeImage())
        }

        private func render(_ view: some View) throws -> CGImage {
            let renderer = ImageRenderer(content: view.padding(4).fixedSize().environment(\.colorScheme, .light))
            renderer.scale = 2
            return try XCTUnwrap(renderer.cgImage)
        }

        private func pixels(_ image: CGImage) throws -> Data {
            // Compare visible pixels, excluding ImageRenderer's backing-buffer padding.
            let context = try XCTUnwrap(CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.clear(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return Data(bytes: try XCTUnwrap(context.data), count: image.width * image.height * 4)
        }
    }

    /// The geometry that a table last passed to its border selector.
    private final class BorderRecorder: @unchecked Sendable {
        var bounds: TableBounds?
        var rectangles: [CGRect] = []
    }

    private struct DecorationFixture: View {
        let legacy: Bool

        var body: some View {
            if legacy {
                cells
                    .backgroundPreferenceValue(LegacyCellPreference.self) { anchors in
                        GeometryReader { proxy in
                            TableBackgroundView(tableBounds: resolved(anchors, proxy))
                        }
                    }
                    .overlayPreferenceValue(LegacyCellPreference.self) { anchors in
                        GeometryReader { proxy in
                            TableBorderView(tableBounds: resolved(anchors, proxy))
                        }
                    }
            } else {
                cells.tableDecoration(rowCount: 3, columnCount: 2, background: TableBackgroundView.init, overlay: TableBorderView.init)
            }
        }

        private var cells: some View {
            Grid(horizontalSpacing: 2.5, verticalSpacing: 2.5) {
                ForEach(0 ..< 3, id: \.self) { row in
                    GridRow {
                        ForEach(0 ..< 2, id: \.self) { column in
                            Color.clear
                                .frame(width: column == 0 ? 55 : 95, height: CGFloat(25 + row * 10))
                                .tableCellBounds(forRow: row, column: column)
                                .anchorPreference(key: LegacyCellPreference.self, value: .bounds) { anchor in
                                    [row * 2 + column: anchor]
                                }
                        }
                    }
                }
            }
            .padding(2.5)
        }

        private func resolved(_ anchors: [Int: Anchor<CGRect>], _ proxy: GeometryProxy) -> TableBounds {
            TableBounds(rowCount: 3, columnCount: 2, bounds: proxy.frame(in: .local)) { row, column in
                anchors[row * 2 + column].map { proxy[$0] }
            }
        }
    }

    private struct LegacyCellPreference: PreferenceKey {
        static let defaultValue: [Int: Anchor<CGRect>] = [:]

        static func reduce(value: inout [Int: Anchor<CGRect>], nextValue: () -> [Int: Anchor<CGRect>]) {
            value.merge(nextValue()) { $1 }
        }
    }
#endif
