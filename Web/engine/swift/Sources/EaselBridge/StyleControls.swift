import Foundation
import Paintbrush

enum StyleControls {
    typealias Field = [String: Any]

    static func slider(_ key: String, _ label: String, _ value: Double, _ range: ClosedRange<Double> = 0...1) -> Field {
        ["key": key, "label": label, "value": value, "min": range.lowerBound, "max": range.upperBound]
    }

    static func color(_ key: String, _ value: RGBAColor, _ label: String) -> Field {
        ["key": key, "label": label, "color": [value.red, value.green, value.blue, value.alpha]]
    }

    static func fields(_ filter: LayerFilter) -> [Field] {
        var fields: [Field] = []
        let kind = filter.kind
        if kind.hasAngle { fields.append(slider("angle", "LayerFilters.Angle", filter.angle, -180...180)) }
        if kind.hasCenter {
            fields.append(slider("centerX", "LayerFilters.CenterX", filter.centerX))
            fields.append(slider("centerY", "LayerFilters.CenterY", filter.centerY))
        }
        if kind.hasRadius { fields.append(slider("radius", "LayerFilters.Radius", filter.radius ?? 0.3)) }
        if kind.hasColor { fields.append(color("color", filter.color ?? .black, "LayerFilters.Color")) }
        if kind.hasBackgroundColor { fields.append(color("backgroundColor", filter.backgroundColor ?? .white, "Text.Background")) }
        switch kind {
        case .levels:
            fields += [
                slider("black", "LayerFilters.Black", filter.black ?? 0, 0...0.9),
                slider("gamma", "LayerFilters.Gamma", filter.gamma ?? 1, 0.2...3),
                slider("white", "LayerFilters.White", filter.white ?? 1, 0.1...1),
            ]
        case .curves:
            let curve = filter.toneCurve(0)
            for i in 0...4 {
                fields.append(slider("curve-\(i)", "\(i * 25)%", curve(Double(i) / 4)))
            }
        case .colorBalance:
            let balance = filter.balance ?? LayerFilter.neutralBalance
            for (i, key) in ["CyanRed", "MagentaGreen", "YellowBlue"].enumerated() {
                fields.append(slider("balance-\(i)", "LayerFilters.\(key)", balance.indices.contains(i) ? balance[i] : 0, -1...1))
            }
        case .gradientMap:
            fields.append(color("shadowColor", filter.shadowColor ?? LayerFilter.defaultShadowColor, "LayerFilters.Shadows"))
            fields.append(color("highlightColor", filter.highlightColor ?? LayerFilter.defaultHighlightColor, "LayerFilters.Highlights"))
        case .hsl, .replaceColor:
            if kind == .replaceColor {
                fields.append(color("replaceSource", filter.replaceSource ?? RGBAColor(red: 1, green: 0, blue: 0), "LayerFilters.ReplaceSource"))
                fields.append(slider("amount", "LayerFilters.Fuzziness", filter.amount, 0.02...1))
            }
            let values = kind == .hsl ? filter.hslBands ?? [] : filter.replaceShift ?? []
            let keys = ["LayerFilters.Hue", "Adjust.Saturation", "LayerFilters.Lightness"]
            for i in 0..<(kind == .hsl ? LayerFilter.neutralHSL.count : 3) {
                var field = slider("shift-\(i)", keys[i % 3], values.indices.contains(i) ? values[i] : 0, -1...1)
                if kind == .hsl { field["hue"] = Int((LayerFilter.hslBandHues[i / 3] * 360).rounded()) }
                fields.append(field)
            }
        case .lensCorrection:
            fields.append(slider("amount", "LayerFilters.Distortion", filter.amount, -1...1))
            fields.append(slider("fringing", "LayerFilters.Fringing", filter.fringing ?? 0, -1...1))
            fields.append(slider("vignetteFix", "LayerFilters.VignetteFix", filter.vignetteFix ?? 0, -1...1))
        case .adjust:
            for key in Adjustments.Key.allCases {
                fields.append(slider(key.rawValue, key.label, filter.adjustments[key], key.range))
            }
        default: break
        }
        return fields
    }

