#if DEBUG
import CoreGraphics
import Foundation
import Paintbrush

enum ClubArtwork {
    private static let size = CGSize(width: 1536, height: 2048)

    static func picture(for scene: String, in words: Words) -> (name: String, image: Composition) {
        switch scene {
        case "layers", "size": (words.t("Astronomy Club", "天文部の夜空"), observatory(words))
        case "brushes", "adjustments": (words.poppiesTitle, poppies(words))
        case "design": (words.posterTitle, poster(words))
        case "effects": (words.posterTitle, styledPoster(words))
        default: (words.lakesideTitle, lakeside(words))
        }
    }

    private static func styledPoster(_ words: Words) -> Composition {
        var image = poster(words)
        if let index = image.layers.firstIndex(where: { $0.isText }) {
            var shadow = LayerEffect(kind: .dropShadow)
            shadow.size = 18
            shadow.distance = 16
            shadow.opacity = 0.52
            var glow = LayerEffect(kind: .outerGlow)
            glow.color = .white
            glow.size = 14
            glow.opacity = 0.32
            image.layers[index].effects = [shadow, glow]
        }
        return image
    }

    static func observatory(_ words: Words) -> Composition {
        var stars = SampleRandom(seed: 721)
        let sky = Bitmap.render(size: size) { context in
            fillGradient(context, in: CGRect(origin: .zero, size: size), stops: [
                (0, RGBAColor(red: 0.044, green: 0.087, blue: 0.26)),
                (0.37, RGBAColor(red: 0.10, green: 0.27, blue: 0.58)),
                (0.64, RGBAColor(red: 0.16, green: 0.64, blue: 0.78)),
                (0.78, RGBAColor(red: 0.86, green: 0.7, blue: 0.68)),
                (1, RGBAColor(red: 0.97, green: 0.5, blue: 0.41)),
            ])
        }
        let starlight = Bitmap.render(size: size) { context in
            for index in 0..<540 {
                let x = stars.next() * size.width, y = stars.next() * 1400
                let radius = stars.next() * 3.5 + 0.9
                context.setFillColor(red: 1, green: 0.97, blue: 0.86, alpha: 0.35 + 0.65 * stars.next())
                context.fillEllipse(in: CGRect(x: x, y: y, width: 2 * radius, height: 2 * radius))
                if index.isMultiple(of: 28) {
                    context.setLineWidth(2.5)
                    context.setStrokeColor(red: 1, green: 0.99, blue: 0.91, alpha: 0.9)
                    context.strokeLineSegments(between: [
                        CGPoint(x: x - 13, y: y), CGPoint(x: x + 13, y: y),
                        CGPoint(x: x, y: y - 16), CGPoint(x: x, y: y + 16),
                    ])
                }
            }
        }
        let moon = Bitmap.render(size: size) { context in
            context.setFillColor(red: 1, green: 0.94, blue: 0.74, alpha: 1)
            context.setShadow(offset: .zero, blur: 85, color: CGColor(red: 0.95, green: 0.77, blue: 0.52, alpha: 0.76))
            context.fillEllipse(in: CGRect(x: 260, y: 450, width: 355, height: 355))
            context.setBlendMode(.clear)
            context.fillEllipse(in: CGRect(x: 340, y: 370, width: 345, height: 345))
        }
        let bands = Bitmap.render(size: size) { context in
            for index in 0..<4 {
                let y = 930.0 + Double(index) * 150
                paint(context, wave(from: CGPoint(x: -250, y: y), length: 2300, amplitude: 110, random: &stars),
                      brush(size: 190, color: RGBAColor(red: 0.55, green: 0.98, blue: 0.9), opacity: 0.35, tip: .airbrush))
            }
        }
        let ridge = Bitmap.render(size: size) { context in
            for index in 0..<4 {
                let shift = Double(index)
                context.setFillColor(red: 0.16 - 0.034 * shift, green: 0.32 - 0.08 * shift,
                                     blue: 0.56 - 0.12 * shift, alpha: 1)
                context.move(to: CGPoint(x: -1, y: 2049))
                for column in 0...90 {
                    let x = Double(column) * 18
                    let y = 1300 + shift * 161 + sin(x / 270 + shift) * 91 + stars.next() * 37
                    context.addLine(to: CGPoint(x: x, y: y))
                }
                context.addLine(to: CGPoint(x: 1540, y: 2049))
                context.closePath()
                context.fillPath()
            }
        }
        let dome = Bitmap.render(size: size) { context in
            context.setFillColor(red: 0.066, green: 0.091, blue: 0.24, alpha: 1)
            context.fill(CGRect(x: 716, y: 1200, width: 544, height: 520))
            context.fillEllipse(in: CGRect(x: 716, y: 927, width: 544, height: 544))
            context.fill(CGRect(x: 664, y: 1180, width: 648, height: 58))
            context.setFillColor(red: 0.68, green: 0.87, blue: 1, alpha: 1)
            context.fill(CGRect(x: 668, y: 1176, width: 640, height: 13))
            context.setStrokeColor(red: 0.47, green: 0.75, blue: 0.99, alpha: 1)
            context.setLineWidth(24)
            context.addArc(center: CGPoint(x: 988, y: 1199), radius: 269, startAngle: -.pi, endAngle: -1.8, clockwise: false)
            context.strokePath()
            context.setFillColor(red: 1, green: 0.77, blue: 0.37, alpha: 1)
            for column in 0..<4 {
                context.fill(CGRect(x: 757 + column * 125, y: 1340, width: 74, height: 110))
            }
            context.saveGState()
            context.translateBy(x: 894, y: 1064)
            context.rotate(by: -0.67)
            context.setFillColor(red: 0.05, green: 0.08, blue: 0.2, alpha: 1)
            context.fill(CGRect(x: -65, y: -290, width: 130, height: 352))
            context.fill(CGRect(x: -90, y: -340, width: 180, height: 72))
            context.setFillColor(red: 0.55, green: 0.83, blue: 1, alpha: 1)
            context.fill(CGRect(x: -84, y: -337, width: 168, height: 18))
            context.restoreGState()
        }
        var composition = Composition(size: size, layers: [
            layer(words.t("Blue hour", "薄暮"), sky),
            layer(words.t("Aurora", "オーロラ"), bands),
            layer(words.t("Stars", "星空"), starlight),
            layer(words.t("Crescent", "三日月"), moon),
            layer(words.t("Hills", "丘陵"), ridge),
            layer(words.t("Observatory", "天文台"), dome),
        ])
        composition.swatches = [
            RGBAColor(red: 1, green: 0.77, blue: 0.37), RGBAColor(red: 0.55, green: 0.83, blue: 1),
        ]
        return composition
    }

