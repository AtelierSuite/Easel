import CoreGraphics
import Foundation

package struct PXDShape {
    private typealias Object = [String: Any]
    private static let container = "versionSpecifiContainer"
    private static let header: [UInt8] = "3.2.0".utf8.flatMap { [$0, 0] }
    static let key = "shape-shapeData"
    static let styles = "styles-data"
    let path: VectorPath
    let size: CGSize

    private static func unwrap(_ value: Any?) -> Object? {
        guard let pair = value as? [Any], pair.count == 2, pair[0] as? Int == 1 else { return nil }
        return pair[1] as? Object
    }

    private static func body(_ value: Any?) -> Object? {
        guard let record = value as? Object, record["version"] as? Int == 1 else { return nil }
        return record[container] as? Object
    }

    init?(_ info: PXDFormat.Info) {
        guard let bytes = info[Self.key], bytes.count <= 8_000_000,
              let shape = Self.body(try? JSONSerialization.jsonObject(with: Data(bytes))),
              let paths = shape["pathCodableWrappers"] as? [Object], paths.count == 1,
              let wrapper = Self.body(paths[0]),
              let items = wrapper["shapePathUnkeyedContainer"] as? [Object], items.count == 1,
              let extent = Self.unwrap(shape["geometry"])?["S"] as? [Double], extent.count == 2,
              extent.allSatisfy({ $0 > 0 && $0 <= Double(Bitmap.maximumDimension) }) else { return nil }
        let width = max(1, extent[0].rounded()), height = max(1, extent[1].rounded())
        guard PSDReader.fitsBitmap(width: Int(width), height: Int(height)) else { return nil }
        size = CGSize(width: width, height: height)
        let base = Self.body(items[0]) ?? Self.body(Self.body(items[0]["super"])?["super"])
        guard base?["compositingMode"] as? Int == 0,
              let storage = Self.body(base?["backingStorage"]),
              let encoded = Self.body(storage["bezierPath"])?["dataFromCGPath"] as? String,
              let data = Data(base64Encoded: encoded),
              let nodes = Self.nodes(Array(data), size: size, extent: extent),
              let styles = info[Self.styles],
              let style = Self.unwrap(try? JSONSerialization.jsonObject(with: Data(styles))),
              let fills = style["f"] as? [Any], fills.count == 1, let fill = Self.unwrap(fills[0]),
              fill["E"] as? Int == 1,
              let color = Self.color(Self.unwrap(fill["c"])?["c"], opacity: fill["o"] as? Double ?? 1) else { return nil }
        for key in ["s", "i", "S"] {
            if let entries = style[key] as? [Any], entries.contains(where: { Self.unwrap($0)?["E"] as? Int != 0 }) { return nil }
        }
        var result = VectorPath(nodes: nodes, isClosed: true, fill: color, strokeWidth: 0)
        switch fill["fT"] as? Int {
        case 0: break
        case 1:
            guard let gradient = Self.unwrap(fill["g"]), gradient["t"] as? Int == 0,
                  let stops = gradient["s"] as? [[Any]], (2...256).contains(stops.count),
                  let start = fill["gSP"] as? [Double], start.count == 2,
                  let end = fill["gEP"] as? [Double], end.count == 2 else { return nil }
            let dx = (end[0] - start[0]) * width, dy = (end[1] - start[1]) * height
            let box = result.cgPath.boundingBoxOfPath
            let span = abs(dx) * box.width + abs(dy) * box.height
            guard span.isFinite, span > 0 else { return nil }
            var colors: [PaintGradient.Stop] = []
            for stop in stops {
                guard stop.count == 2, let pair = stop[1] as? [Any], pair.count == 2,
                      let color = Self.color(pair[0], opacity: fill["o"] as? Double ?? 1),
                      let t = pair[1] as? Double else { return nil }
                let offset = (start[0] * width - box.midX + t * dx) * dx + ((start[1] - 1) * height + box.midY + t * dy) * dy
                guard offset.isFinite else { return nil }
                let position = 0.5 + offset / span
                colors.append(.init(location: position < 1e-12 ? 0 : position > 1 - 1e-12 ? 1 : position, color: color))
            }
            result.fillGradient = PaintGradient(stops: colors.sorted { $0.location < $1.location })
            result.gradientAngle = atan2(dy, dx) * 180 / .pi
        default: return nil
        }
        path = result
    }

    private static func color(_ value: Any?, opacity: Double) -> RGBAColor? {
        guard let c = value as? [Double], c.count == 4, c.allSatisfy({ abs($0) <= 16 }), (0...1).contains(opacity) else { return nil }
        return RGBAColor(red: c[0], green: c[1], blue: c[2], alpha: c[3] * opacity)
    }

    private static func nodes(_ bytes: [UInt8], size: CGSize, extent: [Double]) -> [VectorNode]? {
        guard bytes.starts(with: header) else { return nil }
        var cursor = header.count
        func number() -> Double {
            defer { cursor += 8 }
            return Double(bitPattern: bytes[cursor..<(cursor + 8)].reduce(UInt64(0)) { $0 << 8 | UInt64($1) })
        }
        func point() -> CGPoint? {
            guard cursor + 16 <= bytes.count else { return nil }
            let x = number(), y = number()
            guard abs(x) <= 16 * extent[0], abs(y) <= 16 * extent[1] else { return nil }
            return CGPoint(x: x * (size.width / extent[0]), y: size.height - y * (size.height / extent[1]))
        }
        var nodes: [VectorNode] = []
        while cursor < bytes.count, nodes.count <= 65536 {
            let command = bytes[cursor]
            cursor += 1
            switch command {
            case 77 where nodes.isEmpty, 76 where !nodes.isEmpty:
                guard let p = point() else { return nil }
                nodes.append(VectorNode(point: p))
            case 67 where !nodes.isEmpty:
                guard let a = point(), let b = point(), let p = point() else { return nil }
                nodes[nodes.count - 1].controlOut = a
                nodes.append(VectorNode(point: p, controlIn: b))
            case 69 where cursor == bytes.count && nodes.count >= 3:
                if nodes.last?.point == nodes.first?.point {
                    let end = nodes.removeLast()
                    nodes[0].controlIn = end.controlIn
                }
                return nodes
            default: return nil
            }
        }
        return nil
    }

    static func supports(_ layer: Layer) -> Bool {
        guard let paths = layer.vector?.paths, paths.count == 1,
              !layer.hasActiveFilters, !layer.isStyled, layer.transform.scaleX > 0, layer.transform.scaleY > 0 else { return false }
        let p = paths[0]
        return p.isClosed && (3...65536).contains(p.nodes.count) && p.extraContours == nil
            && p.fill != nil && p.stroke == nil && p.paints == nil && p.text == nil && p.fillPattern == nil
            && (p.fillGradient == nil || p.fillGradient?.kind == .linear)
    }

    static func encode(_ path: VectorPath, size: CGSize, original: PXDShape?, info: PXDFormat.Info) throws -> [String: [UInt8]] {
        func wrap(_ value: Object) -> Object { ["version": 1, container: value] }
        func json(_ value: Any) throws -> [UInt8] { Array(try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])) }
        var result: [String: [UInt8]] = [:]
        if original?.path.nodes != path.nodes || original?.size != size {
            var bytes = header
            func point(_ p: CGPoint) {
                bytes += PXDFormat.Value.bigEndian(p.x)
                bytes += PXDFormat.Value.bigEndian(size.height - p.y)
            }
            bytes.append(77)
            point(path.nodes[0].point)
            for i in 1...path.nodes.count {
                let a = path.nodes[i - 1], b = path.nodes[i % path.nodes.count]
                if a.controlOut != nil || b.controlIn != nil {
                    bytes.append(67)
                    point(a.controlOut ?? a.point)
                    point(b.controlIn ?? b.point)
                    point(b.point)
                } else if i < path.nodes.count {
                    bytes.append(76)
                    point(b.point)
                }
            }
            bytes.append(69)
            let w = Double(size.width), h = Double(size.height)
            let geometry: [Any] = [1, ["p": [w / 2, h / 2], "S": [w, h], "b": 1] as Object]
            let storage = wrap(["bezierPath": wrap(["dataFromCGPath": Data(bytes).base64EncodedString()]),
                                "bezierPathBackingScale": 1, "geometry": geometry])
            let base = wrap(["backingStorage": storage, "compositingMode": 0, "identifier": UUID().uuidString, "geometry": geometry])
            let wrapper = wrap(["type": "base", "shapePathUnkeyedContainer": [base]])
            result[key] = try json(wrap(["pathCodableWrappers": [wrapper], "geometry": geometry,
                                         "identifier": UUID().uuidString, "contentIdentifier": UUID().uuidString]))
        }
        if let color = path.fill, original?.path.fill != color || original?.path.fillGradient != path.fillGradient
            || original?.path.gradientAngle != path.gradientAngle {
            func rgba(_ c: RGBAColor) -> [Double] { [c.red, c.green, c.blue, c.alpha] }
            var style: Object = ["i": [], "S": [], "s": [], "csr": 0]
            if let old = info[styles], let saved = unwrap(try? JSONSerialization.jsonObject(with: Data(old))) { style = saved }
            var fill: Object = ["id": UUID().uuidString, "E": 1, "V": 1, "C": 1, "B": "sourceOver", "o": 1, "fT": 0]
            fill["c"] = [1, ["m": 2, "csr": 0, "c": rgba(color)] as Object] as [Any]
            if let gradient = path.fillGradient {
                let line = path.gradientLine
                let stops = gradient.stops.map { [1, [rgba($0.color), $0.location] as [Any]] as [Any] }
                fill["fT"] = 1
                fill["gSP"] = [Double(line.start.x / size.width), Double(1 - line.start.y / size.height)]
                fill["gEP"] = [Double(line.end.x / size.width), Double(1 - line.end.y / size.height)]
                fill["g"] = [1, ["s": stops, "t": 0, "csr": 0, "m": Array(repeating: 0.5, count: max(0, stops.count - 1))] as Object] as [Any]
            }
            style["f"] = [[1, fill] as [Any]]
            result[styles] = try json([1, style] as [Any])
        }
        return result
    }
}
