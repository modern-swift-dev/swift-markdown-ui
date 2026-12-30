import Foundation
import ImageIO
import MarkdownUICore
@testable import MarkdownUIEditor
import UniformTypeIdentifiers
import XCTest

#if os(macOS)
    import AppKit
#elseif canImport(UIKit)
    import UIKit
#endif

@MainActor final class MarkdownEditorImageLoadingTests: XCTestCase {
    func testProviderCoalescesRequestsAndReusesDecodedImageAcrossViews() async throws {
        let probe = NativeImageProbe()
        let provider = MarkdownURLSessionImageProvider(loader: MarkdownEditorImageLoader(load: probe.load))
        let url = try imageURL()
        let first = MarkdownImageViewLoader(provider: provider, url: url)
        let second = MarkdownImageViewLoader(provider: provider, url: url)
        var firstImage: MarkdownEditorPlatformImage?
        var secondImage: MarkdownEditorPlatformImage?
        first.start(for: self) { firstImage = $0 }
        second.start(for: self) { secondImage = $0 }
        try await wait { probe.started == 1 }
        probe.suspended = false
        try await wait { firstImage != nil && secondImage != nil }
        XCTAssertTrue(firstImage === secondImage)
        let replacement = MarkdownImageViewLoader(provider: provider, url: url)
        var replacementImage: MarkdownEditorPlatformImage?
        replacement.start(for: self) { replacementImage = $0 }
        try await wait { replacementImage != nil }
        XCTAssertTrue(firstImage === replacementImage)
        XCTAssertEqual(probe.started, 1)
    }

    func testDefaultProvidersShareOneLoaderAndInjectedLoadersStaySeparate() {
        let first = MarkdownURLSessionImageProvider()
        let second = MarkdownURLSessionImageProvider()
        XCTAssertFalse(first === second)
        XCTAssertTrue(first.loader === second.loader)
        XCTAssertTrue(first.loader === MarkdownEditorImageLoader.shared)
        let isolated = MarkdownURLSessionImageProvider(loader: MarkdownEditorImageLoader(load: NativeImageProbe().load))
        XCTAssertFalse(isolated.loader === first.loader)
    }

    func testCancellingOneViewKeepsSharedRequestAndCancellingLastStopsIt() async throws {
        let probe = NativeImageProbe()
        let provider = MarkdownURLSessionImageProvider(loader: MarkdownEditorImageLoader(load: probe.load))
        let url = try imageURL()
        let first = MarkdownImageViewLoader(provider: provider, url: url)
        let second = MarkdownImageViewLoader(provider: provider, url: url)
        first.start(for: self) { _ in XCTFail("Cancelled view must not receive image") }
        second.start(for: self) { _ in XCTFail("Cancelled view must not receive image") }
        try await wait { probe.started == 1 }
        try await Task.sleep(for: .milliseconds(20))
        first.cancel(for: self)
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(probe.cancellations, 0)
        second.cancel(for: self)
        try await wait { probe.cancellations == 1 }
        XCTAssertEqual(probe.started, 1)
    }

    func testBoundsActiveRequestsAndSkipsCancelledQueue() async throws {
        let probe = NativeImageProbe()
        let loader = MarkdownEditorImageLoader(load: probe.load)
        let baseURL = try imageURL()
        let requests = (0 ..< 12).map { index in
            Task { try await loader.image(for: baseURL.appendingPathComponent(String(index))) }
        }
        try await wait { probe.started == 4 }
        for request in requests {
            request.cancel()
        }
        for request in requests {
            _ = try? await request.value
        }
        try await wait { probe.cancellations == 4 }
        XCTAssertEqual(probe.started, 4)
    }

    func testViewOwnerDeinitCancelsOutstandingRequest() async throws {
        let provider = SuspendedNativeProvider()
        var loader: MarkdownImageViewLoader? = MarkdownImageViewLoader(provider: provider, url: try imageURL())
        loader?.start(for: self) { _ in XCTFail("Released owner must not receive an image") }
        try await wait { provider.started == 1 }
        loader = nil
        try await wait { provider.cancellations == 1 }
    }

    func testLargeQueueCompactsCancelledRequestsAndDrainsSurvivors() async throws {
        let probe = NativeImageProbe()
        let loader = MarkdownEditorImageLoader(maximumCacheCost: 0, load: probe.load)
        let baseURL = try imageURL()
        let active = (0 ..< 4).map { index in
            Task { try await loader.image(for: baseURL.appendingPathComponent("active-\(index)")) }
        }
        try await wait { probe.started == 4 }
        let queued = (0 ..< 256).map { index in
            Task { try await loader.image(for: baseURL.appendingPathComponent("queued-\(index)")) }
        }
        try await wait { loader.pendingLoadCount == queued.count }
        for request in queued.prefix(192) {
            request.cancel()
        }
        for request in queued.prefix(192) {
            do { _ = try await request.value; XCTFail("Expected cancellation") } catch is CancellationError {} catch { throw error }
        }
        XCTAssertEqual(loader.pendingLoadCount, 64)
        probe.suspended = false
        for request in active + queued.suffix(64) {
            _ = try await request.value
        }
        XCTAssertEqual(Set(probe.startedNames), Set(
            (0 ..< 4).map { "active-\($0)" } + (192 ..< 256).map { "queued-\($0)" }
        ))
        XCTAssertEqual(loader.pendingLoadCount, 0)
    }

