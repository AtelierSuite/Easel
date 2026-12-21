import Foundation

package struct PXDText {
    private typealias Object = [String: Any]
    static let key = "text-stringData"
    private static let container = "versionSpecifiContainer"
    private static let stringData = "stringNSCodingData"
    let content: TextContent
    private let styles: [Style]
    private let slots: [Int]
    private let backing: Double

    private struct Archive {
        var root: Object
        var fields: Object
        var graph: PXDKeyedArchive
        let stringID: Int
        let string: String
        let attributes: Int?
        let ranges: Int?

        init?(_ info: PXDFormat.Info) {
            guard let bytes = info[key], bytes.count <= 4_000_000,
                  let root = try? JSONSerialization.jsonObject(with: Data(bytes)) as? Object,
                  root["version"] as? Int == 1, let fields = root[container] as? Object,
                  let encoded = fields[stringData] as? String, let data = Data(base64Encoded: encoded),
                  let graph = PXDKeyedArchive(data), let id = graph.reference(1, "NSString"),
                  let text = (graph.objects[id] as? Object)?["NS.string"] as? String ?? graph.objects[id] as? String,
                  text.utf16.count <= 32768 else { return nil }
            self.root = root
            self.fields = fields
            self.graph = graph
            stringID = id
            string = text
            attributes = graph.reference(1, "NSAttributes")
            ranges = graph.reference(1, "NSAttributeInfo")
        }

        func readStyles(backing: Double) -> ([Style], [Int])? {
            let count = string.utf16.count
            guard let ranges else {
                guard let style = Style(graph, attributes, backing) else { return nil }
                return ([style], Array(repeating: 0, count: count))
            }
            guard let attributes, let ids = graph.references(attributes, "NS.objects"),
                  (1...512).contains(ids.count),
                  let data = (graph.objects[ranges] as? Object)?["NS.data"] as? Data ?? graph.objects[ranges] as? Data,
                  data.count <= 65536 else { return nil }
            let styles = ids.compactMap { Style(graph, $0, backing) }
            guard styles.count == ids.count else { return nil }
            var position = data.startIndex
            func next() -> Int? {
                var value = 0
                for shift in [0, 7, 14] {
                    guard position < data.endIndex else { return nil }
                    let byte = data[position]
                    position += 1
                    value |= Int(byte & 127) << shift
                    if byte < 128 { return value }
                }
                return nil
            }
            var slots: [Int] = []
            let units = Array(string.utf16)
            while position < data.endIndex {
                guard let length = next(), length > 0, length <= count - slots.count,
                      let slot = next(), styles.indices.contains(slot) else { return nil }
                slots += repeatElement(slot, count: length)
                if slots.count < count, (0xdc00...0xdfff).contains(units[slots.count]) { return nil }
            }
            guard slots.count == count else { return nil }
            return (styles, slots)
        }

        mutating func encoded() throws -> [UInt8] {
            fields[stringData] = try graph.encoded().base64EncodedString()
            root[container] = fields
            let data = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
            guard data.count <= 4_000_000 else { throw PXDWriter.Failure.notPixelmator }
            return Array(data)
        }
    }

    private struct Face: Hashable {
        var family: String?
        var bold = false
        var italic = false
        var size = 16.0
        var color = RGBAColor.black

        var name: String? {
            guard let family, !family.isEmpty else { return nil }
            let base = family == "Times New Roman" ? "TimesNewRomanPS" : family.replacingOccurrences(of: " ", with: "")
            var style = bold ? "Bold" : ""
            if italic { style += ["Helvetica", "Courier"].contains(base) ? "Oblique" : "Italic" }
            if base == "Arial" || base == "TimesNewRomanPS" { return base + (style.isEmpty ? "" : "-" + style) + "MT" }
            return style.isEmpty ? base : base + "-" + style
        }

        func difference(from base: Face) -> TextRun.Style {
            var style = TextRun.Style()
            if family != base.family { style.fontName = family }
            if bold != base.bold { style.isBold = bold }
            if italic != base.italic { style.isItalic = italic }
            if size != base.size { style.sizeScale = size / base.size }
            if color != base.color { style.color = color }
            return style
        }
    }

    private struct Style {
        let id: Int?
        var face = Face()
        var values: [Int] = []
        var fontIndex: Int?
        var colorIndex: Int?
        var nameID: Int?

        init?(_ graph: PXDKeyedArchive, _ id: Int?, _ backing: Double) {
            self.id = id
            face.size *= backing
            guard let id else { return }
            guard let keys = graph.references(id, "NS.keys"), let ids = graph.references(id, "NS.objects"),
                  keys.count == ids.count, ids.count <= 128 else { return nil }
            values = ids
            for i in keys.indices {
                let entry = graph.objects[ids[i]] as? Object
                switch graph.objects[keys[i]] as? String {
                case "NSFont":
                    guard let size = entry?["NSSize"] as? Double, (1...2048).contains(size * backing),
                          let ref = graph.reference(ids[i], "NSName"), let font = graph.objects[ref] as? String,
                          !font.isEmpty, font.utf8.count <= 512 else { return nil }
                    fontIndex = i
                    nameID = ref
                    let family = font.components(separatedBy: "-").first
                    if family == "ArialMT" { face.family = "Arial" }
                    else if family == "TimesNewRomanPS" || family == "TimesNewRomanPSMT" { face.family = "Times New Roman" }
                    else { face.family = family }
                    face.bold = font.lowercased().contains("bold")
                    face.italic = font.lowercased().contains("italic") || font.lowercased().contains("oblique")
                    face.size = size * backing
                case "NSColor":
                    guard let rgb = entry?["NSRGB"] as? Data else { continue }
                    let bytes = entry?["NSComponents"] as? Data ?? rgb
                    let parts = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self).split(separator: " ").compactMap { Double($0) }
                    guard (3...4).contains(parts.count), parts.allSatisfy({ abs($0) <= 16 }) else { return nil }
                    colorIndex = i
                    face.color = RGBAColor(red: parts[0], green: parts[1], blue: parts[2], alpha: parts.count == 4 ? parts[3] : 1)
                default: break
                }
            }
        }

        func writing(_ new: Face, to graph: inout PXDKeyedArchive, backing: Double) throws -> Int {
            guard let id else { throw PXDWriter.Failure.notPixelmator }
            if new == face { return id }
            let result = try graph.copy(id)
            var refs = values
            if let i = fontIndex, new.size != face.size || new.name != face.name {
                let font = try graph.copy(values[i])
                if new.size != face.size { try graph.real(new.size / backing, at: font, key: "NSSize") }
                if new.name != face.name, let nameID, let name = new.name {
                    let copy = try graph.copy(nameID)
                    try graph.string(name, at: copy)
                    try graph.link(copy, at: font, key: "NSName")
                }
                refs[i] = font
            }
            if let i = colorIndex, face.color != new.color {
                let color = try graph.copy(values[i])
                let c = new.color
                let bytes = Data([c.red, c.green, c.blue, c.alpha].map { String($0) }.joined(separator: " ").utf8)
                try graph.data(bytes + Data([0]), at: color, key: "NSRGB")
                if (graph.objects[values[i]] as? Object)?["NSComponents"] != nil {
                    try graph.data(bytes, at: color, key: "NSComponents")
                }
                refs[i] = color
            }
            try graph.links(refs, at: result, key: "NS.objects")
            return result
        }
    }

    init?(_ info: PXDFormat.Info) {
        guard info["text-pathData"] == nil, (info["text-layerType"].flatMap(PXDFormat.Value.percent) ?? 0) == 0,
              let archive = Archive(info), let (styles, slots) = archive.readStyles(backing: info.backingScale) else { return nil }
        let base = styles[slots.first ?? 0].face
        guard (1...2048).contains(base.size) else { return nil }
        let differences = styles.map { $0.face.difference(from: base) }
        let runs = TextContent.runs(from: slots.map { differences[$0] })
        guard (runs?.count ?? 0) <= 1024 else { return nil }
        self.styles = styles
        self.slots = slots
        backing = info.backingScale
        content = TextContent(string: archive.string, fontName: base.family, isBold: base.bold, isItalic: base.italic,
                              fontSize: base.size, color: base.color, alignment: .leading, runs: runs)
    }

    private struct Span: Hashable {
        let slot: Int
        let face: Face
    }

    private func spans(_ text: TextContent) -> [(Span, Int)]? {
        guard text.string.utf16.count <= 32768, text.alignment == .leading, text.design == .standard,
              text.tracking == nil, text.lineSpacing == nil, text.usesKerning == nil, text.boxWidth == nil,
              text.outline == nil, text.background == nil, (text.runs?.count ?? 0) <= 1024 else { return nil }
        let old = Array(content.string.utf16), new = Array(text.string.utf16)
        var prefix = 0, suffix = 0
        while prefix < min(old.count, new.count), old[prefix] == new[prefix] { prefix += 1 }
        while suffix < min(old.count, new.count) - prefix, old[old.count - suffix - 1] == new[new.count - suffix - 1] { suffix += 1 }
        let carried = prefix > 0 ? slots[prefix - 1] : slots.first ?? 0
        let edited = Array(slots.prefix(prefix)) + Array(repeating: carried, count: new.count - prefix - suffix) + Array(slots.suffix(suffix))
        let units = text.unitStyles
        var result: [(Span, Int)] = []
        for i in 0..<max(1, new.count) {
            let slot = edited.isEmpty ? carried : edited[i]
            let style = units.isEmpty ? TextRun.Style() : units[i]
            guard style.kerning == nil, style.baselineShift == nil, style.isUnderlined == nil else { return nil }
            let face = Face(family: style.fontName ?? text.fontName, bold: style.isBold ?? text.isBold,
                            italic: style.isItalic ?? text.isItalic, size: text.fontSize * (style.sizeScale ?? 1),
                            color: style.color ?? text.color)
            let span = Span(slot: slot, face: face)
            if result.last?.0 == span { result[result.count - 1].1 += 1; continue }
            let original = styles[slot]
            guard result.count < 1024, i == 0 || !(0xdc00...0xdfff).contains(new[i]), (1...2048).contains(face.size),
                  face.color == original.face.color || original.colorIndex != nil,
                  face.size == original.face.size || original.fontIndex != nil,
                  (face.family == original.face.family && face.bold == original.face.bold && face.italic == original.face.italic)
                    || (original.nameID != nil && face.name != nil && (face.name?.utf8.count ?? 0) <= 512) else { return nil }
            result.append((span, new.isEmpty ? 0 : 1))
        }
        guard Set(result.map { $0.0 }).count <= 512 else { return nil }
        return result
    }

    func supports(_ layer: Layer) -> Bool {
        guard let text = layer.text, !layer.hasActiveFilters, !layer.isStyled,
              layer.transform.scaleX > 0, layer.transform.scaleY > 0 else { return false }
        return spans(text) != nil
    }

    func updated(_ text: TextContent, info: PXDFormat.Info) throws -> [UInt8]? {
        guard text != content else { return nil }
        guard var archive = Archive(info), let spans = spans(text) else { throw PXDWriter.Failure.notPixelmator }
        if text.string != archive.string {
            let key = archive.graph.objects[archive.stringID] is String ? nil : "NS.string"
            try archive.graph.string(text.string, at: archive.stringID, key: key)
        }
        if archive.attributes != nil {
            var ids: [Int] = [], ranges = Data(), indices: [Span: Int] = [:]
            func write(_ value: Int) {
                var n = value
                while n >= 128 { ranges.append(UInt8(n & 127) | 128); n >>= 7 }
                ranges.append(UInt8(n))
            }
            for (span, length) in spans {
                if indices[span] == nil {
                    indices[span] = ids.count
                    ids.append(try styles[span.slot].writing(span.face, to: &archive.graph, backing: backing))
                }
                if length > 0 {
                    write(length)
                    write(indices[span]!)
                }
            }
            if let rangesID = archive.ranges, let array = archive.attributes {
                try archive.graph.links(ids, at: array, key: "NS.objects")
                try archive.graph.data(ranges, at: rangesID, key: archive.graph.objects[rangesID] is Data ? nil : "NS.data")
            } else if ids.count == 1 {
                if ids[0] != archive.attributes { try archive.graph.link(ids[0], at: 1, key: "NSAttributes") }
            } else {
                let array = try archive.graph.array(ids)
                let data = try archive.graph.copy(archive.stringID)
                try archive.graph.data(ranges, at: data, key: nil)
                try archive.graph.link(array, at: 1, key: "NSAttributes")
                try archive.graph.link(data, at: 1, key: "NSAttributeInfo")
            }
        }
        return try archive.encoded()
    }
}
