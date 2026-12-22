import CoreGraphics
import Foundation

enum PSDText {
    static func block(for layer: Layer) -> [UInt8]? {
        guard let text = layer.text, !text.string.isEmpty, text.background == nil, text.outline == nil,
              layer.filters.isEmpty, layer.smartObject == nil, layer.vector == nil else { return nil }
        let string = text.string.replacingOccurrences(of: "\n", with: "\r")
        let transform = layer.affineTransform
        let size = layer.image.size
        let inset = ceil(text.fontSize * 0.15)
        let x: Double = switch text.alignment {
        case .center: size.width / 2
        case .leading: inset
        case .trailing: size.width - inset
        }
        let baseline = CGPoint(x: x, y: inset + text.fontSize).applying(transform)
        var writer = PSDBinaryWriter()
        writer.uint16(1)
        for value in [transform.a, transform.b, transform.c, transform.d, baseline.x, baseline.y] {
            writer.float64(value)
        }
        writer.uint16(50)
        writer.uint32(16)
        PSDDescriptor(classID: "TxLr", items: [
            ("Txt ", .text(string)),
            ("textGridding", .enumerated(type: "textGridding", value: "None")),
            ("Ornt", .enumerated(type: "Ornt", value: "Hrzn")),
            ("AntA", .enumerated(type: "Annt", value: "AnSm")),
            ("TextIndex", .integer(0)),
            ("EngineData", .rawData(engineData(text, string: string, size: size)))
        ]).write(to: &writer)
        writer.uint16(1)
        writer.uint32(16)
        PSDDescriptor(classID: "warp", items: [
            ("warpStyle", .enumerated(type: "warpStyle", value: "warpNone")),
            ("warpValue", .double(0)), ("warpPerspective", .double(0)), ("warpPerspectiveOther", .double(0)),
            ("warpRotate", .enumerated(type: "Ornt", value: "Hrzn"))
        ]).write(to: &writer)
        for value in [0.0, 0.0, size.width, size.height] {
            writer.uint32(Int(truncatingIfNeeded: Float(value).bitPattern))
        }
        return writer.data
    }

    private static func engineData(_ text: TextContent, string: String, size: CGSize) -> [UInt8] {
        var bytes: [UInt8] = []
        func write(_ value: String) { bytes += value.utf8 }
        func literal(_ value: String) {
            bytes += [40, 254, 255]
            for unit in value.utf16 {
                for byte in [UInt8(unit >> 8), UInt8(truncatingIfNeeded: unit)] {
                    if byte == 40 || byte == 41 || byte == 92 { bytes.append(92) }
                    bytes.append(byte)
                }
            }
            bytes.append(41)
        }
        func decimal(_ value: Double) -> String {
            String((value * 100000).rounded() / 100000)
        }
        let baseFont = text.fontName ?? (text.design == .serif ? "TimesNewRomanPSMT" : text.design == .monospaced ? "CourierNewPSMT" : "ArialMT")
        var fonts = [baseFont]
        var indices = [baseFont: 0]
        for run in text.runs ?? [] {
            if let name = run.style.fontName, indices[name] == nil {
                indices[name] = fonts.count
                fonts.append(name)
            }
        }
        func style(_ run: TextRun.Style) {
            let color = run.color ?? text.color
            let points = text.fontSize * (run.sizeScale ?? 1)
            let channels = [color.alpha, color.red, color.green, color.blue].map(decimal).joined(separator: " ")
            write("<< /Font \(indices[run.fontName ?? baseFont] ?? 0) /FontSize \(decimal(points)) /FauxBold \(run.isBold ?? text.isBold) /FauxItalic \(run.isItalic ?? text.isItalic) ")
            write("/Underline \(run.isUnderlined ?? false) /AutoKerning \(text.usesKerning ?? true) /Tracking \(decimal((text.tracking ?? 0) * 1000)) ")
            write("/Kerning \(decimal((run.kerning ?? 0) * 1000)) /BaselineShift \(decimal((run.baselineShift ?? 0) * text.fontSize)) ")
            if let spacing = text.lineSpacing { write("/AutoLeading false /Leading \(decimal(spacing * points)) ") }
            write("/FillColor << /Type 1 /Values [ \(channels) ] >> /FillFlag true /StrokeFlag false >>")
        }
        let alignment = text.alignment == .center ? 2 : text.alignment == .trailing ? 1 : 0
        let paragraph = "<< /ParagraphSheet << /DefaultStyleSheet 0 /Properties << /Justification \(alignment) >> >> >>"
        let lengths = string.split(separator: "\r", omittingEmptySubsequences: false).map { String($0.utf16.count + 1) }
        write("<< /EngineDict << /Editor << /Text ")
        literal(string + "\r")
        write(" >> /ParagraphRun << /DefaultRunData \(paragraph) /RunArray [ ")
        for _ in lengths { write(paragraph + " ") }
        write("] /RunLengthArray [ \(lengths.joined(separator: " ")) ] /IsJoinable 1 >> ")
        write("/StyleRun << /DefaultRunData << /StyleSheet << /StyleSheetData ")
        style(.init())
        write(" >> >> /RunArray [ ")
        var runLengths: [String] = []
        func append(_ count: Int, _ value: TextRun.Style) {
            guard count > 0 else { return }
            write("<< /StyleSheet << /StyleSheetData ")
            style(value)
            write(" >> >> ")
            runLengths.append(String(count))
        }
        var offset = 0
        let count = string.utf16.count
        for run in text.runs ?? [] where run.location >= offset && run.location < count && run.length > 0 {
            append(run.location - offset, .init())
            let length = min(count - run.location, run.length)
            offset = run.location + length
            append(length + (offset == count ? 1 : 0), run.style)
        }
        if offset < count { append(count + 1 - offset, .init()) }
        write("] /RunLengthArray [ \(runLengths.joined(separator: " ")) ] /IsJoinable 2 >> /AntiAlias 3 /UseFractionalGlyphWidths true ")
        write("/Rendered << /Shapes << /Children [ << /Cookie << /Photoshop << ")
        if let width = text.boxWidth {
            write("/ShapeType 1 /BoxBounds [ 0.0 0.0 \(decimal(width)) \(decimal(size.height)) ] ")
        } else {
            write("/ShapeType 0 /PointBase [ 0.0 0.0 ] ")
        }
        write(">> >> >> ] >> >> >> ")
        for key in ["ResourceDict", "DocumentResources"] {
            write("/\(key) << /FontSet [ ")
            for font in fonts {
                write("<< /Name ")
                literal(font)
                write(" /Script 0 /FontType 0 /Synthetic 0 >> ")
            }
            write("] /TheNormalStyleSheet 0 /StyleSheetSet [ << /StyleSheetData ")
            style(.init())
            write(" >> ] /TheNormalParagraphSheet 0 /ParagraphSheetSet [ << /Properties << /Justification \(alignment) >> >> ] >> ")
        }
        write(">>")
        return bytes
    }
}