    struct Words {
        let isJapanese: Bool

        func t(_ english: String, _ japanese: String) -> String { isJapanese ? japanese : english }

        var lakesideTitle: String { t("Lakeside Sketch", "美術部の夕景") }
        var poppiesTitle: String { t("Club Greenhouse", "園芸部のポピー") }
        var posterTitle: String { t("Summer Festival", "夏まつり") }
    }


    static func lakeside(_ words: Words) -> Composition {
        let size = size
        let horizon = 1180.0
        var random = SampleRandom(seed: 3)
        let background = LayerGroup(name: words.t("Background", "背景"))
        let scenery = LayerGroup(name: words.t("Scenery", "風景"))

        let sky = Bitmap.render(size: size) { context in
            fillGradient(context, in: CGRect(x: 0, y: 0, width: size.width, height: horizon + 4), stops: [
                (0, RGBAColor(red: 0.15, green: 0.12, blue: 0.38)),
                (0.38, RGBAColor(red: 0.47, green: 0.22, blue: 0.55)),
                (0.72, RGBAColor(red: 0.95, green: 0.43, blue: 0.47)),
                (1, RGBAColor(red: 1.0, green: 0.74, blue: 0.45)),
            ])
            for index in 0..<7 {
                let y = 260 + Double(index) * 110 + random.next() * 50
                let x = -100 + random.next() * 500
                let length = 700 + random.next() * 700
                let color = index < 3
                    ? RGBAColor(red: 0.85, green: 0.45, blue: 0.70)
                    : RGBAColor(red: 1.0, green: 0.66, blue: 0.62)
                paint(context, wave(from: CGPoint(x: x, y: y), length: length, amplitude: 18, random: &random),
                      brush(size: 90 + random.next() * 70, color: color, opacity: 0.45, tip: .airbrush))
                paint(context, wave(from: CGPoint(x: x + 80, y: y + 22), length: length * 0.6, amplitude: 10, random: &random),
                      brush(size: 26, color: RGBAColor(red: 1, green: 0.85, blue: 0.75), opacity: 0.4, softness: 0.9, tip: .round), taper: true)
            }
        }

        let sunCenter = CGPoint(x: 1010, y: horizon - 70)
        let sun = Bitmap.render(size: size) { context in
            let colors = [
                RGBAColor(red: 1, green: 0.93, blue: 0.72, alpha: 0.9).cgColor,
                RGBAColor(red: 1, green: 0.70, blue: 0.45, alpha: 0.35).cgColor,
                RGBAColor(red: 1, green: 0.60, blue: 0.45, alpha: 0).cgColor,
            ] as CFArray
            if let glow = CGGradient(colorsSpace: Bitmap.colorSpace, colors: colors, locations: [0, 0.35, 1]) {
                context.drawRadialGradient(glow, startCenter: sunCenter, startRadius: 0, endCenter: sunCenter, endRadius: 520, options: [])
            }
            context.setFillColor(RGBAColor(red: 1, green: 0.95, blue: 0.80).cgColor)
            context.fillEllipse(in: CGRect(x: sunCenter.x - 120, y: sunCenter.y - 120, width: 240, height: 240))
        }

        let farRidge = ridge(base: horizon, height: 430, roughness: 0.55, seed: 11, width: size.width)
        let farPeaks = Bitmap.render(size: size) { context in
            context.saveGState()
            context.addPath(farRidge)
            context.clip()
            fillGradient(context, in: CGRect(x: 0, y: horizon - 460, width: size.width, height: 470), stops: [
                (0, RGBAColor(red: 0.50, green: 0.30, blue: 0.56)),
                (1, RGBAColor(red: 0.86, green: 0.50, blue: 0.56)),
            ])
            for _ in 0..<26 {
                let x = random.next() * size.width
                let top = highest(farRidge, at: x)
                guard top < horizon - 260 else { continue }
                paint(context, [CGPoint(x: x, y: top + 6), CGPoint(x: x + 30 + random.next() * 40, y: top + 70 + random.next() * 60)],
                      brush(size: 18, color: RGBAColor(red: 1, green: 0.86, blue: 0.86), opacity: 0.45, tip: .chalk), taper: true)
            }
            context.restoreGState()
        }

        let nearRidge = ridge(base: horizon, height: 190, roughness: 0.4, seed: 23, width: size.width)
        let nearHills = Bitmap.render(size: size) { context in
            context.saveGState()
            context.addPath(nearRidge)
            context.clip()
            fillGradient(context, in: CGRect(x: 0, y: horizon - 200, width: size.width, height: 210), stops: [
                (0, RGBAColor(red: 0.26, green: 0.14, blue: 0.36)),
                (1, RGBAColor(red: 0.42, green: 0.20, blue: 0.40)),
            ])
            context.restoreGState()
        }

        let lake = Bitmap.render(size: size) { context in
            fillGradient(context, in: CGRect(x: 0, y: horizon, width: size.width, height: size.height - horizon), stops: [
                (0, RGBAColor(red: 0.93, green: 0.55, blue: 0.52)),
                (0.45, RGBAColor(red: 0.55, green: 0.27, blue: 0.50)),
                (1, RGBAColor(red: 0.16, green: 0.12, blue: 0.33)),
            ])
            context.saveGState()
            context.translateBy(x: 0, y: horizon * 2)
            context.scaleBy(x: 1, y: -1)
            context.addPath(nearRidge)
            context.setFillColor(RGBAColor(red: 0.30, green: 0.15, blue: 0.36, alpha: 0.55).cgColor)
            context.fillPath()
            context.restoreGState()
            for index in 0..<34 {
                let y = horizon + 30 + Double(index) * 22 + random.next() * 8
                let half = (150 - Double(index) * 2.6) * (0.5 + random.next() * 0.7)
                let x = sunCenter.x + (random.next() - 0.5) * 40
                paint(context, [CGPoint(x: x - half, y: y), CGPoint(x: x + half, y: y)],
                      brush(size: 12 + random.next() * 8, color: RGBAColor(red: 1, green: 0.90, blue: 0.70), opacity: 0.8, tip: .chalk), taper: true)
            }
            for _ in 0..<60 {
                let y = horizon + 20 + random.next() * (size.height - horizon - 40)
                let x = random.next() * size.width
                let length = 60 + random.next() * 220
                paint(context, [CGPoint(x: x, y: y), CGPoint(x: x + length, y: y + random.next() * 4)],
                      brush(size: 6, color: .white, opacity: 0.25, softness: 0.8, tip: .round), taper: true)
            }
        }

        let pines = Bitmap.render(size: size) { context in
            let ink = RGBAColor(red: 0.08, green: 0.05, blue: 0.13)
            let shore = CGMutablePath()
            shore.move(to: CGPoint(x: 0, y: 1640))
            shore.addCurve(to: CGPoint(x: 900, y: 1960), control1: CGPoint(x: 360, y: 1660), control2: CGPoint(x: 640, y: 1840))
            shore.addCurve(to: CGPoint(x: size.width, y: 1900), control1: CGPoint(x: 1150, y: 2060), control2: CGPoint(x: 1400, y: 1900))
            shore.addLine(to: CGPoint(x: size.width, y: size.height))
            shore.addLine(to: CGPoint(x: 0, y: size.height))
            shore.closeSubpath()
            context.addPath(shore)
            context.setFillColor(ink.cgColor)
            context.fillPath()
            let trees: [(x: Double, base: Double, height: Double)] = [
                (80, 1720, 760), (240, 1740, 900), (390, 1780, 680), (530, 1840, 520),
                (650, 1900, 380), (1340, 1950, 360), (1460, 1930, 480),
            ]
            for tree in trees {
                pine(context, x: tree.x, base: tree.base, height: tree.height, color: ink, random: &random)
            }
        }

        let birds = Bitmap.render(size: size) { context in
            let flock: [(CGPoint, Double)] = [
                (CGPoint(x: 700, y: 640), 40), (CGPoint(x: 780, y: 600), 30), (CGPoint(x: 840, y: 680), 26),
                (CGPoint(x: 600, y: 720), 22), (CGPoint(x: 905, y: 620), 18),
            ]
            for (center, span) in flock {
                paint(context, [
                    CGPoint(x: center.x - span, y: center.y - span * 0.35),
                    CGPoint(x: center.x - span * 0.45, y: center.y - span * 0.45),
                    center,
                    CGPoint(x: center.x + span * 0.45, y: center.y - span * 0.5),
                    CGPoint(x: center.x + span, y: center.y - span * 0.3),
                ], brush(size: 7, color: RGBAColor(red: 0.12, green: 0.07, blue: 0.18), opacity: 0.9, tip: .pencil), taper: true)
            }
        }

        let sketch = Bitmap.render(size: size) { context in
            context.addPath(farRidge)
            context.addPath(nearRidge)
            context.setStrokeColor(RGBAColor(red: 0.2, green: 0.2, blue: 0.25, alpha: 0.6).cgColor)
            context.setLineWidth(4)
            context.strokePath()
        }

        var skyLayer = layer(words.t("Sky", "空"), sky, group: background)
        var curves = LayerFilter(kind: .curves)
        curves.curve = [0, 0.13, 0.5, 0.87, 1]
        var saturation = LayerFilter(kind: .saturation)
        saturation.amount = 0.25
        skyLayer.filters = [curves, saturation]
        var sunLayer = layer(words.t("Sun", "太陽"), sun, group: background)
        sunLayer.blendMode = .screen
        var farLayer = layer(words.t("Far Peaks", "遠くの山"), farPeaks, group: scenery)
        farLayer.opacity = 0.9
        var sketchLayer = layer(words.t("Sketch", "下描き"), sketch)
        sketchLayer.isVisible = false

        var composition = Composition(size: size, layers: [
            skyLayer, sunLayer,
            farLayer,
            layer(words.t("Near Hills", "手前の丘"), nearHills, group: scenery),
            layer(words.t("Lake", "湖"), lake, group: scenery),
            sketchLayer,
            layer(words.t("Birds", "鳥"), birds),
            layer(words.t("Pines", "松林"), pines),
        ], groups: [background, scenery])
        composition.swatches = [
            RGBAColor(red: 0.95, green: 0.43, blue: 0.47), RGBAColor(red: 1, green: 0.74, blue: 0.45),
            RGBAColor(red: 0.47, green: 0.22, blue: 0.55), RGBAColor(red: 0.08, green: 0.05, blue: 0.13),
        ]
        return composition
    }

