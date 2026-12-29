import MarkdownUI
import SwiftUI
import XCTest

#if os(macOS)
    import AppKit
#endif

@MainActor final class BackgroundParsingTests: XCTestCase {
    func testParsingALargeDocumentKeepsTheMainActorResponsive() async {
        let section = """
        ## Section

        Some **bold** and *italic* text with a [link](https://example.com) and `code`.

        - first item
        - second item

        """
        let markdown = String(repeating: section, count: 1_048_576 / section.utf8.count)
        let progress = ParseProgress()

        let parse = Task {
            let content = await MarkdownContent(parsing: markdown)
            progress.isFinished = true
            return content
        }
        // Each turn is a chance for the main actor to handle other work, such as user input.
        // A parse on the main actor would run to completion within a single turn.
        var mainActorTurns = 0
        while !progress.isFinished {
            mainActorTurns += 1
            await Task.yield()
        }

        XCTAssertGreaterThan(mainActorTurns, 100)
        let content = await parse.value
        XCTAssertEqual(content, MarkdownContent(markdown))
    }

    #if os(macOS)
        func testBackgroundParsingShowsThePreviousContentUntilTheNewContentIsParsed() async throws {
            let recorder = ParagraphRecorder()
            let host = NSHostingView(rootView: view(MarkdownView("**first**", parsing: .background), recorder: recorder))
            let window = Self.window(containing: host)
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(recorder.texts, [], "Nothing is shown before the first parse finishes")

            try await waitUntil(host) { recorder.lastText == "first" }

            host.rootView = view(MarkdownView("second", parsing: .background), recorder: recorder)
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(recorder.lastText, "first", "The previous content stays until the new parse finishes")

            try await waitUntil(host) { recorder.lastText == "second" }
        }

        func testRapidUpdatesShowOnlyTheLatestParsedContent() async throws {
            let stale = String(repeating: "stale paragraph\n\n", count: 16384)
            let clock = ContinuousClock()
            let staleParseDuration = clock.measure { _ = MarkdownContent(stale) }
            let recorder = ParagraphRecorder()
            let host = NSHostingView(rootView: view(MarkdownView(stale, parsing: .background), recorder: recorder))
            let window = Self.window(containing: host)
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()

            host.rootView = view(MarkdownView("latest", parsing: .background), recorder: recorder)
            host.layoutSubtreeIfNeeded()
            try await waitUntil(host) { recorder.lastText == "latest" }

            // Give the cancelled parse of the stale source time to finish.
            try await Task.sleep(for: staleParseDuration * 4 + .milliseconds(200))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(recorder.lastText, "latest")
            XCTAssertFalse(recorder.texts.contains("stale paragraph"))
        }

        func testSynchronousParsingShowsTheContentOnTheFirstLayout() {
            let recorder = ParagraphRecorder()
            let mode = MarkdownView.ParsingMode.synchronous
            let host = NSHostingView(rootView: view(MarkdownView("**first**", parsing: mode), recorder: recorder))
            let window = Self.window(containing: host)
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(recorder.lastText, "first")

            host.rootView = view(MarkdownView("second", parsing: .synchronous), recorder: recorder)
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(recorder.lastText, "second")
        }

        func testBackgroundParsingShowsItsContentInALazyStackRow() async throws {
            let recorder = ParagraphRecorder()
            let host = NSHostingView(rootView: ScrollView {
                LazyVStack {
                    ForEach(0 ..< 3, id: \.self) { index in
                        self.view(MarkdownView("Doc \(index)", parsing: .background), recorder: recorder)
                    }
                }
            })
            let window = Self.window(containing: host)
            defer { window.contentView = nil }
            window.orderFront(nil)
            host.layoutSubtreeIfNeeded()

            try await waitUntil(host) { Set(recorder.texts) == ["Doc 0", "Doc 1", "Doc 2"] }
        }

        func testBackgroundParsingShowsProgressWhileTheSourceChangesFasterThanItParses() async throws {
            let tail = String(repeating: "Some **bold** text with a [link](https://example.com).\n\n", count: 4096)
            let parseDuration = ContinuousClock().measure { _ = MarkdownContent(tail) }
            let recorder = ParagraphRecorder()
            func update(_ index: Int) -> some View {
                // Only the first block is built, which keeps the layout much shorter than the parse.
                self.view(MarkdownView("Token \(index)\n\n\(tail)", parsing: .background), recorder: recorder)
                    .markdownBlockRenderingMode(.lazy)
            }
            let host = NSHostingView(rootView: ScrollView { update(0) })
            let window = Self.window(containing: host)
            defer { window.contentView = nil }
            window.orderFront(nil)

            var index = 0
            let deadline = ContinuousClock.now + .seconds(10)
            while !recorder.texts.contains(where: { $0.hasPrefix("Token") }), ContinuousClock.now < deadline {
                index += 1
                host.rootView = ScrollView { update(index) }
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: parseDuration / 4)
            }

