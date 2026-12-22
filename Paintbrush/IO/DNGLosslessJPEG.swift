struct DNGLosslessJPEG {
    private typealias Failure = BayerDNG.Failure

    private struct Table {
        var first = [Int]()
        var end = [Int]()
        var index = [Int]()
        var symbols = [Int]()
    }

    let bytes: [UInt8]
    private var position = 0
    private var bits = 0
    private var remaining = 0

    init(_ bytes: [UInt8]) { self.bytes = bytes }

    private mutating func byte() throws -> Int {
        guard position < bytes.count else { throw Failure.unsupported }
        defer { position += 1 }
        return Int(bytes[position])
    }

    private mutating func word() throws -> Int {
        try byte() * 256 + byte()
    }

    private mutating func marker() throws -> Int {
        guard try byte() == 255 else { throw Failure.unsupported }
        var tag = try byte()
        while tag == 255 { tag = try byte() }
        return tag
    }

    private mutating func read(_ count: Int) throws -> Int {
        while remaining < count {
            let value = try byte()
            if value == 255, try byte() != 0 { throw Failure.unsupported }
            bits = (bits << 8) | value
            remaining += 8
        }
        remaining -= count
        return (bits >> remaining) & ((1 << count) - 1)
    }

    private mutating func table() throws -> Table {
        var result = Table()
        var code = 0, total = 0
        for length in 1...16 {
            code *= 2
            result.first.append(code)
            result.index.append(total)
            let n = try byte()
            total += n
            code += n
            guard code <= 1 << length, total <= 256 else { throw Failure.unsupported }
            result.end.append(code)
        }
        guard total > 0 else { throw Failure.unsupported }
        for _ in 0..<total {
            let symbol = try byte()
            guard symbol <= 16 else { throw Failure.unsupported }
            result.symbols.append(symbol)
        }
        return result
    }

    private mutating func difference(_ table: Table, legacy: Bool) throws -> Int {
        var code = 0
        for length in 0..<16 {
            code = (code << 1) | (try read(1))
            if code < table.end[length] {
                let category = table.symbols[table.index[length] + code - table.first[length]]
                if category == 0 { return 0 }
                if category == 16 && !legacy { return -32768 }
                let value = try read(category)
                return value < 1 << (category - 1) ? value - (1 << category) + 1 : value
            }
        }
        throw Failure.unsupported
    }

    mutating func decode(count: Int, depth: Int, legacy: Bool) throws -> [UInt16] {
        guard try marker() == 0xd8 else { throw Failure.unsupported }
        var frames: [Int] = [], tables: [Int: Table] = [:]
        var width = 0, height = 0, interval = 0
        for _ in 0..<256 {
            let tag = try marker()
            let length = try word() - 2
            guard length >= 0, position <= bytes.count - length else { throw Failure.unsupported }
            let end = position + length
            switch tag {
            case 0xc3:
                guard frames.isEmpty, try byte() == depth else { throw Failure.unsupported }
                height = try word()
                width = try word()
                let channels = try byte()
                guard width > 0, height > 0, (1...4).contains(channels),
                      Int64(width) * Int64(height) * Int64(channels) == Int64(count) else { throw Failure.unsupported }
                for _ in 0..<channels {
                    let id = try byte()
                    guard !frames.contains(id), try byte() == 0x11, try byte() == 0 else { throw Failure.unsupported }
                    frames.append(id)
                }
            case 0xc4:
                while position < end {
                    let id = try byte()
                    guard id < 4 else { throw Failure.unsupported }
                    tables[id] = try table()
                }
            case 0xdd: interval = try word()
            case 0xe0...0xef, 0xfe: position = end
            case 0xda:
                let channels = frames.count
                guard channels > 0, try byte() == channels else { throw Failure.unsupported }
                var scan: [Table] = []
                for id in frames {
                    guard try byte() == id else { throw Failure.unsupported }
                    let selector = try byte()
                    guard selector & 15 == 0, let table = tables[selector >> 4] else { throw Failure.unsupported }
                    scan.append(table)
                }
                let predictor = try byte()
                guard (1...7).contains(predictor), try byte() == 0 else { throw Failure.unsupported }
                let shift = try byte()
                guard shift < depth, position == end, interval == 0 || interval % width == 0 else { throw Failure.unsupported }
                let initial = 1 << (depth - shift - 1)
                let stride = width * channels
                var result = [UInt16](repeating: 0, count: count)
                var restart = 0
                for y in 0..<height {
                    let firstRow = y == 0 || (interval != 0 && y * width % interval == 0)
                    if firstRow && y > 0 {
                        remaining = 0
                        guard try marker() == 0xd0 + restart else { throw Failure.unsupported }
                        restart = (restart + 1) % 8
                    }
                    for x in 0..<width {
                        for ch in 0..<channels {
                            let i = y * stride + x * channels + ch
                            let prediction: Int
                            if firstRow {
                                prediction = x == 0 ? initial : Int(result[i - channels])
                            } else if x == 0 {
                                prediction = Int(result[i - stride])
                            } else {
                                let a = Int(result[i - channels]), b = Int(result[i - stride]), c = Int(result[i - stride - channels])
                                switch predictor {
                                case 1: prediction = a
                                case 2: prediction = b
                                case 3: prediction = c
                                case 4: prediction = a + b - c
                                case 5: prediction = a + ((b - c) >> 1)
                                case 6: prediction = b + ((a - c) >> 1)
                                default: prediction = (a + b) >> 1
                                }
                            }
                            let sample = prediction + (try difference(scan[ch], legacy: legacy))
                            result[i] = UInt16(truncatingIfNeeded: sample) & UInt16((initial << 1) - 1)
                        }
                    }
                }
                guard try marker() == 0xd9 else { throw Failure.unsupported }
                if shift != 0 {
                    for i in result.indices { result[i] <<= shift }
                }
                return result
            default: throw Failure.unsupported
            }
            guard position == end else { throw Failure.unsupported }
        }
        throw Failure.unsupported
    }
}
