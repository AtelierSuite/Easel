import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import Easel
@testable import Paintbrush

@Suite("Saving Photoshop documents")
struct PSDWriterTests {
    @Test(arguments: [false, true])
    func noisyLayersLargerThanOneChunk(large: Bool) throws {
        let side = 1201
        var seed: UInt32 = 7
        func noise() throws -> CGImage {
            var bytes = [UInt8](repeating: 255, count: side * side * 4)
            for index in bytes.indices where index % 4 != 3 {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                bytes[index] = UInt8(seed >> 24)
            }
            return try #require(PixelBuffer(width: side, height: side, bytes: bytes).makeImage())
        }
        let size = CGSize(width: side, height: side)
        let images = [try noise(), try noise()]
        let original = Composition(size: size, layers: images.map { Layer(name: "Noise", image: LayerImage($0), canvasSize: size) })
        let data = try PSDWriter.data(for: original, large: large)
        #expect(data.count > 8 << 20)
        let opened = try PSDReader.composition(from: data)
        #expect(opened.layers.count == 2)
        for (layer, image) in zip(opened.layers, images) {
            #expect(Bitmap.pixels(of: layer.image.cgImage)?.bytes == Bitmap.pixels(of: image)?.bytes)
        }
    }

    @Test(arguments: [false, true], [false, true])
    func maskedShapeAndEffects(large: Bool, enabled: Bool) throws {
        let canvas = CGSize(width: 96, height: 64)
        let nodes = [(24, 12), (72, 12), (72, 52), (24, 52)].map { VectorNode(point: CGPoint(x: $0.0, y: $0.1)) }
        let path = VectorPath(nodes: nodes, isClosed: true, fill: .white, fillGradient: .fading(.white),
                              gradientAngle: 0, stroke: .black, strokeWidth: 2)
        var layer = Layer.vector([path], name: "Masked")
        let visible = Selection(shape: .rectangle(CGRect(x: 0, y: 0, width: 48, height: 64)))
        layer.mask = .revealing(visible, of: layer, canvasSize: canvas)
        layer.mask?.isEnabled = enabled
        layer.effects = [LayerEffect(kind: .dropShadow)]
        let picture = Composition(size: canvas, layers: [layer])
        var opened = try PSDReader.composition(from: PSDWriter.data(for: picture, large: large))
        var content = try #require(opened.layers.first?.vector)
        #expect(content.paths.first?.fillGradient == path.fillGradient)
        #expect(content.paths.first?.strokeWidth == 2)
        #expect(opened.layers[0].effects.first?.kind == .dropShadow)
        #expect(opened.layers[0].mask?.isEnabled == enabled)
        opened.layers[0].effects = []
        opened.layers[0].mask?.isEnabled = true
        content.paths[0].nodes[0].point.x -= 16
        content.paths[0].nodes[3].point.x -= 16
        opened.layers[0].setVector(content)
        let second = try PSDReader.composition(from: PSDWriter.data(for: opened, large: !large))
        let saved = try #require(second.layers.first)
        #expect(saved.mask?.image.size == saved.image.size)
        let mask = try #require(saved.mask)
        for x in [42, 46, 49, 52] {
            let point = saved.localPoint(CGPoint(x: x, y: 32))
            let alpha = TestImages.pixel(mask.image.cgImage, x: Int(point.x), y: Int(point.y)).alpha
            #expect(alpha == (x < 48 ? 255 : 0))
        }
        #expect(saved.vector?.paths.first?.fillGradient != nil)
    }

    @Test(arguments: VectorStrokeStyle.Alignment.allCases, [false, true])
    func editablePhotoshopStrokes(alignment: VectorStrokeStyle.Alignment, large: Bool) throws {
        let size = CGSize(width: 64, height: 64)
        let nodes = [(10, 10), (50, 10), (50, 50), (10, 50)].map { VectorNode(point: CGPoint(x: $0.0, y: $0.1)) }
        let ink = RGBAColor(red: 0, green: 0, blue: 1, alpha: 0.5)
        for dash in VectorStrokeStyle.Dash.allCases {
            let closed = alignment != .center
            let style = VectorStrokeStyle(dash: dash, cap: dash == .dotted ? .round : .square, join: .bevel, alignment: alignment)
            let path = VectorPath(nodes: closed ? nodes : Array(nodes.prefix(2)), isClosed: closed, fill: closed ? .white : nil,
                                  stroke: ink, strokeWidth: 4, strokeStyle: style)
            let picture = Composition(size: size, layers: [.vector([path], name: "Outline")])
            let data = try PSDWriter.data(for: picture, large: large)
            let restored = try PSDReader.composition(from: data)
            var content = try #require(restored.layers.first?.vector)
            let result = try #require(content.paths.first)
            #expect(result.strokeStyle == style)
            #expect(result.strokeWidth == 4)
            #expect(result.stroke == ink)
            #expect(result.isClosed == closed)
            #expect(result.fill == path.fill)
            #expect(result.nodes.count == path.nodes.count)
            content.paths[0].strokeWidth = 2
            var changed = restored
            changed.layers[0].setVector(content)
            let next = try PSDReader.composition(from: PSDWriter.data(for: changed, large: large))
            #expect(next.layers.first?.vector?.paths.first?.strokeWidth == 2)
        }
    }

    @Test(arguments: PaintGradient.Kind.allCases, [false, true])
    func editableCompoundGradient(kind: PaintGradient.Kind, large: Bool) throws {
        func square(_ min: Double, _ max: Double) -> [VectorNode] {
            [(min, min), (max, min), (max, max), (min, max)].map { VectorNode(point: CGPoint(x: $0.0, y: $0.1)) }
        }
        let middle = RGBAColor(red: 1, green: 0, blue: 0, alpha: 0.5)
        let gradient = PaintGradient(kind: kind, stops: [
            .init(location: 0, color: .black), .init(location: 0.25, color: middle), .init(location: 1, color: .white)
        ])
        let path = VectorPath(nodes: square(4, 60), isClosed: true, extraContours: [square(20, 44)], fill: .black,
                              fillGradient: gradient, gradientAngle: 32, strokeWidth: 0)
        let original = Composition(size: CGSize(width: 64, height: 64), layers: [.vector([path], name: "Ring")])
        let file = try PSDWriter.data(for: original, large: large)
        let copy = try PSDReader.composition(from: file)
        var shape = try #require(copy.layers.first?.vector)
        #expect(shape.paths.first?.extraContours?.first?.count == 4)
        #expect(shape.paths.first?.fillGradient == gradient)
        #expect(shape.paths.first?.gradientAngle == 32)
        let bytes = try #require(Bitmap.pixels(of: CompositionRenderer.render(copy))).bytes
        #expect(bytes[(32 * 64 + 32) * 4 + 3] == 0)
        #expect(bytes[(8 * 64 + 8) * 4 + 3] > 100)
        shape.paths[0].gradientAngle = -12
        var changed = copy
        changed.layers[0].setVector(shape)
        let updated = try PSDReader.composition(from: PSDWriter.data(for: changed, large: large))
        #expect(updated.layers.first?.vector?.paths.first?.gradientAngle == -12)
    }

    @Test(arguments: PaintGradient.Kind.allCases, [false, true])
    func positionedGradient(kind: PaintGradient.Kind, large: Bool) throws {
        let canvas = CGSize(width: 128, height: 128)
        let nodes = [(32, 40), (96, 40), (96, 88), (32, 88)].map { VectorNode(point: CGPoint(x: $0.0, y: $0.1)) }
        let gradient = PaintGradient(kind: kind, stops: [.init(location: 0, color: .black), .init(location: 1, color: .white)])
        var path = VectorPath(nodes: nodes, isClosed: true, fill: .black, fillGradient: gradient, gradientAngle: 0, strokeWidth: 0)
        path.gradientPlacement = .init(start: CGPoint(x: 0.25, y: 0.375), end: CGPoint(x: 0.625, y: 0.375))
        var layer = Layer.vector([path], name: "Shifted")
        layer.transform.rotation = .pi / 2
        if kind == .linear || kind == .reflected { layer.transform.scaleX = 1.5 }
        let original = Composition(size: canvas, layers: [layer])
        let copy = try PSDReader.composition(from: PSDWriter.data(for: original, large: large))
        let restored = try #require(copy.layers.first?.vector?.paths.first)
        #expect(restored.fillGradient?.kind == kind)
        let line = restored.gradientLine
        let start = line.start.applying(copy.layers[0].affineTransform)
        let end = line.end.applying(copy.layers[0].affineTransform)
        #expect(abs(start.x - 70) < 0.001)
        #expect(abs(start.y - (64 - 16 * layer.transform.scaleX)) < 0.001)
        #expect(abs(end.x - 70) < 0.001)
        #expect(abs(end.y - (64 + 8 * layer.transform.scaleX)) < 0.001)
    }

