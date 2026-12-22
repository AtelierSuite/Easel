import CoreGraphics
import CoreImage
#if canImport(CoreImage.CIFilterBuiltins)
import CoreImage.CIFilterBuiltins
#endif
import Foundation
import SwiftUI

/// How a newly drawn selection meets the one already there.
package enum SelectionMode: String, CaseIterable, Identifiable, Sendable {
    case replace, add, subtract, intersect

    package var id: String { rawValue }

    package var symbolName: String {
        switch self {
        case .replace: return "square.dashed"
        case .add: return "plus.square.dashed"
        case .subtract: return "minus.square"
        case .intersect: return "square.on.square.intersection.dashed"
        }
    }

    package var label: LocalizedStringKey {
        switch self {
        case .replace: return "Select.Mode.Replace"
        case .add: return "Select.Mode.Add"
        case .subtract: return "Select.Mode.Subtract"
        case .intersect: return "Select.Mode.Intersect"
        }
    }
}

/// Changes made to a whole selection from the Modify menu.
package enum SelectionModification: String, CaseIterable, Identifiable, Sendable {
    /// Softens the edge.
    case feather
    /// Grows the selection outwards.
    case expand
    /// Shrinks it inwards.
    case contract
    /// Rounds off its corners and fills small gaps.
    case smooth
    /// Keeps only a band along its edge.
    case border

    package var id: String { rawValue }

    package var label: LocalizedStringKey {
        switch self {
        case .feather: return "Select.Feather"
        case .expand: return "Select.Expand"
        case .contract: return "Select.Contract"
        case .smooth: return "Select.Smooth"
        case .border: return "Select.Border"
        }
    }

    package var symbolName: String {
        switch self {
        case .feather: return "aqi.medium"
        case .expand: return "arrow.up.left.and.arrow.down.right"
        case .contract: return "arrow.down.right.and.arrow.up.left"
        case .smooth: return "circle.dashed"
        case .border: return "square.dashed.inset.filled"
        }
    }
}

