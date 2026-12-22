import CoreGraphics
import Foundation

package struct PrecisionRaster: Codable, Sendable {
    let mode: Int
    let depth: Int
    let planes: [Data]
    let profile: Data?
    package var exposure = 0.0
    package var gains = [Double](repeating: 0, count: 4)

    package var label: String {
        let model = mode == 1 ? "Gray" : mode == 4 ? "CMYK" : "RGB"
        return "\(model) · \(depth) bit"
    }

    package var components: [String] {
        mode == 1 ? ["Gray"] : mode == 4 ? ["C", "M", "Y", "K"] : ["R", "G", "B"]
    }

    func matches(width: Int, height: Int) -> Bool {
        guard [1, 3, 4].contains(mode), [8, 16, 32].contains(depth), mode != 3 || depth != 8,
              (mode...mode + 1).contains(planes.count), gains.count == 4,
              gains.allSatisfy({ (-8...8).contains($0) }), (-8...8).contains(exposure) else { return false }
        return planes.allSatisfy { $0.count == width * height * (depth / 8) }
    }

    func sample(_ bytes: [UInt8], _ i: Int) -> Double {
        if depth == 8 { return Double(bytes[i]) / 255 }
        if depth == 16 { return Double(Int(bytes[i * 2]) * 256 + Int(bytes[i * 2 + 1])) / 65535 }
        let p = i * 4
        let high = UInt32(bytes[p]) << 24 | UInt32(bytes[p + 1]) << 16
        let low = UInt32(bytes[p + 2]) << 8 | UInt32(bytes[p + 3])
        let value = Float(bitPattern: high | low)
        return value.isFinite ? Double(value) : 0
    }

    func store(_ value: Double, in bytes: inout [UInt8], at i: Int) {
        if depth == 32 {
            let bits = Float(min(Double(Float.greatestFiniteMagnitude), max(-Double(Float.greatestFiniteMagnitude), value))).bitPattern
            for j in 0..<4 { bytes[i * 4 + j] = UInt8(truncatingIfNeeded: bits >> (24 - j * 8)) }
        } else {
            let unit = max(0, min(1, value))
            if depth == 8 {
                bytes[i] = UInt8((unit * 255).rounded())
            } else {
                let sample = Int((unit * 65535).rounded())
                bytes[i * 2] = UInt8(sample >> 8)
                bytes[i * 2 + 1] = UInt8(truncatingIfNeeded: sample)
            }
        }
    }

    func developed() -> [[UInt8]] {
        var result = planes.map { [UInt8]($0) }
        let count = result[0].count / (depth / 8)
        for c in 0..<mode where exposure != 0 || gains[c] != 0 {
            let gain = pow(2, gains[c])
            let light = pow(2, exposure / (depth == 32 ? 1 : 2.2) / (mode == 4 ? 2 : 1))
            for i in 0..<count {
                let original = sample(result[c], i)
                let adjusted = mode == 4 ? 1 - (1 - original) * gain : original * gain
                store(adjusted * light, in: &result[c], at: i)
            }
        }
        if result.count == mode {
            var alpha = [UInt8](repeating: 255, count: result[0].count)
            if depth == 32 {
                for i in 0..<count { store(1, in: &alpha, at: i) }
            }
            result.append(alpha)
        }
        return result
    }

    package func adjusting(width: Int, height: Int, delta: Double, channel: Int? = nil, reset: Bool = false) -> LayerImage? {
        guard delta.isFinite, matches(width: width, height: height) else { return nil }
        var next = self
        if reset {
            next.exposure = 0
            next.gains = [Double](repeating: 0, count: 4)
        } else if let channel {
            guard (0..<mode).contains(channel) else { return nil }
            next.gains[channel] = min(8, max(-8, gains[channel] + delta))
        } else {
            next.exposure = min(8, max(-8, exposure + delta))
        }
        guard let preview = PSDReader.preview(next, width: width, height: height) else { return nil }
        return LayerImage(preview, precision: next)
    }
}

