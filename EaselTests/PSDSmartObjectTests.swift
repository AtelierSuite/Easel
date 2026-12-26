import CoreGraphics
import Foundation
import Testing
@testable import Easel
@testable import Paintbrush

@Suite("Photoshop smart objects")
struct PSDSmartObjectTests {
    private let size = CGSize(width: 80, height: 60)

    private func smartLayer(transform: LayerTransform) -> Layer {
        let red = Layer(name: "Red", image: LayerImage(TestImages.solid(RGBAColor(red: 1, green: 0, blue: 0), width: 10, height: 10)),
                        transform: LayerTransform(position: CGPoint(x: 5, y: 5)))
        let blue = Layer(name: "Blue", image: LayerImage(TestImages.solid(RGBAColor(red: 0, green: 0, blue: 1), width: 10, height: 10)),
                         transform: LayerTransform(position: CGPoint(x: 15, y: 15)))
        var layer = Layer(name: "Smart", image: LayerImage(Bitmap.solid(size: CGSize(width: 20, height: 20), color: .clear)), transform: transform)
        layer.setSmartObjectContents(Composition(size: CGSize(width: 20, height: 20), layers: [red, blue]))
        return layer
    }

    private func roundTrip(_ layers: [Layer]) throws -> Composition {
        try PSDReader.composition(from: try PSDWriter.data(for: Composition(size: size, layers: layers)))
    }

    @Test func contentsComeBackAsLayers() throws {
        let read = try #require(try roundTrip([smartLayer(transform: LayerTransform(position: CGPoint(x: 40, y: 30)))]).layers.first)
        let contents = try #require(read.smartObject?.contents)
        #expect(contents.size == CGSize(width: 20, height: 20))
        #expect(contents.layers.map(\.name) == ["Red", "Blue"])
        #expect(read.transform.position == CGPoint(x: 40, y: 30))
    }

    /// Each smart object shows its own contents, embedded files being
    /// read once each.
    @Test func severalObjectsKeepTheirOwnContents() throws {
        var second = smartLayer(transform: LayerTransform(position: CGPoint(x: 60, y: 30)))
        second.setSmartObjectContents(Composition(size: CGSize(width: 8, height: 8), layers: [
            Layer(name: "Green", image: LayerImage(TestImages.solid(RGBAColor(red: 0, green: 1, blue: 0), width: 8, height: 8)),
                  transform: LayerTransform(position: CGPoint(x: 4, y: 4))),
        ]))
        let read = try roundTrip([smartLayer(transform: LayerTransform(position: CGPoint(x: 20, y: 30))), second]).layers
        #expect(read.map { $0.smartObject?.contents.size } == [CGSize(width: 20, height: 20), CGSize(width: 8, height: 8)])
    }

    @Test func movedScaledAndTurnedObjectsKeepTheirPlace() throws {
        let transform = LayerTransform(position: CGPoint(x: 37, y: 28), scaleX: 1.5, scaleY: -2, rotation: Double.pi / 6)
        let read = try #require(try roundTrip([smartLayer(transform: transform)]).layers.first)
        #expect(read.isSmartObject)
        #expect(abs(read.transform.position.x - 37) < 0.001 && abs(read.transform.position.y - 28) < 0.001)
        #expect(abs(read.transform.scaleX - 1.5) < 0.001)
        #expect(abs(read.transform.scaleY + 2) < 0.001)
        #expect(abs(read.transform.rotation - Double.pi / 6) < 0.001)
    }

    @Test func masksStayWhereTheyWere() throws {
        var layer = smartLayer(transform: LayerTransform(position: CGPoint(x: 40, y: 30), scaleX: 2, scaleY: 2))
        // Hide the left half of the contents.
        layer.mask = LayerMask(image: LayerImage(Bitmap.render(size: CGSize(width: 20, height: 20)) { context in
            context.setFillColor(RGBAColor.white.cgColor)
            context.fill(CGRect(x: 10, y: 0, width: 10, height: 20))
        }))
        let before = CompositionRenderer.render(Composition(size: size, layers: [layer]))
        let read = try roundTrip([layer])
        #expect(read.layers.first?.isSmartObject == true)
        let after = CompositionRenderer.render(read)
        for (x, y) in [(25, 25), (35, 25), (45, 35), (55, 35)] {
            #expect(abs(Int(TestImages.pixel(before, x: x, y: y).alpha) - Int(TestImages.pixel(after, x: x, y: y).alpha)) < 8)
        }
    }

