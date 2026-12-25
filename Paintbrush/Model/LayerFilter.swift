import CoreGraphics
import Foundation

/// A filter kept on a layer rather than painted into it. A layer's filters
/// run in order over its own pixels every time it is drawn, so any of them
/// can be changed, turned off, moved or taken away later.
package struct LayerFilter: Identifiable, Codable, Hashable, Sendable {
    package enum Kind: String, Codable, CaseIterable, Identifiable, Sendable {
        case blackAndWhite, sepia, saturation, brightness, contrast
        case levels, curves, colorBalance, gradientMap
        /// Hue, saturation and lightness changed colour by colour.
        case hsl
        /// One colour, and those near it, changed to another.
        case replaceColor
        case gaussianBlur, motionBlur, zoomBlur, lensBlur, noiseReduction, mosaic
        /// Undoes a lens's bowing, colour fringes and dark corners.
        case lensCorrection
        /// Sharpens edges by how much they differ from a blurred copy.
        case unsharpMask
        /// Keeps only the fine detail, on grey, for blending over a copy.
        case highPass
        /// Swirls the picture round a point.
        case twirl
        /// Pinches the picture in towards a point, or bulges it out.
        case pinch
        /// Grey relief, as if pressed into metal.
        case emboss
        /// Printed in dots of cyan, magenta, yellow and black.
        case halftone
        /// Each colour turned to its opposite.
        case invert
        /// Each channel cut down to a few shades.
        case posterize
        /// Black or white, by whether each pixel is lighter than a level.
        case threshold
        /// Light added or taken away as a camera's exposure would, with an
        /// offset for the shadows and a gamma for the midtones.
        case exposure
        /// Dull colours made more vivid, vivid ones left nearly alone.
        case vibrance
        /// Coloured as if through a lens filter.
        case photoFilter
        /// Light shades turned dark, as film exposed to light while developing.
        case solarize
        /// Each pixel the plain average of a square round it.
        case boxBlur
        /// A light blur, and a stronger one.
        case blur, blurMore
        /// The whole layer the average of its colours.
        case average
        /// Blurred within areas of like colour, edges kept.
        case surfaceBlur, smartBlur
        /// Sharpened a little, more, or only along edges.
        case sharpen, sharpenMore, sharpenEdges
        /// Each pixel the middle of those round it, which removes specks.
        case median
        /// Dark or light areas spread by the darkest or lightest round them.
        case minimum, maximum
        /// Specks unlike those round them replaced by their median.
        case dustAndScratches
        /// Grain, as of film.
        case addNoise
        /// Photoshop's noise reduction: colour noise smoothed away and
        /// detail sharpened back.
        case reduceNoise
        /// Specks smoothed away where there are no edges.
        case despeckle
        /// Moved across and down, the space left transparent, repeated or
        /// wrapped round.
        case offset
        /// A convolution of one's own: five by five weights.
        case custom
        /// Edges drawn dark on white.
        case findEdges
        /// Thin lines where each channel crosses a level.
        case traceContour
        /// Four copies laid over one another, offset.
        case fragment
        /// Like colours gathered into flat patches.
        case facet
        /// Streaks blown from edges.
        case wind
        /// Pixels shuffled with their neighbours.
        case diffuse
        /// Cut into squares, each pushed a little out of place.
        case tiles
        /// Raised into blocks or pyramids.
        case extrude
        /// Gathered into crystal-like cells of one colour each.
        case crystallize
        /// Dots of colour on the background colour.
        case pointillize
        /// Dots, lines or strokes of pure colour.
        case mezzotint
        /// Bulged out, or pinched in, as if seen through a glass sphere.
        case spherize
        /// Rows turned into rings, or rings back into rows.
        case polarCoordinates
        /// Rows pushed across along a curve.
        case shear
        /// Ripples about the middle, as on a pond.
        case zigzag
        /// Small waves, as on water.
        case ripple
        /// Waves of one's own setting, many laid together.
        case wave
        /// Blurred round and round a centre.
        case spinBlur
        /// Every other row of a video frame, filled from its neighbours.
        case deInterlace
        /// Colours a television signal cannot carry, brought in.
        case ntscColors
        /// Clouds from the foreground colour to the background colour, or
        /// their difference from the picture.
        case clouds, differenceClouds
        /// Fibres woven from the foreground and background colours.
        case fibers
        /// Light caught in a lens, shining into the picture.
        case lensFlare
        /// Each channel made from a mix of all three.
        case channelMixer
        /// Grey at each colour's lightness.
        case desaturate
        /// Shades spread so each is as common as any other.
        case equalize
        /// Ink added or taken away colour by colour: in the reds, yellows
        /// and so on, the whites, the neutrals and the blacks.
        case selectiveColor
        /// Dark areas opened up and bright ones brought down, each by the
        /// shades round it, so detail shows in both.
        case shadowsHighlights
        /// Pushed and pulled like something soft, by a mesh of offsets.
        case liquify
        /// Each pixel moved by a picture of its own: across by its first
        /// channel, down by its second, mid-grey moving nothing.
        case displace
        /// Shadows, midtones and highlights pushed towards a colour, lighter
        /// or darker, as Photoshop's Variations does.
        case variations
        /// A wide range of shades pressed into what shows, local contrast
        /// and detail kept, as Photoshop's HDR Toning does.
        case hdrToning
        /// Colours given the spread of another layer's, lighter, stronger
        /// or with a cast taken out, as Photoshop's Match Color does.
        case matchColor
        /// The Adjustments panel's tone and colour sliders, kept on the layer
        /// to change later; see `adjustmentValues`. Made from the panel, not
        /// the add menu.
        case adjust
        /// One of the Looks panel's looks, at `amount` intensity; see
        /// `look`. Made from the panel, not the add menu.
        case look

        package var id: String { rawValue }

        /// Tone and colour first, then the blurs and the mosaic, which is how
        /// the add menu groups them.
        package static let groups: [[Kind]] = categories.map(\.kinds)

        /// The add menu's groups, as Photoshop's Filter menu has them: tone
        /// and colour first, then menus of their own by what they do.
        package static let categories: [(titleKey: String?, kinds: [Kind])] = [
            (nil, [.blackAndWhite, .sepia, .saturation, .brightness, .contrast]),
            (nil, [.levels, .curves, .colorBalance, .gradientMap, .hsl, .replaceColor]),
            ("FilterCategory.Adjustments", [.exposure, .vibrance, .photoFilter, .channelMixer, .selectiveColor, .matchColor, .variations, .desaturate, .invert, .posterize,
                                            .threshold, .solarize, .equalize, .shadowsHighlights, .hdrToning]),
            ("FilterCategory.Blur", [.gaussianBlur, .motionBlur, .zoomBlur, .spinBlur, .lensBlur, .boxBlur, .surfaceBlur, .smartBlur,
                                     .blur, .blurMore, .average]),
            ("FilterCategory.Noise", [.noiseReduction, .reduceNoise, .despeckle, .addNoise, .median, .dustAndScratches]),
            ("FilterCategory.Sharpen", [.unsharpMask, .sharpen, .sharpenMore, .sharpenEdges]),
            ("FilterCategory.Distort", [.twirl, .pinch, .spherize, .zigzag, .ripple, .wave, .shear, .polarCoordinates, .displace, .liquify, .lensCorrection]),
            ("FilterCategory.Stylize", [.emboss, .findEdges, .traceContour, .wind, .diffuse, .tiles, .extrude]),
            ("FilterCategory.Pixelate", [.mosaic, .halftone, .crystallize, .pointillize, .mezzotint, .facet, .fragment]),
            ("FilterCategory.Render", [.clouds, .differenceClouds, .fibers, .lensFlare]),
            ("FilterCategory.Video", [.deInterlace, .ntscColors]),
            ("FilterCategory.Other", [.highPass, .minimum, .maximum, .offset, .custom]),
        ]

        package var label: String {
            switch self {
            case .invert, .posterize, .threshold, .exposure, .vibrance, .photoFilter, .solarize,
                 .boxBlur, .blur, .blurMore, .average, .surfaceBlur, .smartBlur, .sharpen, .sharpenMore, .sharpenEdges,
                 .median, .minimum, .maximum, .dustAndScratches, .addNoise, .reduceNoise, .despeckle,
                 .offset, .custom, .findEdges, .traceContour, .fragment, .facet, .wind, .diffuse, .tiles, .extrude, .crystallize, .pointillize, .mezzotint,
                 .spherize, .polarCoordinates, .shear, .zigzag, .ripple, .wave, .spinBlur, .deInterlace, .ntscColors, .clouds, .differenceClouds, .fibers, .lensFlare,
                 .channelMixer, .desaturate, .equalize, .matchColor, .hdrToning, .variations, .displace, .liquify, .shadowsHighlights, .selectiveColor:
                return String(localized: String.LocalizationValue("LayerFilter." + rawValue.prefix(1).uppercased() + rawValue.dropFirst()))
            case .blackAndWhite: return String(localized: "LayerFilter.BlackAndWhite")
            case .sepia: return String(localized: "LayerFilter.Sepia")
            case .saturation: return String(localized: "LayerFilter.Saturation")
            case .brightness: return String(localized: "LayerFilter.Brightness")
            case .contrast: return String(localized: "LayerFilter.Contrast")
            case .levels: return String(localized: "LayerFilter.Levels")
            case .curves: return String(localized: "LayerFilter.Curves")
            case .colorBalance: return String(localized: "LayerFilter.ColorBalance")
            case .gradientMap: return String(localized: "LayerFilter.GradientMap")
            case .hsl: return String(localized: "LayerFilter.HSL")
            case .replaceColor: return String(localized: "LayerFilter.ReplaceColor")
            case .gaussianBlur: return String(localized: "LayerFilter.GaussianBlur")
            case .motionBlur: return String(localized: "LayerFilter.MotionBlur")
            case .zoomBlur: return String(localized: "LayerFilter.ZoomBlur")
            case .lensBlur: return String(localized: "LayerFilter.LensBlur")
            case .noiseReduction: return String(localized: "LayerFilter.NoiseReduction")
            case .mosaic: return String(localized: "LayerFilter.Mosaic")
            case .lensCorrection: return String(localized: "LayerFilter.LensCorrection")
            case .unsharpMask: return String(localized: "LayerFilter.UnsharpMask")
            case .highPass: return String(localized: "LayerFilter.HighPass")
            case .twirl: return String(localized: "LayerFilter.Twirl")
            case .pinch: return String(localized: "LayerFilter.Pinch")
            case .emboss: return String(localized: "LayerFilter.Emboss")
            case .halftone: return String(localized: "LayerFilter.Halftone")
            case .adjust: return String(localized: "Panel.Adjustments.Title")
            case .look: return String(localized: "Panel.Looks.Title")
            }
        }

        package var symbolName: String {
            switch self {
            case .invert: return "circle.righthalf.filled.inverse"
            case .posterize: return "square.stack.3d.up"
            case .threshold: return "circle.lefthalf.striped.horizontal"
            case .exposure: return "plusminus.circle"
            case .vibrance: return "rainbow"
            case .photoFilter: return "camera.filters"
            case .solarize: return "sun.horizon"
            case .boxBlur: return "square.dashed"
            case .blur: return "drop"
            case .blurMore: return "drop.fill"
            case .average: return "equal.square"
            case .surfaceBlur: return "circle.dotted"
            case .smartBlur: return "circle.dotted.circle"
            case .sharpen: return "rhombus"
            case .sharpenMore: return "rhombus.fill"
            case .sharpenEdges: return "square.on.square.dashed"
            case .median: return "line.3.horizontal.decrease"
            case .minimum: return "arrow.down.right.and.arrow.up.left"
            case .maximum: return "arrow.up.left.and.arrow.down.right"
            case .dustAndScratches: return "sparkles"
            case .addNoise: return "aqi.high"
            case .reduceNoise: return "wand.and.rays"
            case .despeckle: return "wand.and.rays.inverse"
            case .offset: return "arrow.up.and.down.and.arrow.left.and.right"
            case .custom: return "square.grid.3x3"
            case .findEdges: return "square.dashed.inset.filled"
            case .traceContour: return "point.topleft.down.to.point.bottomright.curvepath"
            case .fragment: return "square.on.square"
            case .facet: return "hexagon"
            case .wind: return "wind.snow"
            case .diffuse: return "circle.dotted.and.circle"
            case .tiles: return "square.grid.2x2"
            case .extrude: return "cube.transparent"
            case .crystallize: return "diamond"
            case .pointillize: return "circle.grid.cross"
            case .mezzotint: return "rectangle.pattern.checkered"
            case .spherize: return "globe"
            case .polarCoordinates: return "circle.circle"
            case .shear: return "scribble.variable"
            case .zigzag: return "dot.radiowaves.left.and.right"
            case .ripple: return "water.waves"
            case .wave: return "waveform"
            case .spinBlur: return "arrow.trianglehead.2.clockwise.rotate.90"
            case .deInterlace: return "line.3.horizontal"
            case .ntscColors: return "tv"
            case .clouds: return "cloud"
            case .differenceClouds: return "cloud.fill"
            case .fibers: return "line.3.horizontal.decrease.circle"
            case .lensFlare: return "sun.min"
            case .channelMixer: return "slider.horizontal.3"
            case .desaturate: return "drop.degreesign.slash"
            case .equalize: return "chart.bar.xaxis"
            case .matchColor: return "paintpalette"
            case .hdrToning: return "camera.aperture"
            case .variations: return "square.grid.3x3.square"
            case .displace: return "square.3.layers.3d.down.right"
            case .liquify: return "hand.draw"
            case .shadowsHighlights: return "circle.lefthalf.filled.righthalf.striped.horizontal"
            case .selectiveColor: return "eyedropper.halffull"
            case .blackAndWhite: return "circle.righthalf.filled"
            case .sepia: return "sun.dust"
            case .saturation: return "drop.halffull"
            case .brightness: return "sun.max"
            case .contrast: return "circle.lefthalf.filled"
            case .levels: return "chart.bar.fill"
            case .curves: return "point.bottomleft.forward.to.point.topright.scurvepath"
            case .colorBalance: return "paintpalette"
            case .gradientMap: return "swatchpalette"
            case .hsl: return "paintpalette.fill"
            case .replaceColor: return "eyedropper.full"
            case .gaussianBlur: return "aqi.medium"
            case .motionBlur: return "wind"
            case .zoomBlur: return "scope"
            case .lensBlur: return "camera.aperture"
            case .noiseReduction: return "wand.and.stars"
            case .mosaic: return "square.grid.3x3.fill"
            case .lensCorrection: return "camera.metering.center.weighted"
            case .unsharpMask: return "triangle"
            case .highPass: return "waveform.path"
            case .twirl: return "tornado"
            case .pinch: return "arrow.down.right.and.arrow.up.left.circle"
            case .emboss: return "square.stack.3d.down.forward"
            case .halftone: return "circle.grid.3x3"
            case .adjust: return "slider.horizontal.3"
            case .look: return "wand.and.sparkles"
            }
        }

        /// Filters that push either way from no change have zero in the
        /// middle; the rest run from nothing to full strength.
        package var amountRange: ClosedRange<Double> {
            switch self {
            case .saturation, .brightness, .contrast, .lensCorrection, .twirl, .pinch: return -1...1
            default: return 0...1
            }
        }

        /// Where a new filter starts: enough to see it working.
        package var defaultAmount: Double {
            switch self {
            case .blackAndWhite, .sepia, .levels, .curves, .colorBalance, .gradientMap, .hsl: return 1
            case .replaceColor: return 0.3
            case .saturation: return 0.5
            case .brightness: return 0.2
            case .contrast: return 0.3
            case .gaussianBlur, .motionBlur, .zoomBlur, .lensBlur, .noiseReduction, .mosaic: return 0.3
            case .lensCorrection: return 0
            case .unsharpMask: return 0.5
            case .highPass: return 0.2
            case .twirl: return 0.5
            case .pinch: return 0.4
            case .emboss: return 0.6
            case .halftone: return 0.3
            case .invert, .posterize, .threshold, .exposure, .vibrance, .photoFilter, .solarize,
                 .boxBlur, .blur, .blurMore, .average, .surfaceBlur, .smartBlur, .sharpen, .sharpenMore, .sharpenEdges,
                 .median, .minimum, .maximum, .dustAndScratches, .addNoise, .reduceNoise, .despeckle,
                 .offset, .custom, .findEdges, .traceContour, .fragment, .facet, .wind, .diffuse, .tiles, .extrude, .crystallize, .pointillize, .mezzotint,
                 .spherize, .polarCoordinates, .shear, .zigzag, .ripple, .wave, .spinBlur, .deInterlace, .ntscColors, .clouds, .differenceClouds, .fibers, .lensFlare,
                 .channelMixer, .desaturate, .equalize, .matchColor, .hdrToning, .variations, .displace, .liquify, .shadowsHighlights, .selectiveColor,
                 .adjust, .look: return 1
            }
        }

        /// Filters that change each pixel by its colour alone, which can
        /// also be adjustment layers changing everything beneath them.
        package var isPerPixel: Bool {
            ![.equalize, .shadowsHighlights, .hdrToning, .matchColor].contains(self) && Self.groups.prefix(3).contains { $0.contains(self) }
        }

        /// Filters Core Image works out by mixing neighbouring pixels, which
        /// it is given shades as they look to mix.
        package var mixesShades: Bool {
            [.gaussianBlur, .zoomBlur, .lensBlur, .noiseReduction, .unsharpMask,
             .lensCorrection, .blur, .blurMore, .sharpen, .sharpenMore].contains(self)
        }

        /// Filters that are simply on or off.
        package var hasNoSettings: Bool {
            [.invert, .solarize, .blur, .blurMore, .average, .sharpen, .sharpenMore, .sharpenEdges, .despeckle,
             .findEdges, .facet, .ntscColors, .clouds, .differenceClouds, .desaturate, .equalize].contains(self)
        }

        package var hasAngle: Bool { [.motionBlur, .emboss].contains(self) }
        /// Filters set with their own controls rather than one amount.
        package var hasAmount: Bool {
            ![.levels, .curves, .colorBalance, .lensCorrection, .hsl, .replaceColor, .adjust].contains(self) && !hasNoSettings
                && (parameters.isEmpty || self == .blackAndWhite || self == .emboss)
        }
        package var hasCenter: Bool { [.zoomBlur, .twirl, .pinch, .spinBlur, .lensFlare].contains(self) }
        /// How far round each pixel a filter looks, set apart from its amount.
        package var hasRadius: Bool { self == .unsharpMask }
    }

    package var id = UUID()
    package var kind: Kind
    package var isEnabled = true
    /// Strength, within `kind.amountRange`.
    package var amount: Double
    /// Motion blur's direction, in degrees.
    package var angle: Double = 0
    /// Zoom blur's centre, as a fraction of the layer's width and height
    /// from its top left.
    package var centerX: Double = 0.5
    package var centerY: Double = 0.5
    /// Levels: the input shades that become black and white, and the
    /// midtone gamma. Optional so files from before them still open.
    package var black: Double?
    package var white: Double?
    package var gamma: Double?
    /// Curves: the output at inputs 0, ¼, ½, ¾ and 1.
    package var curve: [Double]?
    /// Levels set channel by channel, from a Photoshop file: for the
    /// combined channel, then red, green and blue, the input black and
    /// white, output black and white, and gamma. See `ChannelTones`.
    package var levelsChannels: [[Double]]?
    /// Curves set channel by channel, from a Photoshop file: for the
    /// combined channel, then red, green and blue, points as input and
    /// output pairs, flattened. An empty list is a straight line.
    package var curvePoints: [[Double]]?
    /// Photoshop's own Brightness/Contrast settings, from a Photoshop file,
    /// kept so it looks and saves as it did there. Any change in Easel
    /// lets go of them.
    package var photoshopBrightness: Double?
    package var photoshopContrast: Double?
    package var photoshopLegacyBrightnessContrast: Bool?
    /// Photoshop's own Hue/Saturation settings, from a Photoshop file: the
    /// master hue, saturation and lightness, then for each of its six
    /// ranges the four limits in degrees and its hue, saturation and
    /// lightness.
    package var photoshopHueSaturation: [Double]?
    /// Hue/Saturation's Colorize, from a Photoshop file: the hue in
    /// degrees, -180...180, the saturation and the lightness every colour
    /// takes.
    package var photoshopColorize: [Double]?

    /// The filter with any settings kept from a Photoshop file let go of.
    package var withoutPhotoshopSettings: LayerFilter {
        var copy = self
        copy.photoshopBrightness = nil
        copy.photoshopContrast = nil
        copy.photoshopLegacyBrightnessContrast = nil
        copy.photoshopHueSaturation = nil
        copy.photoshopColorize = nil
        copy.photoshopFilter = nil
        return copy
    }
    /// Adjust: the sliders' values in `Adjustments.Key` order, then the
    /// picked white balance's red, green and blue scales, if any.
    package var adjustmentValues: [Double]?
    /// Look: the `FilterPreset` it is, by name.
    package var look: String?
    /// Colour balance: how far the midtones lean to red, green and blue,
    /// each from -1 (cyan, magenta, yellow) to 1.
    package var balance: [Double]?
    /// Gradient map: the colours the darkest and lightest shades become.
    package var shadowColor: RGBAColor?
    package var highlightColor: RGBAColor?
    /// Lens correction: `amount` straightens bowing — towards 1 for lines
    /// bulging outwards, towards -1 for lines pinched in — while these pull
    /// red and blue fringes back into line and lighten or darken corners.
    package var fringing: Double?
    package var vignetteFix: Double?
    /// HSL: for each band of `hslBandHues` in turn, how far its hue turns,
    /// and how its saturation and lightness change, each -1...1.
    package var hslBands: [Double]?
    /// Replace colour: the colour picked out, and the hue, saturation and
    /// lightness changes made to it, each -1...1. `amount` is how near a
    /// colour must be to count.
    package var replaceSource: RGBAColor?
    package var replaceShift: [Double]?
    /// Settings for filters set by `kind.parameters`, in that order; any
    /// missing are at their defaults.
    package var values: [Double]?
    /// The colour a photo filter tints with, black and white's tint, or
    /// the foreground colour filters such as Tiles fill with.
    package var color: RGBAColor?
    /// The background colour filters such as Pointillize show between
    /// their dots.
    package var backgroundColor: RGBAColor?
    /// The Photoshop smart filter this came from, kept so a file saved
    /// again gets it back exactly, until the filter is changed here.
    package var photoshopFilter: PhotoshopFilterRecord?
    /// Liquify's offsets.
    package var mesh: FilterMesh?
    /// Displace's picture, and the name of the file it came from, which a
    /// Photoshop file names without holding the picture.
    package var displacementMap: Data?
    package var displacementMapName: String?

    /// The middle of each HSL band, as fractions of a turn: red, orange,
    /// yellow, green, aqua, blue, purple and magenta.
    package static let hslBandHues: [Double] = [0, 30, 60, 120, 180, 240, 270, 300].map { $0 / 360 }
    package static let neutralHSL = [Double](repeating: 0, count: 24)
    /// Unsharp mask: how wide the edges it sharpens are, as a fraction of
    /// the layer's longer side, from 0 to 1 (a hundredth of it).
    package var radius: Double?

    package static let straightCurve = [0, 0.25, 0.5, 0.75, 1.0]
    package static let neutralBalance = [0.0, 0, 0]
    package static let defaultShadowColor = RGBAColor(red: 0.16, green: 0.05, blue: 0.35)
    package static let defaultHighlightColor = RGBAColor(red: 1, green: 0.78, blue: 0.45)

    package init(kind: Kind) {
        self.kind = kind
        amount = kind.defaultAmount
        if !kind.parameters.isEmpty { values = kind.parameters.map(\.defaultValue) }
        color = kind.defaultColor
    }
}

