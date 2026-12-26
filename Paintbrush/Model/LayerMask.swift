import CoreGraphics
import CoreImage
#if canImport(CoreImage.CIFilterBuiltins)
import CoreImage.CIFilterBuiltins
#endif
import Foundation

/// Which parts of a layer show. Kept beside the layer's pixels, the same
/// size and placed the same way, so hiding part of a layer never changes the
/// pixels themselves: painting the mask back in brings them back.
package struct LayerMask: Equatable, Sendable {
    /// How much of each pixel shows, in the image's alpha: opaque shows,
    /// transparent hides.
    package var image: LayerImage
    /// Turned off, the whole layer shows, but the mask is kept.
    package var isEnabled = true

    /// A mask showing all of a layer of this size.
    package static func revealingAll(size: CGSize) -> LayerMask {
        LayerMask(image: LayerImage(Bitmap.solid(size: size, color: .white)))
    }

    /// A mask showing only what `selection` covers of a layer placed by
    /// `transform` on a canvas of `canvasSize`.
    package static func revealing(_ selection: Selection, of layer: Layer, canvasSize: CGSize) -> LayerMask {
        let image = Bitmap.render(size: layer.image.size) { context in
            context.concatenate(layer.affineTransform.inverted())
            selection.clip(context, canvasSize: canvasSize)
            context.setFillColor(RGBAColor.white.cgColor)
            context.fill(CGRect(origin: .zero, size: canvasSize))
        }
        return LayerMask(image: LayerImage(image))
    }

    /// What shows becomes hidden and the other way round.
    package func inverted() -> LayerMask {
        guard var pixels = Bitmap.pixels(of: image.cgImage) else { return self }
        pixels.bytes.withUnsafeMutableBufferPointer { bytes in
            for index in stride(from: 0, to: bytes.count, by: 4) {
                let value = 255 - bytes[index + 3]
                bytes[index] = value
                bytes[index + 1] = value
                bytes[index + 2] = value
                bytes[index + 3] = value
            }
        }
        var copy = self
        if let made = pixels.makeImage() {
            var inverted: PrecisionRaster?
            if let source = image.precision, source.mode == 1, source.matches(width: image.width, height: image.height) {
                var values = Array(source.planes[0])
                for i in 0..<(image.width * image.height) {
                    source.store(1 - source.sample(values, i), in: &values, at: i)
                }
                inverted = PrecisionRaster(mode: 1, depth: source.depth, planes: [Data(values)], profile: nil)
            }
            copy.image = LayerImage(made, precision: inverted)
        }
        return copy
    }

    /// The mask as black and white, for its thumbnail, made once for its
    /// pixels.
    package func preview(maxPixelSize: Int = 160) -> CGImage {
        image.thumbnail("mask", maxPixelSize: maxPixelSize) {
            let small = image.thumbnail(maxPixelSize: maxPixelSize)
            let size = CGSize(width: small.width, height: small.height)
            return Bitmap.render(size: size) { context in
                context.setFillColor(RGBAColor.black.cgColor)
                context.fill(CGRect(origin: .zero, size: size))
                Bitmap.draw(small, in: CGRect(origin: .zero, size: size), context: context)
            }
        }
    }

    /// `input` with only the masked part showing. The mask is stretched to
    /// the input's size, so a smaller copy of a layer takes its mask too.
    package func apply(to input: CIImage) -> CIImage {
        blend(input, over: .empty(), extent: input.extent)
    }

    /// `filtered` where the mask shows and `original` where it hides.
    package func blend(_ filtered: CIImage, over original: CIImage) -> CIImage {
        blend(filtered, over: original, extent: original.extent)
    }

    private func blend(_ filtered: CIImage, over original: CIImage, extent: CGRect) -> CIImage {
        let mask = CIImage(cgImage: image.cgImage)
        let filter = CIFilter.blendWithAlphaMask()
        filter.inputImage = filtered
        filter.backgroundImage = original
        filter.maskImage = mask.transformed(by: CGAffineTransform(
            scaleX: extent.width / mask.extent.width, y: extent.height / mask.extent.height
        ))
        return filter.outputImage?.cropped(to: extent) ?? filtered
    }

    /// The mask of `layer` as it lies on the canvas, cut to `rect`; off the
    /// layer it shows everything.
    package func canvasImage(of layer: Layer, in rect: CGRect) -> CGImage {
        let bounds = CGRect(origin: .zero, size: layer.image.size)
        return Bitmap.render(size: rect.size) { context in
            context.setFillColor(RGBAColor.white.cgColor)
            context.fill(CGRect(origin: .zero, size: rect.size))
            context.translateBy(x: -rect.minX, y: -rect.minY)
            context.concatenate(layer.affineTransform)
            context.clear(bounds)
            Bitmap.draw(image.cgImage, in: bounds, context: context)
        }
    }
}

