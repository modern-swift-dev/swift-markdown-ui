import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The encoded pictures of a HEIC file: its tiles, or the whole image if it has none.
///
/// ImageIO decodes a picture at the size its HEVC data has, but reports the size that the file claims. The two can
/// differ, so this reads the real size from the decoder configurations (`hvcC` boxes, ISO/IEC 14496-15). ImageIO
/// ignores sizes anywhere else in the file.
enum HEICPictures {
    private struct Picture {
        let size: CGSize
        /// How much memory a pixel needs, compared with one of 8 bits per channel and few colors (4:2:0).
        let costPerPixel: Double
    }

    /// The side of a square that a picture may always fill, even if it isn't the one that is shown. Photos can come
    /// with depth maps or a video.
    private static let smallSide = 4096.0

    /// Whether every picture can be decoded within the memory limit, and none is much larger than the file claims.
    static func areAcceptable(in data: Data, source: CGImageSource) -> Bool {
        let types = [UTType.heic.identifier, UTType.heif.identifier, "public.heics"]
        guard types.contains(CGImageSourceGetType(source) as String? ?? "") else {
            return true
        }
        guard let pictures = try? pictures(in: data), let claimedSizes = try? claimedSizes(in: data) else {
            return false
        }
        // Only the first or the primary image is decoded.
        return [0, CGImageSourceGetPrimaryImageIndex(source)].allSatisfy { index in
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
            let image = CGSize(
                width: properties[kCGImagePropertyPixelWidth] as? Double ?? 0,
                height: properties[kCGImagePropertyPixelHeight] as? Double ?? 0
            )
            let tile = EncodedImage.tileSize(properties) ?? image
            // ImageIO makes bitmaps for the claimed tiles, too. It reports a tile that covers the image as large as the
            // image, so any size in the file can be the claimed one.
            let tiles = tile == image ? claimedSizes + [image] : [tile]
            return tiles.allSatisfy { isAcceptable(tile: $0, image: image) } && pictures.allSatisfy { picture in
                isAcceptable(picture, tile: tile, image: image, strip: CGSize(
                    width: tiles.map { (image.width / $0.width).rounded(.up) * $0.width }.max() ?? 0,
                    height: tiles.map { (image.height / $0.height).rounded(.up) * $0.height }.max() ?? 0
                ))
            }
        }
    }

    /// Whether a claimed tile is small, or hardly reaches beyond the image.
    private static func isAcceptable(tile: CGSize, image: CGSize) -> Bool {
        min(tile.width, tile.height) >= 1
            && tile.width <= max(smallSide, 1.25 * image.width) && tile.height <= max(smallSide, 1.25 * image.height)
            && pixelCount(tile) <= max(smallSide * smallSide, 1.25 * pixelCount(image))
    }

    /// - Parameter strip: The width of a row of tiles, and the height of a column.
    private static func isAcceptable(_ picture: Picture, tile: CGSize, image: CGSize, strip: CGSize) -> Bool {
        let limit = Double(EncodedImage.maximumBitmapPixelCount)
        let size = pixelCount(picture.size)
        // ImageIO puts tiles together in strips. An honest file rarely needs one of twice the limit, which takes as much
        // memory as a single picture at the limit.
        let stripSize = max(strip.width * picture.size.height, strip.height * picture.size.width)
        guard size * picture.costPerPixel <= limit, stripSize * picture.costPerPixel <= 2 * limit else {
            return false
        }
        // Whole images can be cropped, which rarely leaves out more than half of a side. Tiles only have some padding.
        let isWhole = tile == image
        let factor = isWhole ? 2 : 1.25
        if picture.size.width <= factor * tile.width, picture.size.height <= factor * tile.height {
            return true
        }
        // This can be another picture of the file, or a tile that is larger than claimed. Then, ImageIO needs more
        // strips, and far more memory for long tiles.
        return size <= smallSide * smallSide && stripSize <= limit
            && (isWhole || max(tile.width, tile.height) <= 2 * min(tile.width, tile.height))
    }

    private static func pixelCount(_ size: CGSize) -> Double {
        size.width * size.height
    }

    /// The sizes of all images and tiles in the file (`ispe` boxes, ISO/IEC 23008-12).
    private static func claimedSizes(in data: Data) throws -> [CGSize] {
        try contents(ofBoxes: "ispe\0", in: data).map { content in
            // The size follows 3 bytes of flags.
            let bytes = content.dropFirst(3).prefix(8)
            guard bytes.count == 8 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let (width, height) = (bytes.prefix(4), bytes.suffix(4))
            return CGSize(width: width.reduce(0) { $0 << 8 | Int($1) }, height: height.reduce(0) { $0 << 8 | Int($1) })
        }
    }

