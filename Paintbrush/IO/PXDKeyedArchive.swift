import Foundation

// Keep archived class references opaque, including on Foundation implementations that cannot write UIDs.
struct PXDKeyedArchive {
    private struct Record {
        var bytes: [UInt8]
        var refs: [Int] = []
        var type: Int { Int(bytes[0] >> 4) }
    }

    private var records: [Record] = []
    private var list = 0
    private let root: Int
    private var names: [Int: String] = [:]
    let objects: [Any]

    private static func big(_ value: UInt64, _ width: Int) -> [UInt8] {
        (0..<width).reversed().map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }
    }

    private static func header(_ type: UInt8, _ count: Int) -> [UInt8] {
        count < 15 ? [type | UInt8(count)] : [type | 15, 0x12] + big(UInt64(count), 4)
    }

    init?(_ data: Data) {
        guard data.starts(with: "bplist00".utf8), data.count >= 40, data.count <= 3_000_000,
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              plist["$archiver"] as? String == "NSKeyedArchiver",
              let objects = plist["$objects"] as? [Any], (3...4096).contains(objects.count) else { return nil }
        self.objects = objects
        let bytes = [UInt8](data), trailer = data.count - 32
        func number(_ offset: Int, _ width: Int) -> Int? {
            guard offset >= 0, (1...8).contains(width), offset <= bytes.count - width else { return nil }
            return Int(exactly: bytes[offset..<(offset + width)].reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
        }
        let width = Int(bytes[trailer + 6]), refWidth = Int(bytes[trailer + 7])
        guard (1...8).contains(width), (1...8).contains(refWidth),
              let count = number(trailer + 8, 8), (1...65536).contains(count),
              let table = number(trailer + 24, 8), table == trailer - count * width, table > 8,
              let root = number(trailer + 16, 8), root < count else { return nil }
        self.root = root
        var offsets: [Int] = []
        for i in 0..<count {
            guard let p = number(table + i * width, width), (8..<table).contains(p) else { return nil }
            offsets.append(p)
        }
        let ordered = offsets.sorted() + [table]
        var ends: [Int: Int] = [:]
        for i in 0..<count {
            guard ordered[i] < ordered[i + 1] else { return nil }
            ends[ordered[i]] = ordered[i + 1]
        }
        for (id, p) in offsets.enumerated() {
            guard let end = ends[p] else { return nil }
            let type = bytes[p] >> 4
            var n = Int(bytes[p] & 15), start = p + 1
            if [5, 6, 10, 12, 13].contains(type), n == 15 {
                guard start < end, (0x10...0x13).contains(bytes[start]) else { return nil }
                let length = 1 << Int(bytes[start] & 15)
                guard let size = number(start + 1, length), size <= end - start else { return nil }
                n = size
                start += length + 1
            }
            if [10, 12, 13].contains(type) {
                let total = type == 13 ? 2 * n : n
                guard start <= end, total <= (end - start) / refWidth else { return nil }
                var record = Record(bytes: Array(bytes[p..<start]))
                for j in 0..<total {
                    guard let ref = number(start + j * refWidth, refWidth), ref < count else { return nil }
                    record.refs.append(ref)
                }
                records.append(record)
            } else {
                if type == 5, n <= 128, start <= end - n {
                    names[id] = String(decoding: bytes[start..<(start + n)], as: UTF8.self)
                } else if type == 6, n <= 128, start <= end - 2 * n {
                    let units = (0..<n).map { UInt16(bytes[start + 2 * $0]) << 8 | UInt16(bytes[start + 2 * $0 + 1]) }
                    names[id] = String(decoding: units, as: UTF16.self)
                }
                records.append(Record(bytes: Array(bytes[p..<end])))
            }
        }
        guard let list = field(root, "$objects"), records[list].type == 10,
              records[list].refs.count == objects.count, let top = field(root, "$top"),
              let reference = field(top, "root"), uid(reference) == 1 else { return nil }
        self.list = list
    }

    private func field(_ record: Int, _ key: String) -> Int? {
        guard records[record].type == 13 else { return nil }
        let refs = records[record].refs, half = refs.count / 2
        guard let i = refs.prefix(half).firstIndex(where: { names[$0] == key }) else { return nil }
        return refs[i + half]
    }

    private func uid(_ record: Int) -> Int? {
        let value = records[record]
        let width = Int(value.bytes[0] & 15) + 1
        guard value.type == 8, width <= 8, value.bytes.count >= width + 1,
              let id = Int(exactly: value.bytes[1...width].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }),
              id > 0, id < objects.count else { return nil }
        return id
    }

    func reference(_ index: Int, _ key: String) -> Int? {
        field(records[list].refs[index], key).flatMap(uid)
    }

    func references(_ index: Int, _ key: String) -> [Int]? {
        guard let id = field(records[list].refs[index], key), records[id].type == 10 else { return nil }
        let ids = records[id].refs.compactMap(uid)
        return ids.count == records[id].refs.count ? ids : nil
    }

    private mutating func append(_ record: Record) -> Int {
        records.append(record)
        return records.count - 1
    }

    private mutating func pointer(_ index: Int) -> Int {
        append(Record(bytes: [0x83] + Self.big(UInt64(index), 4)))
    }

    private mutating func replace(_ index: Int, key: String?, with record: Record) throws {
        let value = append(record)
        if let key {
            var dict = records[records[list].refs[index]]
            let half = dict.refs.count / 2
            guard dict.type == 13 else { throw PXDWriter.Failure.notPixelmator }
            if let i = dict.refs.prefix(half).firstIndex(where: { names[$0] == key }) {
                dict.refs[half + i] = value
            } else {
                let id = literal(key)
                dict.refs.insert(id, at: half)
                dict.refs.append(value)
                dict.bytes = Self.header(0xd0, half + 1)
            }
            let updated = append(dict)
            records[list].refs[index] = updated
        } else {
            records[list].refs[index] = value
        }
    }

    mutating func string(_ value: String, at index: Int, key: String? = nil) throws {
        let bytes = Self.header(0x60, value.utf16.count) + value.utf16.flatMap { [UInt8($0 >> 8), UInt8(truncatingIfNeeded: $0)] }
        try replace(index, key: key, with: Record(bytes: bytes))
    }

    mutating func real(_ value: Double, at index: Int, key: String) throws {
        try replace(index, key: key, with: Record(bytes: [0x23] + Self.big(value.bitPattern, 8)))
    }

    mutating func data(_ value: Data, at index: Int, key: String?) throws {
        try replace(index, key: key, with: Record(bytes: Self.header(0x40, value.count) + Array(value)))
    }

    private mutating func literal(_ string: String) -> Int {
        let id = append(Record(bytes: Self.header(0x50, string.utf8.count) + Array(string.utf8)))
        names[id] = string
        return id
    }

    private mutating func add(_ id: Int) throws -> Int {
        let next = records[list].refs.count
        guard next < 4096 else { throw PXDWriter.Failure.notPixelmator }
        records[list].refs.append(id)
        records[list].bytes = Self.header(0xa0, next + 1)
        return next
    }

    mutating func array(_ targets: [Int]) throws -> Int {
        let name = literal("NSArray"), parent = literal("NSObject")
        let classes = append(Record(bytes: [0xa2], refs: [name, parent]))
        let keys = [literal("$classname"), literal("$classes")]
        let type = append(Record(bytes: [0xd2], refs: keys + [name, classes]))
        let classID = try add(type)
        let empty = append(Record(bytes: [0xd0]))
        let array = try add(empty)
        try link(classID, at: array, key: "$class")
        try links(targets, at: array, key: "NS.objects")
        return array
    }

    mutating func copy(_ index: Int) throws -> Int {
        let id = records[list].refs[index]
        return try add(id)
    }

    mutating func link(_ target: Int, at index: Int, key: String) throws {
        try replace(index, key: key, with: Record(bytes: [0x83] + Self.big(UInt64(target), 4)))
    }

    mutating func links(_ targets: [Int], at index: Int, key: String) throws {
        var refs: [Int] = []
        for target in targets { refs.append(pointer(target)) }
        try replace(index, key: key, with: Record(bytes: Self.header(0xa0, refs.count), refs: refs))
    }

    func encoded() throws -> Data {
        guard records.count <= 65536 else { throw PXDWriter.Failure.notPixelmator }
        var order = [root], indices = Array(repeating: -1, count: records.count)
        indices[root] = 0
        var cursor = 0
        while cursor < order.count {
            for ref in records[order[cursor]].refs where indices[ref] == -1 {
                indices[ref] = order.count
                order.append(ref)
            }
            cursor += 1
        }
        let width = order.count < 256 ? 1 : order.count < 65536 ? 2 : 4
        var bytes = Data("bplist00".utf8), offsets: [UInt8] = []
        for id in order {
            let record = records[id]
            offsets += Self.big(UInt64(bytes.count), 4)
            bytes.append(contentsOf: record.bytes)
            for ref in record.refs { bytes.append(contentsOf: Self.big(UInt64(indices[ref]), width)) }
        }
        let table = bytes.count
        bytes.append(contentsOf: offsets)
        bytes.append(contentsOf: [0, 0, 0, 0, 0, 0, 4, UInt8(width)])
        for value in [order.count, 0, table] { bytes.append(contentsOf: Self.big(UInt64(value), 8)) }
        guard bytes.count <= 3_000_000 else { throw PXDWriter.Failure.notPixelmator }
        return bytes
    }
}