extension PSDText {
    static func read(_ bytes: [UInt8]) throws -> TextContent? {
        var reader = BigEndianReader(bytes: bytes)
        guard try reader.uint16() == 1 else { return nil }
        let matrix = try (0..<6).map { _ in Double(bitPattern: try reader.uint64()) }
        guard matrix.allSatisfy(\.isFinite), try reader.uint16() == 50, try reader.uint32() == 16 else { return nil }
        let descriptor = try PSDDescriptor.read(&reader)
        guard descriptor["Ornt"]?.enumValue != "Vrtc",
              let value = descriptor["Txt "]?.text, !value.isEmpty, value.utf16.count <= 1_000_000,
              case .rawData(let bytes) = descriptor["EngineData"], bytes.count <= 16_777_216,
              try reader.uint16() == 1, try reader.uint32() == 16,
              try PSDDescriptor.read(&reader)["warpStyle"]?.enumValue == "warpNone" else { return nil }
        var parser = Parser(bytes: bytes)
        let root = try parser.read()
        let engine = root["EngineDict"]
        let styles = engine["StyleRun"]
        let runs = styles["RunArray"].array
        let lengths = styles["RunLengthArray"].array
        guard !runs.isEmpty, runs.count == lengths.count, runs.count <= 10000 else { return nil }
        let normal = root["ResourceDict"]["StyleSheetSet"].array.first?["StyleSheetData"] ?? .empty
        let first = runs[0]["StyleSheet"]["StyleSheetData"]
        let base = normal["FontSize"].number == nil ? first : normal
        let fonts = root["ResourceDict"]["FontSet"].array
        let font = base["Font"].number ?? 0
        let name = font >= 0 && font < Double(fonts.count) ? fonts[Int(font)]["Name"].string : nil
        let scale = hypot(matrix[2], matrix[3])
        let points = base["FontSize"].number ?? 12
        guard scale > 0, points > 0, (0.1...8192).contains(points * scale) else { return nil }
        let alignment = engine["ParagraphRun"]["RunArray"].array.first?["ParagraphSheet"]["Properties"]["Justification"].number
        let box = engine["Rendered"]["Shapes"]["Children"].array.first?["Cookie"]["Photoshop"]["BoxBounds"].array ?? []
        var text = TextContent(
            string: value.replacingOccurrences(of: "\r", with: "\n"), fontName: name,
            isBold: base["FauxBold"].flag ?? false, isItalic: base["FauxItalic"].flag ?? false,
            fontSize: points * scale, color: base.color ?? .black,
            alignment: alignment == 2 ? .center : alignment == 1 ? .trailing : .leading,
            tracking: base["Tracking"].bounded(-1000...10000).map { $0 / 1000 },
            usesKerning: base["AutoKerning"].flag
        )
        if base["AutoLeading"].flag == false, let leading = base["Leading"].number, (0.1...10).contains(leading / points) {
            text.lineSpacing = leading / points
        }
        if box.count == 4, let left = box[0].number, let right = box[2].number {
            let width = (right - left) * hypot(matrix[0], matrix[1])
            if (1...8192).contains(width) { text.boxWidth = width }
        }
        let count = text.string.utf16.count
        var offset = 0, overrides: [TextRun] = []
        for (item, length) in zip(runs, lengths) {
            guard let n = length.bounded(0...1_000_001), n.rounded() == n else { return nil }
            let end = min(offset + Int(n), count)
            guard end > offset else { continue }
            let data = item["StyleSheet"]["StyleSheetData"]
            var style = TextRun.Style()
            if let index = data["Font"].number, index >= 0, index < Double(fonts.count), index.rounded() == index,
               let family = fonts[Int(index)]["Name"].string, !family.isEmpty, family != name { style.fontName = family }
            if let color = data.color, color != text.color { style.color = color }
            let size = data["FontSize"].number ?? points
            if size != points, (0.01...100).contains(size / points), size * scale <= 8192 { style.sizeScale = size / points }
            if let bold = data["FauxBold"].flag, bold != text.isBold { style.isBold = bold }
            if let italic = data["FauxItalic"].flag, italic != text.isItalic { style.isItalic = italic }
            if data["Underline"].flag == true { style.isUnderlined = true }
            if let kern = data["Kerning"].bounded(-1000...10000), kern != 0 { style.kerning = kern / 1000 }
            if let shift = data["BaselineShift"].number, shift != 0, abs(shift / points) <= 10 { style.baselineShift = shift / points }
            if !style.isPlain { overrides.append(TextRun(location: offset, length: end - offset, style: style)) }
            offset = end
        }
        text.runs = overrides.isEmpty ? nil : overrides
        return text
    }

