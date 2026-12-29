@testable import MarkdownUI
import MarkdownUICore
import SwiftUI
import XCTest

@MainActor final class HeadingAnchorTests: XCTestCase {
    func testHeadingIdentifiersMatchTheSharedGitHubCorpus() throws {
        var slugger = HeadingSlugger()
        for entry in try HeadingIdentifierCorpus.load() {
            XCTAssertEqual(slugger.identifier(for: entry.input), entry.expected, entry.name)
        }
    }

    func testHeadingIdentifiersMatchGitHubForHeadingsWithHTMLAndImages() throws {
        for entry in try HeadingAnchorFixture.load() {
            let headings = HeadingIdentifiers(MarkdownContent(entry.markdown).blocks)
            XCTAssertEqual(headings.identifiers, entry.expected, entry.name)
        }
    }

    func testDuplicateHeadingsGetNumberedIdentifiersInDocumentOrder() {
        let content = MarkdownContent(
            """
            # Hello, World!

            > ## Hello, World!

            - ### Hello, World!

            #### Hello, *World*!
            """
        )

        let headings = HeadingIdentifiers(content.blocks)

        XCTAssertEqual(headings.identifiers, ["hello-world", "hello-world-1", "hello-world-2", "hello-world-3"])
        XCTAssertEqual(headings.blocks.headingIdentifiers, ["hello-world", "hello-world-1", "hello-world-2", "hello-world-3"])
    }
}

/// Reads the corpus shared with the editor tests, so both modules stay on one algorithm.
///
/// The cases are github-slugger's fixtures, which were generated from GitHub's rendered
/// heading anchors (https://github.com/Flet/github-slugger, `test/fixtures.json`). The
/// "Unassigned" fixture is left out: Swift's newer Unicode tables assign some of its
/// code points, which Unicode 13 left unassigned.
enum HeadingIdentifierCorpus {
    struct Entry: Decodable {
        let name: String
        let input: String
        let expected: String
    }

    static func load() throws -> [Entry] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("HeadingIdentifierCorpus.json")
        return try JSONDecoder().decode([Entry].self, from: Data(contentsOf: url))
    }
}

/// Reads the heading documents shared with the editor tests, with the anchors GitHub gives their headings.
enum HeadingAnchorFixture {
    struct Entry: Decodable {
        let name: String
        let markdown: String
        let expected: [String]
    }

    static func load() throws -> [Entry] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("HeadingAnchorFixture.json")
        return try JSONDecoder().decode([Entry].self, from: Data(contentsOf: url))
    }
}

private extension [BlockNode] {
    var headingIdentifiers: [String?] {
        flatMap { block -> [String?] in
            if case let .heading(_, _, identifier) = block {
                return [identifier]
            }
            return block.children.headingIdentifiers
        }
    }
}

