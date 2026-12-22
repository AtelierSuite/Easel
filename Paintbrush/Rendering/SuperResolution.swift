import CoreGraphics
import Foundation

enum SuperResolution {
    static func enlarge(_ source: LayerImage) throws -> LayerImage {
        guard source.width <= Bitmap.maximumDimension / 2, source.height <= Bitmap.maximumDimension / 2,
              source.width * source.height <= Bitmap.maximumPixels / 4,
              let pixels = Bitmap.pixels(of: source.cgImage) else { throw ImageCodec.Failure.unwritable }
        let width = pixels.width, height = pixels.height
        let input = pixels.bytes
        var output = [UInt8](repeating: 0, count: width * height * 16)
        var indices = [Int](repeating: 0, count: 9)
        var luma = [Int](repeating: 0, count: 9)
        for y in 0..<height {
            for x in 0..<width {
                for j in 0..<3 {
                    let row = min(height - 1, max(0, y + j - 1)) * width
                    for i in 0..<3 {
                        let k = (row + min(width - 1, max(0, x + i - 1))) * 4
                        indices[3 * j + i] = k
                        luma[3 * j + i] = (Int(input[k]) + 2 * Int(input[k + 1]) + Int(input[k + 2]) + 2) / 4
                    }
                }
                let gx = luma[2] + 2 * luma[5] + luma[8] - luma[0] - 2 * luma[3] - luma[6]
                let gy = luma[6] + 2 * luma[7] + luma[8] - luma[0] - 2 * luma[1] - luma[2]
                let strength = abs(gx) + abs(gy)
                let detail = abs(luma[4] * 4 - luma[1] - luma[3] - luma[5] - luma[7])
                let direction = (Int((atan2(Double(gy), Double(gx)) * 8 / .pi).rounded()) + 8) % 8
                let group = strength < 16 ? 24 : direction + (detail * 5 > strength ? 16 : strength >= 200 ? 8 : 0)
                for subpixel in 0..<4 {
                    let start = group * 36 + subpixel * 9
                    let dest = ((y * 2 + subpixel / 2) * width * 2 + x * 2 + subpixel % 2) * 4
                    var r = 2048, g = 2048, b = 2048, a = 2048
                    for index in 0..<9 {
                        let coefficient = weights[start + index], src = indices[index]
                        r += coefficient * Int(input[src])
                        g += coefficient * Int(input[src + 1])
                        b += coefficient * Int(input[src + 2])
                        a += coefficient * Int(input[src + 3])
                    }
                    let alpha = UInt8(clamping: a >> 12)
                    output[dest] = min(alpha, UInt8(clamping: r >> 12))
                    output[dest + 1] = min(alpha, UInt8(clamping: g >> 12))
                    output[dest + 2] = min(alpha, UInt8(clamping: b >> 12))
                    output[dest + 3] = alpha
                }
            }
        }
        guard let result = PixelBuffer(width: width * 2, height: height * 2, bytes: output).makeImage() else {
            throw ImageCodec.Failure.unwritable
        }
        return LayerImage(result)
    }
}

extension Composition {
    package var canEnlarge: Bool {
        let side = Double(Bitmap.maximumDimension / 2)
        guard size.width <= side, size.height <= side, size.width * size.height <= Double(Bitmap.maximumPixels / 4) else { return false }
        var pixels = 0
        for layer in layers where layer.canResample {
            guard layer.image.width <= Int(side), layer.image.height <= Int(side),
                  layer.image.width * layer.image.height <= Bitmap.maximumPixels / 4 else { return false }
            let images = 1 + (layer.mask == nil ? 0 : 1) + (layer.filterMask == nil ? 0 : 1)
            pixels += layer.image.width * layer.image.height * images
            if pixels > 24_000_000 { return false }
        }
        return pixels > 0
    }

    package func enlarged() throws -> Composition {
        guard canEnlarge else { throw ImageCodec.Failure.unwritable }
        var result = self
        result.resizeImage(to: CGSize(width: size.width * 2, height: size.height * 2))
        for index in layers.indices where layers[index].canResample {
            let layer = layers[index]
            result.layers[index].image = try SuperResolution.enlarge(layer.image)
            if let mask = layer.mask { result.layers[index].mask?.image = try SuperResolution.enlarge(mask.image) }
            if let mask = layer.filterMask { result.layers[index].filterMask?.image = try SuperResolution.enlarge(mask.image) }
            result.layers[index].transform.scaleX = layer.transform.scaleX
            result.layers[index].transform.scaleY = layer.transform.scaleY
        }
        return result
    }
}

private extension Layer {
    var canResample: Bool {
        text == nil && vector == nil && adjustment == nil && smartObject == nil && missingLink == nil && image.rawSource == nil && image.precision == nil
    }
}