    static func apply(_ request: Field, to filter: inout LayerFilter) {
        if let enabled = request["enabled"] as? Bool {
            filter.isEnabled = enabled
            return
        }
        if let index = request["parameter"] as? Int, filter.kind.parameters.indices.contains(index),
           let value = request["value"] as? Double {
            filter = filter.withoutPhotoshopSettings
            filter.setValue(value, at: index)
            return
        }
        guard let key = request["field"] as? String,
              let field = fields(filter).first(where: { $0["key"] as? String == key }) else { return }
        filter = filter.withoutPhotoshopSettings
        if field["color"] != nil {
            let color = Painting.color(request["value"])
            switch key {
            case "color": filter.color = color
            case "backgroundColor": filter.backgroundColor = color
            case "shadowColor": filter.shadowColor = color
            case "highlightColor": filter.highlightColor = color
            case "replaceSource": filter.replaceSource = color
            default: break
            }
            return
        }
        guard let number = request["value"] as? Double,
              let low = field["min"] as? Double, let high = field["max"] as? Double else { return }
        let value = min(high, max(low, number))
        if filter.kind == .adjust, let adjustment = Adjustments.Key(rawValue: key) {
            filter.adjustments[adjustment] = value
            return
        }
        switch key {
        case "angle": filter.angle = value
        case "centerX": filter.centerX = value
        case "centerY": filter.centerY = value
        case "radius": filter.radius = value
        case "black": filter.black = value
        case "white": filter.white = value
        case "gamma": filter.gamma = value
        case "amount": filter.amount = value
        case "fringing": filter.fringing = value
        case "vignetteFix": filter.vignetteFix = value
        default:
            guard let dash = key.firstIndex(of: "-"), let index = Int(key[key.index(after: dash)...]) else { return }
            let prefix = key.prefix(through: dash)
            var values = fields(filter).compactMap { field -> Double? in
                guard let name = field["key"] as? String, name.hasPrefix(prefix) else { return nil }
                return field["value"] as? Double
            }
            guard values.indices.contains(index) else { return }
            values[index] = value
            switch filter.kind {
            case .colorBalance: filter.balance = values
            case .curves:
                filter.curve = values
                if filter.curvePoints?.isEmpty == false { filter.curvePoints?[0] = [] }
            case .hsl: filter.hslBands = values
            case .replaceColor: filter.replaceShift = values
            default: break
            }
        }
    }
}

extension StyleControls {
    static func describe(_ effect: LayerEffect) -> Field {
        let kind = effect.kind
        var fields: [Field] = []
        if kind.hasColor { fields.append(color("color", effect.color, "LayerEffects.Color")) }
        if kind.hasSecondColor { fields.append(color("secondColor", effect.secondColor, "LayerEffects.EndColor")) }
        if kind.hasSize { fields.append(slider("size", "LayerEffects.Size", effect.size, 0...max(250, effect.size))) }
        if kind.hasDistance { fields.append(slider("distance", "LayerEffects.Distance", effect.distance, 0...max(250, effect.distance))) }
        if kind.hasAngle { fields.append(slider("angle", "LayerFilters.Angle", effect.angle, -180...180)) }
        if kind.hasPosition {
            fields.append(["key": "position", "label": "LayerEffects.Position", "value": effect.position.rawValue,
                           "choices": LayerEffect.Position.allCases.map { [$0.rawValue, $0.label] }])
        }
        if kind.canInvert { fields.append(["key": "invert", "label": "LayerEffects.Invert", "value": effect.isInverted]) }
        return ["label": kind.label, "opacity": effect.opacity, "enabled": effect.isEnabled, "fields": fields]
    }

    static func apply(_ request: Field, to effect: inout LayerEffect) {
        if let enabled = request["enabled"] as? Bool { effect.isEnabled = enabled }
        let number = request["value"] as? Double ?? 0
        switch request["field"] as? String {
        case "color": effect.color = Painting.color(request["value"])
        case "secondColor": effect.secondColor = Painting.color(request["value"])
        case "size": effect.size = max(0, min(number, max(250, effect.size)))
        case "distance": effect.distance = max(0, min(number, max(250, effect.distance)))
        case "angle": effect.angle = min(180, max(-180, number))
        case "position":
            if let value = request["value"] as? String, let position = LayerEffect.Position(rawValue: value) {
                effect.position = position
            }
        case "invert": effect.isInverted = request["value"] as? Bool ?? effect.isInverted
        default: break
        }
    }
}
