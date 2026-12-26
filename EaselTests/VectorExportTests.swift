import CoreGraphics
import CoreText
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Easel
@testable import Paintbrush

@Suite("SVG and PDF export")
struct VectorExportTests {
    private let size = CGSize(width: 200, height: 100)

    @Test func japaneseCoreTextPDFOpensAsEditableWords() throws {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 360, height: 120)
        let consumer = try #require(CGDataConsumer(data: data))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.textPosition = CGPoint(x: 20, y: 50)
        let font = CTFontCreateWithName("HiraginoSans-W3" as CFString, 24, nil)
        let line = NSAttributedString(string: "東京と大阪", attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        CTLineDraw(CTLineCreateWithAttributedString(line), context)
        context.endPDFPage()
        context.closePDF()
        let picture = try PDFImport.composition(from: data as Data)
        #expect(picture.layers.compactMap { $0.text?.string }.joined() == "東京と大阪")
        #expect(picture.layers.first?.text?.fontSize == 24)
    }

    @Test func editablePDFTypeKeepsBaselinesAndKerning() throws {
        let commands = #"BT /T 18 Tf 24 TL 20 110 Td (Caf\351 \(A\) \200) Tj T* [(A) 80 <56>] TJ 0 1 -1 0 80 20 Tm (Up) Tj ET"#
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 160] /Resources << /Font << /T 5 0 R >> >> /Contents 4 0 R >>",
            "<< /Length \(commands.utf8.count) >>\nstream\n\(commands)\nendstream",
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica-BoldOblique /Encoding /WinAnsiEncoding >>"
        ]
        var pdf = "%PDF-1.5\n", table = "xref\n0 6\n0000000000 65535 f \n"
        for (i, obj) in objects.enumerated() {
            table += String(format: "%010d 00000 n \n", pdf.utf8.count)
            pdf += "\(i + 1) 0 obj\n\(obj)\nendobj\n"
        }
        let original = pdf.utf8.count
        pdf += "\(table)trailer\n<< /Root 1 0 R /Size 6 >>\nstartxref\n\(pdf.utf8.count)\n%%EOF"
        let picture = try PDFImport.composition(from: Data(pdf.utf8))
        let copy = try CompositionArchive.composition(fromZip: CompositionArchive.zipped(picture))
        #expect(copy.layers.compactMap { $0.text?.string } == ["Café (A) €", "AV", "Up"])
        try #require(copy.layers.count == 3)
        #expect(copy.layers[1].text?.runs?.first?.style.kerning == -0.08)
        let changed = commands.replacingOccurrences(of: "Up", with: "OK")
        let offset = pdf.utf8.count + 1
        pdf += "\n4 0 obj\n<< /Length \(changed.utf8.count) >>\nstream\n\(changed)\nendstream\nendobj\n"
        let revision = pdf.utf8.count
        pdf += "xref\n4 1\n" + String(format: "%010d 00000 n \n", offset)
        pdf += "trailer\n<< /Prev \(original) /Size 6 >>\nstartxref\n\(revision)\n%%EOF"
        let latest = try PDFImport.composition(from: Data(pdf.utf8))
        #expect(latest.layers.last?.text?.string == "OK")
        #expect(copy.layers[0].text?.isItalic == true)
        #expect(copy.layers[0].text?.isBold == true)
        for (layer, expected) in zip(copy.layers, [CGPoint(x: 20, y: 50), CGPoint(x: 20, y: 74), CGPoint(x: 80, y: 140)]) {
            let text = try #require(layer.text)
            let origin = try #require(TextRenderer.setRuns(for: text).runs.first?.origin)
            let point = origin.applying(layer.affineTransform)
            #expect(abs(point.x - expected.x) < 0.01)
            #expect(abs(point.y - expected.y) < 0.01)
        }
    }

    /// A one-page PDF, 200 by 100, drawing `commands`.
    private func pdf(_ commands: String) -> Data {
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R >>",
            "<< /Type /Pages /Count 1 /Kids [3 0 R] >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] /Resources << >> /Contents 4 0 R >>",
            "<< /Length \(commands.utf8.count) >>\nstream\n\(commands)\nendstream",
        ]
        var pdf = "%PDF-1.5\n", table = "xref\n0 5\n0000000000 65535 f \n"
        for (i, obj) in objects.enumerated() {
            table += String(format: "%010d 00000 n \n", pdf.utf8.count)
            pdf += "\(i + 1) 0 obj\n\(obj)\nendobj\n"
        }
        pdf += "\(table)trailer\n<< /Root 1 0 R /Size 5 >>\nstartxref\n\(pdf.utf8.count)\n%%EOF"
        return Data(pdf.utf8)
    }

    @Test func pdfStrokesKeepOpenAndClosedOutlines() throws {
        let open = try PDFImport.composition(from: pdf("4 w 10 10 m 50 90 l 90 10 l 110 10 m 150 90 l 190 10 l S"))
        #expect(open.layers.first?.vector?.paths.map(\.isClosed) == [false, false])
        #expect(TestImages.pixel(CompositionRenderer.render(open), x: 150, y: 90).alpha == 0)
        let mixed = try PDFImport.composition(from: pdf("4 w 10 10 50 50 re 110 10 m 150 90 l S"))
        #expect(mixed.layers.first?.vector?.paths.map(\.isClosed) == [true, false])
    }

    @Test func pdfFillsFollowTheirRule() throws {
        let boxes = "10 10 40 40 re 30 30 40 40 re"
        for (op, isSolid) in [("f", true), ("f*", false), ("B", true)] {
            let image = CompositionRenderer.render(try PDFImport.composition(from: pdf("\(boxes) \(op)")))
            #expect((TestImages.pixel(image, x: 40, y: 60).alpha == 255) == isSolid)
            #expect(TestImages.pixel(image, x: 20, y: 80).alpha == 255)
        }
        // A hole wound the other way stays one.
        let ring = try PDFImport.composition(from: pdf("10 10 m 90 10 l 90 90 l 10 90 l h 30 30 m 30 70 l 70 70 l 70 30 l h f"))
        #expect(TestImages.pixel(CompositionRenderer.render(ring), x: 50, y: 50).alpha == 0)
    }

    private func sample() -> Composition {
        let paper = Layer(name: "Paper", image: LayerImage(TestImages.solid(.white, width: 200, height: 100)), canvasSize: size)
        var box = VectorPath.shape(ShapeSpec(kind: .rectangle, start: CGPoint(x: 20, y: 20), end: CGPoint(x: 80, y: 80),
                                             isFilled: true, lineWidth: 1, color: RGBAColor(red: 1, green: 0, blue: 0)))
        var line = VectorPath(nodes: [VectorNode(point: CGPoint(x: 100, y: 50)), VectorNode(point: CGPoint(x: 180, y: 50))],
                              isClosed: false, fill: nil, stroke: RGBAColor(red: 0, green: 0, blue: 1), strokeWidth: 6)
        line.strokeStyle = VectorStrokeStyle(dash: .dashed, endArrow: .triangle)
        box.append(line)
        var shapes = Layer.vector(box, name: "Shapes & Lines")
        shapes.opacity = 0.8
        return Composition(size: size, layers: [paper, shapes])
    }

    @Test func svgKeepsVectorsAsPaths() throws {
        let svg = try #require(String(data: SVGWriter.data(for: sample()), encoding: .utf8))
        #expect(svg.contains("<svg"))
        #expect(svg.contains("viewBox=\"0 0 200 100\""))
        #expect(svg.contains("fill=\"#FF0000\""))
        #expect(svg.contains("stroke-dasharray=\"18 12\""))
        #expect(svg.contains("opacity=\"0.8\""))
        #expect(svg.contains("Shapes &amp; Lines"))
        // The paper is pixels.
        #expect(svg.contains("data:image/png;base64,"))
    }

    @Test(arguments: [PaintGradient.Kind.angular, .diamond])
    func svgSweepsKeepTranslucentVectorPaint(_ kind: PaintGradient.Kind) throws {
        var layer = sample().layers[1]
        var content = try #require(layer.vector)
        content.paths[0].fillGradient = PaintGradient(kind: kind, stops: [
            .init(location: 0, color: RGBAColor(red: 1, green: 0, blue: 0, alpha: 0.5)),
            .init(location: 1, color: .white)
        ])
        content.paths[0].gradientAngle = 31
        layer.setVector(content)
        let xml = try #require(String(data: SVGWriter.data(for: Composition(size: size, layers: [layer])), encoding: .utf8))
        #expect(!xml.contains("<image"))
        #expect(xml.contains("rotate(-31)"))
        #expect(xml.contains("url(#gradient0)"))
        if kind == .diamond {
            #expect(xml.contains("<linearGradient"))
            #expect(xml.components(separatedBy: "url(#gradient0-face)").count == 5)
        } else {
            #expect(xml.contains("url(#gradient0-alpha)"))
            #expect(xml.components(separatedBy: "M0 0L").count >= 257)
        }
    }

    @Test func svgGradientsAreDefined() throws {
        var composition = sample()
        var content = composition.layers[1].vector!
        content.paths[0].fillGradient = PaintGradient(kind: .radial, stops: [.init(location: 0, color: .white), .init(location: 1, color: .black)])
        composition.layers[1].setVector(content)
        let svg = try #require(String(data: SVGWriter.data(for: composition), encoding: .utf8))
        #expect(svg.contains("<radialGradient"))
        #expect(svg.contains("fill=\"url(#gradient0)\""))
    }

    @Test func svgDrawsOutBlendsFillsAndMasksItCannotSay() throws {
        func isDrawnOut(_ change: (inout Composition) -> Void) throws -> Bool {
            var composition = sample()
            change(&composition)
            let svg = try #require(String(data: SVGWriter.data(for: composition), encoding: .utf8))
            return !svg.contains("fill=\"#FF0000\"")
        }
        #expect(try !isDrawnOut { _ in })
        #expect(try isDrawnOut { $0.layers[1].blendMode = .divide })
        #expect(try isDrawnOut { $0.layers[1].fillOpacity = 0.5 })
        #expect(try isDrawnOut {
            $0.layers[1].filters = [LayerFilter(kind: .gaussianBlur)]
            $0.layers[1].filterMask = LayerMask(image: LayerImage(Bitmap.solid(size: $0.layers[1].image.size, color: .clear)))
        })
        #expect(try isDrawnOut {
            var adjustment = $0.emptyLayer()
            adjustment.adjustment = LayerFilter(kind: .sepia)
            adjustment.isClipped = true
            $0.layers.append(adjustment)
        })
    }

    @Test func sampledWideGamutPDFGradient() throws {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: size)
        let consumer = try #require(CGDataConsumer(data: data))
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
        let gradient = try #require(CGGradient(colorSpace: space, colorComponents: [1, 0, 0, 1, 0, 1, 0, 1, 0, 0, 1, 1],
                                             locations: [0, 0.4, 1], count: 3))
        context.beginPDFPage(nil)
        context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 50), end: CGPoint(x: 200, y: 50),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        context.endPDFPage()
        context.closePDF()
        let source = try #require(CGDataProvider(data: data))
        let page = try #require(CGPDFDocument(source)?.page(at: 1))
        let reference = try #require(CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 800,
                                               space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        reference.drawPDFPage(page)
        let expected = try #require(reference.makeImage())
        let opened = try PDFImport.composition(from: data as Data)
        #expect(opened.layers.first?.vector?.paths.first?.fillGradient != nil)
        let actual = CompositionRenderer.render(opened)
        for x in [15, 33, 48, 68, 95, 127, 150, 173] {
            let a = TestImages.pixel(expected, x: x, y: 50)
            let b = TestImages.pixel(actual, x: x, y: 50)
            #expect(max(abs(a.red - b.red), abs(a.green - b.green), abs(a.blue - b.blue)) <= 6)
        }
    }

    @Test(arguments: [PaintGradient.Kind.linear, .radial, .reflected])
    func editablePDFShading(kind: PaintGradient.Kind) throws {
        var shape = VectorPath.shape(ShapeSpec(kind: .rectangle, start: CGPoint(x: 12, y: 10), end: CGPoint(x: 92, y: 90),
                                               isFilled: true, lineWidth: 1, color: .white))[0]
        shape.stroke = nil
        shape.fillGradient = PaintGradient(kind: kind, stops: [
            .init(location: 0, color: .black), .init(location: 0.4, color: .white), .init(location: 1, color: .black)
        ])
        shape.gradientAngle = 0
        let source = Composition(size: size, layers: [.vector([shape], name: "Ramp")])
        let opened = try PDFImport.composition(from: PDFWriter.data(for: source))
        let copy = try CompositionArchive.composition(fromZip: CompositionArchive.zipped(opened))
        let path = try #require(copy.layers.first?.vector?.paths.first)
        let gradient = try #require(path.fillGradient)
        #expect(gradient.kind == (kind == .radial ? .radial : .linear))
        #expect(gradient.stops.count >= 3)
        let expected = CompositionRenderer.render(source)
        let actual = CompositionRenderer.render(copy)
        for x in [18, 25, 36, 52, 76, 83] {
            let a = TestImages.pixel(expected, x: x, y: 50)
            let b = TestImages.pixel(actual, x: x, y: 50)
            #expect(abs(a.red - b.red) <= 5)
            #expect(a.alpha == b.alpha)
        }
    }

    @Test func editableDashesAndPaintAlpha() throws {
        var shape = VectorPath.shape(ShapeSpec(kind: .rectangle, start: CGPoint(x: 20, y: 20), end: CGPoint(x: 80, y: 80),
                                               isFilled: true, lineWidth: 3, color: .white))[0]
        var style = VectorStrokeStyle(cap: .square, join: .bevel)
        let valid = style.setDash([9, 6, 2, 5], phase: 3, width: 3)
        try #require(valid)
        shape.strokeStyle = style
        shape.strokeWidth = 3
        shape.fill = RGBAColor.white.withAlpha(0.25)
        shape.stroke = RGBAColor.black.withAlpha(0.5)
        let source = Composition(size: size, layers: [.vector([shape], name: "Border")])
        let file = PDFWriter.data(for: source)
        let opened = try PDFImport.composition(from: file)
        let copy = try CompositionArchive.composition(fromZip: CompositionArchive.zipped(opened))
        let paths = copy.layers.flatMap { $0.vector?.paths ?? [] }
        let stroke = try #require(paths.first { $0.stroke != nil })
        let fill = try #require(paths.first { $0.fill != nil })
        #expect(stroke.strokeStyleOrDefault == style)
        #expect(stroke.stroke?.alpha == 0.5)
        #expect(fill.fill?.alpha == 0.25)
        let svg = String(decoding: SVGWriter.data(for: copy), as: UTF8.self)
        #expect(svg.contains("stroke-dashoffset="))
        shape.fill = .white
        for large in [true, false] {
            let doc = Composition(size: size, layers: [.vector([shape], name: "Border")])
            let psd = try PSDWriter.data(for: doc, large: large)
            let layer = try #require(PSDReader.composition(from: psd).layers.first)
            #expect(layer.vector?.paths.first?.strokeStyle == style)
        }
        style.dash = .solid
        #expect(style.dashLengths(width: 3).isEmpty)
        #expect(style.dashPhase == 0)
    }

    @Test func pdfAndIllustratorOpenAsEditableCopies() throws {
        let shape = VectorPath.shape(ShapeSpec(kind: .rectangle, start: CGPoint(x: 20, y: 20), end: CGPoint(x: 80, y: 80),
                                               isFilled: true, lineWidth: 1, color: RGBAColor(red: 1, green: 0, blue: 0)))
        let source = Composition(size: size, layers: [.vector(shape, name: "Square")])
        let data = PDFWriter.data(for: source)
        for suffix in ["pdf", "ai"] {
            let wrapper = FileWrapper(regularFileWithContents: data)
            let type: UTType = suffix == "pdf" ? .pdf : .illustratorArtwork
            let document = try EaselDocument.composition(from: wrapper, contentType: type)
            let saved = try EaselDocument(composition: document).written(as: type, existing: wrapper)
            #expect(saved.regularFileContents == data)
            #expect(document.size == size)
            #expect(document.layers.first?.vector?.paths.first?.nodes.count == 4)
            let image = CompositionRenderer.render(document)
            let expected = TestImages.pixel(CompositionRenderer.render(source), x: 50, y: 50)
            let actual = TestImages.pixel(image, x: 50, y: 50)
            #expect(abs(actual.red - expected.red) <= 1)
            #expect(abs(actual.green - expected.green) <= 1)
            #expect(abs(actual.blue - expected.blue) <= 1)
            #expect(actual.alpha == expected.alpha)
            let url = URL(fileURLWithPath: "/tmp/Artwork." + suffix)
            #expect(DocumentConversion.requiresCopy(url, composition: document))
            #expect(!DocumentConversion.canConvert(url))
        }
        #expect(throws: (any Error).self) { try PDFImport.composition(from: Data(data.dropLast(64))) }
    }

    @Test func importMultiplePagesWithIndependentMasks() throws {
        let data = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: data))
        var bounds = CGRect(x: 0, y: 0, width: 32, height: 16)
        let pdf = try #require(CGContext(consumer: consumer, mediaBox: &bounds, nil))
        for i in 0...1 {
            pdf.beginPDFPage(nil)
            pdf.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            pdf.fill(CGRect(x: i * 16, y: 0, width: 42, height: 16))
            pdf.endPDFPage()
        }
        pdf.closePDF()
        let picture = try PDFImport.composition(from: data as Data)
        #expect(picture.size == CGSize(width: 64, height: 16))
        #expect(picture.artboards.map(\.groupID) == picture.groups.map { Optional($0.id) })
        #expect(picture.layers.filter(\.isVector).count == 2)
        let second = try #require(picture.artboards.last)
        let image = picture.render(second)
        #expect(TestImages.pixel(image, x: 4, y: 8).alpha == 0)
        let reference = TestImages.solid(RGBAColor(red: 1, green: 0, blue: 0), width: 1, height: 1)
        let expected = TestImages.pixel(reference, x: 0, y: 0)
        let actual = TestImages.pixel(image, x: 24, y: 8)
        #expect(abs(actual.red - expected.red) <= 1)
        #expect(abs(actual.green - expected.green) <= 1)
        #expect(abs(actual.blue - expected.blue) <= 1)
        #expect(actual.alpha == expected.alpha)
    }

    @Test func pdfIsOnePageThatLooksLikeThePicture() throws {
        let data = PDFWriter.data(for: sample())
        let document = try #require(CGPDFDocument(CGDataProvider(data: data as CFData)!))
        #expect(document.numberOfPages == 1)
        let page = try #require(document.page(at: 1))
        #expect(page.getBoxRect(.mediaBox).size == size)
        // Drawn back, the red box is where it was.
        let image = Bitmap.render(size: size) { context in
            context.translateBy(x: 0, y: size.height)
            context.scaleBy(x: 1, y: -1)
            context.drawPDFPage(page)
        }
        let box = TestImages.pixel(image, x: 50, y: 50)
        #expect(box.red > 200 && box.green < 120)
        #expect(TestImages.pixel(image, x: 190, y: 90).red > 240)
    }
}

