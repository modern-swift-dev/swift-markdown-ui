import Foundation
import ImageIO
@testable import MarkdownUI
import MarkdownUICore
import os
import XCTest

/// Makes the same random numbers every time.
private struct LinearGenerator: RandomNumberGenerator {
    private var state: UInt64 = 1

    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state
    }
}

final class ImageDecodingLimitTests: XCTestCase {
    func testImagesOverTheLimitDecodeAtAReducedSizeOrFail() throws {
        let plain = try encodedImage("public.png")
        let reduced = try InlineImageLoader.decode(plain, resolution: .original, maximumBitmapPixelCount: 3199)
        XCTAssertEqual(reduced.image.width, 40)
        XCTAssertEqual(reduced.image.height, 20)
        XCTAssertEqual(reduced.size, CGSize(width: 80, height: 40), "The layout size stays")

        // ImageIO can only decode these as a whole, whatever size is asked for.
        let interlaced = try encodedImage("public.png", properties: [
            kCGImagePropertyPNGDictionary: [kCGImagePropertyPNGInterlaceType: 1]
        ])
        let cases = try [
            ("Interlaced PNG", interlaced, 80 * 40),
            // Animations need a second bitmap.
            ("GIF", encodedImage("com.compuserve.gif"), 2 * 80 * 40),
            ("Animated PNG", encodedImage("public.png", frames: 2), 2 * 80 * 40)
        ]
        for (name, data, neededPixelCount) in cases {
            for resolution in [DefaultInlineImageProvider.Resolution.original, .downsampled(maximumPixelDimension: 10)] {
                XCTAssertThrowsError(
                    try InlineImageLoader.decode(data, resolution: resolution, maximumBitmapPixelCount: neededPixelCount - 1), name
                ) { error in
                    XCTAssertEqual((error as? URLError)?.code, .cannotDecodeContentData, name)
                }
            }
            let decoded = try InlineImageLoader.decode(data, resolution: .original, maximumBitmapPixelCount: neededPixelCount)
            XCTAssertEqual(decoded.image.width, 80, name)
        }
    }

    func testImagesWithMoreBitsPerPixelReachTheLimitEarlier() throws {
        let data = try encodedImage("public.png", bitsPerComponent: 16)
        XCTAssertEqual(try InlineImageLoader.decode(data, resolution: .original, maximumBitmapPixelCount: 6400).image.width, 80)
        XCTAssertEqual(try InlineImageLoader.decode(data, resolution: .original, maximumBitmapPixelCount: 3200).image.width, 40)
    }

    func testGrayscaleImagesAndSmallPalettesReachTheLimitLater() throws {
        for (name, data) in [
            ("1-bit grayscale", png(depth: 1, colorType: 0)),
            ("8-bit grayscale", png(depth: 8, colorType: 0)),
            ("1-bit palette", png(depth: 1, colorType: 3)),
            ("4-bit palette", png(depth: 4, colorType: 3))
        ] {
            // ImageIO keeps one byte per pixel, a quarter of the usual size.
            let decoded = try InlineImageLoader.decode(data, resolution: .original, maximumBitmapPixelCount: 800)
            XCTAssertEqual(decoded.image.width, 80, name)
            XCTAssertEqual(decoded.image.bitsPerPixel, 8, name)
        }
        for (name, data) in [
            // ImageIO expands these to 4 bytes per pixel and can't reduce them while it reads the file.
            ("8-bit palette", png(depth: 8, colorType: 3)),
            ("Translucent palette", png(depth: 4, colorType: 3, isTranslucent: true)),
            ("Interlaced palette", png(depth: 4, colorType: 3, isInterlaced: true))
        ] {
            XCTAssertThrowsError(try InlineImageLoader.decode(data, resolution: .original, maximumBitmapPixelCount: 3199), name)
        }
    }

    func testLargeImagesWithFewColorsDecodeInLittleMemory() throws {
        for (name, data) in [
            ("Grayscale", png(width: 8000, height: 6000, depth: 1, colorType: 0)),
            ("Palette", png(width: 8000, height: 6000, depth: 4, colorType: 3))
        ] {
            for resolution in [DefaultInlineImageProvider.Resolution.original, .downsampled(maximumPixelDimension: 2048)] {
                let (decoded, memory) = try peakMemory { try InlineImageLoader.decode(data, resolution: resolution) }
                XCTAssertEqual(decoded.size, CGSize(width: 8000, height: 6000), name)
                XCTAssertLessThan(memory, 128 * 1024 * 1024, name)
            }
        }
    }

