import CoreGraphics
import Foundation
import zlib

package enum PDFImport {
    private static let invalid = CocoaError(.fileReadCorruptFile)
    private static let unsupported = CocoaError(.fileReadUnsupportedScheme)

    package static func composition(from data: Data) throws -> Composition {
        guard data.starts(with: "%PDF-".utf8), data.count <= 256 * 1024 * 1024,
              let marker = data.range(of: Data("startxref".utf8), options: .backwards) else { throw invalid }
        let bytes = Array(data)
        var scanner = Scanner(bytes: bytes, index: data.distance(from: data.startIndex, to: marker.upperBound))
        guard let start = Int(try scanner.token()), bytes.indices.contains(start) else { throw invalid }
        var file = File(bytes: bytes, offsets: [:])
        let root = try file.readDirectories(start)
        let catalog = try file.resolve(root)
        let tree = try file.resolve(catalog["/Pages"])
        guard let count = tree["/Count"]?.number, (1...64).contains(count) else { throw unsupported }
        var pages: [Object] = []
        var visited = Set<Int>()
        func collect(_ node: Object, depth: Int) throws {
            guard depth < 12, pages.count < 64 else { throw unsupported }
            if node["/Type"]?.name == "/Page" {
                pages.append(node)
                return
            }
            guard node["/Type"]?.name == "/Pages" else { throw invalid }
            let children = try file.resolve(node["/Kids"]).items
            guard (1...64).contains(children.count) else { throw invalid }
            for child in children {
                guard case .reference(let id) = child, visited.insert(id).inserted,
                      case .dictionary(var fields) = try file.resolve(child) else { throw invalid }
                for key in ["/Resources", "/MediaBox", "/CropBox", "/Rotate"] where fields[key] == nil { fields[key] = node[key] }
                try collect(.dictionary(fields), depth: depth + 1)
            }
        }
        try collect(tree, depth: 0)
        guard Double(pages.count) == count else { throw invalid }
        var remainingPixels = 96_000_000.0, remainingOperations = 100000
        var picture = Composition(size: .zero, layers: [])
        var x = 0.0, y = 0.0, rowHeight = 0.0
        let columns = Int(ceil(sqrt(count)))
        for (index, page) in pages.enumerated() {
            var drawing = try draw(page, file: &file, pixels: remainingPixels, operations: remainingOperations)
            if pages.count == 1 {
                guard !drawing.layers.isEmpty else { throw invalid }
                return Composition(size: drawing.canvas, layers: drawing.layers)
            }
            remainingPixels = drawing.pixelBudget - drawing.canvas.width * drawing.canvas.height
            remainingOperations = drawing.operations
            if index % columns == 0 || x + drawing.canvas.width > Double(Bitmap.maximumDimension) {
                y += rowHeight
                rowHeight = 0
                x = 0
            }
            let rect = CGRect(origin: CGPoint(x: x, y: y), size: drawing.canvas)
            picture.size.width = max(picture.size.width, rect.maxX)
            picture.size.height = max(picture.size.height, rect.maxY)
            guard remainingPixels >= 0, rect.maxY <= Double(Bitmap.maximumDimension),
                  Bitmap.fits(picture.size),
                  picture.layers.count + drawing.layers.count <= 512 else { throw unsupported }
            let title = "PDF \(index + 1)"
            var group = LayerGroup(name: title)
            if !drawing.layers.isEmpty {
                group.mask = GroupMask(image: LayerImage(Bitmap.solid(size: rect.size, color: .white)),
                                       transform: LayerTransform(position: CGPoint(x: rect.midX, y: rect.midY)))
                picture.groups.append(group)
            }
            picture.artboards.append(Artboard(name: title, rect: rect, groupID: drawing.layers.isEmpty ? nil : group.id))
            for i in drawing.layers.indices {
                drawing.layers[i].groupID = group.id
                drawing.layers[i].transform.position.x += x
                drawing.layers[i].transform.position.y += y
            }
            picture.layers.append(contentsOf: drawing.layers)
            x = rect.maxX
            rowHeight = max(rowHeight, rect.height)
        }
        guard !picture.layers.isEmpty else { throw invalid }
        return picture
    }

    private static func draw(_ page: Object, file: inout File, pixels: Double, operations: Int) throws -> Drawing {
        guard page["/Type"]?.name == "/Page", (page["/Rotate"]?.number ?? 0) == 0,
              (page["/UserUnit"]?.number ?? 1) == 1, page["/Annots"] == nil else { throw unsupported }
        let box = try file.resolve(page["/CropBox"] ?? page["/MediaBox"]).items.compactMap(\.number)
        guard box.count == 4, box.allSatisfy({ abs($0) <= 1000000 }) else { throw invalid }
        let size = CGSize(width: ceil(box[2] - box[0]), height: ceil(box[3] - box[1]))
        guard Bitmap.fits(size) else { throw unsupported }
        var drawing = Drawing(canvas: size, state: State(matrix: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -box[0], ty: box[3])))
        drawing.pixelBudget = pixels
        drawing.operations = operations
        let resources = try file.resolve(page["/Resources"] ?? .dictionary([:]))
        guard let contents = page["/Contents"] else { return drawing }
        let refs = contents.items.isEmpty ? [contents] : contents.items
        guard refs.count <= 256 else { throw unsupported }
        for ref in refs {
            let (_, stream) = try file.stream(ref, limit: 8 * 1024 * 1024)
            try drawing.read(stream, resources: resources, file: &file)
        }
        try drawing.flush()
        guard drawing.stack.isEmpty, drawing.textMatrix == nil else { throw invalid }
        return drawing
    }

    private enum Object {
        case bytes([UInt8]), name(String), number(Double), array([Object]), dictionary([String: Object]), reference(Int)
        var name: String? { if case .name(let s) = self { s } else { nil } }
        var number: Double? { if case .number(let n) = self { n } else { nil } }
        var integer: Int? { number.flatMap { Int(exactly: $0) } }
        var items: [Object] { if case .array(let a) = self { a } else { [] } }
        subscript(key: String) -> Object? {
            if case .dictionary(let fields) = self { return fields[key] }
            return nil
        }
    }

    private struct Scanner {
        let bytes: [UInt8]
        var index = 0
        var budget = 300000

        mutating func space() {
            while index < bytes.count {
                if bytes[index] == 37 {
                    while index < bytes.count, bytes[index] != 10, bytes[index] != 13 { index += 1 }
                } else if bytes[index] <= 32 { index += 1 } else { break }
            }
        }

        mutating func token() throws -> String {
            space()
            guard budget > 0, index < bytes.count else { throw invalid }
            budget -= 1
            let start = index, first = bytes[index]
            index += 1
            if first == 60 || first == 62 {
                if index < bytes.count, bytes[index] == first { index += 1 }
                else if first == 60 {
                    while index < bytes.count, bytes[index] != 62 { index += 1 }
                    guard index < bytes.count else { throw invalid }
                    index += 1
                    return "string"
                }
            } else if first == 40 {
                var depth = 1
                while index < bytes.count, depth > 0 {
                    switch bytes[index] {
                    case 40: depth += 1
                    case 41: depth -= 1
                    case 92: index += 1
                    default: break
                    }
                    index += 1
                }
                guard depth == 0 else { throw invalid }
                return "string"
            } else if first != 91 && first != 93 {
                while index < bytes.count, bytes[index] > 32, ![37, 40, 41, 47, 60, 62, 91, 93].contains(bytes[index]) { index += 1 }
            }
            guard index - start <= 512 else { throw invalid }
            return String(decoding: bytes[start..<index], as: UTF8.self)
        }

        mutating func string() throws -> [UInt8] {
            let start = index
            guard try token() == "string", index - start <= 32768 else { throw unsupported }
            let end = index - 1
            var i = start + 1, result: [UInt8] = []
            if bytes[start] == 60 {
                var high: UInt8?
                for byte in bytes[i..<end] where byte > 32 {
                    let nibble: UInt8
                    switch byte {
                    case 48...57: nibble = byte - 48
                    case 65...70: nibble = byte - 55
                    case 97...102: nibble = byte - 87
                    default: throw invalid
                    }
                    if let first = high {
                        result.append(first << 4 | nibble)
                        high = nil
                    } else { high = nibble }
                }
                if let high { result.append(high << 4) }
                return result
            }
            while i < end {
                let byte = bytes[i]
                i += 1
                if byte == 92 {
                    guard i < end else { throw invalid }
                    let escaped = bytes[i]
                    i += 1
                    switch escaped {
                    case 10: continue
                    case 13:
                        if i < end, bytes[i] == 10 { i += 1 }
                    case 48...55:
                        var value = escaped - 48
                        for _ in 0..<2 where i < end && (48...55).contains(bytes[i]) {
                            value = value << 3 | (bytes[i] - 48)
                            i += 1
                        }
                        result.append(value)
                    case 110, 114, 116, 98, 102: throw unsupported
                    default: result.append(escaped)
                    }
                } else { result.append(byte) }
            }
            return result
        }

        mutating func hex() throws -> [UInt8] {
            space()
            guard index < bytes.count, bytes[index] == 60 else { throw invalid }
            return try string()
        }

        mutating func code(width: Int) throws -> Int {
            let bytes = try hex()
            guard bytes.count == width else { throw unsupported }
            return bytes.reduce(0) { $0 * 256 + Int($1) }
        }

        mutating func mapping(width: Int, remaining: inout Int) throws -> [Int: String] {
            var entries: [Int: String] = [:]
            var count: Int?
            while index < bytes.count {
                space()
                guard index < bytes.count else { break }
                let op = try token()
                if op == "usecmap" { throw unsupported }
                if op == "endcmap" { break }
                guard op == "beginbfchar" || op == "beginbfrange" else {
                    count = Int(op)
                    continue
                }
                guard let n = count, (0...65536).contains(n) else { throw invalid }
                let range = op == "beginbfrange"
                for _ in 0..<n {
                    let first = try code(width: width)
                    let last = range ? try code(width: width) : first
                    guard last >= first, last - first < remaining else { throw unsupported }
                    remaining -= last - first + 1
                    space()
                    let array = range && index < bytes.count && bytes[index] == 91
                    if array { index += 1 }
                    var destination = try hex()
                    guard !destination.isEmpty, destination.count <= 64, destination.count.isMultiple(of: 2) else { throw invalid }
                    for key in first...last {
                        if key != first {
                            if array { destination = try hex() }
                            else {
                                var i = destination.count - 1
                                while destination[i] == 255 {
                                    guard i > 0 else { throw invalid }
                                    destination[i] = 0
                                    i -= 1
                                }
                                destination[i] += 1
                            }
                        }
                        guard entries[key] == nil, !destination.isEmpty, destination.count <= 64,
                              destination.count.isMultiple(of: 2) else { throw invalid }
                        let units = stride(from: 0, to: destination.count, by: 2).map {
                            UInt16(destination[$0]) << 8 | UInt16(destination[$0 + 1])
                        }
                        let value = String(decoding: units, as: UTF16.self)
                        guard value.utf16.elementsEqual(units) else { throw invalid }
                        entries[key] = value
                    }
                    if array, try token() != "]" { throw invalid }
                }
                guard try token() == (range ? "endbfrange" : "endbfchar") else { throw invalid }
                count = nil
            }
            guard !entries.isEmpty else { throw invalid }
            return entries
        }

        mutating func value(depth: Int = 0) throws -> Object {
            guard depth < 24 else { throw unsupported }
            space()
            let start = index
            let key = try token()
            if key == "string", index - start <= 256, bytes[start] == 40 || bytes[start] == 60 {
                index = start
                return .bytes(try string())
            }
            if key == "<<" {
                var fields: [String: Object] = [:]
                while true {
                    let name = try token()
                    if name == ">>" { break }
                    guard name.hasPrefix("/") else { throw invalid }
                    fields[name] = try value(depth: depth + 1)
                }
                return .dictionary(fields)
            }
            if key == "[" {
                var list: [Object] = []
                space()
                while index < bytes.count, bytes[index] != 93 {
                    list.append(try value(depth: depth + 1))
                    space()
                }
                guard index < bytes.count else { throw invalid }
                index += 1
                return .array(list)
            }
            if let n = Double(key), n.isFinite {
                let saved = index
                if let id = Int(key), (try? token()) == "0", (try? token()) == "R" { return .reference(id) }
                index = saved
                return .number(n)
            }
            return .name(key)
        }
    }

    private struct File {
        let bytes: [UInt8]
        var offsets: [Int: Int]
        var packed: [Int: [UInt8]] = [:]

        private enum Entry {
            case free
            case direct(Int)
            case compressed(Int, Int)
        }

        mutating func readDirectories(_ start: Int) throws -> Object {
            var visited = Set<Int>()
            var root: Object?
            var entries: [Int: Entry] = [:]
            var next: Int? = start
            var budget = 100000
            while let position = next {
                guard visited.count < 64, visited.insert(position).inserted else { throw invalid }
                var revision: [Int: Entry] = [:]
                let trailer = try directory(position, entries: &revision, budget: &budget)
                guard trailer["/Encrypt"] == nil else { throw unsupported }
                if let hybrid = trailer["/XRefStm"] {
                    guard trailer["/Type"]?.name != "/XRef", let supplement = hybrid.integer,
                          visited.insert(supplement).inserted else { throw invalid }
                    let stream = try directory(supplement, entries: &revision, budget: &budget)
                    guard stream["/Type"]?.name == "/XRef", stream["/XRefStm"] == nil else { throw invalid }
                }
                entries.merge(revision) { newest, _ in newest }
                guard entries.count <= 50000 else { throw unsupported }
                if root == nil { root = trailer["/Root"] }
                next = trailer["/Prev"]?.integer
                guard next != nil || trailer["/Prev"] == nil else { throw invalid }
            }
            var groups: [Int: [Int: Int]] = [:]
            for (key, entry) in entries {
                switch entry {
                case .free: continue
                case .direct(let offset): offsets[key] = offset
                case .compressed(let container, let index):
                    guard groups[container]?[index] == nil else { throw invalid }
                    groups[container, default: [:]][index] = key
                }
            }
            guard let root, groups.count <= 1024 else { throw invalid }
            try unpack(groups)
            return root
        }

        private mutating func directory(_ start: Int, entries: inout [Int: Entry], budget: inout Int) throws -> Object {
            guard bytes.indices.contains(start) else { throw invalid }
            var scanner = Scanner(bytes: bytes, index: start)
            let firstToken = try scanner.token()
            if firstToken != "xref" {
                guard let id = Int(firstToken), (1...1000000).contains(id) else { throw invalid }
                offsets[id] = start
                defer { offsets[id] = nil }
                return try compressedDirectory(id, entries: &entries, budget: &budget)
            }
            while true {
                let token = try scanner.token()
                if token == "trailer" { break }
                guard let first = Int(token), (0...1000000).contains(first),
                      let count = Int(try scanner.token()), (0...50000).contains(count), count <= budget else { throw invalid }
                budget -= count
                for id in first..<(first + count) {
                    guard let offset = Int(try scanner.token()) else { throw invalid }
                    let generation = try scanner.token()
                    switch try scanner.token() {
                    case "n":
                        guard Int(generation) == 0, bytes.indices.contains(offset) else { throw unsupported }
                        entries[id] = .direct(offset)
                    case "f": entries[id] = .free
                    default: throw invalid
                    }
                }
            }
            return try scanner.value()
        }

        private mutating func compressedDirectory(_ id: Int, entries: inout [Int: Entry], budget: inout Int) throws -> Object {
            let (info, data) = try stream(.reference(id), limit: 1_250_000)
            guard info["/Type"]?.name == "/XRef", info["/Encrypt"] == nil,
                  let size = info["/Size"]?.integer, (1...1000001).contains(size), id < size,
                  let w = info["/W"]?.items, w.count == 3 else { throw unsupported }
            let widths = w.compactMap(\.integer)
            guard widths.count == 3, widths.allSatisfy({ (0...8).contains($0) }), widths[1] > 0 else { throw invalid }
            let columns = widths.reduce(0, +)
            var rows = data
            if let params = info["/DecodeParms"] {
                let options = params.items.first ?? params
                guard case .dictionary = options else { throw unsupported }
                if options["/Predictor"]?.integer != 1 {
                    guard let p = options["/Predictor"]?.integer, (10...15).contains(p),
                          (options["/Columns"]?.integer ?? 1) == columns,
                          (options["/Colors"]?.integer ?? 1) == 1,
                          (options["/BitsPerComponent"]?.integer ?? 8) == 8,
                          data.count.isMultiple(of: columns + 1) else { throw unsupported }
                    rows = []
                    for start in stride(from: 0, to: data.count, by: columns + 1) {
                        for j in 0..<columns {
                            let left = j == 0 ? UInt8(0) : rows[rows.count - 1]
                            let up = start == 0 ? UInt8(0) : rows[rows.count - columns]
                            let delta: UInt8
                            switch data[start] {
                            case 0: delta = 0
                            case 1: delta = left
                            case 2: delta = up
                            case 3: delta = UInt8((Int(left) + Int(up)) / 2)
                            case 4:
                                let corner = start == 0 || j == 0 ? UInt8(0) : rows[rows.count - columns - 1]
                                let estimate = Int(left) + Int(up) - Int(corner)
                                let a = abs(estimate - Int(left)), b = abs(estimate - Int(up)), c = abs(estimate - Int(corner))
                                delta = a <= b && a <= c ? left : b <= c ? up : corner
                            default: throw invalid
                            }
                            rows.append(data[start + 1 + j] &+ delta)
                        }
                    }
                }
            }
            var cursor = 0
            func field(_ width: Int) throws -> Int {
                guard width <= rows.count - cursor else { throw invalid }
                var n = UInt64(0)
                for _ in 0..<width { n = n << 8 | UInt64(rows[cursor]); cursor += 1 }
                guard let result = Int(exactly: n) else { throw invalid }
                return result
            }
            let sections = info["/Index"]?.items ?? [.number(0), .number(Double(size))]
            guard !sections.isEmpty, sections.count.isMultiple(of: 2) else { throw invalid }
            let start = offsets[id]
            var end = 0
            for i in stride(from: 0, to: sections.count, by: 2) {
                guard let first = sections[i].integer, let count = sections[i + 1].integer,
                      first >= end, first <= size, count >= 0, count <= size - first,
                      cursor / columns + count <= 50000, count <= budget else { throw invalid }
                budget -= count
                end = first + count
                for key in first..<end {
                    let kind = widths[0] == 0 ? 1 : try field(widths[0])
                    let location = try field(widths[1]), index = try field(widths[2])
                    switch kind {
                    case 0: entries[key] = .free
                    case 1:
                        guard index == 0, bytes.indices.contains(location) else { throw unsupported }
                        entries[key] = .direct(location)
                    case 2:
                        guard location > 0, location < size, index < 50000 else { throw invalid }
                        entries[key] = .compressed(location, index)
                    default: throw unsupported
                    }
                }
            }
            guard cursor == rows.count, case .direct(let position) = entries[id], position == start else { throw invalid }
            return info
        }

        private mutating func unpack(_ groups: [Int: [Int: Int]]) throws {
            var budget = 32 * 1024 * 1024
            for (container, expected) in groups {
                let (header, body) = try stream(.reference(container), limit: min(4 * 1024 * 1024, budget))
                budget -= body.count
                guard header["/Type"]?.name == "/ObjStm", let n = header["/N"]?.integer,
                      (1...50000).contains(n), let first = header["/First"]?.integer,
                      first > 0, first < body.count, expected.keys.allSatisfy({ $0 < n }) else { throw invalid }
                var scanner = Scanner(bytes: Array(body.prefix(first)))
                var positions: [Int] = []
                for i in 0..<n {
                    guard let key = Int(try scanner.token()), let offset = Int(try scanner.token()),
                          offset > (positions.last ?? -1), offset < body.count - first,
                          expected[i] == nil || expected[i] == key else { throw invalid }
                    positions.append(offset)
                }
                positions.append(body.count - first)
                for (i, key) in expected {
                    packed[key] = Array(body[(first + positions[i])..<(first + positions[i + 1])])
                }
            }
        }

        var remaining = 256 * 1024 * 1024
        var maps: [Int: (width: Int, entries: [Int: String])] = [:]
        var mappingBudget = 131072

        mutating func unicode(_ ref: Object, width: Int) throws -> [Int: String] {
            guard case .reference(let id) = ref else { throw invalid }
            if let saved = maps[id] {
                guard saved.width == width else { throw invalid }
                return saved.entries
            }
            guard maps.count < 128 else { throw unsupported }
            let (header, data) = try stream(ref, limit: 4 * 1024 * 1024)
            guard header["/UseCMap"] == nil else { throw unsupported }
            var scanner = Scanner(bytes: data)
            let entries = try scanner.mapping(width: width, remaining: &mappingBudget)
            maps[id] = (width, entries)
            return entries
        }

        func collection(_ font: Object) throws -> [Int: String] {
            let descendants = try resolve(font["/DescendantFonts"]).items
            guard descendants.count == 1 else { throw invalid }
            let face = try resolve(descendants[0])
            let info = try resolve(face["/CIDSystemInfo"])
            guard case .bytes(let registry) = try resolve(info["/Registry"]), registry == Array("Adobe".utf8),
                  case .bytes(let name) = try resolve(info["/Ordering"]),
                  let map = PDFCollections.mapping(String(decoding: name, as: UTF8.self)) else { throw unsupported }
            return map
        }

        func object(_ id: Int) throws -> (Object, Scanner) {
            guard let index = offsets[id] else { throw invalid }
            var scanner = Scanner(bytes: bytes, index: index)
            guard try scanner.token() == String(id), try scanner.token() == "0", try scanner.token() == "obj" else { throw invalid }
            let value = try scanner.value()
            return (value, scanner)
        }

        func resolve(_ value: Object?) throws -> Object {
            guard let value else { throw invalid }
            if case .reference(let id) = value {
                if let body = packed[id] {
                    var scanner = Scanner(bytes: body)
                    let result = try scanner.value()
                    scanner.space()
                    guard scanner.index == body.count else { throw invalid }
                    return result
                }
                return try object(id).0
            }
            return value
        }

        mutating func stream(_ ref: Object, limit: Int) throws -> (Object, [UInt8]) {
            guard case .reference(let id) = ref else { throw invalid }
            var (info, scanner) = try object(id)
            guard try scanner.token() == "stream", let length = try resolve(info["/Length"]).number,
                  let count = Int(exactly: length), count > 0, count <= remaining else { throw invalid }
            if scanner.index < bytes.count, bytes[scanner.index] == 13 { scanner.index += 1 }
            if scanner.index < bytes.count, bytes[scanner.index] == 10 { scanner.index += 1 }
            guard count <= bytes.count - scanner.index else { throw invalid }
            let data = bytes[scanner.index..<(scanner.index + count)]
            let capacity = min(limit, remaining)
            guard info["/DecodeParms"] == nil || info["/Type"]?.name == "/XRef" else { throw unsupported }
            if let filter = info["/Filter"] {
                guard filter.name == "/FlateDecode" || (filter.items.count == 1 && filter.items[0].name == "/FlateDecode") else { throw unsupported }
                var buffer = [UInt8](repeating: 0, count: capacity)
                var size = uLongf(capacity)
                let result = data.withUnsafeBufferPointer { input in
                    buffer.withUnsafeMutableBufferPointer { out in
                        uncompress(out.baseAddress, &size, input.baseAddress, uLong(count))
                    }
                }
                guard result == Z_OK else { throw invalid }
                remaining -= max(count, Int(size))
                return (info, Array(buffer.prefix(Int(size))))
            }
            guard count <= capacity else { throw unsupported }
            remaining -= count
            return (info, Array(data))
        }
    }
}