    private enum Value {
        case empty, atom(String), list([Value]), dictionary([String: Value])

        subscript(key: String) -> Value {
            if case .dictionary(let values) = self { return values[key] ?? .empty }
            return .empty
        }
        var array: [Value] { if case .list(let values) = self { return values } else { return [] } }
        var string: String? { if case .atom(let value) = self { return value } else { return nil } }
        var number: Double? {
            guard let string, let result = Double(string), result.isFinite else { return nil }
            return result
        }
        func bounded(_ range: ClosedRange<Double>) -> Double? {
            guard let number, range.contains(number) else { return nil }
            return number
        }
        var flag: Bool? { string.flatMap(Bool.init) }
        var color: RGBAColor? {
            let values = self["FillColor"]["Values"].array.compactMap { $0.bounded(0...1) }
            guard values.count == 4 else { return nil }
            return RGBAColor(red: values[1], green: values[2], blue: values[3], alpha: values[0])
        }
    }

    private struct Parser {
        let bytes: [UInt8]
        var offset = 0
        var remaining = 250000

        mutating func skipSpace() {
            while offset < bytes.count, bytes[offset] <= 32 { offset += 1 }
        }

        mutating func take(_ byte: UInt8) -> Bool {
            guard offset < bytes.count, bytes[offset] == byte else { return false }
            offset += 1
            return true
        }

        mutating func word() throws -> String {
            let start = offset
            while offset < bytes.count, bytes[offset] > 32, ![40, 41, 47, 60, 62, 91, 93].contains(bytes[offset]) { offset += 1 }
            guard offset > start else { throw PSDReader.Failure.damaged }
            return String(decoding: bytes[start..<offset], as: UTF8.self)
        }

        mutating func read(depth: Int = 0) throws -> Value {
            guard depth < 32, remaining > 0 else { throw PSDReader.Failure.damaged }
            remaining -= 1
            skipSpace()
            if take(60) {
                guard take(60) else { throw PSDReader.Failure.damaged }
                var fields: [String: Value] = [:]
                skipSpace()
                while take(47) {
                    let key = try word()
                    fields[key] = try read(depth: depth + 1)
                    skipSpace()
                }
                guard take(62), take(62) else { throw PSDReader.Failure.damaged }
                return .dictionary(fields)
            }
            if take(91) {
                var entries: [Value] = []
                skipSpace()
                while !take(93) {
                    entries.append(try read(depth: depth + 1))
                    skipSpace()
                }
                return .list(entries)
            }
            if take(40) {
                var data: [UInt8] = []
                while !take(41) {
                    _ = take(92)
                    guard offset < bytes.count else { throw PSDReader.Failure.damaged }
                    data.append(bytes[offset])
                    offset += 1
                }
                if data.starts(with: [254, 255]) {
                    let units = stride(from: 2, to: data.count - 1, by: 2).map { UInt16(data[$0]) << 8 | UInt16(data[$0 + 1]) }
                    return .atom(String(decoding: units, as: UTF16.self))
                }
                return .atom(String(decoding: data, as: UTF8.self))
            }
            _ = take(47)
            return .atom(try word())
        }
    }
}
