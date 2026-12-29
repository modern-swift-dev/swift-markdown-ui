import Foundation
import ImageIO
internal import MarkdownUICore

#if os(iOS) || os(visionOS)
    import UIKit
#elseif canImport(AppKit)
    import AppKit
#endif

#if os(iOS) || os(visionOS) || canImport(AppKit)
    /// Provider-scoped resource sharing that decodes off the main actor at display resolution
    /// while preserving the point size of native platform image decoding.
    @MainActor final class MarkdownEditorImageLoader {
        struct Resource {
            let image: MarkdownEditorPlatformImage
            let cost: Int
            /// Reuse without contacting the server until this date.
            let expiration: Date?
            /// Reuse after a successful conditional request once the resource is stale.
            var validators: ImageHTTP.Validators?
        }

        enum LoadResult {
            case loaded(Resource)
            /// The server confirmed that the revalidated image is still current.
            case notModified(expiration: Date?, validators: ImageHTTP.Validators?)
        }

        typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

        private final class CachedImage {
            let resource: Resource
            /// The redirects the image was downloaded through.
            let redirects: Set<URL>
            init(_ resource: Resource, redirects: Set<URL>) {
                self.resource = resource
                self.redirects = redirects
            }
        }

        private struct Job {
            let url: URL
            /// The stale image a conditional request may confirm.
            let revalidating: CachedImage?
            let caching: ImageHTTP.Caching
            var waiters: [UUID: CheckedContinuation<MarkdownEditorPlatformImage, any Error>]
            let rules: ImageRequestRules
        }

        private let cache = NSCache<NSURL, CachedImage>()
        private let maximumCacheCost: Int
        private let now: @MainActor () -> Date
        private let sleepUntil: @MainActor (Date) async throws -> Void
        private var latestExpiration: Date?
        /// Entries without validators, which idle expiry releases. NSCache can't enumerate its keys,
        /// and entries with validators stay cached for conditional requests until NSCache evicts them.
        private var expiringURLs: Set<URL> = []
        private var expirationTask: Task<Void, Never>?
        private let load: @MainActor (URL, ImageHTTP.Caching) async throws -> LoadResult
        private var jobs: [UUID: Job] = [:]
        private var jobForURL: [URL: UUID] = [:]
        private var pending: [UUID] = []
        private var pendingHead = 0
        private(set) var pendingLoadCount = 0
        private var running: [UUID: Task<Void, Never>] = [:]

        /// The loader behind every `MarkdownURLSessionImageProvider()`, so editors share one cache.
        static let shared = MarkdownEditorImageLoader()

        /// Images with more pixels than this (512 MB at 4 bytes per pixel) are rejected before decoding.
        nonisolated static let maximumPixelCount = 128 * 1024 * 1024

        var pendingStorageCount: Int {
            pending.count
        }

        convenience init(
            maximumCacheCost: Int = 64 * 1024 * 1024,
            now: @escaping @MainActor () -> Date = { Date() },
            sleepUntil: @escaping @MainActor (Date) async throws -> Void = { deadline in
                try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            },
            fetch: @escaping Fetch = { try await ImageHTTP.fetch($0, session: MarkdownEditorImageLoader.session) }
        ) {
            self.init(maximumCacheCost: maximumCacheCost, now: now, sleepUntil: sleepUntil, loadResult: { url, caching in
                try await MarkdownEditorImageLoader.load(
                    url, caching: caching, maximumPixelSize: MarkdownEditorImageLoader.maximumPixelSize(), fetch: fetch
                )
            })
        }

        /// Loads resources without HTTP revalidation.
        convenience init(
            maximumCacheCost: Int = 64 * 1024 * 1024,
            now: @escaping @MainActor () -> Date = { Date() },
            sleepUntil: @escaping @MainActor (Date) async throws -> Void = { deadline in
                try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow)))
            },
            load: @escaping @MainActor (URL) async throws -> Resource
        ) {
            self.init(maximumCacheCost: maximumCacheCost, now: now, sleepUntil: sleepUntil, loadResult: { url, _ in
                try await .loaded(load(url))
            })
        }

        private init(
            maximumCacheCost: Int,
            now: @escaping @MainActor () -> Date,
            sleepUntil: @escaping @MainActor (Date) async throws -> Void,
            loadResult load: @escaping @MainActor (URL, ImageHTTP.Caching) async throws -> LoadResult
        ) {
            precondition(maximumCacheCost >= 0)
            self.maximumCacheCost = maximumCacheCost
            self.now = now
            self.sleepUntil = sleepUntil
            self.load = load
            cache.totalCostLimit = maximumCacheCost
            cache.countLimit = 128
        }

        deinit {
            expirationTask?.cancel()
        }

        /// - Parameter rule: The rule redirects must follow. The caller checks the image's own URL.
        func image(for url: URL, rule: ImageURLRule = .current) async throws -> MarkdownEditorPlatformImage {
            try Task.checkCancellation()
            if let cached = cache.object(forKey: url as NSURL), let expiration = cached.resource.expiration, expiration > now() {
                guard cached.redirects.allSatisfy(rule.allows) else {
                    throw ImageHTTP.blockedRedirect
                }
                return cached.resource.image
            }
            let waiterID = UUID()
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    // Cancellation can arrive between entering this method and installing the handler.
                    guard !Task.isCancelled else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    enqueue(continuation, for: waiterID, url: url, rule: rule)
                    startPendingLoads()
                }
            } onCancel: {
                Task { @MainActor in self.cancel(waiterID: waiterID, url: url) }
            }
        }

        /// Joins the request for an image, or queues a new one.
        private func enqueue(
            _ continuation: CheckedContinuation<MarkdownEditorPlatformImage, any Error>, for waiterID: UUID, url: URL, rule: ImageURLRule
        ) {
            if let jobID = jobForURL[url] {
                jobs[jobID]?.waiters[waiterID] = continuation
                jobs[jobID]?.rules.add(rule, for: waiterID)
                return
            }
            let jobID = UUID()
            let rules = ImageRequestRules()
            rules.add(rule, for: waiterID)
            let (stale, caching) = staleImage(for: url, rule: rule)
            jobs[jobID] = Job(url: url, revalidating: stale, caching: caching, waiters: [waiterID: continuation], rules: rules)
            jobForURL[url] = jobID
            pending.append(jobID)
            pendingLoadCount += 1
        }

        /// Returns the stale image that a conditional request may confirm, so a 304 response can reuse it without decoding.
        private func staleImage(for url: URL, rule: ImageURLRule) -> (image: CachedImage?, caching: ImageHTTP.Caching) {
            guard let cached = cache.object(forKey: url as NSURL) else {
                return (nil, .useStoredResponse)
            }
            // The server may have stopped redirecting to a URL that the rule blocks, so ask it for the whole image.
            let isAllowed = cached.redirects.allSatisfy(rule.allows)
            guard let validators = cached.resource.validators else {
                removeCachedImage(for: url)
                return (nil, isAllowed ? .useStoredResponse : .reload)
            }
            return isAllowed ? (cached, .revalidate(validators)) : (nil, .reload)
        }

        private func cancel(waiterID: UUID, url: URL) {
            guard let jobID = jobForURL[url],
                  let continuation = jobs[jobID]?.waiters.removeValue(forKey: waiterID) else {
                return
            }
            continuation.resume(throwing: CancellationError())
            jobs[jobID]?.rules.remove(waiterID)
            if jobs[jobID]?.waiters.isEmpty == true {
                jobs.removeValue(forKey: jobID)
                jobForURL.removeValue(forKey: url)
                if running[jobID] == nil {
                    pendingLoadCount -= 1
                    compactPendingIfNeeded()
                }
                // Cancellation keeps its slot occupied until the load actually finishes.
                running[jobID]?.cancel()
            }
        }

        private func startPendingLoads() {
            while running.count < 4, pendingHead < pending.count {
                let jobID = pending[pendingHead]
                pendingHead += 1
                guard let job = jobs[jobID] else {
                    continue
                }
                pendingLoadCount -= 1
                let load = self.load
                running[jobID] = Task { @MainActor in
                    let result: Result<LoadResult, any Error>
                    do {
                        try Task.checkCancellation()
                        let loaded = try await ImageURLRule.$current.withValue(job.rules.redirectRule) {
                            try await load(job.url, job.caching)
                        }
                        try Task.checkCancellation()
                        result = .success(loaded)
                    } catch {
                        result = .failure(error)
                    }
                    self.finish(jobID: jobID, result: result)
                }
            }
            compactPendingIfNeeded()
        }

        /// Reclaim consumed and cancelled entries only after at least half the
        /// storage is unused, keeping queue bookkeeping amortized linear.
        private func compactPendingIfNeeded() {
            if pendingLoadCount == 0 {
                pending.removeAll(keepingCapacity: false)
                pendingHead = 0
            } else if pending.count >= 64, pendingLoadCount <= pending.count / 2 {
                pending = pending[pendingHead...].filter { jobs[$0] != nil }
                pendingHead = 0
            }
        }

        private func finish(jobID: UUID, result: Result<LoadResult, any Error>) {
            running.removeValue(forKey: jobID)
            if let job = jobs.removeValue(forKey: jobID) {
                jobForURL.removeValue(forKey: job.url)
                var reusedRedirects: Set<URL> = []
                let image: Result<MarkdownEditorPlatformImage, any Error> = result.flatMap { result in
                    switch result {
                        case let .loaded(resource):
                            insert(resource, redirects: job.rules.redirects, for: job.url)
                            return .success(resource.image)
                        case let .notModified(expiration, validators):
                            guard let stale = job.revalidating else {
                                return .failure(URLError(.badServerResponse))
                            }
                            reusedRedirects = stale.redirects
                            insert(
                                Resource(
                                    image: stale.resource.image, cost: stale.resource.cost, expiration: expiration, validators: validators
                                ),
                                redirects: job.rules.redirects.union(reusedRedirects), for: job.url
                            )
                            return .success(stale.resource.image)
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
                            enqueue(continuation, for: waiterID, url: job.url, rule: rule)
                    }
                }
            }
            startPendingLoads()
        }

        /// Caches fresh images until they expire and images with validators until NSCache evicts them.
        private func insert(_ resource: Resource, redirects: Set<URL>, for url: URL) {
            // A replacement or an uncacheable response supersedes any stale entry.
            removeCachedImage(for: url)
            let expiration = resource.expiration.flatMap { $0 > now() ? $0 : nil }
            guard resource.cost > 0, resource.cost <= maximumCacheCost,
                  expiration != nil || resource.validators != nil else {
                return
            }
            cache.setObject(CachedImage(resource, redirects: redirects), forKey: url as NSURL, cost: resource.cost)
            guard resource.validators == nil, let expiration else {
                return
            }
            expiringURLs.insert(url)
            if expiringURLs.count > 2 * cache.countLimit {
                // Forget entries NSCache already evicted, keeping this index bounded between idle periods.
                expiringURLs = expiringURLs.filter { cache.object(forKey: $0 as NSURL) != nil }
            }
            latestExpiration = max(latestExpiration ?? expiration, expiration)
            if expirationTask == nil {
                scheduleExpiration(at: expiration)
            }
        }

        private func removeCachedImage(for url: URL) {
            cache.removeObject(forKey: url as NSURL)
            expiringURLs.remove(url)
        }

        private func scheduleExpiration(at deadline: Date) {
            let sleepUntil = self.sleepUntil
            expirationTask = Task { @MainActor [weak self] in
                do {
                    try await sleepUntil(deadline)
                    try Task.checkCancellation()
                } catch {
                    return
                }
                self?.expireIdleCache()
            }
        }

        /// Release images without validators once every such resource has expired. Individual
        /// expired entries may remain until the newest deadline (at most one minute after the
        /// last download); NSCache still governs cost and count meanwhile. One deadline and one
        /// task avoid a timer per entry; images with validators stay for conditional requests.
        private func expireIdleCache() {
            expirationTask = nil
            guard let latestExpiration else {
                return
            }
            if latestExpiration > now() {
                scheduleExpiration(at: latestExpiration)
            } else {
                for url in expiringURLs {
                    cache.removeObject(forKey: url as NSURL)
                }
                expiringURLs.removeAll()
                self.latestExpiration = nil
            }
        }

        /// The longest pixel side worth decoding: attachment views draw images aspect-fit into
        /// a fixed box, so no image is drawn larger than the box's longest side.
        static func maximumPixelSize() -> Int {
            #if os(iOS) || os(visionOS)
                let scale = UITraitCollection.current.displayScale
            #else
                let scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 0
            #endif
            let size = MarkdownImageAttachment.imageViewSize
            return Int((max(size.width, size.height) * (scale > 0 ? scale : 3)).rounded(.up))
        }

        /// Downloads and decodes a resource, or revalidates a stale one.
        nonisolated static func load(
            _ url: URL, caching: ImageHTTP.Caching, maximumPixelSize: Int, fetch: Fetch
        ) async throws -> LoadResult {
            let request = ImageHTTP.request(for: url, caching: caching)
            let validators = caching.validators
            let (data, response) = try await fetch(request)
            try Task.checkCancellation()
            let httpResponse = response as? HTTPURLResponse
            if let httpResponse, httpResponse.statusCode == 304, validators != nil {
                return .notModified(
                    expiration: ImageHTTP.cacheExpiration(for: httpResponse),
                    validators: ImageHTTP.Validators(response: httpResponse, merging: validators)
                )
            }
            if let httpResponse, !(200 ..< 300 ~= httpResponse.statusCode) {
                throw URLError(.badServerResponse)
            }
            let (image, cost) = try decode(data, maximumPixelSize: maximumPixelSize)
            try Task.checkCancellation()
            return .loaded(Resource(
                image: image,
                cost: cost,
                expiration: httpResponse.flatMap { ImageHTTP.cacheExpiration(for: $0) },
                validators: httpResponse.flatMap { ImageHTTP.Validators(response: $0) }
            ))
        }

        /// A session created on first use.
        nonisolated static let session = ImageHTTP.makeSession(cacheDirectoryName: "MarkdownUIEditor.MarkdownEditorImageLoader")

        /// Decodes a fully rendered bitmap no larger than `maximumPixelSize`, so drawing on the main
        /// actor doesn't decode. The image reports the point size `UIImage(data:)` or `NSImage(data:)`
        /// would, including EXIF orientation and, on AppKit, DPI metadata. When a rotation swaps axes
        /// that have different DPI, the point size keeps the image's proportions instead.
        nonisolated static func decode(
            _ data: Data, maximumPixelSize: Int, maximumPixelCount: Int = maximumPixelCount
        ) throws -> (image: MarkdownEditorPlatformImage, cost: Int) {
            try Task.checkCancellation()
            let source = CGImageSourceCreateWithData(data as CFData, nil)
            let index = source.map(CGImageSourceGetPrimaryImageIndex) ?? 0
            guard let source,
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
                  let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
                  width > 0, height > 0 else {
                // Formats ImageIO can't describe keep their native decoding and are never cached.
                return (try nativeImage(data), Int.max)
            }
            let (pixels, overflow) = width.multipliedReportingOverflow(by: height)
            // Header dimensions are checked first, so a small file can't claim a huge bitmap.
            guard !overflow, pixels <= maximumPixelCount else {
                throw URLError(.cannotDecodeContentData, userInfo: [
                    NSLocalizedDescriptionKey: "The image's \(width)×\(height) pixels exceed the \(maximumPixelCount)-pixel limit."
                ])
            }
            // Native images keep the encoded data and decode one 4-byte-per-pixel frame when drawn.
            let (nativeCost, nativeOverflow) = data.count.addingReportingOverflow(pixels * 4)
            #if !(os(iOS) || os(visionOS))
                // NSImageView animates multi-frame bitmaps such as GIFs, which a single thumbnail can't.
                if CGImageSourceGetCount(source) > 1 {
                    return (try nativeImage(data), nativeOverflow ? Int.max : nativeCost)
                }
            #endif
            guard let bitmap = CGImageSourceCreateThumbnailAtIndex(source, index, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: max(1, min(maximumPixelSize, max(width, height)))
            ] as CFDictionary) else {
                return (try nativeImage(data), nativeOverflow ? Int.max : nativeCost)
            }
            try Task.checkCancellation()
            // Only this bitmap is retained; the encoded data and any other frames are released.
            let (bitmapCost, bitmapOverflow) = bitmap.bytesPerRow.multipliedReportingOverflow(by: bitmap.height)
            let cost = bitmapOverflow ? Int.max : bitmapCost
            #if os(iOS) || os(visionOS)
                // UIImage(data:) has a scale of 1, so a smaller bitmap gets a proportionally smaller scale.
                let scale = CGFloat(max(bitmap.width, bitmap.height)) / CGFloat(max(width, height))
                return (UIImage(cgImage: bitmap, scale: scale, orientation: .up), cost)
            #else
                // Each stored axis measures 72 / DPI points per pixel. DPI describes the stored axes, so
                // a rotation that swaps them swaps their point lengths too. AppKit draws the bitmap
                // into this size, whether or not ImageIO resampled it to the same proportions.
                func points(_ pixels: Int, dpi key: CFString) -> CGFloat {
                    let dpi = (properties[key] as? NSNumber)?.doubleValue ?? 72
                    return CGFloat(pixels) * 72 / (dpi > 0 ? dpi : 72)
                }
                let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)
                    .flatMap { CGImagePropertyOrientation(rawValue: $0.uint32Value) } ?? .up
                let swapsAxes = [.left, .leftMirrored, .right, .rightMirrored].contains(orientation)
                let storedWidth = points(width, dpi: kCGImagePropertyDPIWidth)
                let storedHeight = points(height, dpi: kCGImagePropertyDPIHeight)
                let size = swapsAxes
                    ? NSSize(width: storedHeight, height: storedWidth)
                    : NSSize(width: storedWidth, height: storedHeight)
                return (NSImage(cgImage: bitmap, size: size), cost)
            #endif
        }

        private nonisolated static func nativeImage(_ data: Data) throws -> MarkdownEditorPlatformImage {
            #if os(iOS) || os(visionOS)
                guard let image = UIImage(data: data) else {
                    throw MarkdownEditorImageProviderError.invalidImageData
                }
            #else
                guard let image = NSImage(data: data) else {
                    throw MarkdownEditorImageProviderError.invalidImageData
                }
            #endif
            return image
        }
    }
#endif