struct PrecisionStack {
    struct Entry {
        let layer: Layer
        let rect: CGRect
        var x: Int { Int(rect.minX) }
        var y: Int { Int(rect.minY) }
        let planes: [[UInt8]]
        let mask: [UInt8]?
    }

    let format: PrecisionRaster
    let entries: [UUID: Entry]
    let groupMasks: [UUID: [UInt8]]

    private static func outputFormat(_ layers: [Layer]) -> PrecisionRaster? {
        let sources = layers.compactMap { $0.image.precision }
        guard let deepest = sources.max(by: { $0.depth < $1.depth }) else { return nil }
        guard deepest.mode == 1, deepest.depth > 8,
              deepest.profile == nil || deepest.depth == 16 && GrayToneCurve(deepest.profile) != nil else { return deepest }
        let rgb = PrecisionRaster(mode: 3, depth: deepest.depth, planes: [], profile: nil)
        if sources.contains(where: { $0.mode == 3 }) { return rgb }
        for layer in layers where layer.image.precision == nil {
            guard let pixels = Bitmap.pixels(of: layer.image.cgImage) else { return nil }
            let bytes = pixels.bytes
            for i in stride(from: 0, to: bytes.count, by: 4) where bytes[i + 3] > 0 {
                if bytes[i] != bytes[i + 1] || bytes[i] != bytes[i + 2] { return rgb }
            }
        }
        return deepest
    }

    init?(_ composition: Composition) {
        guard let first = Self.outputFormat(composition.layers),
              composition.groups.allSatisfy({ Self.supports($0.blendMode ?? .normal) }),
              composition.channels.count + first.mode + 1 <= 56 else { return nil }
        var layers: [UUID: Entry] = [:]
        for layer in composition.layers {
            let image = layer.image
            guard layer.vector == nil, layer.text == nil, layer.adjustment == nil, layer.smartObject == nil,
                  layer.missingLink == nil, layer.filters.isEmpty, layer.effects.isEmpty,
                  Self.supports(layer.blendMode), let placement = PrecisionPlacement(layer),
                  let planes = Self.planes(image, format: first) else { return nil }
            var mask: [UInt8]?
            if let value = layer.mask {
                guard value.image.size == image.size, let pixels = Bitmap.pixels(of: value.image.cgImage) else { return nil }
                if let retained = value.image.precision, retained.depth <= first.depth, retained.mode == 1,
                   retained.matches(width: image.width, height: image.height) {
                    mask = Self.promote(Array(retained.planes[0]), from: retained, to: first, color: false)
                } else {
                    let alpha = stride(from: 3, to: pixels.bytes.count, by: 4).map { pixels.bytes[$0] }
                    mask = Self.expanded(alpha, format: first)
                }
            }
            let placed = placement.render(first, planes: planes, mask: mask)
            layers[layer.id] = Entry(layer: layer, rect: placement.rect, planes: placed.planes, mask: placed.mask)
        }
        var masks: [UUID: [UInt8]] = [:]
        for group in composition.groups {
            guard let mask = group.mask else { continue }
            if let retained = mask.image.precision, retained.depth <= first.depth, retained.mode == 1,
               retained.matches(width: mask.image.width, height: mask.image.height) {
                var layer = Layer(name: group.name, image: mask.image, canvasSize: composition.size)
                layer.transform = mask.transform
                guard let placement = PrecisionPlacement(layer, frame: CGRect(origin: .zero, size: composition.size)) else { return nil }
                let plane = Self.promote(Array(retained.planes[0]), from: retained, to: first, color: false)
                masks[group.id] = placement.render(first, planes: [plane], mask: nil, singlePlane: true).planes[0]
            } else {
                guard let pixels = Bitmap.pixels(of: mask.canvasImage(size: composition.size)) else { return nil }
                let alpha = stride(from: 3, to: pixels.bytes.count, by: 4).map { pixels.bytes[$0] }
                masks[group.id] = Self.expanded(alpha, format: first)
            }
        }
        groupMasks = masks
        format = first
        entries = layers
    }