    func testImagesThatCannotBeReducedFurtherDecodeAtTheLargestPossibleSize() throws {
        // A JPEG 2000 image of 320 × 160 pixels that has only one smaller size inside.
        let data = try resource("TwoResolutionLevels.jp2")
        let decoded = try InlineImageLoader.decode(data, resolution: .downsampled(maximumPixelDimension: 20), maximumBitmapPixelCount: 12800)
        XCTAssertEqual(decoded.image.width, 20)
        XCTAssertEqual(decoded.image.height, 10)
        XCTAssertEqual(decoded.size, CGSize(width: 320, height: 160))
    }

    func testLargeImageInTilesDecodesInLittleMemory() throws {
        // An AVIF image of 6144 × 6144 pixels in 36 tiles, built like a phone's HEIC photos.
        let data = try resource("Tiles.avif")
        let (decoded, memory) = try peakMemory {
            try InlineImageLoader.decode(data, resolution: .downsampled(maximumPixelDimension: 2048))
        }
        XCTAssertEqual(decoded.image.width, 2048)
        XCTAssertEqual(decoded.size, CGSize(width: 6144, height: 6144))
        XCTAssertLessThan(memory, 80 * 1024 * 1024, "A bitmap of half the size needs about 100 MB")
    }

    func testHEICPicturesThatAreLargerThanTheFileClaimsFail() throws {
        // 16 tiles of 512 × 512 pixels.
        let tiles = try resource("Tiles.heic")
        XCTAssertEqual(try InlineImageLoader.decode(tiles, resolution: .original).image.width, 2048)
        // The same, but the tiles have 8192 × 4096 pixels.
        let mismatched = try resource("MismatchedTiles.heic")
        let cases = try [
            ("Larger tiles", mismatched),
            // The decoder finds the size although it is listed as something else.
            ("Larger tiles, mislabeled", replacing(
                [0xA1, 0, 1, 0, 0x2B], with: [0x80, 0, 1, 0, 0x2B], in: replacing([0xA0, 0, 1, 0, 0x17], with: [0xA1, 0, 1, 0, 0x17], in: mismatched)
            )),
            ("Claimed tiles larger than the image", replacing(
                sizeBox(width: 512, height: 512), with: sizeBox(width: 33280, height: 512), in: tiles
            )),
            ("Claimed tiles longer than the image", replacing(
                sizeBox(width: 512, height: 512), with: sizeBox(width: 32768, height: 128), in: tiles
            )),
            ("Larger picture in a long image", replacing(
                sizeBox(width: 4096, height: 4096), with: sizeBox(width: 32768, height: 512), in: resource("LargePicture.heic")
            )),
            // The system reports 2048 × 2048 pixels for this tile.
            ("Claimed tile that covers the image", replacing(
                sizeBox(width: 2048, height: 2048), with: sizeBox(width: 16384, height: 16384), in: resource("SingleTile.heic")
            ))
        ]
        for (name, data) in cases {
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            XCTAssertEqual(CGImageSourceGetCount(source), 1, "\(name): ImageIO reads the file")
            XCTAssertThrowsError(try EncodedImage.source(of: data), name)
            XCTAssertThrowsError(try InlineImageLoader.decode(data, resolution: .downsampled(maximumPixelDimension: 100)), name) { error in
                XCTAssertEqual((error as? URLError)?.code, .cannotDecodeContentData, name)
            }
        }
        // One picture of 4096 × 4096 pixels, as the file says.
        let large = try InlineImageLoader.decode(resource("LargePicture.heic"), resolution: .downsampled(maximumPixelDimension: 100))
        XCTAssertEqual(large.size, CGSize(width: 4096, height: 4096))
    }

    func testHEICImagesFromTheSystemEncoderLoad() throws {
        let types = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        try XCTSkipUnless(types.contains("public.heic"), "This system can't write HEIC images")
        let cases = try [
            ("Tiles", encodedImage("public.heic", width: 2600, height: 1900)),
            ("Small", encodedImage("public.heic", width: 17, height: 33)),
            ("10 bits", encodedImage("public.heic", width: 2600, height: 1900, bitsPerComponent: 16)),
            ("Thumbnail", encodedImage("public.heic", width: 2600, height: 1900, properties: [kCGImageDestinationEmbedThumbnail: true])),
            ("Two images", encodedImage("public.heic", width: 2600, height: 1900, frames: 2)),
            ("Sequence", encodedImage("public.heics", width: 2600, height: 1900, frames: 2))
        ]
        for (name, data) in cases {
            let decoded = try InlineImageLoader.decode(data, resolution: .downsampled(maximumPixelDimension: 100))
            XCTAssertEqual(decoded.size.width, name == "Small" ? 17 : 2600, name)
        }
    }

