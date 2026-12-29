#if os(macOS)
    import AppKit
    @testable import MarkdownUI
    import SwiftUI
    import XCTest

    /// Existing percent escapes stay as they are, also next to characters that need encoding.
    @MainActor final class MarkdownURLTests: XCTestCase {
        func testLinksOpenTheAddressThatTheHTMLHas() async throws {
            for (destination, expected) in [
                ("https://e.com/a%20b/é", "https://e.com/a%20b/%C3%A9"),
                ("https://e.com/?q=[a]&b=%26é", "https://e.com/?q=%5Ba%5D&b=%26%C3%A9"),
                ("https://e.com/guide|x%2F.md", "https://e.com/guide%7Cx%2F.md"),
                ("https://e.com/#caf%C3%A9é", "https://e.com/#caf%C3%A9%C3%A9")
            ] {
                let opened = OpenedURLs()
                let source = "[linklinklinklinklink](\(destination))"
                XCTAssertTrue(MarkdownContent(source).renderHTML().contains(expected.replacingOccurrences(of: "&", with: "&amp;")), expected)
                let window = HostedView.show(MarkdownView(source).environment(\.openURL, opened.action), width: 300, height: 200)
                defer { window.close() }
                try await Task.sleep(for: .milliseconds(50))
                for y in stride(from: 196, through: 180, by: -4) where opened.urls.isEmpty {
                    try HostedView.click(at: NSPoint(x: 40, y: y), in: window)
                    try await Task.sleep(for: .milliseconds(50))
                }
                XCTAssertEqual(opened.urls.map(\.absoluteString), [expected])
            }
        }

        func testImageProvidersGetTheEncodedAddress() async throws {
            let requested = RequestedURLs()
            let expected = "https://e.com/foo%20b%C3%A4.png"
            for markdown in ["![x](foo%20bä.png)", "text ![x](foo%20bä.png)"] {
                requested.urls = []
                let window = HostedView.show(
                    MarkdownView(markdown, baseURL: URL(string: "https://e.com/"))
                        .markdownImageProvider(RecordingImageProvider(requested: requested))
                        .markdownInlineImageProvider(RecordingInlineImageProvider(requested: requested), id: 0),
                    width: 300, height: 200
                )
                defer { window.close() }
                try await Task.sleep(for: .milliseconds(100))
                XCTAssertEqual(Set(requested.urls), [expected], markdown)
            }
        }
    }

    @MainActor private final class RequestedURLs {
        var urls: [String] = []
    }

    private struct RecordingImageProvider: ImageProvider {
        let requested: RequestedURLs

        func makeImage(url: URL?) -> some View {
            self.requested.urls.append(url?.absoluteString ?? "")
            return Color.clear
        }
    }

    private struct RecordingInlineImageProvider: InlineImageProvider {
        let requested: RequestedURLs

        func image(with url: URL, label: String) async throws -> Image {
            await MainActor.run { self.requested.urls.append(url.absoluteString) }
            return Image(systemName: "star")
        }
    }
#endif