extension PDFImport {
    private static let special = Array("€�‚ƒ„…†‡ˆ‰Š‹Œ�Ž��‘’“”•–—˜™š›œ�žŸ".unicodeScalars)

    package static func winAnsi(_ string: String) -> [UInt8]? {
        var bytes = [UInt8]()
        for scalar in string.unicodeScalars {
            if let byte = UInt8(exactly: scalar.value), (32...126).contains(byte) || byte >= 160 { bytes.append(byte) }
            else if scalar.value != 65533, let index = special.firstIndex(of: scalar) { bytes.append(UInt8(index + 128)) }
            else { return nil }
        }
        return bytes
    }

    private struct TypeStyle {
        var family: String?
        var bold = false
        var italic = false
        var winAnsi = false
        var width = 1
        var mapping: [Int: String]?
        var size = 0.0
        var leading = 0.0
        var scale = 1.0
        var rise = 0.0
        var spacing = 0.0
        var wordSpacing = 0.0

        mutating func select(_ ref: Object?, size: Double, file: inout File) throws {
            let font = try file.resolve(ref)
            guard let subtype = font["/Subtype"]?.name, ["/Type1", "/TrueType", "/Type0"].contains(subtype),
                  let base = font["/BaseFont"]?.name, size > 0 else { throw unsupported }
            let encoding = try file.resolve(font["/Encoding"] ?? .name("/StandardEncoding"))
            width = subtype == "/Type0" ? 2 : 1
            if width == 2, encoding.name != "/Identity-H" { throw unsupported }
            if let ref = font["/ToUnicode"] {
                mapping = try file.unicode(ref, width: width)
            } else if width == 2 {
                mapping = try file.collection(font)
            } else {
                mapping = nil
                guard encoding.name == "/WinAnsiEncoding" || encoding.name == "/StandardEncoding" else { throw unsupported }
            }
            winAnsi = encoding.name == "/WinAnsiEncoding"
            let name = String(base.dropFirst().split(separator: "+").last ?? "")
            guard !name.isEmpty, mapping != nil || (name != "Symbol" && name != "ZapfDingbats") else { throw unsupported }
            bold = name.lowercased().contains("bold")
            italic = name.lowercased().contains("italic") || name.lowercased().contains("oblique")
            family = name.hasPrefix("Times-") ? "Times New Roman" : name.components(separatedBy: "-").first
            self.size = size
        }