    private static func promote(_ plane: [UInt8], from source: PrecisionRaster, to format: PrecisionRaster, color: Bool) -> [UInt8] {
        guard source.depth != format.depth else { return plane }
        let count = plane.count / (source.depth / 8)
        var result = [UInt8](repeating: 0, count: count * (format.depth / 8))
        for i in 0..<count {
            let value = source.sample(plane, i)
            format.store(color && format.depth == 32 ? pow(value, 2.2) : value, in: &result, at: i)
        }
        return result
    }

    private static func planes(_ image: LayerImage, format: PrecisionRaster) -> [[UInt8]]? {
        if let source = image.precision {
            let expandGray = source.mode == 1 && format.mode == 3 && format.profile == nil
            guard source.matches(width: image.width, height: image.height) else { return nil }
            if expandGray, source.depth <= 16, let curve = GrayToneCurve(source.profile) {
                let planes = source.developed()
                let count = image.width * image.height
                var gray = [UInt8](repeating: 0, count: count * (format.depth / 8))
                for i in 0..<count {
                    let value = curve.srgb(source.sample(planes[0], i))
                    format.store(format.depth == 32 ? pow(value, 2.2) : value, in: &gray, at: i)
                }
                let alpha = promote(planes[1], from: source, to: format, color: false)
                return [gray, gray, gray, alpha]
            }
            guard source.mode == format.mode || expandGray, source.profile == format.profile else { return nil }
            var planes = source.developed()
            if source.depth != format.depth {
                planes = planes.enumerated().map { promote($1, from: source, to: format, color: $0 < source.mode) }
            }
            return expandGray ? [planes[0], planes[0], planes[0], planes[1]] : planes
        }
        var space = Bitmap.colorSpace
        let curve = format.mode == 1 && format.depth <= 16 ? GrayToneCurve(format.profile) : nil
        let press = format.mode == 4 ? CMYKProfile(format.profile) : nil
        if press?.canSeparate == true {
            guard let srgb = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            space = srgb
        } else if let profile = format.profile, curve == nil {
            guard format.mode == 3, let rgb = CGColorSpace(iccData: profile as CFData) else { return nil }
            space = rgb
        }
        guard let pixels = PSDWriter.pixels(of: image.cgImage, in: space) else { return nil }
        let count = image.width * image.height
        var planes = [[UInt8]](repeating: [UInt8](repeating: 0, count: count * (format.depth / 8)), count: format.mode + 1)
        for i in 0..<count {
            let alpha = Double(pixels.bytes[i * 4 + 3])
            guard alpha > 0 else { continue }
            let red = min(1, Double(pixels.bytes[i * 4]) / alpha)
            let green = min(1, Double(pixels.bytes[i * 4 + 1]) / alpha)
            let blue = min(1, Double(pixels.bytes[i * 4 + 2]) / alpha)
            if format.mode == 1, red != green || red != blue { return nil }
            if let curve {
                format.store(curve.encoded(PixelFilters.srgbToLinear(red)), in: &planes[0], at: i)
                format.store(alpha / 255, in: &planes[1], at: i)
                continue
            }
            let rgb = SIMD3(red, green, blue)
            if let ink = press?.ink(srgb: rgb) {
                for c in 0..<4 { format.store(1 - ink[c], in: &planes[c], at: i) }
                format.store(alpha / 255, in: &planes[4], at: i)
                continue
            }
            let paper = format.mode == 4 ? max(red, green, blue) : 1
            for channel in 0..<min(3, format.mode) {
                let value = paper > 0 ? rgb[channel] / paper : 1
                format.store(format.depth == 32 ? pow(value, 2.2) : value, in: &planes[channel], at: i)
            }
            if format.mode == 4 { format.store(paper, in: &planes[3], at: i) }
            format.store(alpha / 255, in: &planes[format.mode], at: i)
        }
        return planes
    }

    func samples(for channel: SavedChannel) -> [UInt8] {
        if let source = channel.sampleFormat {
            return Self.promote(Array(source.planes[0]), from: source, to: format, color: false)
        }
        return Self.expanded(channel.isSpot ? channel.samples.map { 255 - $0 } : Array(channel.samples), format: format)
    }