extension Layer {
    /// The filters that are switched on, in the order they run.
    package var activeFilters: [LayerFilter] { filters.filter(\.isEnabled) }

    package var hasActiveFilters: Bool { filters.contains { $0.isEnabled } }

    /// The layer's pixels as they show: filters and mask applied, at full size.
    package var renderedImage: CGImage {
        guard hasActiveFilters || activeMask != nil else { return image.cgImage }
        return FilterCache.shared.image(
            for: FilterCache.Key(layer: self, maxPixelSize: nil, includesMask: true), source: image, mask: activeMask,
            filterMask: activeFilterMask
        )
    }
}

extension Composition {
    package mutating func runFilters(_ action: String, on id: Layer.ID) {
        guard let layer = self[id], !layer.isAdjustment else { return }
        if action == "saveFilters" {
            savedFilters = layer.filters
            return
        }
        let batch = action == "batchFilters"
        let chain = batch ? layer.filters : savedFilters
        for index in layers.indices {
            let target = layers[index]
            guard !target.isAdjustment, !isLocked(target) else { continue }
            if batch {
                guard target.id != id, target.isVisible, ancestors(of: target.groupID).allSatisfy(\.isVisible) else { continue }
            } else if target.id != id { continue }
            if action == "autoNoise" {
                guard let filter = target.adaptiveNoiseFilter() else { continue }
                layers[index].filters.append(filter)
            } else {
                layers[index].filters += chain.map { original in
                    var copy = original
                    copy.id = UUID()
                    return copy
                }
            }
        }
    }
}

