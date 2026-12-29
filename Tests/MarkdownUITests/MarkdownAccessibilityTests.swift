#if os(macOS) || os(iOS)
    @testable import MarkdownUI
    import SwiftUI
    import XCTest

    @MainActor final class MarkdownAccessibilityTests: XCTestCase {
        func testTasksExposeTheirOwnState() async throws {
            let tasks = try await elements("- [x] parent\n\n  second paragraph\n\n  - [ ] child\n  - plain\n\n  > quote")
            XCTAssertEqual(tasks, [
                self.completed, text("parent"), text("second paragraph"),
                self.incomplete, text("child"), text("plain"), text("quote")
            ])
        }

        func testTasksInMixedAndNumberedListsExposeTheirState() async throws {
            let mixed = try await elements("- [x] done\n- plain\n- [ ] todo")
            XCTAssertEqual(mixed, [self.completed, text("done"), text("plain"), self.incomplete, text("todo")])
            let numbered = try await elements("3. [ ] todo\n4. plain")
            XCTAssertEqual(numbered, [text("3."), self.incomplete, text("todo"), text("4."), text("plain")])
        }

        func testNumberedItemsExposeTheirNumber() async throws {
            for marker in [BlockStyle<ListMarkerConfiguration>.decimal, .lowerRoman] {
                let list = try await elements(MarkdownView("3. three\n4. four\n   - bullet").markdownNumberedListMarker(marker))
                XCTAssertEqual(list, [text("3."), text("three"), text("4."), text("four"), text("bullet")])
            }
        }

        func testMarkersOfHiddenMarkdownStayHidden() async throws {
            let visible = try await elements(VStack {
                Text("visible")
                MarkdownView("1. one\n\n- [x] done").accessibilityHidden(true)
            })
            XCTAssertEqual(visible, [text("visible")])
        }

        #if os(macOS)
            /// iOS doesn't expose links in text as elements.
            func testLinksInTasksKeepTheirLabel() async throws {
                for markdown in ["[link](https://a.b) para", "para bold [link](https://a.b)", "[link](https://a.b)"] {
                    let plain = try await elements("- \(markdown)")
                    XCTAssertTrue(plain.contains { $0.kind == .link && $0.label == "link" }, markdown)
                    for state in ["[ ]", "[x]"] {
                        let task = try await elements("- \(state) \(markdown)")
                        XCTAssertEqual(Array(task.dropFirst()), plain, markdown)
                    }
                }
            }

            func testLinksInTableHeadersFollowTheirHeader() async throws {
                let table = MarkdownView("| See [link](https://a.b) and **[more](/c)** | B | [C](/d) |\n|---|---|---|")
                for (width, direction) in [(CGFloat(90), LayoutDirection.leftToRight), (300, .leftToRight), (200, .leftToRight), (300, .rightToLeft)] {
                    let elements = try await elements(
                        table.frame(width: width).environment(\.layoutDirection, direction)
                    )
                    XCTAssertEqual(elements, [
                        AccessibleElement(kind: .header, label: "See link and more", value: nil),
                        AccessibleElement(kind: .link, label: "link", value: nil),
                        AccessibleElement(kind: .link, label: "more", value: nil),
                        AccessibleElement(kind: .header, label: "B", value: nil),
                        AccessibleElement(kind: .header, label: "C", value: nil),
                        AccessibleElement(kind: .link, label: "C", value: nil)
                    ], "\(width) \(direction)")
                }
            }
        #endif

        func testTableHeaderCellsAreHeaders() async throws {
            let table = "| Name | Size |\n|---|---|\n| a | 1 |"
            let expected = [
                AccessibleElement(kind: .header, label: "Name", value: nil),
                AccessibleElement(kind: .header, label: "Size", value: nil), text("a"), text("1")
            ]
            let eager = try await elements(table)
            XCTAssertEqual(eager, expected)
            let lazy = try await elements(
                MarkdownView(table).markdownBlockRenderingMode(.lazyContainers).markdownTableColumnWidths([80, 80])
            )
            XCTAssertEqual(lazy, expected)
        }

        func testEmptyTableHeaderCellsAreNotElements() async throws {
            let table = try await elements("| | B |\n|---|---|\n| a | 1 |")
            XCTAssertEqual(table, [AccessibleElement(kind: .header, label: "B", value: nil), text("a"), text("1")])
        }

        func testLinkedImagesAreLinks() async throws {
            let provider = AssetImageProvider(name: { _ in "237-100x150" }, bundle: .module)
            for markdown in [
                "[![badge](https://example.com/badge)](https://ci.example/)",
                "[![badge](https://example.com/badge)](https://ci.example/)\n![photo](https://example.com/photo)"
            ] {
                let images = try await elements(MarkdownView(markdown).markdownImageProvider(provider))
                XCTAssertEqual(images.first, AccessibleElement(kind: .link, label: "badge", value: nil))
                XCTAssertEqual(images.dropFirst().map(\.kind), images.count == 2 ? [.image] : [])
            }
        }

        private let completed = AccessibleElement(kind: .image, label: "Completed task", value: nil)
        private let incomplete = AccessibleElement(kind: .image, label: "Incomplete task", value: nil)

        private func text(_ label: String) -> AccessibleElement {
            AccessibleElement(kind: .text, label: label, value: nil)
        }

        private func elements(_ markdown: String) async throws -> [AccessibleElement] {
            try await self.elements(MarkdownView(markdown))
        }

        private func elements(_ view: some View) async throws -> [AccessibleElement] {
            let host = try await HostedWindow(view, width: 400, height: 800)
            defer { host.close() }
            return try await host.accessibleElements()
        }
    }
#endif