    private static func pine(
        _ context: CGContext, x: Double, base: Double, height: Double, color: RGBAColor, random: inout SampleRandom
    ) {
        let top = base - height
        paint(context, [CGPoint(x: x, y: base + 40), CGPoint(x: x, y: top + height * 0.3)],
              brush(size: max(6, height * 0.018), color: color, tip: .round))
        context.setFillColor(color.cgColor)
        let tiers = 7
        for tier in 0..<tiers {
            let t = Double(tier) / Double(tiers - 1)
            let apex = top + t * height * 0.62
            let bottom = apex + height * (0.2 + t * 0.1)
            let half = height * (0.06 + t * 0.15)
            let path = CGMutablePath()
            path.move(to: CGPoint(x: x, y: apex))
            let teeth = 6
            for tooth in 1...teeth {
                let f = Double(tooth) / Double(teeth)
                path.addLine(to: CGPoint(x: x + half * f + random.next() * 10, y: apex + (bottom - apex) * f - 10 + random.next() * 6))
                path.addLine(to: CGPoint(x: x + half * f * 0.82, y: apex + (bottom - apex) * f - 2))
            }
            for tooth in stride(from: 8, through: -8, by: -1) {
                let f = Double(tooth) / 8
                path.addLine(to: CGPoint(x: x + half * f, y: bottom + (tooth.isMultiple(of: 2) ? 8 : -12) + random.next() * 8))
            }
            for tooth in stride(from: teeth, through: 1, by: -1) {
                let f = Double(tooth) / Double(teeth)
                path.addLine(to: CGPoint(x: x - half * f * 0.82, y: apex + (bottom - apex) * f - 2))
                path.addLine(to: CGPoint(x: x - half * f - random.next() * 10, y: apex + (bottom - apex) * f - 10 + random.next() * 6))
            }
            path.closeSubpath()
            context.addPath(path)
            context.fillPath()
            for side in [-1.0, 1.0] {
                paint(context, [CGPoint(x: x, y: apex + 10), CGPoint(x: x + side * half, y: bottom + 4)],
                      brush(size: 14 + t * 10, color: color, opacity: 0.9, tip: .chalk), taper: true)
            }
        }
    }


