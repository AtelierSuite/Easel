import CoreGraphics
import Foundation

struct PrecisionPlacement {
    let rect: CGRect
    let width: Int
    let height: Int
    let sourceWidth: Int
    let sourceHeight: Int
    private let inverse: CGAffineTransform
    private let horizontal: Double
    private let vertical: Double

    private let quad: [CGPoint]?

    init?(_ layer: Layer, frame: CGRect? = nil) {
        self.init(source: layer.image.size, frame: frame ?? layer.bounds, transform: layer.affineTransform)
    }

    init?(source: CGSize, frame bounds: CGRect, transform t: CGAffineTransform = .identity, quad: [CGPoint]? = nil) {
        guard quad == nil || quad?.count == 4, source.width >= 1, source.height >= 1 else { return nil }
        self.quad = quad
        let determinant = t.a * t.d - t.b * t.c
        guard determinant.isFinite, abs(determinant) > 1e-12 else { return nil }
        inverse = t.inverted()
        horizontal = hypot(t.a, t.b)
        vertical = hypot(t.c, t.d)
        sourceWidth = Int(source.width)
        sourceHeight = Int(source.height)
        func snap(_ x: Double) -> Double { abs(x - x.rounded()) < 1e-7 ? x.rounded() : x }
        guard let left = Int32(exactly: floor(snap(bounds.minX))), let top = Int32(exactly: floor(snap(bounds.minY))),
              let right = Int32(exactly: ceil(snap(bounds.maxX))), let bottom = Int32(exactly: ceil(snap(bounds.maxY))) else { return nil }
        let w = Int64(right) - Int64(left), h = Int64(bottom) - Int64(top)
        guard (1...Int64(Bitmap.maximumDimension)).contains(w), (1...Int64(Bitmap.maximumDimension)).contains(h),
              w * h <= Int64(Bitmap.maximumPixels) else { return nil }
        width = Int(w)
        height = Int(h)
        rect = CGRect(x: Int(left), y: Int(top), width: width, height: height)
    }

    func render(_ format: PrecisionRaster, planes: [[UInt8]], mask: [UInt8]?, singlePlane: Bool = false, outside: Double = 0) -> (planes: [[UInt8]], mask: [UInt8]?) {
        let channels = singlePlane ? 0 : format.mode
        let bytes = format.depth / 8
        let first = CGPoint(x: rect.minX + 0.5, y: rect.minY + 0.5).applying(inverse)
        if quad == nil, width == sourceWidth, height == sourceHeight, inverse.a == 1, inverse.d == 1, inverse.b == 0, inverse.c == 0,
           first.x == 0.5, first.y == 0.5 { return (planes, mask) }
        var result = [[UInt8]](repeating: [UInt8](repeating: 0, count: width * height * bytes), count: channels + 1)
        var coverage = mask == nil ? nil : [UInt8](repeating: 0, count: width * height * bytes)
        let lastX = Double(sourceWidth - 1), lastY = Double(sourceHeight - 1)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x
                let u: Double, v: Double
                if let quad {
                    let point = WarpShape.projective(quad, (Double(x) + 0.5) / Double(width), (Double(y) + 0.5) / Double(height))
                    u = point.x - 0.5
                    v = point.y - 0.5
                } else {
                    u = first.x + Double(x) * inverse.a + Double(y) * inverse.c - 0.5
                    v = first.y + Double(x) * inverse.b + Double(y) * inverse.d - 0.5
                }
                let edgeX = min(1, max(0, min(u + 0.5, lastX + 0.5 - u) * horizontal + 0.5))
                let edgeY = min(1, max(0, min(v + 0.5, lastY + 0.5 - v) * vertical + 0.5))
                let edge = edgeX * edgeY
                guard u.isFinite, v.isFinite, edge > 1e-9 else {
                    if singlePlane, outside != 0 { format.store(outside, in: &result[0], at: i) }
                    if mask != nil { format.store(1, in: &coverage!, at: i) }
                    continue
                }
                let px = min(lastX, max(0, u)), py = min(lastY, max(0, v))
                let x0 = Int(px), y0 = Int(py)
                let a = y0 * sourceWidth + x0
                let b = y0 * sourceWidth + min(x0 + 1, sourceWidth - 1)
                let c = min(y0 + 1, sourceHeight - 1) * sourceWidth + x0
                let d = c + b - a
                let fx = px - Double(x0), fy = py - Double(y0)
                // Exact permutations retain hidden colour and the original floating-point bit patterns.
                if edge > 1 - 1e-9, abs(px - px.rounded()) < 1e-9, abs(py - py.rounded()) < 1e-9 {
                    let j = (Int(py.rounded()) * sourceWidth + Int(px.rounded())) * bytes
                    for k in 0..<bytes {
                        for channel in 0...channels { result[channel][i * bytes + k] = planes[channel][j + k] }
                        if let mask { coverage![i * bytes + k] = mask[j + k] }
                    }
                    continue
                }
                let wa = (1 - fx) * (1 - fy), wb = fx * (1 - fy), wc = (1 - fx) * fy, wd = fx * fy
                func mix(_ plane: [UInt8], _ aa: Double, _ ab: Double, _ ac: Double, _ ad: Double) -> Double {
                    format.sample(plane, a) * aa + format.sample(plane, b) * ab
                        + format.sample(plane, c) * ac + format.sample(plane, d) * ad
                }
                if singlePlane {
                    let value = mix(planes[0], wa, wb, wc, wd)
                    format.store(value * edge + outside * (1 - edge), in: &result[0], at: i)
                    continue
                }
                if let mask { format.store(mix(mask, wa, wb, wc, wd), in: &coverage!, at: i) }
                let alpha = planes[channels]
                let aa = wa * format.sample(alpha, a), ab = wb * format.sample(alpha, b)
                let ac = wc * format.sample(alpha, c), ad = wd * format.sample(alpha, d)
                let opacity = aa + ab + ac + ad
                guard opacity > 0 else { continue }
                format.store(min(1, opacity) * edge, in: &result[channels], at: i)
                for channel in 0..<channels {
                    let sample = mix(planes[channel], aa, ab, ac, ad) / opacity
                    format.store(sample, in: &result[channel], at: i)
                }
            }
        }
        return (result, coverage)
    }
}