    /// The file from the end of each box's name and version on.
    private static func contents(ofBoxes name: String, in data: Data) throws -> [Data] {
        // ImageIO also reads boxes with a 64-bit size, but nothing writes these boxes that way.
        // `contains` would take seconds for a large file.
        if data.range(of: Data([0, 0, 0, 1] + name.utf8))?.isEmpty == false {
            throw CocoaError(.fileReadCorruptFile)
        }
        var contents: [Data] = []
        var searchRange = data.startIndex ..< data.endIndex
        while let name = data.range(of: Data(name.utf8), in: searchRange) {
            searchRange = name.upperBound ..< data.endIndex
            contents.append(data[searchRange])
            // Real files have a few of them for each image.
            guard contents.count < 10000 else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        return contents
    }

    private static func pictures(in data: Data) throws -> [Picture] {
        var pictures: [Picture] = []
        var remainingSteps = 10000
        // ImageIO only reads version 1.
        for content in try contents(ofBoxes: "hvcC\u{1}", in: data) {
            var bytes = content.dropFirst(21)
            func readNumber(byteCount: Int) -> Int? {
                defer { bytes = bytes.dropFirst(byteCount) }
                return bytes.count < byteCount ? nil : bytes.prefix(byteCount).reduce(0) { $0 << 8 | Int($1) }
            }
            // Each array has a type and the units of that type. ImageIO keeps those before an early end.
            arrays: for _ in 0 ..< (readNumber(byteCount: 1) ?? 0) {
                guard let type = readNumber(byteCount: 1), let unitCount = readNumber(byteCount: 2) else {
                    break
                }
                for _ in 0 ..< unitCount {
                    remainingSteps -= 1
                    guard let length = readNumber(byteCount: 2), length <= bytes.count, remainingSteps > 0 else {
                        break arrays
                    }
                    // The decoder only looks at the type in the unit itself.
                    if type & 0x3F == 33 || bytes.first.map({ $0 >> 1 & 0x3F }) == 33 {
                        try pictures.append(picture(ofParameterSet: bytes.prefix(length)))
                    }
                    bytes = bytes.dropFirst(length)
                }
            }
            remainingSteps -= 1
            // Real files have a few configurations of a few units.
            guard remainingSteps > 0 else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        return pictures
    }

    /// Reads a sequence parameter set (ITU-T H.265, 7.3.2.2).
    private static func picture(ofParameterSet unit: Data) throws -> Picture {
        var bits = BitReader(unit.prefix(300))
        _ = try bits.read(20)
        let layerCount = try bits.read(3)
        _ = try bits.read(97)
        // Whether each layer has a profile and a level.
        let flags = try (0 ..< (layerCount > 0 ? 8 : 0)).map { _ in try bits.read(2) }
        for flag in flags.prefix(layerCount) {
            _ = try bits.read((flag & 2) * 44 + (flag & 1) * 8)
        }
        _ = try bits.readExponential()
        let chromaFormat = try bits.readExponential()
        _ = try bits.read(chromaFormat == 3 ? 1 : 0)
        let (width, height) = try (bits.readExponential(), bits.readExponential())
        for _ in try 0 ..< 4 * bits.read(1) {
            _ = try bits.readExponential()
        }
        let hasMoreBits = try bits.readExponential() > 0
        // Grayscale, 4:2:0, 4:2:2 and 4:4:4.
        let chromaCosts = [1, 1, 4.0 / 3, 2]
        guard chromaCosts.indices.contains(chromaFormat) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return Picture(
            size: CGSize(width: width, height: height), costPerPixel: chromaCosts[chromaFormat] * (hasMoreBits ? 2 : 1)
        )
    }
}

/// Reads the bits of an HEVC unit, and throws at its end.
private struct BitReader {
    private var bits: ArraySlice<UInt8> = []

    init(_ unit: Data) {
        var zeroCount = 0
        for byte in unit {
            // A 3 after two zeros isn't part of the content.
            if zeroCount < 2 || byte != 3 {
                bits += (0 ..< 8).map { byte >> (7 - $0) & 1 }
            }
            zeroCount = byte == 0 ? zeroCount + 1 : 0
        }
    }

    /// Reads a number, or skips more bits than one has.
    mutating func read(_ count: Int) throws -> Int {
        guard count <= bits.count else {
            throw CocoaError(.fileReadCorruptFile)
        }
        defer { bits = bits.dropFirst(count) }
        return bits.prefix(count).reduce(0) { $0 << 1 | Int($1) }
    }

    /// Reads a number that follows as many zeros as it has bits after the first.
    mutating func readExponential() throws -> Int {
        let zeroCount = bits.prefix { $0 == 0 }.count
        guard zeroCount <= 32 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        _ = try read(zeroCount)
        return try read(zeroCount + 1) - 1
    }
}
