import CoreGraphics
import Foundation

package enum BayerDNG {
    package enum Failure: Error { case unsupported }

    package static func develop(_ source: LayerImage.RawSource) throws -> LayerImage {
        let data = source.data
        let start = data.startIndex
        guard data.count >= 8, source.exposure.isFinite, source.temperature?.isFinite != false else { throw Failure.unsupported }
        let little = data.prefix(2) == Data([73, 73])
        guard little || data.prefix(2) == Data([77, 77]) else { throw Failure.unsupported }
        func integer(_ offset: Int, _ length: Int) -> Int {
            var value: Int64 = 0
            for i in 0..<length {
                value = value * 256 + Int64(data[start + offset + (little ? length - i - 1 : i)])
            }
            return Int(clamping: value)
        }
        guard integer(2, 2) == 42 else { throw Failure.unsupported }
        let directory = integer(4, 4)
        guard directory <= data.count - 2 else { throw Failure.unsupported }
        let count = integer(directory, 2)
        guard count <= 2048, directory + 2 + count * 12 <= data.count else { throw Failure.unsupported }
        var tags: [Int: Int] = [:]
        for index in 0..<count {
            let at = directory + 2 + index * 12
            tags[integer(at, 2)] = at
        }
        func values(_ key: Int, fallback: [Double] = []) throws -> [Double] {
            guard let at = tags[key] else { return fallback }
            let kind = integer(at + 2, 2), n = integer(at + 4, 4)
            let length: Int
            switch kind {
            case 1: length = 1
            case 3: length = 2
            case 4: length = 4
            case 5, 10: length = 8
            default: throw Failure.unsupported
            }
            guard n > 0, n <= 8192 else { throw Failure.unsupported }
            let base = n * length > 4 ? integer(at + 8, 4) : at + 8
            guard base <= data.count - length * n else { throw Failure.unsupported }
            return try (0..<n).map { i in
                let pos = base + i * length
                let value = integer(pos, min(4, length))
                guard length == 8 else { return Double(value) }
                let denominator = integer(pos + 4, 4)
                guard denominator > 0 else { throw Failure.unsupported }
                let signed = Int(Int16(bitPattern: UInt16(integer(pos + (little ? 2 : 0), 2)))) * 65536 + integer(pos + (little ? 0 : 2), 2)
                return Double(kind == 10 ? signed : value) / Double(denominator)
            }
        }
        func number(_ key: Int, _ fallback: Int = 0) throws -> Int {
            let items = try values(key, fallback: [Double(fallback)])
            guard items.count == 1, items[0] >= 0, items[0].rounded() == items[0] else { throw Failure.unsupported }
            return Int(items[0])
        }
        let width = try number(256), height = try number(257)
        guard tags[50706] != nil, tags[50712] == nil, tags[50715] == nil, tags[50716] == nil,
              (2...Bitmap.maximumDimension).contains(width), (2...Bitmap.maximumDimension).contains(height),
              try number(258) == 16, try number(259, 1) == 1, try number(262) == 32803,
              try number(274, 1) == 1, try number(277, 1) == 1, try number(339, 1) == 1,
              try values(33421) == [2, 2], try values(50710, fallback: [0, 1, 2]) == [0, 1, 2] else { throw Failure.unsupported }
        let pattern = try values(33422)
        guard [[0.0, 1, 1, 2], [2, 1, 1, 0], [1, 0, 2, 1], [1, 2, 0, 1]].contains(pattern) else { throw Failure.unsupported }
        let rows = try number(278, height), offsets = try values(273), lengths = try values(279)
        guard rows > 0, offsets.count == (height - 1) / rows + 1, offsets.count == lengths.count else { throw Failure.unsupported }
        var lines: [Int] = []
        for y in 0..<height {
            let index = y / rows, offset = Int(offsets[index]), used = (y % rows + 1) * width * 2
            guard offset >= 0, used <= Int(lengths[index]), offset <= data.count - used else { throw Failure.unsupported }
            lines.append(offset + used - width * 2)
        }
        let black = try values(50714, fallback: [0]), white = try number(50717, 65535)
        let neutral = try values(50728, fallback: [1, 1, 1])
        guard [1, 4].contains(black.count), black.allSatisfy({ $0 >= 0 && $0 < Double(white) }),
              neutral.count == 3, neutral.allSatisfy({ $0 > 0 && $0 < 100 }) else { throw Failure.unsupported }
        let matrix = try values(50721)
        guard matrix.count == 9 else { throw Failure.unsupported }
        let a = matrix[0], b = matrix[1], c = matrix[2], d = matrix[3], e = matrix[4], f = matrix[5]
        let g = matrix[6], h = matrix[7], i = matrix[8]
        let inverse = [e*i-f*h, c*h-b*i, b*f-c*e, f*g-d*i, a*i-c*g, c*d-a*f, d*h-e*g, b*g-a*h, a*e-b*d]
        let det = a * inverse[0] + b * inverse[3] + c * inverse[6]
        guard abs(det) > 1e-9 else { throw Failure.unsupported }
        let rgb = [3.2406, -1.5372, -0.4986, -0.9689, 1.8758, 0.0415, 0.0557, -0.204, 1.057]
        var transform = [Double](repeating: 0, count: 9)
        let warmth = max(0.4, min(2, Double(source.temperature ?? 5500) / 5500))
        let gains = [warmth, 1, 1 / warmth]
        for row in 0..<3 {
            var sum = 0.0
            for column in 0..<3 {
                for k in 0..<3 { transform[row * 3 + column] += rgb[row * 3 + k] * inverse[k * 3 + column] / det }
                sum += transform[row * 3 + column]
            }
            guard abs(sum) > 1e-9 else { throw Failure.unsupported }
            for column in 0..<3 {
                transform[row * 3 + column] *= gains[column] * neutral[1] / (sum * neutral[column])
            }
        }
        let gain = pow(2.0, min(8, max(-8, Double(source.exposure))))
        let codes: [UInt8] = (0...65535).map { code in
            let sample = Double(code) / 65535
            let value = sample <= 0.0031308 ? 12.92 * sample : 1.055 * pow(sample, 1 / 2.4) - 0.055
            return UInt8(clamping: Int((value * 255).rounded()))
        }
        func sample(_ x: Int, _ y: Int) -> Double {
            let base = black[((y & 1) * 2 + (x & 1)) % black.count]
            let p = start + lines[y] + x * 2
            let value = Int(data[p + (little ? 1 : 0)]) * 256 + Int(data[p + (little ? 0 : 1)])
            return max(0, Double(value) - base) / (Double(white) - base)
        }
        var pixels = PixelBuffer(width: width, height: height, bytes: [UInt8](repeating: 255, count: width * height * 4))
        let colors = pattern.map { Int($0) }
        var channels = [Double](repeating: 0, count: 3)
        for y in 0..<height {
            let up = y == 0 ? 1 : y - 1, down = y == height - 1 ? y - 1 : y + 1
            for x in 0..<width {
                let left = x == 0 ? 1 : x - 1, right = x == width - 1 ? x - 1 : x + 1
                let parity = (y & 1) * 2 + (x & 1)
                let color = colors[parity]
                channels[color] = sample(x, y)
                let horizontal = sample(left, y) + sample(right, y)
                let vertical = sample(x, up) + sample(x, down)
                if color == 1 {
                    channels[colors[parity ^ 1]] = horizontal / 2
                    channels[colors[parity ^ 2]] = vertical / 2
                } else {
                    channels[1] = (horizontal + vertical) / 4
                    channels[2 - color] = (sample(left, up) + sample(right, up) + sample(left, down) + sample(right, down)) / 4
                }
                for j in 0..<3 {
                    let value = transform[j * 3] * channels[0] + transform[j * 3 + 1] * channels[1] + transform[j * 3 + 2] * channels[2]
                    pixels.bytes[(y * width + x) * 4 + j] = codes[Int(min(65535, max(0, value * gain * 65535)))]
                }
            }
        }
        guard let image = pixels.makeImage() else { throw Failure.unsupported }
        return LayerImage(image, rawSource: source)
    }
}
