import UniformTypeIdentifiers
import CoreGraphics
import Foundation
import Testing
@testable import Easel
@testable import Paintbrush

@Suite("Saving and opening")
struct ArchiveTests {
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