    @Test func canvasGradientWithIndependentMidpoints() throws {
        let canvas = CGSize(width: 128, height: 64)
        let nodes = [(16, 8), (112, 8), (112, 56), (16, 56)].map { VectorNode(point: CGPoint(x: $0.0, y: $0.1)) }
        let path = VectorPath(nodes: nodes, isClosed: true, fill: .black, strokeWidth: 0)
        let blocks = try #require(PSDVectorMask.shape(.vector([path], name: "Mask"), canvas: canvas))
        let mask = try #require(blocks.first { $0.key == "vmsk" }?.data)
        func stop(_ location: Int32, _ midpoint: Int32, _ key: String, _ value: PSDDescriptor.Value) -> PSDDescriptor.Value {
            .descriptor(PSDDescriptor(classID: "null", items: [
                ("Lctn", .integer(location)), ("Mdpn", .integer(midpoint)), (key, value)
            ]))
        }
        let ramp = PSDDescriptor(classID: "Grdn", items: [
            ("Clrs", .list([stop(0, 25, "Clr ", .rgb(.black)), stop(4096, 50, "Clr ", .rgb(.white))])),
            ("Trns", .list([stop(0, 75, "Opct", .double(0)), stop(4096, 50, "Opct", .double(100))]))
        ])
        let offset = PSDDescriptor(classID: "Pnt ", items: [("Hrzn", .unit("#Prc", 6.25)), ("Vrtc", .unit("#Prc", -12.5))])
        let block = PSDDescriptor(classID: "null", items: [
            ("Grad", .descriptor(ramp)), ("Angl", .unit("#Ang", 0)), ("Algn", .bool(false)),
            ("Scl ", .unit("#Prc", 50)), ("Ofst", .descriptor(offset)), ("Rvrs", .bool(true))
        ]).versionedBytes
        let shape = try #require(PSDVectorMask.gradientPath(block, mask: mask, canvas: canvas))
        #expect(shape.gradientLine.start == CGPoint(x: 40, y: 24))
        #expect(shape.gradientLine.end == CGPoint(x: 104, y: 24))
        let stops = try #require(shape.fillGradient?.stops)
        #expect(stops.map(\.location) == [0, 0.25, 0.75, 1])
        #expect(stops[1].color.alpha == 0.5)
        #expect(stops[2].color.red == 0.5)
        let original = Composition(size: canvas, layers: [.vector([shape], name: "Canvas gradient")])
        let copy = try PSDReader.composition(from: PSDWriter.data(for: original))
        let expected = try #require(PSDFills.gradient(block, canvas: canvas, bounds: nil))
        let actual = CompositionRenderer.render(copy)
        for x in [37, 44, 52, 68, 85, 93] {
            let a = TestImages.pixel(expected, x: x, y: 28)
            let b = TestImages.pixel(actual, x: x, y: 28)
            #expect(abs(a.alpha - b.alpha) <= 2)
            #expect(abs(a.red - b.red) <= 4)
        }
    }

    private let size = CGSize(width: 20, height: 10)

