import Foundation

struct GrayToneCurve {
    private let values: [Double]

    init?(tag: [UInt8]) {
        var reader = BigEndianReader(bytes: tag)
        guard let values = try? Self.readCurve(&reader, count: tag.count) else { return nil }
        self.values = values
    }

    init?(_ data: Data?) {
        guard let data, let values = try? Self.read(data) else { return nil }
        self.values = values
    }

    private static func read(_ data: Data) throws -> [Double]? {
        guard data.count >= 144, data.count <= 16 * 1024 * 1024 else { return nil }
        var reader = BigEndianReader(data)
        guard let size = Int(exactly: try reader.uint32()), size <= data.count, size >= 144,
              reader.seek(to: 16), try reader.ascii(4) == "GRAY",
              reader.seek(to: 36), try reader.ascii(4) == "acsp",
              reader.seek(to: 128), let tags = Int(exactly: try reader.uint32()),
              tags <= min(4096, (size - 132) / 12) else { return nil }
        for _ in 0..<tags {
            let key = try reader.ascii(4)
            let start = try reader.uint32(), length = try reader.uint32()
            guard key == "kTRC" else { continue }
            guard let offset = Int(exactly: start), let count = Int(exactly: length),
                  offset >= 132 + 12 * tags, count >= 12, count <= size - offset, reader.seek(to: offset) else { return nil }
            return try Self.readCurve(&reader, count: count)
        }
        return nil
    }

    private static func readCurve(_ reader: inout BigEndianReader, count: Int) throws -> [Double]? {
        let kind = try reader.ascii(4)
        try reader.skip(4)
        let samples: [Double]
        switch kind {
        case "curv":
            guard let n = Int(exactly: try reader.uint32()), n <= min(65536, (count - 12) / 2) else { return nil }
            if n == 0 { return [0, 1] }
            if n == 1 {
                let gamma = Double(try reader.uint16()) / 256
                guard gamma > 0 else { return nil }
                samples = (0...4096).map { pow(Double($0) / 4096, gamma) }
            } else {
                samples = try (0..<n).map { _ in Double(try reader.uint16()) / 65535 }
            }
        case "para":
            let type = Int(try reader.uint16())
            try reader.skip(2)
            guard type <= 4 else { return nil }
            let n = [1, 3, 4, 5, 7][type]
            guard count >= 12 + 4 * n else { return nil }
            var p = [0.0, 1, 0, 0, 0, 0, 0]
            for i in 0..<n { p[i] = Double(try reader.int32()) / 65536 }
            guard p[0] > 0, p[1] > 0 else { return nil }
            let threshold = type < 3 ? -p[2] / p[1] : p[4]
            samples = (0...4096).map { index in
                let x = Double(index) / 4096
                if x < threshold { return type < 3 ? p[3] : p[3] * x + p[6] }
                return pow(max(0, p[1] * x + p[2]), p[0]) + (type == 2 ? p[3] : p[5])
            }
        default: return nil
        }
        guard let low = samples.first, let high = samples.last, high > low,
              samples.allSatisfy({ $0.isFinite && $0 >= -0.001 && $0 <= 1.001 }),
              zip(samples, samples.dropFirst()).allSatisfy({ $0 <= $1 + 0.00002 }) else { return nil }
        var result = samples
        for i in 1..<result.count { result[i] = max(result[i - 1], result[i]) }
        return result    }

    func linear(_ sample: Double) -> Double {
        let position = min(1, max(0, sample)) * Double(values.count - 1)
        let i = min(Int(position), values.count - 2)
        let light = values[i] + (position - Double(i)) * (values[i + 1] - values[i])
        return min(1, max(0, light))
    }

    func srgb(_ sample: Double) -> Double {
        PixelFilters.linearToSRGB(linear(sample))
    }

    func encoded(_ light: Double) -> Double {
        var low = 0, high = values.count - 1
        if light <= values[low] { return 0 }
        if light >= values[high] { return 1 }
        while high > low + 1 {
            let mid = (low + high) / 2
            if values[mid] < light { low = mid } else { high = mid }
        }
        let fraction = (light - values[low]) / (values[high] - values[low])
        return (Double(low) + fraction) / Double(values.count - 1)
    }
}