@Suite("SVG beyond plain paths")
struct SVGFidelityTests {
    private let size = CGSize(width: 200, height: 100)

    private func box(_ color: RGBAColor = RGBAColor(red: 1, green: 0, blue: 0), at x: Double = 20) -> Layer {
        Layer.vector(VectorPath.shape(ShapeSpec(kind: .rectangle, start: CGPoint(x: x, y: 20), end: CGPoint(x: x + 60, y: 80),
                                                isFilled: true, lineWidth: 1, color: color)), name: "Box")
    }

    private func svg(_ layers: [Layer]) throws -> String {
        try #require(String(data: SVGWriter.data(for: Composition(size: size, layers: layers)), encoding: .utf8))
    }

    @Test func textIsWrittenAsWords() throws {
        var text = TextContent(string: "Hello & goodbye", fontSize: 30, color: RGBAColor(red: 0, green: 0, blue: 1))
        text.fontName = "Georgia"
        text.restyle(NSRange(location: 0, length: 5)) { $0.isUnderlined = true }
        let layer = Layer(name: "Words", image: LayerImage(TextRenderer.render(text)), text: text,
                          transform: LayerTransform(position: CGPoint(x: 100, y: 50)))
        let out = try svg([layer])
        #expect(out.contains(">Hello</text>"))
        #expect(out.contains("&amp; goodbye</text>"))
        #expect(out.contains("font-family=\"'Georgia'\""))
        #expect(out.contains("text-decoration=\"underline\""))
        #expect(out.contains("fill=\"#0000FF\""))
        #expect(!out.contains("data:image/png"))
    }

