import CoreImage
import Foundation
import simd

package struct CurvePoint: Equatable, Hashable, Sendable {
    package var x: Double
    package var y: Double

    package init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

/// Levels and curves set channel by channel, as Photoshop files carry
/// them: the combined setting from the filter's own controls, then red,
/// green and blue each on their own, worked out pixel by pixel.
extension LayerFilter {
    package static let defaultCurvePoints: [CurvePoint] = [
        CurvePoint(x: 0, y: 0),
        CurvePoint(x: 1, y: 1),
    ]

    package func curvePoints(for channel: Int) -> [CurvePoint] {
        if let flat = curvePoints?.indices.contains(channel) == true ? curvePoints![channel] : nil, flat.count >= 4 {
            var points: [CurvePoint] = []
            for index in stride(from: 0, to: flat.count - 1, by: 2) {
                points.append(CurvePoint(x: flat[index], y: flat[index + 1]))
            }
            return points.sorted { $0.x < $1.x }
        }
        if channel == 0, let values = curve, values.count == 5, values != Self.straightCurve {
            return zip([0.0, 0.25, 0.5, 0.75, 1.0], values).map { CurvePoint(x: $0, y: $1) }
        }
        return Self.defaultCurvePoints
    }

    package mutating func setCurvePoints(_ points: [CurvePoint], for channel: Int) {
        guard (0..<4).contains(channel) else { return }
        let normalized = Self.normalizeCurvePoints(points)
        var channels = curvePoints ?? Array(repeating: [], count: 4)
        while channels.count < 4 { channels.append([]) }
        if channel != 0, channels[0].isEmpty, let values = curve, values.count == 5, values != Self.straightCurve {
            channels[0] = zip([0.0, 0.25, 0.5, 0.75, 1.0], values).flatMap { [$0, $1] }
        }
        let isStraight = normalized == Self.defaultCurvePoints
        channels[channel] = isStraight ? [] : normalized.flatMap { [$0.x, $0.y] }
        if channels.allSatisfy(\.isEmpty) {
            curvePoints = nil
            curve = Self.straightCurve
        } else {
            curvePoints = channels
            let combined = curvePoints(for: 0)
            let spline = NaturalSpline(combined.map { ($0.x, $0.y) })
            curve = [0.0, 0.25, 0.5, 0.75, 1.0].map { min(max(spline.value(at: $0), 0), 1) }
        }
    }

    package static func addCurvePoint(
        _ point: CurvePoint, to points: [CurvePoint], maxPoints: Int = 16
    ) -> (points: [CurvePoint], insertedIndex: Int)? {
        let base = normalizeCurvePoints(points)
        guard base.count < maxPoints else { return nil }
        let x = min(max(point.x, 0), 1)
        let y = min(max(point.y, 0), 1)
        guard !base.contains(where: { abs($0.x - x) < 0.01 }) else { return nil }
        var updated = base
        let insertedIndex = updated.firstIndex { $0.x > x } ?? updated.count
        updated.insert(CurvePoint(x: x, y: y), at: insertedIndex)
        return (updated, insertedIndex)
    }

    package static func removeCurvePoint(at index: Int, from points: [CurvePoint]) -> [CurvePoint] {
        guard points.count > 2, index > 0, index < points.count - 1 else { return points }
        var updated = points
        updated.remove(at: index)
        return updated
    }

    package static func moveCurvePoint(at index: Int, to target: CurvePoint, in points: [CurvePoint]) -> [CurvePoint] {
        guard points.indices.contains(index) else { return points }
        var updated = points
        let minGap = 0.01
        let minX = index == 0 ? 0.0 : points[index - 1].x + minGap
        let maxX = index == points.count - 1 ? 1.0 : points[index + 1].x - minGap
        let clampedX = minX <= maxX ? min(max(target.x, minX), maxX) : points[index].x
        updated[index] = CurvePoint(x: clampedX, y: min(max(target.y, 0), 1))
        return updated
    }

    private static func normalizeCurvePoints(_ points: [CurvePoint]) -> [CurvePoint] {
        guard points.count >= 2 else { return defaultCurvePoints }
        var sorted = points
            .map { CurvePoint(x: min(max($0.x, 0), 1), y: min(max($0.y, 0), 1)) }
            .sorted { $0.x < $1.x }
        for index in 1..<sorted.count where sorted[index].x <= sorted[index - 1].x {
            sorted[index].x = min(1, sorted[index - 1].x + 0.005)
        }
        return sorted
    }
    /// Whether the filter carries settings beyond its own controls.
    package var hasChannelTones: Bool {
        switch kind {
        case .levels: return levelsChannels != nil
        case .curves: return curvePoints != nil
        default: return false
        }
    }

    /// Levels: input black and white, output black and white, and gamma.
    /// The combined channel's output takes `levelsChannels[0]`; its input
    /// and gamma come from the filter's own controls.
    package func levelsCurve(_ channel: Int) -> (Double) -> Double {
        var values = levelsChannels?.indices.contains(channel) == true ? levelsChannels![channel] : [0, 1, 0, 1, 1]
        if channel == 0 {
            values[0] = black ?? 0
            values[1] = white ?? 1
            values[4] = gamma ?? 1
        }
        let (inBlack, inWhite, outBlack, outWhite, gamma) = (values[0], max(values[1], values[0] + 0.001), values[2], values[3], max(values[4], 0.01))
        return { value in
            let stretched = min(max((value - inBlack) / (inWhite - inBlack), 0), 1)
            return outBlack + (outWhite - outBlack) * pow(stretched, 1 / gamma)
        }
    }

    /// Curves: the points of channel `channel` (0 combined, then red, green
    /// and blue), as a function. The combined curve is the filter's own
    /// five points unless a file gave its own.
    package func toneCurve(_ channel: Int) -> (Double) -> Double {
        var flat = curvePoints?.indices.contains(channel) == true ? curvePoints![channel] : []
        if channel == 0, flat.isEmpty {
            let values = curve?.count == 5 ? curve! : Self.straightCurve
            flat = zip([0, 0.25, 0.5, 0.75, 1.0], values).flatMap { [$0, $1] }
        }
        guard flat.count >= 4 else { return { $0 } }
        var points: [(x: Double, y: Double)] = []
        for index in stride(from: 0, to: flat.count - 1, by: 2) { points.append((flat[index], flat[index + 1])) }
        points.sort { $0.x < $1.x }
        let spline = NaturalSpline(points)
        return { min(max(spline.value(at: $0), 0), 1) }
    }

    /// The levels or curves, every channel, over `input`.
    package func applyChannelTones(to input: CIImage) -> CIImage {
        func make(_ channel: Int) -> (Double) -> Double {
            kind == .levels ? levelsCurve(channel) : toneCurve(channel)
        }
        let combined = make(0), red = make(1), green = make(2), blue = make(3)
        // Each channel's own first, then the combined one over all three,
        // as Photoshop does.
        return ColorTransforms.apply(input) { color in
            SIMD3(combined(red(color.x)), combined(green(color.y)), combined(blue(color.z)))
        }
    }
}

/// A smooth curve through points, as Photoshop draws its curves: a natural
/// cubic spline, straight beyond the first and last points.
package struct NaturalSpline {
    private let xs: [Double]
    private let ys: [Double]
    private let second: [Double]

    package init(_ points: [(x: Double, y: Double)]) {
        xs = points.map(\.x)
        ys = points.map(\.y)
        let n = points.count
        var second = [Double](repeating: 0, count: n)
        if n > 2 {
            var u = [Double](repeating: 0, count: n)
            for i in 1..<(n - 1) {
                let sig = (xs[i] - xs[i - 1]) / max(xs[i + 1] - xs[i - 1], 1e-9)
                let p = sig * second[i - 1] + 2
                second[i] = (sig - 1) / p
                let slope = (ys[i + 1] - ys[i]) / max(xs[i + 1] - xs[i], 1e-9) - (ys[i] - ys[i - 1]) / max(xs[i] - xs[i - 1], 1e-9)
                u[i] = (6 * slope / max(xs[i + 1] - xs[i - 1], 1e-9) - sig * u[i - 1]) / p
            }
            for k in stride(from: n - 2, through: 0, by: -1) { second[k] = second[k] * second[k + 1] + u[k] }
        }
        self.second = second
    }

    package func value(at x: Double) -> Double {
        guard let first = xs.first, let last = xs.last else { return x }
        if x <= first { return ys[0] }
        if x >= last { return ys[ys.count - 1] }
        var high = xs.firstIndex { $0 >= x } ?? xs.count - 1
        high = max(high, 1)
        let low = high - 1
        let h = max(xs[high] - xs[low], 1e-9)
        let a = (xs[high] - x) / h, b = (x - xs[low]) / h
        return a * ys[low] + b * ys[high] + ((a * a * a - a) * second[low] + (b * b * b - b) * second[high]) * h * h / 6
    }
}

// MARK: - Photoshop's own Brightness/Contrast and Hue/Saturation

extension LayerFilter {
    /// Photoshop's settings, when the filter came from a Photoshop file
    /// and has not been changed since.
    package var hasPhotoshopSettings: Bool {
        switch kind {
        case .brightness, .contrast: return photoshopBrightness != nil || photoshopContrast != nil
        case .hsl: return photoshopHueSaturation?.count == 45 || photoshopColorize?.count == 3
        default: return false
        }
    }

    package func applyPhotoshopSettings(to input: CIImage) -> CIImage {
        if kind == .hsl, let colorize = photoshopColorize, colorize.count == 3 {
            return ColorTransforms.apply(input) { Self.photoshopColorize(colorize, $0) }
        }
        if kind == .hsl, let settings = photoshopHueSaturation, settings.count == 45 {
            return ColorTransforms.apply(input) { Self.photoshopHueSaturation(settings, $0) }
        }
        let curve = Self.photoshopBrightnessContrast(
            photoshopBrightness ?? 0, photoshopContrast ?? 0, legacy: photoshopLegacyBrightnessContrast == true
        )
        return ColorTransforms.apply(input) { SIMD3(curve($0.x), curve($0.y), curve($0.z)) }
    }

    package static func photoshopBrightnessContrast(
        _ brightness: Double, _ contrast: Double, legacy: Bool = false
    ) -> (Double) -> Double {
        if legacy {
            let b = min(max(brightness, -100), 100), c = min(max(contrast, -100), 100)
            let factor = c >= 0 ? 100 / max(100 - c, 1e-4) : (100 + c) / 100
            return { value in
                let shifted = value * 255 + b
                return min(max((shifted - 127) * factor + 127, 0), 255) / 255
            }
        }
        let b = min(max(brightness, -150), 150), c = min(max(contrast, -50), 100)
        let gamma = 4.2018
        let bias = exp(-4.0471 * b / 150)
        let contrastScale = 0.1002 * c / 100
        return { value in
            let x = min(max(value, 0), 1)
            let u = pow(x, gamma)
            let denom = u + bias * (1 - u)
            let lifted = denom > 0 ? pow(u / denom, 1 / gamma) : 0
            return min(max(lifted - contrastScale * sin(2 * .pi * lifted), 0), 1)
        }
    }

    /// How much a hue, in degrees, falls in a Photoshop hue range: fully
    /// between its middle limits, fading in and out across the outer ones.
    private static func weight(of hue: Double, in limits: ArraySlice<Double>) -> Double {
        let values = Array(limits)
        func along(_ from: Double, _ to: Double) -> Double? {
            // How far `hue` is from `from` towards `to`, going round.
            let span = (to - from + 360).truncatingRemainder(dividingBy: 360)
            let offset = (hue - from + 360).truncatingRemainder(dividingBy: 360)
            return offset <= span ? (span > 0 ? offset / span : 1) : nil
        }
        if along(values[1], values[2]) != nil { return 1 }
        if let t = along(values[0], values[1]) { return t }
        if let t = along(values[2], values[3]) { return 1 - t }
        return 0
    }

    /// Colorize: every colour takes the one hue and saturation, keeping its
    /// HSL lightness, moved towards black or white as the master is.
    package static func photoshopColorize(_ settings: [Double], _ color: SIMD3<Double>) -> SIMD3<Double> {
        var hsl = ColorTransforms.hsl(color)
        // Photoshop keeps the hue as -180...180.
        hsl.x = ((settings[0] / 360).truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1)
        hsl.y = min(max(settings[1], 0), 100) / 100
        let l = min(max(settings[2], -100), 100) / 100
        hsl.z = l >= 0 ? hsl.z + (1 - hsl.z) * l : hsl.z * (1 + l)
        return ColorTransforms.rgb(hsl)
    }

    package static func photoshopHueSaturation(_ settings: [Double], _ color: SIMD3<Double>) -> SIMD3<Double> {
        let hsl = ColorTransforms.hsl(color)
        let hue = hsl.x * 360
        var rangeHue = 0.0, rangeSatAlpha = 0.0, rangeLightness = 0.0
        func saturationAlpha(_ value: Double) -> Double {
            let s = min(max(value / 100, -1), 1)
            if s < 0 { return s }
            if s == 0 { return 0 }
            return 1 / max(1 - s, 1e-4) - 1
        }
        if hsl.y > 1e-6 {
            for range in 0..<6 {
                let base = 3 + range * 7
                let w = weight(of: hue, in: settings[base..<(base + 4)])
                guard w > 0 else { continue }
                rangeHue += w * settings[base + 4]
                rangeSatAlpha += w * saturationAlpha(settings[base + 5])
                rangeLightness += w * settings[base + 6]
            }
        }
        var out = color
        let totalHue = settings[0] + rangeHue
        if hsl.y > 1e-6, abs(totalHue) > 1e-9 {
            out = ColorTransforms.rgb(SIMD3(hsl.x + totalHue / 360, hsl.y, hsl.z))
        }
        func scaleSaturation(_ rgb: SIMD3<Double>, alpha: Double) -> SIMD3<Double> {
            let high = rgb.max(), low = rgb.min()
            guard high - low > 1e-6, abs(alpha) > 1e-9 else { return rgb }
            let mid = (high + low) / 2
            let maxHalf = min(mid, 1 - mid)
            let half = (high - low) / 2
            var scale = max(0, 1 + alpha)
            if half * scale > maxHalf { scale = maxHalf / half }
            return simd_clamp(SIMD3(repeating: mid) + (rgb - SIMD3(repeating: mid)) * scale, SIMD3(repeating: 0), SIMD3(repeating: 1))
        }
        let masterLightness = min(max(settings[2] / 100, -1), 1)
        if masterLightness > 0 {
            out += (SIMD3(repeating: 1) - out) * masterLightness
        } else if masterLightness < 0 {
            out *= 1 + masterLightness
        }
        out = scaleSaturation(out, alpha: saturationAlpha(settings[1]))
        let rangeL = min(max(rangeLightness / 100, -1), 1)
        if rangeL > 0 {
            let high = out.max()
            out += (SIMD3(repeating: high) - out) * rangeL
        } else if rangeL < 0 {
            let low = out.min()
            out += (out - SIMD3(repeating: low)) * rangeL
        }
        return scaleSaturation(out, alpha: rangeSatAlpha)
    }
}
