import CoreGraphics
import Foundation

/// Photoshop's vector masks (`vmsk`, `vsms`): paths that hide what lies
/// outside them, drawn out as pixels so they can join the layer's mask.
package enum PSDVectorMask {
    package static func shape(_ layer: Layer, canvas: CGSize) -> [(key: String, data: [UInt8])]? {
        guard let paths = layer.vector?.paths, paths.count == 1, let path = paths.first,
              path.isClosed || (path.fill == nil && path.extraContours == nil),
              path.fill != nil || path.stroke != nil, path.fillPattern == nil, path.paints == nil, path.text == nil,
              layer.filters.isEmpty, layer.mask == nil, layer.effects.isEmpty else { return nil }
        let fill: (String, [UInt8])
        if let gradient = path.fillGradient, path.fill != nil {
            guard let data = gradientBlock(gradient, path: path, layer: layer) else { return nil }
            fill = ("GdFl", data)
        } else {
            let color = path.fill ?? .black
            guard color.alpha == 1 else { return nil }
            fill = ("SoCo", PSDDescriptor(classID: "null", items: [("Clr ", .rgb(color))]).versionedBytes)
        }
        var mask = PSDBinaryWriter()
        mask.uint32(3)
        mask.uint32(0)
        mask.uint16(6)
        mask.zeros(24)
        mask.uint16(8)
        mask.zeros(24)
        let transform = layer.affineTransform
        let contours = [path.nodes] + (path.extraContours ?? [])
        guard contours.count <= 1024 else { return nil }
        for (index, nodes) in contours.enumerated() {
            guard ((path.isClosed ? 3 : 2)...65535).contains(nodes.count) else { return nil }
            mask.uint16(path.isClosed ? 0 : 3)
            mask.uint16(nodes.count)
            mask.uint16(index == 0 ? 1 : 0)
            mask.zeros(20)
            for node in nodes {
                mask.uint16((path.isClosed ? 0 : 3) + (node.isSmooth ? 1 : 2))
                for point in [node.controlIn ?? node.point, node.point, node.controlOut ?? node.point] {
                    let p = point.applying(transform)
                    for value in [p.y / canvas.height, p.x / canvas.width] {
                        guard value.isFinite, abs(value) < 127 else { return nil }
                        mask.int32(Int((value * 16_777_216).rounded()))
                    }
                }
            }
        }
        guard let stroke = path.stroke else { return [fill, ("vmsk", mask.data)] }
        let style = path.strokeStyleOrDefault
        let width = path.strokeWidth * abs(layer.transform.scaleX)
        guard width.isFinite, width > 0, width <= 8192, abs(layer.transform.scaleX) == abs(layer.transform.scaleY),
              style.profile == .uniform, style.startArrow == .none, style.endArrow == .none else { return nil }
        let cap = style.dash == .dotted ? VectorStrokeStyle.Cap.round : style.cap
        let scale = abs(layer.transform.scaleX)
        let localWidth = path.isClosed && style.alignment != .center ? path.strokeWidth * 2 : path.strokeWidth
        let dashes = style.dashLengths(width: localWidth).map { $0 * scale }
        let ink = PSDDescriptor(classID: "solidColorLayer", items: [("Clr ", .rgb(stroke))])
        let descriptor = PSDDescriptor(classID: "strokeStyle", items: [
            ("strokeStyleVersion", .integer(2)), ("strokeEnabled", .bool(true)), ("fillEnabled", .bool(path.fill != nil)),
            ("strokeStyleLineWidth", .unit("#Pxl", width)), ("strokeStyleLineDashOffset", .unit("#Pnt", style.dashPhase * scale)),
            ("strokeStyleMiterLimit", .double(10)),
            ("strokeStyleLineCapType", .enumerated(type: "strokeStyleLineCapType", value: "strokeStyle" + cap.rawValue.capitalized + "Cap")),
            ("strokeStyleLineJoinType", .enumerated(type: "strokeStyleLineJoinType", value: "strokeStyle" + style.join.rawValue.capitalized + "Join")),
            ("strokeStyleLineAlignment", .enumerated(type: "strokeStyleLineAlignment", value: "strokeStyleAlign" + style.alignment.rawValue.capitalized)),
            ("strokeStyleScaleLock", .bool(false)), ("strokeStyleStrokeAdjust", .bool(false)),
            ("strokeStyleLineDashSet", .list(dashes.map { .unit("#Nne", $0 / width) })),
            ("strokeStyleBlendMode", .enumerated(type: "BlnM", value: "Nrml")),
            ("strokeStyleOpacity", .unit("#Prc", stroke.alpha * 100)), ("strokeStyleContent", .descriptor(ink)),
            ("strokeStyleResolution", .double(72))
        ])
        return [("vsms", mask.data), ("vstk", descriptor.versionedBytes), ("vscg", Array(fill.0.utf8) + fill.1)]
    }

    package static func strokedPath(_ block: [UInt8], fill: [UInt8], mask: [UInt8], canvas: CGSize) -> VectorPath? {
        var reader = BigEndianReader(bytes: block)
        guard (try? reader.uint32()) == 16, let descriptor = try? PSDDescriptor.read(&reader) else { return nil }
        let enabled = descriptor["strokeEnabled"]?.bool ?? true
        let filled = descriptor["fillEnabled"]?.bool ?? true
        let data = Array(fill.dropFirst(4))
        var path: VectorPath
        if filled && fill.starts(with: "GdFl".utf8) {
            guard let shape = gradientPath(data, mask: mask, canvas: canvas) else { return nil }
            path = shape
        } else {
            var color = RGBAColor.black
            if filled {
                var source = BigEndianReader(bytes: data)
                guard fill.starts(with: "SoCo".utf8), (try? source.uint32()) == 16,
                      let paint = try? PSDDescriptor.read(&source), let value = paint["Clr "]?.color else { return nil }
                color = value
            }
            guard let shape = solidPath(mask, color: color, canvas: canvas, allowOpen: !filled) else { return nil }
            path = shape
            if !filled { path.fill = nil }
        }
        if !enabled { return filled ? path : nil }
        let resolution = descriptor["strokeStyleResolution"]?.number ?? 72
        func pixels(_ value: PSDDescriptor.Value?, unit: Double) -> Double? {
            switch value {
            case .unit("#Pxl", let x): return x
            case .unit("#Pnt", let x): return x * resolution / 72
            case .unit("#Nne", let x), .double(let x): return x * unit
            default: return nil
            }
        }
        guard let width = pixels(descriptor["strokeStyleLineWidth"], unit: 1), width > 0, width <= 8192,
              (descriptor["strokeStyleBlendMode"]?.enumValue ?? "Nrml") == "Nrml",
              let ink = descriptor["strokeStyleContent"]?.descriptor?["Clr "]?.color else { return nil }
        let opacity = descriptor["strokeStyleOpacity"]?.number ?? 100
        guard (0...100).contains(opacity),
              let cap = VectorStrokeStyle.Cap.allCases.first(where: { "strokeStyle" + $0.rawValue.capitalized + "Cap" == descriptor["strokeStyleLineCapType"]?.enumValue }),
              let join = VectorStrokeStyle.Join.allCases.first(where: { "strokeStyle" + $0.rawValue.capitalized + "Join" == descriptor["strokeStyleLineJoinType"]?.enumValue }),
              let alignment = VectorStrokeStyle.Alignment.allCases.first(where: { "strokeStyleAlign" + $0.rawValue.capitalized == descriptor["strokeStyleLineAlignment"]?.enumValue })
        else { return nil }
        var style = VectorStrokeStyle(cap: cap, join: join, alignment: alignment)
        if let dashes = descriptor["strokeStyleLineDashSet"]?.list, !dashes.isEmpty {
            let w = max(1, path.isClosed && alignment != .center ? 2 * width : width)
            let lengths = dashes.compactMap { pixels($0, unit: width) }
            let phase = pixels(descriptor["strokeStyleLineDashOffset"], unit: width) ?? 0
            guard lengths.count == dashes.count, style.setDash(lengths, phase: phase, width: w) else { return nil }
        }
        path.strokeStyle = style
        path.stroke = ink.withAlpha(opacity / 100)
        path.strokeWidth = width
        guard path.bounds.width <= Double(Bitmap.maximumDimension), path.bounds.height <= Double(Bitmap.maximumDimension) else { return nil }
        return path
    }

    private static let kinds: [PaintGradient.Kind: String] = [
        .linear: "Lnr ", .radial: "Rdl ", .reflected: "Rflc", .angular: "Angl", .diamond: "Dmnd"
    ]

    private static func gradientBlock(_ gradient: PaintGradient, path: VectorPath, layer: Layer) -> [UInt8]? {
        guard let kind = kinds[gradient.kind], gradient.stops.count <= 4097 else { return nil }
        let transform = layer.affineTransform
        let sx = layer.transform.scaleX, sy = layer.transform.scaleY
        guard sx != 0, sy != 0, abs(sx) == abs(sy) || gradient.kind == .linear || gradient.kind == .reflected,
              gradient.kind != .angular || sx * sy > 0 else { return nil }
        var shape = path
        shape.nodes = path.nodes.map { $0.mapped(transform) }
        shape.extraContours = path.extraContours?.map { nodes in nodes.map { $0.mapped(transform) } }
        let box = shape.cgPath.boundingBoxOfPath
        guard box.width > 0, box.height > 0 else { return nil }
        let line = path.gradientLine
        let start = line.start.applying(transform), end = line.end.applying(transform)
        let linear = gradient.kind == .linear
        let center = linear ? CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2) : start
        let x = (center.x - box.midX) * 100 / box.width
        let y = (center.y - box.midY) * 100 / box.height
        var dx = end.x - start.x, dy = end.y - start.y
        if abs(sx) != abs(sy) {
            // Nonuniform scaling transforms the gradient normal by the inverse transpose.
            let inverse = transform.inverted()
            let u = line.end.x - line.start.x, v = line.end.y - line.start.y
            let nx = inverse.a * u + inverse.b * v, ny = inverse.c * u + inverse.d * v
            let factor = (u * u + v * v) / (nx * nx + ny * ny)
            dx = nx * factor
            dy = ny * factor
        }
        let length = hypot(dx, dy)
        let span = (abs(dx) * box.width + abs(dy) * box.height) / length
        let scale = length * (linear ? 100 : 200) / span
        let angle = path.gradientPlacement == nil && layer.transform.rotation == 0 && sx == sy && sx > 0
            ? path.gradientAngle ?? 0 : atan2(-dy, dx) * 180 / .pi
        guard angle.isFinite, scale.isFinite, scale > 0, x.isFinite, y.isFinite else { return nil }
        let offset = PSDDescriptor(classID: "Pnt ", items: [("Hrzn", .unit("#Prc", x)), ("Vrtc", .unit("#Prc", y))])
        var colors: [PSDDescriptor.Value] = [], alphas: [PSDDescriptor.Value] = []
        var previous = -1
        for stop in gradient.sortedStops {
            guard (0...1).contains(stop.location), (0...1).contains(stop.color.alpha) else { return nil }
            let location = Int((stop.location * 4096).rounded())
            guard location > previous else { return nil }
            previous = location
            let position: [(key: String, value: PSDDescriptor.Value)] = [
                ("Lctn", .integer(Int32(location))), ("Mdpn", .integer(50))
            ]
            colors.append(.descriptor(PSDDescriptor(classID: "Clrt", items: position + [
                ("Clr ", .rgb(stop.color)), ("Type", .enumerated(type: "Clry", value: "UsrS"))
            ])))
            alphas.append(.descriptor(PSDDescriptor(classID: "TrnS", items: position + [
                ("Opct", .unit("#Prc", stop.color.alpha * 100))
            ])))
        }
        let ramp = PSDDescriptor(classID: "Grdn", name: "Gradient", items: [
            ("Nm  ", .text("Easel")), ("GrdF", .enumerated(type: "GrdF", value: "CstS")),
            ("Intr", .double(4096)), ("Clrs", .list(colors)), ("Trns", .list(alphas))
        ])
        return PSDDescriptor(classID: "null", items: [
            ("Grad", .descriptor(ramp)), ("Type", .enumerated(type: "GrdT", value: kind)),
            ("Angl", .unit("#Ang", angle)), ("Scl ", .unit("#Prc", scale)), ("Ofst", .descriptor(offset)),
            ("Algn", .bool(true)), ("Rvrs", .bool(false)), ("Dthr", .bool(false))
        ]).versionedBytes
    }

    package static func gradientPath(_ block: [UInt8], mask: [UInt8]?, canvas: CGSize) -> VectorPath? {
        var reader = BigEndianReader(bytes: block)
        guard (try? reader.uint32()) == 16, let settings = try? PSDDescriptor.read(&reader),
              let kind = kinds.first(where: { $0.value == (settings["Type"]?.enumValue ?? "Lnr ") })?.key,
              let ramp = settings["Grad"]?.descriptor, ramp["GrdF"]?.enumValue != "ClNs",
              let colors = ramp["Clrs"]?.list, (2...4097).contains(colors.count) else { return nil }
        let angle = settings["Angl"]?.number ?? 90
        let alphas = ramp["Trns"]?.list ?? []
        guard angle.isFinite, alphas.count <= 4097 else { return nil }
        var opacity: [Int: Double] = [:]
        var alphaMidpoints: [Int: Double] = [:], colorMidpoints: [Int: Double] = [:]
        for entry in alphas {
            guard let stop = entry.descriptor, let value = stop["Opct"]?.number, (0...100).contains(value),
                  let position = stop["Lctn"]?.number.flatMap(Int.init(exactly:)), (0...4096).contains(position),
                  (0...100).contains(stop["Mdpn"]?.number ?? 50), opacity[position] == nil else { return nil }
            alphaMidpoints[position] = min(99, max(1, stop["Mdpn"]?.number ?? 50)) / 100
            opacity[position] = value / 100
        }
        var rgb: [Int: RGBAColor] = [:]
        for entry in colors {
            guard let stop = entry.descriptor, let color = stop["Clr "]?.color,
                  (stop["Type"]?.enumValue ?? "UsrS") == "UsrS",
                  let position = stop["Lctn"]?.number.flatMap(Int.init(exactly:)), (0...4096).contains(position),
                  (0...100).contains(stop["Mdpn"]?.number ?? 50), rgb[position] == nil else { return nil }
            colorMidpoints[position] = min(99, max(1, stop["Mdpn"]?.number ?? 50)) / 100
            rgb[position] = color
        }
        let reversed = settings["Rvrs"]?.bool == true
        let colorKeys = rgb.keys.sorted(), alphaKeys = opacity.keys.sorted()
        var positions = Set(rgb.keys).union(opacity.keys)
        func insertMidpoints(_ keys: [Int], _ midpoints: [Int: Double]) {
            for (a, b) in zip(keys, keys.dropFirst()) {
                guard let m = midpoints[a], m != 0.5 else { continue }
                positions.insert(a + Int((Double(b - a) * m).rounded()))
            }
        }
        insertMidpoints(colorKeys, colorMidpoints)
        insertMidpoints(alphaKeys, alphaMidpoints)
        var ci = 0, ai = 0
        func blend(_ keys: [Int], _ midpoints: [Int: Double], _ i: inout Int, _ x: Int) -> (Int, Int, Double) {
            while i + 1 < keys.count, keys[i + 1] <= x { i += 1 }
            let a = keys[i], b = keys[min(i + 1, keys.count - 1)]
            let t = Double(max(0, x - a)) / Double(max(1, b - a))
            let m = midpoints[a] ?? 0.5
            return (a, b, t < m ? 0.5 * t / m : 0.5 + 0.5 * (t - m) / (1 - m))
        }
        var stops: [PaintGradient.Stop] = []
        for x in positions.sorted() {
            let (a, b, t) = blend(colorKeys, colorMidpoints, &ci, x)
            guard let lo = rgb[a], let hi = rgb[b] else { return nil }
            var color = RGBAColor(red: lo.red + t * (hi.red - lo.red), green: lo.green + t * (hi.green - lo.green),
                                  blue: lo.blue + t * (hi.blue - lo.blue))
            if !alphaKeys.isEmpty {
                let (l, r, u) = blend(alphaKeys, alphaMidpoints, &ai, x)
                guard let left = opacity[l], let right = opacity[r] else { return nil }
                color.alpha = left + u * (right - left)
            }
            stops.append(.init(location: Double(reversed ? 4096 - x : x) / 4096, color: color))
        }
        if reversed { stops.reverse() }
        guard let first = stops.first, var path = solidPath(mask, color: first.color, canvas: canvas) else { return nil }
        path.fillGradient = PaintGradient(kind: kind, stops: stops)
        path.gradientAngle = angle
        let scale = (settings["Scl "]?.number ?? 100) / 100
        let x = (settings["Ofst"]?.descriptor?["Hrzn"]?.number ?? 0) / 100
        let y = (settings["Ofst"]?.descriptor?["Vrtc"]?.number ?? 0) / 100
        let aligned = settings["Algn"]?.bool ?? true
        guard scale.isFinite, scale > 0, x.isFinite, y.isFinite else { return nil }
        if !aligned || abs(scale - 1) > 1e-10 || abs(x) > 1e-10 || abs(y) > 1e-10 {
            let bounds = path.cgPath.boundingBoxOfPath
            guard bounds.width > 0, bounds.height > 0 else { return nil }
            let box = aligned ? bounds : CGRect(origin: .zero, size: canvas)
            let radians = angle * .pi / 180
            let dx = cos(radians), dy = -sin(radians)
            let half = (abs(dx) * box.width + abs(dy) * box.height) * scale / 2
            func relative(_ t: Double) -> CGPoint {
                CGPoint(x: (box.midX - bounds.minX + box.width * x + dx * half * t) / bounds.width,
                        y: (box.midY - bounds.minY + box.height * y + dy * half * t) / bounds.height)
            }
            let start = relative(kind == .linear ? -1 : 0), end = relative(1)
            guard [start.x, start.y, end.x, end.y].allSatisfy({ $0.isFinite }) else { return nil }
            path.gradientPlacement = .init(start: start, end: end)
        }
        return path
    }

    package static func solidPath(_ block: [UInt8]?, color: RGBAColor, canvas: CGSize, allowOpen: Bool = false) -> VectorPath? {
        guard let block else {
            let corners = [CGPoint.zero, CGPoint(x: canvas.width, y: 0),
                           CGPoint(x: canvas.width, y: canvas.height), CGPoint(x: 0, y: canvas.height)]
            return VectorPath(nodes: corners.map { VectorNode(point: $0) }, isClosed: true, fill: color, strokeWidth: 0)
        }
        var reader = BigEndianReader(bytes: block)
        guard (try? reader.uint32()) == 3, (try? reader.uint32()) == 0 else { return nil }
        var count = 0
        var closed = true
        var nodes: [VectorNode] = []
        var contours: [[VectorNode]] = []
        func point() throws -> CGPoint {
            let y = Double(try reader.int32()) * canvas.height / 16_777_216
            let x = Double(try reader.int32()) * canvas.width / 16_777_216
            return CGPoint(x: x, y: y)
        }
        while reader.remaining >= 26 {
            guard let selector = try? reader.uint16() else { return nil }
            switch selector {
            case 6: try? reader.skip(24)
            case 8:
                guard (try? reader.uint16()) == 0 else { return nil }
                try? reader.skip(22)
            case 0, 3:
                guard closed, selector == 0 || (allowOpen && count == 0) else { return nil }
                closed = selector == 0
                guard count == nodes.count, contours.count < 1023, let length = try? reader.uint16(), length >= (closed ? 3 : 2),
                      let operation = try? reader.int16(), count == 0 ? operation == 1 : (operation == 0 || operation == -1)
                else { return nil }
                if count > 0 { contours.append(nodes); nodes = [] }
                count = Int(length)
                try? reader.skip(20)
            case 1, 2, 4, 5:
                guard closed == (selector <= 2), nodes.count < count, let before = try? point(), let anchor = try? point(), let after = try? point() else { return nil }
                nodes.append(VectorNode(point: anchor, controlIn: before == anchor ? nil : before,
                                        controlOut: after == anchor ? nil : after, isSmooth: selector == 1 || selector == 4))
            default: return nil
            }
        }
        guard count >= (closed ? 3 : 2), nodes.count == count, reader.remaining == 0 else { return nil }
        contours.append(nodes)
        let path = VectorPath(nodes: contours[0], isClosed: closed,
                              extraContours: contours.count > 1 ? Array(contours.dropFirst()) : nil, fill: color, strokeWidth: 0)
        guard path.bounds.width <= Double(Bitmap.maximumDimension), path.bounds.height <= Double(Bitmap.maximumDimension) else { return nil }
        return path
    }

    private struct Knot {
        var preceding: CGPoint
        var anchor: CGPoint
        var leaving: CGPoint
    }

    private struct Subpath {
        var knots: [Knot] = []
        var isClosed: Bool
        /// How it joins the shape so far: 0 exclude, 1 combine, 2 subtract,
        /// 3 intersect, -1 part of the subpath before it.
        var operation: Int
    }

    /// How much each canvas pixel shows, 0...255, top row first; nil when
    /// the mask is turned off or cannot be read.
    package static func coverage(_ block: [UInt8], width: Int, height: Int) -> [UInt8]? {
        var reader = BigEndianReader(bytes: block)
        guard width > 0, height > 0, (try? reader.uint32()) == 3, let flags = try? reader.uint32(), flags & 0x04 == 0
        else { return nil }
        var subpaths: [Subpath] = []
        var startsFilled = false
        func point() throws -> CGPoint {
            // Fixed point, 8.24, as fractions of the canvas, y first.
            let y = Double(try reader.int32()) / 16_777_216
            let x = Double(try reader.int32()) / 16_777_216
            return CGPoint(x: x * Double(width), y: y * Double(height))
        }
        while reader.remaining >= 26 {
            guard let selector = try? reader.uint16() else { break }
            let start = reader.offset
            switch selector {
            case 0, 3:
                _ = try? reader.uint16()
                let operation = Int((try? reader.int16()) ?? 1)
                subpaths.append(Subpath(isClosed: selector == 0, operation: operation))
            case 1, 2, 4, 5:
                guard !subpaths.isEmpty, let preceding = try? point(), let anchor = try? point(), let leaving = try? point() else { break }
                subpaths[subpaths.count - 1].knots.append(Knot(preceding: preceding, anchor: anchor, leaving: leaving))
            case 8:
                startsFilled = ((try? reader.uint16()) ?? 0) == 1
            default:
                break
            }
            guard reader.seek(to: start + 24) else { break }
        }

        // Subpaths that belong together are drawn as one.
        var groups: [[Subpath]] = []
        for subpath in subpaths {
            if subpath.operation == -1, !groups.isEmpty { groups[groups.count - 1].append(subpath) } else { groups.append([subpath]) }
        }
        let count = width * height
        var mask = [Float](repeating: startsFilled && groups.isEmpty ? 1 : 0, count: count)
        for (index, group) in groups.enumerated() {
            let path = CGMutablePath()
            for subpath in group where subpath.knots.count > 1 {
                let knots = subpath.knots
                path.move(to: knots[0].anchor)
                for i in 1..<knots.count {
                    path.addCurve(to: knots[i].anchor, control1: knots[i - 1].leaving, control2: knots[i].preceding)
                }
                if subpath.isClosed {
                    path.addCurve(to: knots[0].anchor, control1: knots[knots.count - 1].leaving, control2: knots[0].preceding)
                    path.closeSubpath()
                }
            }
            let plane = Bitmap.mask(for: path, width: width, height: height)
            let operation = group.first?.operation ?? 1
            // A first shape that cuts away cuts from everything.
            if index == 0, operation == 2 || operation == 3 { mask = mask.map { 1 - $0 } }
            for pixel in 0..<count {
                let m = mask[pixel], p = Float(plane[pixel]) / 255
                switch operation {
                case 0: mask[pixel] = m + p - 2 * m * p
                case 2: mask[pixel] = max(0, m - p)
                case 3: mask[pixel] = m * p
                default: mask[pixel] = m + p - m * p
                }
            }
        }
        if flags & 0x01 != 0 { mask = mask.map { 1 - $0 } }
        return mask.map { UInt8((min(max($0, 0), 1) * 255).rounded()) }
    }
}