    @Test func masksStaySeparate() throws {
        var layer = box()
        layer.mask = .revealingAll(size: layer.image.size)
        let out = try svg([layer])
        #expect(out.contains("<mask id="))
        #expect(out.contains("fill=\"#FF0000\""))
    }

    @Test func blursAndShadowsAreSVGFilters() throws {
        var layer = box()
        layer.filters = [LayerFilter(kind: .gaussianBlur)]
        var shadow = LayerEffect(kind: .dropShadow)
        shadow.angle = 90
        layer.effects = [shadow]
        let out = try svg([layer])
        #expect(out.contains("<feGaussianBlur"))
        #expect(out.contains("<feOffset"))
        #expect(out.contains("<feMerge>"))
        #expect(out.contains("fill=\"#FF0000\""))
    }

    @Test func layersClippedToAShapeAreClipped() throws {
        var cover = box(RGBAColor(red: 0, green: 0, blue: 1), at: 50)
        cover.isClipped = true
        let out = try svg([box(), cover])
        #expect(out.contains("<clipPath"))
        #expect(out.contains("clip-path=\"url(#clip"))
        #expect(out.contains("fill=\"#0000FF\""))
    }

    @Test func clippingGroupsWithMaskedOrTranslucentBaseAreRasterized() throws {
        var cover = box(RGBAColor(red: 0, green: 0, blue: 1), at: 50)
        cover.isClipped = true

        var masked = box()
        masked.mask = LayerMask(image: LayerImage(Bitmap.solid(size: masked.image.size, color: .clear)))
        var fadedLayer = box()
        fadedLayer.opacity = 0.5
        let translucentFill = box(RGBAColor(red: 1, green: 0, blue: 0, alpha: 0.5))
        var blurred = box()
        blurred.filters = [LayerFilter(kind: .gaussianBlur)]
        var stroked = box()
        var strokedVector = try #require(stroked.vector)
        strokedVector.paths[0].stroke = .black
        strokedVector.paths[0].strokeWidth = 6
        stroked.setVector(strokedVector)
        let translucentText = TextContent(string: "Hi", fontSize: 30, color: RGBAColor(red: 1, green: 0, blue: 0, alpha: 0.5))
        let textLayer = Layer(name: "Text", image: LayerImage(TextRenderer.render(translucentText)), text: translucentText,
                              transform: LayerTransform(position: CGPoint(x: 50, y: 50)))

        for base in [masked, fadedLayer, translucentFill, blurred, stroked, textLayer] {
            let out = try svg([base, cover])
            #expect(!out.contains("<clipPath"))
            #expect(out.contains("data:image/png"))
        }
    }

    @Test func whatSVGCannotSayIsStillDrawnOut() throws {
        var layer = box()
        layer.filters = [LayerFilter(kind: .motionBlur)]
        let out = try svg([layer])
        #expect(out.contains("data:image/png"))
        #expect(!out.contains("fill=\"#FF0000\""))
    }
}