extension Selection {
    /// The selection as pixels on a canvas of `size`, however it was made.
    package func mask(canvasSize size: CGSize) -> SelectionMask? {
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())
        return SelectionMask(bytes: coverage(width: width, height: height), width: width, height: height)
    }

    /// This selection combined with `other`, drawn after it. Nil when
    /// nothing is left selected.
    package func combined(with other: Selection, mode: SelectionMode, canvasSize size: CGSize) -> Selection? {
        guard mode != .replace else { return other }
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())
        let mine = coverage(width: width, height: height)
        let theirs = other.coverage(width: width, height: height)
        var bytes = [UInt8](repeating: 0, count: width * height)
        for index in bytes.indices {
            let a = mine[index], b = theirs[index]
            switch mode {
            case .replace: bytes[index] = b
            case .add: bytes[index] = max(a, b)
            case .subtract: bytes[index] = min(a, 255 - b)
            case .intersect: bytes[index] = min(a, b)
            }
        }
        return SelectionMask(bytes: bytes, width: width, height: height).map { Selection(shape: .mask($0)) }
    }

    /// The selection changed as a whole, by `radius` canvas pixels. Nil when
    /// nothing is left selected.
    package func modified(_ modification: SelectionModification, radius: Double, canvasSize size: CGSize) -> Selection? {
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())
        let input = SelectionImages.image(coverage(width: width, height: height), width: width, height: height)
        let radius = max(radius, 0)
        let output: CIImage
        switch modification {
        case .feather:
            output = SelectionImages.blur(input, radius / 2)
        case .expand:
            output = SelectionImages.dilate(input, radius)
        case .contract:
            output = SelectionImages.erode(input, radius)
        case .smooth:
            output = SelectionImages.threshold(SelectionImages.blur(input, radius))
        case .border:
            let outer = SelectionImages.dilate(input, radius / 2)
            let inner = SelectionImages.erode(input, radius / 2)
            output = outer.applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: inner])
        }
        let bytes = SelectionImages.bytes(of: output, width: width, height: height)
        return SelectionMask(bytes: bytes, width: width, height: height).map { Selection(shape: .mask($0)) }
    }

    /// The selection's edge pulled in to the picture's own edges, so it
    /// follows hair and fur: each soft edge becomes as selected as the
    /// colours there are like those inside.
    package func refined(along picture: CGImage, radius: Double, feather: Double = 0, contrast: Double = 0,
                         shift: Double = 0, brushes: [[[Double]]] = []) -> Selection? {
        let width = picture.width, height = picture.height
        let input = SelectionImages.image(coverage(width: width, height: height), width: width, height: height)
        // A band either side of the edge is worked out again; the rest
        // stays as it was.
        let refined = SelectionImages.blur(input, radius / 4).applyingFilter("CIGuidedFilter", parameters: [
            "inputGuideImage": CIImage(cgImage: picture),
            "inputRadius": max(1, radius),
            "inputEpsilon": 0.0005,
        ])
        let edge = min(100, max(-100, shift))
        var adjusted = refined
        if !brushes.isEmpty {
            var matte = SelectionImages.bytes(of: refined, width: width, height: height)
            recoverStrands(in: picture, strokes: brushes, matte: &matte)
            adjusted = SelectionImages.image(matte, width: width, height: height)
        }
        if edge < 0 { adjusted = SelectionImages.erode(adjusted, -edge) }
        if edge > 0 { adjusted = SelectionImages.dilate(adjusted, edge) }
        if feather > 0 { adjusted = SelectionImages.blur(adjusted, min(100, feather)) }
        var bytes = SelectionImages.bytes(of: adjusted, width: width, height: height)
        if contrast > 0 {
            let gain = 1 / max(0.01, 1 - contrast)
            for i in bytes.indices {
                bytes[i] = UInt8(min(255, max(0, ((Double(bytes[i]) - 127.5) * gain + 127.5).rounded())))
            }
        }
        return SelectionMask(bytes: bytes, width: width, height: height).map { Selection(shape: .mask($0)) }
    }

    private func recoverStrands(in picture: CGImage, strokes: [[[Double]]], matte: inout [UInt8]) {
        let width = picture.width, height = picture.height
        let shorter = Double(min(width, height))
        let marks = Bitmap.render(size: CGSize(width: width, height: height)) { context in
            context.setFillColor(RGBAColor.white.cgColor)
            context.setStrokeColor(RGBAColor.white.cgColor)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            for stroke in strokes {
                guard let first = stroke.first, first.count == 3, first[2].isFinite else { continue }
                let r = max(1, min(0.25, first[2]) * shorter)
                let points = stroke.compactMap { sample -> CGPoint? in
                    guard sample.count == 3, (0...1).contains(sample[0]), (0...1).contains(sample[1]) else { return nil }
                    return CGPoint(x: sample[0] * Double(width), y: sample[1] * Double(height))
                }
                guard let start = points.first else { continue }
                context.fillEllipse(in: CGRect(x: start.x - r, y: start.y - r, width: 2 * r, height: 2 * r))
                context.setLineWidth(2 * r)
                context.beginPath()
                context.addLines(between: points)
                context.strokePath()
            }
        }
        guard let region = Bitmap.pixels(of: marks), let rgb = Bitmap.pixels(of: picture),
              region.width == width, region.height == height else { return }
        let original = coverage(width: width, height: height)
        let directions = [(1, 0), (-1, 0), (0, 1), (0, -1), (1, 1), (1, -1), (-1, 1), (-1, -1)]
        for i in matte.indices {
            let amount = Int(region.bytes[i * 4 + 3])
            guard amount > 0 else { continue }
            let x = i % width, y = i / width
            var inside = -1, outside = -1, d = 1
            while d <= max(12, min(512, Int(shorter))) && (inside < 0 || outside < 0) {
                for (dx, dy) in directions {
                    let u = x + d * dx, v = y + d * dy
                    guard u >= 0, v >= 0, u < width, v < height else { continue }
                    let j = v * width + u
                    guard region.bytes[j * 4 + 3] == 0 else { continue }
                    if inside < 0 && original[j] >= 240 { inside = j * 4 }
                    if outside < 0 && original[j] <= 15 { outside = j * 4 }
                }
                d += max(1, d / 3)
            }
            guard inside >= 0 && outside >= 0 else { continue }
            // Estimate coverage by projecting the pixel onto the local background-to-foreground color line.
            var dot = 0, length = 0
            for c in 0..<4 {
                let bg = Int(rgb.bytes[outside + c])
                let delta = Int(rgb.bytes[inside + c]) - bg
                dot += (Int(rgb.bytes[i * 4 + c]) - bg) * delta
                length += delta * delta
            }
            guard length > 400 else { continue }
            let alpha = min(255, max(0, (dot * 255 + length / 2) / length))
            matte[i] = UInt8((Int(matte[i]) * (255 - amount) + alpha * amount + 127) / 255)
        }
    }

    package static func refinementPreview(_ picture: CGImage, coverage: [UInt8], view: String) -> CGImage? {
        guard var pixels = Bitmap.pixels(of: picture), coverage.count == picture.width * picture.height else { return nil }
        for (index, value) in coverage.enumerated() {
            let offset = index * 4
            let alpha = Int(pixels.bytes[offset + 3])
            let amount = Int(value)
            for component in 0..<3 {
                let sample = Int(pixels.bytes[offset + component])
                let output: Int
                switch view {
                case "Matte": output = amount
                case "Black": output = (sample * amount + 127) / 255
                case "White": output = 255 - ((alpha - sample) * amount + 127) / 255
                default:
                    let tint = component == 0 ? 255 : 0
                    let opacity = (255 - amount) / 2
                    output = ((sample + 255 - alpha) * (255 - opacity) + tint * opacity + 127) / 255
                }
                pixels.bytes[offset + component] = UInt8(clamping: output)
            }
            pixels.bytes[offset + 3] = 255
        }
        return pixels.makeImage()
    }

    /// A band `width` pixels wide along the selection's edge, centred on it,
    /// 0...255 a pixel, for stroking.
    package func edgeBand(width lineWidth: Double, canvasSize size: CGSize) -> [UInt8] {
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())
        let input = SelectionImages.image(coverage(width: width, height: height), width: width, height: height)
        let outer = SelectionImages.dilate(input, lineWidth / 2)
        let inner = SelectionImages.erode(input, lineWidth / 2)
        let band = outer.applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: inner])
        return SelectionImages.bytes(of: band, width: width, height: height)
    }
}