    @Test func smartFiltersComeBackInOrder() throws {
        var layer = smartLayer(transform: LayerTransform(position: CGPoint(x: 40, y: 30), scaleX: 2, scaleY: 2))
        var blur = LayerFilter(kind: .gaussianBlur)
        blur.amount = 0.2
        var motion = LayerFilter(kind: .motionBlur)
        motion.amount = 0.1
        motion.angle = 30
        motion.isEnabled = false
        var curves = LayerFilter(kind: .curves)
        curves.curve = [0, 0.4, 0.7, 0.9, 1]
        layer.filters = [blur, motion, curves]
        let read = try #require(try roundTrip([layer]).layers.first)
        #expect(read.isSmartObject)
        #expect(read.filters.map(\.kind) == [.gaussianBlur, .motionBlur, .curves])
        #expect(abs(read.filters[0].amount - 0.2) < 0.001)
        #expect(abs(read.filters[1].amount - 0.1) < 0.01)
        #expect(abs(read.filters[1].angle - 30) < 0.5)
        #expect(read.filters[1].isEnabled == false)
        let curve = try #require(read.filters[2].curve)
        #expect(zip(curve, [0, 0.4, 0.7, 0.9, 1]).allSatisfy { abs($0 - $1) < 0.01 })
    }

    @Test func filtersPhotoshopLacksLeaveThePixels() throws {
        var layer = smartLayer(transform: LayerTransform(position: CGPoint(x: 40, y: 30)))
        layer.filters = [LayerFilter(kind: .sepia)]
        let read = try #require(try roundTrip([layer]).layers.first)
        // Drawn as it looked, sepia and all, rather than losing the filter.
        #expect(!read.isSmartObject)
        #expect(read.filters.isEmpty)
        let pixel = TestImages.pixel(CompositionRenderer.render(Composition(size: size, layers: [read])), x: 35, y: 25)
        #expect(pixel.green > 40)
    }

    @Test func nestedSmartObjectsComeBack() throws {
        var outer = Layer(name: "Outer", image: LayerImage(Bitmap.solid(size: size, color: .clear)), canvasSize: size)
        outer.setSmartObjectContents(Composition(size: size, layers: [smartLayer(transform: LayerTransform(position: CGPoint(x: 20, y: 20)))]))
        let read = try #require(try roundTrip([outer]).layers.first)
        #expect(read.smartObject?.contents.layers.first?.smartObject?.contents.layers.count == 2)
    }

