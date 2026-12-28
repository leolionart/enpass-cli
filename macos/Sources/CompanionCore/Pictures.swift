import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Makes any image file into the small square picture an entry can have.
public enum PictureMaker {
    /// Enough for the largest place it is shown at.
    public static let side = 256
    /// What the vault accepts.
    public static let limit = 256 * 1024

    public struct Picture: Equatable {
        public var png: Data
        /// The longest side of the original.
        public var original: Int
        /// Smaller than it is shown, so it looks blurred.
        public var isSmall: Bool { original < 128 }
    }

    /// The whole image, centred on a clear square. Nil when the data is not an image. No metadata is kept.
    public static func make(_ data: Data) -> Picture? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        // an .ico or .icns holds several sizes
        func size(_ index: Int) -> Int {
            let facts = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            return max(facts?[kCGImagePropertyPixelWidth] as? Int ?? 0, facts?[kCGImagePropertyPixelHeight] as? Int ?? 0)
        }
        guard let index = (0..<min(CGImageSourceGetCount(source), 32)).max(by: { size($0) < size($1) }), size(index) > 0 else { return nil }
        let original = size(index)
        for side in [min(side, original), 128] {
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: side] as CFDictionary),
                let png = square(image, side) else { return nil }
            if png.count <= limit { return Picture(png: png, original: original) }
        }
        return nil
    }

    private static func square(_ image: CGImage, _ side: Int) -> Data? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        let scale = Double(side) / Double(max(image.width, image.height))
        let width = Double(image.width) * scale, height = Double(image.height) * scale
        context.draw(image, in: CGRect(x: (Double(side) - width) / 2, y: (Double(side) - height) / 2, width: width, height: height))
        let out = NSMutableData()
        guard let made = context.makeImage(),
              let target = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, made, nil)
        return CGImageDestinationFinalize(target) ? out as Data : nil
    }
}
