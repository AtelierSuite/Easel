import Compression
import CoreGraphics
import Foundation
import ImageIO
import SQLite3
import zlib

/// What reading and writing a Pixelmator Pro document (`.pxd`) share: the
/// layer table, the small tagged values each layer's settings are kept in,
/// and the pixel buffers painted layers and masks are saved as.
package enum PXDFormat {
    /// `document_layers.type`.
    package static let pixelLayer = 1
    package static let textLayer = 2
    package static let shapeLayer = 3
    package static let groupLayer = 4
    package static let adjustmentsLayer = 6

    /// Bits of a layer's `flags`.
    package static let visibleFlag: UInt64 = 0x01
    /// The layer, or group, cannot be changed.
    package static let lockedFlag: UInt64 = 0x02
    /// The layer shows only where the layer below it does.
    package static let clippedFlag: UInt64 = 0x08
    /// The layer is another's mask, listed under it.
    package static let maskFlag: UInt64 = 0x10
    /// The layer has a mask listed under it.
    package static let hasMaskFlag: UInt64 = 0x80

    /// Where a mask sits among its layer's children.
    package static let maskIndex = 32767

    package static let databaseName = "metadata.info"
    /// Easel's own note of how it moved the layers, in `document_info`.
    package static let canvasChangeKey = "easel-canvas-change"

    package static func bitmapPath(_ identifier: String) -> String { "data/\(identifier)" }
    package static func originalPath(_ identifier: String) -> String { "data/\(identifier)-OriginalContentSource" }

    // MARK: - Tagged values

    /// Pixelmator's small tagged values: a "4-tP" magic, a type stored back
    /// to front, a little-endian length, then the value.
    package enum Value {
        package static func make(_ type: String, _ payload: [UInt8]) -> [UInt8] {
            Array("4-tP".utf8) + Array(type.utf8.reversed()) + littleEndian(UInt32(payload.count)) + payload
        }

        package static func uint64(_ bytes: [UInt8]) -> UInt64 {
            guard bytes.count >= 20 else { return 0 }
            return (0..<8).reduce(UInt64(0)) { $0 | UInt64(bytes[12 + $1]) << (8 * UInt64($1)) }
        }

        package static func makeUInt64(_ value: UInt64) -> [UInt8] {
            make("UI64", littleEndian(value))
        }

        /// Opacity in percent, a little-endian 16-bit number.
        package static func percent(_ bytes: [UInt8]) -> Int? {
            guard bytes.count >= 14 else { return nil }
            return Int(bytes[12]) | Int(bytes[13]) << 8
        }

        package static func makePercent(_ value: Int) -> [UInt8] {
            make("LOpc", littleEndian(UInt16(clamping: value)))
        }

        package static func bigDouble(_ bytes: [UInt8], at offset: Int = 12) -> Double? {
            guard bytes.count >= offset + 8 else { return nil }
            let bits = (0..<8).reduce(UInt64(0)) { $0 << 8 | UInt64(bytes[offset + $1]) }
            return Double(bitPattern: bits)
        }

        package static func makeDouble(_ type: String, _ value: Double) -> [UInt8] {
            make(type, bigEndian(value))
        }

        package static func point(_ bytes: [UInt8]) -> CGPoint? {
            guard let x = bigDouble(bytes, at: 12), let y = bigDouble(bytes, at: 20) else { return nil }
            return CGPoint(x: x, y: y)
        }

        package static func makePoint(_ type: String, _ point: CGPoint) -> [UInt8] {
            make(type, bigEndian(point.x) + bigEndian(point.y))
        }

        package static func string(_ bytes: [UInt8]) -> String {
            guard bytes.count >= 16 else { return "" }
            let count = Int(bytes[12]) | Int(bytes[13]) << 8 | Int(bytes[14]) << 16 | Int(bytes[15]) << 24
            let end = min(16 + count, bytes.count)
            return String(decoding: bytes[16..<end], as: UTF8.self)
        }

        /// A string: its length, its UTF-8, padded with zeros to four bytes.
        package static func makeString(_ string: String) -> [UInt8] {
            let utf8 = Array(string.utf8)
            let padding = (4 - utf8.count % 4) % 4
            return make("Strn", littleEndian(UInt32(utf8.count)) + utf8 + [UInt8](repeating: 0, count: padding))
        }

        /// A four-letter code stored back to front.
        package static func reversedTag(_ bytes: [UInt8]) -> String? {
            guard bytes.count >= 16 else { return nil }
            return String(decoding: bytes[12..<16].reversed(), as: UTF8.self)
        }

        package static func makeTag(_ type: String, _ tag: String) -> [UInt8] {
            make(type, Array(tag.utf8.prefix(4).reversed()))
        }

        package static func littleEndian<T: FixedWidthInteger>(_ value: T) -> [UInt8] {
            (0..<(T.bitWidth / 8)).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
        }

        package static func bigEndian(_ value: Double) -> [UInt8] {
            let bits = value.bitPattern
            return (0..<8).reversed().map { UInt8(truncatingIfNeeded: bits >> (UInt64($0) * 8)) }
        }
    }

    // MARK: - Layer settings

    /// One row of the layer table.
    package struct LayerRow {
        package var id: Int64
        package var identifier: String
        package var parent: String?
        package var index: Int
        package var type: Int
    }

    /// A layer's settings, keyed as `layer_info` keeps them.
    package struct Info {
        package var values: [String: [UInt8]]

        package subscript(key: String) -> [UInt8]? { values[key] }

        package var flags: UInt64 { values["flags"].map(Value.uint64) ?? visibleFlag }
        package var isMask: Bool { flags & maskFlag != 0 }
        package var isVisible: Bool { flags & visibleFlag != 0 }
        package var isLocked: Bool { flags & lockedFlag != 0 }
        package var isClipped: Bool { flags & clippedFlag != 0 }
        package var name: String? { values["name"].map(Value.string) }

        /// The normalised opacity when there is one, which is exact, else
        /// the percentage.
        package var opacity: Double {
            if let normalised = values["opct-nrm"].flatMap({ Value.bigDouble($0) }), normalised.isFinite {
                return min(max(normalised, 0), 1)
            }
            return min(max(Double(values["opacity"].flatMap(Value.percent) ?? 100) / 100, 0), 1)
        }

        package var blendTag: String? { values["blendMode"].flatMap(Value.reversedTag) }

        /// Pixels per point: a layer's place and size are kept in points,
        /// which documents made on a Retina screen count at two pixels each.
        package var backingScale: Double {
            let scale = values["backingScale"].flatMap { Value.bigDouble($0) } ?? 1
            return scale.isFinite && scale > 0 ? scale : 1
        }

        package var size: CGPoint? { values["size"].flatMap(Value.point) }
        package var scale: CGPoint { values["scale"].flatMap(Value.point) ?? CGPoint(x: 1, y: 1) }
        package var position: CGPoint? { values["position"].flatMap(Value.point) }
        /// Degrees, clockwise as the picture is seen: what Pixelmator shows
        /// as a turn of 30° anticlockwise is kept as 330. A flipped layer's
        /// angle turns it the same way.
        package var angle: Double { values["angle"].flatMap { Value.bigDouble($0) } ?? 0 }

        /// The angle as Easel turns a layer: clockwise radians.
        package var rotation: Double { Info.rotation(angle: angle) }

        /// Half a turn either way at most, so a small turn back reads as one.
        package static func rotation(angle: Double) -> Double {
            var degrees = angle.truncatingRemainder(dividingBy: 360)
            if degrees > 180 { degrees -= 360 } else if degrees <= -180 { degrees += 360 }
            return degrees * .pi / 180
        }

        /// Easel's clockwise radians as Pixelmator's angle, in degrees from 0
        /// up to 360.
        package static func angle(rotation: Double) -> Double {
            var angle = (rotation * 180 / .pi).truncatingRemainder(dividingBy: 360)
            if angle < 0 { angle += 360 }
            if abs(angle - 360) < 1e-9 || abs(angle) < 1e-9 { angle = 0 }
            return angle
        }

        /// Where pixels of this size sit on a canvas of this size.
        ///
        /// Pixelmator measures from the bottom left with angles turning
        /// anticlockwise; the canvas runs from the top left, clockwise.
        package func placement(imageSize: CGSize, canvas: CGSize) -> LayerTransform {
            let backing = backingScale
            let size = self.size.map { CGPoint(x: $0.x * backing, y: $0.y * backing) }
                ?? CGPoint(x: imageSize.width, y: imageSize.height)
            let scale = self.scale
            let position = self.position.map { CGPoint(x: $0.x * backing, y: $0.y * backing) }
                ?? CGPoint(x: canvas.width / 2, y: canvas.height / 2)
            return LayerTransform(
                position: CGPoint(x: position.x, y: canvas.height - position.y),
                scaleX: size.x * scale.x / max(imageSize.width, 1), scaleY: size.y * scale.y / max(imageSize.height, 1),
                rotation: rotation
            )
        }
    }

    // MARK: - Pixel buffers

    /// A painted layer's or mask's pixels: a `PTBitmapBuffer` header with the
    /// size, how the pixels are compressed and their format with its colour
    /// profile, then the pixels, top row first.
    package struct BitmapBuffer {
        package static let magic = Array("PTBitmapBuffer__".utf8)
        /// Raw DEFLATE, and Apple's LZ4 framing.
        package static let deflate = 1
        package static let lz4 = 4

        package var width: Int
        package var height: Int
        package var stride: Int
        package var compression: Int
        /// Bits a channel, 8 or 16.
        package var bits: Int
        /// 4 for premultiplied BGRA, 1 for grey.
        package var channels: Int
        /// Everything before the pixels, kept to write the layer again.
        package var header: [UInt8]
        /// The format, as the layer table's tiles keep it too.
        package var format: ArraySlice<UInt8>

        package init?(_ data: Data) {
            let prefix = [UInt8](data.prefix(0x38))
            guard prefix.count == 0x38, Array(prefix[0..<16]) == Self.magic else { return nil }
            func uint32(_ offset: Int) -> Int {
                Int(prefix[offset]) | Int(prefix[offset + 1]) << 8 | Int(prefix[offset + 2]) << 16
                    | Int(prefix[offset + 3]) << 24
            }
            width = uint32(0x1C)
            height = uint32(0x20)
            stride = uint32(0x24)
            compression = uint32(0x28)
            let formatLength = uint32(0x2C)
            guard formatLength >= 18, 0x38 + formatLength <= data.count else { return nil }
            header = [UInt8](data.prefix(0x38 + formatLength))
            format = header[0x38...]
            // The format: a tagged value whose body starts with a version,
            // the bits a channel, a layout code and the channel count.
            let body = format.startIndex + 12
            bits = Int(header[body + 2])
            channels = Int(header[body + 4]) | Int(header[body + 5]) << 8
            // Rows are padded for alignment, never by more than a little.
            guard Bitmap.fits(width: width, height: height),
                  bits == 8 || bits == 16, channels == 1 || channels == 4,
                  stride >= width * channels * bits / 8, stride <= width * channels * bits / 8 + 1024,
                  compression == Self.deflate || compression == Self.lz4 else { return nil }
        }

        /// The colour profile inside the format, found by its `acsp`
        /// signature, which sits 36 bytes into a profile.
        package var profile: Data? {
            let bytes = Array(format)
            guard bytes.count > 40 else { return nil }
            for index in 36..<(bytes.count - 4) where bytes[index] == 0x61 && bytes[index + 1] == 0x63
                && bytes[index + 2] == 0x73 && bytes[index + 3] == 0x70 {
                let start = index - 36
                let size = Int(bytes[start]) << 24 | Int(bytes[start + 1]) << 16 | Int(bytes[start + 2]) << 8
                    | Int(bytes[start + 3])
                guard size > 128, start + size <= bytes.count else { return nil }
                return Data(bytes[start..<(start + size)])
            }
            return nil
        }

        package var colorSpace: CGColorSpace? {
            guard let space = profile.flatMap({ CGColorSpace(iccData: $0 as CFData) }) else { return nil }
            return space.numberOfComponents == (channels == 1 ? 1 : 3) ? space : nil
        }

        /// The pixels, decompressed, eight bits a channel: sixteen-bit
        /// buffers come down to the nearest eight-bit value.
        package func pixels(in data: Data) -> (bytes: [UInt8], stride: Int)? {
            let input = [UInt8](data.dropFirst(header.count))
            let expected = stride * height
            let raw: [UInt8]?
            switch compression {
            case Self.deflate: raw = PXDFormat.rawInflate(input, expected: expected)
            default: raw = PXDFormat.lz4Decode(input, expected: expected)
            }
            guard let raw, raw.count == expected else { return nil }
            guard bits == 16 else { return (raw, stride) }
            let rowLength = width * channels
            var narrowed = [UInt8](repeating: 0, count: rowLength * height)
            for row in 0..<height {
                let source = row * stride
                let target = row * rowLength
                for index in 0..<rowLength {
                    let value = Int(raw[source + index * 2]) | Int(raw[source + index * 2 + 1]) << 8
                    narrowed[target + index] = UInt8((value + 128) / 257)
                }
            }
            // Sixteen-bit colour runs red first, eight-bit blue first.
            if channels == 4 { Self.swapRedAndBlue(&narrowed) }
            return (narrowed, rowLength)
        }

        package static func swapRedAndBlue(_ pixels: inout [UInt8]) {
            pixels.withUnsafeMutableBufferPointer { bytes in
                for offset in Swift.stride(from: 0, to: bytes.count - 3, by: 4) {
                    bytes.swapAt(offset, offset + 2)
                }
            }
        }

        /// The pixels as an image: premultiplied colour, or plain grey.
        package func image(in data: Data) -> CGImage? {
            guard let (bytes, rowBytes) = pixels(in: data),
                  let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
            if channels == 1 {
                return CGImage(
                    width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: rowBytes,
                    space: colorSpace ?? CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
                )
            }
            let space = colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
            guard let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
            ) else { return nil }
            return ImageCodec.normalized(image)
        }
    }

    /// Deflate data with no zlib wrapper.
    package static func rawInflate(_ input: [UInt8], expected: Int) -> [UInt8]? {
        guard expected > 0 else { return nil }
        var output = [UInt8](repeating: 0, count: expected)
        var stream = z_stream()
        guard inflateInit2_(&stream, -15, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { inflateEnd(&stream) }
        var input = input
        let status = input.withUnsafeMutableBufferPointer { inBuffer in
            output.withUnsafeMutableBufferPointer { outBuffer in
                stream.next_in = inBuffer.baseAddress
                stream.avail_in = uInt(inBuffer.count)
                stream.next_out = outBuffer.baseAddress
                stream.avail_out = uInt(outBuffer.count)
                return inflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END || (status == Z_BUF_ERROR && stream.avail_out == 0) || status == Z_OK else {
            return nil
        }
        return output
    }

    /// LZ4 in the block framing Apple's Compression library writes.
    package static func lz4Decode(_ input: [UInt8], expected: Int) -> [UInt8]? {
        guard expected > 0, !input.isEmpty else { return nil }
        var output = [UInt8](repeating: 0, count: expected)
        let written = output.withUnsafeMutableBufferPointer { outBuffer in
            input.withUnsafeBufferPointer { inBuffer in
                compression_decode_buffer(
                    outBuffer.baseAddress!, expected, inBuffer.baseAddress!, inBuffer.count, nil, COMPRESSION_LZ4
                )
            }
        }
        return written == expected ? output : nil
    }

    // MARK: - Reading the parts

    /// The document's files by path, each read only when asked for: from
    /// the package folder, or out of the ZIP without inflating the rest.
    package struct Files {
        private let folder: FileWrapper?
        private let archive: Data?

        package init(_ wrapper: FileWrapper) throws {
            if wrapper.isDirectory {
                folder = wrapper
                archive = nil
            } else {
                guard let data = wrapper.regularFileContents else { throw PXDReader.Failure.notPixelmator }
                folder = nil
                archive = data
            }
        }

        package subscript(path: String) -> Data? {
            if let archive { return try? ZipArchive.entry(named: path, in: archive) }
            var node = folder
            for name in path.split(separator: "/") { node = node?.fileWrappers?[String(name)] }
            guard let node, node.isRegularFile else { return nil }
            return node.regularFileContents
        }
    }

    // MARK: - Warp groups

    /// How a warp group bends what is in it, kept as JSON under `key`: the
    /// four corners its contents are laid out on, and the Bézier patches
    /// they are bent onto, in points up from the bottom left of the canvas.
    package struct Warp: Equatable {
        package static let key = "g-warpGroupTransform-d"

        /// The contents' corners as laid out: `a` to `b` runs along the first
        /// row of the patches, `a` to `d` up their first column.
        package var a: CGPoint
        package var b: CGPoint
        package var c: CGPoint
        package var d: CGPoint
        /// How many patches across, from `a` to `b`, and up, from `a` to `d`.
        package var columns: Int
        package var rows: Int
        /// The patches' points: `3 × columns + 1` to a row, `3 × rows + 1`
        /// rows, the first along `a` to `b`. Neighbouring patches share the
        /// points between them.
        package var mesh: [CGPoint]
        /// Where the contents are cut between patches, as parts of the way
        /// from `a` to `b` and from `a` to `d`, ends included.
        package var cutsAcross: [Double]
        package var cutsUp: [Double]

        package init?(json bytes: [UInt8]) {
            guard let root = try? JSONSerialization.jsonObject(with: Data(bytes)) as? [String: Any],
                  let settings = root["c"] as? [String: Any],
                  (settings["e"] as? Int).map({ $0 != 0 }) ?? true,
                  let warp = (settings["w"] as? [String: Any])?["c"] as? [String: Any],
                  let quad = warp["q"] as? [String: Any],
                  let shape = ((((warp["w"] as? [String: Any])?["c"] as? [String: Any])?["s"] as? [String: Any])?["c"])
                    as? [String: Any],
                  let points = shape["p"] as? [[Double]], points.allSatisfy({ $0.count == 2 })
            else { return nil }
            let columns = shape["c"] as? Int ?? 1, rows = shape["r"] as? Int ?? 1
            guard columns >= 1, rows >= 1, columns <= 64, rows <= 64, points.count == (3 * columns + 1) * (3 * rows + 1) else {
                return nil
            }
            func corner(_ key: String) -> CGPoint? {
                guard let point = quad[key] as? [Double], point.count == 2 else { return nil }
                return CGPoint(x: point[0], y: point[1])
            }
            guard let a = corner("a"), let b = corner("b"), let c = corner("c"), let d = corner("d") else { return nil }
            let mesh = points.map { CGPoint(x: $0[0], y: $0[1]) }
            guard ([a, b, c, d] + mesh).allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
            func cuts(_ key: String, count: Int) -> [Double] {
                let listed = (warp[key] as? [Double]) ?? []
                let candidate: [Double]
                if listed.count == count + 1, listed.first == 0, listed.last == 1 {
                    candidate = Array(listed.dropFirst().dropLast())
                } else {
                    candidate = listed
                }
                let inner = candidate.count == count - 1
                    && candidate.allSatisfy(\.isFinite)
                    && zip([0] + candidate, candidate + [1]).allSatisfy { $0 < $1 } ? candidate
                    : (1..<count).map { Double($0) / Double(count) }
                return [0] + inner + [1]
            }
            self.a = a
            self.b = b
            self.c = c
            self.d = d
            self.columns = columns
            self.rows = rows
            self.mesh = mesh
            cutsAcross = cuts("v", count: columns)
            cutsUp = cuts("h", count: rows)
        }

        package static func moving(_ bytes: [UInt8], corners: Bool = true, by move: (CGPoint) -> CGPoint?) -> [UInt8]? {
            func movedPoint(_ value: Any) -> Any? {
                guard let point = value as? [Double], point.count == 2,
                      let moved = move(CGPoint(x: point[0], y: point[1])),
                      moved.x.isFinite, moved.y.isFinite else { return nil }
                return [moved.x, moved.y]
            }
            func updating(_ object: Any?, _ path: ArraySlice<String>, _ change: (Any) -> Any?) -> Any? {
                guard let key = path.first else { return object.flatMap(change) }
                guard var dictionary = object as? [String: Any],
                      let updated = updating(dictionary[key], path.dropFirst(), change) else { return nil }
                dictionary[key] = updated
                return dictionary
            }
            guard var root = try? JSONSerialization.jsonObject(with: Data(bytes)) as? [String: Any] else { return nil }
            if corners {
                for corner in ["a", "b", "c", "d"] {
                    guard let updated = updating(root, ["c", "w", "c", "q", corner], movedPoint) as? [String: Any] else { return nil }
                    root = updated
                }
            }
            guard let updated = updating(root, ["c", "w", "c", "w", "c", "s", "c", "p"], { points in
                      guard let points = points as? [Any] else { return nil }
                      let moved = points.compactMap(movedPoint)
                      return moved.count == points.count ? moved : nil
                  }) as? [String: Any],
                  let data = try? JSONSerialization.data(withJSONObject: updated) else { return nil }
            return [UInt8](data)
        }

        /// Where the point of the contents `across` of the way from `a` to
        /// `b` and `up` of the way from `a` to `d` is bent to.
        package func point(across: Double, up: Double) -> CGPoint {
            func patch(_ cuts: [Double], _ t: Double) -> (index: Int, local: Double) {
                let clamped = t.isFinite ? min(max(t, 0), 1) : 0
                let index = min(max(cuts.lastIndex { $0 <= clamped } ?? 0, 0), cuts.count - 2)
                return (index, (clamped - cuts[index]) / max(cuts[index + 1] - cuts[index], 1e-12))
            }
            func bernstein(_ t: Double) -> [Double] {
                let s = 1 - t
                return [s * s * s, 3 * t * s * s, 3 * t * t * s, t * t * t]
            }
            let column = patch(cutsAcross, across), row = patch(cutsUp, up)
            let bu = bernstein(column.local), bv = bernstein(row.local)
            let width = 3 * columns + 1
            var x = 0.0, y = 0.0
            for k in 0..<4 {
                for l in 0..<4 {
                    let point = mesh[(3 * row.index + k) * width + 3 * column.index + l]
                    let weight = bv[k] * bu[l]
                    x += point.x * weight
                    y += point.y * weight
                }
            }
            return CGPoint(x: x, y: y)
        }
    }

    /// Which rows of the layer table Easel brings in as its own layers,
    /// groups and masks. Everything else — text, shapes, masks drawn as
    /// shapes, layers Easel cannot decode — is kept as it is when the
    /// document is written back.
    package struct Structure {
        package var rows: [LayerRow]
        package var info: [Int64: Info]
        /// Top first under each parent, keyed by the parent's identifier, ""
        /// for the top level.
        package var children: [String: [LayerRow]]
        package var texts: [String: PXDText] = [:]
        package var shapes: [String: PXDShape] = [:]
        package var layers: Set<String> = []
        /// Those colour adjustments layers' filters.
        package var adjustments: [String: LayerFilter] = [:]
        package var groups: Set<String> = []
        /// Each layer's bitmap mask, and each group's.
        package var masks: [String: String] = [:]
        /// Groups Pixelmator bends as one, which Easel brings in as a single
        /// layer drawn bent, standing in for the group and all in it.
        package var warps: [String: Warp] = [:]
        /// The layers Easel can draw inside those groups: not layers of
        /// Easel's own, only part of the picture standing in for the group.
        package var warpedLayers: Set<String> = []

        package init(database: Database, file: (String) -> Data?) {
            rows = database.layers()
            rowsByIdentifier = Dictionary(rows.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
            var info: [Int64: Info] = [:]
            for row in rows { info[row.id] = Info(values: database.info(for: row.id)) }
            self.info = info
            var children: [String: [LayerRow]] = [:]
            for row in rows { children[row.parent ?? "", default: []].append(row) }
            for key in children.keys { children[key]?.sort { $0.index < $1.index } }
            self.children = children

            for row in rows where row.type == pixelLayer && info[row.id]?.isMask == false {
                if PXDFormat.hasPixels(row.identifier, file: file) { layers.insert(row.identifier) }
            }
            for row in rows where row.type == textLayer {
                guard let values = info[row.id], !values.isMask, let text = PXDText(values) else { continue }
                texts[row.identifier] = text
                layers.insert(row.identifier)
            }
            for row in rows where row.type == shapeLayer {
                guard let values = info[row.id], !values.isMask, let shape = PXDShape(values) else { continue }
                shapes[row.identifier] = shape
                layers.insert(row.identifier)
            }
            for row in rows where row.type == adjustmentsLayer && info[row.id]?.isMask == false {
                guard let values = info[row.id]?.values, let json = values[PXDAdjustments.key],
                      let filter = PXDAdjustments.filter(json: json, kept: values[PXDAdjustments.easelKey]) else { continue }
                adjustments[row.identifier] = filter
                layers.insert(row.identifier)
            }
            for row in rows where layers.contains(row.identifier) {
                if let mask = children[row.identifier]?.first(where: { child in
                    child.type == pixelLayer && info[child.id]?.isMask == true
                        && file(bitmapPath(child.identifier)).flatMap(BitmapBuffer.init)?.channels == 1
                }) {
                    masks[row.identifier] = mask.identifier
                }
            }
            // Warp groups with something Easel can draw in them. What is in
            // them is drawn only as part of the group's stand-in.
            for row in rows where row.type == groupLayer && info[row.id]?.isMask == false {
                if let json = info[row.id]?[Warp.key], let warp = Warp(json: json) { warps[row.identifier] = warp }
            }
            func descendants(of identifier: String) -> Set<String> {
                var found: Set<String> = [identifier]
                var pending = [identifier]
                while let next = pending.popLast() {
                    for child in children[next] ?? [] where found.insert(child.identifier).inserted {
                        pending.append(child.identifier)
                    }
                }
                found.remove(identifier)
                return found
            }
            for identifier in warps.keys.sorted() where descendants(of: identifier).isDisjoint(with: layers) {
                warps[identifier] = nil
            }
            for identifier in warps.keys {
                warpedLayers.formUnion(descendants(of: identifier).intersection(layers))
            }
            layers.subtract(warpedLayers)
            // Groups' masks, warp groups' among them.
            for row in rows where row.type == groupLayer && info[row.id]?.isMask == false {
                if let mask = children[row.identifier]?.first(where: { child in
                    child.type == pixelLayer && info[child.id]?.isMask == true
                        && file(bitmapPath(child.identifier)).flatMap(BitmapBuffer.init)?.channels == 1
                }) {
                    masks[row.identifier] = mask.identifier
                }
            }

            // A group shows in Easel when there is a layer of Easel's in it,
            // or a warp group's stand-in. Each is looked into once, however
            // a damaged file nests them.
            var seen: Set<String> = []
            func holdsLayers(_ identifier: String) -> Bool {
                guard seen.insert(identifier).inserted else { return false }
                var found = false
                for child in children[identifier] ?? [] where info[child.id]?.isMask == false {
                    if layers.contains(child.identifier) || warps[child.identifier] != nil {
                        found = true
                    } else if child.type == groupLayer, holdsLayers(child.identifier) {
                        found = true
                    }
                }
                if found, let row = rowsByIdentifier[identifier], row.type == groupLayer {
                    groups.insert(identifier)
                }
                return found
            }
            _ = holdsLayers("")
        }

        package func row(_ identifier: String) -> LayerRow? {
            rowsByIdentifier[identifier]
        }

        private var rowsByIdentifier: [String: LayerRow] = [:]
    }

    /// Whether a pixel layer has pixels Easel can read: a buffer in a format
    /// it knows, or an original picture an image decoder recognises.
    package static func hasPixels(_ identifier: String, file: (String) -> Data?) -> Bool {
        if let buffer = file(bitmapPath(identifier)) {
            return BitmapBuffer(buffer)?.channels == 4
        }
        guard let original = file(originalPath(identifier)),
              let source = CGImageSourceCreateWithData(original as CFData, nil) else { return false }
        return CGImageSourceGetCount(source) > 0
    }

    // MARK: - Database

    /// The `metadata.info` database, opened from a temporary copy.
    package final class Database {
        package private(set) var handle: OpaquePointer?
        package let url: URL

        package init(data: Data, writable: Bool = false) throws {
            url = FileManager.default.temporaryDirectory.appending(path: "pxd-\(UUID().uuidString).sqlite")
            try data.write(to: url)
            let mode = writable ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY
            guard sqlite3_open_v2(url.path, &handle, mode, nil) == SQLITE_OK else {
                sqlite3_close(handle)
                try? FileManager.default.removeItem(at: url)
                throw PXDReader.Failure.notPixelmator
            }
        }

        deinit {
            sqlite3_close(handle)
            for suffix in ["", "-journal", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: URL(filePath: url.path + suffix))
            }
        }

        /// Runs one statement with its values bound in order: text, whole
        /// numbers, bytes, or nil for NULL.
        package func execute(_ sql: String, _ values: [Any?] = []) throws {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else {
                throw PXDWriter.Failure.writeFailed
            }
            defer { sqlite3_finalize(statement) }
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            for (index, value) in values.enumerated() {
                let position = Int32(index + 1)
                let status: Int32
                switch value {
                case let text as String: status = sqlite3_bind_text(statement, position, text, -1, transient)
                case let number as Int: status = sqlite3_bind_int64(statement, position, Int64(number))
                case let number as Int64: status = sqlite3_bind_int64(statement, position, number)
                case let bytes as [UInt8]:
                    status = sqlite3_bind_blob(statement, position, bytes, Int32(bytes.count), transient)
                default: status = sqlite3_bind_null(statement, position)
                }
                guard status == SQLITE_OK else { throw PXDWriter.Failure.writeFailed }
            }
            guard sqlite3_step(statement) == SQLITE_DONE else { throw PXDWriter.Failure.writeFailed }
        }

        package var lastInsertedRow: Int64 { sqlite3_last_insert_rowid(handle) }

        /// Closes the database and hands back its file, to be saved in the
        /// document again.
        package func finish() throws -> Data {
            let status = sqlite3_close(handle)
            handle = nil
            guard status == SQLITE_OK else { throw PXDWriter.Failure.writeFailed }
            return try Data(contentsOf: url)
        }

        package func query(_ sql: String, _ bind: (OpaquePointer?) -> Void = { _ in }, row: (OpaquePointer?) -> Void) {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(statement) }
            bind(statement)
            while sqlite3_step(statement) == SQLITE_ROW { row(statement) }
        }

        package func hasTable(_ name: String) -> Bool {
            var found = false
            query("select 1 from sqlite_master where type = 'table' and name = ?", {
                sqlite3_bind_text($0, 1, name, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }) { _ in found = true }
            return found
        }

        package static func text(_ statement: OpaquePointer?, _ column: Int32) -> String? {
            sqlite3_column_text(statement, column).map { String(cString: $0) }
        }

        package static func blob(_ statement: OpaquePointer?, _ column: Int32) -> [UInt8] {
            let count = Int(sqlite3_column_bytes(statement, column))
            guard count > 0, let pointer = sqlite3_column_blob(statement, column) else { return [] }
            return [UInt8](UnsafeRawBufferPointer(start: pointer, count: count))
        }

        /// The canvas size: two little-endian integers.
        /// How Easel last moved the canvas's layers, which content it did
        /// not read has followed already.
        package func canvasChange() -> CanvasChange {
            var change = CanvasChange()
            query("select value from document_info where key = '\(PXDFormat.canvasChangeKey)'") { statement in
                let bytes = Self.blob(statement, 0)
                if let decoded = try? JSONDecoder().decode(CanvasChange.self, from: Data(bytes)) { change = decoded }
            }
            return change
        }

        package func documentSize() -> CGSize? {
            var size: CGSize?
            query("select value from document_info where key = 'size'") { statement in
                let bytes = Self.blob(statement, 0)
                guard bytes.count >= 28 else { return }
                func int(_ offset: Int) -> Int {
                    (0..<8).reduce(0) { $0 | Int(bytes[offset + $1]) << (8 * $1) }
                }
                let width = int(12), height = int(20)
                if width > 0, height > 0 { size = CGSize(width: width, height: height) }
            }
            return size
        }

        package func layers() -> [LayerRow] {
            var rows: [LayerRow] = []
            query("select id, identifier, parent_identifier, index_at_parent, type from document_layers") { statement in
                guard let identifier = Self.text(statement, 1) else { return }
                rows.append(LayerRow(
                    id: sqlite3_column_int64(statement, 0), identifier: identifier, parent: Self.text(statement, 2),
                    index: Int(sqlite3_column_int(statement, 3)), type: Int(sqlite3_column_int(statement, 4))
                ))
            }
            return rows
        }

        package func info(for layerID: Int64) -> [String: [UInt8]] {
            var info: [String: [UInt8]] = [:]
            query("select key, value from layer_info where layer_id = ?", { sqlite3_bind_int64($0, 1, layerID) }) { statement in
                guard let key = Self.text(statement, 0) else { return }
                info[key] = Self.blob(statement, 1)
            }
            return info
        }
    }
}