    @Test func perspectiveCornersAreNotAMoveAndScale() {
        let corners = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 2), CGPoint(x: 12, y: 12), CGPoint(x: 0, y: 10)]
        #expect(PSDSmartObjects.transform(corners: corners, size: CGSize(width: 10, height: 10)) == nil)
    }

    @Test func objectsInPerspectiveComeBackBent() throws {
        var layer = smartLayer(transform: LayerTransform(position: CGPoint(x: 40, y: 30)))
        let corners = [CGPoint(x: 20, y: 10), CGPoint(x: 60, y: 18), CGPoint(x: 64, y: 50), CGPoint(x: 16, y: 44)]
        layer.setSmartObjectWarp(.perspective(corners))
        let before = CompositionRenderer.render(Composition(size: size, layers: [layer]))
        let read = try #require(try roundTrip([layer]).layers.first)
        #expect(read.isSmartObject)
        guard case .perspective(let back) = try #require(read.canvasWarp) else { Issue.record("not in perspective"); return }
        for (a, b) in zip(back, corners) { #expect(hypot(a.x - b.x, a.y - b.y) < 0.01) }
        let after = CompositionRenderer.render(Composition(size: size, layers: [read]))
        for (x, y) in [(25, 20), (55, 25), (40, 40), (60, 45)] {
            let p = TestImages.pixel(before, x: x, y: y), q = TestImages.pixel(after, x: x, y: y)
            #expect(abs(Int(p.red) - Int(q.red)) < 10 && abs(Int(p.blue) - Int(q.blue)) < 10 && abs(Int(p.alpha) - Int(q.alpha)) < 10)
        }
    }

    @Test func warpedObjectsComeBackWithTheirGrid() throws {
        var layer = smartLayer(transform: LayerTransform(position: CGPoint(x: 40, y: 30)))
        var points = WarpShape.points(warp: true, quad: [CGPoint(x: 20, y: 10), CGPoint(x: 60, y: 10), CGPoint(x: 60, y: 50), CGPoint(x: 20, y: 50)])
        points[5].y -= 12
        points[6].x += 9
        layer.setSmartObjectWarp(.warp(points))
        let read = try #require(try roundTrip([layer]).layers.first)
        #expect(read.isSmartObject)
        guard case .warp(let back) = try #require(read.canvasWarp) else { Issue.record("not warped"); return }
        for (a, b) in zip(back, points) { #expect(hypot(a.x - b.x, a.y - b.y) < 0.01) }
    }

    @Test func cylindersComeBackAsCylinders() throws {
        var layer = smartLayer(transform: LayerTransform(position: CGPoint(x: 40, y: 30)))
        let corners = [CGPoint(x: 20, y: 10), CGPoint(x: 60, y: 10), CGPoint(x: 60, y: 44), CGPoint(x: 20, y: 44)]
        let shape = WarpShape.cylinder(corners: corners, depth: 0.2)
        layer.setSmartObjectWarp(shape)
        let read = try #require(try roundTrip([layer]).layers.first)
        guard case .cylinder(let back) = try #require(read.canvasWarp) else { Issue.record("not a cylinder"); return }
        for (a, b) in zip(back, shape.handles) { #expect(hypot(a.x - b.x, a.y - b.y) < 0.01) }
    }

    @Test func aCylinderCrowdsThePictureToItsSides() {
        let shape = WarpShape.cylinder(corners: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 50), CGPoint(x: 0, y: 50)], depth: 0.2)
        // The middle of the top dips the curve's depth; its corners stay.
        #expect(abs(shape.point(0.5, 0).y - 10) < 1e-6)
        #expect(abs(shape.point(0, 0).y) < 1e-6 && abs(shape.point(1, 1).x - 100) < 1e-6)
        // A quarter of the way across the picture is nearer the side.
        #expect(abs(shape.point(0.25, 0.5).x - (50 - 50 * sin(Double.pi / 4))) < 1e-6)
    }

    @Test func aBendStaysWhenTheContentsChange() throws {
        var layer = smartLayer(transform: LayerTransform(position: CGPoint(x: 40, y: 30)))
        layer.setSmartObjectWarp(.perspective([CGPoint(x: 20, y: 10), CGPoint(x: 60, y: 18), CGPoint(x: 64, y: 50), CGPoint(x: 16, y: 44)]))
        let size = layer.image.size
        var contents = try #require(layer.smartObject?.contents)
        contents.layers.removeLast()
        layer.setSmartObjectContents(contents)
        #expect(layer.image.size == size)
        #expect(layer.smartObject?.warp != nil)
    }

    /// A pixel layer waiting for the file `smart`'s contents were in.
    private func waiting(for smart: Layer) throws -> Layer {
        let block = try #require(PSDSmartObjects.blocks(for: smart, id: "linked").first { $0.key == "SoLd" }?.data)
        var layer = Layer(name: "Linked", image: LayerImage(Bitmap.solid(size: CGSize(width: 20, height: 20), color: .white)),
                          transform: LayerTransform(position: CGPoint(x: 40, y: 30)))
        layer.missingLink = SmartObjectLink(fileName: "picture.png", placement: Data(block))
        return layer
    }

    @Test func aChosenFileMakesTheLayerItsSmartObject() throws {
        let smart = smartLayer(transform: LayerTransform(position: CGPoint(x: 40, y: 30), scaleX: 2, scaleY: 2))
        var layer = try waiting(for: smart)
        // Hide the right half of the layer as it was.
        layer.mask = LayerMask(image: LayerImage(Bitmap.render(size: CGSize(width: 20, height: 20)) { context in
            context.setFillColor(RGBAColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 10, height: 20))
        }))
        let file = try ImageCodec.encode(TestImages.solid(RGBAColor(red: 0, green: 1, blue: 0), width: 20, height: 20), as: .png)
        let relinked = try #require(PSDSmartObjects.relinked(layer, file: [UInt8](file)))
        #expect(relinked.isSmartObject)
        #expect(relinked.missingLink == nil)
        #expect(abs(relinked.transform.scaleX - 2) < 0.001)
        let image = CompositionRenderer.render(Composition(size: size, layers: [relinked]))
        // Shown where the mask showed, on the canvas as before.
        #expect(TestImages.pixel(image, x: 35, y: 30).green > 240)
        #expect(TestImages.pixel(image, x: 45, y: 30).alpha < 10)
        // Out past the old layer, the mask shows the larger contents.
        #expect(TestImages.pixel(image, x: 25, y: 30).green > 240)
    }

    @Test func aFileThatIsNotAPictureLeavesTheLayer() throws {
        let layer = try waiting(for: smartLayer(transform: LayerTransform(position: CGPoint(x: 40, y: 30))))
        #expect(PSDSmartObjects.relinked(layer, file: Array("not a picture".utf8)) == nil)
    }

    @Test func aMissingLinkIsSavedWithThePicture() throws {
        let layer = try waiting(for: smartLayer(transform: LayerTransform(position: CGPoint(x: 40, y: 30))))
        let data = try CompositionArchive.data(for: Composition(size: size, layers: [layer]), original: nil)
        let read = try CompositionArchive.composition(from: data, original: nil)
        #expect(read.layers.first?.missingLink == layer.missingLink)
    }

    @Test func aFilterMaskComesBackAndHidesTheFilters() throws {
        var layer = smartLayer(transform: LayerTransform(position: CGPoint(x: 40, y: 30), scaleX: 2, scaleY: 2))
        var curves = LayerFilter(kind: .curves)
        curves.curve = [1, 1, 1, 1, 1]
        layer.filters = [curves]
        // The filters show only on the right half.
        layer.filterMask = LayerMask(image: LayerImage(Bitmap.render(size: CGSize(width: 20, height: 20)) { context in
            context.setFillColor(RGBAColor.white.cgColor)
            context.fill(CGRect(x: 10, y: 0, width: 10, height: 20))
        }))
        let before = CompositionRenderer.render(Composition(size: size, layers: [layer]))
        let read = try #require(try roundTrip([layer]).layers.first)
        #expect(read.isSmartObject)
        #expect(read.filterMask?.isEnabled == true)
        let after = CompositionRenderer.render(Composition(size: size, layers: [read]))
        // Red where the mask hides the curve, white where it lets it through.
        #expect(TestImages.pixel(after, x: 25, y: 15).green < 80)
        #expect(TestImages.pixel(after, x: 50, y: 40).green > 235)
        for (x, y) in [(25, 15), (50, 40), (35, 25), (45, 45)] {
            #expect(abs(Int(TestImages.pixel(before, x: x, y: y).green) - Int(TestImages.pixel(after, x: x, y: y).green)) < 10)
        }
    }

    @Test func aTurnedOffFilterMaskStaysOff() throws {
        var layer = smartLayer(transform: LayerTransform(position: CGPoint(x: 40, y: 30)))
        layer.filters = [LayerFilter(kind: .gaussianBlur)]
        layer.filterMask = LayerMask(image: LayerImage(Bitmap.solid(size: CGSize(width: 20, height: 20), color: .clear)), isEnabled: false)
        let read = try #require(try roundTrip([layer]).layers.first)
        #expect(read.filterMask?.isEnabled == false)
    }

    @Test func aFilterMaskIsSavedWithThePicture() throws {
        var layer = smartLayer(transform: LayerTransform(position: CGPoint(x: 40, y: 30)))
        layer.filters = [LayerFilter(kind: .gaussianBlur)]
        layer.filterMask = LayerMask(image: LayerImage(Bitmap.solid(size: CGSize(width: 20, height: 20), color: .white)), isEnabled: false)
        let data = try CompositionArchive.data(for: Composition(size: size, layers: [layer]), original: nil)
        let read = try CompositionArchive.composition(from: data, original: nil)
        #expect(read.layers.first?.filterMask?.isEnabled == false)
        #expect(read.layers.first?.filterMask?.image.size == CGSize(width: 20, height: 20))
    }

    @Test(arguments: [
        "boxBlur", "blur", "blurMore", "average", "surfaceBlur", "smartBlur", "sharpen", "sharpenMore", "sharpenEdges",
        "median", "minimum", "maximum", "dustAndScratches", "addNoise", "reduceNoise", "despeckle",
        "offset", "custom", "findEdges", "traceContour", "fragment", "facet", "wind", "diffuse", "tiles", "extrude",
        "crystallize", "pointillize", "mezzotint", "halftone", "emboss",
        "spherize", "polarCoordinates", "shear", "zigzag", "ripple", "wave", "spinBlur", "deInterlace", "ntscColors",
        "clouds", "differenceClouds", "fibers", "lensFlare", "channelMixer", "desaturate", "equalize",
    ])
    func photoshopsFiltersComeBack(_ kind: String) throws {
        var filter = LayerFilter(kind: LayerFilter.Kind(rawValue: kind)!)
        // Photoshop keeps this radius in whole pixels: two, on a layer
        // forty across.
        if filter.kind == .dustAndScratches { filter.values = [50, 4] }
        // These too, in whole pixels Photoshop allows.
        if filter.kind == .halftone { filter.values = [250, 108, 162, 90, 45] }
        if filter.kind == .crystallize || filter.kind == .pointillize { filter.values = [250] }
        if filter.kind == .offset { filter.values = [100, -75, 2] }
        if filter.kind == .extrude { filter.values = [1, 250, 40, 1] }
        if filter.kind == .emboss { filter.values = [75] }
        if filter.kind == .fragment { filter.values = [100] }
        if filter.kind == .wave { filter.values = [5, 250, 2500, 125, 875, 100, 100, 0, 1] }
        var layer = smartLayer(transform: LayerTransform(position: CGPoint(x: 40, y: 30), scaleX: 2, scaleY: 2))
        layer.filters = [filter]
        let read = try #require(try roundTrip([layer]).layers.first)
        #expect(read.isSmartObject)
        #expect(read.filters.map(\.kind) == [filter.kind])
        for index in filter.kind.parameters.indices {
            #expect(abs(read.filters[0].value(index) - filter.value(index)) < 0.6)
        }
    }

    @Test func displaceComesBackWithItsMapsName() throws {
        var filter = LayerFilter(kind: .displace)
        filter.values = [640, -320, 1, 0]
        filter.displacementMapName = "Ripples.psd"
        var layer = smartLayer(transform: LayerTransform(position: CGPoint(x: 40, y: 30), scaleX: 2, scaleY: 2))
        layer.filters = [filter]
        let read = try #require(try roundTrip([layer]).layers.first?.filters.first)
        #expect(read.kind == .displace)
        for index in 0..<4 { #expect(abs(read.value(index) - filter.value(index)) < 0.01) }
        #expect(read.displacementMapName == "Ripples.psd")
        // Photoshop keeps the map apart, so it has to be chosen again.
        #expect(read.displacementMap == nil)
    }

    @Test func aWindowsPathGivesItsFileName() {
        let units = Array("D:\\Downloads\\tt.psd\0".utf16)
        var bytes = Array("txtu".utf8) + [UInt8(8 + units.count * 2), 0, 0, 0, UInt8(units.count), 0, 0, 0]
        for unit in units { bytes += [UInt8(unit & 0xFF), UInt8(unit >> 8)] }
        #expect(PSDDescriptor.Value.path(bytes).fileName == "tt.psd")
        #expect(PSDDescriptor.Value.path(named: "Map.png").fileName == "Map.png")
    }

    @Test func liquifyComesBackWithItsMesh() throws {
        var filter = LayerFilter(kind: .liquify)
        let mesh = FilterMesh.sampling(columns: 64, rows: 64) { x, y in SIMD2(0.1 * sin(y * 3), -0.05 * x) }
        filter.mesh = mesh
        var layer = smartLayer(transform: LayerTransform(position: CGPoint(x: 40, y: 30), scaleX: 2, scaleY: 1.5))
        layer.filters = [filter]
        let read = try #require(try roundTrip([layer]).layers.first?.filters.first)
        #expect(read.kind == .liquify)
        let back = try #require(read.mesh)
        for (x, y) in [(0.2, 0.3), (0.5, 0.5), (0.8, 0.6)] {
            let a = mesh.offset(x: x, y: y), b = back.offset(x: x, y: y)
            #expect(abs(a.x - b.x) < 0.005 && abs(a.y - b.y) < 0.005)
        }
    }

    @Test func shadowsHighlightsComeFromPhotoshop() throws {
        func tone(_ amount: Double, _ width: Double, _ radius: Int32) -> PSDDescriptor.Value {
            .descriptor(PSDDescriptor(classID: "adaptCorrectTones", items: [
                ("Amnt", .unit("#Prc", amount)), ("Wdth", .unit("#Prc", width)), ("Rds ", .integer(radius)),
            ]))
        }
        let settings = PSDDescriptor(classID: "adaptCorrect", items: [
            ("sdwM", tone(60, 40, 20)), ("hglM", tone(25, 30, 10)), ("BlcC", .double(0.5)), ("WhtC", .double(0.2)),
            ("Cntr", .integer(-10)), ("ClrC", .integer(35)),
        ])
        var filter = LayerFilter(kind: .shadowsHighlights)
        filter.photoshopFilter = PhotoshopFilterRecord(id: 1, name: "Shadows/Highlights...", settings: Data(settings.versionedBytes))
        // The radii are in the layer's pixels, twenty across here.
        let expected: [Double] = [60, 40, 1000, 25, 30, 500, 35, -10, 0.5, 0.2]
        filter.values = expected
        var layer = smartLayer(transform: LayerTransform(position: CGPoint(x: 40, y: 30)))
        layer.filters = [filter]
        let read = try #require(try roundTrip([layer]).layers.first?.filters.first)
        #expect(read.kind == .shadowsHighlights)
        for (index, value) in expected.enumerated() { #expect(abs(read.value(index) - value) < 0.01) }
        #expect(read.photoshopFilter?.id == 1)
    }

    @Test func editedShadowsHighlightsRoundTripsAsSmartFilter() throws {
        var filter = LayerFilter(kind: .shadowsHighlights)
        filter.values = [45, 55, 750, 20, 35, 500, 15, -12, 0.25, 0.15]
        var layer = smartLayer(transform: LayerTransform(position: CGPoint(x: 40, y: 30), scaleX: 2, scaleY: 2))
        layer.filters = [filter]
        let readLayer = try #require(try roundTrip([layer]).layers.first)
        #expect(readLayer.isSmartObject)
        let read = try #require(readLayer.filters.first)
        #expect(read.kind == .shadowsHighlights)
        for index in 0..<10 {
            #expect(abs(read.value(index) - filter.value(index)) < 0.01)
        }
    }

    @Test func aFilterLeftAloneGoesBackAsPhotoshopHadIt() throws {
        var layer = smartLayer(transform: LayerTransform(position: CGPoint(x: 40, y: 30)))
        layer.filters = [LayerFilter(kind: .reduceNoise)]
        let first = try #require(try roundTrip([layer]).layers.first)
        let record = try #require(first.filters.first?.photoshopFilter)
        let second = try #require(try roundTrip([first]).layers.first)
        #expect(second.filters.first?.photoshopFilter == record)
    }

    @Test(arguments: ["invert", "solarize", "posterize", "threshold", "blackAndWhite"])
    func newerAdjustmentsComeBackAsSmartFilters(_ kind: String) throws {
        let filter = LayerFilter(kind: LayerFilter.Kind(rawValue: kind)!)
        var layer = smartLayer(transform: LayerTransform(position: CGPoint(x: 40, y: 30)))
        layer.filters = [filter]
        let read = try #require(try roundTrip([layer]).layers.first)
        #expect(read.isSmartObject)
        #expect(read.filters.map(\.kind) == [filter.kind])
        #expect(read.filters.first?.values == filter.values)
    }

    @Test(arguments: ["hsl", "colorBalance", "gradientMap"])
    func adjustmentsComeBackAsSmartFilters(_ kind: String) throws {
        var filter = LayerFilter(kind: LayerFilter.Kind(rawValue: kind)!)
        switch filter.kind {
        case .hsl:
            var bands = LayerFilter.neutralHSL
            bands[0] = 0.5
            bands[5 * 3 + 1] = -0.6
            filter.hslBands = bands
        case .colorBalance:
            filter.balance = [0.4, -0.2, 0.3]
        default:
            filter.amount = 0.6
            filter.shadowColor = RGBAColor(red: 0, green: 0, blue: 0.5)
            filter.highlightColor = RGBAColor(red: 1, green: 0.9, blue: 0.2)
        }
        var layer = smartLayer(transform: LayerTransform(position: CGPoint(x: 40, y: 30)))
        layer.filters = [filter]
        let before = CompositionRenderer.render(Composition(size: size, layers: [layer]))
        let read = try #require(try roundTrip([layer]).layers.first)
        #expect(read.isSmartObject)
        #expect(read.filters.map(\.kind) == [filter.kind])
        let after = CompositionRenderer.render(Composition(size: size, layers: [read]))
        for (x, y) in [(35, 25), (45, 35)] {
            let p = TestImages.pixel(before, x: x, y: y), q = TestImages.pixel(after, x: x, y: y)
            #expect(abs(p.red - q.red) < 6 && abs(p.green - q.green) < 6 && abs(p.blue - q.blue) < 6)
        }
    }

    @Test func hstrClrBGrMpDescriptorsMatchPhotoshopLayout() throws {
        let placement = PSDSmartFilters.Placement(LayerTransform(position: CGPoint(x: 40, y: 30)), size: CGSize(width: 20, height: 20))

        func binaryRoundTrip(_ descriptor: PSDDescriptor) throws -> PSDDescriptor {
            var reader = BigEndianReader(bytes: descriptor.versionedBytes)
            _ = try reader.uint32()
            return try PSDDescriptor.read(&reader)
        }

        // HStr: verify descriptor structure and Photoshop sparse-range reading + Colorize fallback.
        var hsl = LayerFilter(kind: .hsl)
        var bands = LayerFilter.neutralHSL
        bands[0] = 0.25
        bands[1] = 0.4
        bands[2] = -0.2
        bands[3 + 1] = -0.5
        hsl.hslBands = bands
        let hstrStyle = try #require(PSDSmartFilters.style(for: [hsl], placement: placement))
        let hstrRead = try binaryRoundTrip(hstrStyle)
        let hstrEntry = try #require(hstrRead["filterFXList"]?.list?.first?.descriptor)
        #expect(hstrEntry["filterID"]?.number == Double(0x48537472))
        let hstrFltr = try #require(hstrEntry["Fltr"]?.descriptor)
        #expect(hstrFltr.classID == "HStr")
        #expect(hstrFltr["Clrz"]?.bool == false)
        #expect(hstrFltr["presetKind"]?.enumValue == "presetKindCustom")
        let hstrAdjs = try #require(hstrFltr["Adjs"]?.list).compactMap(\.descriptor)
        #expect(hstrAdjs.count == 7)
        #expect(hstrAdjs.allSatisfy { $0.classID == "Hst2" })

        let sparseHStr = PSDDescriptor(classID: "filterFXStyle", items: [
            ("enab", .bool(true)),
            ("filterFXList", .list([.descriptor(PSDDescriptor(classID: "filterFX", items: [
                ("Nm  ", .text("Hue/Saturation...")),
                ("enab", .bool(true)),
                ("filterID", .integer(0x48537472)),
                ("Fltr", .descriptor(PSDDescriptor(classID: "HStr", items: [
                    ("Clrz", .bool(false)),
                    ("Adjs", .list([.descriptor(PSDDescriptor(classID: "Hst2", items: [
                        ("LclR", .integer(2)), ("BgnR", .integer(15)), ("BgnS", .integer(45)),
                        ("EndS", .integer(75)), ("EndR", .integer(105)),
                        ("H   ", .integer(30)), ("Strt", .integer(-40)), ("Lght", .integer(10)),
                    ]))])),
                ]))),
            ]))])),
        ])
        let sparseRead = try binaryRoundTrip(sparseHStr)
        let parsedSparse = try #require(PSDSmartFilters.filters(from: sparseRead, placement: placement)?.first)
        #expect(parsedSparse.kind == .hsl)
        #expect(abs((parsedSparse.hslBands?[2 * 3 + 1] ?? 0) + 0.4) < 0.01)

        let colorizeHStr = PSDDescriptor(classID: "filterFXStyle", items: [
            ("enab", .bool(true)),
            ("filterFXList", .list([.descriptor(PSDDescriptor(classID: "filterFX", items: [
                ("filterID", .integer(0x48537472)),
                ("Fltr", .descriptor(PSDDescriptor(classID: "HStr", items: [("Clrz", .bool(true))]))),
            ]))])),
        ])
        #expect(PSDSmartFilters.filters(from: colorizeHStr, placement: placement) == nil)

        // ClrB: verify ShdL/MdtL/HghL/PrsL keys and non-zero ShdL fallback.
        var balance = LayerFilter(kind: .colorBalance)
        balance.balance = [0.3, -0.5, 0.2]
        let clrbStyle = try #require(PSDSmartFilters.style(for: [balance], placement: placement))
        let clrbRead = try binaryRoundTrip(clrbStyle)
        let clrbEntry = try #require(clrbRead["filterFXList"]?.list?.first?.descriptor)
        #expect(clrbEntry["filterID"]?.number == Double(0x436C7242))
        let clrbFltr = try #require(clrbEntry["Fltr"]?.descriptor)
        #expect(clrbFltr.classID == "ClrB")
        #expect(clrbFltr["ShdL"]?.list?.compactMap(\.number) == [0, 0, 0])
        #expect(clrbFltr["MdtL"]?.list?.compactMap(\.number) == [30, -50, 20])
        #expect(clrbFltr["HghL"]?.list?.compactMap(\.number) == [0, 0, 0])
        #expect(clrbFltr["PrsL"]?.bool == false)

        let shadowClrB = PSDDescriptor(classID: "filterFXStyle", items: [
            ("enab", .bool(true)),
            ("filterFXList", .list([.descriptor(PSDDescriptor(classID: "filterFX", items: [
                ("filterID", .integer(0x436C7242)),
                ("Fltr", .descriptor(PSDDescriptor(classID: "ClrB", items: [
                    ("ShdL", .list([.integer(20), .integer(0), .integer(0)])),
                    ("MdtL", .list([.integer(0), .integer(0), .integer(0)])),
                    ("HghL", .list([.integer(0), .integer(0), .integer(0)])),
                ]))),
            ]))])),
        ])
        #expect(PSDSmartFilters.filters(from: shadowClrB, placement: placement) == nil)

        // GrMp/GdMp: verify Grad/Clrs/Trns/Dthr/Rvrs layout, GdMp alias + Rvrs swap, and 3-stop fallback.
        var map = LayerFilter(kind: .gradientMap)
        map.amount = 0.75
        map.shadowColor = RGBAColor(red: 0.1, green: 0.2, blue: 0.3)
        map.highlightColor = RGBAColor(red: 0.9, green: 0.8, blue: 0.7)
        let grmpStyle = try #require(PSDSmartFilters.style(for: [map], placement: placement))
        let grmpRead = try binaryRoundTrip(grmpStyle)
        let grmpEntry = try #require(grmpRead["filterFXList"]?.list?.first?.descriptor)
        #expect(grmpEntry["filterID"]?.number == Double(0x47724D70))
        #expect(grmpEntry["blendOptions"]?.descriptor?["Opct"]?.number == 75)
        let grmpFltr = try #require(grmpEntry["Fltr"]?.descriptor)
        #expect(grmpFltr.classID == "GrMp")
        #expect(grmpFltr["Dthr"]?.bool == false)
        #expect(grmpFltr["Rvrs"]?.bool == false)
        let grad = try #require(grmpFltr["Grad"]?.descriptor)
        #expect(grad.classID == "Grdn")
        #expect(grad["GrdF"]?.enumValue == "CstS")
        #expect(grad["Clrs"]?.list?.count == 2)
        #expect(grad["Trns"]?.list?.count == 2)

        let reversedGdMp = PSDDescriptor(classID: "filterFXStyle", items: [
            ("enab", .bool(true)),
            ("filterFXList", .list([.descriptor(PSDDescriptor(classID: "filterFX", items: [
                ("filterID", .integer(0x47724D70)),
                ("Fltr", .descriptor(PSDDescriptor(classID: "GdMp", items: [
                    ("Grad", .descriptor(grad)), ("Dthr", .bool(true)), ("Rvrs", .bool(true)),
                ]))),
            ]))])),
        ])
        let reversedRead = try binaryRoundTrip(reversedGdMp)
        let parsedReversed = try #require(PSDSmartFilters.filters(from: reversedRead, placement: placement)?.first)
        #expect(parsedReversed.kind == .gradientMap)
        #expect(abs((parsedReversed.shadowColor?.red ?? 0) - 0.9) < 0.01)
        #expect(abs((parsedReversed.highlightColor?.red ?? 0) - 0.1) < 0.01)

        var threeStopGrad = grad
        if case .list(var stops) = grad["Clrs"] {
            stops.append(.descriptor(PSDDescriptor(classID: "Clrt", items: [
                ("Type", .enumerated(type: "Clry", value: "FrgC")), ("Lctn", .integer(2048)), ("Mdpn", .integer(50)),
            ])))
            threeStopGrad.items.removeAll { $0.key == "Clrs" }
            threeStopGrad.items.append(("Clrs", .list(stops)))
        }
        let threeStopStyle = PSDDescriptor(classID: "filterFXStyle", items: [
            ("enab", .bool(true)),
            ("filterFXList", .list([.descriptor(PSDDescriptor(classID: "filterFX", items: [
                ("filterID", .integer(0x47724D70)),
                ("Fltr", .descriptor(PSDDescriptor(classID: "GrMp", items: [("Grad", .descriptor(threeStopGrad))]))),
            ]))])),
        ])
        #expect(PSDSmartFilters.filters(from: threeStopStyle, placement: placement) == nil)
    }


    @Test func smallLinkedFilesWithoutACopyStayLinks() throws {
        func entry(_ id: String, _ name: String) -> [UInt8] {
            var body = PSDBinaryWriter()
            body.ascii("liFE")
            body.uint32(7)
            body.uint8(id.utf8.count)
            body.ascii(id)
            body.unicodeString(name)
            body.ascii("8BPS")
            body.ascii("8BIM")
            body.uint64(16)
            body.uint8(0)
            body.bytes(PSDDescriptor(classID: "ExternalFileLink").versionedBytes)
            body.zeros(24)
            var out = PSDBinaryWriter()
            out.uint64(body.data.count)
            out.bytes(body.data)
            out.zeros((4 - body.data.count % 4) % 4)
            return out.data
        }
        let read = PSDSmartObjects.embeddedFiles(from: entry("a", "icon.psd") + entry("b", "photo.psd"))
        #expect(read.files.isEmpty)
        #expect(read.links.mapValues { $0 } == ["a": "icon.psd", "b": "photo.psd"])
        #expect(Set(read.entries.keys) == ["a", "b"])
    }


    @Test func aFilterKeepsItsStrengthWhenItsLayerIsScaledAndSaved() throws {
        var blur = LayerFilter(kind: .gaussianBlur)
        blur.amount = 0.8
        var layer = smartLayer(transform: LayerTransform(position: CGPoint(x: 40, y: 30)))
        layer.filters = [blur]
        var opened = try #require(try roundTrip([layer]).layers.first)
        #expect(opened.filters.first?.photoshopFilter != nil)
        opened.transform.scaleX = 0.5
        opened.transform.scaleY = 0.5
        let saved = try #require(try roundTrip([opened]).layers.first)
        #expect(saved.isSmartObject)
        #expect(abs(try #require(saved.filters.first).amount - 0.8) < 0.01)
    }

    @Test func aTurnedLayersMotionBlurKeepsItsDirection() throws {
        var blur = LayerFilter(kind: .motionBlur)
        blur.amount = 0.5
        blur.angle = 20
        var layer = smartLayer(transform: LayerTransform(position: CGPoint(x: 40, y: 30)))
        layer.filters = [blur]
        var opened = try #require(try roundTrip([layer]).layers.first)
        opened.transform.rotation = .pi / 6
        let saved = try #require(try roundTrip([opened]).layers.first?.filters.first)
        #expect(abs((saved.angle - 20).remainder(dividingBy: 360)) < 1)
    }
}
