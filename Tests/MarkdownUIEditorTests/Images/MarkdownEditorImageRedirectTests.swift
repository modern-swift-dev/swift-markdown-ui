import Foundation
import MarkdownUICore
@testable import MarkdownUIEditor
import os
import XCTest

@MainActor final class MarkdownEditorImageRedirectTests: XCTestCase {
    private let strict = ImageURLRule.allowing(schemes: ["https"], hosts: ["images.invalid"])

    func testBlockedRedirectIsNeverRequested() async {
        let loader = makeLoader()
        await assertBlocked { try await self.load(with: loader, rule: self.strict) }
        XCTAssertEqual(RedirectingURLProtocol.requestedHosts, ["images.invalid"])
    }

    func testAllowedRedirectLoads() async throws {
        let loader = makeLoader()
        try await load(with: loader, rule: .allowing(schemes: ["https"], hosts: ["images.invalid", "tracker.invalid"]))
        XCTAssertEqual(RedirectingURLProtocol.requestedHosts, ["images.invalid", "tracker.invalid"])
    }

    func testCachedImageKeepsItsRedirectsBlocked() async throws {
        let loader = makeLoader()
        try await load(with: loader, rule: .allowAll)
        try await load(with: loader, rule: .allowAll)
        XCTAssertEqual(RedirectingURLProtocol.requestedHosts.count, 2, "The second load comes from the cache")
        await assertBlocked { try await self.load(with: loader, rule: self.strict) }
        XCTAssertEqual(RedirectingURLProtocol.requestedHosts.count, 2)
    }

    func testViewsSharingARequestKeepTheirOwnRules() async throws {
        let loader = makeLoader()
        let blocked = Task { await self.assertBlocked { try await self.load(with: loader, rule: self.strict) } }
        let allowed = Task { try await self.load(with: loader, rule: .allowAll) }
        await blocked.value
        try await allowed.value
        XCTAssertEqual(RedirectingURLProtocol.requestedHosts, ["images.invalid", "tracker.invalid"], "Both views share one request")
    }

    func testProvidersReceiveTheViewsRuleFromTheTask() async {
        let loader = makeLoader()
        await assertBlocked {
            try await ImageURLRule.$current.withValue(self.strict) { try await self.load(with: loader) }
        }
    }

    private func makeLoader() -> MarkdownEditorImageLoader {
        let session = RedirectingURLProtocol.makeSession()
        return MarkdownEditorImageLoader(fetch: { try await ImageHTTP.fetch($0, session: session) })
    }

    private func load(with loader: MarkdownEditorImageLoader, rule: ImageURLRule = .current) async throws {
        let url = try XCTUnwrap(URL(string: "https://images.invalid/start.png"))
        _ = try await loader.image(for: url, rule: rule)
    }

    private func assertBlocked(_ load: @MainActor () async throws -> Void, line: UInt = #line) async {
        do {
            try await load()
            XCTFail("Expected the redirect to be blocked", line: line)
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .badServerResponse, line: line)
        }
    }
}

/// Serves `/start.png` as a redirect to another host's `/end.png`, which holds the image.
private final class RedirectingURLProtocol: URLProtocol, @unchecked Sendable {
    private static let requested = OSAllocatedUnfairLock(initialState: [String]())
    static var requestedHosts: [String] {
        requested.withLock { $0 }
    }

    static func makeSession() -> URLSession {
        requested.withLock { $0 = [] }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RedirectingURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    override static func canInit(with request: URLRequest) -> Bool {
        request.url?.host?.hasSuffix(".invalid") == true
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url, let host = url.host, let end = URL(string: "https://tracker.invalid/end.png"),
              let image = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jYioAAAAASUVORK5CYII="),
              let redirect = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: ["Location": end.absoluteString]),
              let success = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Cache-Control": "max-age=60"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        Self.requested.withLock { $0.append(host) }
        if url.lastPathComponent == "start.png" {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: end), redirectResponse: redirect)
            client?.urlProtocol(self, didReceive: redirect, cacheStoragePolicy: .notAllowed)
        } else {
            client?.urlProtocol(self, didReceive: success, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: image)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
