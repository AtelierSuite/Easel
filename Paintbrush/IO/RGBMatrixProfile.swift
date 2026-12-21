import Foundation

struct RGBMatrixProfile {
    private typealias Color = SIMD3<Double>

    private struct Matrix {
        let r: Color
        let g: Color
        let b: Color

        func apply(_ v: Color) -> Color {
            r * v.x + g * v.y + b * v.z
        }

        func inverse() -> Matrix? {
            func cross(_ a: Color, _ b: Color) -> Color {
                Color(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
            }
            let x = cross(g, b), y = cross(b, r), z = cross(r, g)
            let det = (r * x).sum()
            guard abs(det) > 0.000001 else { return nil }
            return Matrix(r: Color(x.x, y.x, z.x) / det, g: Color(x.y, y.y, z.y) / det, b: Color(x.z, y.z, z.z) / det)
        }
    }

    private let curves: [GrayToneCurve]
    private let forward: Matrix
    private let reverse: Matrix

    init?(_ data: Data?) {
        guard let data, let tags = try? Self.tags(data) else { return nil }
        var curves: [GrayToneCurve] = []
        var columns: [Color] = []
        for key in ["r", "g", "b"] {
            guard let tag = tags[key + "TRC"], let curve = GrayToneCurve(tag: tag),
                  let xyz = tags[key + "XYZ"], xyz.count >= 20 else { return nil }
            var reader = BigEndianReader(bytes: xyz)
            guard (try? reader.ascii(4)) == "XYZ ", reader.seek(to: 8),
                  let x = try? reader.int32(), let y = try? reader.int32(), let z = try? reader.int32() else { return nil }
            let column = Color(Double(x), Double(y), Double(z)) / 65536
            guard column.min() >= -2, column.max() <= 2 else { return nil }
            columns.append(column)
            curves.append(curve)
        }
        // ICC matrix columns are adapted to the D50 connection space.
        let toSRGB = Matrix(r: Color(3.1338561, -0.9787684, 0.0719453),
                            g: Color(-1.6168667, 1.9161415, -0.2289914),
                            b: Color(-0.4906146, 0.0334540, 1.4052427))
        let matrix = Matrix(r: toSRGB.apply(columns[0]), g: toSRGB.apply(columns[1]), b: toSRGB.apply(columns[2]))
        guard let inverse = matrix.inverse() else { return nil }
        self.curves = curves
        forward = matrix
        reverse = inverse
    }

    private static func tags(_ data: Data) throws -> [String: [UInt8]]? {
        guard data.count >= 204, data.count <= 16 * 1024 * 1024 else { return nil }
        var reader = BigEndianReader(data)
        guard let size = Int(exactly: try reader.uint32()), size <= data.count, size >= 204,
              reader.seek(to: 16), try reader.ascii(8) == "RGB XYZ ",
              reader.seek(to: 36), try reader.ascii(4) == "acsp",
              reader.seek(to: 128), let n = Int(exactly: try reader.uint32()),
              n <= min(4096, (size - 132) / 12) else { return nil }
        var tags: [String: [UInt8]] = [:]
        for _ in 0..<n {
            let key = try reader.ascii(4)
            guard let offset = Int(exactly: try reader.uint32()), let length = Int(exactly: try reader.uint32()),
                  offset >= 132 + 12 * n, length <= size - offset else { return nil }
            if ["A2B0", "B2A0", "D2B0", "B2D0"].contains(key) { return nil }
            guard ["rXYZ", "gXYZ", "bXYZ", "rTRC", "gTRC", "bTRC"].contains(key) else { continue }
            guard tags[key] == nil, length <= 131084, length >= 12 else { return nil }
            tags[key] = reader.bytes(in: offset..<(offset + length))
        }
        return tags
    }

    func srgb(_ sample: SIMD3<Double>) -> SIMD3<Double> {
        let linear = Color(curves[0].linear(sample.x), curves[1].linear(sample.y), curves[2].linear(sample.z))
        return PixelFilters.each(forward.apply(linear)) { PixelFilters.linearToSRGB(min(1, max(0, $0))) }
    }

    func encoded(_ srgb: SIMD3<Double>) -> SIMD3<Double> {
        let v = reverse.apply(PixelFilters.each(srgb, PixelFilters.srgbToLinear))
        return Color(curves[0].encoded(v.x), curves[1].encoded(v.y), curves[2].encoded(v.z))
    }

    func convert(_ bytes: inout [UInt8], toSRGB: Bool) {
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let alpha = Double(bytes[i + 3])
            guard alpha > 0 else { continue }
            let value = Color(Double(bytes[i]), Double(bytes[i + 1]), Double(bytes[i + 2])) / alpha
            let result = toSRGB ? srgb(value) : encoded(value)
            for c in 0..<3 { bytes[i + c] = UInt8((result[c] * alpha).rounded()) }
        }
    }
}
