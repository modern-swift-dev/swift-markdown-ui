import Foundation

/// The HTTP rules both libraries' image loaders follow: freshness, revalidation and response limits.
package enum ImageHTTP {
    /// HTTP validators that let a stale decoded image be revalidated instead of downloaded again.
    package struct Validators: Hashable, Sendable {
        package var entityTag: String?
        package var lastModified: String?

        /// Returns `nil` when the response has no validators or must not be stored.
        package init?(response: HTTPURLResponse, merging previous: Validators? = nil) {
            guard !ImageHTTP.cacheDirectives(of: response).contains(where: { $0.hasPrefix("no-store") }) else {
                return nil
            }
            entityTag = response.value(forHTTPHeaderField: "ETag") ?? previous?.entityTag
            lastModified = response.value(forHTTPHeaderField: "Last-Modified") ?? previous?.lastModified
            guard entityTag != nil || lastModified != nil else {
                return nil
            }
        }
    }

    /// Responses larger than this are rejected before they are buffered in full.
    package static let maximumResponseByteCount = 50 * 1024 * 1024

    /// The most requests that an ``ImageRequestQueue`` runs at once.
    package static let maximumRunningRequests = 12

    /// Creates a session whose HTTP cache stays separate from `URLSession.shared`.
    package static func makeSession(cacheDirectoryName: String) -> URLSession {
        let configuration = URLSessionConfiguration.default
        let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(cacheDirectoryName, isDirectory: true)
        configuration.urlCache = URLCache(
            memoryCapacity: 20 * 1024 * 1024, diskCapacity: 200 * 1024 * 1024, directory: directory
        )
        // The first limit restarts whenever data arrives, so the second one bounds the whole request.
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 22
        // Both limits include the time a request waits for a connection. With one for every running
        // request, none waits, even when they all redirect to one host.
        configuration.httpMaximumConnectionsPerHost = maximumRunningRequests
        return URLSession(configuration: configuration)
    }

    /// How a request uses responses stored from earlier requests.
    package enum Caching: Sendable {
        /// The session's HTTP cache may answer.
        case useStoredResponse
        /// The server is asked for the whole image, for example to check a redirect again.
        case reload
        /// The server is asked whether a decoded image is still current.
        case revalidate(Validators)

        package var validators: Validators? {
            if case let .revalidate(validators) = self {
                validators
            } else {
                nil
            }
        }
    }

    /// Creates a request for an image.
    package static func request(for url: URL, caching: Caching) -> URLRequest {
        var request = URLRequest(url: url)
        switch caching {
            case .useStoredResponse:
                break
            case .reload,
                 .revalidate:
                // Keeps URLCache from repeating a stored redirect, or turning a 304 into a stored 200 body.
                request.cachePolicy = .reloadIgnoringLocalCacheData
        }
        if let validators = caching.validators {
            if let entityTag = validators.entityTag {
                request.setValue(entityTag, forHTTPHeaderField: "If-None-Match")
            }
            if let lastModified = validators.lastModified {
                request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
            }
        }
        return request
    }

    /// The error for an image that a view's rule keeps it from receiving because of a redirect.
    package static let blockedRedirect = URLError(.badServerResponse, userInfo: [
        NSLocalizedDescriptionKey: "The image redirects to a URL that the image loading policy blocks."
    ])

    /// Downloads a response, following only the redirects that ``ImageURLRule/current`` allows.
    ///
    /// The body of an unsuccessful HTTP response, including a blocked redirect, is empty.
    package static func fetch(_ request: URLRequest, session: URLSession) async throws -> (Data, URLResponse) {
        // Streaming the body lets oversized responses fail before they are fully buffered.
        let (bytes, response) = try await session.bytes(for: request, delegate: RedirectFilter(rule: .current))
        try Task.checkCancellation()
        if let response = response as? HTTPURLResponse, !(200 ..< 300 ~= response.statusCode) {
            return (Data(), response)
        }
        return (try await body(of: bytes, expectedContentLength: response.expectedContentLength), response)
    }

    /// Collects a response body, rejecting it once its declared or received size exceeds the limit.
    package static func body<Bytes: AsyncSequence>(
        of bytes: Bytes, expectedContentLength: Int64, limit: Int = maximumResponseByteCount
    ) async throws -> Data where Bytes.Element == UInt8 {
        func tooLarge() -> URLError {
            URLError(.dataLengthExceedsMaximum, userInfo: [
                NSLocalizedDescriptionKey: "The image response is larger than the \(limit)-byte limit."
            ])
        }
        guard expectedContentLength <= limit else {
            throw tooLarge()
        }
        var body: [UInt8] = []
        body.reserveCapacity(max(0, Int(expectedContentLength)))
        for try await byte in bytes {
            guard body.count < limit else {
                throw tooLarge()
            }
            body.append(byte)
        }
        try Task.checkCancellation()
        return Data(body)
    }

    /// Configured once and never mutated afterwards. `DateFormatter` is documented as thread safe
    /// for formatting and parsing on the supported OS versions, so concurrent downloads may share it.
    private static let httpDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
        return formatter
    }()

    package static func cacheDirectives(of response: HTTPURLResponse) -> [String] {
        (response.value(forHTTPHeaderField: "Cache-Control") ?? "")
            .lowercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// Honor explicit freshness only; stale images with validators are revalidated instead.
    package static func cacheExpiration(for response: HTTPURLResponse, now: Date = Date()) -> Date? {
        let directives = cacheDirectives(of: response)
        guard !directives.contains(where: { $0.hasPrefix("no-store") || $0.hasPrefix("no-cache") }),
              let maxAge = directives.first(where: { $0.hasPrefix("max-age=") }),
              let seconds = TimeInterval(
                  maxAge.dropFirst("max-age=".count)
                      .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
              ), seconds > 0 else {
            return nil
        }
        var age = max(0, TimeInterval(response.value(forHTTPHeaderField: "Age") ?? "0") ?? 0)
        if let dateHeader = response.value(forHTTPHeaderField: "Date"),
           let date = httpDateFormatter.date(from: dateHeader) {
            age = max(age, now.timeIntervalSince(date))
        }
        // A short upper bound also limits freshness when a server advertises a long lifetime.
        let lifetime = min(60, max(0, seconds - age))
        return lifetime > 0 ? now.addingTimeInterval(lifetime) : nil
    }
}

private final class RedirectFilter: NSObject, URLSessionTaskDelegate {
    private let rule: ImageURLRule

    init(rule: ImageURLRule) {
        self.rule = rule
    }

    /// Refusing a redirect completes the task with the redirect response itself.
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
        request.url.map(rule.allows) == true ? request : nil
    }
}
