import Foundation
@testable import MarkdownUI
import MarkdownUICore
import os
import XCTest

@MainActor final class ImageRedirectTests: XCTestCase {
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

    func testViewAllowingTheRedirectLoadsAfterJoiningARequestThatRefusedIt() async throws {
        let server = RedirectingServer()
        let loader = InlineImageLoader(fetch: { try await server.respond(to: $0) })
        server.holdResponses()
        let blocked = Task { await self.assertBlocked { try await self.load(with: loader, rule: self.strict) } }
        try await wait { server.requests.count == 1 }
        let allowed = Task { try await self.load(with: loader, rule: .allowAll) }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(server.requests.count, 1, "The second view joins the first request")
        server.releaseResponses()
        await blocked.value
        try await allowed.value
        XCTAssertEqual(server.requests.count, 2, "Only the view that allows the redirect asks again")
    }

    func testCancellingTheViewThatRefusedARedirectKeepsTheOtherViewsImage() async throws {
        let server = RedirectingServer()
        let loader = InlineImageLoader(fetch: { try await server.respond(to: $0) })
        server.holdResponses()
        let cancelled = Task { try await self.load(with: loader, rule: self.strict) }
        try await wait { server.requests.count == 1 }
        let allowed = Task { try await self.load(with: loader, rule: .allowAll) }
        try await Task.sleep(for: .milliseconds(50))
        cancelled.cancel()
        _ = await cancelled.result
        server.releaseResponses()
        try await allowed.value
    }

    func testStaleRedirectIsCheckedAgainBeforeTheImageIsBlocked() async throws {
        let server = RedirectingServer()
        let loader = InlineImageLoader(fetch: { try await server.respond(to: $0) })
        try await load(with: loader, rule: .allowAll)
        await assertBlocked { try await self.load(with: loader, rule: self.strict) }
        XCTAssertEqual(server.requests.count, 2, "The server still redirects")

        server.stopRedirecting()
        try await load(with: loader, rule: strict)
        XCTAssertEqual(server.requests.count, 3)
        XCTAssertNil(
            server.requests[2].value(forHTTPHeaderField: "If-None-Match"),
            "The blocked image must not be confirmed as the view's image"
        )
    }

    func testStaleImageIsNotReusedForAViewThatBlocksItsRedirect() async throws {
        let server = RedirectingServer()
        let loader = InlineImageLoader(fetch: { try await server.respond(to: $0) })
        try await load(with: loader, rule: .allowAll)
        server.goOffline()
        server.holdResponses()
        let allowed = Task { try await self.load(with: loader, rule: .allowAll) }
        try await wait { server.requests.count == 2 }
        let blocked = Task { try await self.load(with: loader, rule: self.strict) }
        try await Task.sleep(for: .milliseconds(50))
        server.releaseResponses()
        try await allowed.value
        guard case let .failure(error) = await blocked.result else {
            return XCTFail("The stale image came through a redirect that the rule blocks")
        }
        XCTAssertEqual((error as? URLError)?.code, .notConnectedToInternet)
    }

    func testStoredPermanentRedirectIsCheckedAgainBeforeTheImageIsBlocked() async throws {
        let directoryName = "InlineImageLoader.\(UUID())"
        let session = ImageHTTP.makeSession(cacheDirectoryName: directoryName)
        defer {
            session.invalidateAndCancel()
            try? FileManager.default.removeItem(at: .cachesDirectory.appending(path: directoryName))
        }
        for status in [301, 308] {
            let server = try await LoopbackImageServer()
            let loader = InlineImageLoader(fetch: { try await ImageHTTP.fetch($0, session: session) })
            let url = try server.url("start.png", redirectingWithStatus: status)
            _ = try await loader.image(for: .init(url: url, resolution: .original), rule: .allowAll)
            XCTAssertEqual(server.requestedPaths, [url.path(), "/0/end.png"])

            server.stopRedirecting()
            _ = try await loader.image(for: .init(url: url, resolution: .original), rule: .allowing(schemes: ["http"], hosts: ["127.0.0.1"]))
            XCTAssertEqual(server.requestedPaths, [url.path(), "/0/end.png", url.path()], "The server is asked again")
        }
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0 ..< 200 where !condition() {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(condition(), "Timed out waiting for a request")
    }

    private func makeLoader() -> InlineImageLoader {
        let session = RedirectingURLProtocol.makeSession()
        return InlineImageLoader(fetch: { try await ImageHTTP.fetch($0, session: session) })
    }

    private func load(with loader: InlineImageLoader, rule: ImageURLRule = .current) async throws {
        let url = try XCTUnwrap(URL(string: "https://images.invalid/start.png"))
        _ = try await loader.image(for: .init(url: url, resolution: .original), rule: rule)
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

/// Answers with an image that must be revalidated, redirecting the way `ImageHTTP.fetch` does until told to stop.
private final class RedirectingServer: Sendable {
    private struct State {
        var requests: [URLRequest] = []
        var redirects = true
        var isOffline = false
        var isHolding = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var requests: [URLRequest] {
        state.withLock { $0.requests }
    }

    func stopRedirecting() {
        state.withLock { $0.redirects = false }
    }

    func goOffline() {
        state.withLock { $0.isOffline = true }
    }

    func holdResponses() {
        state.withLock { $0.isHolding = true }
    }

    func releaseResponses() {
        state.withLock { $0.isHolding = false }
    }

    func respond(to request: URLRequest) async throws -> (Data, URLResponse) {
        let (redirects, isOffline) = state.withLock {
            $0.requests.append(request)
            return ($0.redirects, $0.isOffline)
        }
        let url = try XCTUnwrap(request.url)
        let end = try XCTUnwrap(URL(string: "https://tracker.invalid/end.png"))
        let isRefused = redirects && !isOffline && !ImageURLRule.current.allows(end)
        while state.withLock({ $0.isHolding }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        if isOffline {
            throw URLError(.notConnectedToInternet)
        }
        let image = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jYioAAAAASUVORK5CYII="))
        let response = try XCTUnwrap(HTTPURLResponse(
            url: url, statusCode: isRefused ? 302 : 200, httpVersion: nil, headerFields: ["ETag": "\"a\"", "Cache-Control": "no-cache"]
        ))
        return (isRefused ? Data() : image, response)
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