/// Selections as grey Core Image pictures, white where selected.
package enum SelectionImages {
    private static let space = CGColorSpaceCreateDeviceGray()

    package static func image(_ bytes: [UInt8], width: Int, height: Int) -> CIImage {
        CIImage(
            bitmapData: Data(bytes), bytesPerRow: width, size: CGSize(width: width, height: height),
            format: .L8, colorSpace: nil
        )
    }

    package static func bytes(of image: CIImage, width: Int, height: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: width * height)
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        bytes.withUnsafeMutableBytes { buffer in
            context.render(
                image.cropped(to: rect), toBitmap: buffer.baseAddress!, rowBytes: width, bounds: rect,
                format: .L8, colorSpace: nil
            )
        }
        return bytes
    }

    package static func blur(_ image: CIImage, _ radius: Double) -> CIImage {
        guard radius > 0.3 else { return image }
        let filter = CIFilter.gaussianBlur()
        filter.inputImage = image.clampedToExtent()
        filter.radius = Float(radius)
        return (filter.outputImage ?? image).cropped(to: image.extent)
    }

    package static func dilate(_ image: CIImage, _ radius: Double) -> CIImage {
        guard radius > 0.3 else { return image }
        let filter = CIFilter.morphologyMaximum()
        filter.inputImage = image
        filter.radius = Float(radius)
        return (filter.outputImage ?? image).cropped(to: image.extent)
    }

    package static func erode(_ image: CIImage, _ radius: Double) -> CIImage {
        guard radius > 0.3 else { return image }
        let filter = CIFilter.morphologyMinimum()
        // Past the canvas nothing is selected, so edges shrink in too.
        filter.inputImage = image.composited(over: CIImage(color: .black).cropped(to: image.extent.insetBy(dx: -radius - 2, dy: -radius - 2)))
        filter.radius = Float(radius)
        return (filter.outputImage ?? image).cropped(to: image.extent)
    }

    /// Fully in where at least half in, out otherwise, with a pixel of
    /// softening so the edge is not jagged.
    package static func threshold(_ image: CIImage) -> CIImage {
        let filter = CIFilter.colorMatrix()
        filter.inputImage = image
        let gain: CGFloat = 8
        filter.rVector = CIVector(x: gain, y: 0, z: 0, w: 0)
        filter.gVector = CIVector(x: 0, y: gain, z: 0, w: 0)
        filter.bVector = CIVector(x: 0, y: 0, z: gain, w: 0)
        filter.biasVector = CIVector(x: -gain / 2 + 0.5, y: -gain / 2 + 0.5, z: -gain / 2 + 0.5, w: 0)
        let clamp = CIFilter.colorClamp()
        clamp.inputImage = filter.outputImage
        return clamp.outputImage ?? image
    }
}