    func testHEICPhotosWithADepthMapOrAVideoLoad() throws {
        let types = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        try XCTSkipUnless(types.contains("public.heic"), "This system can't write HEIC images")
        let photo = try encodedImage("public.heic", width: 2600, height: 1900)
        let cases = try [
            // The system writes these in one piece, however small the tiles of the photo are.
            ("Matte of a 24 MP photo", encodedImage("public.heic", width: 2600, height: 1900, matteSize: (2856, 2142))),
            ("Matte of a 48 MP photo", encodedImage("public.heic", width: 2600, height: 1900, matteSize: (4032, 3024))),
            ("Matte with 10 bits", photo + pictureConfiguration(width: 4096, height: 3072, extraBits: 2)),
            ("Video", photo + pictureConfiguration(width: 3840, height: 2160)),
            ("Video with 10 bits", photo + pictureConfiguration(width: 3840, height: 2160, extraBits: 2))
        ]
        for (name, data) in cases {
            let decoded = try InlineImageLoader.decode(data, resolution: .downsampled(maximumPixelDimension: 100))
            XCTAssertEqual(decoded.size, CGSize(width: 2600, height: 1900), name)
        }
    }

    func testHEICPicturesWithMoreColorsReachTheLimitEarlier() throws {
        // The file claims 4096 × 4096 pixels. Chroma formats 1, 2 and 3 are 4:2:0, 4:2:2 and 4:4:4.
        let file = try resource("LargePicture.heic")
        for (side, chromaFormat, extraBits, isAccepted) in [
            (5792, 0, 0, true), (5792, 1, 0, true), (5792, 2, 0, false), (5792, 3, 0, false), (5792, 1, 2, false),
            (5000, 2, 0, true), (4096, 3, 0, true), (4096, 1, 2, true), (4096, 3, 2, false), (3500, 2, 2, true)
        ] {
            let data = file + pictureConfiguration(width: side, height: side, chromaFormat: chromaFormat, extraBits: extraBits)
            let source = try? EncodedImage.source(of: data)
            XCTAssertEqual(source != nil, isAccepted, "\(side) pixels, format \(chromaFormat), \(8 + extraBits) bits")
        }
    }

    func testHEICFilesWithLongTilesOnlyHavePicturesOfTheirSize() throws {
        let file = try replacing(sizeBox(width: 512, height: 512), with: sizeBox(width: 2048, height: 512), in: resource("Tiles.heic"))
        XCTAssertNoThrow(try EncodedImage.source(of: file))
        XCTAssertThrowsError(try EncodedImage.source(of: file + pictureConfiguration(width: 2048, height: 1024)))
    }

    func testDamagedHEICFilesAreReadSafely() throws {
        var generator = LinearGenerator()
        for name in ["Tiles.heic", "MismatchedTiles.heic"] {
            let file = try resource(name)
            let start = try XCTUnwrap(file.range(of: Data("hvcC".utf8))).lowerBound
            for length in 0 ..< min(1200, file.count) {
                _ = try? EncodedImage.source(of: file.prefix(length))
            }
            for _ in 0 ..< 3000 {
                var damaged = file
                for _ in 0 ..< Int.random(in: 1 ... 6, using: &generator) {
                    damaged[start + Int.random(in: 0 ..< 130, using: &generator)] = .random(in: 0 ... 255, using: &generator)
                }
                _ = try? EncodedImage.source(of: damaged)
            }
        }
    }

    func testImagesFarOverTheLimitFail() throws {
        let data = try encodedImage("public.png")
        XCTAssertEqual(try InlineImageLoader.decode(data, resolution: .original, maximumBitmapPixelCount: 200).image.width, 20)
        XCTAssertThrowsError(try InlineImageLoader.decode(data, resolution: .original, maximumBitmapPixelCount: 199))
    }

