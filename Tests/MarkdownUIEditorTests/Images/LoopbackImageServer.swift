import Foundation
import Network
import os
import XCTest

/// Serves images over loopback connections, so tests see how a session uses connections and timeouts.
///
/// The path is the time in milliseconds that the response takes, such as `/2500/photo.png`. A slow
/// response sends its body steadily. A path such as `/redirect-301/photo.png` redirects with that status.
final class LoopbackImageServer: Sendable {
    private static let image = Data(
        base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jYioAAAAASUVORK5CYII="
    )
    private struct State {
        var requestedPaths: [String] = []
        var redirects = true
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let listener: NWListener
    private let queue = DispatchQueue(label: "LoopbackImageServer")

    init() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [queue, state] connection in
            connection.start(queue: queue)
            Self.receiveRequest(on: connection, queue: queue, state: state)
        }
        listener.start(queue: queue)
        for _ in 0 ..< 200 where listener.state != .ready {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(listener.state, .ready)
    }

    deinit {
        listener.cancel()
    }

    var requestedPaths: [String] {
        state.withLock { $0.requestedPaths }
    }

    func url(_ name: String, takingMilliseconds milliseconds: Int) throws -> URL {
        try url(path: "\(milliseconds)/\(name)")
    }

    /// A URL that redirects to an image on another host, `localhost`, until `stopRedirecting()` is called.
    /// It then holds the image itself.
    func url(_ name: String, redirectingWithStatus status: Int) throws -> URL {
        try url(path: "redirect-\(status)/\(name)")
    }

    func stopRedirecting() {
        state.withLock { $0.redirects = false }
    }

    private func url(path: String) throws -> URL {
        let port = try XCTUnwrap(listener.port)
        return try XCTUnwrap(URL(string: "http://127.0.0.1:\(port.rawValue)/\(path)"))
    }

    /// A session like `session` with one timeout ten times as short.
    static func session(
        like session: URLSession, shortening timeout: ReferenceWritableKeyPath<URLSessionConfiguration, TimeInterval>
    ) -> URLSession {
        let configuration = session.configuration
        configuration.urlCache = nil
        configuration[keyPath: timeout] /= 10
        return URLSession(configuration: configuration)
    }

    private static func receiveRequest(on connection: NWConnection, queue: DispatchQueue, state: OSAllocatedUnfairLock<State>) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
            let path = data.flatMap { String(data: $0, encoding: .utf8) }?.split(separator: " ").dropFirst().first.map(String.init)
            guard let path, let folder = path.split(separator: "/").first, let image else {
                connection.cancel()
                return
            }
            let redirects = state.withLock {
                $0.requestedPaths.append(path)
                return $0.redirects
            }
            let status = folder.hasPrefix("redirect-") ? folder.dropFirst("redirect-".count) : nil
            if let status, redirects, case let .hostPort(_, port) = connection.currentPath?.localEndpoint {
                let location = "http://localhost:\(port.rawValue)/0/end.png"
                let head = "HTTP/1.1 \(status) Redirect\r\nLocation: \(location)\r\nContent-Length: 0\r\n\r\n"
                connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
                receiveRequest(on: connection, queue: queue, state: state)
                return
            }
            // Decoders ignore the bytes after a PNG's end.
            let chunks = [image] + Array(repeating: Data(count: 1), count: (Int(folder) ?? 0) / 100)
            let headers = [
                "HTTP/1.1 200 OK", "Content-Type: image/png", "ETag: \"a\"", "Cache-Control: no-cache",
                "Content-Length: \(chunks.map(\.count).reduce(0, +))"
            ]
            connection.send(content: Data((headers.joined(separator: "\r\n") + "\r\n\r\n").utf8), completion: .contentProcessed { _ in })
            for (index, chunk) in chunks.enumerated() {
                queue.asyncAfter(deadline: .now() + .milliseconds(100 * index)) {
                    connection.send(content: chunk, completion: .contentProcessed { _ in })
                    if index == chunks.count - 1 {
                        receiveRequest(on: connection, queue: queue, state: state)
                    }
                }
            }
        }
    }
}
