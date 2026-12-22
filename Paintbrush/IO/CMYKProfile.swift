import Foundation

struct CMYKProfile {
    private let toLab: Table
    private let fromLab: Table?

    init?(_ data: Data?) {
        guard let data, let tags = try? Self.tables(data),
              let forward = tags["A2B1"] ?? tags["A2B0"] else { return nil }
        toLab = forward
        fromLab = tags["B2A1"] ?? tags["B2A0"]
    }

    var canSeparate: Bool { fromLab != nil }

    func srgb(ink: SIMD4<Double>) -> RGBAColor {
        let lab = toLab.evaluate(ink) * toLab.labScale
        return ColorConversions.srgb(lab: [lab.x * 100, lab.y * 255 - 128, lab.z * 255 - 128])
    }

    func ink(srgb: SIMD3<Double>) -> SIMD4<Double>? {
        guard let table = fromLab else { return nil }
        let lab = ColorConversions.lab(srgb: srgb)
        let encoded = SIMD4(lab.x / 100, (lab.y + 128) / 255, (lab.z + 128) / 255, 0)
        return table.evaluate(encoded / table.labScale)
    }

    private static func tables(_ data: Data) throws -> [String: Table]? {
        guard data.count >= 144, data.count <= 32 * 1024 * 1024 else { return nil }
        var reader = BigEndianReader(data)
        guard let size = Int(exactly: try reader.uint32()), size <= data.count, size >= 144,
              reader.seek(to: 16), try reader.ascii(8) == "CMYKLab ",
              reader.seek(to: 36), try reader.ascii(4) == "acsp",
              reader.seek(to: 128), let n = Int(exactly: try reader.uint32()),
              n <= min(4096, (size - 132) / 12) else { return nil }
        var tags: [String: Table] = [:]
        let bytes = Array(data)
        for _ in 0..<n {
            let key = try reader.ascii(4)
            guard let start = Int(exactly: try reader.uint32()), let length = Int(exactly: try reader.uint32()),
                  start >= 132 + n * 12, length <= size - start else { return nil }
            guard ["A2B0", "A2B1", "B2A0", "B2A1"].contains(key) else { continue }
            guard tags[key] == nil else { return nil }
            tags[key] = Table(bytes, start: start, length: length, inputs: key.first == "A" ? 4 : 3)
        }
        return tags
    }

    private struct Table {
        let bytes: [UInt8]
        let inputs: Int
        let outputs: Int
        let grid: Int
        let stride: Int
        let inputCount: Int
        let outputCount: Int
        let inputStart: Int
        let gridStart: Int
        let outputStart: Int
        var labScale: Double { stride == 1 ? 1 : 65535.0 / 65280 }

        init?(_ bytes: [UInt8], start: Int, length: Int, inputs: Int) {
            guard length >= 52, bytes[start + 8] == inputs, bytes[start + 9] == 7 - inputs else { return nil }
            let kind = String(decoding: bytes[start..<(start + 4)], as: UTF8.self)
            guard kind == "mft1" || kind == "mft2" else { return nil }
            self.bytes = bytes
            self.inputs = inputs
            outputs = 7 - inputs
            grid = Int(bytes[start + 10])
            stride = kind == "mft1" ? 1 : 2
            inputCount = stride == 1 ? 256 : Int(bytes[start + 48]) * 256 + Int(bytes[start + 49])
            outputCount = stride == 1 ? 256 : Int(bytes[start + 50]) * 256 + Int(bytes[start + 51])
            guard grid >= 2, (2...4096).contains(inputCount), (2...4096).contains(outputCount) else { return nil }
            inputStart = start + (stride == 1 ? 48 : 52)
            gridStart = inputStart + inputs * inputCount * stride
            var span = outputs * stride
            for _ in 0..<inputs {
                guard span <= length / grid else { return nil }
                span *= grid
            }
            outputStart = gridStart + span
            guard outputStart + outputs * outputCount * stride <= start + length else { return nil }
        }

        private func value(_ i: Int) -> Double {
            if stride == 1 { return Double(bytes[i]) / 255 }
            return Double(Int(bytes[i]) * 256 + Int(bytes[i + 1])) / 65535
        }

        private func lookup(_ x: Double, start: Int, count: Int) -> Double {
            let position = min(1, max(0, x)) * Double(count - 1)
            let i = min(count - 2, Int(position))
            let a = value(start + i * stride)
            return a + (value(start + (i + 1) * stride) - a) * (position - Double(i))
        }

        func evaluate(_ input: SIMD4<Double>) -> SIMD4<Double> {
            var fractions = SIMD4<Double>.zero
            var steps = SIMD4<Int>.zero
            var offset = gridStart
            var step = outputs * stride
            for channel in (0..<inputs).reversed() {
                let normalized = lookup(input[channel], start: inputStart + channel * inputCount * stride, count: inputCount)
                let position = normalized * Double(grid - 1)
                let base = min(grid - 2, Int(position))
                offset += base * step
                let fraction = position - Double(base)
                var index = inputs - 1 - channel
                while index > 0 && fraction > fractions[index - 1] {
                    fractions[index] = fractions[index - 1]
                    steps[index] = steps[index - 1]
                    index -= 1
                }
                fractions[index] = fraction
                steps[index] = step
                step *= grid
            }
            // The descending fractions identify the simplex containing the sample.
            var result = SIMD4<Double>.zero
            var previous = 1.0
            for i in 0...inputs {
                let next = i == inputs ? 0 : fractions[i]
                for c in 0..<outputs { result[c] += (previous - next) * value(offset + c * stride) }
                if i < inputs { offset += steps[i] }
                previous = next
            }
            for c in 0..<outputs {
                result[c] = lookup(result[c], start: outputStart + c * outputCount * stride, count: outputCount)
            }
            return result
        }
    }
}
