import CoreGraphics
import Foundation
import Testing
@testable import Easel
@testable import Paintbrush

@Suite("Photoshop adjustment layers")
struct PSDAdjustmentTests {
    private let size = CGSize(width: 20, height: 10)

    private func roundTrip(_ filter: LayerFilter, opacity: Double = 1) throws -> Layer {
        let paper = Layer(name: "Paper", image: LayerImage(TestImages.halves(width: 20, height: 10)), canvasSize: size)
        var composition = Composition(size: size, layers: [paper])
        var adjustment = composition.adjustmentLayer(filter.kind)
        adjustment.adjustment = filter
        adjustment.opacity = opacity
        composition.layers.append(adjustment)
        let read = try PSDReader.composition(from: try PSDWriter.data(for: composition))
        return try #require(read.layers.last { $0.isAdjustment })
    }

    private static let inks: [Double] = (0..<36).map { Double($0 * 5 % 201 - 100) } + [1]

    @Test(arguments: [
        ("invert", [Double]()), ("posterize", [6]), ("threshold", [90]), ("exposure", [1.25, 0.05, 1.4]),
        ("vibrance", [40, -15]), ("photoFilter", [60, 0]), ("blackAndWhite", [10, 70, 30, 50, 120, -20, 1]),
        ("channelMixer", [80, 20, 0, 0, 0, 90, 10, 5, -10, 0, 110, 0, 40, 40, 20, 0, 0]),
        ("selectiveColor", Self.inks),
    ])
    func newerAdjustmentsComeBack(_ kind: String, _ values: [Double]) throws {
        var filter = LayerFilter(kind: LayerFilter.Kind(rawValue: kind)!)
        if !values.isEmpty { filter.values = values }
        if filter.kind.hasColor { filter.color = RGBAColor(red: 0.2, green: 0.6, blue: 0.9) }
        let read = try #require(try roundTrip(filter).adjustment)
        #expect(read.kind == filter.kind)
        for index in values.indices { #expect(abs(read.value(index) - values[index]) < 0.01) }
        if filter.kind.hasColor, let color = read.color {
            #expect(abs(color.red - 0.2) < 0.01 && abs(color.blue - 0.9) < 0.01)
        }
    }

    @Test func levelsComeBack() throws {
        var filter = LayerFilter(kind: .levels)
        filter.black = 0.2
        filter.white = 0.8
        filter.gamma = 1.5
        let read = try #require(try roundTrip(filter).adjustment)
        #expect(read.kind == .levels)
        #expect(abs((read.black ?? 0) - 0.2) < 0.01 && abs((read.white ?? 0) - 0.8) < 0.01 && abs((read.gamma ?? 0) - 1.5) < 0.01)
    }

    @Test func curvesComeBack() throws {
        var filter = LayerFilter(kind: .curves)
        filter.curve = [0, 0.1, 0.5, 0.9, 1]
        let read = try #require(try roundTrip(filter).adjustment)
        #expect(read.kind == .curves)
        for (a, b) in zip(read.curve ?? [], filter.curve!) { #expect(abs(a - b) < 0.01) }
    }

    @Test func hueSaturationComesBack() throws {
        var filter = LayerFilter(kind: .hsl)
        var bands = LayerFilter.neutralHSL
        bands[0] = 0.5
        bands[5 * 3 + 1] = -0.6
        filter.hslBands = bands
        let read = try #require(try roundTrip(filter).adjustment)
        #expect(read.kind == .hsl)
        #expect(abs((read.hslBands?[0] ?? 0) - 0.5) < 0.02)
        #expect(abs((read.hslBands?[5 * 3 + 1] ?? 0) + 0.6) < 0.02)
    }

    @Test func hueSaturationMatchesPhotoshopSamples() {
        func makeSettings(master: [Double], ranges: [(Int, [Double], [Double])] = []) -> [Double] {
            var raw = PSDAdjustments.rangeLimits.map { $0 + [0, 0, 0] }
            for (index, limits, values) in ranges { raw[index] = limits + values }
            return master + raw.flatMap { $0 }
        }
        func apply(_ settings: [Double], _ rgb: (Double, Double, Double)) -> SIMD3<Double> {
            LayerFilter.photoshopHueSaturation(settings, SIMD3(rgb.0, rgb.1, rgb.2) / 255) * 255
        }
        // Master lightness operates in RGB space; per-hue lightness moves toward channel max/min.
        let masterLight = makeSettings(master: [0, 0, 76])
        let lit = apply(masterLight, (34, 9, 2))
        #expect(abs(lit.x - 201) <= 2 && abs(lit.y - 195) <= 2 && abs(lit.z - 193) <= 2)

        let rangeLight = makeSettings(master: [0, 0, 17], ranges: [(1, [12, 30, 75, 105], [0, 0, 100])])
        let yellowLit = apply(rangeLight, (68, 53, 32))
        #expect(abs(yellowLit.x - 100) <= 2 && abs(yellowLit.y - 100) <= 2 && abs(yellowLit.z - 100) <= 2)

        // Overlapping per-hue saturation ranges sum their saturation alphas.
        let overlapSat = makeSettings(master: [0, 0, 0], ranges: [
            (3, [188, 195, 286, 294], [0, 89, 0]),
            (4, [188, 195, 286, 294], [0, -92, 0]),
        ])
        let boosted = apply(overlapSat, (90, 86, 102))
        #expect(abs(boosted.x - 62) <= 3 && abs(boosted.y - 31) <= 3 && abs(boosted.z - 157) <= 3)

        // Master lightness before master saturation matches Photoshop at +100 saturation.
        let masterAll = makeSettings(master: [122, 100, -37])
        let shifted = apply(masterAll, (86, 106, 134))
        #expect(abs(shifted.x - 139) <= 2 && abs(shifted.y - 0) <= 2 && abs(shifted.z - 53) <= 2)
        let bright = apply(masterAll, (217, 207, 219))
        #expect(abs(bright.x - 255) <= 2 && abs(bright.y - 229) <= 7 && abs(bright.z - 14) <= 2)
    }

    @Test func colorizeComesBack() throws {
        var filter = PSDAdjustments.hueSaturation(master: [0, 0, 0], ranges: Array(repeating: [0, 0, 0], count: 6),
                                                  raw: PSDAdjustments.rangeLimits.flatMap { $0 + [0, 0, 0] })
        filter.photoshopColorize = [120, 50, 0]
        let layer = try roundTrip(filter)
        let read = try #require(layer.adjustment)
        #expect(read.photoshopColorize == [120, 50, 0])
        // Red and blue alike turn the one green, each keeping its lightness.
        let paper = Layer(name: "Paper", image: LayerImage(TestImages.halves(width: 20, height: 10)), canvasSize: size)
        let shown = CompositionRenderer.render(Composition(size: size, layers: [paper, layer]))
        for x in [2, 17] {
            let pixel = TestImages.pixel(shown, x: x, y: 5)
            #expect(pixel.green > pixel.red + 40 && pixel.green > pixel.blue + 40)
        }
    }

    @Test func brightnessAndContrastComeBack() throws {
        var filter = LayerFilter(kind: .contrast)
        filter.amount = 0.4
        let read = try #require(try roundTrip(filter).adjustment)
        #expect(read.kind == .contrast)
        #expect(abs(read.amount - 0.4) < 0.02)
    }

    @Test func brightnessAndContrastCurvesMatchPhotoshopSamples() {
        let cases: [(Double, Double, [(Int, Int)])] = [
            (-95, -50, [(0, 0), (64, 45), (128, 82), (192, 119), (240, 170), (255, 255)]),
            (-31, 47, [(0, 0), (64, 42), (128, 99), (192, 171), (255, 255)]),
            (23, 70, [(0, 0), (64, 57), (128, 157), (192, 229), (255, 255)]),
            (150, -21, [(0, 0), (32, 87), (64, 158), (128, 236), (192, 252), (255, 255)]),
        ]
        for (b, c, samples) in cases {
            let curve = LayerFilter.photoshopBrightnessContrast(b, c)
            var previous = -1.0
            for step in 0...255 {
                let value = curve(Double(step) / 255)
                #expect(value >= previous - 1e-9)
                previous = value
            }
            var totalError = 0.0
            for (input, expected) in samples {
                let error = abs(curve(Double(input) / 255) * 255 - Double(expected))
                #expect(error <= 6.5)
                totalError += error
            }
            #expect(totalError / Double(samples.count) < 2.5)
        }
        let legacy = LayerFilter.photoshopBrightnessContrast(20, 57, legacy: true)
        for (input, expected) in [(64, 27), (96, 101), (128, 176), (160, 250)] {
            #expect(abs(legacy(Double(input) / 255) * 255 - Double(expected)) <= 1)
        }
    }

    @Test func colorBalanceComesBack() throws {
        var filter = LayerFilter(kind: .colorBalance)
        filter.balance = [0.3, -0.2, 0.1]
        let read = try #require(try roundTrip(filter).adjustment)
        for (a, b) in zip(read.balance ?? [], filter.balance!) { #expect(abs(a - b) < 0.01) }
    }

    @Test func blackAndWhiteTakesItsAmountFromOpacity() throws {
        var filter = LayerFilter(kind: .blackAndWhite)
        filter.amount = 0.5
        let layer = try roundTrip(filter, opacity: 0.8)
        #expect(layer.adjustment?.kind == .blackAndWhite)
        #expect(abs(layer.opacity - 0.4) < 0.01)
    }

    @Test func gradientMapsComeBack() throws {
        var filter = LayerFilter(kind: .gradientMap)
        filter.shadowColor = RGBAColor(red: 0.2, green: 0, blue: 0.4)
        filter.highlightColor = RGBAColor(red: 1, green: 0.9, blue: 0.5)
        let read = try #require(try roundTrip(filter).adjustment)
        #expect(read.kind == .gradientMap)
        #expect(abs((read.shadowColor?.blue ?? 0) - 0.4) < 0.01)
        #expect(abs((read.highlightColor?.green ?? 0) - 0.9) < 0.01)
    }

    @Test func masksOverAdjustmentsComeBack() throws {
        let paper = Layer(name: "Paper", image: LayerImage(TestImages.halves(width: 20, height: 10)), canvasSize: size)
        var composition = Composition(size: size, layers: [paper])
        var adjustment = composition.adjustmentLayer(.blackAndWhite)
        adjustment.mask = LayerMask(image: LayerImage(Bitmap.render(size: size) { context in
            context.setFillColor(RGBAColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 10, height: 10))
        }))
        composition.layers.append(adjustment)
        let read = try PSDReader.composition(from: try PSDWriter.data(for: composition))
        let image = CompositionRenderer.render(read)
        let left = TestImages.pixel(image, x: 2, y: 5)
        #expect(abs(left.red - left.blue) < 15)
        #expect(TestImages.isBlue(image, x: 15, y: 5))
    }

    @Test func variationsAdjustmentRoundTripsViaEaselBlock() throws {
        var filter = LayerFilter(kind: .variations)
        filter.values = [20, -10, 5, 15, -25, 30, 0, -5, 10, 5, -15, 20, 40]
        let read = try roundTrip(filter)
        #expect(read.isAdjustment)
        #expect(read.adjustment?.kind == .variations)
        for index in 0..<13 {
            #expect(abs((read.adjustment?.value(index) ?? 0) - filter.value(index)) < 0.01)
        }
    }

    @Test func easelOnlyLayerFiltersRoundTripViaEaselBlock() throws {
        var matchColor = LayerFilter(kind: .matchColor)
        matchColor.values = [120, 80, 15, 1, 55, 12, -8, 18, 9, 7, 1]
        var hdrToning = LayerFilter(kind: .hdrToning)
        hdrToning.values = [40, 1.5, 1.1, 0.25, 30, 20, -15, 10, 5]
        var variations = LayerFilter(kind: .variations)
        variations.values = [10, 0, -10, 5, 0, 20, 0, 0, 0, 0, 0, 0, 15]

        for filter in [matchColor, hdrToning, variations] {
            var layer = Layer(name: "Photo", image: LayerImage(TestImages.halves(width: 20, height: 10)), canvasSize: size)
            layer.filters = [filter]
            let data = try PSDWriter.data(for: Composition(size: size, layers: [layer]))
            let read = try PSDReader.composition(from: data)
            let restored = try #require(read.layers.first)
            #expect(restored.filters.map(\.kind) == [filter.kind])
            for index in filter.kind.parameters.indices {
                #expect(abs(restored.filters[0].value(index) - filter.value(index)) < 0.01)
            }
        }
    }

    @Test func easelBlockIsDroppedWhenPixelsAreEdited() throws {
        var filter = LayerFilter(kind: .hdrToning)
        filter.values = [40, 1.5, 1.1, 0.25, 30, 20, -15, 10, 5]
        let planes: [[UInt8]] = [
            [UInt8](repeating: 100, count: 16),
            [UInt8](repeating: 120, count: 16),
            [UInt8](repeating: 140, count: 16),
            [UInt8](repeating: 255, count: 16),
        ]
        var layer = Layer(name: "Photo", image: LayerImage(TestImages.halves(width: 4, height: 4)), canvasSize: CGSize(width: 4, height: 4))
        layer.filters = [filter]
        let encoded = try #require(PSDEaselBlock.encodeFilteredLayer(layer, embeddedPSD: nil, rect: CGRect(x: 0, y: 0, width: 4, height: 4), planes: planes))

        let unchanged: [Int: [UInt8]] = [0: planes[0], 1: planes[1], 2: planes[2], -1: planes[3]]
        #expect(PSDEaselBlock.decode(encoded, left: 0, top: 0, right: 4, bottom: 4, planes: unchanged) != nil)

        var edited = unchanged
        edited[0]?[0] = 200
        #expect(PSDEaselBlock.decode(encoded, left: 0, top: 0, right: 4, bottom: 4, planes: edited) == nil)
        #expect(PSDEaselBlock.decode(encoded, left: 1, top: 0, right: 5, bottom: 4, planes: unchanged) == nil)
    }

    @Test func multiPointCurveEditingPreservesArbitraryPointsAndOrdering() throws {
        var points = LayerFilter.defaultCurvePoints
        for (x, y) in [(0.15, 0.1), (0.35, 0.45), (0.55, 0.65), (0.72, 0.82), (0.88, 0.95)] {
            let added = try #require(LayerFilter.addCurvePoint(CurvePoint(x: x, y: y), to: points))
            points = added.points
        }
        #expect(points.count == 7)

        let moved = LayerFilter.moveCurvePoint(at: 3, to: CurvePoint(x: 0.6, y: 0.7), in: points)
        #expect(abs(moved[3].x - 0.6) < 0.001)
        #expect(abs(moved[3].y - 0.7) < 0.001)

        let clamped = LayerFilter.moveCurvePoint(at: 3, to: CurvePoint(x: 0.99, y: 0.5), in: moved)
        #expect(clamped[3].x < clamped[4].x)

        let removed = LayerFilter.removeCurvePoint(at: 3, from: clamped)
        #expect(removed.count == 6)

        #expect(LayerFilter.removeCurvePoint(at: 0, from: removed).count == 6)
        #expect(LayerFilter.removeCurvePoint(at: removed.count - 1, from: removed).count == 6)
    }

    @Test func multiPointPerChannelCurvesRoundTripThroughPSD() throws {
        var filter = LayerFilter(kind: .curves)
        let combined: [CurvePoint] = [
            CurvePoint(x: 0.0, y: 0.05),
            CurvePoint(x: 0.15, y: 0.12),
            CurvePoint(x: 0.30, y: 0.38),
            CurvePoint(x: 0.50, y: 0.62),
            CurvePoint(x: 0.70, y: 0.74),
            CurvePoint(x: 0.85, y: 0.92),
            CurvePoint(x: 1.0, y: 0.98),
        ]
        let red: [CurvePoint] = [
            CurvePoint(x: 0.0, y: 0.0),
            CurvePoint(x: 0.25, y: 0.4),
            CurvePoint(x: 0.65, y: 0.8),
            CurvePoint(x: 1.0, y: 1.0),
        ]
        let blue: [CurvePoint] = [
            CurvePoint(x: 0.0, y: 0.1),
            CurvePoint(x: 0.5, y: 0.35),
            CurvePoint(x: 1.0, y: 0.9),
        ]
        filter.setCurvePoints(combined, for: 0)
        filter.setCurvePoints(red, for: 1)
        filter.setCurvePoints(blue, for: 3)

        let read = try #require(try roundTrip(filter).adjustment)
        #expect(read.kind == .curves)
        let readCombined = read.curvePoints(for: 0)
        let readRed = read.curvePoints(for: 1)
        let readGreen = read.curvePoints(for: 2)
        let readBlue = read.curvePoints(for: 3)
        #expect(readCombined.count == 7)
        #expect(readRed.count == 4)
        #expect(readGreen == LayerFilter.defaultCurvePoints)
        #expect(readBlue.count == 3)
        for (a, b) in zip(readCombined, combined) {
            #expect(abs(a.x - b.x) < 0.01 && abs(a.y - b.y) < 0.01)
        }
        for (a, b) in zip(readRed, red) {
            #expect(abs(a.x - b.x) < 0.01 && abs(a.y - b.y) < 0.01)
        }
        for (a, b) in zip(readBlue, blue) {
            #expect(abs(a.x - b.x) < 0.01 && abs(a.y - b.y) < 0.01)
        }
    }


    @Test(arguments: [false, true])
    func masksStayInPlaceUnderFiltersOnlyEaselHas(smart: Bool) throws {
        let whole = CGSize(width: 40, height: 40)
        let picture = Bitmap.render(size: whole) { context in
            context.setFillColor(RGBAColor(red: 0.8, green: 0.4, blue: 0.2).cgColor)
            context.fill(CGRect(x: 20, y: 10, width: 16, height: 20))
        }
        var layer = Layer(name: "Cutout", image: LayerImage(picture), canvasSize: whole)
        if smart { layer.setSmartObjectContents(Composition(size: whole, layers: [layer])) }
        var filter = LayerFilter(kind: .hdrToning)
        filter.values = [40, 1.5, 1.1, 0.25, 30, 20, -15, 10, 5]
        layer.filters = [filter]
        layer.mask = LayerMask(image: LayerImage(Bitmap.render(size: whole) { context in
            context.setFillColor(RGBAColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 28, height: 40))
        }))
        let before = Composition(size: whole, layers: [layer])
        let after = try PSDReader.composition(from: try PSDWriter.data(for: before))
        #expect(after.layers.first?.filters.map(\.kind) == [.hdrToning])
        #expect(after.layers.first?.mask != nil)
        func shown(_ composition: Composition) -> [Bool] {
            let image = CompositionRenderer.render(composition)
            return [22, 26, 30, 34].map { TestImages.pixel(image, x: $0, y: 20).alpha > 0.5 }
        }
        #expect(shown(before) == [true, true, false, false])
        #expect(shown(after) == [true, true, false, false])
    }
}