#if os(macOS)
    import AppKit

    @MainActor final class HeadingFragmentLinkTests: XCTestCase {
        private static let document = (["[Jump](#hello-world) [Elsewhere](#missing)"] + (0 ..< 30).map { "Paragraph \($0)" } + ["## Hello, World!"])
            .joined(separator: "\n\n")

        func testFragmentLinkScrollsToItsHeadingInsideAScrollView() async throws {
            let opened = OpenedURLs()
            let probe = OpenURLProbe()
            let host = try self.host(ScrollView { self.markdown(probe) }, opened: opened)
            defer { host.window?.close() }
            try await Task.sleep(for: .milliseconds(50))
            let scrollView = try XCTUnwrap(host.firstSubview(of: NSScrollView.self))
            XCTAssertEqual(scrollView.contentView.bounds.minY, 0)

            try XCTUnwrap(probe.action)(try XCTUnwrap(URL(string: "#hello-world")))
            try await Task.sleep(for: .milliseconds(50))

            XCTAssertGreaterThan(scrollView.contentView.bounds.minY, 0)
            XCTAssertEqual(opened.urls, [])
        }

        func testSameDocumentLinksScrollWhenTheViewHasABaseURL() async throws {
            let docs = try XCTUnwrap(URL(string: "https://example.com/docs/"))
            let readme = try XCTUnwrap(URL(string: "https://example.com/docs/readme.md"))
            for (baseURL, link) in [
                (docs, "#hello-world"),
                (docs, "https://example.com/docs/#hello-world"),
                (readme, "https://example.com/docs/readme.md#hello-world")
            ] {
                let opened = OpenedURLs()
                let probe = OpenURLProbe()
                let host = try self.host(ScrollView { self.markdown(probe, baseURL: baseURL) }, opened: opened)
                defer { host.window?.close() }
                try await Task.sleep(for: .milliseconds(50))
                let scrollView = try XCTUnwrap(host.firstSubview(of: NSScrollView.self))

                try XCTUnwrap(probe.action)(try XCTUnwrap(URL(string: link)))
                try await Task.sleep(for: .milliseconds(50))

                XCTAssertGreaterThan(scrollView.contentView.bounds.minY, 0, "\(baseURL) \(link)")
                XCTAssertEqual(opened.urls, [], "\(baseURL) \(link)")
            }
        }

        func testLinksToOtherDocumentsGoToTheOpenURLAction() async throws {
            let baseURL = try XCTUnwrap(URL(string: "https://example.com/docs/"))
            for link in ["https://other.site/#hello-world", "https://example.com/other/#hello-world", "other.md#hello-world", "#missing", "https://example.com/docs/#missing"] {
                let opened = OpenedURLs()
                let probe = OpenURLProbe()
                let host = try self.host(ScrollView { self.markdown(probe, baseURL: baseURL) }, opened: opened)
                defer { host.window?.close() }
                try await Task.sleep(for: .milliseconds(50))
                let scrollView = try XCTUnwrap(host.firstSubview(of: NSScrollView.self))
                let url = try XCTUnwrap(URL(string: link))

                try XCTUnwrap(probe.action)(url)
                try await Task.sleep(for: .milliseconds(50))

                XCTAssertEqual(scrollView.contentView.bounds.minY, 0, link)
                XCTAssertEqual(opened.urls, [url], link)
            }
        }

        func testAbsoluteLinkToTheCurrentPageGoesToTheOpenURLActionWithoutABaseURL() async throws {
            let opened = OpenedURLs()
            let probe = OpenURLProbe()
            let host = try self.host(ScrollView { self.markdown(probe) }, opened: opened)
            defer { host.window?.close() }
            try await Task.sleep(for: .milliseconds(50))
            let url = try XCTUnwrap(URL(string: "https://example.com/docs/#hello-world"))

            try XCTUnwrap(probe.action)(url)

            XCTAssertEqual(opened.urls, [url])
        }

        func testAbsoluteLinkToTheCurrentPageScrollsWhenTheBaseURLHasAFragment() async throws {
            let baseURL = try XCTUnwrap(URL(string: "https://example.com/docs/readme.md#intro"))
            for link in ["#hello-world", "https://example.com/docs/readme.md#hello-world"] {
                let opened = OpenedURLs()
                let probe = OpenURLProbe()
                let host = try self.host(ScrollView { self.markdown(probe, baseURL: baseURL) }, opened: opened)
                defer { host.window?.close() }
                try await Task.sleep(for: .milliseconds(50))

                try XCTUnwrap(probe.action)(try XCTUnwrap(URL(string: link)))
                try await Task.sleep(for: .milliseconds(50))

                XCTAssertGreaterThan(try XCTUnwrap(host.firstSubview(of: NSScrollView.self)).contentView.bounds.minY, 0, link)
                XCTAssertEqual(opened.urls, [], link)
            }
        }

        func testFragmentLinkScrollsToAnOffscreenHeading() async throws {
            for count in [50, 200] {
                for mode in [MarkdownBlockRenderingMode.eager, .lazy, .lazyContainers] {
                    let blocks = Self.paragraphs(count) + ["## Hello"] + Self.paragraphs(20)
                    let result = try await self.tapHeadingLink(in: blocks, mode: mode)
                    XCTAssertTrue((0 ... 30).contains(try XCTUnwrap(result.headingY)), "\(count) \(mode) \(result)")
                    XCTAssertEqual(result.opened, [], "\(count) \(mode)")
                }
            }
        }

        func testFragmentLinkScrollsToAnOffscreenHeadingInsideAContainer() async throws {
            let quoted = Self.paragraphs(150).map { "> \($0)" }.joined(separator: "\n>\n")
            for container in [
                "> ## Hello", "- item\n\n  ## Hello", "- ## Hello", "- [ ] task\n\n  ## Hello", "1. > ## Hello",
                "> ## Hello\n>\n\(quoted)", "\(quoted)\n>\n> ## Hello", "\(quoted)\n>\n> - ## Hello\n>\n\(quoted)"
            ] {
                for mode in [MarkdownBlockRenderingMode.eager, .lazy, .lazyContainers] {
                    let result = try await self.tapHeadingLink(in: Self.paragraphs(60) + [container] + Self.paragraphs(20), mode: mode)
                    let name = "\(container.prefix(20).debugDescription) \(container.count) \(mode) \(result)"
                    switch mode {
                        case .eager,
                             .lazy:
                            XCTAssertTrue((-1 ... 60).contains(try XCTUnwrap(result.headingY, name)), name)
                            XCTAssertEqual(result.opened, [], name)
                        case .lazyContainers:
                            // The quote or list doesn't exist yet, so nothing can tell where the heading is.
                            XCTAssertEqual(result.offset, 0, name)
                            XCTAssertEqual(result.opened, ["#hello"], name)
                    }
                }
            }
        }

        func testFragmentLinkScrollsToALaterHeadingInsideAVisibleContainer() async throws {
            let quote = (Self.paragraphs(80) + ["## Hello"] + Self.paragraphs(20)).map { "> \($0)" }.joined(separator: "\n>\n")
            for mode in [MarkdownBlockRenderingMode.eager, .lazy, .lazyContainers] {
                let result = try await self.tapHeadingLink(in: ["Quote:", quote] + Self.paragraphs(20), mode: mode)
                XCTAssertTrue((0 ... 60).contains(try XCTUnwrap(result.headingY, "\(mode)")), "\(mode) \(result)")
                XCTAssertEqual(result.opened, [], "\(mode)")
            }
        }

        func testFragmentLinkInsideAVisibleContainerScrollsOrGoesToTheOpenURLAction() async throws {
            for (before, after) in [(40, 0), (150, 0), (150, 3)] {
                let quote = (Self.paragraphs(before) + ["## Hello"] + Self.paragraphs(after)).map { "> \($0)" }.joined(separator: "\n>\n")
                let result = try await self.tapHeadingLink(in: ["Quote:", quote] + Self.paragraphs(60), mode: .lazyContainers)
                let isVisible = result.headingY.map { (0 ..< 200).contains($0) } ?? false
                XCTAssertTrue(isVisible || result.opened == ["#hello"], "\(before) \(after) \(result)")
            }
        }

        private struct TapResult {
            /// The distance of the heading from the top of the scroll view, or `nil` if it doesn't exist.
            let headingY: CGFloat?
            let offset: CGFloat
            let opened: [String]
        }

        /// Opens a link to `#hello` at the top of the document.
        private func tapHeadingLink(in blocks: [String], mode: MarkdownBlockRenderingMode) async throws -> TapResult {
            let opened = OpenedURLs()
            let probe = OpenURLProbe()
            let position = HeadingPosition()
            let host = try self.host(ScrollView {
                MarkdownView(blocks.joined(separator: "\n\n"))
                    .markdownBlockRenderingMode(mode)
                    .markdownBlockStyle(\.heading2) { configuration in
                        configuration.label.onGeometryChange(for: CGFloat.self) { $0.frame(in: .scrollView).minY } action: { position.minY = $0 }
                    }
                    .markdownBlockStyle(\.paragraph) { configuration in
                        configuration.label.background(OpenURLProbeView(probe: probe))
                    }
            }, opened: opened)
            defer { host.window?.close() }
            try await Task.sleep(for: .milliseconds(100))
            try XCTUnwrap(probe.action)(try XCTUnwrap(URL(string: "#hello")))
            try await Task.sleep(for: .milliseconds(300))
            return TapResult(
                headingY: position.minY, offset: try XCTUnwrap(host.firstSubview(of: NSScrollView.self)).contentView.bounds.minY,
                opened: opened.urls.map(\.absoluteString)
            )
        }

        /// Paragraphs of different heights, so a lazy stack can only estimate the positions of the ones it hasn't created.
        private static func paragraphs(_ count: Int) -> [String] {
            (0 ..< count).map { "Paragraph \($0)" + String(repeating: " with some words", count: $0 * 7919 % 23) }
        }

        func testAnAppCanScrollToAnOffscreenHeadingByItsIdentifier() async throws {
            for mode in [MarkdownBlockRenderingMode.eager, .lazy, .lazyContainers] {
                var scrollToHeading: (() -> Void)?
                let host = try self.host(ScrollViewReader { proxy in
                    ScrollView { MarkdownView(Self.document).markdownBlockRenderingMode(mode) }
                        .onAppear { scrollToHeading = { proxy.scrollTo("hello-world", anchor: .top) } }
                }, opened: OpenedURLs())
                defer { host.window?.close() }
                try await Task.sleep(for: .milliseconds(50))

                try XCTUnwrap(scrollToHeading)()
                try await Task.sleep(for: .milliseconds(50))

                XCTAssertGreaterThan(try XCTUnwrap(host.firstSubview(of: NSScrollView.self)).contentView.bounds.minY, 0, "\(mode)")
            }
        }

        func testLinkToADuplicateHeadingScrollsWhenAStyleRendersItInAnotherMarkdownView() async throws {
            let filler = (0 ..< 40).map { "Paragraph \($0)" }
            let source = (["# Notes"] + filler + ["> # Notes"] + filler).joined(separator: "\n\n")
            for mode in [MarkdownBlockRenderingMode.eager, .lazy, .lazyContainers] {
                let opened = OpenedURLs()
                let probe = OpenURLProbe()
                let host = try self.host(ScrollView {
                    MarkdownView(source)
                        .markdownBlockRenderingMode(mode)
                        .markdownBlockStyle(\.blockquote) { configuration in
                            MarkdownView(configuration.content.childContent ?? MarkdownContent())
                        }
                        .markdownBlockStyle(\.paragraph) { configuration in
                            configuration.label.frame(height: 40).background(OpenURLProbeView(probe: probe))
                        }
                }, opened: opened)
                defer { host.window?.close() }
                try await Task.sleep(for: .milliseconds(100))

                try XCTUnwrap(probe.action)(try XCTUnwrap(URL(string: "#notes-1")))
                try await Task.sleep(for: .milliseconds(300))

                let offset = try XCTUnwrap(host.firstSubview(of: NSScrollView.self)).contentView.bounds.minY
                switch mode {
                    case .eager,
                         .lazy:
                        XCTAssertGreaterThan(offset, 1000, "\(mode)")
                        XCTAssertEqual(opened.urls, [], "\(mode)")
                    case .lazyContainers:
                        XCTAssertEqual(offset, 0, "\(mode)")
                        XCTAssertEqual(opened.urls, [URL(string: "#notes-1")], "\(mode)")
                }
            }
        }

        func testEditingAHeadingKeepsItsStateAndImages() async throws {
            for prefix in ["", "# "] {
                let identities = Identities()
                let provider = CountingImageProvider()
                func view(_ text: String) -> some View {
                    MarkdownView(prefix + text)
                        .markdownInlineImageProvider(provider)
                        .markdownBlockStyle(\.heading1) { $0.label.background(IdentityView(identities: identities)) }
                        .markdownBlockStyle(\.paragraph) { $0.label.background(IdentityView(identities: identities)) }
                }
                let text = "Hi ![logo](https://example.com/logo.png) streaming title"
                let hosted = NSHostingView(rootView: view(String(text.prefix(42))))
                let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = hosted
                window.orderFront(nil)
                defer { window.close() }
                for length in 42 ... text.count {
                    hosted.rootView = view(String(text.prefix(length)))
                    hosted.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(20))
                }

                XCTAssertEqual(identities.values.count, 1, prefix)
                let requestCount = await provider.requestCount
                XCTAssertEqual(requestCount, 1, prefix)
            }
        }

        func testUnmatchedFragmentLinkGoesToTheOpenURLAction() async throws {
            let opened = OpenedURLs()
            let probe = OpenURLProbe()
            let host = try self.host(ScrollView { self.markdown(probe) }, opened: opened)
            defer { host.window?.close() }
            try await Task.sleep(for: .milliseconds(50))

            try XCTUnwrap(probe.action)(try XCTUnwrap(URL(string: "#missing")))

            XCTAssertEqual(opened.urls, [URL(string: "#missing")])
        }

        func testFragmentLinkOutsideAScrollViewGoesToTheOpenURLAction() async throws {
            let opened = OpenedURLs()
            let probe = OpenURLProbe()
            let host = try self.host(VStack { self.markdown(probe) }, opened: opened)
            defer { host.window?.close() }
            try await Task.sleep(for: .milliseconds(50))

            try XCTUnwrap(probe.action)(try XCTUnwrap(URL(string: "#hello-world")))

            XCTAssertEqual(opened.urls, [URL(string: "#hello-world")])
        }

        private func markdown(_ probe: OpenURLProbe, baseURL: URL? = nil) -> some View {
            MarkdownView(Self.document, baseURL: baseURL)
                .markdownBlockStyle(\.paragraph) { configuration in
                    configuration.label.frame(height: 40).background(OpenURLProbeView(probe: probe))
                }
        }

        private func host(_ view: some View, opened: OpenedURLs) throws -> NSView {
            let window = HostedView.show(view.environment(\.openURL, opened.action), width: 300, height: 200)
            return try XCTUnwrap(window.contentView)
        }
    }

    @MainActor private final class OpenURLProbe {
        var action: OpenURLAction?
    }

    @MainActor private final class HeadingPosition {
        var minY: CGFloat?
    }

    /// The states that SwiftUI created for a view.
    @MainActor private final class Identities {
        var values: Set<UUID> = []
    }

    private struct IdentityView: View {
        @State private var identity = UUID()
        let identities: Identities

        var body: some View {
            Color.clear.onChange(of: self.identity, initial: true) { self.identities.values.insert(self.identity) }
        }
    }

    private actor CountingImageProvider: InlineImageProvider {
        private(set) var requestCount = 0

        func image(with url: URL, label: String) async throws -> Image {
            self.requestCount += 1
            return Image(systemName: "star")
        }
    }

    /// Captures the open-URL action that links inside the Markdown view use.
    private struct OpenURLProbeView: View {
        @Environment(\.openURL) private var openURL
        let probe: OpenURLProbe

        var body: some View {
            self.probe.action = self.openURL
            return Color.clear
        }
    }

    private extension NSView {
        func firstSubview<View: NSView>(of type: View.Type) -> View? {
            for subview in self.subviews {
                if let match = subview as? View ?? subview.firstSubview(of: type) {
                    return match
                }
            }
            return nil
        }
    }
#endif