    func testCancellingEntireQueueReleasesStorageBeforeActiveRequestsFinish() async throws {
        let probe = NativeImageProbe()
        let loader = MarkdownEditorImageLoader(maximumCacheCost: 0, load: probe.load)
        let baseURL = try imageURL()
        let active = (0 ..< 4).map { index in
            Task { try await loader.image(for: baseURL.appendingPathComponent("active-\(index)")) }
        }
        try await wait { probe.started == 4 }
        let queued = (0 ..< 256).map { index in
            Task { try await loader.image(for: baseURL.appendingPathComponent("cancelled-\(index)")) }
        }
        try await wait { loader.pendingLoadCount == queued.count }
        for request in queued {
            request.cancel()
        }
        for request in queued {
            do { _ = try await request.value; XCTFail("Expected cancellation") } catch is CancellationError {} catch { throw error }
        }
        XCTAssertEqual(loader.pendingLoadCount, 0)
        let replacement = Task { try await loader.image(for: baseURL.appendingPathComponent("replacement")) }
        try await wait { loader.pendingLoadCount == 1 }
        probe.suspended = false
        for request in active + [replacement] {
            _ = try await request.value
        }
        XCTAssertEqual(Set(probe.startedNames), Set((0 ..< 4).map { "active-\($0)" } + ["replacement"]))
        XCTAssertEqual(loader.pendingLoadCount, 0)
    }

    func testCancelledUncooperativeProviderCannotApplyLateResult() async throws {
        let provider = UncooperativeNativeProvider()
        let loader = MarkdownImageViewLoader(provider: provider, url: try imageURL())
        var received = false
        loader.start(for: self) { _ in received = true }
        try await wait { provider.continuation != nil }
        loader.cancel(for: self)
        provider.finish()
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertFalse(received)
    }

    func testCompletedViewImageSurvivesDetachAndReattachWithoutReload() async throws {
        let probe = NativeImageProbe()
        probe.suspended = false
        let provider = MarkdownURLSessionImageProvider(loader: MarkdownEditorImageLoader(maximumCacheCost: 0, load: probe.load))
        let loader = MarkdownImageViewLoader(provider: provider, url: try imageURL())
        var received = 0
        loader.start(for: self) { _ in received += 1 }
        try await wait { received == 1 }
        loader.cancel(for: self)
        loader.start(for: self) { _ in received += 1 }
        XCTAssertEqual(received, 2)
        XCTAssertEqual(probe.started, 1)
    }

    func testCacheSkipsOversizedExpiredAndNoStoreImages() async throws {
        let probe = NativeImageProbe()
        probe.suspended = false
        let url = try imageURL()
        let small = MarkdownEditorImageLoader(maximumCacheCost: 1, load: probe.load)
        _ = try await small.image(for: url)
        _ = try await small.image(for: url)
        XCTAssertEqual(probe.started, 2)
        let noStore = MarkdownEditorImageLoader(load: { url in
            let resource = try await probe.load(url)
            return .init(image: resource.image, cost: resource.cost, expiration: nil)
        })
        _ = try await noStore.image(for: url)
        _ = try await noStore.image(for: url)
        XCTAssertEqual(probe.started, 4)
        let expired = MarkdownEditorImageLoader(load: { url in
            let resource = try await probe.load(url)
            return .init(image: resource.image, cost: resource.cost, expiration: .distantPast)
        })
        _ = try await expired.image(for: url)
        _ = try await expired.image(for: url)
        XCTAssertEqual(probe.started, 6)
    }