    func testLargeInterlacedImageFailsBeforeItIsDecoded() throws {
        // The header alone decides, so the file has no valid pixels. ImageIO ignores files that are much too short.
        var file = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        file.append(pngChunk("IHDR", bigEndian(12000) + bigEndian(12000) + [8, 6, 0, 0, 1]))
        file.append(pngChunk("IDAT", Array(repeating: 0, count: 600_000)))
        file.append(pngChunk("IEND", []))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(file as CFData, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 12000, "ImageIO reads the header")
        XCTAssertThrowsError(try InlineImageLoader.decode(file, resolution: .downsampled(maximumPixelDimension: 2048))) { error in
            XCTAssertEqual(
                (error as? URLError)?.localizedDescription, "Decoding the image's 12000×12000 pixels needs too much memory."
            )
        }
    }

    func testLargeImageDecodesInLittleMemory() throws {
        let data = largeTIFF(side: 12000)
        XCTAssertLessThan(data.count, 200_000)
        for resolution in [DefaultInlineImageProvider.Resolution.original, .downsampled(maximumPixelDimension: 2048)] {
            let (decoded, memory) = try peakMemory { try InlineImageLoader.decode(data, resolution: resolution) }
            XCTAssertEqual(decoded.size, CGSize(width: 12000, height: 12000))
            XCTAssertLessThan(memory, 160 * 1024 * 1024, "The whole image needs 576 MB")
            // Drawing one pixel shows that the content survives.
            var pixel: [UInt8] = [0, 0, 0, 0]
            let context = try XCTUnwrap(CGContext(
                data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(decoded.image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            XCTAssertEqual(pixel, [0x40, 0x40, 0x40, 0xFF])
        }
    }

    /// Runs `work` and returns the highest growth of the process's memory footprint meanwhile.
    private func peakMemory<Result>(during work: () throws -> Result) rethrows -> (Result, Int) {
        let start = Self.memoryFootprint()
        let state = OSAllocatedUnfairLock(initialState: (peak: start, isRunning: true))
        let finished = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            while state.withLock({ $0.isRunning }) {
                let footprint = Self.memoryFootprint()
                state.withLock { $0.peak = max($0.peak, footprint) }
                usleep(500)
            }
            finished.signal()
        }
        defer {
            state.withLock { $0.isRunning = false }
            finished.wait()
        }
        let result = try work()
        return (result, state.withLock { $0.peak } - start)
    }

    private static func memoryFootprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }

    private func encodedImage(
        _ type: String, width: Int = 80, height: Int = 40, properties: [CFString: Any] = [:], frames: Int = 1, bitsPerComponent: Int = 8,
        matteSize: (width: Int, height: Int)? = nil
    ) throws -> Data {
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type as CFString, frames, nil))
        for frame in 0 ..< frames {
            let context = try XCTUnwrap(CGContext(
                data: nil, width: width, height: height, bitsPerComponent: bitsPerComponent, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.setFillColor(red: frame == 0 ? 1 : 0, green: 0, blue: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), properties as CFDictionary)
        }
        if let matteSize {
            CGImageDestinationAddAuxiliaryDataInfo(destination, kCGImageAuxiliaryDataTypePortraitEffectsMatte, [
                kCGImageAuxiliaryDataInfoData: Data(count: matteSize.width * matteSize.height),
                kCGImageAuxiliaryDataInfoDataDescription: [
                    kCGImagePropertyWidth: matteSize.width, kCGImagePropertyHeight: matteSize.height,
                    kCGImagePropertyBytesPerRow: matteSize.width, kCGImagePropertyPixelFormat: kCVPixelFormatType_OneComponent8
                ]
            ] as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// The box with the size that a HEIC file claims.
    private func sizeBox(width: UInt32, height: UInt32) -> [UInt8] {
        Array("ispe".utf8) + [0, 0, 0, 0] + bigEndian(width) + bigEndian(height)
    }

    /// An `hvcC` box that describes an HEVC picture, up to the number of bits.
    private func pictureConfiguration(width: Int, height: Int, chromaFormat: Int = 1, extraBits: Int = 0) -> Data {
        func exponential(_ value: Int) -> String {
            let digits = String(value + 1, radix: 2)
            return String(repeating: "0", count: digits.count - 1) + digits
        }
        var bits = exponential(0) + exponential(chromaFormat) + (chromaFormat == 3 ? "0" : "")
        bits += exponential(width) + exponential(height) + "0" + exponential(extraBits) + exponential(extraBits) + "1111111"
        let size = stride(from: 0, to: bits.count - 7, by: 8).compactMap { UInt8(bits.dropFirst($0).prefix(8), radix: 2) }
        let unit = [0x42, 1, 1] + [UInt8](repeating: 0x11, count: 12) + size
        let content = Array("hvcC".utf8) + [1] + [UInt8](repeating: 0x11, count: 21) + [1, 0xA1, 0, 1, 0, UInt8(unit.count)] + unit
        return Data(bigEndian(UInt32(content.count + 4)) + content)
    }

    /// A gray image that stays small because all of its rows share the same data.
    private func largeTIFF(side: Int) -> Data {
        func little(_ values: [Int], bytes: Int) -> [UInt8] {
            values.flatMap { value in (0 ..< bytes).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
        }
        // PackBits: each pair repeats a byte up to 128 times.
        let row = stride(from: side * 3, to: 0, by: -128).flatMap { left -> [UInt8] in
            [UInt8(257 - max(2, min(left, 128))), 0x40]
        }
        let rowOffset = 8
        let bitsOffset = rowOffset + row.count
        let offsetsOffset = bitsOffset + 6
        let countsOffset = offsetsOffset + 4 * side
        let directoryOffset = countsOffset + 4 * side
        let short = 3, long = 4
        let entries = [
            (256, long, 1, side), (257, long, 1, side), (258, short, 3, bitsOffset), (259, short, 1, 32773), (262, short, 1, 2),
            (273, long, side, offsetsOffset), (277, short, 1, 3), (278, long, 1, 1), (279, long, side, countsOffset)
        ]
        var file = Data([0x49, 0x49, 42, 0] + little([directoryOffset], bytes: 4) + row + little([8, 8, 8], bytes: 2))
        file.append(contentsOf: little(Array(repeating: rowOffset, count: side), bytes: 4))
        file.append(contentsOf: little(Array(repeating: row.count, count: side), bytes: 4))
        file.append(contentsOf: little([entries.count], bytes: 2))
        for (tag, type, count, value) in entries {
            file.append(contentsOf: little([tag, type], bytes: 2) + little([count, value], bytes: 4))
        }
        file.append(contentsOf: [0, 0, 0, 0])
        return file
    }

    /// Replaces the first occurrence of some bytes.
    private func replacing(_ bytes: [UInt8], with replacement: [UInt8], in data: Data) throws -> Data {
        var data = data
        try data.replaceSubrange(XCTUnwrap(data.range(of: Data(bytes))), with: replacement)
        return data
    }

    private func resource(_ name: String) throws -> Data {
        try Data(contentsOf: XCTUnwrap(Bundle.module.url(forResource: name, withExtension: nil)))
    }

    /// An image whose pixels are all zero.
    private func png(
        width: Int = 80, height: Int = 40, depth: Int, colorType: UInt8, isTranslucent: Bool = false, isInterlaced: Bool = false
    ) -> Data {
        let pixels = Data(count: height * (1 + (width * depth + 7) / 8))
        // The zlib format: a header, the compressed data, and a checksum that is simple for zeros.
        var content: [UInt8] = [0x78, 0x01]
        content += (try? (pixels as NSData).compressed(using: .zlib) as Data) ?? Data()
        content += bigEndian(UInt32(pixels.count % 65521) << 16 | 1)
        var file = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        file.append(pngChunk(
            "IHDR", bigEndian(UInt32(width)) + bigEndian(UInt32(height)) + [UInt8(depth), colorType, 0, 0, isInterlaced ? 1 : 0]
        ))
        if colorType == 3 {
            file.append(pngChunk("PLTE", [0x40, 0x80, 0xC0, 0xFF, 0xFF, 0xFF]))
        }
        if isTranslucent {
            file.append(pngChunk("tRNS", [0x80]))
        }
        file.append(pngChunk("IDAT", content))
        file.append(pngChunk("IEND", []))
        return file
    }

    private func bigEndian(_ value: UInt32) -> [UInt8] {
        withUnsafeBytes(of: value.bigEndian) { Array($0) }
    }

    private func pngChunk(_ type: String, _ content: [UInt8]) -> Data {
        let body = Array(type.utf8) + content
        let checksum = body.reduce(UInt32.max) { checksum, byte in
            (0 ..< 8).reduce(checksum ^ UInt32(byte)) { value, _ in value & 1 == 1 ? value >> 1 ^ 0xEDB8_8320 : value >> 1 }
        }
        return Data(bigEndian(UInt32(content.count)) + body + bigEndian(~checksum))
    }
}
