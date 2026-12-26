import CoreGraphics
import Testing
@testable import Easel
@testable import Paintbrush

@Suite("Composition")
struct CompositionTests {
    @Test func panoramaLimitsAndRoundTrips() throws {
        #expect(Bitmap.pixelLimit(forPhysicalMemory: 4 << 30) == 67_108_864)
        #expect(Bitmap.pixelLimit(forPhysicalMemory: 8 << 30) == 134_217_728)
        #expect(Bitmap.pixelLimit(forPhysicalMemory: 16 << 30) == 268_435_456)
        #expect(Bitmap.fits(width: 8192, height: 8192))
        let maxHeightAtMaxWidth = Bitmap.maximumPixels / Bitmap.maximumDimension
        #expect(Bitmap.fits(width: Bitmap.maximumDimension, height: maxHeightAtMaxWidth))
        #expect(!Bitmap.fits(width: Bitmap.maximumDimension, height: maxHeightAtMaxWidth + 1))
        #expect(!Bitmap.fits(width: Bitmap.maximumDimension + 1, height: 1))
        #expect(!Bitmap.fits(width: Int.max, height: Int.max))
        for size in [CGSize(width: 30000, height: 3), CGSize(width: 3, height: 30000)] {
            var picture = Composition.blank(size: size, fill: .white)
            picture.resizeCanvas(to: CGSize(width: 30000, height: 30000), extend: true)
            #expect(picture.size == size)
            let copy = try CompositionArchive.composition(fromZip: CompositionArchive.zipped(picture))
            #expect(copy.size == size)
            for large in [false, true] {
                let restored = try PSDReader.composition(from: PSDWriter.data(for: copy, large: large))
                #expect(restored.size == size)
                let image = CompositionRenderer.render(restored)
                #expect(TestImages.pixel(image, x: Int(size.width) - 1, y: Int(size.height) - 1).alpha == 255)
            }
        }
        for width in stride(from: 8193, through: 34000, by: 109) {
            let source = CGSize(width: width, height: 9200)
            let scale = Bitmap.fittingScale(source)
            #expect(Bitmap.fits(CGSize(width: ceil(source.width * scale), height: ceil(source.height * scale))))
        }
    }

    @Test(.enabled(if: Bitmap.fits(width: 8200, height: 8200)))
    func canvasesLargerThan8192RoundTripThroughPSDAndPSB() throws {
        let size = CGSize(width: 8200, height: 8200)
        #expect(Bitmap.fits(width: 10_000, height: 10_000))
        let canvas = Composition.blank(size: size, fill: .clear)
        let data = try PSDWriter.data(for: canvas, large: true)
        let restored = try PSDReader.composition(from: data)
        #expect(restored.size == size)
    }

