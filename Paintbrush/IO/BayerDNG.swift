import CoreGraphics
import Foundation
import zlib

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
        func directory(_ offset: Int) throws -> [Int: Int] {
            guard offset >= 8, offset <= data.count - 2 else { throw Failure.unsupported }
            let count = integer(offset, 2)
            guard count <= 2048, count * 12 <= data.count - offset - 2 else { throw Failure.unsupported }
            var result: [Int: Int] = [:]
            for index in 0..<count {
                let at = offset + 2 + index * 12
                result[integer(at, 2)] = at
            }
            return result
        }
        let root = try directory(integer(4, 4))
        var tags = root
        func values(_ key: Int, fallback: [Double] = []) throws -> [Double] {
            guard let at = tags[key] else { return fallback }
            let kind = integer(at + 2, 2), n = integer(at + 4, 4)
            let length: Int
            switch kind {
            case 1: length = 1
            case 3: length = 2
            case 4, 13: length = 4
            case 5, 10: length = 8
            default: throw Failure.unsupported
            }
            guard n > 0, n <= (key == 324 || key == 325 || key == 50712 ? 65536 : 8192) else { throw Failure.unsupported }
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
            guard items.count == 1, let value = Int(exactly: items[0]), value >= 0 else { throw Failure.unsupported }
            return value
        }
        let version = try values(50706)
        guard version.count == 4, version[0] == 1 else { throw Failure.unsupported }
        func rawDirectory() throws -> Bool {
            try [32803, 34892].contains(number(262)) && number(254) & 1 == 0
        }
        if try !rawDirectory() {
            let children = try values(330)
            guard children.count <= 64 else { throw Failure.unsupported }
            for child in children {
                guard let offset = Int(exactly: child) else { throw Failure.unsupported }
                tags = try directory(offset)
                if try rawDirectory() { break }
            }
            for key in [274, 50710, 50721, 50728] where tags[key] == nil { tags[key] = root[key] }
        }
        let width = try number(256), height = try number(257)
        let linear = try number(262) == 34892
        let planes = linear ? 3 : 1
        let depths = try values(258)
        let compression = try number(259, 1), orientation = try number(274, 1)
        let predictor = try number(317, 1)
        let formats = try values(339, fallback: Array(repeating: 1, count: planes))
        let floating = formats.first == 3
        let layout = try number(284, 1)
        let blockPlanes = layout == 2 ? 1 : planes
        let distance: Int
        switch predictor {
        case 1: distance = 0
        case 2, 3: distance = 1
        case 34892, 34894: distance = 2
        case 34893, 34895: distance = 4
        default: throw Failure.unsupported
        }
        guard try rawDirectory(), (2...Bitmap.maximumDimension).contains(width), (2...Bitmap.maximumDimension).contains(height),
              let first = depths.first, let depth = Int(exactly: first), floating ? [16, 24, 32].contains(depth) : (8...16).contains(depth),
              depths.count == planes, depths.allSatisfy({ $0 == first }), [1, 7, 8, 32946].contains(compression),
              try number(266, 1) == 1, try number(50711, 1) == 1, [1, 2].contains(layout),
              try number(50975, 1) == 1, try values(50974, fallback: [1, 1]) == [1, 1],
              !floating || (compression != 7 && tags[50712] == nil),
              predictor == 1 || (compression != 7 && floating == [3, 34894, 34895].contains(predictor)),
              (1...8).contains(orientation), try number(277, 1) == planes,
              formats.count == planes, formats.allSatisfy({ $0 == (floating ? 3 : 1) }),
              try values(50710, fallback: [0, 1, 2]) == [0, 1, 2] else { throw Failure.unsupported }
        let pattern = try values(33422)
        if !linear {
            guard try values(33421) == [2, 2],
                  [[0.0, 1, 1, 2], [2, 1, 1, 0], [1, 0, 2, 1], [1, 2, 0, 1]].contains(pattern) else { throw Failure.unsupported }
        }
        let tiled = tags[324] != nil
        let blockWidth = tiled ? try number(322) : width
        let blockHeight = tiled ? try number(323) : min(height, try number(278, height))
        guard (1...Bitmap.maximumDimension).contains(blockWidth), (1...Bitmap.maximumDimension).contains(blockHeight) else { throw Failure.unsupported }
        let columns = (width - 1) / blockWidth + 1, rows = (height - 1) / blockHeight + 1
        let offsets = try values(tiled ? 324 : 273), lengths = try values(tiled ? 325 : 279)
        let blocksPerPlane = columns * rows
        guard offsets.count == blocksPerPlane * (planes / blockPlanes), offsets.count == lengths.count,
              Int64(blockWidth * blockHeight * blockPlanes) * Int64(offsets.count) <= (floating ? 48_000_000 : 96_000_000) else { throw Failure.unsupported }
        let neutral = try values(50728, fallback: [1, 1, 1])
        guard neutral.count == 3, neutral.allSatisfy({ $0 > 0 && $0 < 100 }) else { throw Failure.unsupported }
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
        let area = try values(50829, fallback: [0, 0, Double(height), Double(width)]).compactMap { Int(exactly: $0) }
        guard area.count == 4, area[0] >= 0, area[1] >= 0, (2...height).contains(area[2]), (2...width).contains(area[3]),
              area[0] <= area[2] - 2, area[1] <= area[3] - 2 else { throw Failure.unsupported }
        let activeWidth = area[3] - area[1], activeHeight = area[2] - area[0]
        let origin = try values(50719, fallback: [0, 0]).compactMap { Int(exactly: $0.rounded()) }
        let crop = try values(50720, fallback: [Double(activeWidth), Double(activeHeight)]).compactMap { Int(exactly: $0.rounded()) }
        guard origin.count == 2, crop.count == 2, (2...activeWidth).contains(crop[0]), (2...activeHeight).contains(crop[1]),
              (0...activeWidth - crop[0]).contains(origin[0]), (0...activeHeight - crop[1]).contains(origin[1]) else { throw Failure.unsupported }
        let black = try values(50714, fallback: Array(repeating: 0, count: planes))
        let white = try values(50717, fallback: Array(repeating: floating ? 1 : Double((1 << depth) - 1), count: planes))
        let repeatSize = try values(50713, fallback: black.count == 4 * planes ? [2, 2] : [1, 1])
        let horizontal = try values(50715, fallback: Array(repeating: 0, count: activeWidth))
        let vertical = try values(50716, fallback: Array(repeating: 0, count: activeHeight))
        let table = try values(50712)
        guard table.allSatisfy({ UInt16(exactly: $0) != nil }), horizontal.count == activeWidth, vertical.count == activeHeight,
              repeatSize.count == 2, let n = Int(exactly: repeatSize[0]), let m = Int(exactly: repeatSize[1]),
              (1...activeHeight).contains(n), (1...activeWidth).contains(m),
              black.count == n * m * planes, black.allSatisfy({ $0 >= 0 }), white.count == planes,
              white.allSatisfy({ $0 > 0 && $0 <= 65535 }) else { throw Failure.unsupported }
        var peakX = Array(repeating: -Double.infinity, count: m)
        var peakY = Array(repeating: -Double.infinity, count: n)
        for x in horizontal.indices { peakX[x % m] = max(peakX[x % m], horizontal[x]) }
        for y in vertical.indices { peakY[y % n] = max(peakY[y % n], vertical[y]) }
        var scale = [Double]()
        for plane in 0..<planes {
            var peak = -Double.infinity
            for slot in 0..<(n * m) {
                peak = max(peak, black[slot * planes + plane] + peakX[slot % m] + peakY[slot / m])
            }
            guard white[plane] > peak else { throw Failure.unsupported }
            scale.append(1 / (white[plane] - peak))
        }
        let count = width * height * planes
        var samples = [UInt16](repeating: 0, count: floating ? 0 : count)
        var floats = [Float](repeating: 0, count: floating ? count : 0)
        var budget = 256 * 1024 * 1024
        for block in offsets.indices {
            guard let offset = Int(exactly: offsets[block]), let length = Int(exactly: lengths[block]),
                  offset >= 0, length > 0, length <= budget, offset <= data.count - length else { throw Failure.unsupported }
            budget -= length
            let plane = block / blocksPerPlane
            let x = block % columns * blockWidth, y = block % blocksPerPlane / columns * blockHeight
            let w = min(blockWidth, width - x), h = min(blockHeight, height - y)
            let storedHeight = tiled ? blockHeight : h
            let bytes = Array(data[start + offset..<start + offset + length])
            let stride = blockWidth * blockPlanes
            func store<T>(_ tile: [T], in output: inout [T]) {
                for row in 0..<h {
                    let to = ((y + row) * width + x) * planes + plane, from = row * stride
                    if planes == blockPlanes {
                        output.replaceSubrange(to..<to + w * planes, with: tile[from..<from + w * planes])
                    } else {
                        for col in 0..<w { output[to + col * planes] = tile[from + col] }
                    }
                }
            }
            if floating {
                let tile = try unpackFloat(bytes, width: stride, height: storedHeight, depth: depth, little: little,
                                           deflate: compression != 1, distance: distance * blockPlanes)
                store(tile, in: &floats)
                continue
            }
            let tile: [UInt16]
            if compression == 7 {
                var jpeg = DNGLosslessJPEG(bytes)
                tile = try jpeg.decode(count: stride * storedHeight, depth: depth, legacy: version[1] == 0)
            } else {
                tile = try unpack(bytes, width: stride, height: storedHeight, depth: depth,
                                  little: little, deflate: compression != 1, distance: distance * blockPlanes)
            }
            store(tile, in: &samples)
        }
        func parity(_ x: Int, _ y: Int) -> Int { ((y - area[0]) & 1) * 2 + ((x - area[1]) & 1) }
        func sample(_ x: Int, _ y: Int, _ plane: Int = 0) -> Double {
            let col = x - area[1], row = y - area[0]
            let base = black[((row % n) * m + col % m) * planes + plane] + horizontal[col] + vertical[row]
            let index = (y * width + x) * planes + plane
            if floating { return max(0, (Double(floats[index]) - base) * scale[plane]) }
            let code = Int(samples[index])
            let corrected = table.isEmpty ? Double(code) : table[min(code, table.count - 1)]
            return min(1, max(0, (corrected - base) * scale[plane]))
        }
        let outWidth = orientation >= 5 ? crop[1] : crop[0], outHeight = orientation >= 5 ? crop[0] : crop[1]
        var pixels = PixelBuffer(width: outWidth, height: outHeight, bytes: [UInt8](repeating: 255, count: outWidth * outHeight * 4))
        let colors = pattern.map { Int($0) }
        var channels = [Double](repeating: 0, count: 3)
        for v in 0..<crop[1] {
            let y = area[0] + origin[1] + v
            let up = y == area[0] ? y + 1 : y - 1, down = y == area[2] - 1 ? y - 1 : y + 1
            for u in 0..<crop[0] {
                let x = area[1] + origin[0] + u
                if linear {
                    for plane in 0..<3 { channels[plane] = sample(x, y, plane) }
                } else {
                    let left = x == area[1] ? x + 1 : x - 1, right = x == area[3] - 1 ? x - 1 : x + 1
                    let parity = parity(x, y)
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
                }
                let col = orientation >= 5 ? v : u, row = orientation >= 5 ? u : v
                let px = orientation == 2 || orientation == 3 || orientation == 6 || orientation == 7 ? outWidth - 1 - col : col
                let py = orientation == 3 || orientation == 4 || orientation == 7 || orientation == 8 ? outHeight - 1 - row : row
                for j in 0..<3 {
                    let value = transform[j * 3] * channels[0] + transform[j * 3 + 1] * channels[1] + transform[j * 3 + 2] * channels[2]
                    pixels.bytes[(py * outWidth + px) * 4 + j] = codes[Int(min(65535, max(0, value * gain * 65535)))]
                }
            }
        }
        guard let image = pixels.makeImage() else { throw Failure.unsupported }
        var settings = source
        settings.usesBayerDNG = true
        return LayerImage(image, rawSource: settings)
    }

    private static func expanded(_ input: [UInt8], size: Int, deflate: Bool) throws -> [UInt8] {
        var bytes = input
        if deflate {
            bytes = [UInt8](repeating: 0, count: size)
            var length = uLongf(size)
            let status = bytes.withUnsafeMutableBufferPointer { output in
                input.withUnsafeBufferPointer { source in
                    uncompress(output.baseAddress, &length, source.baseAddress, uLong(input.count))
                }
            }
            guard status == Z_OK, length == size else { throw Failure.unsupported }
        }
        guard bytes.count == size else { throw Failure.unsupported }
        return bytes
    }

    private static func unpackFloat(_ input: [UInt8], width: Int, height: Int, depth: Int, little: Bool,
                                    deflate: Bool, distance: Int) throws -> [Float] {
        let length = depth / 8, rowBytes = width * length
        var bytes = try expanded(input, size: rowBytes * height, deflate: deflate)
        var result = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            let row = y * rowBytes
            if distance > 0 {
                // TIFF floating predictors difference across the whole shuffled row, including byte-plane boundaries.
                for i in min(distance, rowBytes)..<rowBytes { bytes[row + i] &+= bytes[row + i - distance] }
            }
            for x in 0..<width {
                var bits: UInt32 = 0
                for byte in 0..<length {
                    let k = little && depth != 24 ? length - byte - 1 : byte
                    let offset = distance == 0 ? x * length + k : byte * width + x
                    bits = (bits << 8) | UInt32(bytes[row + offset])
                }
                let value: Float
                if depth == 32 {
                    value = Float(bitPattern: bits)
                } else {
                    let fraction = depth == 16 ? 10 : 16
                    let bias = depth == 16 ? 15 : 63
                    let exponent = Int(bits >> fraction) & (2 * bias + 1)
                    guard exponent <= 2 * bias else { throw Failure.unsupported }
                    let mantissa = bits & ((1 << fraction) - 1)
                    let sign: FloatingPointSign = bits >> (depth - 1) == 0 ? .plus : .minus
                    let part = Float(mantissa) / Float(1 << fraction)
                    value = Float(sign: sign, exponent: max(1, exponent) - bias, significand: exponent == 0 ? part : 1 + part)
                }
                guard value.isFinite else { throw Failure.unsupported }
                result[y * width + x] = value
            }
        }
        return result
    }

    private static func unpack(_ input: [UInt8], width: Int, height: Int, depth: Int, little: Bool,
                               deflate: Bool, distance: Int) throws -> [UInt16] {
        let rowBytes = (width * depth + 7) / 8
        let bytes = try expanded(input, size: rowBytes * height, deflate: deflate)
        let mask = (1 << depth) - 1
        var result = [UInt16](repeating: 0, count: width * height)
        for y in 0..<height {
            var p = y * rowBytes, bits = 0, remaining = 0
            for x in 0..<width {
                let value: Int
                if depth == 16 {
                    value = Int(bytes[p + (little ? 1 : 0)]) * 256 + Int(bytes[p + (little ? 0 : 1)])
                    p += 2
                } else {
                    while remaining < depth {
                        bits = (bits << 8) | Int(bytes[p])
                        remaining += 8
                        p += 1
                    }
                    remaining -= depth
                    value = (bits >> remaining) & mask
                }
                let index = y * width + x
                let previous = distance > 0 && x >= distance ? Int(result[index - distance]) : 0
                result[index] = UInt16((previous + value) & mask)
            }
        }
        return result
    }
}