    func testHTTPFreshnessDoesNotExtendAlreadyAgedResponse() throws {
        let url = try imageURL()
        let now = Date(timeIntervalSince1970: 1_783_252_800)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
        let oldDate = formatter.string(from: now.addingTimeInterval(-90))
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [
            "Cache-Control": "max-age=120", "Date": oldDate
        ]))
        XCTAssertEqual(ImageHTTP.cacheExpiration(for: response, now: now), now.addingTimeInterval(30))
        let noCache = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [
            "Cache-Control": "max-age=120, no-cache=\"Set-Cookie\""
        ]))
        XCTAssertNil(ImageHTTP.cacheExpiration(for: noCache, now: now))
    }

    func testProviderRejectsHTTPErrorImagesAndPreservesSuccessfulAndNonHTTPResponses() async throws {
        let provider = ImageStatusURLProtocol.provider()
        for path in ["200", "non-http"] {
            let url = try XCTUnwrap(URL(string: "https://\(ImageStatusURLProtocol.host)/\(path)"))
            _ = try await provider.image(for: url)
        }
        for status in [404, 500] {
            let url = try XCTUnwrap(URL(string: "https://\(ImageStatusURLProtocol.host)/\(status)"))
            for _ in 0 ..< 2 {
                do {
                    _ = try await provider.image(for: url)
                    XCTFail("An HTTP error image must not load or become a cached success")
                } catch let error as URLError {
                    XCTAssertEqual(error.code, .badServerResponse)
                }
            }
        }
    }

    func testStaleImagesWithValidatorsAreRevalidatedAndReusedWhenNotModified() async throws {
        let server = try ConditionalImageServer()
        let loader = MarkdownEditorImageLoader(fetch: { request in try await server.respond(to: request) })
        let url = try imageURL()
        server.headers = ["ETag": "\"a\"", "Last-Modified": "Wed, 07 Oct 2026 10:00:00 GMT"]
        let first = try await loader.image(for: url)
        server.status = 304
        server.headers = [:]
        let revalidated = try await loader.image(for: url)
        XCTAssertTrue(first === revalidated, "A 304 response reuses the decoded image")
        XCTAssertNil(server.requests[0].value(forHTTPHeaderField: "If-None-Match"))
        XCTAssertEqual(server.requests[1].value(forHTTPHeaderField: "If-None-Match"), "\"a\"")
        XCTAssertEqual(server.requests[1].value(forHTTPHeaderField: "If-Modified-Since"), "Wed, 07 Oct 2026 10:00:00 GMT")
        XCTAssertEqual(server.requests[1].cachePolicy, .reloadIgnoringLocalCacheData)

        // A 304 without validators keeps the previous ones; a changed image replaces the cached bitmap.
        _ = try await loader.image(for: url)
        XCTAssertEqual(server.requests[2].value(forHTTPHeaderField: "If-None-Match"), "\"a\"")
        server.status = 200
        server.headers = ["ETag": "\"b\""]
        let replacement = try await loader.image(for: url)
        XCTAssertFalse(replacement === first)
        server.status = 304
        let reused = try await loader.image(for: url)
        XCTAssertTrue(reused === replacement)
        XCTAssertEqual(server.requests[4].value(forHTTPHeaderField: "If-None-Match"), "\"b\"")
        XCTAssertNil(server.requests[4].value(forHTTPHeaderField: "If-Modified-Since"))
    }

    func testResponsesWithoutValidatorsOrWithNoStoreAreNotRevalidated() async throws {
        for headers in [[:], ["ETag": "\"a\"", "Cache-Control": "no-store"]] {
            let server = try ConditionalImageServer()
            let loader = MarkdownEditorImageLoader(fetch: { request in try await server.respond(to: request) })
            server.headers = headers
            let first = try await loader.image(for: imageURL())
            let second = try await loader.image(for: imageURL())
            XCTAssertFalse(first === second, "\(headers)")
            XCTAssertEqual(server.requests.count, 2)
            XCTAssertNil(server.requests[1].value(forHTTPHeaderField: "If-None-Match"), "\(headers)")
        }
        // A 304 to an unconditional request has no image to reuse.
        let server = try ConditionalImageServer()
        server.status = 304
        let loader = MarkdownEditorImageLoader(fetch: { request in try await server.respond(to: request) })
        do {
            _ = try await loader.image(for: imageURL())
            XCTFail("An unexpected 304 must not load")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .badServerResponse)
        }
    }

    func testIdleCleanupKeepsImagesWithValidators() async throws {
        let clock = NativeImageExpirationClock()
        // Response freshness is measured against the current date.
        clock.now = Date()
        let sleeper = NativeImageExpirationSleeper()
        let server = try ConditionalImageServer()
        let loader = MarkdownEditorImageLoader(now: { clock.now }, sleepUntil: sleeper.sleep, fetch: { request in
            try await server.respond(to: request)
        })
        let unvalidatedURL = try imageURL()
        let validatedURL = unvalidatedURL.appendingPathComponent("validated")
        server.headers = ["Cache-Control": "max-age=10"]
        var unvalidated: MarkdownEditorPlatformImage? = try await loader.image(for: unvalidatedURL)
        let unvalidatedBacking = NativeImageWeakReference(unvalidated)
        unvalidated = nil
        server.headers = ["Cache-Control": "max-age=10", "ETag": "\"a\""]
        var validated: MarkdownEditorPlatformImage? = try await loader.image(for: validatedURL)
        let validatedBacking = NativeImageWeakReference(validated)
        validated = nil
        try await wait { sleeper.isSleeping }
        clock.now.addTimeInterval(11)
        sleeper.wake()
        try await wait { unvalidatedBacking.value == nil }
        XCTAssertNotNil(validatedBacking.value, "Images with validators outlive idle cleanup")
        server.status = 304
        server.headers = [:]
        let revalidated = try await loader.image(for: validatedURL)
        XCTAssertTrue(revalidated === validatedBacking.value)
        XCTAssertEqual(server.requests.last?.value(forHTTPHeaderField: "If-None-Match"), "\"a\"")
        XCTAssertEqual(server.requests.count, 3)
    }

    func testStalledServerDoesNotHoldUpImagesFromAnotherServer() async throws {
        let probe = NativeImageProbe()
        probe.suspended = false
        let loader = MarkdownEditorImageLoader(load: { url in
            if url.host() == "stalled.invalid" {
                try await Task.sleep(for: .seconds(600))
            }
            return try await probe.load(url)
        })
        let stalled = try (0 ..< 20).map { index in
            let url = try XCTUnwrap(URL(string: "https://stalled.invalid/\(index)"))
            return Task { try await loader.image(for: url) }
        }
        try await wait { loader.pendingLoadCount == 16 }
        var loaded = 0
        let url = try imageURL()
        let others = (0 ..< 3).map { index in
            Task {
                _ = try await loader.image(for: url.appendingPathComponent(String(index)))
                loaded += 1
            }
        }
        try await wait { loaded == 3 }
        stalled.forEach { $0.cancel() }
        others.forEach { $0.cancel() }
    }

    func testResponsesThatTrickleDataMakeRoomForOtherImages() async throws {
        let server = try await LoopbackImageServer()
        let session = LoopbackImageServer.session(like: MarkdownEditorImageLoader.session, shortening: \.timeoutIntervalForResource)
        let loader = MarkdownEditorImageLoader(fetch: { try await ImageHTTP.fetch($0, session: session) })
        let slow = try (0 ..< 4).map { index in
            let url = try server.url("slow\(index).png", takingMilliseconds: 8000)
            return Task { try await loader.image(for: url) }
        }
        try await wait { loader.pendingLoadCount == 0 }
        let start = ContinuousClock.now
        _ = try await loader.image(for: server.url("fast.png", takingMilliseconds: 0))
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(6), "The slow responses time out before they end")
        for task in slow {
            guard case let .failure(error) = await task.result else {
                XCTFail("The timeout applies to the whole request, not to each part of the response")
                continue
            }
            XCTAssertEqual((error as? URLError)?.code, .timedOut)
        }
    }

    func testImagesUseADedicatedBoundedSession() {
        let session = MarkdownEditorImageLoader.session
        XCTAssertFalse(session === URLSession.shared)
        XCTAssertEqual(session.configuration.timeoutIntervalForRequest, 15)
        XCTAssertEqual(session.configuration.timeoutIntervalForResource, 22)
        XCTAssertGreaterThanOrEqual(
            session.configuration.httpMaximumConnectionsPerHost, 12, "Every running download has a connection"
        )
        XCTAssertEqual(session.configuration.urlCache?.memoryCapacity, 20 * 1024 * 1024)
        XCTAssertEqual(session.configuration.urlCache?.diskCapacity, 200 * 1024 * 1024)
        XCTAssertFalse(session.configuration.urlCache === URLCache.shared)
    }

    func testIdleCacheReleasesExpiredImagesWithoutAnotherRequest() async throws {
        let clock = NativeImageExpirationClock()
        let sleeper = NativeImageExpirationSleeper()
        let loader = MarkdownEditorImageLoader(now: { clock.now }, sleepUntil: sleeper.sleep, load: { _ in
            .init(image: nativeImage(), cost: 1024, expiration: clock.now.addingTimeInterval(10))
        })
        var image: MarkdownEditorPlatformImage? = try await loader.image(for: imageURL())
        let backing = NativeImageWeakReference(image)
        image = nil
        try await wait { sleeper.isSleeping }
        XCTAssertNotNil(backing.value)
        clock.now.addTimeInterval(10)
        sleeper.wake()
        try await wait { backing.value == nil }
    }

    func testLaterAdmissionExtendsIdleCleanupAndPreservesFreshBacking() async throws {
        let clock = NativeImageExpirationClock()
        let sleeper = NativeImageExpirationSleeper()
        var loads = 0
        let loader = MarkdownEditorImageLoader(now: { clock.now }, sleepUntil: sleeper.sleep, load: { _ in
            loads += 1
            return .init(image: nativeImage(), cost: 1024, expiration: clock.now.addingTimeInterval(10))
        })
        let firstURL = try imageURL()
        let secondURL = firstURL.appendingPathComponent("second")
        var first: MarkdownEditorPlatformImage? = try await loader.image(for: firstURL)
        let firstBacking = NativeImageWeakReference(first)
        first = nil
        try await wait { sleeper.isSleeping }
        clock.now.addTimeInterval(5)
        var second: MarkdownEditorPlatformImage? = try await loader.image(for: secondURL)
        let secondBacking = NativeImageWeakReference(second)
        second = nil
        XCTAssertEqual(sleeper.deadlines.count, 1, "Later admissions should not create additional sleepers")
        clock.now.addTimeInterval(5)
        sleeper.wake()
        try await wait { sleeper.isSleeping && sleeper.deadlines.count == 2 }
        XCTAssertEqual(sleeper.deadlines.last, clock.now.addingTimeInterval(5))
        XCTAssertNotNil(firstBacking.value, "Idle cleanup waits until all entries have expired")
        var reused: MarkdownEditorPlatformImage? = try await loader.image(for: secondURL)
        XCTAssertTrue(reused === secondBacking.value)
        reused = nil
        XCTAssertEqual(loads, 2)
        clock.now.addTimeInterval(5)
        sleeper.wake()
        try await wait { firstBacking.value == nil && secondBacking.value == nil }
    }

    func testIdleExpirationTaskDoesNotRetainLoader() async throws {
        var loader: MarkdownEditorImageLoader? = MarkdownEditorImageLoader(load: { _ in
            .init(image: nativeImage(), cost: 1024, expiration: Date().addingTimeInterval(60))
        })
        let weakLoader = NativeImageWeakReference(loader)
        var image: MarkdownEditorPlatformImage? = try await loader?.image(for: imageURL())
        let backing = NativeImageWeakReference(image)
        image = nil
        loader = nil
        try await wait { weakLoader.value == nil && backing.value == nil }
    }

    func testDecodedImagesKeepNativeSizeAtBoundedResolution() throws {
        let samples: [(name: String, data: Data)] = try [
            ("PNG at 144 DPI", encodedImage(.png, width: 300, height: 200, properties: [
                kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 144
            ])),
            ("rotated JPEG", encodedImage(.jpeg, width: 300, height: 200, properties: [kCGImagePropertyOrientation: 6])),
            ("rotated JPEG at mixed DPI", encodedImage(.jpeg, width: 300, height: 200, properties: [
                kCGImagePropertyOrientation: 8, kCGImagePropertyDPIWidth: 144, kCGImagePropertyDPIHeight: 72
            ])),
            ("large PNG", encodedImage(.png, width: 2000, height: 1000)),
            ("GIF", encodedImage(.gif, width: 300, height: 200, frames: 3))
        ]
        for sample in samples {
            let native = try XCTUnwrap(nativeImage(sample.data), sample.name)
            let decoded = try MarkdownEditorImageLoader.decode(sample.data, maximumPixelSize: 100).image
            if sample.name == "rotated JPEG at mixed DPI" {
                // Neither native decoder keeps this image's proportions: UIImage(data:) ignores DPI, and
                // NSImage(data:) measures 200×300 rotated pixels as 100×300 points. DPI describes the
                // stored 300×200 axes, so the image is 150×200 points before its 90° rotation.
                #if os(macOS)
                    XCTAssertEqual(decoded.size.width, 200, accuracy: 1, sample.name)
                    XCTAssertEqual(decoded.size.height, 150, accuracy: 1, sample.name)
                #else
                    XCTAssertEqual(max(decoded.size.width, decoded.size.height), 300, accuracy: 1, sample.name)
                #endif
            } else {
                XCTAssertEqual(decoded.size.width, native.size.width, accuracy: 1, sample.name)
                XCTAssertEqual(decoded.size.height, native.size.height, accuracy: 1, sample.name)
            }
            #if os(macOS)
                if sample.name == "GIF" {
                    // AppKit keeps native decoding so image views still animate every frame.
                    let representation = try XCTUnwrap(decoded.representations.first as? NSBitmapImageRep)
                    XCTAssertEqual(representation.value(forProperty: .frameCount) as? Int, 3)
                    continue
                }
                let bitmap = try XCTUnwrap(decoded.cgImage(forProposedRect: nil, context: nil, hints: nil), sample.name)
            #else
                let bitmap = try XCTUnwrap(decoded.cgImage, sample.name)
                XCTAssertEqual(decoded.imageOrientation, .up, sample.name)
            #endif
            XCTAssertEqual(max(bitmap.width, bitmap.height), 100, sample.name)
            #if os(macOS)
                if sample.name == "rotated JPEG at mixed DPI" {
                    // AppKit draws the bitmap into the point size above, so its own proportions don't
                    // matter. ImageIO used to resample it to 4:3; macOS 27.3 keeps the 2:3 pixels.
                    let proportions = CGFloat(bitmap.width) / CGFloat(bitmap.height)
                    XCTAssertTrue(abs(proportions - 4 / 3) < 0.02 || abs(proportions - 2 / 3) < 0.02, "\(proportions)")
                    continue
                }
            #endif
            XCTAssertEqual(
                bitmap.width > bitmap.height, decoded.size.width > decoded.size.height,
                "Rotation is applied to the pixels: \(sample.name)"
            )
            XCTAssertEqual(
                CGFloat(bitmap.width) / CGFloat(bitmap.height), decoded.size.width / decoded.size.height, accuracy: 0.02,
                "The point size keeps the pixels' proportions: \(sample.name)"
            )
        }
        let small = try encodedImage(.png, width: 30, height: 20)
        let unscaled = try MarkdownEditorImageLoader.decode(small, maximumPixelSize: 100).image
        XCTAssertEqual(unscaled.size, CGSize(width: 30, height: 20), "Small images are never upscaled")
        XCTAssertThrowsError(try MarkdownEditorImageLoader.decode(Data("not an image".utf8), maximumPixelSize: 100))
    }

    func testCacheCostCountsTheRetainedBitmap() throws {
        let animated = try encodedImage(.gif, width: 300, height: 200, frames: 100)
        let photo = try encodedImage(.jpeg, width: 2000, height: 1000)
        let (gif, gifCost) = try MarkdownEditorImageLoader.decode(animated, maximumPixelSize: 100)
        #if os(macOS)
            // Animated images stay natively decoded: the encoded data plus the frame being drawn.
            XCTAssertNotNil(gif.representations.first as? NSBitmapImageRep)
            XCTAssertEqual(gifCost, animated.count + 300 * 200 * 4)
        #else
            // UIKit keeps only the first frame, so the other 99 frames cost nothing.
            let gifBitmap = try XCTUnwrap(gif.cgImage)
            XCTAssertEqual(gifCost, gifBitmap.bytesPerRow * gifBitmap.height)
        #endif
        let (image, cost) = try MarkdownEditorImageLoader.decode(photo, maximumPixelSize: 100)
        #if os(macOS)
            let bitmap = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        #else
            let bitmap = try XCTUnwrap(image.cgImage)
        #endif
        XCTAssertEqual(cost, bitmap.bytesPerRow * bitmap.height)
        XCTAssertLessThan(cost, 2000 * 1000, "The full-size image is never retained")
    }

    func testRejectsOversizedResponsesAndPixelDimensions() async throws {
        let declared = AsyncStream<UInt8> { $0.finish() }
        do {
            _ = try await ImageHTTP.body(of: declared, expectedContentLength: 11, limit: 10)
            XCTFail("A declared length over the limit must be rejected")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .dataLengthExceedsMaximum)
        }
        let streamed = AsyncStream<UInt8> { continuation in
            for byte in 0 ..< 11 {
                continuation.yield(UInt8(byte))
            }
            continuation.finish()
        }
        do {
            _ = try await ImageHTTP.body(of: streamed, expectedContentLength: -1, limit: 10)
            XCTFail("A body over the limit must be rejected without a declared length")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .dataLengthExceedsMaximum)
        }
        let exact = AsyncStream<UInt8> { continuation in
            continuation.yield(1)
            continuation.yield(2)
            continuation.finish()
        }
        let data = try await ImageHTTP.body(of: exact, expectedContentLength: 2, limit: 2)
        XCTAssertEqual(data, Data([1, 2]))

        let image = try encodedImage(.png, width: 20, height: 10)
        XCTAssertNoThrow(try MarkdownEditorImageLoader.decode(image, maximumPixelSize: 100, maximumPixelCount: 200))
        XCTAssertThrowsError(try MarkdownEditorImageLoader.decode(image, maximumPixelSize: 100, maximumPixelCount: 199)) { error in
            XCTAssertEqual((error as? URLError)?.code, .cannotDecodeContentData)
        }

        let url = try XCTUnwrap(URL(string: "https://\(ImageStatusURLProtocol.host)/too-large"))
        do {
            _ = try await ImageStatusURLProtocol.provider().image(for: url)
            XCTFail("A response declaring more than the byte limit must not load")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .dataLengthExceedsMaximum)
        }
    }

    func testEveryPageOfAFileCountsAgainstThePixelLimit() throws {
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.tiff.identifier as CFString, 2, nil))
        for side in [10, 100] {
            CGImageDestinationAddImage(destination, try grayImage(side: side), nil)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        XCTAssertThrowsError(try MarkdownEditorImageLoader.decode(data as Data, maximumPixelSize: 480, maximumPixelCount: 9999)) { error in
            XCTAssertEqual((error as? URLError)?.code, .cannotDecodeContentData)
        }
        // Only the first page is kept, as a bitmap.
        let (image, cost) = try MarkdownEditorImageLoader.decode(data as Data, maximumPixelSize: 480, maximumPixelCount: 10000)
        XCTAssertEqual(image.size, CGSize(width: 10, height: 10))
        XCTAssertLessThan(cost, 100 * 100)
        #if os(macOS)
            XCTAssertEqual(image.representations.count, 1)
        #endif
    }

    func testFilesWithTooManyFramesFail() throws {
        let frame: [UInt8] = [0x21, 0xF9, 4, 4, 10, 0, 0, 0, 0x2C, 0, 0, 0, 0, 1, 0, 1, 0, 0, 2, 2, 0x44, 1, 0]
        func gif(frameCount: Int) -> Data {
            Data(Array("GIF89a".utf8) + [1, 0, 1, 0, 0x80, 0, 0, 0, 0, 0, 255, 255, 255])
                + Data(repeatElement(frame, count: frameCount).joined()) + Data([0x3B])
        }
        XCTAssertNoThrow(try MarkdownEditorImageLoader.decode(gif(frameCount: 100), maximumPixelSize: 480))
        let tooMany = gif(frameCount: MarkdownEditorImageLoader.maximumFrameCount + 1)
        XCTAssertThrowsError(try MarkdownEditorImageLoader.decode(tooMany, maximumPixelSize: 480)) { error in
            XCTAssertEqual((error as? URLError)?.code, .cannotDecodeContentData)
        }
    }

    #if os(macOS)
        func testOnlyAnimationsThatNeedLittleMemoryPlay() throws {
            func frameCount(_ data: Data) throws -> Int {
                let image = try MarkdownEditorImageLoader.decode(data, maximumPixelSize: 480).image
                let bitmap = image.representations.first as? NSBitmapImageRep
                return bitmap?.value(forProperty: .frameCount) as? Int ?? 1
            }
            XCTAssertEqual(try frameCount(encodedImage(.gif, width: 300, height: 200, frames: 3)), 3)
            XCTAssertEqual(try frameCount(encodedImage(.png, width: 300, height: 200, frames: 3)), 3)
            // 4 megapixels are 2048 × 2048 pixels.
            XCTAssertEqual(try frameCount(encodedImage(.gif, width: 2048, height: 2048, frames: 2)), 2)
            XCTAssertEqual(try frameCount(encodedImage(.gif, width: 2048, height: 2049, frames: 2)), 1)
            // AppKit keeps every frame of a PNG, so many small ones need as much memory as a large image.
            XCTAssertEqual(try frameCount(encodedImage(.png, width: 1024, height: 1024, frames: 32)), 32)
            XCTAssertEqual(try frameCount(encodedImage(.png, width: 1024, height: 1024, frames: 33)), 1)
        }
    #endif

    func testHEICPicturesThatAreLargerThanTheFileClaimsFail() throws {
        // The header of an image that claims 512 × 512 pixels, but has 16384 × 8192.
        let file = try XCTUnwrap(Data(base64Encoded: """
        AAAAGGZ0eXBoZWljAAAAAG1pZjFoZWljAAABO21ldGEAAAAAAAAAIWhkbHIAAAAAAAAAAHBpY3QAAAAAAAAAAAAAAAAAAAAADnBpdG0AAAAAAAEAAAAeaWxvYwAA
        AABEAAABAAEAAAABAAABWwAAAAgAAAAjaWluZgAAAAAAAQAAABVpbmZlAgAAAAABAABodmMxAAAAAL9pcHJwAAAAoWlwY28AAAB1aHZjQwEECAAAAJ+oAAAAANLw
        APz9+PgAAA8DoAABABdAAQwB//8ECAAAAwCfqAAAAwAA0roCQKEAAQAqQgEBBAgAAAMAn6gAAAMAANKgACAAgAIAFlukpMLwFoCAAAADAIAAAAyEogABAAZEAcBx
        gxIAAAAUaXNwZQAAAAAAAAIAAAACAAAAABBwaXhpAAAAAAMICAgAAAAWaXBtYQAAAAAAAAABAAEDgQIDAAAAEG1kYXQAAAAEKAGtwA==
        """, options: .ignoreUnknownCharacters))
        XCTAssertThrowsError(try MarkdownEditorImageLoader.decode(file, maximumPixelSize: 100)) { error in
            XCTAssertEqual((error as? URLError)?.code, .cannotDecodeContentData)
        }
    }

    func testVectorImagesAreShownOnlyByCustomProviders() async throws {
        let svg = Data("<svg xmlns='http://www.w3.org/2000/svg' width='90' height='20'><rect width='90' height='20'/></svg>".utf8)
        for (name, data) in [("image.svg", svg), ("image.pdf", try pdf())] {
            let url = try XCTUnwrap(URL(string: "https://example.invalid/\(name)"))
            let builtIn = MarkdownURLSessionImageProvider(loader: MarkdownEditorImageLoader(fetch: { _ in
                (data, URLResponse(url: url, mimeType: nil, expectedContentLength: data.count, textEncodingName: nil))
            }))
            do {
                _ = try await builtIn.image(for: url)
                XCTFail("\(name) isn't a bitmap")
            } catch {
                XCTAssertEqual(error as? MarkdownEditorImageProviderError, .invalidImageData, name)
            }
            let custom = DrawingProvider()
            let image = MarkdownImageViewLoader(provider: custom, url: url)
            var shown: MarkdownEditorPlatformImage?
            image.start(for: self) { shown = $0 }
            try await wait { shown != nil }
            XCTAssertTrue(shown === custom.image, name)
        }
    }

    private func pdf() throws -> Data {
        let data = NSMutableData()
        var page = CGRect(x: 0, y: 0, width: 20, height: 20)
        let context = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &page, nil))
        context.beginPDFPage(nil)
        context.fill(CGRect(x: 0, y: 0, width: 10, height: 20))
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    private func grayImage(side: Int) throws -> CGImage {
        try XCTUnwrap(CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
        )?.makeImage())
    }

    func testDecodeResolutionCoversTheAttachmentViewAtDisplayScale() {
        let longestSide = max(MarkdownImageAttachment.imageViewSize.width, MarkdownImageAttachment.imageViewSize.height)
        let pixelSize = MarkdownEditorImageLoader.maximumPixelSize()
        XCTAssertGreaterThanOrEqual(CGFloat(pixelSize), longestSide)
        XCTAssertLessThanOrEqual(CGFloat(pixelSize), longestSide * 3)
    }

    #if os(macOS)
        func testNativeViewDetachCancelsAndReattachRestarts() async throws {
            let provider = SuspendedNativeProvider()
            let attachment = MarkdownImageAttachment(metadata: .init(source: "https://example.com/image.png", altText: "image"), imageProvider: provider)
            let storage = NSTextContentStorage()
            let viewProvider = try XCTUnwrap(attachment.viewProvider(for: nil, location: storage.documentRange.location, textContainer: nil))
            let imageView = try XCTUnwrap(viewProvider.view)
            let window = TestWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.borderless], backing: .buffered, defer: false)
            let container = NSView(frame: window.frame)
            window.contentView = container
            defer { window.contentView = nil }
            container.addSubview(imageView)
            try await wait { provider.started == 1 }
            imageView.removeFromSuperview()
            try await wait { provider.cancellations == 1 }
            container.addSubview(imageView)
            try await wait { provider.started == 2 }
            imageView.removeFromSuperview()
            try await wait { provider.cancellations == 2 }
        }
    #endif

    private func imageURL() throws -> URL {
        try XCTUnwrap(URL(string: "https://example.com/image.png"))
    }

    private func wait(_ condition: () -> Bool) async throws {
        for _ in 0 ..< 200 {
            if condition() {
                return
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out waiting for image lifecycle")
    }
}

@MainActor private final class NativeImageProbe {
    var started = 0
    var startedNames: [String] = []
    var cancellations = 0
    var suspended = true

    func load(_ url: URL) async throws -> MarkdownEditorImageLoader.Resource {
        started += 1
        startedNames.append(url.lastPathComponent)
        do {
            while suspended {
                try await Task.sleep(for: .milliseconds(5))
            }
            try Task.checkCancellation()
        } catch {
            cancellations += 1
            throw error
        }
        return .init(image: nativeImage(), cost: 1024, expiration: Date().addingTimeInterval(60))
    }
}

/// Supplies an image of its own for any URL.
@MainActor private final class DrawingProvider: MarkdownEditorImageProvider {
    let image = MarkdownEditorPlatformImage()

    func image(for url: URL) async throws -> MarkdownEditorPlatformImage {
        image
    }
}

@MainActor private final class SuspendedNativeProvider: MarkdownEditorImageProvider {
    var started = 0
    var cancellations = 0
    func image(for url: URL) async throws -> MarkdownEditorPlatformImage {
        started += 1
        do { try await Task.sleep(for: .seconds(30)) } catch { cancellations += 1; throw error }
        return nativeImage()
    }
}

@MainActor private final class UncooperativeNativeProvider: MarkdownEditorImageProvider {
    var continuation: CheckedContinuation<MarkdownEditorPlatformImage, Never>?
    func image(for url: URL) async throws -> MarkdownEditorPlatformImage {
        await withCheckedContinuation { continuation = $0 }
    }

    func finish() {
        continuation?.resume(returning: nativeImage()); continuation = nil
    }
}

@MainActor private func nativeImage() -> MarkdownEditorPlatformImage {
    #if os(macOS)
        NSImage(size: NSSize(width: 4, height: 4))
    #else
        UIImage()
    #endif
}

private func encodedImage(
    _ type: UTType, width: Int, height: Int, properties: [CFString: Any] = [:], frames: Int = 1
) throws -> Data {
    let data = NSMutableData()
    let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type.identifier as CFString, frames, nil))
    let context = try XCTUnwrap(CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
    let image = try XCTUnwrap(context.makeImage())
    for _ in 0 ..< frames {
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
    }
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    return data as Data
}