extension Layer {
    /// The filter mask, if it is in use.
    package var activeFilterMask: LayerMask? {
        guard let filterMask, filterMask.isEnabled, hasActiveFilters else { return nil }
        return filterMask
    }

    /// The mask, if it is in use.
    package var activeMask: LayerMask? {
        guard let mask, mask.isEnabled else { return nil }
        return mask
    }
}

extension Composition {
    package mutating func applyEdgeMask(_ mask: LayerMask, to id: UUID, cleanColors: Bool) -> UUID? {
        guard let layer = self[id], layer.mask == nil, !isLocked(layer) else { return nil }
        guard cleanColors else {
            self[id]?.mask = mask
            return id
        }
        guard layer.text == nil, layer.vector == nil, layer.smartObject == nil, layer.adjustment == nil,
              layer.missingLink == nil, let cleaned = mask.cleaningEdgeColors(in: layer.image.cgImage),
              let copy = duplicate(id) else { return nil }
        self[id]?.isVisible = false
        self[copy]?.isVisible = true
        self[copy]?.image = LayerImage(cleaned)
        self[copy]?.mask = mask
        self[copy]?.photoshop = nil
        self[copy]?.pixelmator = nil
        return copy
    }
}

extension LayerMask {
    fileprivate func cleaningEdgeColors(in source: CGImage) -> CGImage? {
        guard var picture = Bitmap.pixels(of: source), let matte = Bitmap.pixels(of: image.cgImage),
              picture.width == matte.width, picture.height == matte.height else { return nil }
        let width = picture.width, height = picture.height
        let directions = [(-1, -1), (0, -1), (1, -1), (-1, 0), (1, 0), (-1, 1), (0, 1), (1, 1)]
        for index in 0..<(width * height) {
            let offset = 4 * index
            let coverage = Int(matte.bytes[offset + 3]), alpha = Int(picture.bytes[offset + 3])
            guard coverage > 0, coverage < 245, alpha > 0 else { continue }
            let x = index % width, y = index / width
            var total = 0, red = 0, green = 0, blue = 0
            for (dx, dy) in directions {
                for distance in 1...6 {
                    let u = x + dx * distance, v = y + dy * distance
                    guard u >= 0, v >= 0, u < width, v < height else { break }
                    let p = (v * width + u) * 4
                    guard matte.bytes[p + 3] > 0, picture.bytes[p + 3] > 0 else { break }
                    guard matte.bytes[p + 3] >= 245, picture.bytes[p + 3] >= 192 else { continue }
                    let weight = 360 / (distance * distance * (dx * dx + dy * dy))
                    total += Int(picture.bytes[p + 3]) * weight
                    red += Int(picture.bytes[p]) * weight
                    green += Int(picture.bytes[p + 1]) * weight
                    blue += Int(picture.bytes[p + 2]) * weight
                    break
                }
            }
            guard total > 0 else { continue }
            let strength = min(255, 2 * (245 - coverage))
            for (channel, sum) in [red, green, blue].enumerated() {
                let target = min(alpha, (sum * alpha + total / 2) / total)
                let old = Int(picture.bytes[offset + channel])
                picture.bytes[offset + channel] = UInt8((target * strength + old * (255 - strength) + 127) / 255)
            }
        }
        return picture.makeImage()
    }
}