    @Test(arguments: [16, 32], [false, true])
    func retainMaskSamplesThroughArchiveInversionAndExport(depth: Int, large: Bool) throws {
        let size = CGSize(width: 2, height: 1)
        let mask = depth == 16 ? Data([0x40, 1, 0x40, 2]) : Data([0x3e, 0x80, 0, 4, 0x3e, 0x80, 0, 8])
        let channel = PrecisionRaster(mode: 1, depth: depth, planes: [mask], profile: nil)
        let source = PrecisionRaster(mode: 3, depth: depth, planes: [mask, mask, mask], profile: nil)
        let image = LayerImage(Bitmap.solid(size: size, color: .white), precision: source)
        var layer = Layer(name: "Masked", image: image, canvasSize: size)
        layer.mask = LayerMask(image: LayerImage(Bitmap.solid(size: size, color: .white.withAlpha(0.25)), precision: channel))
        let original = Composition(size: size, layers: [layer])
        let saved = try PSDWriter.data(for: original, large: large)
        #expect(Data(saved.suffix(mask.count)) == mask)
        let imported = try PSDReader.composition(from: saved)
        var copy = try CompositionArchive.composition(fromZip: CompositionArchive.zipped(imported))
        let restored = try #require(copy.layers[0].mask)
        #expect(restored.image.precision?.planes.first == mask)
        let coverage = Bitmap.render(size: size) { context in
            context.setFillColor(RGBAColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        let painted = Painter.apply(coverage: coverage, toMask: restored.image, of: copy.layers[0], hides: true)
        let values = try #require(painted.precision?.planes.first)
        #expect(channel.sample(Array(values), 0) == 0)
        #expect(values.suffix(depth / 8) == mask.suffix(depth / 8))
        copy.layers[0].mask = restored.inverted()
        let updated = try PSDWriter.data(for: copy, large: large)
        let alpha = Array(updated.suffix(mask.count))
        #expect(channel.sample(alpha, 0) == 1 - channel.sample(Array(mask), 0))
        #expect(channel.sample(alpha, 1) == 1 - channel.sample(Array(mask), 1))
        let roundTrip = try PSDReader.composition(from: updated)
        #expect(roundTrip.layers.first?.mask?.image.precision?.planes.first == Data(alpha))
    }

    @Test(arguments: [16, 32], [false, true])
    func placeNativePixelsAndMasks(depth: Int, large: Bool) throws {
        let size = CGSize(width: 2, height: 2)
        let values = depth == 16 ? [0x4001, 0x4003, 0x4005, 0x4007].map { Double($0) / 65535 } : [3.125, -0.25, 0.5, 2]
        let format = PrecisionRaster(mode: 1, depth: depth, planes: [], profile: nil)
        func plane(_ samples: [Double]) -> Data {
            var bytes = [UInt8](repeating: 0, count: samples.count * depth / 8)
            for i in samples.indices { format.store(samples[i], in: &bytes, at: i) }
            return Data(bytes)
        }
        func image(_ samples: [Double]) -> LayerImage {
            let source = PrecisionRaster(mode: 1, depth: depth, planes: [plane(samples)], profile: nil)
            return LayerImage(Bitmap.solid(size: size, color: .white), precision: source)
        }
        var layer = Layer(name: "Placed", image: image(values), canvasSize: size)
        let mask = [0.125, 0.25, 0.5, 0.75]
        layer.mask = LayerMask(image: image(mask))
        layer.transform.rotation = .pi / 2
        let data = try PSDWriter.data(for: Composition(size: size, layers: [layer]), large: large)
        let rotated = try #require(PSDReader.composition(from: data).layers.first)
        let order = [2, 0, 3, 1]
        #expect(rotated.image.precision?.planes.first == plane(order.map { values[$0] }))
        #expect(rotated.mask?.image.precision?.planes.first == plane(order.map { mask[$0] }))
        layer.transform.rotation = 0
        layer.transform.scaleX = -1
        #expect(layer.aligned(in: size).image.precision?.planes.first == plane([1, 0, 3, 2].map { values[$0] }))
        layer.transform.scaleX = 1
        layer.transform.position.x += 0.5
        let shifted = try #require(layer.aligned(in: size).image.precision)
        #expect(shifted.planes[0].prefix(depth / 4) == plane([values[0], (values[0] + values[1]) / 2]))
        #expect(shifted.planes[1] == plane([0.5, 1, 0.5, 1]))
        layer.transform.position.x = 1
        layer.transform.scaleX = 2
        let scaled = try #require(layer.aligned(in: size).image.precision)
        #expect(scaled.planes[1] == plane([1, 1, 1, 1]))
    }

    @Test(arguments: [16, 32], [false, true])
    func preserveExtraChannelsThroughRenameAndArchive(depth: Int, large: Bool) throws {
        let size = CGSize(width: 2, height: 1)
        let bytes = depth == 16 ? Data([64, 1, 64, 2]) : Data([62, 128, 0, 4, 62, 128, 0, 8])
        let spot = Data(bytes.suffix(depth / 8)) + Data(bytes.prefix(depth / 8))
        let source = PrecisionRaster(mode: 3, depth: depth, planes: [bytes, bytes, bytes], profile: nil)
        let image = LayerImage(Bitmap.solid(size: size, color: .white), precision: source)
        var document = Composition(size: size, layers: [Layer(name: "RGB", image: image, canvasSize: size)])
        document.channels = [
            SavedChannel(name: "Alpha", samples: Data([64, 64]), photoshopSamples: bytes),
            SavedChannel(name: "Plate", samples: Data([191, 191]), displayInfo: SavedChannel.display(.white, spot: true), photoshopSamples: spot)
        ]
        let original = try PSDWriter.data(for: document, large: large)
        let imported = try PSDReader.composition(from: original)
        var copy = try CompositionArchive.composition(fromZip: CompositionArchive.zipped(imported))
        try #require(copy.channels.count == 2)
        copy.renameChannel(copy.channels[1].id.uuidString, to: "Ink")
        #expect(copy.channels[1].isSpot)
        let exported = try PSDWriter.data(for: copy, large: !large)
        #expect(exported.suffix(bytes.count * 2) == bytes + spot)
        copy.channels[1].samples[0] = 255
        let updated = Data(count: depth / 8) + spot.suffix(depth / 8)
        #expect(copy.channels[1].photoshopSamples == updated)
        let edited = try PSDWriter.data(for: copy)
        #expect(edited.suffix(bytes.count) == updated)
        copy.flip(horizontal: true)
        let flipped = try PSDWriter.data(for: copy)
        #expect(flipped.suffix(bytes.count * 2) == spot + Data(spot.suffix(depth / 8)) + Data(count: depth / 8))
        copy.rotate(clockwise: true)
        copy.resizeCanvas(to: CGSize(width: 3, height: 2), anchor: .zero)
        let empty = Data(count: depth / 4)
        let paper = depth == 16 ? Data(repeating: 255, count: 4) : Data([63, 128, 0, 0, 63, 128, 0, 0])
        let alpha = Data(spot.prefix(depth / 8)) + empty + Data(spot.suffix(depth / 8)) + empty
        let ink = Data(spot.suffix(depth / 8)) + paper + Data(count: depth / 8) + paper
        let enlarged = try PSDWriter.data(for: copy, large: large)
        #expect(enlarged.suffix(alpha.count + ink.count) == alpha + ink)
        copy.crop(to: CGRect(x: 0, y: 1, width: 1, height: 1))
        #expect(copy.channels.first?.photoshopSamples == Data(spot.suffix(depth / 8)))
    }

    @Test(arguments: [16, 32])
    func perspectiveAndMirrorKeepChannelsAndMasks(depth: Int) throws {
        let size = CGSize(width: 3, height: 2)
        let step = depth / 8
        func plane(_ values: [UInt8]) -> Data {
            var data = Data()
            for v in values {
                data.append(contentsOf: depth == 16 ? [64, v] : [62, 128, 0, v])
            }
            return data
        }
        let source = plane([1, 2, 3, 4, 5, 6])
        let raster = PrecisionRaster(mode: 1, depth: depth, planes: [source], profile: nil)
        let image = LayerImage(Bitmap.solid(size: size, color: .white), precision: raster)
        var layer = Layer(name: "Gray", image: image, canvasSize: size)
        layer.mask = LayerMask(image: image)
        var folder = LayerGroup(name: "Masked")
        folder.mask = GroupMask(image: image, transform: layer.transform)
        layer.groupID = folder.id
        var doc = Composition(size: size, layers: [layer], groups: [folder])
        doc.channels = [SavedChannel(name: "Alpha", samples: Data(repeating: 64, count: 6), photoshopSamples: source)]
        doc.perspectiveCrop(to: [CGPoint(x: 1, y: 0), CGPoint(x: 3, y: 0), CGPoint(x: 3, y: 2), CGPoint(x: 1, y: 2)])
        let expected = plane([2, 3, 5, 6])
        #expect(doc.layers.first?.image.precision?.planes.first == expected)
        #expect(doc.layers.first?.mask?.image.precision?.planes.first == expected)
        #expect(doc.groups.first?.mask?.image.precision?.planes.first == expected)
        #expect(doc.channels.first?.photoshopSamples == expected)
        doc.resizeCanvas(to: CGSize(width: 4, height: 2), extend: true)
        let file = try PSDWriter.data(for: doc)
        #expect(file[23] == UInt8(depth))
        #expect(file.suffix(step * 8) == Data(count: step) + plane([2, 3]) + Data(count: step * 2) + plane([5, 6]) + Data(count: step))
        #expect(doc.layers.first?.image.precision?.planes.first?.prefix(step) == plane([2]))
    }

    @Test(arguments: [16, 32], [false, true])
    func clippedLayersAndMaskedFoldersKeepSamples(depth: Int, large: Bool) throws {
        let size = CGSize(width: 1, height: 1)
        func plane(_ value: Double) -> Data {
            if depth == 16 {
                let word = UInt16((value * 65535).rounded())
                return Data([UInt8(word >> 8), UInt8(truncatingIfNeeded: word)])
            }
            let bits = Float(value).bitPattern
            return Data([24, 16, 8, 0].map { UInt8(truncatingIfNeeded: bits >> $0) })
        }
        func image(_ planes: [Data]) -> LayerImage {
            let raster = PrecisionRaster(mode: 1, depth: depth, planes: planes, profile: nil)
            return LayerImage(Bitmap.solid(size: size, color: .white), precision: raster)
        }
        let coverage = depth == 16 ? 32769.0 / 65535 : 0.500125
        let mask = depth == 16 ? 16387.0 / 65535 : 0.250125
        let tint = depth == 16 ? 49153.0 / 65535 : 1.375
        var group = LayerGroup(name: "Isolated")
        group.blendMode = .normal
        group.mask = GroupMask(image: image([plane(mask)]), transform: LayerTransform(position: CGPoint(x: 0.5, y: 0.5)))
        var base = Layer(name: "Base", image: image([plane(0.2), plane(coverage)]), canvasSize: size)
        base.groupID = group.id
        var clipped = Layer(name: "Clip", image: image([plane(tint)]), canvasSize: size)
        clipped.groupID = group.id
        clipped.isClipped = true
        var document = Composition(size: size, layers: [base, clipped], groups: [group])
        let file = try PSDWriter.data(for: document, large: large)
        let effective = depth == 16 ? coverage * mask : Double(Float(coverage)) * Double(Float(mask))
        #expect(file.suffix(depth / 4) == plane(tint) + plane(effective))
        let copy = try PSDReader.composition(from: file)
        #expect(copy.groups.first?.mask?.image.precision?.planes.first == plane(mask))
        #expect(copy.layers.last?.isClipped == true)
        #expect(copy.layers.first?.image.precision?.planes.last == plane(coverage))
        let archived = try CompositionArchive.composition(fromZip: CompositionArchive.zipped(copy))
        #expect(archived.groups.first?.mask?.image.precision?.planes.first == plane(mask))
        let second = try PSDWriter.data(for: archived, large: large)
        #expect(second.suffix(depth / 4) == file.suffix(depth / 4))
        document.groups[0].mask?.isEnabled = false
        let disabled = try PSDWriter.data(for: document, large: large)
        #expect(disabled.suffix(depth / 4) == plane(tint) + plane(coverage))
        document.layers[0].isVisible = false
        let hidden = try PSDWriter.data(for: document, large: large)
        #expect(hidden.suffix(depth / 4) == Data(count: depth / 4))
    }

    @Test(arguments: [1, 3, 4], [false, true])
    func nativeBlendInNestedFolders(mode: Int, large: Bool) throws {
        let size = CGSize(width: 1, height: 1)
        func layer(_ name: String, _ bytes: [UInt8]) -> Layer {
            let raster = PrecisionRaster(mode: mode, depth: 16, planes: Array(repeating: Data(bytes), count: mode), profile: nil)
            return Layer(name: name, image: LayerImage(Bitmap.solid(size: size, color: .white), precision: raster), canvasSize: size)
        }
        let root = LayerGroup(name: "Outer")
        let nested = LayerGroup(name: "Inner", parentID: root.id)
        let bottom = layer("Base", [128, 0])
        var top = layer("Tint", [64, 2])
        top.groupID = nested.id
        top.blendMode = .multiply
        var document = Composition(size: size, layers: [bottom, top], groups: [root, nested])
        let file = try PSDWriter.data(for: document, large: large)
        #expect(file.suffix(4) == Data([32, 1, 255, 255]))
        let copy = try PSDReader.composition(from: file)
        #expect(copy.groups.count == 2)
        #expect(copy.layers.last?.blendMode == .multiply)
        #expect(copy.layers.last?.image.precision?.planes.first == Data([64, 2]))
        document.groups[0].isVisible = false
        let hidden = try PSDWriter.data(for: document, large: large)
        #expect(hidden.suffix(4) == Data([128, 0, 255, 255]))
    }

    @Test(arguments: [16, 32], [false, true])
    func mixedPixelDepthsKeepSourceSamples(depth: Int, large: Bool) throws {
        let size = CGSize(width: 1, height: 1)
        let exact = Data(depth == 16 ? [64, 3] : [63, 192, 0, 1])
        let raster = PrecisionRaster(mode: 3, depth: depth, planes: Array(repeating: exact, count: 3), profile: nil)
        let native = Layer(name: "HDR", image: LayerImage(Bitmap.solid(size: size, color: .white), precision: raster), canvasSize: size)
        let pixel = try #require(PixelBuffer(width: 1, height: 1, bytes: [64, 0, 128, 128]).makeImage())
        let added = Layer(name: "Added", image: LayerImage(pixel), canvasSize: size)
        for layers in [[added, native], [native, added]] {
            let file = try PSDWriter.data(for: Composition(size: size, layers: layers), large: large)
            let copy = try PSDReader.composition(from: file)
            let unchanged = try #require(copy.layers.first { $0.name == "HDR" }?.image.precision)
            #expect(unchanged.planes[0] == exact)
            let converted = try #require(copy.layers.first { $0.name == "Added" }?.image.precision)
            #expect(converted.depth == depth)
            let red = converted.sample(Array(converted.planes[0]), 0)
            #expect(abs(red - (depth == 32 ? pow(0.5, 2.2) : 0.5)) < 0.00001)
            #expect(abs(converted.sample(Array(converted.planes[3]), 0) - 128.0 / 255) < 0.00001)
        }
    }

    @Test(arguments: [16, 32], [false, true])
    func grayToRGBPreservesNativeSamples(depth: Int, large: Bool) throws {
        let size = CGSize(width: 1, height: 1)
        let bytes = Data(depth == 16 ? [64, 3] : [63, 192, 0, 1])
        let raster = PrecisionRaster(mode: 1, depth: depth, planes: [bytes], profile: nil)
        let gray = Layer(name: "Gray", image: LayerImage(Bitmap.solid(size: size, color: .white), precision: raster), canvasSize: size)
        let pixel = try #require(PixelBuffer(width: 1, height: 1, bytes: [255, 0, 0, 255]).makeImage())
        var red = Layer(name: "Red", image: LayerImage(pixel), canvasSize: size)
        red.isVisible = false
        var doc = Composition(size: size, layers: [gray, red])
        let coverage = Data([64, 3])
        doc.channels = [
            SavedChannel(name: "Alpha", samples: Data([64]), photoshopSamples: coverage),
            SavedChannel(name: "Plate", samples: Data([191]), displayInfo: SavedChannel.display(.white, spot: true), photoshopSamples: coverage)
        ]
        let file = try PSDWriter.data(for: doc, large: large)
        let reopened = try PSDReader.composition(from: file)
        let source = try #require(reopened.layers.first?.image.precision)
        #expect(source.mode == 3)
        #expect(source.depth == depth)
        #expect(Array(source.planes.prefix(3)) == [bytes, bytes, bytes])
        let added = try #require(reopened.layers.last?.image.precision)
        #expect(added.sample(Array(added.planes[0]), 0) == 1)
        #expect(added.sample(Array(added.planes[1]), 0) == 0)
        #expect(reopened.channels.count == 2)
        for channel in reopened.channels {
            let raw = try #require(channel.photoshopSamples)
            #expect(abs(source.sample(Array(raw), 0) - 16387.0 / 65535) < 0.0000001)
        }
    }

    @Test(arguments: [8, 16], [false, true])
    func grayscaleProfileRoundTrip(depth: Int, large: Bool) throws {
        let size = CGSize(width: 1, height: 1)
        let profile = try #require(CGColorSpace(name: CGColorSpace.linearGray)?.copyICCData() as Data?)
        let plane = Data(depth == 16 ? [64, 3] : [64])
        let source = PrecisionRaster(mode: 1, depth: depth, planes: [plane], profile: profile)
        let preview = try #require(PSDReader.preview(source, width: 1, height: 1))
        let gray = Layer(name: "Gray", image: LayerImage(preview, precision: source), canvasSize: size)
        let pixel = try #require(PixelBuffer(width: 1, height: 1, bytes: [128, 128, 128, 255]).makeImage())
        var added = Layer(name: "Added", image: LayerImage(pixel), canvasSize: size)
        added.isVisible = false
        let file = try PSDWriter.data(for: Composition(size: size, layers: [gray, added]), large: large)
        let reopened = try PSDReader.composition(from: file)
        let base = try #require(reopened.layers.first?.image)
        #expect(base.precision?.profile == profile)
        #expect(base.precision?.planes.first == plane)
        let pixels = try #require(Bitmap.pixels(of: base.cgImage))
        #expect(abs(Int(pixels.bytes[0]) - 137) <= 2)
        let insert = try #require(reopened.layers.last?.image.precision)
        #expect(abs(insert.sample(Array(insert.planes[0]), 0) - 0.21586) < 0.003)
        if depth == 16 {
            let red = try #require(PixelBuffer(width: 1, height: 1, bytes: [255, 0, 0, 255]).makeImage())
            added.image = LayerImage(red)
            let color = try PSDWriter.data(for: Composition(size: size, layers: [gray, added]), large: large)
            let copy = try PSDReader.composition(from: color)
            let rgb = try #require(copy.layers.first?.image.precision)
            #expect(rgb.mode == 3)
            #expect(rgb.profile == nil)
            #expect(abs(rgb.sample(Array(rgb.planes[0]), 0) - 0.53715) < 0.0001)
        }
    }

    @Test func printProfileUsesInkAndLabLookupTables() throws {
        func table(_ inputs: Int) -> [UInt8] {
            let outputs = 7 - inputs
            var writer = PSDBinaryWriter()
            writer.ascii("mft2")
            writer.zeros(4)
            writer.bytes([UInt8(inputs), UInt8(outputs), 2, 0])
            for i in 0..<9 { writer.uint32(i % 4 == 0 ? 65536 : 0) }
            writer.uint16(2)
            writer.uint16(2)
            for _ in 0..<inputs { writer.bytes([0, 0, 255, 255]) }
            for corner in 0..<(1 << inputs) {
                if inputs == 4 {
                    writer.uint16(corner & 1 == 0 ? 0xff00 : 0)
                    writer.uint16(0x8000)
                    writer.uint16(0x8000)
                } else {
                    writer.zeros(6)
                    writer.uint16(corner & 4 == 0 ? 65535 : 0)
                }
            }
            for _ in 0..<outputs { writer.bytes([0, 0, 255, 255]) }
            return writer.data
        }
        let forward = table(4), reverse = table(3)
        var profile = PSDBinaryWriter()
        profile.uint32(156 + forward.count + reverse.count)
        profile.zeros(12)
        profile.ascii("CMYKLab ")
        profile.zeros(12)
        profile.ascii("acsp")
        profile.zeros(88)
        profile.uint32(2)
        profile.ascii("A2B1")
        profile.uint32(156)
        profile.uint32(forward.count)
        profile.ascii("B2A1")
        profile.uint32(156 + forward.count)
        profile.uint32(reverse.count)
        profile.bytes(forward + reverse)
        let data = Data(profile.data)
        let transform = try #require(CMYKProfile(data))
        let gray = transform.srgb(ink: SIMD4(0.1, 0.4, 0.8, 0.5))
        #expect(abs(gray.red - 0.4663) < 0.001)
        #expect(abs(gray.green - gray.blue) < 0.001)
        let ink = try #require(transform.ink(srgb: SIMD3(repeating: 1)))
        #expect(abs(ink.w - 1.0 / 257) < 0.00001)
        let raster = PrecisionRaster(mode: 4, depth: 16, planes: Array(repeating: Data(count: 800), count: 4), profile: data)
        let stroke = Stroke(points: [StrokePoint(location: CGPoint(x: 8, y: 10)), StrokePoint(location: CGPoint(x: 16, y: 10))],
                            settings: BrushSettings(size: 6, opacity: 1, color: .white), kind: .paint)
        let painted = try #require(raster.painting([stroke], width: 20, height: 20)?.precision)
        #expect(painted.planes[3][424] == 255)
        #expect(painted.planes[3][425] == 0)
        #expect(painted.planes[0][424] == 255)
        #expect(painted.planes[0][0] == 0)
        var broken = data
        broken[166] = 255
        #expect(CMYKProfile(broken) == nil)
        #expect(CMYKProfile(Data(data.dropLast())) == nil)
    }

    @Test func portableRGBMatrixMatchesSystemConversion() throws {
        let srgb = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        for name in [CGColorSpace.sRGB, CGColorSpace.linearSRGB, CGColorSpace.displayP3, CGColorSpace.adobeRGB1998] {
            let space = try #require(CGColorSpace(name: name))
            let profile = try #require(space.copyICCData() as Data?)
            let matrix = try #require(RGBMatrixProfile(profile))
            for bytes in [SIMD3<Double>(160, 100, 80), SIMD3<Double>(60, 90, 120), SIMD3<Double>(128, 128, 128)] {
                let v = bytes / 255
                for toSRGB in [true, false] {
                    let source = try #require(CGColor(colorSpace: toSRGB ? space : srgb, components: [v.x, v.y, v.z, 1]))
                    let expected = try #require(source.converted(to: toSRGB ? srgb : space, intent: .relativeColorimetric, options: nil)?.components)
                    let actual = toSRGB ? matrix.srgb(v) : matrix.encoded(v)
                    for i in 0..<3 {
                        #expect(abs(actual[i] - Double(expected[i])) * 255 < 1.5)
                    }
                }
            }
            var rgba: [UInt8] = [80, 50, 40, 128, 0, 0, 0, 0]
            matrix.convert(&rgba, toSRGB: true)
            #expect(rgba[3...] == [128, 0, 0, 0, 0])
            matrix.convert(&rgba, toSRGB: false)
            for (actual, expected) in zip(rgba, [80, 50, 40, 128, 0, 0, 0, 0]) {
                #expect(abs(Int(actual) - expected) <= 1)
            }
            var singular = profile
            let tag = try #require(singular.range(of: Data("rXYZ".utf8)))
            let offset = singular[tag.upperBound..<(tag.upperBound + 4)].reduce(0) { $0 * 256 + Int($1) }
            singular.replaceSubrange((offset + 8)..<(offset + 20), with: Data(count: 12))
            #expect(RGBMatrixProfile(singular) == nil)
        }
    }

    @Test func paintInLinearGray() throws {
        let profile = try #require(CGColorSpace(name: CGColorSpace.linearGray)?.copyICCData() as Data?)
        let raster = PrecisionRaster(mode: 1, depth: 16, planes: [Data(count: 800)], profile: profile)
        let stroke = Stroke(points: [StrokePoint(location: CGPoint(x: 8, y: 10)), StrokePoint(location: CGPoint(x: 16, y: 10))],
                            settings: BrushSettings(size: 6, opacity: 1, color: RGBAColor(red: 1, green: 0, blue: 0)), kind: .paint)
        let painted = try #require(raster.painting([stroke], width: 20, height: 20)?.precision)
        #expect(abs(painted.sample(Array(painted.planes[0]), 212) - 0.2126) < 0.00001)
        #expect(painted.profile == profile)
        #expect(painted.planes[0].prefix(2) == Data(count: 2))
    }

    @Test func sampledGrayProfileAndMalformedDirectory() throws {
        let space = try #require(CGColorSpace(name: CGColorSpace.genericGrayGamma2_2))
        let profile = try #require(space.copyICCData() as Data?)
        let curve = try #require(GrayToneCurve(profile))
        #expect(abs(curve.encoded(PixelFilters.srgbToLinear(curve.srgb(0.6))) - 0.6) < 0.001)
        var invalid = profile
        let tag = try #require(invalid.range(of: Data("kTRC".utf8)))
        invalid.replaceSubrange(tag.upperBound..<(tag.upperBound + 4), with: [255, 255, 255, 255])
        #expect(GrayToneCurve(invalid) == nil)
        #expect(GrayToneCurve(Data(profile.prefix(143))) == nil)
    }

    @Test func promoteColorAndAlphaSeparately() throws {
        let size = CGSize(width: 1, height: 1)
        func layer(_ depth: Int, _ value: Data) -> Layer {
            let raster = PrecisionRaster(mode: 3, depth: depth, planes: Array(repeating: value, count: 4), profile: nil)
            return Layer(name: "Source", image: LayerImage(Bitmap.solid(size: size, color: .white), precision: raster), canvasSize: size)
        }
        let base = layer(16, Data([128, 1]))
        let hdr = layer(32, Data([63, 128, 0, 0]))
        let stack = try #require(PrecisionStack(Composition(size: size, layers: [base, hdr])))
        let planes = try #require(stack.entries[base.id]?.planes)
        let unit = 32769.0 / 65535
        #expect(stack.format.depth == 32)
        #expect(abs(stack.format.sample(planes[0], 0) - pow(unit, 2.2)) < 0.0000001)
        #expect(abs(stack.format.sample(planes[3], 0) - unit) < 0.0000001)
    }

    @Test func brushCompositesNativeValuesAndErasesOnlyAlpha() throws {
        let plane = Data(Array(repeating: [UInt8(0x40), 1], count: 400).flatMap { $0 })
        let source = PrecisionRaster(mode: 3, depth: 16, planes: [plane, plane, plane], profile: nil)
        var stroke = Stroke(points: [StrokePoint(location: CGPoint(x: 8, y: 10)), StrokePoint(location: CGPoint(x: 16, y: 10))],
                            settings: BrushSettings(size: 6, opacity: 0.5, color: .white), kind: .paint)
        let result = try #require(source.painting([stroke], width: 20, height: 20))
        let painted = try #require(result.precision)
        let index = (10 * 20 + 12) * 2
        #expect(painted.planes[0].prefix(2) == Data([0x40, 1]))
        #expect(painted.planes[0][index] == 0xa0)
        #expect(painted.planes[0][index + 1] == 0)
        stroke.kind = .erase
        let erased = try #require(painted.painting([stroke], width: 20, height: 20)?.precision)
        #expect(erased.planes[0] == painted.planes[0])
        #expect(erased.planes[3][index] == 128)
        #expect(erased.planes[3][index + 1] == 0)
    }

    @Test(arguments: [16, 32], [false, true])
    func sourcePrecisionSurvivesExposureArchiveAndLayeredExport(depth: Int, large: Bool) throws {
        var file = PSDBinaryWriter(isLarge: large)
        file.ascii("8BPS")
        file.uint16(large ? 2 : 1)
        file.zeros(6)
        file.uint16(4)
        file.uint32(1)
        file.uint32(2)
        file.uint16(depth)
        file.uint16(3)
        file.zeros(8)
        file.length(0)
        file.uint16(0)
        for _ in 0..<3 {
            if depth == 16 { file.bytes([0x41, 1, 0x41, 2]) }
            else { file.bytes([0x40, 0x40, 0, 0, 0xbe, 0x80, 0, 0]) }
        }
        if depth == 16 { file.bytes([255, 255, 128, 1]) }
        else { file.bytes([0x3f, 128, 0, 0, 0x3f, 0, 0, 0]) }
        var document = try PSDReader.composition(from: Data(file.data))
        let source = try #require(document.layers[0].image.precision)
        let adjusted = try #require(source.adjusting(width: 2, height: 1, delta: 1, channel: 0))
        document.layers[0].image = adjusted
        let copy = try CompositionArchive.composition(fromZip: CompositionArchive.zipped(document))
        #expect(copy.layers[0].image.precision?.gains.first == 1)
        let exported = try PSDWriter.data(for: copy, large: large)
        #expect(exported[23] == UInt8(depth))
        #expect(exported[25] == 3)
        let reopened = try PSDReader.composition(from: exported)
        let after = try #require(reopened.layers[0].image.precision)
        #expect(after.planes[1] == source.planes[1])
        #expect(after.planes[3] == source.planes[3])
        if depth == 16 { #expect(after.planes[0] == Data([0x82, 2, 0x82, 4])) }
        else { #expect(after.planes[0] == Data([0x40, 0xc0, 0, 0, 0xbf, 0, 0, 0])) }
        let reset = try #require(adjusted.precision?.adjusting(width: 2, height: 1, delta: 0, reset: true))
        #expect(reset.precision?.planes == source.planes)
    }

    @Test(arguments: [false, true], [false, true])
    func flattenedSpotDoesNotReplaceTransparency(large: Bool, hasAlpha: Bool) throws {
        var file = PSDBinaryWriter(isLarge: large)
        file.ascii("8BPS")
        file.uint16(large ? 2 : 1)
        file.zeros(6)
        let colors = large ? 1 : 3
        file.uint16(colors + (hasAlpha ? 2 : 1))
        file.uint32(1)
        file.uint32(2)
        file.uint16(8)
        file.uint16(colors)
        file.uint32(0)
        var resources = PSDBinaryWriter()
        resources.ascii("8BIM")
        resources.uint16(1045)
        resources.uint16(0)
        resources.uint32(12)
        resources.unicodeString("Ink")
        resources.ascii("8BIM")
        resources.uint16(1077)
        resources.uint16(0)
        resources.uint32(17)
        resources.uint32(1)
        resources.bytes([0, 0, 255, 255, 0, 0, 0, 0, 0, 0, 0, 100, 2])
        resources.uint8(0)
        file.uint32(resources.data.count)
        file.bytes(resources.data)
        file.length(0)
        file.uint16(0)
        for _ in 0..<colors { file.bytes([255, 255]) }
        if hasAlpha { file.bytes([128, 255]) }
        file.bytes([0, 255])
        let opened = try PSDReader.composition(from: Data(file.data))
        let ink = try #require(opened.channels.first)
        #expect(ink.name == "Ink")
        #expect(ink.isSpot)
        #expect(ink.samples == Data([255, 0]))
        #expect(!opened.writeBackLosses.contains(.extraChannels))
        let image = try #require(Bitmap.pixels(of: opened.layers[0].image.cgImage))
        #expect(image.bytes[3] == (hasAlpha ? 128 : 255))
        let reopened = try PSDReader.composition(from: PSDWriter.data(for: opened, large: large))
        #expect(reopened.channels.first?.samples == ink.samples)
    }

    @Test(arguments: [false, true])
    func spotChannelRoundTrip(large: Bool) throws {
        var canvas = Composition(image: Bitmap.solid(size: size, color: .white), name: "Print")
        let region = Selection(shape: .rectangle(CGRect(x: 2, y: 2, width: 6, height: 6)))
        canvas.saveChannel(region, name: "Copper", spot: RGBAColor(red: 0.9, green: 0.5, blue: 0.1))
        for count in 1...2 {
            let data = try PSDWriter.data(for: canvas, large: large)
            let read = try PSDReader.composition(from: data)
            #expect(read.channels.count == count)
            let ink = try #require(read.channels.first)
            #expect(ink.isSpot)
            #expect(ink.displayInfo == canvas.channels.first?.displayInfo)
            #expect(ink.samples == canvas.channels.first?.samples)
            if count == 2 { #expect(read.channels.last?.isSpot == false) }
            canvas.saveChannel(region, name: "Alpha")
        }
    }

    @Test(arguments: [false, true])
    func editableText(large: Bool) throws {
        let canvas = CGSize(width: 400, height: 200)
        var text = TextContent(string: "A(絵)\\🎨\nTitle", fontName: "ArialMT", isBold: false,
                               fontSize: 24, color: .black, alignment: .trailing, tracking: 0.025, boxWidth: 300)
        text.restyle(NSRange(location: 5, length: 2)) {
            $0.isBold = true
            $0.isUnderlined = true
            $0.sizeScale = 1.5
            $0.fontName = "Georgia"
            $0.baselineShift = 0.125
            $0.color = .white
        }
        var layer = Layer(name: "Type", image: LayerImage(TextRenderer.render(text)), canvasSize: canvas)
        layer.text = text
        func roundTrip(_ layer: Layer) throws -> Layer {
            let data = try PSDWriter.data(for: Composition(size: canvas, layers: [layer]), large: large)
            let read = try PSDReader.composition(from: data)
            return try #require(read.layers.first)
        }
        var reopened = try roundTrip(layer)
        let result = try #require(reopened.text)
        #expect(result.string == text.string)
        #expect(result.runs == text.runs)
        #expect(result.alignment == text.alignment)
        #expect(result.tracking == text.tracking)
        #expect(result.boxWidth == text.boxWidth)
        #expect(result.fontName == text.fontName)
        let original = try #require(reopened.photoshop?.blocks.first(where: { $0.key == "TySh" }))
        let preserved = try roundTrip(reopened)
        #expect(preserved.photoshop?.blocks.first(where: { $0.key == "TySh" }) == original)
        text.setString("Changed")
        reopened.text = text
        reopened.image = LayerImage(TextRenderer.render(text))
        let edited = try roundTrip(reopened)
        #expect(edited.text?.string == "Changed")
        #expect(edited.photoshop?.blocks.filter { $0.key == "TySh" }.count == 1)
        #expect((try? PSDText.read(Array(original.data.prefix(64)))) == nil)
    }

    private func sample() -> Composition {
        let group = LayerGroup(name: "Folder", opacity: 0.5)
        var back = Layer(name: "Back", image: LayerImage(TestImages.solid(RGBAColor(red: 1, green: 0, blue: 0), width: 20, height: 10)), canvasSize: size)
        back.blendMode = .normal
        var blue = Layer(
            name: "青い", image: LayerImage(TestImages.solid(RGBAColor(red: 0, green: 0, blue: 1), width: 6, height: 4)),
            transform: LayerTransform(position: CGPoint(x: 13, y: 5))
        )
        blue.opacity = 0.6
        blue.blendMode = .screen
        blue.groupID = group.id
        blue.mask = LayerMask(image: LayerImage(Bitmap.render(size: CGSize(width: 6, height: 4)) { context in
            context.setFillColor(RGBAColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 3, height: 4))
        }))
        var hidden = Layer(name: "Hidden", image: LayerImage(TestImages.solid(.black, width: 2, height: 2)),
                           transform: LayerTransform(position: CGPoint(x: 2, y: 2)))
        hidden.isVisible = false
        return Composition(size: size, layers: [back, blue, hidden], groups: [group])
    }

    @Test func layersSurviveTheRoundTrip() throws {
        let read = try PSDReader.composition(from: try PSDWriter.data(for: sample()))
        #expect(read.size == size)
        #expect(read.layers.map(\.name) == ["Back", "青い", "Hidden"])
        let blue = read.layers[1]
        #expect(blue.image.size == CGSize(width: 6, height: 4))
        #expect(blue.transform.position == CGPoint(x: 13, y: 5))
        #expect(abs(blue.opacity - 0.6) < 0.01)
        #expect(blue.blendMode == .screen)
        #expect(TestImages.isBlue(blue.image.cgImage, x: 4, y: 2))
        let mask = try #require(blue.mask)
        #expect(TestImages.pixel(mask.image.cgImage, x: 1, y: 1).alpha > 250)
        #expect(TestImages.pixel(mask.image.cgImage, x: 5, y: 1).alpha == 0)
        #expect(!read.layers[2].isVisible)
        #expect(read.groups.map(\.name) == ["Folder"])
        #expect(abs(read.groups[0].opacity - 0.5) < 0.01)
        #expect(blue.groupID == read.groups[0].id)
        #expect(read.layers[0].groupID == nil)
    }

    /// A layer only moved keeps its pixels past the canvas's edges, and
    /// its mask with them.
    @Test func movedLayersKeepPixelsOffTheCanvas() throws {
        var layer = Layer(name: "Off", image: LayerImage(TestImages.halves(width: 8, height: 4)),
                          transform: LayerTransform(position: CGPoint(x: 1, y: -1)))
        layer.mask = LayerMask(image: LayerImage(Bitmap.render(size: CGSize(width: 8, height: 4)) { context in
            context.setFillColor(RGBAColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }))
        let read = try PSDReader.composition(from: try PSDWriter.data(for: Composition(size: size, layers: [layer])))
        let off = try #require(read.layers.first)
        #expect(off.image.size == CGSize(width: 8, height: 4))
        #expect(off.transform.position == CGPoint(x: 1, y: -1))
        #expect(TestImages.isRed(off.image.cgImage, x: 0, y: 0))
        #expect(TestImages.isBlue(off.image.cgImage, x: 7, y: 3))
        let mask = try #require(off.mask)
        #expect(TestImages.pixel(mask.image.cgImage, x: 0, y: 0).alpha > 250)
        #expect(TestImages.pixel(mask.image.cgImage, x: 6, y: 3).alpha == 0)
    }

    @Test func documentSettingsSurviveTheRoundTrip() throws {
        var composition = sample()
        composition.resolution = 300
        composition.guides = [Guide(axis: .vertical, position: 4.5), Guide(axis: .horizontal, position: 7)]
        composition.layers[0].isLocked = true
        composition.groups[0].isLocked = true
        composition.artboards = [Artboard(name: "Board", rect: CGRect(x: 2, y: 1, width: 12, height: 8), groupID: composition.groups[0].id)]
        // A comp with the blue layer moved, faded, multiplied and hidden.
        var comp = composition.layerComp(named: "Moved")
        let blueID = composition.layers[1].id
        comp.states[blueID]?.transform.position.x += 3
        comp.states[blueID]?.opacity = 0.3
        comp.states[blueID]?.blendMode = .multiply
        comp.states[blueID]?.isVisible = false
        composition.layerComps = [comp, composition.layerComp(named: "As is")]

        let read = try PSDReader.composition(from: try PSDWriter.data(for: composition))
        #expect(read.resolution == 300)
        #expect(read.guides.map(\.axis) == [.vertical, .horizontal])
        #expect(read.guides.map(\.position) == [4.5, 7])
        #expect(read.layers.map(\.isLocked) == [true, false, false])
        #expect(read.groups.map(\.isLocked) == [true])
        #expect(read.artboards.map(\.name) == ["Folder"])
        #expect(read.artboards.first?.rect == CGRect(x: 2, y: 1, width: 12, height: 8))
        #expect(read.artboards.first?.groupID == read.groups.first?.id)
        #expect(read.layerComps.map(\.name) == ["Moved", "As is"])
        let blue = read.layers[1]
        let moved = try #require(read.layerComps[0].states[blue.id])
        #expect(moved.transform.position == CGPoint(x: blue.transform.position.x + 3, y: blue.transform.position.y))
        #expect(abs(moved.opacity - 0.3) < 0.01)
        #expect(moved.blendMode == .multiply)
        #expect(!moved.isVisible)
        let asIs = try #require(read.layerComps[1].states[blue.id])
        #expect(asIs.transform.position == blue.transform.position && asIs.isVisible && asIs.blendMode == .screen)
    }

    /// Comps read from a file go back as Photoshop listed them, every layer
    /// and group keeping its id and settings; a layer changed since gets
    /// Easel's settings, naming the comps by Photoshop's own numbers.
    @Test func photoshopsCompsGoBackAsTheyWere() throws {
        var composition = sample()
        var comp = composition.layerComp(named: "Moved")
        comp.states[composition.layers[1].id]?.transform.position.x += 3
        composition.layerComps = [comp]
        let first = try PSDReader.composition(from: try PSDWriter.data(for: composition))
        let kept = try #require(first.photoshop?.comps)
        #expect(kept.value == first.layerComps)
        #expect(first.layers.allSatisfy { $0.photoshop?.layerID != nil && $0.photoshop?.metadata != nil })
        #expect(first.groups.allSatisfy { $0.photoshop?.layerID != nil && $0.photoshop?.divider?.layerID != nil })

        let second = try PSDReader.composition(from: try PSDWriter.data(for: first))
        #expect(second.layers.map(\.photoshop?.layerID) == first.layers.map(\.photoshop?.layerID))
        #expect(second.layers.map(\.photoshop?.metadata?.blocks) == first.layers.map(\.photoshop?.metadata?.blocks))
        #expect(second.groups.map(\.photoshop?.divider) == first.groups.map(\.photoshop?.divider))
        #expect(second.photoshop?.comps?.resource == kept.resource)

        // Moved since: that layer's settings are written afresh, the
        // comps still as they were.
        var moved = first
        moved.layers[1].transform.position.y += 2
        let third = try PSDReader.composition(from: try PSDWriter.data(for: moved))
        #expect(third.photoshop?.comps?.resource == kept.resource)
        #expect(third.layers[1].photoshop?.metadata?.blocks != first.layers[1].photoshop?.metadata?.blocks)
        #expect(third.layers[0].photoshop?.metadata?.blocks == first.layers[0].photoshop?.metadata?.blocks)
        let state = try #require(third.layerComps.first?.states[third.layers[1].id])
        let expected = try #require(first.layerComps.first?.states[first.layers[1].id])
        #expect(state.transform.position == expected.transform.position)
    }

    @Test func whatEaselDoesNotUseGoesBack() throws {
        var composition = sample()
        var blue = composition.layers[1]
        let label = PhotoshopExtras.Block(key: "lclr", data: Data([0, 2, 0, 0, 0, 0, 0, 0]))
        let text = PhotoshopExtras.Block(key: "TySh", data: Data([1, 2, 3, 4]))
        blue.photoshop = PhotoshopExtras(
            blocks: [label, text], blendingRanges: Data([0, 0, 255, 255, 0, 0, 255, 255]), maskParameters: Data([0x01, 128]),
            source: .init(image: blue.image.id, mask: blue.mask?.image.id, transform: blue.transform, filters: blue.filters)
        )
        composition.layers[1] = blue
        composition.groups[0].photoshop = PhotoshopExtras(blocks: [label])
        composition.photoshop = PhotoshopDocumentExtras(
            resources: [.init(id: 1037, name: [], data: Data([0, 0, 0, 30]))],
            blocks: [.init(key: "Txt2", data: Data([9, 9, 9, 9]))]
        )
        let read = try PSDReader.composition(from: try PSDWriter.data(for: composition))
        let extras = try #require(read.layers[1].photoshop)
        #expect(extras.blocks == [label, text])
        #expect(extras.blendingRanges == Data([0, 0, 255, 255, 0, 0, 255, 255]))
        #expect(extras.maskParameters == Data([0x01, 128]))
        #expect(read.layers[1].mask != nil)
        #expect(read.groups[0].photoshop?.blocks == [label])
        #expect(read.photoshop?.resources.contains { $0.id == 1037 && $0.data == Data([0, 0, 0, 30]) } == true)
        #expect(read.photoshop?.blocks.contains(.init(key: "Txt2", data: Data([9, 9, 9, 9]))) == true)

        // Once the layer has moved, its text no longer says what it shows.
        var moved = read
        moved.layers[1].transform.position.x += 1
        let again = try PSDReader.composition(from: try PSDWriter.data(for: moved))
        #expect(again.layers[1].photoshop?.blocks == [label])
    }

    @Test func photoshopsOwnRecordsGoBackWhileUnchanged() throws {
        // A Color Lookup, which Easel cannot draw, and styles Photoshop
        // kept as `lmfx`.
        var lookup = Layer(name: "Lookup", image: LayerImage(Bitmap.solid(size: size, color: .clear)), canvasSize: size)
        lookup.adjustment = LayerFilter(kind: .curves)
        lookup.photoshop = PhotoshopExtras()
        lookup.photoshop?.adjustment = .init(blocks: [.init(key: "clrL", data: Data([0, 3, 0, 0]))], value: lookup.adjustment!,
                                             transform: lookup.transform)
        var styled = sample().layers[1]
        styled.mask = nil
        var shadow = LayerEffect(kind: .dropShadow)
        shadow.distance = 4
        styled.effects = [shadow]
        let block = try #require(PSDEffects.block(for: styled.effects, tile: nil))
        styled.photoshop = PhotoshopExtras()
        styled.photoshop?.effects = .init(blocks: [.init(key: "lmfx", data: Data(block))], value: styled.effects, transform: styled.transform)

        let read = try PSDReader.composition(from: try PSDWriter.data(for: Composition(size: size, layers: [lookup, styled])))
        #expect(read.layers.count == 2)
        #expect(read.layers[0].photoshop?.adjustment?.blocks == [.init(key: "clrL", data: Data([0, 3, 0, 0]))])
        #expect(read.layers[1].photoshop?.effects?.blocks.map(\.key) == ["lmfx"])
        #expect(read.layers[1].effects.map(\.kind) == [.dropShadow])

        // Changed in Easel, they go as Easel's own.
        var changed = read
        changed.layers[0].adjustment?.curve = [0, 0.3, 0.5, 0.7, 1]
        changed.layers[1].effects[0].distance = 8
        let again = try PSDReader.composition(from: try PSDWriter.data(for: changed))
        #expect(again.layers[0].photoshop?.adjustment?.blocks.map(\.key) == ["curv"])
        #expect(again.layers[1].photoshop?.effects?.blocks.map(\.key) == ["lfx2"])
    }

    @Test func coloursGoBackToTheFilesProfile() throws {
        var composition = sample()
        let srgb = try #require(CGColorSpace(name: CGColorSpace.sRGB)?.copyICCData() as Data?)
        composition.photoshop = PhotoshopDocumentExtras(colorProfile: srgb)
        let data = try PSDWriter.data(for: composition)
        let read = try PSDReader.composition(from: data)
        #expect(read.photoshop?.colorProfile == srgb)
        // Red in sRGB is red again once read back.
        #expect(TestImages.isRed(read.layers[0].image.cgImage, x: 2, y: 2))
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let merged = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(merged.colorSpace?.name == CGColorSpace.sRGB || merged.colorSpace.flatMap { $0.copyICCData() as Data? } == srgb)
    }

    /// Easel's own adjustments go as the pixels they make of what is beneath.
    @Test func adjustmentsPhotoshopLacksGoAsPixels() throws {
        var composition = Composition(size: size, layers: [
            Layer(name: "Back", image: LayerImage(TestImages.solid(RGBAColor(red: 1, green: 0, blue: 0), width: 20, height: 10)), canvasSize: size),
        ])
        var adjustment = composition.adjustmentLayer(.sepia)
        adjustment.adjustment?.amount = 1
        composition.layers.append(adjustment)
        #expect(PSDAdjustments.blocks(for: adjustment.adjustment!) == nil)
        let read = try PSDReader.composition(from: try PSDWriter.data(for: composition))
        #expect(read.layers.count == 2)
        #expect(read.layers[1].adjustment == nil)
        let written = TestImages.pixel(read.layers[1].image.cgImage, x: 5, y: 5)
        let expected = TestImages.pixel(CompositionRenderer.render(composition), x: 5, y: 5)
        #expect(written.alpha > 250 && abs(written.red - expected.red) < 4 && abs(written.green - expected.green) < 4)
    }

    @Test func multipleUnsupportedAdjustmentsShareRunningComposite() throws {
        var composition = Composition(size: size, layers: [
            Layer(name: "Back", image: LayerImage(TestImages.solid(RGBAColor(red: 0.9, green: 0.2, blue: 0.2), width: 20, height: 10)), canvasSize: size),
        ])
        var sepia = composition.adjustmentLayer(.sepia)
        sepia.adjustment?.amount = 0.8
        var accent = Layer(
            name: "Accent",
            image: LayerImage(TestImages.solid(RGBAColor(red: 0.1, green: 0.4, blue: 0.9), width: 6, height: 6)),
            transform: LayerTransform(position: CGPoint(x: 15, y: 5))
        )
        accent.opacity = 0.7
        var second = composition.adjustmentLayer(.sepia)
        second.adjustment?.amount = 0.5
        composition.layers += [sepia, accent, second]

        let read = try PSDReader.composition(from: try PSDWriter.data(for: composition))
        #expect(read.layers.count == 4)
        let expected = CompositionRenderer.render(composition)
        let actual = CompositionRenderer.render(read)
        for point in [(4, 5), (15, 5)] {
            let a = TestImages.pixel(actual, x: point.0, y: point.1)
            let b = TestImages.pixel(expected, x: point.0, y: point.1)
            #expect(abs(a.red - b.red) <= 4)
            #expect(abs(a.green - b.green) <= 4)
            #expect(abs(a.blue - b.blue) <= 4)
        }
    }

    @Test func largeDocumentsSurviveTheRoundTrip() throws {
        var composition = sample()
        composition.photoshop = PhotoshopDocumentExtras(blocks: [.init(key: "cinf", data: Data([1, 2, 3, 4]))])
        let data = try PSDWriter.data(for: composition, large: true)
        #expect(data[4] == 0 && data[5] == 2)
        let read = try PSDReader.composition(from: data)
        #expect(read.layers.map(\.name) == ["Back", "青い", "Hidden"])
        #expect(read.layers[1].transform.position == CGPoint(x: 13, y: 5))
        #expect(TestImages.isBlue(read.layers[1].image.cgImage, x: 4, y: 2))
        #expect(TestImages.pixel(try #require(read.layers[1].mask).image.cgImage, x: 5, y: 1).alpha == 0)
        #expect(read.groups.map(\.name) == ["Folder"])
        #expect(read.photoshop?.blocks.contains(.init(key: "cinf", data: Data([1, 2, 3, 4]))) == true)
        // Its flattened picture too.
        let flat = try PSDReader.composition(from: try PSDWriter.data(for: Composition(size: size, layers: []), large: true))
        #expect(flat.size == size)
    }

    @Test func otherAppsSeeTheFlattenedPicture() throws {
        let data = try PSDWriter.data(for: sample())
        let image = try ImageCodec.decode(data)
        #expect(image.width == 20 && image.height == 10)
        #expect(TestImages.isRed(image, x: 2, y: 8))
    }

    @Test func packBitsRoundTrips() {
        let rows: [[UInt8]] = [[], [1], [1, 1, 1, 1], [1, 2, 3, 3, 3, 3, 4], Array(repeating: 7, count: 300), (0..<300).map { UInt8($0 % 251) }]
        for row in rows {
            #expect(PSDReader.unpackBits(PSDWriter.packBits(row), expected: row.count) == row)
        }
    }
}