        func decode(_ bytes: [UInt8]) throws -> String {
            var result = ""
            if let mapping {
                guard bytes.count.isMultiple(of: width) else { throw invalid }
                for i in stride(from: 0, to: bytes.count, by: width) {
                    let code = width == 1 ? Int(bytes[i]) : Int(bytes[i]) * 256 + Int(bytes[i + 1])
                    guard let value = mapping[code], !value.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 65533 }) else { throw unsupported }
                    result += value
                }
                return result
            }
            for byte in bytes {
                guard byte >= 32, byte != 127, winAnsi || byte < 127 else { throw unsupported }
                if (128..<160).contains(byte) {
                    let scalar = special[Int(byte) - 128]
                    guard scalar.value != 65533 else { throw unsupported }
                    result.unicodeScalars.append(scalar)
                } else if !winAnsi && byte == 39 { result += "’" }
                else if !winAnsi && byte == 96 { result += "‘" }
                else { result.unicodeScalars.append(Unicode.Scalar(byte)) }
            }
            return result
        }
    }

    private struct State {
        var type = TypeStyle()
        var matrix: CGAffineTransform
        var fill = RGBAColor.black
        var stroke = RGBAColor.black
        var fillChannels = 1
        var strokeChannels = 1
        var width = 1.0
        var style = VectorStrokeStyle(cap: .butt, join: .miter)
        var dash: [Double] = []
        var phase = 0.0
        var shadingClip: [[VectorNode]]?
    }

    private struct Drawing {
        let canvas: CGSize
        var state: State
        var stack: [State] = []
        var layers: [Layer] = []
        var paths: [VectorPath] = []
        var contours: [[VectorNode]] = []
        var nodes: [VectorNode] = []
        var closed = false
        /// Which of `contours` were closed.
        var closes: [Bool] = []
        var pixelBudget = 96_000_000.0
        var operations = 100000
        var dashBudget = 500_000.0
        var textMatrix: CGAffineTransform?
        var line = CGAffineTransform.identity

        mutating func moveText(_ x: Double, _ y: Double) throws {
            guard textMatrix != nil else { throw invalid }
            line = line.translatedBy(x: x, y: y)
            textMatrix = line
        }

        mutating func show(_ parts: [Object]) throws {
            let style = state.type
            guard var cursor = textMatrix, style.size > 0, style.scale > 0 else { throw invalid }
            try flush()
            var string = "", shifts: [Int: Double] = [:], offset = 0.0
            for part in parts {
                if let shift = part.number {
                    guard abs(shift) <= 10000 else { throw unsupported }
                    if string.isEmpty { offset -= shift / 1000 }
                    else { shifts[string.utf16.count - 1, default: 0] -= shift / 1000 }
                } else if case .bytes(let bytes) = part {
                    guard bytes.count <= operations, bytes.count <= 4096 * style.width else { throw unsupported }
                    let decoded = try style.decode(bytes)
                    let cost = max(bytes.count, decoded.utf16.count)
                    guard cost <= operations, string.utf16.count + decoded.utf16.count <= 4096 else { throw unsupported }
                    operations -= cost
                    string += decoded
                } else { throw invalid }
            }
            cursor = cursor.translatedBy(x: offset * style.size * style.scale, y: 0)
            textMatrix = cursor
            guard !string.isEmpty else { return }
            if style.width == 1, style.wordSpacing != 0 {
                for (i, code) in string.utf16.enumerated() where code == 32 {
                    shifts[i, default: 0] += style.wordSpacing / style.size
                }
            }
            let m = cursor.translatedBy(x: 0, y: style.rise).concatenating(state.matrix)
            let sx = hypot(m.a, m.b), sy = hypot(m.c, m.d)
            let size = style.size * sy, stretch = sx * style.scale / sy
            guard (1...2048).contains(size), (0.001...1000).contains(stretch), abs(m.tx) < 1000000, abs(m.ty) < 1000000,
                  m.a * m.d < m.b * m.c, abs(m.a * m.c + m.b * m.d) < sx * sy * 0.00001,
                  abs(style.spacing / style.size) <= 10, shifts.count <= 512, shifts.values.allSatisfy({ abs($0) <= 10 }) else { throw unsupported }
            var runs: [TextRun] = []
            var location = 0
            for character in string {
                let length = character.utf16.count
                if let shift = shifts[location + length - 1] {
                    runs.append(TextRun(location: location, length: length, style: .init(kerning: shift)))
                }
                location += length
            }
            let text = TextContent(string: string, fontName: style.family, isBold: style.bold, isItalic: style.italic,
                                   fontSize: size, color: state.fill, alignment: .leading,
                                   tracking: style.spacing == 0 ? nil : style.spacing / style.size,
                                   usesKerning: false, runs: runs.isEmpty ? nil : runs)
            let layout = TextRenderer.setRuns(for: text)
            guard let start = layout.runs.first?.origin, layout.size.width < CGFloat(Bitmap.maximumDimension),
                  layout.size.height < CGFloat(Bitmap.maximumDimension), layers.count < 512 else { throw unsupported }
            pixelBudget -= layout.size.width * layout.size.height
            guard pixelBudget >= 0 else { throw unsupported }
            let dx = (layout.size.width / 2 - start.x) * stretch, dy = layout.size.height / 2 - start.y
            let center = CGPoint(x: m.tx + (dx * m.a - dy * m.b) / sx, y: m.ty + (dx * m.b + dy * m.a) / sx)
            let placement = LayerTransform(position: center, scaleX: stretch, rotation: atan2(m.b, m.a))
            layers.append(Layer(name: String(string.prefix(64)), image: LayerImage(TextRenderer.render(text)), text: text, transform: placement))
            let advance = TextRenderer.attributedString(for: text).size().width
            textMatrix = cursor.translatedBy(x: advance * style.scale / sy, y: 0)
        }

        mutating func flush() throws {
            guard !paths.isEmpty else { return }
            let bounds = VectorContent(paths: paths).bounds.integral
            guard !bounds.isNull, Bitmap.fits(bounds.integral.size) else { throw unsupported }
            pixelBudget -= bounds.width * bounds.height
            guard pixelBudget >= 0, layers.count < 512 else { throw unsupported }
            layers.append(.vector(paths, name: "PDF \(layers.count + 1)"))
            paths = []
        }

        mutating func finishContour() {
            if nodes.count > 2, nodes.first?.point == nodes.last?.point {
                let end = nodes.removeLast()
                nodes[0].controlIn = end.controlIn
                closed = true
            }
            if nodes.count > 1 {
                contours.append(nodes)
                closes.append(closed)
            }
            nodes = []
            closed = false
        }

        /// Outlines covering all `outlines` wind round, for filling the
        /// even-odd way as layers do. Nil when that fills them the same as it is.
        private static func solidOutlines(_ outlines: [[VectorNode]]) -> [[VectorNode]]? {
            guard outlines.count > 1 || outlines[0].count > 3 else { return nil }
            let path = VectorPath(nodes: outlines[0], isClosed: true, extraContours: Array(outlines.dropFirst()), strokeWidth: 0).cgPath
            let solid = path.normalized(using: .winding)
            let missing = solid.subtracting(path.normalized(using: .evenOdd), using: .evenOdd).boundingBoxOfPath
            guard !missing.isNull, missing.width > 0.01, missing.height > 0.01 else { return nil }
            let result = VectorBoolean.contours(of: solid)
            return result.isEmpty ? nil : result
        }

        mutating func paint(_ op: String) throws {
            finishContour()
            defer { contours = []; closes = [] }
            guard op != "n", !contours.isEmpty else { return }
            if ["s", "b", "b*"].contains(op) { closes[closes.count - 1] = true }
            var fills = !["s", "S"].contains(op)
            let strokes = !["f", "F", "f*"].contains(op)
            let scale = hypot(state.matrix.a, state.matrix.b)
            let width = state.width * scale
            guard width.isFinite, (0...8192).contains(width), paths.count + contours.count < 10000 else { throw unsupported }
            var style = state.style
            if strokes, !state.dash.isEmpty {
                let lengths = state.dash.map { $0 * scale }
                guard style.setDash(lengths, phase: state.phase * scale, width: width) else { throw unsupported }
                var distance = 0.0
                for contour in contours {
                    var last = contour[0].point
                    for node in contour {
                        for p in [node.controlIn, node.point, node.controlOut].compactMap({ $0 }) {
                            distance += hypot(p.x - last.x, p.y - last.y)
                            last = p
                        }
                    }
                    distance += hypot(contour[0].point.x - last.x, contour[0].point.y - last.y)
                }
                dashBudget -= distance * Double(lengths.count) / lengths.reduce(0, +)
                guard dashBudget >= 0 else { throw unsupported }
            }
            func path(_ outlines: [[VectorNode]], isClosed: Bool, fills: Bool, strokes: Bool) -> VectorPath {
                VectorPath(nodes: outlines[0], isClosed: isClosed,
                           extraContours: outlines.count > 1 ? Array(outlines.dropFirst()) : nil,
                           fill: fills ? state.fill : nil, stroke: strokes ? state.stroke : nil,
                           strokeWidth: strokes ? max(width, 0.1) : 0, strokeStyle: strokes ? style : nil)
            }
            if ["f", "F", "B", "b"].contains(op), let solid = Self.solidOutlines(contours) {
                paths.append(path(solid, isClosed: true, fills: true, strokes: false))
                guard strokes else { return }
                fills = false
            }
            guard strokes, closes.contains(false) else {
                paths.append(path(contours, isClosed: true, fills: fills, strokes: strokes))
                return
            }
            // A path's further outlines are always closed, so open ones are paths of their own.
            if fills { paths.append(path(contours, isClosed: true, fills: true, strokes: false)) }
            for (contour, isClosed) in zip(contours, closes) {
                paths.append(path([contour], isClosed: isClosed, fills: false, strokes: true))
            }
        }

        mutating func shade(_ reference: Object, file: inout File) throws {
            let shading = try file.resolve(reference)
            guard let kind = shading["/ShadingType"]?.integer, kind == 2 || kind == 3,
                  shading["/BBox"] == nil, shading["/Background"] == nil, paths.count < 10000 else { throw unsupported }
            func numbers(_ value: Object?, _ count: Int) throws -> [Double] {
                let array = try file.resolve(value).items
                let values = array.compactMap(\.number)
                guard array.count == count, values.count == count, values.allSatisfy({ abs($0) <= 1_000_000 }) else { throw invalid }
                return values
            }
            let extend = try file.resolve(shading["/Extend"]).items
            guard extend.count == 2, extend.allSatisfy({ $0.name == "true" }) else { throw unsupported }
            if let domain = shading["/Domain"], try numbers(domain, 2) != [0, 1] { throw unsupported }
            let coords = try numbers(shading["/Coords"], kind == 2 ? 4 : 6)
            let transform = state.matrix
            let start = CGPoint(x: coords[0], y: coords[1]).applying(transform)
            let end: CGPoint
            if kind == 2 {
                end = CGPoint(x: coords[2], y: coords[3]).applying(transform)
            } else {
                guard coords[2] == 0, coords[5] > 0, coords[0] == coords[3], coords[1] == coords[4],
                      abs(hypot(transform.a, transform.b) - hypot(transform.c, transform.d)) < 0.0001,
                      abs(transform.a * transform.c + transform.b * transform.d) < 0.0001 else { throw unsupported }
                end = CGPoint(x: coords[0] + coords[5], y: coords[1]).applying(transform)
            }
            guard hypot(end.x - start.x, end.y - start.y) > 0.0001 else { throw invalid }
            let space = try file.resolve(shading["/ColorSpace"])
            var profile: RGBMatrixProfile?
            if space.name != "/DeviceRGB" {
                guard space.items.count == 2, space.items[0].name == "/ICCBased" else { throw unsupported }
                let (info, bytes) = try file.stream(space.items[1], limit: 1024 * 1024)
                guard info["/N"]?.integer == 3, let rgb = RGBMatrixProfile(Data(bytes)) else { throw unsupported }
                profile = rgb
            }
            func stop(_ t: Double, _ c: SIMD3<Double>) -> PaintGradient.Stop {
                return .init(location: t, color: RGBAColor(red: c.x, green: c.y, blue: c.z, alpha: state.fill.alpha))
            }
            func ramp(_ source: [SIMD3<Double>], start: Double, end: Double) throws -> [PaintGradient.Stop] {
                let samples = profile.map { source.map($0.srgb) } ?? source
                let count = samples.count
                // Reduce sampled ramps to editable stops within two byte levels.
                var indices = [0, count - 1], spans = [(0, count - 1)]
                while let (a, b) = spans.popLast() {
                    var error = 2.0 / 255, split = a
                    let step = (samples[b] - samples[a]) / Double(b - a)
                    for i in (a + 1)..<b {
                        let delta = samples[i] - samples[a] - step * Double(i - a)
                        let distance = max(abs(delta.x), abs(delta.y), abs(delta.z))
                        if distance > error { error = distance; split = i }
                    }
                    if split != a {
                        guard indices.count < 128 else { throw unsupported }
                        indices.append(split)
                        spans += [(a, split), (split, b)]
                    }
                }
                return indices.sorted().map { index in
                    let t = index == count - 1 ? end : start + (end - start) * Double(index) / Double(count - 1)
                    return stop(t, samples[index])
                }
            }
            let function = try file.resolve(shading["/Function"])
            var stops: [PaintGradient.Stop] = []
            guard try numbers(function["/Domain"], 2) == [0, 1] else { throw unsupported }
            if function["/FunctionType"]?.integer == 0 {
                guard let ref = shading["/Function"], let count = function["/Size"]?.items.first?.integer,
                      function["/Size"]?.items.count == 1, (2...8192).contains(count),
                      function["/BitsPerSample"]?.integer == 8, (function["/Order"]?.integer ?? 1) == 1,
                      try numbers(function["/Range"], 6) == [0, 1, 0, 1, 0, 1],
                      function["/Encode"] == nil, function["/Decode"] == nil else { throw unsupported }
                let (_, bytes) = try file.stream(ref, limit: count * 3)
                guard bytes.count == count * 3 else { throw invalid }
                let samples = (0..<count).map { i in
                    SIMD3(Double(bytes[i * 3]), Double(bytes[i * 3 + 1]), Double(bytes[i * 3 + 2])) / 255
                }
                stops = try ramp(samples, start: 0, end: 1)
            } else {
                var segments = [function], bounds = [0.0, 1.0]
                if function["/FunctionType"]?.integer == 3 {
                    let refs = try file.resolve(function["/Functions"]).items
                    guard (1...127).contains(refs.count) else { throw unsupported }
                    let encode = try numbers(function["/Encode"], refs.count * 2)
                    guard encode.indices.allSatisfy({ encode[$0] == Double($0 % 2) }) else { throw unsupported }
                    bounds = [0] + (try numbers(function["/Bounds"], refs.count - 1)) + [1]
                    segments = try refs.map { try file.resolve($0) }
                }
                for (i, segment) in segments.enumerated() {
                    guard segment["/FunctionType"]?.integer == 2, segment["/N"]?.number == 1,
                          try numbers(segment["/Domain"], 2) == [0, 1], bounds[i] < bounds[i + 1] else { throw unsupported }
                    let a = try numbers(segment["/C0"], 3), b = try numbers(segment["/C1"], 3)
                    guard (a + b).allSatisfy({ (0...1).contains($0) }) else { throw unsupported }
                    let left = SIMD3(a), right = SIMD3(b)
                    var samples = [left, right]
                    if profile != nil {
                        let step = (right - left) / 256
                        samples = [left] + (1..<256).map { left + step * Double($0) } + [right]
                    }
                    let section = try ramp(samples, start: bounds[i], end: bounds[i + 1])
                    if let last = stops.last, last.color != section[0].color { throw unsupported }
                    if i == 0 { stops.append(section[0]) }
                    stops += section.dropFirst()
                    guard stops.count <= 128 else { throw unsupported }
                }
            }
            let corners = [CGPoint.zero, CGPoint(x: canvas.width, y: 0), CGPoint(x: canvas.width, y: canvas.height), CGPoint(x: 0, y: canvas.height)]
            let clip = state.shadingClip ?? [corners.map { VectorNode(point: $0) }]
            var path = VectorPath(nodes: clip[0], isClosed: true, extraContours: clip.count > 1 ? Array(clip.dropFirst()) : nil,
                                  fill: stops[0].color, fillGradient: PaintGradient(kind: kind == 2 ? .linear : .radial, stops: stops),
                                  gradientAngle: atan2(start.y - end.y, end.x - start.x) * 180 / .pi, stroke: nil, strokeWidth: 0)
            let box = path.cgPath.boundingBoxOfPath
            guard box.width > 0, box.height > 0 else { throw unsupported }
            func relative(_ p: CGPoint) -> CGPoint {
                CGPoint(x: (p.x - box.minX) / box.width, y: (p.y - box.minY) / box.height)
            }
            let original = path.gradientLine
            if hypot(start.x - original.start.x, start.y - original.start.y) > 0.0001 ||
                hypot(end.x - original.end.x, end.y - original.end.y) > 0.0001 {
                path.gradientPlacement = .init(start: relative(start), end: relative(end))
            }
            paths.append(path)
        }

        mutating func place(_ ref: Object, resources: Object, file: inout File, depth: Int) throws {
            let header = try file.resolve(ref)
            if header["/Subtype"]?.name == "/Form" {
                guard textMatrix == nil, depth < 8, nodes.isEmpty, contours.isEmpty else { throw unsupported }
                let (form, commands) = try file.stream(ref, limit: 8 * 1024 * 1024)
                let nested = try file.resolve(form["/Resources"] ?? resources)
                let saved = state, prior = stack
                stack = []
                if let matrix = form["/Matrix"] {
                    let v = matrix.items.compactMap(\.number)
                    guard v.count == 6, v.allSatisfy({ abs($0) <= 10000 }) else { throw unsupported }
                    state.matrix = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5]).concatenating(saved.matrix)
                }
                try read(commands, resources: nested, file: &file, depth: depth + 1)
                guard textMatrix == nil, stack.isEmpty, nodes.isEmpty, contours.isEmpty else { throw invalid }
                state = saved
                stack = prior
                return
            }
            guard let width = header["/Width"]?.number, let height = header["/Height"]?.number,
                  Bitmap.fits(CGSize(width: width, height: height)) else { throw unsupported }
            try flush()
            let (info, rgb) = try file.stream(ref, limit: 3 * Int(width) * Int(height))
            guard info["/Subtype"]?.name == "/Image", info["/ColorSpace"]?.name == "/DeviceRGB",
                  info["/BitsPerComponent"]?.number == 8, info["/Decode"] == nil, info["/Mask"] == nil,
                  let w = Int(exactly: width), let h = Int(exactly: height), rgb.count == w * h * 3 else { throw unsupported }
            let t = state.matrix
            guard t.b == 0, t.c == 0, t.a > 0, t.d < 0 else { throw unsupported }
            pixelBudget -= width * height
            guard pixelBudget >= 0, layers.count < 512 else { throw unsupported }
            var alpha: [UInt8]?
            if let mask = info["/SMask"] {
                let (gray, bytes) = try file.stream(mask, limit: w * h)
                guard bytes.count == w * h, gray["/ColorSpace"]?.name == "/DeviceGray",
                      gray["/Width"]?.number == width, gray["/Height"]?.number == height,
                      gray["/BitsPerComponent"]?.number == 8, gray["/Decode"] == nil else { throw unsupported }
                alpha = bytes
            }
            var rgba = [UInt8](repeating: 0, count: w * h * 4)
            for i in 0..<(w * h) {
                let a = alpha?[i] ?? 255
                for c in 0..<3 { rgba[4 * i + c] = UInt8((Int(rgb[3 * i + c]) * Int(a) + 127) / 255) }
                rgba[4 * i + 3] = a
            }
            guard let image = PixelBuffer(width: w, height: h, bytes: rgba).makeImage() else { throw invalid }
            let position = CGPoint(x: t.tx + t.a / 2, y: t.ty + t.d / 2)
            var imageLayer = Layer(name: String(localized: "Layer.DefaultName.Image"), image: LayerImage(image),
                                transform: LayerTransform(position: position, scaleX: t.a / width, scaleY: -t.d / height))
            imageLayer.opacity = state.fill.alpha
            layers.append(imageLayer)
        }

        mutating func read(_ data: [UInt8], resources: Object, file: inout File, depth: Int = 0) throws {
            let fonts = try file.resolve(resources["/Font"] ?? .dictionary([:]))
            let shadings = try file.resolve(resources["/Shading"] ?? .dictionary([:]))
            let images = try file.resolve(resources["/XObject"] ?? .dictionary([:]))
            let spaces = try file.resolve(resources["/ColorSpace"] ?? .dictionary([:]))
            let graphics = try file.resolve(resources["/ExtGState"] ?? .dictionary([:]))
            var scanner = Scanner(bytes: data)
            var args: [Double] = []
            var resource: String?
            var words: [Object]?
            var array = false
            while true {
                scanner.space()
                guard scanner.index < data.count else { break }
                if data[scanner.index] == 40 || data[scanner.index] == 60 {
                    guard textMatrix != nil, words == nil else { throw invalid }
                    words = [.bytes(try scanner.string())]
                    continue
                }
                let op = try scanner.token()
                if op == "[" {
                    if textMatrix == nil {
                        guard args.isEmpty, resource == nil, words == nil else { throw invalid }
                        var lengths: [Double] = []
                        while true {
                            let token = try scanner.token()
                            if token == "]" { break }
                            guard let n = Double(token), (0...1_000_000).contains(n), lengths.count < 64 else { throw invalid }
                            lengths.append(n)
                        }
                        guard let phase = Double(try scanner.token()), (0...1_000_000).contains(phase),
                              lengths.isEmpty || lengths.contains(where: { $0 > 0 }),
                              try scanner.token() == "d", operations > 0 else { throw invalid }
                        state.dash = lengths
                        state.phase = phase
                        operations -= 1
                        continue
                    }
                    guard words == nil else { throw invalid }
                    var parts: [Object] = []
                    while true {
                        scanner.space()
                        guard scanner.index < data.count, parts.count < 2048 else { throw invalid }
                        let byte = data[scanner.index]
                        if byte == 93 { scanner.index += 1; break }
                        if byte == 40 || byte == 60 { parts.append(.bytes(try scanner.string())) }
                        else if let n = Double(try scanner.token()) { parts.append(.number(n)) }
                        else { throw invalid }
                    }
                    words = parts
                    array = true
                    continue
                }
                if words != nil {
                    guard array ? op == "TJ" : ["Tj", "'", "\""].contains(op) else { throw invalid }
                }
                if let n = Double(op) {
                    guard n.isFinite, abs(n) <= 1000000, args.count < 16 else { throw unsupported }
                    args.append(n)
                    continue
                }
                if op.hasPrefix("/") { resource = op; continue }
                guard operations > 0 else { throw unsupported }
                operations -= 1
                let t = state.matrix
                func point(_ x: Double, _ y: Double) throws -> CGPoint {
                    let p = CGPoint(x: x, y: y).applying(t)
                    guard abs(p.x) < 1000000, abs(p.y) < 1000000 else { throw unsupported }
                    return p
                }
                if state.shadingClip != nil, !["sh", "q", "Q", "gs", "cm", "ri", "n"].contains(op) { throw unsupported }
                switch (op, args.count) {
                case ("sh", 0):
                    guard let resource, let ref = shadings[resource], nodes.isEmpty, contours.isEmpty else { throw invalid }
                    try shade(ref, file: &file)
                case ("BT", 0):
                    guard textMatrix == nil else { throw invalid }
                    line = .identity
                    textMatrix = line
                case ("ET", 0):
                    guard textMatrix != nil else { throw invalid }
                    textMatrix = nil
                case ("Tf", 1):
                    guard let resource else { throw invalid }
                    try state.type.select(fonts[resource], size: args[0], file: &file)
                case ("Tm", 6):
                    guard textMatrix != nil else { throw invalid }
                    line = CGAffineTransform(a: args[0], b: args[1], c: args[2], d: args[3], tx: args[4], ty: args[5])
                    textMatrix = line
                case ("TD", 2), ("Td", 2):
                    if op == "TD" { state.type.leading = -args[1] }
                    try moveText(args[0], args[1])
                case ("TL", 1): state.type.leading = args[0]
                case ("T*", 0): try moveText(0, -state.type.leading)
                case ("Ts", 1): state.type.rise = args[0]
                case ("Tz", 1): state.type.scale = args[0] / 100
                case ("Tc", 1): state.type.spacing = args[0]
                case ("Tw", 1): state.type.wordSpacing = args[0]
                case ("Tr", 1) where args[0] == 0: break
                case ("Tj", 0), ("TJ", 0), ("'", 0), ("\"", 2):
                    guard let parts = words else { throw invalid }
                    if op == "\"" { state.type.wordSpacing = args[0]; state.type.spacing = args[1] }
                    if op == "'" || op == "\"" { try moveText(0, -state.type.leading) }
                    try show(parts)
                    words = nil
                    array = false
                case ("q", 0):
                    guard stack.count < 64 else { throw unsupported }
                    stack.append(state)
                case ("Q", 0):
                    guard let saved = stack.popLast() else { throw invalid }
                    state = saved
                case ("cm", 6):
                    let m = CGAffineTransform(a: args[0], b: args[1], c: args[2], d: args[3], tx: args[4], ty: args[5]).concatenating(t)
                    guard [m.a, m.b, m.c, m.d, m.tx, m.ty].allSatisfy({ abs($0) <= 1000000 }) else { throw unsupported }
                    state.matrix = m
                case ("m", 2):
                    finishContour()
                    nodes = [VectorNode(point: try point(args[0], args[1]))]
                case ("l", 2):
                    guard !nodes.isEmpty else { throw invalid }
                    nodes.append(VectorNode(point: try point(args[0], args[1])))
                case ("c", 6), ("v", 4), ("y", 4):
                    guard let last = nodes.last else { throw invalid }
                    let end = try point(args[args.count - 2], args[args.count - 1])
                    let start = op == "v" ? last.point : try point(args[0], args[1])
                    let control = op == "y" ? end : try point(args[args.count - 4], args[args.count - 3])
                    nodes[nodes.count - 1].controlOut = start
                    nodes.append(VectorNode(point: end, controlIn: control))
                case ("re", 4):
                    finishContour()
                    let x = args[0], y = args[1], right = x + args[2], top = y + args[3]
                    nodes = try [point(x, y), point(right, y), point(right, top), point(x, top)].map { VectorNode(point: $0) }
                    closed = true
                case ("W", 0), ("W*", 0):
                    if contours.isEmpty, nodes.count == 4, closed, nodes.allSatisfy({ $0.controlIn == nil && $0.controlOut == nil }),
                          nodes[0].point.y == nodes[1].point.y, nodes[1].point.x == nodes[2].point.x,
                          nodes[2].point.y == nodes[3].point.y, nodes[3].point.x == nodes[0].point.x,
                          min(nodes[0].point.x, nodes[2].point.x) <= 0, max(nodes[0].point.x, nodes[2].point.x) >= canvas.width,
                          min(nodes[0].point.y, nodes[2].point.y) <= 0, max(nodes[0].point.y, nodes[2].point.y) >= canvas.height { break }
                    guard try scanner.token() == "n" else { throw unsupported }
                    finishContour()
                    guard !contours.isEmpty, op == "W*" || contours.count == 1 else { throw unsupported }
                    state.shadingClip = contours
                    contours = []
                    closes = []
                case ("h", 0): closed = true
                case (_, 0) where ["S", "s", "f", "F", "f*", "B", "B*", "b", "b*", "n"].contains(op): try paint(op)
                case ("w", 1): state.width = args[0]
                case ("J", 1): state.style.cap = args[0] == 0 ? .butt : args[0] == 1 ? .round : .square
                case ("j", 1): state.style.join = args[0] == 0 ? .miter : args[0] == 1 ? .round : .bevel
                case ("M", 1), ("i", 1), ("ri", 0), ("BMC", 0), ("EMC", 0): break
                case ("gs", 0):
                    guard let resource else { throw invalid }
                    let entry = try file.resolve(graphics[resource])
                    guard (entry["/BM"]?.name ?? "/Normal") == "/Normal",
                          entry["/SMask"] == nil || entry["/SMask"]?.name == "/None" else { throw unsupported }
                    if let fill = entry["/ca"] {
                        guard let alpha = fill.number, (0...1).contains(alpha) else { throw invalid }
                        state.fill.alpha = alpha
                    }
                    if let stroke = entry["/CA"] {
                        guard let alpha = stroke.number, (0...1).contains(alpha) else { throw invalid }
                        state.stroke.alpha = alpha
                    }
                case ("cs", 0), ("CS", 0):
                    guard let resource else { throw invalid }
                    let space = try file.resolve(spaces[resource] ?? .name(resource))
                    let channels: Int
                    switch space.name {
                    case "/DeviceRGB": channels = 3
                    case "/DeviceGray": channels = 1
                    case "/DeviceCMYK": channels = 4
                    default:
                        guard space.items.count == 2, space.items[0].name == "/ICCBased",
                              let value = try file.resolve(space.items[1])["/N"]?.number, [1.0, 3.0, 4.0].contains(value) else { throw unsupported }
                        channels = Int(value)
                    }
                    if op == "cs" { state.fillChannels = channels } else { state.strokeChannels = channels }
                case ("rg", 3), ("RG", 3), ("g", 1), ("G", 1), ("k", 4), ("K", 4),
                     ("sc", _), ("SC", _), ("scn", _), ("SCN", _):
                    if op.lowercased().hasPrefix("sc") {
                        guard resource == nil, args.count == (op == op.lowercased() ? state.fillChannels : state.strokeChannels) else { throw unsupported }
                    }
                    let v = args.map { min(1, max(0, $0)) }
                    let color: RGBAColor
                    if v.count == 4 {
                        let black = 1 - v[3]
                        color = RGBAColor(red: (1 - v[0]) * black, green: (1 - v[1]) * black, blue: (1 - v[2]) * black)
                    } else {
                        color = RGBAColor(red: v[0], green: v.count == 1 ? v[0] : v[1], blue: v.last!)
                    }
                    if op == op.lowercased() { state.fill = color.withAlpha(state.fill.alpha) }
                    else { state.stroke = color.withAlpha(state.stroke.alpha) }
                case ("Do", 0):
                    guard let resource, let ref = images[resource] else { throw unsupported }
                    try place(ref, resources: resources, file: &file, depth: depth)
                default: throw unsupported
                }
                args.removeAll(keepingCapacity: true)
                resource = nil
            }
            guard args.isEmpty, words == nil else { throw invalid }
        }
    }
}