private func nativeImage(_ data: Data) -> MarkdownEditorPlatformImage? {
    #if os(macOS)
        NSImage(data: data)
    #else
        UIImage(data: data)
    #endif
}

private final class ImageStatusURLProtocol: URLProtocol, @unchecked Sendable {
    static let host = "markdown-editor-image-status.invalid"

    /// A provider whose loader fetches through a session served by this protocol.
    @MainActor static func provider() -> MarkdownURLSessionImageProvider {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ImageStatusURLProtocol.self]
        let session = URLSession(configuration: configuration)
        return MarkdownURLSessionImageProvider(loader: MarkdownEditorImageLoader(fetch: { request in
            try await ImageHTTP.fetch(request, session: session)
        }))
    }

    override static func canInit(with request: URLRequest) -> Bool {
        request.url?.host == host
    }

    override static func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url,
              let data = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jYioAAAAASUVORK5CYII=") else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let response: URLResponse = if url.lastPathComponent == "too-large",
                                       let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: [
                                           "Content-Length": String(ImageHTTP.maximumResponseByteCount + 1)
                                       ]) {
            http
        } else if let status = Int(url.lastPathComponent),
                  let http = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Cache-Control": "max-age=60"]) {
            http
        } else {
            URLResponse(url: url, mimeType: "image/png", expectedContentLength: data.count, textEncodingName: nil)
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// Serves a small PNG with configurable status and headers, recording each request.
@MainActor private final class ConditionalImageServer {
    var status = 200
    var headers: [String: String] = [:]
    private(set) var requests: [URLRequest] = []
    private let image: Data

    init() throws {
        image = try encodedImage(.png, width: 4, height: 4)
    }

    func respond(to request: URLRequest) throws -> (Data, URLResponse) {
        requests.append(request)
        let url = try XCTUnwrap(request.url)
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers))
        return (status == 200 ? image : Data(), response)
    }
}

@MainActor private final class NativeImageExpirationClock {
    var now = Date(timeIntervalSince1970: 1000)
}

@MainActor private final class NativeImageExpirationSleeper {
    private var continuation: CheckedContinuation<Void, any Error>?
    private(set) var deadlines: [Date] = []

    var isSleeping: Bool {
        continuation != nil
    }

    func sleep(until deadline: Date) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                deadlines.append(deadline)
                self.continuation = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.continuation?.resume(throwing: CancellationError())
                self?.continuation = nil
            }
        }
    }

    func wake() {
        let pending = continuation
        continuation = nil
        pending?.resume()
    }
}

private final class NativeImageWeakReference<Object: AnyObject> {
    weak var value: Object?

    init(_ value: Object?) {
        self.value = value
    }
}
