import Foundation

package struct PXDText {
    private typealias Object = [String: Any]
    static let key = "text-stringData"
    private static let container = "versionSpecifiContainer"
    private static let stringData = "stringNSCodingData"
    let content: TextContent

    private struct Archive {
        var root: Object
        var fields: Object
        let binary: Data
        var objects: [Any]
        var index: Int

        init?(_ info: PXDFormat.Info) {
            // Read only property-list values. Never instantiate classes named in a document.
            guard let bytes = info[key], bytes.count <= 4_000_000,
                  let root = try? JSONSerialization.jsonObject(with: Data(bytes)) as? Object,
                  root["version"] as? Int == 1, let fields = root[container] as? Object,
                  let encoded = fields[stringData] as? String, let data = Data(base64Encoded: encoded),
                  data.starts(with: "bplist00".utf8),
                  let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? Object,
                  plist["$archiver"] as? String == "NSKeyedArchiver",
                  let objects = plist["$objects"] as? [Any], (3...4096).contains(objects.count),
                  let attributed = objects[1] as? Object, attributed["NSString"] != nil,
                  attributed["NSAttributeInfo"] == nil else { return nil }
            let indexes = objects.indices.filter { (objects[$0] as? Object)?["NS.string"] is String }
            guard indexes.count == 1 else { return nil }
            self.root = root
            self.fields = fields
            binary = data
            self.objects = objects
            index = indexes[0]
        }

        // Portable Foundation reads archived UIDs but cannot serialize them again.
        private static func replacingString(_ original: String, with text: String, in bytes: [UInt8]) -> Data? {
            let trailer = bytes.count - 32
            guard trailer > 8 else { return nil }
            func number(_ start: Int, _ width: Int) -> Int? {
                guard start >= 0, (1...8).contains(width), start <= bytes.count - width else { return nil }
                let n = bytes[start..<(start + width)].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
                return Int(exactly: n)
            }
            let width = Int(bytes[trailer + 6])
            guard (1...8).contains(width), let count = number(trailer + 8, 8), (1...65536).contains(count),
                  let table = number(trailer + 24, 8), table == trailer - count * width, table > 8 else { return nil }
            var offsets: [Int] = []
            var match: Range<Int>?
            let utf16: [UInt8] = original.utf16.flatMap { [UInt8($0 >> 8), UInt8(truncatingIfNeeded: $0)] }
            let utf8 = Array(original.utf8)
            for i in 0..<count {
                guard let offset = number(table + width * i, width), (8..<table).contains(offset) else { return nil }
                offsets.append(offset)
                let type = bytes[offset] >> 4
                guard type == 5 || type == 6 else { continue }
                var length = Int(bytes[offset] & 15), start = offset + 1
                if length == 15 {
                    guard start < table, (0x10...0x13).contains(bytes[start]) else { return nil }
                    let size = 1 << Int(bytes[start] & 15)
                    guard let n = number(start + 1, size) else { return nil }
                    length = n
                    start += 1 + size
                }
                let expected = type == 5 ? utf8 : utf16
                guard length == (type == 5 ? utf8.count : utf16.count / 2), start <= table - expected.count,
                      bytes[start..<(start + expected.count)].elementsEqual(expected) else { continue }
                guard match == nil else { return nil }
                match = offset..<(start + expected.count)
            }
            guard let match else { return nil }
            func big(_ n: Int, _ width: Int) -> [UInt8] {
                (0..<width).reversed().map { UInt8(truncatingIfNeeded: UInt64(n) >> ($0 * 8)) }
            }
            let encoded: [UInt8] = text.utf16.flatMap { [UInt8($0 >> 8), UInt8(truncatingIfNeeded: $0)] }
            let replacement = [UInt8(0x6f), 0x12] + big(encoded.count / 2, 4) + encoded
            let delta = replacement.count - match.count
            var output = Data(bytes[..<match.lowerBound])
            output.append(contentsOf: replacement)
            output.append(contentsOf: bytes[match.upperBound..<table])
            let newTable = output.count
            for offset in offsets {
                guard !match.contains(offset) || offset == match.lowerBound else { return nil }
                output.append(contentsOf: big(offset >= match.upperBound ? offset + delta : offset, 4))
            }
            output.append(contentsOf: bytes[trailer..<(trailer + 6)])
            output.append(4)
            output.append(contentsOf: bytes[(trailer + 7)..<(trailer + 24)])
            output.append(contentsOf: big(newTable, 8))
            return output
        }

        mutating func updated(_ string: String) throws -> [UInt8] {
            guard let original = (objects[index] as? Object)?["NS.string"] as? String,
                  let bytes = Self.replacingString(original, with: string, in: Array(binary)) else {
                throw PXDWriter.Failure.notPixelmator
            }
            fields[stringData] = bytes.base64EncodedString()
            root[container] = fields
            return Array(try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys]))
        }
    }

    init?(_ info: PXDFormat.Info) {
        guard info["text-pathData"] == nil, (info["text-layerType"].flatMap(PXDFormat.Value.percent) ?? 0) == 0,
              let archive = Archive(info),
              let string = (archive.objects[archive.index] as? Object)?["NS.string"] as? String,
              string.utf16.count <= 32768 else { return nil }
        let objects = archive.objects
        let fonts = objects.indices.filter { (objects[$0] as? Object)?["NSSize"] is Double }
        guard fonts.count <= 1 else { return nil }
        var font: String?
        var size = 16.0
        if let i = fonts.first, let data = objects[i] as? Object, let points = data["NSSize"] as? Double {
            size = points
            if data["NSName"] != nil, i + 1 < objects.count { font = objects[i + 1] as? String }
        }
        size *= info.backingScale
        guard (1...2048).contains(size) else { return nil }
        var color = RGBAColor.black
        for case let entry as Object in objects {
            guard let rgb = entry["NSRGB"] as? Data else { continue }
            let bytes = entry["NSComponents"] as? Data ?? rgb
            let parts = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self).split(separator: " ").compactMap { Double($0) }
            if (3...4).contains(parts.count), parts.allSatisfy({ abs($0) <= 16 }) {
                color = RGBAColor(red: parts[0], green: parts[1], blue: parts[2], alpha: parts.count == 4 ? parts[3] : 1)
            }
            break
        }
        let face = font?.lowercased() ?? ""
        content = TextContent(string: string, fontName: font?.components(separatedBy: "-").first,
                              isBold: face.contains("bold"), isItalic: face.contains("italic") || face.contains("oblique"),
                              fontSize: size, color: color, alignment: .leading)
    }

    func supports(_ layer: Layer) -> Bool {
        guard var text = layer.text, text.string.utf16.count <= 32768, !layer.hasActiveFilters, !layer.isStyled,
              layer.transform.scaleX > 0, layer.transform.scaleY > 0 else { return false }
        text.string = content.string
        return text == content
    }

    func updated(_ string: String, info: PXDFormat.Info) throws -> [UInt8]? {
        guard string != content.string else { return nil }
        guard var archive = Archive(info) else { throw PXDWriter.Failure.notPixelmator }
        return try archive.updated(string)
    }
}