    static func poppies(_ words: Words) -> Composition {
        let size = size
        var random = SampleRandom(seed: 5)
        let flowers: [(center: CGPoint, radius: Double, hue: RGBAColor)] = [
            (CGPoint(x: 560, y: 640), 230, RGBAColor(red: 0.90, green: 0.16, blue: 0.18)),
            (CGPoint(x: 1060, y: 900), 190, RGBAColor(red: 0.98, green: 0.45, blue: 0.16)),
            (CGPoint(x: 420, y: 1230), 160, RGBAColor(red: 0.93, green: 0.30, blue: 0.45)),
            (CGPoint(x: 1120, y: 1440), 120, RGBAColor(red: 0.98, green: 0.62, blue: 0.20)),
        ]
        let ground = CGPoint(x: 780, y: 1980)

        let paper = Bitmap.render(size: size) { context in
            context.setFillColor(RGBAColor(red: 0.98, green: 0.96, blue: 0.91).cgColor)
            context.fill(CGRect(origin: .zero, size: size))
            context.setFillColor(RGBAColor(red: 0.55, green: 0.45, blue: 0.35, alpha: 0.10).cgColor)
            for _ in 0..<26000 {
                let radius = 0.8 + random.next() * 1.6
                context.fillEllipse(in: CGRect(x: random.next() * size.width, y: random.next() * size.height, width: radius, height: radius))
            }
        }

        let sketch = Bitmap.render(size: size) { context in
            let graphite = brush(size: 5, color: RGBAColor(red: 0.25, green: 0.23, blue: 0.24), opacity: 0.55, tip: .pencil)
            for flower in flowers {
                for petal in 0..<5 {
                    let angle = Double(petal) / 5 * 2 * .pi + 0.3
                    paint(context, arc(center: flower.center, radius: flower.radius * 0.95, from: angle - 0.6, to: angle + 0.6, wobble: 14, random: &random), graphite)
                }
                paint(context, stem(from: flower.center, to: ground, radius: flower.radius), graphite)
            }
        }

        let stems = Bitmap.render(size: size) { context in
            for flower in flowers {
                paint(context, stem(from: flower.center, to: ground, radius: flower.radius),
                      brush(size: 30, color: RGBAColor(red: 0.30, green: 0.52, blue: 0.28), tip: .dryBrush))
            }
        }

        let leaves = Bitmap.render(size: size) { context in
            let greens = [
                RGBAColor(red: 0.36, green: 0.60, blue: 0.30), RGBAColor(red: 0.22, green: 0.45, blue: 0.30),
                RGBAColor(red: 0.55, green: 0.70, blue: 0.35),
            ]
            for index in 0..<14 {
                let start = CGPoint(x: ground.x + (random.next() - 0.5) * 200, y: ground.y - random.next() * 220)
                let side = index.isMultiple(of: 2) ? -1.0 : 1.0
                let length = 260 + random.next() * 360
                let end = CGPoint(x: start.x + side * length * 0.8, y: start.y - length * (0.5 + random.next() * 0.5))
                let middle = CGPoint(x: (start.x + end.x) / 2 + side * 60, y: (start.y + end.y) / 2 + 70)
                paint(context, [start, middle, end], brush(size: 60 + random.next() * 30, color: greens[index % 3], opacity: 0.85, tip: .bristle), taper: true)
            }
        }

        let petals = Bitmap.render(size: size) { context in
            for flower in flowers {
                for layerIndex in 0..<3 {
                    for petal in 0..<9 {
                        let angle = Double(petal) / 9 * 2 * .pi + Double(layerIndex) * 0.35 + random.next() * 0.2
                        let reach = flower.radius * (0.75 + random.next() * 0.3)
                        let from = CGPoint(x: flower.center.x + cos(angle) * flower.radius * 0.15, y: flower.center.y + sin(angle) * flower.radius * 0.15)
                        let bend = angle + (random.next() - 0.5) * 0.5
                        let to = CGPoint(x: flower.center.x + cos(bend) * reach, y: flower.center.y + sin(bend) * reach)
                        let middle = CGPoint(x: (from.x + to.x) / 2 + (random.next() - 0.5) * 40, y: (from.y + to.y) / 2 + (random.next() - 0.5) * 40)
                        let shade = flower.hue.mixed(with: layerIndex == 2 ? RGBAColor(red: 1, green: 0.85, blue: 0.7) : .black, by: layerIndex == 1 ? 0.15 : 0.1 * Double(layerIndex))
                        paint(context, [from, middle, to], brush(size: flower.radius * (0.55 - Double(layerIndex) * 0.12), color: shade, opacity: 0.6, softness: 0.3, tip: .watercolor))
                    }
                }
            }
        }

        let centres = Bitmap.render(size: size) { context in
            for flower in flowers {
                let r = flower.radius * 0.2
                context.setFillColor(RGBAColor(red: 0.13, green: 0.10, blue: 0.14).cgColor)
                context.fillEllipse(in: CGRect(x: flower.center.x - r, y: flower.center.y - r, width: r * 2, height: r * 2))
                paint(context, arc(center: flower.center, radius: r * 1.4, from: 0, to: 2 * .pi, wobble: 0, random: &random),
                      brush(size: r * 0.7, color: RGBAColor(red: 0.15, green: 0.10, blue: 0.15), opacity: 0.9, tip: .stipple))
            }
        }

        let shading = Bitmap.render(size: size) { context in
            for flower in flowers {
                paint(context, arc(center: flower.center, radius: flower.radius * 0.55, from: 0.4, to: 2.6, wobble: 0, random: &random),
                      brush(size: flower.radius * 0.5, color: RGBAColor(red: 0.45, green: 0.05, blue: 0.15), opacity: 0.35, tip: .airbrush))
            }
        }

        let splashes = Bitmap.render(size: size) { context in
            let colors = flowers.map(\.hue) + [RGBAColor(red: 0.36, green: 0.60, blue: 0.30)]
            for color in colors + colors {
                let start = CGPoint(x: 150 + random.next() * (size.width - 300), y: 200 + random.next() * (size.height - 400))
                let end = CGPoint(x: start.x + (random.next() - 0.5) * 500, y: start.y + (random.next() - 0.5) * 300)
                paint(context, [start, end], brush(size: 110, color: color, opacity: 0.75, tip: .spatter))
            }
        }

        var shadingLayer = layer(words.t("Shading", "陰影"), shading)
        shadingLayer.blendMode = .multiply
        var sketchLayer = layer(words.t("Sketch", "下描き"), sketch)
        sketchLayer.opacity = 0.7
        var composition = Composition(size: size, layers: [
            layer(words.t("Paper", "紙"), paper),
            sketchLayer,
            layer(words.t("Leaves", "葉"), leaves),
            layer(words.t("Stems", "茎"), stems),
            layer(words.t("Petals", "花びら"), petals),
            shadingLayer,
            layer(words.t("Centres", "花芯"), centres),
            layer(words.t("Splashes", "しぶき"), splashes),
        ])
        composition.swatches = flowers.map(\.hue) + [RGBAColor(red: 0.30, green: 0.52, blue: 0.28)]
        return composition
    }