    private static func expanded(_ bytes: [UInt8], format: PrecisionRaster) -> [UInt8] {
        if format.depth == 8 { return bytes }
        var result = [UInt8](repeating: 0, count: bytes.count * (format.depth / 8))
        for i in bytes.indices { format.store(Double(bytes[i]) / 255, in: &result, at: i) }
        return result
    }

    private static func supports(_ mode: LayerBlendMode) -> Bool {
        switch mode {
        case .normal, .multiply, .screen, .darken, .lighten, .difference, .exclusion, .overlay, .hardLight,
             .softLight, .colorBurn, .colorDodge, .plusLighter, .plusDarker, .vividLight, .linearLight,
             .pinLight, .hardMix, .subtract, .divide: return true
        default: return false
        }
    }

    private static func blend(_ mode: LayerBlendMode, _ base: Double, _ source: Double) -> Double {
        switch mode {
        case .multiply: return base * source
        case .screen: return base + source - base * source
        case .darken: return min(base, source)
        case .lighten: return max(base, source)
        case .difference: return abs(base - source)
        case .exclusion: return base + source - 2 * base * source
        case .overlay: return base <= 0.5 ? 2 * base * source : 1 - 2 * (1 - base) * (1 - source)
        case .hardLight: return blend(.overlay, source, base)
        case .softLight:
            if source <= 0.5 { return base - (1 - 2 * source) * base * (1 - base) }
            let d = base <= 0.25 ? ((16 * base - 12) * base + 4) * base : sqrt(base)
            return base + (2 * source - 1) * (d - base)
        case .colorBurn: return base >= 1 ? 1 : source <= 0 ? 0 : max(1 - (1 - base) / source, 0)
        case .colorDodge: return base <= 0 ? 0 : source >= 1 ? 1 : min(base / (1 - source), 1)
        case .plusDarker: return max(0, base + source - 1)
        case .plusLighter: return min(1, base + source)
        case .vividLight: return source <= 0.5 ? blend(.colorBurn, base, 2 * source) : blend(.colorDodge, base, 2 * source - 1)
        case .linearLight: return min(1, max(0, base + 2 * source - 1))
        case .pinLight: return source <= 0.5 ? min(base, 2 * source) : max(base, 2 * source - 1)
        case .hardMix: return base + source >= 1 ? 1 : 0
        case .subtract: return max(0, base - source)
        case .divide: return source <= 0 ? (base <= 0 ? 0 : 1) : min(base / source, 1)
        default: return source
        }
    }

    private struct Sample {
        var color = SIMD4<Double>.zero
        var alpha = 0.0
    }

    private struct Source {
        let x: Int
        let y: Int
        let width: Int
        let height: Int
        let opacity: Double
        let mode: LayerBlendMode
        let planes: [[UInt8]]
        let mask: [UInt8]?

        init(_ entry: Entry, layer: Layer) {
            x = entry.x
            y = entry.y
            width = Int(entry.rect.width)
            height = Int(entry.rect.height)
            opacity = layer.opacity * layer.fillOpacity
            mode = layer.blendMode
            planes = entry.planes
            mask = layer.mask?.isEnabled == true ? entry.mask : nil
        }
    }

    private enum Node {
        case layer(Source, [Source])
        case group([Node], Double, LayerBlendMode, [UInt8]?)
        case faded([Node], Double)
    }

    private func nodes(_ items: [DrawItem]) -> [Node] {
        var result: [Node] = []
        var pending: [Layer] = []
        func flush() {
            for unit in pending.clippingUnits where unit.base.isVisible && unit.base.opacity > 0 {
                guard let base = entries[unit.base.id] else { continue }
                let clipped = unit.clipped.compactMap { layer -> Source? in
                    guard layer.isVisible, layer.opacity > 0, let entry = entries[layer.id] else { return nil }
                    return Source(entry, layer: layer)
                }
                result.append(.layer(Source(base, layer: unit.base), clipped))
            }
            pending.removeAll(keepingCapacity: true)
        }
        for item in items {
            switch item {
            case .layer(let layer): pending.append(layer)
            case .group(let group, let children):
                guard group.isVisible, group.opacity > 0 else { continue }
                flush()
                let mask = group.activeMask == nil ? nil : groupMasks[group.id]
                result.append(.group(nodes(children), group.opacity, group.blendMode ?? .normal, mask))
            case .faded(let group, let children):
                guard group.isVisible, group.opacity > 0 else { continue }
                flush()
                result.append(.faded(nodes(children), group.opacity))
            }
        }
        flush()
        return result
    }