    @Test func cleanMaskCopiesInteriorColorWithoutChangingAlphaOrCrossingHoles() throws {
        var document = Composition.blank(size: CGSize(width: 4, height: 1))
        let pixels = PixelBuffer(width: 4, height: 1, bytes: [255, 0, 0, 255, 0, 128, 0, 128, 0, 0, 0, 0, 0, 0, 255, 255])
        let coverage = PixelBuffer(width: 4, height: 1, bytes: [255, 128, 0, 128].flatMap { [UInt8](repeating: $0, count: 4) })
        let mask = LayerMask(image: LayerImage(try #require(coverage.makeImage())))
        document.layers[0].image = LayerImage(try #require(pixels.makeImage()))
        let original = document.layers[0]
        let added = document.applyEdgeMask(mask, to: original.id, cleanColors: true)
        let id = try #require(added)
        #expect(document[original.id]?.isVisible == false)
        #expect(document[original.id]?.image == original.image)
        let result = try #require(document[id])
        #expect(result.mask == mask)
        #expect(result.isVisible)
        let bytes = try #require(Bitmap.pixels(of: result.image.cgImage)).bytes
        #expect(bytes[4] > 110 && bytes[5] < 18 && bytes[7] == 128)
        #expect(bytes[8...] == pixels.bytes[8...])
        let repeated = document.applyEdgeMask(mask, to: id, cleanColors: true)
        #expect(repeated == nil)
    }

    @Test func learnedUpscaleKeepsLayerPositionsMasksAndPremultipliedEdges() throws {
        let size = CGSize(width: 12, height: 8)
        var document = Composition.blank(size: size)
        let image = Bitmap.render(size: size) { context in
            context.setFillColor(RGBAColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 6, height: 8))
        }
        document.layers[0].image = LayerImage(image)
        document.layers[0].transform.position = CGPoint(x: 4, y: 6)
        document.layers[0].mask = .revealingAll(size: size)
        let result = try document.enlarged()
        #expect(result.size == CGSize(width: 24, height: 16))
        #expect(result.layers[0].transform.position == CGPoint(x: 8, y: 12))
        #expect(result.layers[0].transform.scaleX == 1)
        #expect(result.layers[0].mask?.image.size == result.size)
        let pixels = try #require(Bitmap.pixels(of: result.layers[0].image.cgImage))
        #expect(pixels.width == 24)
        #expect(pixels.color(x: 1, y: 5).alpha == 255)
        #expect(pixels.color(x: 21, y: 5).alpha == 0)
        #expect(stride(from: 0, to: pixels.bytes.count, by: 4).allSatisfy { pixels.bytes[$0] <= pixels.bytes[$0 + 3] })
        #expect(Composition(size: CGSize(width: 15000, height: 1), layers: document.layers).canEnlarge)
        #expect(!Composition(size: CGSize(width: 15001, height: 1), layers: document.layers).canEnlarge)
        let maxHalfSide = Int(sqrt(Double(Bitmap.maximumPixels / 4)))
        #expect(!Composition(size: CGSize(width: maxHalfSide + 1, height: maxHalfSide), layers: document.layers).canEnlarge)
    }

    @Test func blankDocumentIsOneUntouchedTransparentLayer() {
        let composition = Composition.blank(size: CGSize(width: 10, height: 6))
        #expect(composition.layers.count == 1)
        #expect(composition.isUntouchedBlank)
        #expect(TestImages.pixel(composition.layers[0].image.cgImage, x: 5, y: 3).alpha == 0)
        // A fill can still be asked for.
        let white = Composition.blank(size: CGSize(width: 10, height: 6), fill: .white)
        #expect(TestImages.pixel(white.layers[0].image.cgImage, x: 5, y: 3).red > 250)
    }

    @Test func renderingStacksLayersInOrder() {
        let size = CGSize(width: 8, height: 8)
        var composition = Composition(size: size, layers: [
            Layer(name: "Red", image: LayerImage(TestImages.solid(RGBAColor(red: 1, green: 0, blue: 0))), canvasSize: size),
        ])
        composition.layers.append(
            Layer(name: "Blue", image: LayerImage(TestImages.solid(RGBAColor(red: 0, green: 0, blue: 1))), canvasSize: size)
        )
        #expect(TestImages.isBlue(CompositionRenderer.render(composition), x: 4, y: 4))

        composition.layers[1].isVisible = false
        #expect(TestImages.isRed(CompositionRenderer.render(composition), x: 4, y: 4))
    }

    @Test func halfOpacityMixesWithTheLayerBelow() {
        let size = CGSize(width: 4, height: 4)
        var top = Layer(name: "White", image: LayerImage(TestImages.solid(.white, width: 4, height: 4)), canvasSize: size)
        top.opacity = 0.5
        let composition = Composition(size: size, layers: [
            Layer(name: "Black", image: LayerImage(TestImages.solid(.black, width: 4, height: 4)), canvasSize: size),
            top,
        ])
        let red = TestImages.pixel(CompositionRenderer.render(composition), x: 1, y: 1).red
        #expect((100...160).contains(red))
    }

    @Test func multiplyDarkens() {
        let size = CGSize(width: 4, height: 4)
        var top = Layer(
            name: "Grey", image: LayerImage(TestImages.solid(RGBAColor(red: 0.5, green: 0.5, blue: 0.5), width: 4, height: 4)),
            canvasSize: size
        )
        top.blendMode = .multiply
        let composition = Composition(size: size, layers: [
            Layer(name: "Red", image: LayerImage(TestImages.solid(RGBAColor(red: 1, green: 0, blue: 0), width: 4, height: 4)), canvasSize: size),
            top,
        ])
        let pixel = TestImages.pixel(CompositionRenderer.render(composition), x: 1, y: 1)
        #expect(pixel.red < 200 && pixel.red > 60)
        // Red is not pure in Display P3, which the pixels are in; multiplied
        // by grey its green stays low but not zero.
        #expect(pixel.green < 40)
    }

    @Test func layerTransformPlacesPixels() {
        let canvas = CGSize(width: 20, height: 20)
        // A 4×4 red square, its centre moved to (4, 4): it covers 2..<6.
        let layer = Layer(
            name: "Square", image: LayerImage(TestImages.solid(RGBAColor(red: 1, green: 0, blue: 0), width: 4, height: 4)),
            transform: LayerTransform(position: CGPoint(x: 4, y: 4))
        )
        let image = CompositionRenderer.render(Composition(size: canvas, layers: [layer]))
        #expect(TestImages.isRed(image, x: 3, y: 3))
        #expect(TestImages.isClear(image, x: 10, y: 10))
        #expect(layer.contains(CGPoint(x: 5, y: 5)))
        #expect(!layer.contains(CGPoint(x: 7, y: 7)))
    }

    @Test func mergeDownKeepsTheLowerLayersPlaceInTheStack() throws {
        let size = CGSize(width: 8, height: 4)
        let bottom = Layer(name: "Bottom", image: LayerImage(TestImages.halves()), canvasSize: size)
        let top = Layer(
            name: "Top", image: LayerImage(Bitmap.render(size: size) { context in
                context.setFillColor(RGBAColor(red: 0, green: 0, blue: 1).cgColor)
                context.fill(CGRect(x: 0, y: 0, width: 2, height: 4))
            }), canvasSize: size
        )
        var composition = Composition(size: size, layers: [bottom, top])
        let mergedID = composition.mergeDown(top.id)
        let merged = try #require(mergedID)
        #expect(merged == bottom.id)
        #expect(composition.layers.count == 1)
        #expect(composition.layers[0].name == "Bottom")
        let image = composition.layers[0].image.cgImage
        #expect(TestImages.isBlue(image, x: 0, y: 0))
        #expect(TestImages.isRed(image, x: 3, y: 0))
    }

    @Test func rotatingAQuarterTurnSwapsTheSidesAndCarriesThePixels() {
        let size = CGSize(width: 8, height: 4)
        var composition = Composition(size: size, layers: [
            Layer(name: "Halves", image: LayerImage(TestImages.halves()), canvasSize: size),
        ])
        composition.rotate(clockwise: true)
        #expect(composition.size == CGSize(width: 4, height: 8))
        let image = CompositionRenderer.render(composition)
        // Red was on the left; turned clockwise it is on top.
        #expect(TestImages.isRed(image, x: 2, y: 1))
        #expect(TestImages.isBlue(image, x: 2, y: 6))
    }

    @Test func flippingMirrorsThePixels() {
        let size = CGSize(width: 8, height: 4)
        var composition = Composition(size: size, layers: [
            Layer(name: "Halves", image: LayerImage(TestImages.halves()), canvasSize: size),
        ])
        composition.flip(horizontal: true)
        let image = CompositionRenderer.render(composition)
        #expect(TestImages.isBlue(image, x: 1, y: 1))
        #expect(TestImages.isRed(image, x: 6, y: 1))
    }

    @Test func croppingKeepsOnlyTheRectangle() {
        let size = CGSize(width: 8, height: 4)
        var composition = Composition(size: size, layers: [
            Layer(name: "Halves", image: LayerImage(TestImages.halves()), canvasSize: size),
        ])
        composition.crop(to: CGRect(x: 4, y: 0, width: 4, height: 4))
        #expect(composition.size == CGSize(width: 4, height: 4))
        #expect(TestImages.isBlue(CompositionRenderer.render(composition), x: 0, y: 0))
    }

    @Test func resizingScalesLayersWithoutResampling() {
        let size = CGSize(width: 8, height: 4)
        var composition = Composition(size: size, layers: [
            Layer(name: "Halves", image: LayerImage(TestImages.halves()), canvasSize: size),
        ])
        let pixels = composition.layers[0].image
        composition.resizeImage(to: CGSize(width: 16, height: 8))
        #expect(composition.layers[0].image === pixels)
        #expect(composition.layers[0].transform.scaleX == 2)
        let image = CompositionRenderer.render(composition)
        #expect(image.width == 16)
        #expect(TestImages.isRed(image, x: 6, y: 4))
        #expect(TestImages.isBlue(image, x: 9, y: 4))
    }

    @Test func growingTheCanvasAroundItsCentreLeavesRoomOnEverySide() {
        let size = CGSize(width: 4, height: 4)
        var composition = Composition(size: size, layers: [
            Layer(name: "Red", image: LayerImage(TestImages.solid(RGBAColor(red: 1, green: 0, blue: 0), width: 4, height: 4)), canvasSize: size),
        ])
        composition.resizeCanvas(to: CGSize(width: 8, height: 8))
        let image = CompositionRenderer.render(composition)
        #expect(TestImages.isClear(image, x: 0, y: 0))
        #expect(TestImages.isRed(image, x: 4, y: 4))
    }

    @Test func rasterizingPutsATransformedLayerOntoCanvasPixels() {
        let canvas = CGSize(width: 10, height: 10)
        let layer = Layer(
            name: "Square", image: LayerImage(TestImages.solid(RGBAColor(red: 1, green: 0, blue: 0), width: 2, height: 2)),
            transform: LayerTransform(position: CGPoint(x: 5, y: 5), scaleX: 2, scaleY: 2)
        )
        let rasterized = layer.rasterized(in: canvas)
        #expect(rasterized.isAligned(to: canvas))
        #expect(rasterized.image.width == 10)
        #expect(TestImages.isRed(rasterized.image.cgImage, x: 4, y: 4))
        #expect(TestImages.isClear(rasterized.image.cgImage, x: 1, y: 1))
    }

    @Test func duplicatesShareTheirPixelsAndGetANewName() throws {
        var composition = Composition.blank(size: CGSize(width: 4, height: 4))
        let original = composition.layers[0]
        let duplicated = composition.duplicate(original.id)
        let copyID = try #require(duplicated)
        let copy = try #require(composition[copyID])
        #expect(copy.image === original.image)
        #expect(copy.name != original.name)
        #expect(composition.index(of: copyID) == 1)
    }

    @Test func colorAtAPointSamplesTheWholeStack() throws {
        let size = CGSize(width: 8, height: 4)
        let composition = Composition(size: size, layers: [
            Layer(name: "Halves", image: LayerImage(TestImages.halves()), canvasSize: size),
        ])
        let left = try #require(CompositionRenderer.color(at: CGPoint(x: 1, y: 1), in: composition))
        let right = try #require(CompositionRenderer.color(at: CGPoint(x: 6, y: 1), in: composition))
        #expect(left.red > 0.9 && left.blue < 0.1)
        #expect(right.blue > 0.9 && right.red < 0.1)
        #expect(CompositionRenderer.color(at: CGPoint(x: 20, y: 1), in: composition) == nil)
    }

    @Test func aSamplerDrawnOnceFindsTheSameColours() throws {
        let size = CGSize(width: 8, height: 4)
        let composition = Composition(size: size, layers: [
            Layer(name: "Halves", image: LayerImage(TestImages.halves()), canvasSize: size),
        ])
        let sampler = ColorSampler(composition)
        for point in [CGPoint(x: 1, y: 1), CGPoint(x: 6.5, y: 2.9), CGPoint(x: 20, y: 1), CGPoint(x: -1, y: 1)] {
            #expect(sampler.color(at: point) == CompositionRenderer.color(at: point, in: composition))
        }
    }

    @Test(arguments: [0, 0.5]) func aligningAMovedLayerLeavesItsFillOutOfThePixels(fill: Double) {
        let size = CGSize(width: 8, height: 8)
        var layer = Layer(name: "Fill", image: LayerImage(TestImages.solid(.black, width: 4, height: 4)),
                          transform: LayerTransform(position: CGPoint(x: 2, y: 2)))
        layer.fillOpacity = fill
        let aligned = layer.aligned(in: size)
        #expect(aligned.fillOpacity == fill)
        #expect(TestImages.pixel(aligned.image.cgImage, x: 1, y: 1).alpha == 255)
    }

    @Test func mergingOntoAMaskedVectorLayerKeepsTheUpperShapeShowing() throws {
        let size = CGSize(width: 20, height: 20)
        func square(_ x: Double, _ color: RGBAColor) -> Layer {
            Layer.vector(VectorPath.shape(ShapeSpec(kind: .rectangle, start: CGPoint(x: x, y: 2), end: CGPoint(x: x + 6, y: 18),
                                                    isFilled: true, lineWidth: 1, color: color)), name: "Square")
        }
        var lower = square(2, RGBAColor(red: 1, green: 0, blue: 0))
        lower.mask = LayerMask(image: LayerImage(Bitmap.solid(size: lower.image.size, color: .clear)))
        let upper = square(12, RGBAColor(red: 0, green: 0, blue: 1))
        var composition = Composition(size: size, layers: [lower, upper])
        composition.mergeDown(upper.id)
        let image = CompositionRenderer.render(composition)
        #expect(TestImages.isClear(image, x: 5, y: 10))
        #expect(TestImages.isBlue(image, x: 15, y: 10))
    }

    @Test func mergingOntoAFadedLayerLooksTheSame() {
        let size = CGSize(width: 8, height: 4)
        var bottom = Layer(name: "Bottom", image: LayerImage(TestImages.halves()), canvasSize: size)
        bottom.opacity = 0.5
        let top = Layer(name: "Top", image: LayerImage(Bitmap.render(size: size) { context in
            context.setFillColor(RGBAColor(red: 0, green: 0, blue: 1).cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 4))
        }), canvasSize: size)
        var composition = Composition(size: size, layers: [bottom, top])
        composition.mergeDown(top.id)
        let image = CompositionRenderer.render(composition)
        #expect(TestImages.isBlue(image, x: 0, y: 0))
        #expect(abs(TestImages.pixel(image, x: 3, y: 0).alpha - 128) < 3)
    }

    @Test func mergingOverlappingTranslucentVectorLayersKeepsOverlapOpacity() throws {
        let size = CGSize(width: 20, height: 20)
        func square(_ x: Double, _ color: RGBAColor) -> Layer {
            Layer.vector(VectorPath.shape(ShapeSpec(kind: .rectangle, start: CGPoint(x: x, y: 2), end: CGPoint(x: x + 10, y: 18),
                                                    isFilled: true, lineWidth: 1, color: color)), name: "Square")
        }
        for usesFill in [false, true] {
            var lower = square(2, RGBAColor(red: 1, green: 0, blue: 0))
            var upper = square(8, RGBAColor(red: 0, green: 0, blue: 1))
            if usesFill {
                lower.fillOpacity = 0.5
                upper.fillOpacity = 0.5
            } else {
                lower.opacity = 0.5
                upper.opacity = 0.5
            }
            var composition = Composition(size: size, layers: [lower, upper])
            let before = CompositionRenderer.render(composition)
            composition.mergeDown(upper.id)
            let after = CompositionRenderer.render(composition)
            let expected = TestImages.pixel(before, x: 10, y: 10)
            let actual = TestImages.pixel(after, x: 10, y: 10)
            #expect(expected.alpha > 185)
            #expect(abs(actual.alpha - expected.alpha) <= 2)
            #expect(abs(actual.red - expected.red) <= 2)
            #expect(abs(actual.blue - expected.blue) <= 2)
        }
        let lowerOpaque = square(2, RGBAColor(red: 1, green: 0, blue: 0))
        let upperOpaque = square(8, RGBAColor(red: 0, green: 0, blue: 1))
        var opaque = Composition(size: size, layers: [lowerOpaque, upperOpaque])
        opaque.mergeDown(upperOpaque.id)
        #expect(opaque.layers.first?.vector != nil)
    }
}
