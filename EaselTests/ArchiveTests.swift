import UniformTypeIdentifiers
import CoreGraphics
import Foundation
import Testing
@testable import Easel
@testable import Paintbrush

@Suite("Saving and opening")
struct ArchiveTests {
    @Test func recordedLayersUseEachBatchDestinationAsTheirSource() throws {
        let size = CGSize(width: 4, height: 4)
        let base = Layer(name: "Source", image: LayerImage(Bitmap.solid(size: size, color: .white)), canvasSize: size)
        let target = Layer(name: "Target", image: LayerImage(Bitmap.solid(size: size, color: .black)), canvasSize: size)
        var locked = target
        locked.id = UUID()
        locked.isLocked = true
        var document = Composition(size: size, layers: [base, target, locked])
        var action = RecordedAction()
        let newID = document.duplicate(base.id)
        let duplicate = try #require(newID)
        action.create(.duplicate, id: duplicate, above: base.id, root: base.id)
        let first = document
        document[duplicate]?.opacity = 0.3
        document[duplicate]?.isClipped = true
        document[base.id]?.opacity = 0.8
        action.record(from: first, to: document, root: base.id)
        let folder = LayerGroup(name: "Stack")
        document.groups.append(folder)
        document[duplicate]?.groupID = folder.id
        action.create(.group, id: folder.id, above: duplicate, root: base.id)
        let grouped = document
        document.groups[0].opacity = 0.6
        action.record(from: grouped, to: document, root: base.id)
        let blank = document.emptyLayer()
        document.insert(blank, above: duplicate)
        action.create(.blank, id: blank.id, above: duplicate, root: base.id)
        action.record(.bucket(CGPoint(x: 1, y: 1), tolerance: 0, .white, nil), canvas: size, selection: nil, on: blank.id)
        document.recordedAction = action
        var copy = try CompositionArchive.composition(fromZip: CompositionArchive.zipped(document))
        copy.playAction(on: blank.id, batch: true)
        try #require(copy.layers.count == 7)
        let index = try #require(copy.index(of: target.id))
        let child = copy.layers[index + 1]
        #expect(copy.layers[index].opacity == 0.8)
        #expect(child.image === copy.layers[index].image)
        #expect(child.opacity == 0.3)
        #expect(child.isClipped)
        #expect(child.id != duplicate)
        #expect(copy.group(child.groupID)?.opacity == 0.6)
        #expect(copy.layers[index + 2].groupID == child.groupID)
        let expected = try #require(Painter.floodFill(blank.image.cgImage, at: CGPoint(x: 1, y: 1), with: RGBAColor.white, tolerance: 0, clip: nil))
        let actual = try #require(Bitmap.pixels(of: copy.layers[index + 2].image.cgImage))
        #expect(actual.bytes == Bitmap.pixels(of: expected)?.bytes)
        #expect(actual.bytes[3] > 250)
        #expect(copy[locked.id]?.opacity == 1)
    }

