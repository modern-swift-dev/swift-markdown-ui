import Dispatch
import Foundation
import ImageIO
internal import MarkdownUICore

/// Shares decoded resources across paragraphs without sharing occurrence labels.
actor InlineImageLoader {
    struct Key: Hashable, Sendable {
        let url: URL
        let resolution: DefaultInlineImageProvider.Resolution
    }

    /// A decoded bitmap and its layout size.
    struct Decoded: Sendable {
        let image: CGImage
        /// Larger than the bitmap if it was decoded below its requested size. The proportions can differ too,
        /// because a bitmap is at least one pixel high.
        let size: CGSize

        /// - Parameter size: The layout size, or `nil` for one point per pixel.
        init(image: CGImage, size: CGSize? = nil) {
            self.image = image
            self.size = size ?? CGSize(width: image.width, height: image.height)
        }

        /// The scale that gives the bitmap's longest side its layout size.
        var scale: CGFloat {
            CGFloat(max(image.width, image.height)) / max(size.width, size.height)
        }

        /// Whether the bitmap shows the image in clearly different proportions. Its sides are whole pixels, which
        /// makes no visible difference unless the image is very thin.
        var isDistorted: Bool {
            let ratio = CGFloat(image.width) * size.height / (CGFloat(image.height) * size.width)
            return !(0.9 ... 1.1).contains(ratio)
        }
    }

    struct Resource: Sendable {
        let image: CGImage
        /// The layout size, or `nil` for one point per pixel.
        var size: CGSize?
        /// Reuse without contacting the server until this date.
        let expiration: Date?
        /// Reuse after a successful conditional request once the resource is stale.
        var validators: ImageHTTP.Validators?

        var decoded: Decoded {
            Decoded(image: image, size: size)
        }
    }

    enum LoadResult: Sendable {
        case loaded(Resource)
        /// A response body that still needs to be decoded.
        case downloaded(Data, expiration: Date?, validators: ImageHTTP.Validators?)
        /// The server confirmed that the revalidated image is still current.
        case notModified(expiration: Date?, validators: ImageHTTP.Validators?)
        /// Revalidation failed with a network error or a server error, so the stale image is reused
        /// and stays stale, to be revalidated again by the next request.
        case revalidationFailed
    }

    /// Returns an `HTTPURLResponse` for HTTP URLs and a plain `URLResponse` for `file:` and `data:` URLs.
    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    typealias Decode = @Sendable (Data, Key) async throws -> Decoded

    /// Images with more pixels than this (128 MB at 4 bytes per pixel) are decoded at a
    /// reduced size that keeps their natural layout size, whatever the requested resolution.
    static let maximumDecodedPixelCount = 32 * 1024 * 1024

    static let shared = InlineImageLoader()

    private struct Job {
        let key: Key
        /// The stale image a conditional request may confirm.
        let revalidating: CachedImage?
        let caching: ImageHTTP.Caching
        var waiters: [UUID: CheckedContinuation<Decoded, any Error>]
        let rules: ImageRequestRules
    }

    private struct CachedImage {
        let image: Decoded
        let cost: Int
        /// The redirects the image was downloaded through.
        let redirects: Set<URL>
        /// `nil` once stale; stale entries are kept only when they have validators.
        var expiration: Date?
        var validators: ImageHTTP.Validators?
        /// Neighbors in recency order, so lookups and evictions don't scan the cache.
        var older: Key?
        var newer: Key?
    }

    private let maximumConcurrentDecodes: Int
    private let maximumCacheCost: Int
    private let maximumCacheCount: Int
    private let now: @Sendable () -> Date
    private let sleepUntil: @Sendable (Date) async throws -> Void
    private var expirationTask: Task<Void, Never>?
    private var scheduledExpiration: Date?
    private var expirationGeneration: UInt64 = 0
    private var memoryPressureObserver: MemoryPressureObserver?
    private let load: @Sendable (Key, ImageHTTP.Caching) async throws -> LoadResult
    private let decode: Decode
    private var jobs: [UUID: Job] = [:]
    private var jobForKey: [Key: UUID] = [:]
    /// Limits downloads; decoding has its own limit so CPU-bound work doesn't hold network slots.
    private var downloads: ImageRequestQueue<UUID>

    var pendingLoadCount: Int {
        downloads.waitingCount
    }

    private var running: [UUID: Task<Void, Never>] = [:]
    private var decodeCount = 0
    private var decodeWaiters: [(jobID: UUID, continuation: CheckedContinuation<Void, any Error>)] = []
    private var cache: [Key: CachedImage] = [:]
    private var cacheCost = 0
    private var oldestKey: Key?
    private var newestKey: Key?

    init(
        maximumConcurrentLoads: Int = 6,
        maximumConcurrentDecodes: Int = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount / 2)),
        maximumCacheCost: Int = 64 * 1024 * 1024,
        maximumCacheCount: Int = 256,
        now: @escaping @Sendable () -> Date = { Date() },
        sleepUntil: @escaping @Sendable (Date) async throws -> Void = { deadline in
            try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
        },
        fetch: @escaping Fetch = { try await ImageHTTP.fetch($0, session: InlineImageLoader.session) },
        decode: @escaping Decode = { data, key in try InlineImageLoader.decode(data, resolution: key.resolution) }
    ) {
        self.init(
            maximumConcurrentLoads: maximumConcurrentLoads,
            maximumConcurrentDecodes: maximumConcurrentDecodes,
            maximumCacheCost: maximumCacheCost,
            maximumCacheCount: maximumCacheCount,
            now: now,
            sleepUntil: sleepUntil,
            loadResult: { key, caching in
                try await Self.load(key, caching: caching, fetch: fetch, now: now)
            },
            decode: decode
        )
    }

    /// Loads resources without HTTP revalidation.
    init(
        maximumConcurrentLoads: Int = 4,
        maximumCacheCost: Int = 64 * 1024 * 1024,
        maximumCacheCount: Int = 256,
        now: @escaping @Sendable () -> Date = { Date() },
        sleepUntil: @escaping @Sendable (Date) async throws -> Void = { deadline in
            try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
        },
        load: @escaping @Sendable (Key) async throws -> Resource
    ) {
        self.init(
            maximumConcurrentLoads: maximumConcurrentLoads,
            maximumConcurrentDecodes: 1,
            maximumCacheCost: maximumCacheCost,
            maximumCacheCount: maximumCacheCount,
            now: now,
            sleepUntil: sleepUntil,
            loadResult: { key, _ in .loaded(try await load(key)) },
            decode: { data, key in try InlineImageLoader.decode(data, resolution: key.resolution) }
        )
    }

    private init(
        maximumConcurrentLoads: Int,
        maximumConcurrentDecodes: Int,
        maximumCacheCost: Int,
        maximumCacheCount: Int,
        now: @escaping @Sendable () -> Date,
        sleepUntil: @escaping @Sendable (Date) async throws -> Void,
        loadResult: @escaping @Sendable (Key, ImageHTTP.Caching) async throws -> LoadResult,
        decode: @escaping Decode
    ) {
        precondition(maximumConcurrentDecodes > 0)
        precondition(maximumCacheCost >= 0 && maximumCacheCount > 0)
        self.downloads = ImageRequestQueue(sharedSlots: maximumConcurrentLoads)
        self.maximumConcurrentDecodes = maximumConcurrentDecodes
        self.maximumCacheCost = maximumCacheCost
        self.maximumCacheCount = maximumCacheCount
        self.now = now
        self.sleepUntil = sleepUntil
        self.load = loadResult
        self.decode = decode
    }

    deinit {
        expirationTask?.cancel()
    }

    /// - Parameter rule: The rule redirects must follow. The caller checks the image's own URL.
    func image(for key: Key, rule: ImageURLRule = .current) async throws -> Decoded {
        try Task.checkCancellation()
        if let cached = cache[key], let expiration = cached.expiration, expiration > now() {
            guard cached.redirects.allSatisfy(rule.allows) else {
                throw ImageHTTP.blockedRedirect
            }
            markRecentlyUsed(key)
            return cached.image
        }
        let waiterID = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Cancellation can arrive between entering this method and installing the handler.
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                enqueue(continuation, for: waiterID, key: key, rule: rule)
                startPendingLoads()
            }
        } onCancel: {
            Task { await self.cancel(waiterID: waiterID, key: key) }
        }
    }

    /// Joins the request for an image, or queues a new one.
    private func enqueue(
        _ continuation: CheckedContinuation<Decoded, any Error>, for waiterID: UUID, key: Key, rule: ImageURLRule
    ) {
        if let jobID = jobForKey[key] {
            jobs[jobID]?.waiters[waiterID] = continuation
            jobs[jobID]?.rules.add(rule, for: waiterID)
            return
        }
        let jobID = UUID()
        let rules = ImageRequestRules()
        rules.add(rule, for: waiterID)
        let (stale, caching) = staleImage(for: key, rule: rule)
        jobs[jobID] = Job(key: key, revalidating: stale, caching: caching, waiters: [waiterID: continuation], rules: rules)
        jobForKey[key] = jobID
        downloads.add(jobID, url: key.url)
    }

    /// Returns the stale image that a conditional request may confirm, so a 304 response can reuse it without decoding.
    private func staleImage(for key: Key, rule: ImageURLRule) -> (image: CachedImage?, caching: ImageHTTP.Caching) {
        guard let cached = cache[key] else {
            return (nil, .useStoredResponse)
        }
        // The server may have stopped redirecting to a URL that the rule blocks, so ask it for the whole image.
        let isAllowed = cached.redirects.allSatisfy(rule.allows)
        guard let validators = cached.validators else {
            removeCachedImage(for: key)
            scheduleExpiration()
            return (nil, isAllowed ? .useStoredResponse : .reload)
        }
        cache[key]?.expiration = nil
        markRecentlyUsed(key)
        return isAllowed ? (cached, .revalidate(validators)) : (nil, .reload)
    }

    private func cancel(waiterID: UUID, key: Key) {
        guard let jobID = jobForKey[key],
              let continuation = jobs[jobID]?.waiters.removeValue(forKey: waiterID) else {
            return
        }
        continuation.resume(throwing: CancellationError())
        jobs[jobID]?.rules.remove(waiterID)
        if jobs[jobID]?.waiters.isEmpty == true {
            jobs.removeValue(forKey: jobID)
            jobForKey.removeValue(forKey: key)
            if running[jobID] == nil {
                downloads.remove(jobID)
            }
            // Keep the running slot occupied until cancellation has actually completed.
            running[jobID]?.cancel()
        }
    }

    private func startPendingLoads() {
        while let jobID = downloads.startNext() {
            guard let job = jobs[jobID] else {
                continue
            }
            let load = self.load
            let decode = self.decode
            running[jobID] = Task.detached {
                let result: Result<LoadResult, any Error>
                do {
                    try Task.checkCancellation()
                    var image = try await ImageURLRule.$current.withValue(job.rules.redirectRule) {
                        try await load(job.key, job.caching)
                    }
                    if case let .downloaded(data, expiration, validators) = image {
                        // Let other downloads start while this body waits to be decoded.
                        await self.finishDownload(jobID)
                        try await self.acquireDecodeSlot(for: jobID)
                        let decoded: Result<Decoded, any Error>
                        do {
                            decoded = try .success(await decode(data, job.key))
                        } catch {
                            decoded = .failure(error)
                        }
                        await self.releaseDecodeSlot()
                        let resource = try decoded.get()
                        image = .loaded(Resource(
                            image: resource.image, size: resource.size, expiration: expiration, validators: validators
                        ))
                    }
                    try Task.checkCancellation()
                    result = .success(image)
                } catch {
                    result = .failure(error)
                }
                await self.finish(jobID: jobID, result: result)
            }
        }
    }

    private func finishDownload(_ jobID: UUID) {
        downloads.remove(jobID)
        startPendingLoads()
    }

    private func acquireDecodeSlot(for jobID: UUID) async throws {
        try Task.checkCancellation()
        guard decodeCount >= maximumConcurrentDecodes else {
            decodeCount += 1
            return
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                decodeWaiters.append((jobID, continuation))
            }
        } onCancel: {
            Task { await self.cancelDecodeWait(for: jobID) }
        }
    }

    private func releaseDecodeSlot() {
        if decodeWaiters.isEmpty {
            decodeCount -= 1
        } else {
            // Hand the slot directly to the oldest waiter.
            decodeWaiters.removeFirst().continuation.resume()
        }
    }

    private func cancelDecodeWait(for jobID: UUID) {
        if let index = decodeWaiters.firstIndex(where: { $0.jobID == jobID }) {
            decodeWaiters.remove(at: index).continuation.resume(throwing: CancellationError())
        }
    }

    private func finish(jobID: UUID, result: Result<LoadResult, any Error>) {
        running.removeValue(forKey: jobID)
        downloads.remove(jobID)
        if let job = jobs.removeValue(forKey: jobID) {
            jobForKey.removeValue(forKey: job.key)
            var reusedRedirects: Set<URL> = []
            let image: Result<Decoded, any Error> = result.flatMap { result in
                switch result {
                    case let .loaded(resource):
                        insert(
                            resource.decoded, expiration: resource.expiration, validators: resource.validators,
                            redirects: job.rules.redirects, for: job.key
                        )
                        return .success(resource.decoded)
                    case .downloaded:
                        preconditionFailure("Downloaded bodies are decoded before the job finishes")
                    case let .notModified(expiration, validators):
                        guard let revalidated = job.revalidating else {
                            return .failure(URLError(.badServerResponse))
                        }
                        reusedRedirects = revalidated.redirects
                        insert(
                            revalidated.image, expiration: expiration, validators: validators,
                            redirects: job.rules.redirects.union(reusedRedirects), for: job.key
                        )
                        return .success(revalidated.image)
                    case .revalidationFailed:
                        guard let stale = job.revalidating else {
                            return .failure(URLError(.badServerResponse))
                        }
                        reusedRedirects = stale.redirects
                        return .success(stale.image)
                }
            }
            let hasFailed = (try? image.get()) == nil
            for (waiterID, continuation) in job.waiters {
                switch job.rules.delivery(for: waiterID, hasFailed: hasFailed, reusedRedirects: reusedRedirects) {
                    case .result:
                        continuation.resume(with: image)
                    case .blockedRedirect:
                        continuation.resume(throwing: ImageHTTP.blockedRedirect)
                    case let .retry(rule):
                        enqueue(continuation, for: waiterID, key: job.key, rule: rule)
                }
            }
        }
        startPendingLoads()
    }

    /// Caches fresh images until they expire and images with validators until they are evicted.
    private func insert(
        _ decoded: Decoded, expiration: Date?, validators: ImageHTTP.Validators?, redirects: Set<URL>, for key: Key
    ) {
        // A replacement or an uncacheable response supersedes any stale entry.
        removeCachedImage(for: key)
        let expiration = expiration.flatMap { $0 > now() ? $0 : nil }
        guard expiration != nil || validators != nil else {
            return
        }
        let image = decoded.image
        let (cost, overflow) = image.bytesPerRow.multipliedReportingOverflow(by: image.height)
        guard !overflow, cost <= maximumCacheCost else {
            return
        }
        while let oldestKey, cacheCost > maximumCacheCost - cost || cache.count >= maximumCacheCount {
            removeCachedImage(for: oldestKey)
        }
        cache[key] = CachedImage(image: decoded, cost: cost, redirects: redirects, expiration: expiration, validators: validators)
        cacheCost += cost
        appendNewest(key)
        if memoryPressureObserver == nil {
            memoryPressureObserver = MemoryPressureObserver { [weak self] in
                Task { await self?.purgeCache() }
            }
        }
        // Keep the existing earlier wake-up: it also handles eviction of its original entry.
        if let expiration, scheduledExpiration.map({ expiration < $0 }) ?? true {
            scheduleExpiration(at: expiration)
        }
    }

    private func removeCachedImage(for key: Key) {
        guard let entry = cache.removeValue(forKey: key) else {
            return
        }
        cacheCost -= entry.cost
        unlink(older: entry.older, newer: entry.newer)
    }

    private func markRecentlyUsed(_ key: Key) {
        guard key != newestKey, let entry = cache[key] else {
            return
        }
        unlink(older: entry.older, newer: entry.newer)
        appendNewest(key)
    }

    /// Links an entry that is already in the cache as the most recently used one.
    private func appendNewest(_ key: Key) {
        cache[key]?.older = newestKey
        cache[key]?.newer = nil
        if let newestKey {
            cache[newestKey]?.newer = key
        } else {
            oldestKey = key
        }
        newestKey = key
    }

    private func unlink(older: Key?, newer: Key?) {
        if let older {
            cache[older]?.newer = newer
        } else {
            oldestKey = newer
        }
        if let newer {
            cache[newer]?.older = older
        } else {
            newestKey = older
        }
    }

    /// Releases decoded storage without disturbing downloads or their waiters.
    func purgeCache() {
        cache.removeAll(keepingCapacity: false)
        cacheCost = 0
        oldestKey = nil
        newestKey = nil
        scheduleExpiration(at: nil)
    }

    private func scheduleExpiration() {
        scheduleExpiration(at: cache.values.lazy.compactMap(\.expiration).min())
    }

    private func scheduleExpiration(at deadline: Date?) {
        expirationTask?.cancel()
        expirationTask = nil
        scheduledExpiration = deadline
        expirationGeneration &+= 1
        guard let deadline else {
            return
        }
        let generation = expirationGeneration
        let sleepUntil = self.sleepUntil
        expirationTask = Task.detached { [weak self] in
            do {
                try await sleepUntil(deadline)
                try Task.checkCancellation()
            } catch {
                return
            }
            await self?.expireCache(generation: generation)
        }
    }

    private func expireCache(generation: UInt64) {
        guard generation == expirationGeneration else {
            return
        }
        let currentDate = now()
        // Collect keys first instead of mutating the cache while iterating over it.
        let expiredKeys = cache.compactMap { key, entry in
            entry.expiration.map { $0 <= currentDate } == true ? key : nil
        }
        for key in expiredKeys {
            if cache[key]?.validators == nil {
                removeCachedImage(for: key)
            } else {
                // Stale images with validators stay cached for conditional requests.
                cache[key]?.expiration = nil
            }
        }
        scheduleExpiration()
    }

    /// Downloads and decodes a resource, or revalidates a stale one.
    static func load(
        _ key: Key, caching: ImageHTTP.Caching, fetch: Fetch, now: () -> Date
    ) async throws -> LoadResult {
        let request = ImageHTTP.request(for: key.url, caching: caching)
        let validators = caching.validators
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await fetch(request)
        } catch where validators != nil && !(error is CancellationError) {
            return .revalidationFailed
        }
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse else {
            // `file:` and `data:` responses have no status and aren't cached or revalidated.
            return .downloaded(data, expiration: nil, validators: nil)
        }
        if response.statusCode == 304, validators != nil {
            return .notModified(
                expiration: ImageHTTP.cacheExpiration(for: response, now: now()),
                validators: ImageHTTP.Validators(response: response, merging: validators)
            )
        }
        if validators != nil, 500 ..< 600 ~= response.statusCode {
            return .revalidationFailed
        }
        guard 200 ..< 300 ~= response.statusCode else {
            throw URLError(.badServerResponse)
        }
        return .downloaded(
            data,
            expiration: ImageHTTP.cacheExpiration(for: response, now: now()),
            validators: ImageHTTP.Validators(response: response)
        )
    }

    /// A session created on first use.
    static let session = ImageHTTP.makeSession(cacheDirectoryName: "MarkdownUI.InlineImageLoader")

    static func decode(
        _ data: Data,
        resolution: DefaultInlineImageProvider.Resolution,
        maximumPixelCount: Int = maximumDecodedPixelCount
    ) throws -> Decoded {
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw URLError(.cannotDecodeContentData)
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        guard let width = (properties?[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties?[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else {
            throw URLError(.cannotDecodeContentData)
        }
        let orientation = (properties?[kCGImagePropertyOrientation] as? NSNumber)
            .flatMap { CGImagePropertyOrientation(rawValue: $0.uint32Value) } ?? .up

        // Pixel dimensions come from the header, so oversized images never decode at full size.
        let longestSide = max(width, height)
        let (layoutLongestSide, decodingLimit) = switch resolution {
            case .original: (longestSide, longestSide)
            case let .maximumPixelDimension(dimension): (min(longestSide, dimension), min(longestSide, dimension))
            case let .downsampled(dimension): (longestSide, min(longestSide, dimension))
        }
        let pixelBudgetScale = (Double(maximumPixelCount) / (Double(width) * Double(height))).squareRoot()
        let decodedLongestSide = max(1, Int(min(Double(decodingLimit), Double(longestSide) * pixelBudgetScale)))

        let image: CGImage? = if decodedLongestSide == longestSide, orientation == .up {
            CGImageSourceCreateImageAtIndex(source, 0, [
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary)
        } else {
            // CGImage has no orientation metadata, so thumbnails also normalize the pixels
            // without first decoding a second bitmap.
            thumbnail(source, maximumPixelDimension: decodedLongestSide)
        }
        try Task.checkCancellation()
        guard let image else {
            throw URLError(.cannotDecodeContentData)
        }
        guard decodedLongestSide < layoutLongestSide else {
            return Decoded(image: image)
        }
        let layoutScale = CGFloat(layoutLongestSide) / CGFloat(longestSide)
        let size = CGSize(width: CGFloat(width) * layoutScale, height: CGFloat(height) * layoutScale)
        return Decoded(image: image, size: orientation.swapsAxes ? CGSize(width: size.height, height: size.width) : size)
    }

    private static func thumbnail(_ source: CGImageSource, maximumPixelDimension: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixelDimension
        ] as CFDictionary)
    }
}

private extension CGImagePropertyOrientation {
    var swapsAxes: Bool {
        switch self {
            case .left,
                 .leftMirrored,
                 .right,
                 .rightMirrored:
                true
            case .down,
                 .downMirrored,
                 .up,
                 .upMirrored:
                false
        }
    }
}

/// Owns an immutable, resumed dispatch source; callbacks only hop onto the loader actor.
private final class MemoryPressureObserver: @unchecked Sendable {
    private let source: any DispatchSourceMemoryPressure

    init(handler: @escaping @Sendable () -> Void) {
        source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical])
        source.setEventHandler(handler: handler)
        source.resume()
    }

    deinit {
        source.cancel()
    }
}