extension Layer {
    package func adaptiveNoiseFilter() -> LayerFilter? {
        guard let pixels = Bitmap.pixels(of: image.cgImage), pixels.width > 1, pixels.height > 1 else { return nil }
        let step = max(2, max(pixels.width, pixels.height) / 256)
        var differences: [Double] = []
        func luma(_ i: Int) -> Double {
            (Double(pixels.bytes[i]) + 2 * Double(pixels.bytes[i + 1]) + Double(pixels.bytes[i + 2])) / 4
        }
        for y in stride(from: 0, to: pixels.height - 1, by: step) {
            for x in stride(from: 0, to: pixels.width - 1, by: step) {
                let i = (y * pixels.width + x) * 4
                let j = i + pixels.width * 4
                guard pixels.bytes[i + 3] > 240, pixels.bytes[i + 7] > 240,
                      pixels.bytes[j + 3] > 240, pixels.bytes[j + 7] > 240 else { continue }
                differences.append(abs(luma(i) - luma(i + 4) - luma(j) + luma(j + 4)) / 2)
            }
        }
        guard !differences.isEmpty else { return nil }
        differences.sort()
        let sigma = differences[differences.count / 2] / 0.67449
        var filter = LayerFilter(kind: .noiseReduction)
        filter.amount = min(1, max(0.01, sigma / 25.5))
        return filter
    }
}