    private func read(_ source: Source, x: Int, y: Int) -> Sample {
        let u = x - source.x, v = y - source.y
        guard u >= 0, v >= 0, u < source.width, v < source.height else { return Sample() }
        let i = v * source.width + u
        var alpha = format.sample(source.planes[format.mode], i) * source.opacity
        if let mask = source.mask { alpha *= format.sample(mask, i) }
        guard alpha > 0 else { return Sample() }
        var sample = Sample(alpha: min(1, alpha))
        for c in 0..<format.mode { sample.color[c] = format.sample(source.planes[c], i) }
        return sample
    }

    private func composite(_ top: Sample, over bottom: Sample, mode: LayerBlendMode) -> Sample {
        guard top.alpha > 0 else { return bottom }
        guard bottom.alpha > 0 else { return top }
        var color = top.color
        if mode != .normal {
            for c in 0..<format.mode {
                let mixed = Self.blend(mode, bottom.color[c], top.color[c])
                color[c] += bottom.alpha * (mixed - top.color[c])
            }
        }
        let behind = bottom.alpha * (1 - top.alpha)
        let alpha = top.alpha + behind
        return Sample(color: (color * top.alpha + bottom.color * behind) / alpha, alpha: alpha)
    }

    private func render(_ nodes: [Node], x: Int, y: Int, index: Int, over background: Sample) -> Sample {
        var pixel = background
        for node in nodes {
            switch node {
            case .layer(let base, let clips):
                var sample = read(base, x: x, y: y)
                guard sample.alpha > 0 else { continue }
                if !clips.isEmpty {
                    let coverage = sample.alpha
                    sample.alpha = 1
                    for clip in clips {
                        sample = composite(read(clip, x: x, y: y), over: sample, mode: clip.mode)
                    }
                    sample.alpha = coverage
                }
                pixel = composite(sample, over: pixel, mode: base.mode)
            case .group(let children, let opacity, let mode, let mask):
                var sample = render(children, x: x, y: y, index: index, over: Sample())
                sample.alpha *= opacity
                if let mask { sample.alpha *= min(1, max(0, format.sample(mask, index))) }
                pixel = composite(sample, over: pixel, mode: mode)
            case .faded(let children, let opacity):
                let through = render(children, x: x, y: y, index: index, over: pixel)
                let a = pixel.alpha * (1 - opacity), b = through.alpha * opacity
                if a + b > 0 {
                    pixel = Sample(color: (pixel.color * a + through.color * b) / (a + b), alpha: a + b)
                }
            }
        }
        return pixel
    }

    func merged(_ composition: Composition, width: Int, height: Int) -> [[UInt8]] {
        let stack = nodes(composition.drawItems)
        if stack.count == 1, case .layer(let item, let clips) = stack[0], clips.isEmpty,
           item.x == 0, item.y == 0, item.width == width, item.height == height,
           item.mask == nil, item.opacity == 1 { return item.planes }
        let count = format.mode
        var planes = [[UInt8]](repeating: [UInt8](repeating: 0, count: width * height * (format.depth / 8)), count: count + 1)
        for y in 0..<height {
            for x in 0..<width {
                let p = y * width + x
                let pixel = render(stack, x: x, y: y, index: p, over: Sample())
                for c in 0..<count { format.store(pixel.color[c], in: &planes[c], at: p) }
                format.store(pixel.alpha, in: &planes[count], at: p)
            }
        }
        return planes
    }
}

