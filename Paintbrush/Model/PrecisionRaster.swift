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

    init?(_ composition: Composition) {
        guard let first = composition.layers.first?.image.precision,
              composition.groups.allSatisfy({ $0.mask == nil && $0.opacity == 1 && $0.blendMode == nil }),
              composition.channels.count + first.mode + 1 <= 56 else { return nil }
        var layers: [UUID: Entry] = [:]
        for layer in composition.layers {
            let image = layer.image
            guard let source = image.precision, source.mode == first.mode, source.depth == first.depth,
                  source.profile == first.profile, source.matches(width: image.width, height: image.height),
                  layer.vector == nil, layer.text == nil, layer.adjustment == nil, layer.smartObject == nil,
                  layer.missingLink == nil, layer.filters.isEmpty, layer.effects.isEmpty,
                  !layer.isClipped, Self.supports(layer.blendMode), let placement = PrecisionPlacement(layer) else { return nil }
            var mask: [UInt8]?
            if let value = layer.mask {
                guard value.image.size == image.size, let pixels = Bitmap.pixels(of: value.image.cgImage) else { return nil }
                if let retained = value.image.precision, retained.depth == source.depth, retained.mode == 1,
                   retained.matches(width: image.width, height: image.height) {
                    mask = Array(retained.planes[0])
                } else {
                    let alpha = stride(from: 3, to: pixels.bytes.count, by: 4).map { pixels.bytes[$0] }
                    mask = Self.expanded(alpha, format: source)
                }
            }
            let placed = placement.render(source, planes: source.developed(), mask: mask)
            layers[layer.id] = Entry(layer: layer, rect: placement.rect, planes: placed.planes, mask: placed.mask)
        }
        format = first
        entries = layers
    }

    func expanded(_ bytes: [UInt8]) -> [UInt8] { Self.expanded(bytes, format: format) }

    private static func expanded(_ bytes: [UInt8], format: PrecisionRaster) -> [UInt8] {
        if format.depth == 8 { return bytes }
        var result = [UInt8](repeating: 0, count: bytes.count * (format.depth / 8))
        for i in bytes.indices { format.store(Double(bytes[i]) / 255, in: &result, at: i) }
        return result
    }

    private static func supports(_ mode: LayerBlendMode) -> Bool {
        switch mode {
        case .normal, .multiply, .screen, .darken, .lighten, .difference, .exclusion, .overlay, .hardLight: return true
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
        default: return source
        }
    }

    func merged(_ composition: Composition, width: Int, height: Int) -> [[UInt8]] {
        let layers = composition.layers.compactMap { layer -> Entry? in
            guard layer.isVisible, composition.ancestors(of: layer.groupID).allSatisfy(\.isVisible) else { return nil }
            return entries[layer.id]
        }
        if layers.count == 1, let item = layers.first, item.x == 0, item.y == 0,
           item.rect.size == composition.size, item.mask == nil,
           item.layer.opacity == 1, item.layer.fillOpacity == 1 { return item.planes }
        let count = format.mode
        var planes = [[UInt8]](repeating: [UInt8](repeating: 0, count: width * height * (format.depth / 8)), count: count + 1)
        var color = [Double](repeating: 0, count: count)
        for y in 0..<height {
            for x in 0..<width {
                var alpha = 0.0
                for c in 0..<count { color[c] = 0 }
                for entry in layers {
                    let u = x - entry.x, v = y - entry.y
                    let layer = entry.layer
                    guard u >= 0, v >= 0, u < Int(entry.rect.width), v < Int(entry.rect.height) else { continue }
                    let i = v * Int(entry.rect.width) + u
                    var a = format.sample(entry.planes[count], i) * layer.opacity * layer.fillOpacity
                    if let mask = entry.mask, layer.mask?.isEnabled == true { a *= format.sample(mask, i) }
                    a = min(1, max(0, a))
                    for c in 0..<count {
                        let source = format.sample(entry.planes[c], i)
                        var sample = source
                        if layer.blendMode != .normal, alpha > 0 {
                            let backdrop = color[c] / alpha
                            let blended = Self.blend(layer.blendMode, backdrop, source)
                            sample += alpha * (blended - source)
                        }
                        color[c] = sample * a + color[c] * (1 - a)
                    }
                    alpha = a + alpha * (1 - a)
                }
                let p = y * width + x
                if alpha > 0 {
                    for c in 0..<count { format.store(color[c] / alpha, in: &planes[c], at: p) }
                }
                format.store(alpha, in: &planes[count], at: p)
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
        for stroke in strokes {
            let area = stroke.bounds.integral.intersection(CGRect(origin: .zero, size: size))
            guard !area.isEmpty else { continue }
            let color = samples(for: stroke.settings.color)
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