    private static func stem(from flower: CGPoint, to ground: CGPoint, radius: Double) -> [CGPoint] {
        let start = CGPoint(x: flower.x, y: flower.y + radius * 0.2)
        let middle = CGPoint(x: (flower.x * 0.4 + ground.x * 0.6) + (flower.x < ground.x ? -40 : 40), y: (flower.y + ground.y) / 2)
        return [start, middle, ground]
    }


    static func poster(_ words: Words) -> Composition {
        let size = size
        var random = SampleRandom(seed: 9)
        let background = Bitmap.render(size: size) { context in
            fillGradient(context, in: CGRect(origin: .zero, size: size), stops: [
                (0, RGBAColor(red: 0.18, green: 0.62, blue: 0.86)),
                (0.6, RGBAColor(red: 0.50, green: 0.82, blue: 0.93)),
                (1, RGBAColor(red: 0.98, green: 0.90, blue: 0.75)),
            ])
            for _ in 0..<40 {
                let center = CGPoint(x: random.next() * size.width, y: random.next() * size.height * 0.55)
                let radius = 2 + random.next() * 5
                context.setFillColor(RGBAColor.white.withAlpha(0.6).cgColor)
                context.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
            }
        }

        let sunRect = CGRect(x: 468, y: 900, width: 600, height: 600)
        let sun = Layer.vector(VectorPath.shape(ShapeSpec(
            kind: .ellipse, start: sunRect.origin, end: CGPoint(x: sunRect.maxX, y: sunRect.maxY),
            isFilled: true, lineWidth: 0, color: RGBAColor(red: 1, green: 0.78, blue: 0.25)
        )), name: words.t("Sun", "太陽"))

        func wave(top: Double, amplitude: Double, phase: Double, color: RGBAColor) -> VectorPath {
            let count = 5
            let step = (size.width + 200) / Double(count)
            var nodes: [VectorNode] = []
            for index in 0...count {
                let x = -100 + Double(index) * step
                let y = top + (index.isMultiple(of: 2) ? -amplitude : amplitude) * (phase > 0 ? 1 : -1)
                nodes.append(.smooth(at: CGPoint(x: x, y: y), handle: CGPoint(x: x + step * 0.4, y: y)))
            }
            nodes.append(VectorNode(point: CGPoint(x: size.width + 100, y: size.height + 10)))
            nodes.append(VectorNode(point: CGPoint(x: -100, y: size.height + 10)))
            return VectorPath(nodes: nodes, isClosed: true, fill: color, stroke: nil, strokeWidth: 0)
        }
        let waves = Layer.vector([
            wave(top: 1400, amplitude: 50, phase: 1, color: RGBAColor(red: 0.12, green: 0.45, blue: 0.80)),
            wave(top: 1560, amplitude: 60, phase: -1, color: RGBAColor(red: 0.07, green: 0.33, blue: 0.68)),
            wave(top: 1730, amplitude: 45, phase: 1, color: RGBAColor(red: 0.04, green: 0.22, blue: 0.52)),
        ], name: words.t("Waves", "波"))

        let arcCenter = CGPoint(x: sunRect.midX, y: sunRect.midY)
        let arcRadius = sunRect.width / 2 + 80
        let arcPath = VectorPath(
            nodes: [
                .smooth(at: CGPoint(x: arcCenter.x - arcRadius, y: arcCenter.y), handle: CGPoint(x: arcCenter.x - arcRadius, y: arcCenter.y - arcRadius * 0.55)),
                .smooth(at: CGPoint(x: arcCenter.x, y: arcCenter.y - arcRadius), handle: CGPoint(x: arcCenter.x + arcRadius * 0.55, y: arcCenter.y - arcRadius)),
                VectorNode(point: CGPoint(x: arcCenter.x + arcRadius, y: arcCenter.y), controlIn: CGPoint(x: arcCenter.x + arcRadius, y: arcCenter.y - arcRadius * 0.55)),
            ],
            isClosed: false, fill: nil, stroke: nil, strokeWidth: 0,
            text: PathText(string: words.t("MUSIC · FOOD · FIREWORKS", "音楽 ・ 屋台 ・ 花火"), fontSize: 64, color: .white, start: 0.12)
        )
        let tagline = Layer.vector([arcPath], name: words.t("Tagline", "キャッチコピー"))

        let title = text(
            TextContent(
                string: words.t("Summer\nFestival", "夏まつり"), design: .rounded, isBold: true,
                fontSize: words.isJapanese ? 270 : 220, color: .white,
                outline: TextContent.Outline(color: RGBAColor(red: 0.04, green: 0.22, blue: 0.52), width: 0.06)
            ),
            at: CGPoint(x: size.width / 2, y: 380)
        )
        let date = text(
            TextContent(
                string: words.t("Art Club Showcase", "美術部作品展"), design: .rounded, isBold: true,
                fontSize: 72, color: RGBAColor(red: 0.04, green: 0.22, blue: 0.52),
                background: TextContent.Background(color: RGBAColor(red: 1, green: 0.95, blue: 0.82), padding: 0.45, cornerRadius: 1)
            ),
            at: CGPoint(x: size.width / 2, y: 1880)
        )

        var composition = Composition(size: size, layers: [
            layer(words.t("Background", "背景"), background), sun, waves, title, date, tagline,
        ])
        composition.swatches = [
            RGBAColor(red: 1, green: 0.78, blue: 0.25), RGBAColor(red: 0.12, green: 0.45, blue: 0.80),
            RGBAColor(red: 0.04, green: 0.22, blue: 0.52), .white,
        ]
        return composition
    }

