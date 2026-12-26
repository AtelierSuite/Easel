import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Reading pictures in, upright, and writing them out.
package enum ImageCodec {
    package enum Failure: LocalizedError {
        case unreadable
        case unwritable

        package var errorDescription: String? {
            switch self {
            case .unreadable: return String(localized: "Error.ImageUnreadable")
            case .unwritable: return String(localized: "Error.ImageUnwritable")
            }
        }
    }

    package static func decode(_ data: Data) throws -> CGImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw Failure.unreadable }
        return try decode(source)
    }

    package static func decode(contentsOf url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw Failure.unreadable }
        return try decode(source)
    }

    /// Whether the picture is larger than a canvas may be, and so is read
    /// smaller than it is.
    package static func isReadSmaller(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return false }
        return !Bitmap.fits(width: width, height: height)
    }

    /// What a picture loses when it is read, and so when it is written back.
    package static func losses(reading data: Data) -> Set<WriteBackLoss> {
        var losses: Set<WriteBackLoss> = isReadSmaller(data) ? [.resolution] : []
        if let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 1 {
            losses.insert(.frames)
        }
        return losses
    }

    /// The first image in the source, turned the way its orientation tag
    /// says, no larger than a canvas may be, and redrawn into the app's own
    /// pixel layout.
    private static func decode(_ source: CGImageSource) throws -> CGImage {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { throw Failure.unreadable }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, Int(Double(max(width, height)) * Bitmap.fittingScale(CGSize(width: width, height: height)))),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              Bitmap.fits(width: image.width, height: image.height) else {
            throw Failure.unreadable
        }
        return normalized(image)
    }

    package static func normalized(_ image: CGImage) -> CGImage {
        let size = CGSize(width: image.width, height: image.height)
        return Bitmap.render(size: size) { Bitmap.draw(image, in: CGRect(origin: .zero, size: size), context: $0) }
    }

    /// The image as a file of `type`. Photo formats are written slightly
    /// compressed, which is what the camera does.
    package static func encode(
        _ image: CGImage, as type: UTType, quality: Double = 0.92, metadata: [CFString: Any]? = nil
    ) throws -> Data {
        if type.conforms(to: .webP) {
            return try encodeWebP(image)
        }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else {
            throw Failure.unwritable
        }
        var properties = metadata ?? [:]
        // The pixels are already upright.
        properties[kCGImagePropertyOrientation] = 1
        properties[kCGImagePropertyPixelWidth] = nil
        properties[kCGImagePropertyPixelHeight] = nil
        if type.conforms(to: .jpeg) || type.conforms(to: .heic) {
            properties[kCGImageDestinationLossyCompressionQuality] = quality
        }
        // Formats without transparency would otherwise go black where the
        // picture is clear; white is what a print of it would show.
        let supportsAlpha = type.conforms(to: .png) || type.conforms(to: .tiff) || type.conforms(to: .gif)
            || (type.conforms(to: .heic) && hasClearAreas(image))
        let written = supportsAlpha ? image : opaque(image)
        CGImageDestinationAddImage(destination, written, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw Failure.unwritable }
        return data as Data
    }

    private static func hasClearAreas(_ image: CGImage) -> Bool {
        guard let pixels = Bitmap.pixels(of: image) else { return false }
        return pixels.bytes.withUnsafeBufferPointer { bytes in
            stride(from: 3, to: bytes.count, by: 4).contains { bytes[$0] < 255 }
        }
    }

    private static func encodeWebP(_ image: CGImage) throws -> Data {
        let width = image.width
        let height = image.height
        guard width >= 1, width <= 16384, height >= 1, height <= 16384 else { throw Failure.unwritable }

        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: &rgba, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw Failure.unwritable
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        var hasAlpha = false
        let pixelCount = width * height
        for i in 0..<pixelCount {
            let offset = i * 4
            let a = rgba[offset + 3]
            if a < 255 {
                hasAlpha = true
                if a == 0 {
                    rgba[offset] = 0
                    rgba[offset + 1] = 0
                    rgba[offset + 2] = 0
                } else {
                    let alpha = Int(a)
                    let half = alpha / 2
                    rgba[offset] = UInt8(min(255, (Int(rgba[offset]) * 255 + half) / alpha))
                    rgba[offset + 1] = UInt8(min(255, (Int(rgba[offset + 1]) * 255 + half) / alpha))
                    rgba[offset + 2] = UInt8(min(255, (Int(rgba[offset + 2]) * 255 + half) / alpha))
                }
            }
        }

        var writer = VP8LBitWriter()
        writer.write(0x2F, bits: 8)
        writer.write(UInt64(width - 1), bits: 14)
        writer.write(UInt64(height - 1), bits: 14)
        writer.write(hasAlpha ? 1 : 0, bits: 1)
        writer.write(0, bits: 3)
        writer.write(0, bits: 1)
        writer.write(0, bits: 1)
        writer.write(0, bits: 1)

        writer.writeFlat256Code(alphabetSize: 280)
        writer.writeFlat256Code(alphabetSize: 256)
        writer.writeFlat256Code(alphabetSize: 256)
        if hasAlpha {
            writer.writeFlat256Code(alphabetSize: 256)
        } else {
            writer.writeSingleSymbol(255)
        }
        writer.writeSingleSymbol(0)

        for i in 0..<pixelCount {
            let offset = i * 4
            writer.write(VP8LBitWriter.reverse8(rgba[offset + 1]), bits: 8)
            writer.write(VP8LBitWriter.reverse8(rgba[offset]), bits: 8)
            writer.write(VP8LBitWriter.reverse8(rgba[offset + 2]), bits: 8)
            if hasAlpha {
                writer.write(VP8LBitWriter.reverse8(rgba[offset + 3]), bits: 8)
            }
        }

        let payload = writer.flush()
        let paddedSize = payload.count + (payload.count & 1)
        let riffSize = UInt32(4 + 8 + paddedSize)
        var out = Data(capacity: 20 + paddedSize)
        out.append(contentsOf: [0x52, 0x49, 0x46, 0x46])
        var leRiff = riffSize.littleEndian
        out.append(Data(bytes: &leRiff, count: 4))
        out.append(contentsOf: [0x57, 0x45, 0x42, 0x50, 0x56, 0x50, 0x38, 0x4C])
        var lePayload = UInt32(payload.count).littleEndian
        out.append(Data(bytes: &lePayload, count: 4))
        out.append(contentsOf: payload)
        if (payload.count & 1) == 1 { out.append(0) }
        return out
    }

    private static func opaque(_ image: CGImage) -> CGImage {
        let size = CGSize(width: image.width, height: image.height)
        return Bitmap.render(size: size) { context in
            context.setFillColor(RGBAColor.white.cgColor)
            context.fill(CGRect(origin: .zero, size: size))
            Bitmap.draw(image, in: CGRect(origin: .zero, size: size), context: context)
        }
    }

    /// The metadata worth carrying from an original into an edit: where and
    /// when it was taken and with what, without the parts describing pixels.
    package static func metadata(contentsOf url: URL) -> [CFString: Any]? {
        CGImageSourceCreateWithURL(url as CFURL, nil).flatMap(metadata)
    }

    package static func metadata(of data: Data) -> [CFString: Any]? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap(metadata)
    }

    private static func metadata(_ source: CGImageSource) -> [CFString: Any]? {
        guard var properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        for key in [kCGImagePropertyOrientation, kCGImagePropertyPixelWidth, kCGImagePropertyPixelHeight,
                    kCGImagePropertyDepth, kCGImagePropertyProfileName, kCGImagePropertyColorModel] {
            properties[key] = nil
        }
        if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = nil
            properties[kCGImagePropertyTIFFDictionary] = tiff
        }
        if var png = properties[kCGImagePropertyPNGDictionary] as? [CFString: Any] {
            // The pixels are written in the app's own colours.
            for key in [kCGImagePropertyPNGGamma, kCGImagePropertyPNGChromaticities, kCGImagePropertyPNGsRGBIntent,
                        kCGImagePropertyPNGInterlaceType] {
                png[key] = nil
            }
            properties[kCGImagePropertyPNGDictionary] = png
        }
        return properties
    }
}