    @Test func floatingDNGRecoversHighlightsAfterReopening() throws {
        let data = try #require(Data(base64Encoded: """
            SUkqAAgAAAARAAABBAABAAAABAAAAAEBBAABAAAABAAAAAIBAwADAAAA2gAAAAMBAwABAAAAsoAAAAYBAwABAAAATIgA
            ABEBBAACAAAA4AAAABUBAwABAAAAAwAAABYBBAABAAAAAgAAABcBAwACAAAAOgAwABoBBQABAAAA6AAAABsBBQABAAAA
            8AAAABwBAwABAAAAAQAAACgBAwABAAAAAQAAAD0BAwABAAAAAwAAAFMBAwADAAAA+AAAABLGAQAEAAAAAQQAACHGCgAJ
            AAAA/gAAAAAAAAAgACAAIABQAQAAigEAAAEAAAABAAAAAQAAAAEAAAADAAMAAwBEAQAAZAAAAGb///9kAAAAzv///2QA
            AACf////ZAAAALwAAABkAAAABAAAAGQAAAAGAAAAZAAAAOz///9kAAAAagAAAGQAAAAAAAAAAAAAAAAAeJyzt7dnYGD4
            9+8/IyNDUlKSgoICg4JDgIPBhwcXGLABOzs7OJtJSMnAQENBAgQiAjywqgcAPSkMAXics7OzYwABRkZGhsbOiRJgICLA
            8+fHFwZswN7eHs6+ePUmDwycOXEEq3oAkF4MAQ==
            """, options: .ignoreUnknownCharacters))
        let picture = try BayerDNG.develop(.init(data: data))
        let original = try #require(Bitmap.pixels(of: picture.cgImage)).bytes
        #expect(original[0] == 255 && original[4] == 255)
        let layer = Layer(name: "HDR", image: picture, canvasSize: picture.size)
        let archive = try CompositionArchive.zipped(Composition(size: picture.size, layers: [layer]))
        let copy = try CompositionArchive.composition(fromZip: archive)
        var settings = try #require(copy.layers.first?.image.rawSource)
        #expect(settings.data == data)
        settings.exposure = -1
        let dark = try #require(ImageImport.develop(settings))
        let pixels = try #require(Bitmap.pixels(of: dark.cgImage)).bytes
        #expect((206...208).contains(pixels[0]))
        #expect((224...226).contains(pixels[4]))
    }

    @Test func linearDNGKeepsCalibrationThroughArchiveAndReset() throws {
        let data = try #require(Data(base64Encoded: """
            SUkqAAgAAAARAAABBAABAAAABAAAAAEBBAABAAAABAAAAAIBAwADAAAAAAEAAAMBAwABAAAACAAAAAYBAwABAAAATIgA
            ABEBBAABAAAAAAIAABIBAwABAAAAAQAAABUBAwABAAAAAwAAABYBBAABAAAABQAAABcBBAABAAAAJwAAAD0BAwABAAAA
            AgAAABLGAQAEAAAAAQQAABrGAwADAAAABgEAABvGCgAEAAAADAEAABzGCgAEAAAALAEAAB3GBAADAAAATAEAACHGCgAJ
            AAAAWAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAwADAAMACgAPABQADj///9kAAAA
            AAAAAGQAAADIAAAAZAAAAJABAABkAAAAZAAAAGQAAAAsAQAAZAAAAPQBAABkAAAAnP///2QAAAAwBAAARAQAAFgEAABE
            AQAAZAAAAGb///9kAAAAzv///2QAAACf////ZAAAALwAAABkAAAABAAAAGQAAAAGAAAAZAAAAOz///9kAAAAagAAAGQA
            AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
            AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAB4nGMpyOTYoMN0AIH4BYWFA1BEJDfulf2AIqJ8KV5DAEUEAAeFFdw=
            """, options: .ignoreUnknownCharacters))
        let picture = try BayerDNG.develop(.init(data: data))
        let original = try #require(Bitmap.pixels(of: picture.cgImage)).bytes
        #expect(original.count == 64)
        #expect(original[0] < original[1] && original[1] < original[2])
        #expect(original[0] < original[60])
        let layer = Layer(name: "Linear", image: picture, canvasSize: picture.size)
        let archive = try CompositionArchive.zipped(Composition(size: picture.size, layers: [layer]))
        let copy = try CompositionArchive.composition(fromZip: archive)
        var settings = try #require(copy.layers.first?.image.rawSource)
        #expect(settings.data == data)
        settings.exposure = -1
        let dark = try #require(ImageImport.develop(settings))
        #expect(Bitmap.pixels(of: dark.cgImage)?.bytes != original)
        settings.exposure = 0
        let reset = try #require(ImageImport.develop(settings))
        #expect(Bitmap.pixels(of: reset.cgImage)?.bytes == original)
    }

    @Test func losslessSensorDataSurvivesArchiveAndRedevelopment() async throws {
        let data = try #require(Data(base64Encoded: """
            SUkqAAgAAAARAAABBAABAAAABAAAAAEBBAABAAAABAAAAAIBAwABAAAADAAAAAMBAwABAAAABwAAAAYBAwABAAAAI4AA
            ABEBBAABAAAAQAEAABUBAwABAAAAAQAAABYBBAABAAAABAAAABcBBAABAAAAUAAAABoBBQABAAAA2gAAABsBBQABAAAA
            4gAAACgBAwABAAAAAQAAADEBAgAMAAAA6gAAAI2CAwACAAAAAgACAI6CAQAEAAAAAAEBAhLGAQAEAAAAAQQAACHGCgAJ
            AAAA9gAAAAAAAAABAAAAAQAAAAEAAAABAAAAdGlmZmZpbGUucHkARAEAAGQAAABm////ZAAAAM7///9kAAAAn////2QA
            AAC8AAAAZAAAAAQAAABkAAAABgAAAGQAAADs////ZAAAAGoAAABkAAAAAAD/2P/EABgAAQADAQAAAAAAAAAAAAAAAAoL
            DAEJ/8MACwwABAAEAQARAP/aAAgBAAAGAACv/wC7t/8A5/53EVBR/wCAAA/Kg96ZlUqEqkD/2Q==
            """, options: .ignoreUnknownCharacters))
        let start = try #require(data.range(of: Data([255, 216, 255]))).lowerBound
        var decoder = DNGLosslessJPEG(Array(data[start...]))
        let samples = try decoder.decode(count: 16, depth: 12, legacy: false)
        #expect(samples == [0, 1, 2, 3, 4095, 4094, 3000, 127, 511, 255, 88, 16, 1000, 2120, 333, 1500])
        let dropped = await ImageImport.loadLayers([DroppedImage(data: data, raw: true)])
        #expect(dropped.first?.image.rawSource?.data == data)
        let picture = try BayerDNG.develop(.init(data: data))
        let layer = Layer(name: "DNG", image: picture, canvasSize: picture.size)
        let archive = try CompositionArchive.zipped(Composition(size: picture.size, layers: [layer]))
        let copy = try CompositionArchive.composition(fromZip: archive)
        var settings = try #require(copy.layers.first?.image.rawSource)
        #expect(settings.data == data)
        #expect(settings.usesBayerDNG == true)
        let original = try #require(Bitmap.pixels(of: picture.cgImage)).bytes
        settings.exposure = -1
        let darker = try #require(ImageImport.develop(settings))
        #expect(Bitmap.pixels(of: darker.cgImage)?.bytes != original)
        settings.exposure = 0
        let restored = try #require(ImageImport.develop(settings))
        #expect(Bitmap.pixels(of: restored.cgImage)?.bytes == original)
        #expect(throws: BayerDNG.Failure.self) { try BayerDNG.develop(.init(data: Data(data.dropLast()))) }
    }

    @Test func generatedPixelsStayInsideTheEditableMask() throws {
        let document = Composition.blank(size: CGSize(width: 96, height: 64), fill: .white)
        let selection = Selection(shape: .rectangle(CGRect(x: 2, y: 4, width: 16, height: 20)))
        let plan = try GenerativeEdit(document, selection: selection)
        let data = try plan.request(prompt: "   Garden ")
        let payload = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(payload["prompt"] as? String == "Garden")
        let encoded = try #require(payload["mask"] as? String)
        let mask = try ImageCodec.decode(#require(Data(base64Encoded: encoded)))
        let pixels = try #require(Bitmap.pixels(of: mask))
        #expect(pixels.bytes[(64 * mask.width + 50) * 4] > 240)
        #expect(pixels.bytes[((mask.height - 64) * mask.width + 50) * 4] < 10)
        let reply = try JSONSerialization.data(withJSONObject: ["images": [encoded]])
        let (filled, id) = try plan.applying(reply, to: document, selection: selection)
        #expect(filled.layers.first == document.layers.first)
        #expect(filled.layers.last?.id == id)
        let reopened = try CompositionArchive.composition(fromZip: CompositionArchive.zipped(filled))
        let alpha = try #require(reopened[id]?.mask.flatMap { Bitmap.pixels(of: $0.image.cgImage) })
        #expect(alpha.bytes[(8 * alpha.width + 8) * 4 + 3] == 255)
        #expect(alpha.bytes[(48 * alpha.width + 8) * 4 + 3] == 0)
        #expect(throws: GenerativeEdit.Failure.stale) { try plan.applying(reply, to: filled, selection: selection) }
        #expect(throws: GenerativeEdit.Failure.stale) { try plan.applying(reply, to: document, selection: nil) }
        #expect(throws: GenerativeEdit.Failure.response) { try plan.applying(Data(), to: document, selection: selection) }
    }

    @Test func generatedExpansionRespectsTheAnchor() throws {
        let document = Composition.blank(size: CGSize(width: 24, height: 12), fill: .white)
        let plan = try GenerativeEdit(document, selection: nil, width: 49, height: 32, anchor: CGPoint(x: 1, y: 0))
        let body = try plan.request(prompt: "Forest")
        let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let encoded = try #require(payload["mask"] as? String)
        let reply = try JSONSerialization.data(withJSONObject: ["images": [encoded]])
        let (grown, id) = try plan.applying(reply, to: document, selection: nil)
        #expect(grown.size == CGSize(width: 49, height: 32))
        #expect(grown.layers.first?.id == id)
        #expect(grown.layers.last?.transform.position == CGPoint(x: 37, y: 6))
        let alpha = try #require(grown[id]?.mask.flatMap { Bitmap.pixels(of: $0.image.cgImage) })
        #expect(alpha.bytes[(8 * 49 + 24) * 4 + 3] == 255)
        #expect(alpha.bytes[(8 * 49 + 25) * 4 + 3] == 0)
        #expect(alpha.bytes[(12 * 49 + 25) * 4 + 3] == 255)
    }

    @Test func generationOnlyAcceptsLocalHosts() {
        #expect(GenerationClient.endpoint("studio.local")?.absoluteString == "http://studio.local:7860/sdapi/v1/img2img")
        #expect(GenerationClient.endpoint("localhost") != nil)
        #expect(GenerationClient.endpoint("example.com") == nil)
        #expect(GenerationClient.endpoint("example.com/#a.local") == nil)
        #expect(GenerationClient.endpoint("localhost@other.local") == nil)
    }

    @Test func actionReplaysCharacterChangesWithoutCopyingWords() throws {
        var document = Composition.blank(size: CGSize(width: 240, height: 120), fill: .white)
        func typeLayer(_ text: TextContent) -> Layer {
            var layer = Layer(name: "Type", image: LayerImage(TextRenderer.render(text)), canvasSize: document.size)
            layer.text = text
            return layer
        }
        var source = TextContent(string: "H2O", fontSize: 24, color: .black)
        let before = typeLayer(source)
        source.tracking = 0.025
        source.restyle(NSRange(location: 1, length: 1)) {
            $0.fontName = "Georgia"
            $0.setScript("sub")
        }
        var after = typeLayer(source)
        after.id = before.id
        var action = RecordedAction()
        action.record(from: before, to: after)
        var target = TextContent(string: "A🎨BC", fontSize: 32, color: .white)
        target.restyle(NSRange(location: 1, length: 2)) { $0.isItalic = true }
        let type = typeLayer(target)
        document.layers.append(type)
        document.recordedAction = action
        var restored = try CompositionArchive.composition(fromZip: CompositionArchive.zipped(document))
        restored.playAction(on: type.id, batch: false)
        let result = try #require(restored[type.id]?.text)
        #expect(result.string == target.string)
        #expect(result.fontSize == 32 && result.color == .white)
        #expect(result.tracking == source.tracking)
        let style = result.style(in: NSRange(location: 1, length: 2))
        #expect(style.fontName == "Georgia" && style.isItalic == true)
        #expect(style.baselineShift == -0.2 && style.sizeScale == 0.65)
        #expect(result.style(in: NSRange(location: 3, length: 1)).isPlain)
    }

    @Test func recordedCustomTipTravelsWithTheAction() throws {
        let size = CGSize(width: 64, height: 64)
        let stamp = Bitmap.render(size: CGSize(width: 128, height: 128)) { context in
            context.setFillColor(RGBAColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 128, height: 32))
        }
        let settings = BrushSettings(size: 32, tip: .custom, customTip: UUID())
        var stroke = Stroke(points: [StrokePoint(location: CGPoint(x: 32, y: 32))], settings: settings, kind: .paint)
        stroke.embeddedTip = LayerImage(stamp)
        var action = RecordedAction()
        action.record(try #require(RecordedStroke([stroke], canvas: size)))
        var document = Composition.blank(size: size)
        let expected = Painter.paint(stroke, onto: document.layers[0].image.cgImage)
        document.recordedAction = action
        var copy = try CompositionArchive.composition(fromZip: CompositionArchive.zipped(document))
        copy.playAction(on: copy.layers[0].id, batch: false)
        let actual = copy.layers[0].image.cgImage
        #expect(TestImages.pixel(actual, x: 32, y: 32).alpha == 0)
        #expect(TestImages.pixel(actual, x: 32, y: 19).alpha == TestImages.pixel(expected, x: 32, y: 19).alpha)
        #expect(TestImages.pixel(actual, x: 32, y: 19).alpha > 0)
    }

    @Test func replayFillAndGradientOnDifferentCanvasSizes() throws {
        let size = CGSize(width: 20, height: 20)
        var action = RecordedAction()
        action.record(.bucket(CGPoint(x: 1, y: 1), tolerance: 0, .black, nil), canvas: size, selection: nil)
        let rect = Selection(shape: .rectangle(CGRect(x: 5, y: 0, width: 10, height: 20)))
        action.record(.fill(.white, nil), canvas: size, selection: rect)
        action.record(.gradient(.fading(.white), .zero, CGPoint(x: 20, y: 0), opacity: 1, target: .mask),
                      canvas: size, selection: nil)
        var document = Composition.blank(size: CGSize(width: 40, height: 20), fill: .white)
        document.layers[0].mask = .revealingAll(size: document.size)
        document.recordedAction = action
        var copy = try CompositionArchive.composition(fromZip: CompositionArchive.zipped(document))
        copy.playAction(on: copy.layers[0].id, batch: false)
        let layer = copy.layers[0]
        #expect(TestImages.pixel(layer.image.cgImage, x: 8, y: 8).red == 0)
        #expect(TestImages.pixel(layer.image.cgImage, x: 22, y: 8).red == 255)
        let mask = try #require(layer.mask?.image.cgImage)
        #expect(TestImages.pixel(mask, x: 2, y: 8).alpha < 40)
        #expect(TestImages.pixel(mask, x: 37, y: 8).alpha > 215)
    }

    @Test func recordedBrushClipsToSelectionAndReplaysOnMasks() throws {
        let size = CGSize(width: 32, height: 16)
        var document = Composition.blank(size: size, fill: .white)
        let id = document.layers[0].id
        document.layers[0].mask = .revealingAll(size: size)
        let coverage = (0..<512).map { UInt8($0 % 32 < 16 ? 255 : 0) }
        let mask = try #require(SelectionMask(bytes: coverage, width: 32, height: 16))
        let points = [StrokePoint(location: CGPoint(x: 1, y: 8)), StrokePoint(location: CGPoint(x: 31, y: 8))]
        var stroke = Stroke(points: points, settings: BrushSettings(size: 6), kind: .paint, clip: Selection(shape: .mask(mask)))
        var action = RecordedAction()
        action.record(try #require(RecordedStroke([stroke], canvas: size)))
        stroke.clip?.isInverted = true
        action.record(try #require(RecordedStroke([stroke], canvas: size, target: .mask, hides: true)))
        document.recordedAction = action
        var copy = try CompositionArchive.composition(fromZip: CompositionArchive.zipped(document))
        copy.playAction(on: id, batch: false)
        let layer = copy.layers[0]
        #expect(TestImages.pixel(layer.image.cgImage, x: 8, y: 8).red == 0)
        #expect(TestImages.pixel(layer.image.cgImage, x: 24, y: 8).red == 255)
        let savedMask = try #require(layer.mask?.image.cgImage)
        #expect(TestImages.pixel(savedMask, x: 8, y: 8).alpha == 255)
        #expect(TestImages.pixel(savedMask, x: 24, y: 8).alpha == 0)
    }

    @Test func actionKeepsRelativeMovesAndStylesAcrossSaves() throws {
        var document = Composition.blank(size: CGSize(width: 24, height: 12), fill: .white)
        let layer = document.layers[0]
        var edited = layer
        edited.opacity = 0.5
        edited.transform.position.x += 3
        edited.transform.scaleX = -1
        edited.filters = [LayerFilter(kind: .motionBlur)]
        edited.blendMode = .multiply
        var action = RecordedAction()
        action.record(from: layer, to: edited)
        document.recordedAction = action
        var reopened = try CompositionArchive.composition(fromZip: CompositionArchive.zipped(document))
        reopened.playAction(on: layer.id, batch: false)
        let played = reopened.layers[0]
        #expect(played.transform == edited.transform)
        #expect(played.blendMode == .multiply)
        #expect(played.opacity == 0.5)
        #expect(played.filters.first?.kind == .motionBlur)
        #expect(played.filters.first?.id != edited.filters.first?.id)
        let png = try action.png(from: layer.image.pngData())
        #expect(try ImageCodec.decode(png).width == 24)
    }

    @Test func rawSourceStaysWithItsRenderedLayer() throws {
        var document = Composition.blank(size: CGSize(width: 6, height: 5), fill: .white)
        let source = LayerImage.RawSource(data: Data([1, 2, 3, 4]), exposure: 0.5, temperature: 4200)
        document.layers[0].image = LayerImage(document.layers[0].image.cgImage, rawSource: source)
        let reopened = try CompositionArchive.composition(fromZip: CompositionArchive.zipped(document))
        #expect(reopened.layers[0].image.rawSource == source)
    }

    private func sample() -> Composition {
        let size = CGSize(width: 8, height: 4)
        var text = Layer(
            name: "Title", image: LayerImage(TextRenderer.render(TextContent(string: "Hi", fontSize: 12, color: .black))),
            text: TextContent(string: "Hi", fontSize: 12, color: .black),
            transform: LayerTransform(position: CGPoint(x: 3, y: 2), scaleX: -1, scaleY: 1.5, rotation: 0.25)
        )
        text.opacity = 0.4
        text.blendMode = .screen
        text.isLocked = true
        var hidden = Layer(name: "Hidden", image: LayerImage(TestImages.halves()), canvasSize: size)
        hidden.isVisible = false
        return Composition(size: size, layers: [
            Layer(name: "Background", image: LayerImage(TestImages.halves()), canvasSize: size), text, hidden,
        ])
    }

    @Test func webArchiveRoundTrip() throws {
        let original = sample()
        let file = try EaselDocument(composition: original).written(as: .zip, existing: nil)
        let opened = try EaselDocument.composition(from: file, contentType: .zip)
        #expect(opened.layers.map(\.name) == original.layers.map(\.name))
        #expect(opened.layers[1].text == original.layers[1].text)
        #expect(opened.layers[1].isLocked)
        #expect(!opened.layers[2].isVisible)
    }

    @Test func packageKeepsEveryLayerAndItsSettings() throws {
        let original = sample()
        let wrapper = try CompositionArchive.fileWrapper(for: original)
        #expect(wrapper.fileWrappers?["Manifest.json"] != nil)
        #expect(wrapper.fileWrappers?["QuickLook"]?.fileWrappers?["Thumbnail.png"] != nil)

        // Through the disk, as a document would go.
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).easel")
        try wrapper.write(to: url, originalContentsURL: nil)
        defer { try? FileManager.default.removeItem(at: url) }
        let read = try CompositionArchive.composition(from: FileWrapper(url: url))

        #expect(read.size == original.size)
        #expect(read.layers.map(\.id) == original.layers.map(\.id))
        #expect(read.layers.map(\.name) == original.layers.map(\.name))
        #expect(read.layers[1].text == original.layers[1].text)
        #expect(read.layers[1].transform == original.layers[1].transform)
        #expect(read.layers[1].opacity == 0.4)
        #expect(read.layers[1].blendMode == .screen)
        #expect(read.layers[1].isLocked)
        #expect(!read.layers[2].isVisible)
        #expect(TestImages.isRed(read.layers[0].image.cgImage, x: 1, y: 1))
        #expect(TestImages.isBlue(read.layers[0].image.cgImage, x: 6, y: 1))
    }

    /// What a Photoshop file had that Easel does not use goes into the
    /// Easel copy with it, still tied to the pixels it describes.
    @Test func whatPhotoshopKeptIsSavedWithTheDocument() throws {
        var composition = sample()
        let layer = composition.layers[0]
        var extras = PhotoshopExtras(
            blocks: [.init(key: "TySh", data: Data([1, 2, 3])), .init(key: "lclr", data: Data([4]))],
            blendingRanges: Data([5, 6]), maskParameters: Data([7]),
            source: .init(image: layer.image.id, mask: nil, transform: layer.transform, filters: [])
        )
        extras.layerID = 12
        composition.layers[0].photoshop = extras
        composition.layers[2].photoshop = PhotoshopExtras(
            blocks: [.init(key: "TySh", data: Data([8]))],
            source: .init(image: UUID(), mask: nil, transform: composition.layers[2].transform, filters: [])
        )
        composition.photoshop = PhotoshopDocumentExtras(
            resources: [.init(id: 1036, name: [65], data: Data([9, 9]))], blocks: [.init(key: "Txt2", data: Data([10]))],
            colorProfile: Data([11, 12]), losses: [.depth]
        )

        let read = try CompositionArchive.composition(from: try CompositionArchive.fileWrapper(for: composition))
        let kept = try #require(read.layers[0].photoshop)
        #expect(kept.blocks(for: read.layers[0]).map(\.key) == ["TySh", "lclr"])
        #expect(kept.blendingRanges == Data([5, 6]) && kept.maskParameters == Data([7]) && kept.layerID == 12)
        // A layer changed since its file was read stays changed.
        #expect(read.layers[2].photoshop?.blocks(for: read.layers[2]).isEmpty == true)
        #expect(read.layers[1].photoshop == nil)
        #expect(read.photoshop?.resources == composition.photoshop?.resources)
        #expect(read.photoshop?.blocks == composition.photoshop?.blocks)
        #expect(read.photoshop?.colorProfile == Data([11, 12]))
        #expect(read.photoshop?.losses.isEmpty == true)
        #expect(read.writeBackLosses.isEmpty)
    }

    @Test func layersSharingPixelsAreWrittenOnce() throws {
        var composition = sample()
        composition.duplicate(composition.layers[0].id)
        let wrapper = try CompositionArchive.fileWrapper(for: composition)
        let files = wrapper.fileWrappers?["Layers"]?.fileWrappers ?? [:]
        #expect(files.count == composition.layers.count - 1)
    }

    @Test func photoEditBlobLeavesTheOriginalOut() throws {
        let photo = LayerImage(TestImages.halves())
        let size = photo.size
        let composition = Composition(size: size, layers: [
            Layer(name: "Photo", image: photo, canvasSize: size),
            Layer(name: "Ink", image: LayerImage(TestImages.solid(.black, width: 8, height: 4)), canvasSize: size),
        ])
        let withOriginal = try CompositionArchive.data(for: composition, original: photo)
        let withoutOriginal = try CompositionArchive.data(for: composition, original: nil)
        #expect(withOriginal.count < withoutOriginal.count)

        // Read back over the original the library hands over again.
        let original = LayerImage(TestImages.halves())
        let read = try CompositionArchive.composition(from: withOriginal, original: original)
        #expect(read.layers.count == 2)
        #expect(read.layers[0].image === original)
        #expect(read.layers[1].name == "Ink")
    }

    @Test func photoEditBlobNeedsItsOriginal() throws {
        let photo = LayerImage(TestImages.halves())
        let composition = Composition(size: photo.size, layers: [Layer(name: "Photo", image: photo, canvasSize: photo.size)])
        let data = try CompositionArchive.data(for: composition, original: photo)
        #expect(throws: (any Error).self) { try CompositionArchive.composition(from: data, original: nil) }
    }

    @Test func picturesDecodeUpright() throws {
        let data = try ImageCodec.encode(TestImages.halves(), as: .png)
        let image = try ImageCodec.decode(data)
        #expect(image.width == 8 && image.height == 4)
        #expect(TestImages.isRed(image, x: 1, y: 1))
    }

    @Test func opaqueFormatsGetAWhiteBackground() throws {
        let data = try ImageCodec.encode(TestImages.solid(.clear), as: .jpeg)
        let image = try ImageCodec.decode(data)
        #expect(TestImages.pixel(image, x: 2, y: 2).red > 240)
    }
}

@Suite("Photo edits")
struct PhotoEditPayloadTests {
    @Test func smallEditsTravelInline() throws {
        let archive = Data(repeating: 7, count: 1000)
        let data = try PhotoEditPayload.encode(archive)
        #expect(data.count < 2000)
        #expect(PhotoEditPayload.isAvailable(data))
        #expect(PhotoEditPayload.decode(data) == archive)
    }

    @Test func largeEditsStayUnderWhatPhotosAccepts() throws {
        let archive = Data(repeating: 7, count: PhotoEditPayload.inlineLimit + 1)
        let data = try PhotoEditPayload.encode(archive)
        // Photos raises an exception for adjustment data over 2 MiB.
        #expect(data.count < 2 * 1024 * 1024)
        #expect(PhotoEditPayload.decode(data) == archive)
    }

    @Test func somethingElsesDataIsNotOurs() {
        #expect(!PhotoEditPayload.isAvailable(Data("not ours".utf8)))
        #expect(PhotoEditPayload.decode(Data()) == nil)
    }
}

@Suite("Photo edit clean-up")
struct PhotoEditCleanupTests {
    @Test func discardingRemovesTheKeptCopy() throws {
        let archive = Data(repeating: 9, count: PhotoEditPayload.inlineLimit + 10)
        let data = try PhotoEditPayload.encode(archive)
        #expect(PhotoEditPayload.isAvailable(data))
        PhotoEditPayload.discard(data)
        #expect(!PhotoEditPayload.isAvailable(data))
    }

    @Test func discardingInlineDataIsHarmless() throws {
        let data = try PhotoEditPayload.encode(Data([1, 2, 3]))
        PhotoEditPayload.discard(data)
        PhotoEditPayload.discard(nil)
        #expect(PhotoEditPayload.decode(data) == Data([1, 2, 3]))
    }
}