    private static func text(_ content: TextContent, at point: CGPoint) -> Layer {
        let name = content.string.split(separator: "\n").map(String.init).joined(separator: " ")
        return Layer(
            name: name, image: LayerImage(TextRenderer.render(content)), text: content,
            transform: LayerTransform(position: point)
        )
    }


    private static func layer(_ name: String, _ image: CGImage, group: LayerGroup? = nil) -> Layer {
        var layer = Layer(name: name, image: LayerImage(image), canvasSize: size)
        layer.groupID = group?.id
        return layer
    }

    private static func brush(
        size: Double, color: RGBAColor, opacity: Double = 1, softness: Double = 0, tip: BrushTip
    ) -> BrushSettings {
        BrushSettings(size: size, opacity: opacity, softness: softness, color: color, usesTilt: false, tip: tip)
    }

    private static func paint(
        _ context: CGContext, _ points: [CGPoint], _ settings: BrushSettings, taper: Bool = false,
        canvasSize: CGSize = ClubArtwork.size
    ) {
        let path = densified(points)
        var settings = settings
        settings.usesPressure = taper
        let stroke = Stroke(
            points: path.enumerated().map { index, point in
                let t = Double(index) / Double(max(1, path.count - 1))
                return StrokePoint(location: point, pressure: taper ? max(0.05, sin(.pi * min(1, t * 1.15 + 0.08))) : 1)
            },
            settings: settings, kind: .paint
        )
        context.saveGState()
        context.clip(to: stroke.bounds)
        stroke.paint(in: context, canvasSize: canvasSize)
        context.restoreGState()
    }