private struct VP8LBitWriter {
    private var bytes: [UInt8] = []
    private var buffer: UInt64 = 0
    private var bitCount = 0

    mutating func write(_ value: UInt64, bits: Int) {
        buffer |= value << bitCount
        bitCount += bits
        while bitCount >= 8 {
            bytes.append(UInt8(truncatingIfNeeded: buffer))
            buffer >>= 8
            bitCount -= 8
        }
    }

    mutating func writeSingleSymbol(_ symbol: UInt8) {
        write(1, bits: 1)
        write(0, bits: 1)
        if symbol <= 1 {
            write(0, bits: 1)
            write(UInt64(symbol), bits: 1)
        } else {
            write(1, bits: 1)
            write(UInt64(symbol), bits: 8)
        }
    }

    mutating func writeFlat256Code(alphabetSize: Int) {
        write(0, bits: 1)
        write(8, bits: 4)
        for idx in 0..<12 {
            write((idx == 2 || idx == 11) ? 1 : 0, bits: 3)
        }
        write(0, bits: 1)
        for _ in 0..<256 { write(1, bits: 1) }
        for _ in 256..<alphabetSize { write(0, bits: 1) }
    }

    mutating func flush() -> [UInt8] {
        if bitCount > 0 {
            bytes.append(UInt8(truncatingIfNeeded: buffer))
            buffer = 0
            bitCount = 0
        }
        return bytes
    }

    static func reverse8(_ value: UInt8) -> UInt64 {
        var v = value
        v = ((v & 0xF0) >> 4) | ((v & 0x0F) << 4)
        v = ((v & 0xCC) >> 2) | ((v & 0x33) << 2)
        v = ((v & 0xAA) >> 1) | ((v & 0x55) << 1)
        return UInt64(v)
    }
}