extension PrecisionRaster {
    func blank(width: Int, height: Int) -> PrecisionRaster {
        let channel = Data(repeating: 0, count: width * height * (depth / 8))
        return PrecisionRaster(mode: mode, depth: depth, planes: Array(repeating: channel, count: mode + 1), profile: profile)
    }

    private func samples(for color: RGBAColor) -> [Double] {
        if mode == 1, depth <= 16, let curve = GrayToneCurve(profile) {
            let rgb = [color.red, color.green, color.blue].map(PixelFilters.srgbToLinear)
            return [curve.encoded(0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2])]
        }
        #if os(WASI) || os(Windows) || os(Linux)
        if mode == 3, let profile = RGBMatrixProfile(profile) {
            let value = profile.encoded(SIMD3(color.red, color.green, color.blue))
            return [value.x, value.y, value.z]
        }
        #endif
        if let profile, let space = CGColorSpace(iccData: profile as CFData),
           let components = color.cgColor.converted(to: space, intent: .defaultIntent, options: nil)?.components,
           components.count == mode + 1 {
            return components.prefix(mode).map { mode == 4 ? 1 - Double($0) : Double($0) }
        }
        let rgb = [color.red, color.green, color.blue]
        if mode == 4 {
            let paper = max(color.red, color.green, color.blue)
            guard paper > 0 else { return [1, 1, 1, 0] }
            return rgb.map { $0 / paper } + [paper]
        }
        let light = depth == 32 ? rgb.map { pow(max(0, $0), 2.2) } : rgb
        if mode == 1 { return [0.2126 * light[0] + 0.7152 * light[1] + 0.0722 * light[2]] }
        return light
    }

    package func painting(_ strokes: [Stroke], width: Int, height: Int) -> LayerImage? {
        guard !strokes.isEmpty, matches(width: width, height: height),
              strokes.allSatisfy({ $0.kind.isPaint && $0.settings.tip == .round && $0.settings.dynamics.colorJitter == 0 })
        else { return nil }
        let size = CGSize(width: width, height: height)
        var channels = developed()
        let press = mode == 4 ? CMYKProfile(profile) : nil
        for stroke in strokes {
            let area = stroke.bounds.integral.intersection(CGRect(origin: .zero, size: size))
            guard !area.isEmpty else { continue }
            let brushColor = stroke.settings.color
            let color: [Double]
            if let ink = press?.ink(srgb: SIMD3(brushColor.red, brushColor.green, brushColor.blue)) {
                color = (0..<4).map { 1 - ink[$0] }
            } else {
                color = samples(for: brushColor)
            }
            var brush = stroke.asMask
            brush.settings.opacity = 1
            let coverage = Bitmap.render(size: area.size) { context in
                context.translateBy(x: -area.minX, y: -area.minY)
                brush.paint(in: context, canvasSize: size)
            }
            guard let mask = Bitmap.pixels(of: coverage) else { return nil }
            for y in 0..<mask.height {
                for x in 0..<mask.width {
                    let value = mask.bytes[(y * mask.width + x) * 4 + 3]
                    guard value > 0 else { continue }
                    let i = (y + Int(area.minY)) * width + x + Int(area.minX)
                    let amount = Double(value) / 255 * min(1, max(0, stroke.settings.opacity))
                    let previous = min(1, max(0, sample(channels[mode], i)))
                    let remaining = previous * (1 - amount)
                    let alpha = stroke.isEraser ? remaining : remaining + amount
                    if !stroke.isEraser && alpha > 0 {
                        for c in 0..<mode {
                            let mixed = (color[c] * amount + sample(channels[c], i) * remaining) / alpha
                            store(mixed, in: &channels[c], at: i)
                        }
                    }
                    store(alpha, in: &channels[mode], at: i)
                }
            }
        }
        let painted = PrecisionRaster(mode: mode, depth: depth, planes: channels.map { Data($0) }, profile: profile)
        guard let image = PSDReader.preview(painted, width: width, height: height) else { return nil }
        return LayerImage(image, precision: painted)
    }
}