    private static func densified(_ points: [CGPoint]) -> [CGPoint] {
        guard points.count > 1 else { return points }
        var result: [CGPoint] = []
        for index in 0..<(points.count - 1) {
            let p0 = points[max(0, index - 1)], p1 = points[index]
            let p2 = points[index + 1], p3 = points[min(points.count - 1, index + 2)]
            let length = hypot(p2.x - p1.x, p2.y - p1.y)
            let steps = max(2, Int(length / 6))
            for step in 0..<steps {
                let t = Double(step) / Double(steps)
                let t2 = t * t, t3 = t2 * t
                func blend(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double {
                    0.5 * ((2 * b) + (-a + c) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (-a + 3 * b - 3 * c + d) * t3)
                }
                result.append(CGPoint(x: blend(p0.x, p1.x, p2.x, p3.x), y: blend(p0.y, p1.y, p2.y, p3.y)))
            }
        }
        result.append(points[points.count - 1])
        return result
    }

    private static func wave(from start: CGPoint, length: Double, amplitude: Double, random: inout SampleRandom) -> [CGPoint] {
        (0...6).map { index in
            CGPoint(x: start.x + length * Double(index) / 6, y: start.y + (random.next() - 0.5) * 2 * amplitude)
        }
    }

    private static func arc(
        center: CGPoint, radius: Double, from start: Double, to end: Double, wobble: Double, random: inout SampleRandom
    ) -> [CGPoint] {
        (0...8).map { index in
            let angle = start + (end - start) * Double(index) / 8
            let r = radius + (random.next() - 0.5) * 2 * wobble
            return CGPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r)
        }
    }

