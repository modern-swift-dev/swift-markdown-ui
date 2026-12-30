import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// One image of an encoded file, checked against the memory limit before any of its pixels are decoded.
///
/// ImageIO usually fills a bitmap of the whole image, whatever size it is asked for, so a small file can need
/// a lot of memory. An image whose bitmap would exceed the limit is read at a half or a quarter of its size if
/// ImageIO can do that for the file, and is rejected otherwise.
package struct EncodedImage {
    /// The most pixels a bitmap may have while an image is decoded: 128 MB at 4 bytes per pixel.
    package static let maximumBitmapPixelCount = 32 * 1024 * 1024

    package let width: Int
    package let height: Int
    package let orientation: CGImagePropertyOrientation
    package let properties: [CFString: Any]
    private let source: CGImageSource
    private let index: Int
    /// Only every pixel of this step is read, so that the bitmap stays within the limit.
    private let minimumStep: Int

    package var longestSide: Int {
        max(width, height)
    }

    /// The longest side of the largest bitmap that the limit allows.
    package var longestDecodableSide: Int {
        max(1, longestSide / minimumStep)
    }

    /// Reads the encoded data of one or more images.
    ///
    /// - Returns: `nil` if ImageIO can't read the data.
    /// - Throws: `URLError.cannotDecodeContentData` if a HEIC file needs more memory than its header says.
    package static func source(of data: Data) throws -> CGImageSource? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        guard HEICPictures.areAcceptable(in: data, source: source) else {
            throw URLError(.cannotDecodeContentData, userInfo: [
                NSLocalizedDescriptionKey: "The pictures in the HEIC file are larger than it claims, or can't be read."
            ])
        }
        return source
    }

    /// Reads the image's header.
    ///
    /// - Parameter maximumPixelCount: The most pixels the image may have, even if it is read at a reduced size.
    /// - Returns: `nil` if ImageIO can't describe the image.
    /// - Throws: `URLError.cannotDecodeContentData` if the image is too large to decode.
    package init?(
        source: CGImageSource, index: Int, maximumBitmapPixelCount: Int = Self.maximumBitmapPixelCount, maximumPixelCount: Int = .max
    ) throws {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0 else {
            return nil
        }
        // Floating point can't overflow, whatever size the header claims.
        let pixelCount = Double(width) * Double(height)
        let costPerPixel = Self.costPerPixel(source: source, properties: properties)
        let limit = Double(maximumBitmapPixelCount)
        guard pixelCount <= Double(maximumPixelCount),
              let step = [1, 2, 4].first(where: { pixelCount * costPerPixel / Double($0 * $0) <= limit }),
              step == 1 || Self.tilePixelCount(properties) * costPerPixel <= limit
              && Self.reducedImage(source, index: index, step: step, longestSide: max(width, height)) != nil else {
            throw URLError(.cannotDecodeContentData, userInfo: [
                NSLocalizedDescriptionKey: "Decoding the image's \(width)×\(height) pixels needs too much memory."
            ])
        }
        self.width = width
        self.height = height
        self.orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)
            .flatMap { CGImagePropertyOrientation(rawValue: $0.uint32Value) } ?? .up
        self.properties = properties
        self.source = source
        self.index = index
        self.minimumStep = step
    }

    /// Decodes the image upright, with a longest side of at most `maximumPixelDimension` and
    /// ``longestDecodableSide`` pixels.
    package func decoded(maximumPixelDimension: Int) -> CGImage? {
        let side = max(1, min(maximumPixelDimension, longestDecodableSide))
        guard minimumStep == 1 || isReadInTiles else {
            // ImageIO's thumbnails of some files, such as icons, need a bitmap of the whole image.
            // Not every file that can be read at the minimum step can be reduced further.
            let steps = [8, 4, 2].filter { $0 > minimumStep && longestSide / $0 >= side } + [minimumStep]
            return steps.lazy.compactMap { Self.reducedImage(source, index: index, step: $0, longestSide: longestSide) }
                .first.flatMap { Self.drawn($0, longestSide: side, orientation: orientation) }
        }
        guard side < longestSide || orientation != .up else {
            return CGImageSourceCreateImageAtIndex(source, index, [
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary)
        }
        // CGImage has no orientation metadata, so thumbnails also normalize the pixels.
        return CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: side
        ] as CFDictionary)
    }

    /// Whether ImageIO makes a thumbnail tile by tile, which takes less memory than a reduced image.
    private var isReadInTiles: Bool {
        let types = [UTType.heic.identifier, UTType.heif.identifier, "public.avif"]
        return types.contains(CGImageSourceGetType(source) as String? ?? "") && Self.tilePixelCount(properties) > 0
    }

    /// How much memory ImageIO needs for a pixel, compared with the 4 bytes of an ordinary bitmap.
    private static func costPerPixel(source: CGImageSource, properties: [CFString: Any]) -> Double {
        let depth = (properties[kCGImagePropertyDepth] as? NSNumber)?.intValue ?? 8
        let depthCost: Double = depth <= 8 ? 1 : depth <= 16 ? 2 : 4
        let hasFrames = CGImageSourceGetCount(source) > 1
        // Animations are composed in extra bitmaps, even if only one frame is needed.
        switch CGImageSourceGetType(source) as String? {
            case UTType.gif.identifier: return 2 * depthCost
            case UTType.png.identifier where hasFrames: return 2 * depthCost
            case UTType.webP.identifier where hasFrames: return 4 * depthCost
            // ImageIO keeps the pixels of small palettes and grayscale images in fewer bytes.
            case UTType.png.identifier where depth < 8 && properties[kCGImagePropertyIsIndexed] as? Bool == true: return 0.25
            case UTType.jpeg.identifier,
                 UTType.png.identifier,
                 UTType.tiff.identifier,
                 "public.jpeg-2000":
                guard properties[kCGImagePropertyColorModel] as? String == kCGImagePropertyColorModelGray as String else {
                    return depthCost
                }
                return depthCost * (properties[kCGImagePropertyHasAlpha] as? Bool == true ? 0.5 : 0.25)
            default: return depthCost
        }
    }

    /// The pixels in one tile, which is always decoded as a whole. It can be as large as the image.
    private static func tilePixelCount(_ properties: [CFString: Any]) -> Double {
        tileSize(properties).map { $0.width * $0.height } ?? 0
    }

    static func tileSize(_ properties: [CFString: Any]) -> CGSize? {
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        guard let width = tiff?[kCGImagePropertyTIFFTileWidth] as? NSNumber,
              let height = tiff?[kCGImagePropertyTIFFTileLength] as? NSNumber else {
            return nil
        }
        return CGSize(width: width.doubleValue, height: height.doubleValue)
    }

    /// An image that ImageIO reduces while reading the file, once it is drawn.
    ///
    /// ImageIO ignores the step for files it can only decode as a whole, such as interlaced PNGs. The image
    /// is then as large as the original, and the result is `nil`.
    private static func reducedImage(_ source: CGImageSource, index: Int, step: Int, longestSide: Int) -> CGImage? {
        guard let image = CGImageSourceCreateImageAtIndex(source, index, [
            kCGImageSourceSubsampleFactor: step, kCGImageSourceShouldCache: false
        ] as CFDictionary), max(image.width, image.height) <= longestSide / step + 1 else {
            return nil
        }
        return image
    }

    /// Draws an image upright into a bitmap whose longest side has `longestSide` pixels.
    private static func drawn(_ image: CGImage, longestSide: Int, orientation: CGImagePropertyOrientation) -> CGImage? {
        let scale = Double(longestSide) / Double(max(image.width, image.height))
        let width = max(1, (Double(image.width) * scale).rounded())
        let height = max(1, (Double(image.height) * scale).rounded())
        let colorSpace = image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
        guard let context = CGContext(
            data: nil, width: Int(orientation.swapsAxes ? height : width), height: Int(orientation.swapsAxes ? width : height),
            bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .high
        context.concatenate(orientation.uprightTransform(width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

package extension CGImagePropertyOrientation {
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

private extension CGImagePropertyOrientation {
    /// Turns a stored image of the given size upright, in Core Graphics' coordinates.
    func uprightTransform(width: Double, height: Double) -> CGAffineTransform {
        switch self {
            case .up: .identity
            case .upMirrored: CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: width, ty: 0)
            case .down: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: width, ty: height)
            case .downMirrored: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: height)
            case .leftMirrored: CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: height, ty: width)
            case .right: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: width)
            case .rightMirrored: CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
            case .left: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: height, ty: 0)
        }
    }
}