            XCTAssert(recorder.texts.contains { $0.hasPrefix("Token") }, "Nothing was shown during \(index) updates")
            try await waitUntil(host) { recorder.texts.contains("Token \(index)") }
        }

        func testSwitchingDocumentsNeverShowsOneThatWasAlreadyLeft() async throws {
            let first = String(repeating: "first paragraph\n\n", count: 16384)
            let second = String(repeating: "second paragraph\n\n", count: 16384)
            let parseDuration = ContinuousClock().measure { _ = MarkdownContent(second) }
            let recorder = ParagraphRecorder()
            func update(_ markdown: String) -> some View {
                // Only the first blocks are built, which keeps the layout much shorter than the parse.
                ScrollView {
                    self.view(MarkdownView(markdown, parsing: .background), recorder: recorder)
                        .markdownBlockRenderingMode(.lazy)
                }
            }
            let host = NSHostingView(rootView: update(first))
            let window = Self.window(containing: host)
            defer { window.contentView = nil }
            window.orderFront(nil)

            for markdown in [second, "third"] {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: parseDuration / 10)
                host.rootView = update(markdown)
            }
            try await waitUntil(host) { recorder.lastText == "third" }

            XCTAssertEqual(Set(recorder.texts), ["third"])
        }

        func testBackgroundParsingShowsProgressWhileAStreamGrowsFasterThanItParses() async throws {
            var markdown = String(repeating: "Some **bold** text with a [link](https://example.com).\n\n", count: 4096)
            let parseDuration = ContinuousClock().measure { _ = MarkdownContent(markdown) }
            let recorder = ParagraphRecorder()
            func update() -> some View {
                ScrollView {
                    self.view(MarkdownView(markdown, parsing: .background), recorder: recorder)
                        .markdownBlockRenderingMode(.lazy)
                }
            }
            let host = NSHostingView(rootView: update())
            let window = Self.window(containing: host)
            defer { window.contentView = nil }
            window.orderFront(nil)

            let deadline = ContinuousClock.now + .seconds(10)
            while recorder.texts.isEmpty, ContinuousClock.now < deadline {
                markdown += "token "
                host.rootView = update()
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: parseDuration / 4)
            }

            XCTAssertFalse(recorder.texts.isEmpty, "Nothing was shown while the stream grew")
        }

        func testReturningToBackgroundParsingNeverShowsOlderContent() async throws {
            let recorder = ParagraphRecorder()
            let host = NSHostingView(rootView: view(MarkdownView("oldest", parsing: .background), recorder: recorder))
            let window = Self.window(containing: host)
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            try await waitUntil(host) { recorder.lastText == "oldest" }

            host.rootView = view(MarkdownView("current"), recorder: recorder)
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(recorder.lastText, "current")

            let count = recorder.texts.count
            host.rootView = view(MarkdownView("new", parsing: .background), recorder: recorder)
            host.layoutSubtreeIfNeeded()
            try await waitUntil(host) { recorder.lastText == "new" }
            XCTAssertFalse(recorder.texts.dropFirst(count).contains("oldest"))
        }

        func testAMountedViewShowsASourceThatDiffersOnlyInUnicodeNormalization() async throws {
            for mode in [MarkdownView.ParsingMode.synchronous, .background] {
                for fence in ["", "```\n"] {
                    let recorder = ParagraphRecorder()
                    func update(_ text: String) -> some View {
                        self.view(MarkdownView(fence + text, parsing: mode), recorder: recorder)
                            .markdownBlockStyle(\.codeBlock) { configuration in
                                recorder.record(configuration.content)
                                configuration.label
                            }
                    }
                    let host = NSHostingView(rootView: update("\u{FA19}"))
                    let window = Self.window(containing: host)
                    defer { window.contentView = nil }
                    host.layoutSubtreeIfNeeded()
                    try await waitUntil(host) { recorder.lastText != nil }

                    host.rootView = update("\u{795E}")
                    host.layoutSubtreeIfNeeded()
                    try await waitUntil(host) { recorder.lastText?.unicodeScalars.first == "\u{795E}" }
                }
            }
        }

        private static func window(containing view: NSView) -> NSWindow {
            let window = TestWindow(
                contentRect: NSRect(x: 0, y: 0, width: 400, height: 200),
                styleMask: [.borderless], backing: .buffered, defer: false
            )
            window.contentView = view
            return window
        }

        private func view(_ markdown: MarkdownView, recorder: ParagraphRecorder) -> some View {
            markdown.markdownBlockStyle(\.paragraph) { configuration in
                recorder.record(configuration.content.renderPlainText())
                configuration.label
            }
        }

        private func waitUntil(
            _ host: NSView,
            timeout: Duration = .seconds(10),
            _ condition: () -> Bool,
            file: StaticString = #filePath,
            line: UInt = #line
        ) async throws {
            let deadline = ContinuousClock.now + timeout
            while !condition() {
                guard ContinuousClock.now < deadline else {
                    XCTFail("Timed out", file: file, line: line)
                    return
                }
                try await Task.sleep(for: .milliseconds(10))
                host.layoutSubtreeIfNeeded()
            }
        }
    #endif
}

@MainActor private final class ParseProgress {
    var isFinished = false
}

#if os(macOS)
    @MainActor private final class ParagraphRecorder {
        private(set) var texts: [String] = []

        var lastText: String? {
            self.texts.last
        }

        func record(_ text: String) -> EmptyView {
            self.texts.append(text)
            return EmptyView()
        }
    }
#endif