    private static func ridge(base: Double, height: Double, roughness: Double, seed: UInt64, width: Double) -> CGPath {
        var random = SampleRandom(seed: seed)
        var heights = [Double](repeating: 0, count: 65)
        heights[0] = random.next() * 0.6
        heights[64] = random.next() * 0.6
        var step = 64
        var spread = 1.0
        while step > 1 {
            let half = step / 2
            for index in stride(from: half, to: 64, by: step) {
                heights[index] = (heights[index - half] + heights[index + half]) / 2 + (random.next() - 0.5) * spread
            }
            step = half
            spread *= roughness
        }
        let low = heights.min() ?? 0, high = heights.max() ?? 1
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: base + 4))
        for (index, value) in heights.enumerated() {
            let normalized = (value - low) / max(0.0001, high - low)
            path.addLine(to: CGPoint(x: width * Double(index) / 64, y: base - 20 - normalized * height))
        }
        path.addLine(to: CGPoint(x: width, y: base + 4))
        path.closeSubpath()
        return path
    }

    private static func highest(_ path: CGPath, at x: Double) -> Double {
        var y = 0.0
        while y < 4000, !path.contains(CGPoint(x: x, y: y)) { y += 4 }
        return y
    }

    private static func fillGradient(_ context: CGContext, in rect: CGRect, stops: [(Double, RGBAColor)]) {
        let colors = stops.map(\.1.cgColor) as CFArray
        let locations = stops.map { CGFloat($0.0) }
        guard let gradient = CGGradient(colorsSpace: Bitmap.colorSpace, colors: colors, locations: locations) else { return }
        context.saveGState()
        context.clip(to: rect)
        context.drawLinearGradient(
            gradient, start: CGPoint(x: rect.midX, y: rect.minY), end: CGPoint(x: rect.midX, y: rect.maxY),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
        context.restoreGState()
    }
}

private extension RGBAColor {
    func mixed(with other: RGBAColor, by amount: Double) -> RGBAColor {
        RGBAColor(
            red: red + (other.red - red) * amount, green: green + (other.green - green) * amount,
            blue: blue + (other.blue - blue) * amount, alpha: alpha
        )
    }
}

private struct SampleRandom {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
    }

    mutating func next() -> Double {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Double(state % 100_000) / 100_000
    }
}
#endif
