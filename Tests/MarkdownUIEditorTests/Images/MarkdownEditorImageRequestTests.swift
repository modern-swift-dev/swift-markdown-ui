// A Mac Catalyst test bundle has no host app, so UIKit can't create the windows these tests put an editor in.
#if os(macOS) || (os(iOS) && !targetEnvironment(macCatalyst)) || os(visionOS)
    import Foundation
    import MarkdownUICore
    @testable import MarkdownUIEditor
    import os
    import SwiftUI
    import XCTest

    #if os(macOS)
        import AppKit
    #else
        import UIKit
    #endif

    /// Each image in the editor's text is requested from the image provider once, however often the text is projected again.
    @MainActor final class MarkdownEditorImageRequestTests: XCTestCase {
        private let chart = URL(string: "https://example.com/docs/images/chart.png")!

        func testBodyImageIsRequestedOnceAfterInitialDisplay() {
            let provider = RecordingImageProvider()
            let editor = showEditor("Intro\n\n![chart](images/chart.png)\n\nOutro", provider: provider)
            waitForLoadedImages(1, in: editor)
            XCTAssertEqual(provider.requests, [chart])
        }

        func testBodyImageIsRequestedOnceAfterStructuralEditsAndUndo() throws {
            let provider = RecordingImageProvider()
            let editor = showEditor("Intro\n\n![chart](images/chart.png)\n\nOutro", provider: provider)
            waitForLoadedImages(1, in: editor)
            let undoManager = try XCTUnwrap(editor.undoManager)
            // Tests run in one event, so each edit gets its own undo group.
            func undoGroup(_ edit: () -> Void) {
                while undoManager.groupingLevel > 0 {
                    undoManager.endUndoGrouping()
                }
                undoManager.beginUndoGrouping()
                edit()
                undoManager.endUndoGrouping()
            }

            editor.selectedRange = NSRange(location: textLength(of: editor), length: 0)
            undoGroup { pressReturn(in: editor) }
            XCTAssertEqual(editor.document.blocks.count, 4)
            assertRequestedOnce(provider, in: editor, "Return in another paragraph")

            editor.selectedRange = NSRange(location: 1, length: 0)
            undoGroup { editor.perform(.convertBlock(.heading(.two))) }
            XCTAssertEqual(editor.document.blocks.first, .heading(level: .two, content: [.text("Intro")]))
            assertRequestedOnce(provider, in: editor, "converting another block")

            for step in ["undo conversion", "undo Return"] {
                undoManager.undo()
                assertRequestedOnce(provider, in: editor, step)
            }
            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "Intro\n\n![chart](images/chart.png)\n\nOutro"))
            for step in ["redo Return", "redo conversion"] {
                undoManager.redo()
                assertRequestedOnce(provider, in: editor, step)
            }
            XCTAssertEqual(editor.document.blocks.first, .heading(level: .two, content: [.text("Intro")]))
        }

        func testBodyImageIsRequestedOnceAfterTypingInItsParagraph() {
            let provider = RecordingImageProvider()
            let editor = showEditor("See ![chart](images/chart.png) here", provider: provider)
            waitForLoadedImages(1, in: editor)

            editor.selectedRange = NSRange(location: 3, length: 0)
            type(" the", in: editor)
            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "See the ![chart](images/chart.png) here"))
            assertRequestedOnce(provider, in: editor, "typing before the image")
            editor.selectedRange = NSRange(location: textLength(of: editor), length: 0)
            type(" now", in: editor)
            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "See the ![chart](images/chart.png) here now"))
            assertRequestedOnce(provider, in: editor, "typing after the image")
        }

        func testChangingAnImageSourceRequestsTheNewURLOnce() throws {
            let provider = RecordingImageProvider()
            let editor = showEditor("Intro\n\n![chart](images/chart.png)", provider: provider)
            waitForLoadedImages(1, in: editor)

            try XCTUnwrap(imageAttachments(in: editor).first).updateMetadata(.init(source: "images/map.png", altText: "chart"))
            XCTAssertEqual(editor.document, MarkdownDocument(markdown: "Intro\n\n![chart](images/map.png)"))
            settle(editor)
            XCTAssertEqual(provider.requests, [chart, try XCTUnwrap(URL(string: "https://example.com/docs/images/map.png"))])
        }

        func testChangingTheImageConfigurationUsesTheNewConfiguration() throws {
            let provider = RecordingImageProvider()
            let editor = showEditor("![chart](images/chart.png)\n\n| Image |\n| - |\n| ![cell](images/cell.png) |", provider: provider)
            waitForLoadedImages(2, in: editor)
            XCTAssertEqual(provider.requests.count, 2)

            let replacement = RecordingImageProvider()
            editor.imageProvider = replacement
            settle(editor)
            XCTAssertEqual(Set(replacement.requests), [chart, try XCTUnwrap(URL(string: "https://example.com/docs/images/cell.png"))])
            XCTAssertEqual(loadedImageCount(in: editor), 2)

            editor.baseURL = URL(string: "https://example.org/")
            settle(editor)
            XCTAssertEqual(
                Set(replacement.requests.dropFirst(2)),
                [try XCTUnwrap(URL(string: "https://example.org/images/chart.png")), try XCTUnwrap(URL(string: "https://example.org/images/cell.png"))]
            )

            editor.imageLoadingPolicy = .allowing(schemes: ["https"], hosts: ["images.example.com"])
            settle(editor)
            XCTAssertEqual(replacement.requests.count, 4, "Blocked images are not requested")
            XCTAssertEqual(loadedImageCount(in: editor), 0, "Blocked images show their alt text")
            XCTAssertEqual(provider.requests.count, 2)

            editor.imageLoadingPolicy = .allowAll
            waitForLoadedImages(2, in: editor)
            XCTAssertEqual(replacement.requests.count, 6, "Images load once they are allowed")
        }

        func testANewPolicyAppliesToImagesThatAreShownLater() {
            let provider = RecordingImageProvider()
            let paragraphs = (0 ..< 200).map { "Paragraph \($0)" }.joined(separator: "\n\n")
            let editor = showEditor(
                "\(paragraphs)\n\n![chart](images/chart.png)\n\n| Image |\n| - |\n| ![cell](images/cell.png) |",
                provider: provider, layout: false
            )
            editor.editingSession.imageLoadingPolicy = .allowing(schemes: ["https"], hosts: ["images.example.com"])
            scrollToEnd(of: editor)
            settle(editor)
            XCTAssertEqual(provider.requests, [])
            XCTAssertEqual(loadedImageCount(in: editor), 0)

            editor.editingSession.imageLoadingPolicy = .allowAll
            waitForLoadedImages(2, in: editor)
            XCTAssertEqual(provider.requests.count, 2)
        }

        func testANewPolicyAppliesToLoadsInProgress() {
            let provider = RecordingImageProvider()
            provider.isSuspended = true
            let editor = showEditor("![chart](images/chart.png)\n\n| Image |\n| - |\n| ![cell](images/cell.png) |", provider: provider)
            settle(editor)
            XCTAssertEqual(provider.requests.count, 2)

            editor.imageLoadingPolicy = .allowing(schemes: ["https"], hosts: ["images.example.com"])
            settle(editor)
            XCTAssertEqual(provider.cancellations, 2)
            provider.isSuspended = false
            settle(editor)
            XCTAssertEqual(provider.requests.count, 2, "Blocked images are not requested again")
            XCTAssertEqual(loadedImageCount(in: editor), 0)
        }

        func testANewPolicyThatDecidesTheSameKeepsTheImages() {
            let provider = RecordingImageProvider()
            let editor = showEditor("![chart](images/chart.png)\n\n| Image |\n| - |\n| ![cell](images/cell.png) |", provider: provider)
            waitForLoadedImages(2, in: editor)
            editor.imageLoadingPolicy = .allowing(schemes: ["https"])
            XCTAssertEqual(loadedImageCount(in: editor), 2)
            settle(editor)
            XCTAssertEqual(provider.requests.count, 2)
        }

        func testANewPolicyAppliesToTheRedirectsOfShownImages() {
            let server = RedirectingImageServer()
            let provider = MarkdownURLSessionImageProvider(loader: MarkdownEditorImageLoader(fetch: { try await server.respond(to: $0) }))
            let editor = showEditor("![chart](images/chart.png)\n\n| Image |\n| - |\n| ![cell](images/cell.png) |", provider: provider)
            waitForLoadedImages(2, in: editor)

            editor.imageLoadingPolicy = .allowing(schemes: ["https"], hosts: ["example.com"])
            XCTAssertEqual(loadedImageCount(in: editor), 0, "Images are hidden at once")
            settle(editor)
            XCTAssertEqual(loadedImageCount(in: editor), 0, "Images from the cache follow the policy too")

            editor.imageLoadingPolicy = .allowing(schemes: ["https"], hosts: ["example.com", "cdn.example.net"])
            waitForLoadedImages(2, in: editor)
        }

        func testANewPolicyAppliesToTheRedirectsOfLoadsInProgress() {
            let server = RedirectingImageServer()
            server.isHolding = true
            let provider = MarkdownURLSessionImageProvider(loader: MarkdownEditorImageLoader(fetch: { try await server.respond(to: $0) }))
            let editor = showEditor("![chart](images/chart.png)", provider: provider)
            settle(editor)
            XCTAssertEqual(server.requestCount, 1)

            // The image's own URL stays allowed, so its request continues.
            editor.imageLoadingPolicy = .allowing(schemes: ["https"], hosts: ["example.com"])
            server.isHolding = false
            settle(editor)
            XCTAssertEqual(server.requestCount, 1)
            XCTAssertEqual(server.followedRedirects, 0)
            XCTAssertEqual(loadedImageCount(in: editor), 0)

            editor.imageLoadingPolicy = .allowAll
            waitForLoadedImages(1, in: editor)
        }

        func testChangingTheSwiftUIPolicyUpdatesImagesInTextAndTableCells() throws {
            let provider = RecordingImageProvider()
            var view = HostedEditor(markdown: markdown(image: "https://example.com/a.png"), policy: blocking, provider: provider)
            let (editor, update) = try show(view)
            settle(editor)
            XCTAssertEqual(provider.requests, [])

            view.policy = .allowAll
            update(view)
            waitForLoadedImages(2, in: editor)

            view.policy = blocking
            update(view)
            settle(editor)
            XCTAssertEqual(loadedImageCount(in: editor), 0)
            XCTAssertEqual(provider.requests.count, 2)
        }

        func testAPolicyThatAllowsMoreDoesNotLoadThePreviousImages() throws {
            let (old, new) = (RecordingImageProvider(), RecordingImageProvider())
            let blocked = HostedEditor(
                markdown: markdown(image: "a.png"), baseURL: URL(string: "https://old.example.com/"), policy: blocking, provider: old
            )
            let changes: [(String, (inout HostedEditor) -> Void, String)] = [
                ("Document", { $0.markdown = self.markdown(image: "b.png") }, "https://old.example.com/b.png"),
                ("Base URL", { $0.baseURL = URL(string: "https://new.example.com/") }, "https://new.example.com/a.png"),
                ("Provider", { $0.provider = new }, "https://old.example.com/a.png")
            ]
            for (name, change, url) in changes {
                old.requests = []
                let (editor, update) = try show(blocked)
                settle(editor)
                var view = blocked
                view.policy = .allowAll
                change(&view)
                update(view)
                waitForLoadedImages(2, in: editor)
                XCTAssertEqual((old.requests + new.requests).map(\.absoluteString), [url, url], name)
                XCTAssertEqual(new.requests.count, name == "Provider" ? 2 : 0, name)
            }
        }

        func testAPolicyThatAllowsLessAppliesToTheNewImages() throws {
            let provider = RecordingImageProvider()
            let allowed = HostedEditor(
                markdown: markdown(image: "a.png"), baseURL: URL(string: "https://old.example.com/"), policy: .allowAll, provider: provider
            )
            let changes: [(String, (inout HostedEditor) -> Void)] = [
                ("Document", { $0.markdown = self.markdown(image: "b.png") }),
                ("Base URL", { $0.baseURL = URL(string: "https://new.example.com/") }),
                ("Provider", { $0.provider = RecordingImageProvider() })
            ]
            for (name, change) in changes {
                provider.requests = []
                let (editor, update) = try show(allowed)
                waitForLoadedImages(2, in: editor)
                var view = allowed
                view.policy = blocking
                change(&view)
                update(view)
                settle(editor)
                XCTAssertEqual(provider.requests.count, 2, name)
                XCTAssertEqual((view.provider as? RecordingImageProvider)?.requests.count, name == "Provider" ? 0 : 2, name)
                XCTAssertEqual(loadedImageCount(in: editor), 0, name)
            }
        }

        func testTheDocumentAndThePolicyCanChangeInAnyOrder() throws {
            let next = MarkdownDocument(markdown: markdown(image: "b.png"))
            let nextURL = try XCTUnwrap(URL(string: "https://example.com/docs/b.png"))
            for isPolicyFirst in [true, false] {
                func change(_ editor: MarkdownTextView, to policy: MarkdownEditorImageLoadingPolicy) {
                    if isPolicyFirst {
                        editor.imageLoadingPolicy = policy
                    }
                    editor.document = next
                    editor.imageLoadingPolicy = policy
                    settle(editor)
                }
                let relaxed = RecordingImageProvider()
                let first = showEditor(markdown(image: "a.png"), provider: relaxed, layout: false)
                first.imageLoadingPolicy = blocking
                settle(first)
                change(first, to: .allowAll)
                XCTAssertEqual(relaxed.requests, [nextURL, nextURL], "Policy first: \(isPolicyFirst)")

                let restricted = RecordingImageProvider()
                let second = showEditor(markdown(image: "a.png"), provider: restricted)
                waitForLoadedImages(2, in: second)
                change(second, to: blocking)
                XCTAssertFalse(restricted.requests.contains(nextURL), "Policy first: \(isPolicyFirst)")
            }
        }

        func testANewPolicyDoesNotRequestImagesThatFailedAgain() {
            let provider = RecordingImageProvider()
            provider.isFailing = true
            let editor = showEditor(markdown(image: "a.png"), provider: provider)
            settle(editor)
            XCTAssertEqual(provider.requests.count, 2)
            editor.imageLoadingPolicy = .allowing(schemes: ["https"])
            settle(editor)
            XCTAssertEqual(provider.requests.count, 2)
        }

        func testTheSameURLInTwoParagraphsIsRequestedAtMostTwice() {
            let provider = RecordingImageProvider()
            let editor = showEditor("![a](images/chart.png)\n\n![b](images/chart.png)\n\nOutro", provider: provider)
            waitForLoadedImages(2, in: editor)
            editor.selectedRange = NSRange(location: textLength(of: editor), length: 0)
            pressReturn(in: editor)
            editor.selectedRange = NSRange(location: 0, length: 0)
            type("x", in: editor)
            settle(editor)
            XCTAssertEqual(Set(provider.requests), [chart])
            XCTAssertLessThanOrEqual(provider.requests.count, 2)
        }

        // MARK: - Helpers

        /// A policy that allows none of the images in these tests.
        private let blocking = MarkdownEditorImageLoadingPolicy.allowing(schemes: ["https"], hosts: ["images.example.com"])

        /// A document with the image in its text and in a table cell.
        private func markdown(image: String) -> String {
            "![body](\(image))\n\n| Image |\n| - |\n| ![cell](\(image)) |"
        }

        private struct HostedEditor: View {
            var markdown: String
            var baseURL: URL?
            var policy: MarkdownEditorImageLoadingPolicy
            var provider: any MarkdownEditorImageProvider

            var body: some View {
                MarkdownEditor(document: .constant(MarkdownDocument(markdown: markdown)), baseURL: baseURL)
                    .markdownEditorImageProvider(provider)
                    .markdownEditorImageLoadingPolicy(policy)
            }
        }

        private func assertRequestedOnce(
            _ provider: RecordingImageProvider,
            in editor: MarkdownTextView,
            _ step: String,
            file: StaticString = #filePath,
            line: UInt = #line
        ) {
            settle(editor)
            XCTAssertEqual(provider.requests, [chart], step, file: file, line: line)
            XCTAssertEqual(loadedImageCount(in: editor), 1, "\(step): the image stays shown", file: file, line: line)
        }

        /// Lays out the editor and gives any image request time to start.
        private func settle(_ editor: MarkdownTextView) {
            for _ in 0 ..< 5 {
                layout(editor)
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
            }
            layout(editor)
        }

        private func waitForLoadedImages(_ count: Int, in editor: MarkdownTextView, file: StaticString = #filePath, line: UInt = #line) {
            let deadline = Date(timeIntervalSinceNow: 2)
            while loadedImageCount(in: editor) < count, Date() < deadline {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
                layout(editor)
            }
            XCTAssertEqual(loadedImageCount(in: editor), count, "Loaded images", file: file, line: line)
            settle(editor)
        }

        private func imageAttachments(in editor: MarkdownTextView) -> [MarkdownImageAttachment] {
            let storage: NSTextStorage? = editor.textStorage
            var attachments: [MarkdownImageAttachment] = []
            storage?.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage?.length ?? 0)) { value, _, _ in
                if let attachment = value as? MarkdownImageAttachment {
                    attachments.append(attachment)
                }
            }
            return attachments
        }

        #if os(macOS)
            /// Shows a SwiftUI editor. `update` changes all of its inputs at once.
            private func show(_ view: HostedEditor) throws -> (editor: MarkdownTextView, update: (HostedEditor) -> Void) {
                let host = NSHostingView(rootView: view)
                let window = TestWindow(
                    contentRect: NSRect(x: 0, y: 0, width: 640, height: 600), styleMask: [.borderless], backing: .buffered, defer: false
                )
                window.contentView = host
                addTeardownBlock { @MainActor in window.contentView = nil }
                host.layoutSubtreeIfNeeded()
                func textView(in view: NSView) -> MarkdownTextView? {
                    (view as? MarkdownTextView) ?? view.subviews.lazy.compactMap { textView(in: $0) }.first
                }
                return try (XCTUnwrap(textView(in: host)), { host.rootView = $0 })
            }

            private func showEditor(
                _ markdown: String, provider: any MarkdownEditorImageProvider, layout: Bool = true
            ) -> MarkdownTextView {
                let editor = MarkdownTextView(usingTextLayoutManager: true)
                editor.imageProvider = provider
                editor.baseURL = URL(string: "https://example.com/docs/")
                editor.document = MarkdownDocument(markdown: markdown)
                editor.frame = NSRect(x: 0, y: 0, width: 600, height: 800)
                let window = TestWindow(contentRect: editor.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.contentView = editor
                window.makeKeyAndOrderFront(nil)
                window.makeFirstResponder(editor)
                addTeardownBlock { @MainActor in window.orderOut(nil) }
                if layout {
                    self.layout(editor)
                }
                return editor
            }

            private func layout(_ editor: MarkdownTextView) {
                if let manager = editor.textLayoutManager {
                    manager.ensureLayout(for: manager.documentRange)
                }
                editor.layoutSubtreeIfNeeded()
            }

            private func pressReturn(in editor: MarkdownTextView) {
                editor.insertNewline(nil)
            }

            private func type(_ text: String, in editor: MarkdownTextView) {
                editor.insertText(text, replacementRange: editor.selectedRange())
            }

            private func textLength(of editor: MarkdownTextView) -> Int {
                editor.textStorage?.length ?? 0
            }

            /// Does nothing, because AppKit lays out the whole text without a scroll view.
            private func scrollToEnd(of editor: MarkdownTextView) {}

            /// Image views showing a loaded image, in the editor's text and, unless `body` is set, in its table cells.
            private func loadedImageCount(in editor: MarkdownTextView, body: Bool = false) -> Int {
                imageViews(in: editor, body: body).count { $0.image != nil }
            }

            private func imageViews(in view: NSView, body: Bool) -> [NSImageView] {
                if body, view is NSTextView, !(view is MarkdownTextView) {
                    return []
                }
                return ((view as? NSImageView).map { [$0] } ?? []) + view.subviews.flatMap { imageViews(in: $0, body: body) }
            }
        #else
            /// Shows a SwiftUI editor. `update` changes all of its inputs at once.
            private func show(_ view: HostedEditor) throws -> (editor: MarkdownTextView, update: (HostedEditor) -> Void) {
                let host = UIHostingController(rootView: view)
                let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 358, height: 800))
                window.rootViewController = host
                window.makeKeyAndVisible()
                addTeardownBlock { @MainActor in window.isHidden = true }
                host.view.layoutIfNeeded()
                func textView(in view: UIView) -> MarkdownTextView? {
                    (view as? MarkdownTextView) ?? view.subviews.lazy.compactMap { textView(in: $0) }.first
                }
                return try (XCTUnwrap(textView(in: host.view)), { host.rootView = $0 })
            }

            private func showEditor(
                _ markdown: String, provider: any MarkdownEditorImageProvider, layout: Bool = true
            ) -> MarkdownTextView {
                let editor = MarkdownTextView(usingTextLayoutManager: true)
                editor.imageProvider = provider
                editor.baseURL = URL(string: "https://example.com/docs/")
                editor.document = MarkdownDocument(markdown: markdown)
                editor.frame = CGRect(x: 0, y: 0, width: 358, height: 800)
                let window = UIWindow(frame: editor.frame)
                window.rootViewController = UIViewController()
                window.rootViewController?.view.addSubview(editor)
                window.makeKeyAndVisible()
                _ = editor.becomeFirstResponder()
                addTeardownBlock { @MainActor in window.isHidden = true }
                if layout {
                    self.layout(editor)
                }
                return editor
            }

            private func layout(_ editor: MarkdownTextView) {
                if let manager = editor.textLayoutManager {
                    manager.ensureLayout(for: manager.documentRange)
                }
                editor.layoutIfNeeded()
            }

            private func pressReturn(in editor: MarkdownTextView) {
                editor.insertText("\n")
            }

            private func type(_ text: String, in editor: MarkdownTextView) {
                editor.insertText(text)
            }

            private func textLength(of editor: MarkdownTextView) -> Int {
                editor.textStorage.length
            }

            private func scrollToEnd(of editor: MarkdownTextView) {
                layout(editor)
                editor.contentOffset.y = editor.contentSize.height - editor.bounds.height
            }

            /// Image views showing a loaded image, in the editor's text and, unless `body` is set, in its table cells.
            private func loadedImageCount(in editor: MarkdownTextView, body: Bool = false) -> Int {
                imageViews(in: editor, body: body).count { $0.image != nil }
            }

            private func imageViews(in view: UIView, body: Bool) -> [UIImageView] {
                if body, view is UITextView, !(view is MarkdownTextView) {
                    return []
                }
                return ((view as? UIImageView).map { [$0] } ?? []) + view.subviews.flatMap { imageViews(in: $0, body: body) }
            }
        #endif
    }

    @MainActor private final class RecordingImageProvider: MarkdownEditorImageProvider {
        var requests: [URL] = []
        private(set) var cancellations = 0
        var isFailing = false
        /// Whether requests wait instead of returning an image.
        var isSuspended = false

        func image(for url: URL) async throws -> MarkdownEditorPlatformImage {
            requests.append(url)
            if isFailing {
                throw URLError(.badServerResponse)
            }
            while isSuspended {
                do {
                    try await Task.sleep(for: .milliseconds(5))
                } catch {
                    cancellations += 1
                    throw error
                }
            }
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

    /// Redirects every image to `cdn.example.net`, the way `ImageHTTP.fetch` does.
    private final class RedirectingImageServer: Sendable {
        private struct State {
            var requestCount = 0
            var followedRedirects = 0
            var isHolding = false
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        var requestCount: Int {
            state.withLock { $0.requestCount }
        }

        var followedRedirects: Int {
            state.withLock { $0.followedRedirects }
        }

        /// Whether requests wait before they are redirected.
        var isHolding: Bool {
            get { state.withLock { $0.isHolding } }
            set { state.withLock { $0.isHolding = newValue } }
        }

        func respond(to request: URLRequest) async throws -> (Data, URLResponse) {
            state.withLock { $0.requestCount += 1 }
            while isHolding {
                try await Task.sleep(for: .milliseconds(5))
            }
            let url = try XCTUnwrap(request.url)
            let end = try XCTUnwrap(URL(string: "https://cdn.example.net/image.png"))
            let isAllowed = ImageURLRule.current.allows(end)
            if isAllowed {
                state.withLock { $0.followedRedirects += 1 }
            }
            let image = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jYioAAAAASUVORK5CYII="))
            let response = try XCTUnwrap(HTTPURLResponse(
                url: url, statusCode: isAllowed ? 200 : 302, httpVersion: nil, headerFields: ["Cache-Control": "max-age=60"]
            ))
            return (isAllowed ? image : Data(), response)
        }
    }
#endif
