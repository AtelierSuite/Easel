#if os(macOS)
import AppKit
import Foundation
import Testing
import UniformTypeIdentifiers
@testable import Easel
@testable import Paintbrush

@MainActor
@Suite("Mac ImageDocument")
struct MacDocumentTests {
    private func sampleComposition() -> Composition {
        let size = CGSize(width: 24, height: 16)
        let back = Layer(name: "Background", image: LayerImage(TestImages.solid(.white, width: 24, height: 16)), canvasSize: size)
        var top = Layer(name: "Accent", image: LayerImage(TestImages.halves(width: 24, height: 16)), canvasSize: size)
        top.opacity = 0.75
        return Composition(size: size, layers: [back, top])
    }

    @Test func readsAndWritesEaselPackages() throws {
        let document = ImageDocument()
        let original = sampleComposition()
        document.composition = original

        let wrapper = try EaselDocument(composition: original).written(as: .easelImage, existing: nil)
        #expect(wrapper.isDirectory)

        let reopened = ImageDocument()
        try reopened.read(from: wrapper, ofType: UTType.easelImage.identifier)
        #expect(reopened.composition.size == original.size)
        #expect(reopened.composition.layers.map(\.name) == ["Background", "Accent"])
        #expect(reopened.composition.layers[1].opacity == 0.75)
    }

    @Test func exportsAreNamedWithoutTheExtension() {
        let document = ImageDocument()
        document.fileURL = URL(filePath: "/tmp/Photo.png")
        #expect(document.withoutExtension("Photo.png") == "Photo")
        #expect(document.withoutExtension("Photo") == "Photo")
        #expect(document.exportName == "Photo")
    }

    @Test func readsAndWritesPhotoshopDocuments() throws {
        let document = ImageDocument()
        document.composition = sampleComposition()

        let wrapper = try EaselDocument(composition: document.composition).written(as: .photoshopImage, existing: nil)
        let reopened = ImageDocument()
        try reopened.read(from: wrapper, ofType: UTType.photoshopImage.identifier)
        #expect(reopened.composition.size == document.composition.size)
        #expect(reopened.composition.layers.count == 2)
    }

    @Test func writesAsynchronouslyOffTheMainActor() async throws {
        let document = ImageDocument()
        let original = sampleComposition()
        document.composition = original

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Async.easel")

        #expect(document.canAsynchronouslyWrite(to: url, ofType: UTType.easelImage.identifier, for: .saveOperation))

        nonisolated(unsafe) let doc = document
        try await Task.detached {
            try doc.write(to: url, ofType: UTType.easelImage.identifier, for: .saveOperation, originalContentsURL: nil)
        }.value

        let wrapper = try FileWrapper(url: url, options: .immediate)
        let reopened = ImageDocument()
        try reopened.read(from: wrapper, ofType: UTType.easelImage.identifier)
        #expect(reopened.composition.size == original.size)
        #expect(reopened.composition.layers.map(\.name) == ["Background", "Accent"])
    }

    @Test func revertingRestoresSavedCompositionAndNotifiesListener() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("Revert.easel")

        let document = ImageDocument()
        let saved = sampleComposition()
        document.composition = saved
        try document.write(to: url, ofType: UTType.easelImage.identifier, for: .saveOperation, originalContentsURL: nil)
        let wrapper = try FileWrapper(url: url, options: .immediate)
        try document.read(from: wrapper, ofType: UTType.easelImage.identifier)
        let loaded = document.composition

        var replaced: [Composition] = []
        document.compositionReplaced = { replaced.append($0) }

        var edited = loaded
        edited.layers[0].name = "Edited"
        document.publish(edited)
        #expect(document.isDocumentEdited)
        #expect(replaced.isEmpty)

        document.publish(loaded)
        #expect(!document.isDocumentEdited)

        document.publish(edited)
        try document.revert(toContentsOf: url, ofType: UTType.easelImage.identifier)
        #expect(document.composition.layers[0].name == "Background")
        #expect(replaced.count == 1)
    }

    @Test func writableTypesFilterPixelmatorUnlessOpenedFromPixelmator() throws {
        let document = ImageDocument()
        document.fileType = UTType.easelImage.identifier
        let types = document.writableTypes(for: .saveAsOperation)
        #expect(types.contains(UTType.easelImage.identifier))
        #expect(!types.contains(UTType.pixelmatorProImage.identifier))
        #expect(!types.contains(UTType.pixelmatorProPackage.identifier))
        #expect(document.fileNameExtension(forType: UTType.easelImage.identifier, saveOperation: .saveAsOperation) == "easel")

        let red = PXDPixels.bgra(0, 0, 255, width: 4, height: 4)
        let pxdWrapper = try PXDBuilder(canvas: (4, 4), layers: [
            .init(identifier: "RED", index: 0, type: 1, name: "Red", position: CGPoint(x: 2, y: 2),
                  size: CGSize(width: 4, height: 4), pixels: red),
        ], zipped: true).build()
        let pxdDoc = ImageDocument()
        pxdDoc.fileType = UTType.pixelmatorProImage.identifier
        try pxdDoc.read(from: pxdWrapper, ofType: UTType.pixelmatorProImage.identifier)
        let pxdTypes = pxdDoc.writableTypes(for: .saveOperation)
        #expect(pxdTypes.contains(UTType.pixelmatorProImage.identifier))
        #expect(!pxdTypes.contains(UTType.pixelmatorProPackage.identifier))
    }
}
#endif
