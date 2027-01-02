import CoreGraphics
import CoreImage
import CoreTransferable
import ImageIO
import Paintbrush
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Brings pictures in from Photos, Files, drag and drop and the clipboard.
enum ImageImport {
    typealias Item = (image: CGImage, name: String)

    static func load(_ items: [PhotosPickerItem]) async -> (images: [Item], failed: Bool) {
        let result = await loadLayers(items)
        return (result.images.map { ($0.image.cgImage, $0.name) }, result.failed)
    }

    static func load(_ urls: [URL]) async -> (images: [Item], failed: Bool) {
        let result = await loadLayers(urls)
        return (result.images.map { ($0.image.cgImage, $0.name) }, result.failed)
    }

    static func loadLayers(_ items: [PhotosPickerItem]) async -> (images: [(image: LayerImage, name: String)], failed: Bool) {
        var images: [(LayerImage, String)] = []
        var failed = false
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self) else {
                failed = true
                continue
            }
            let decoded = await decodeLayer(data, raw: item.supportedContentTypes.contains { $0.conforms(to: .rawImage) })
            if let decoded {
                images.append((decoded, String(localized: "Layer.DefaultName.Photo")))
            } else {
                failed = true
            }
        }
        return (images, failed)
    }

    /// Files picked in the document picker, which lie outside the sandbox
    /// until they are asked for.
    static func loadLayers(_ urls: [URL]) async -> (images: [(image: LayerImage, name: String)], failed: Bool) {
        var layers: [(LayerImage, String)] = []
        for url in urls {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let image = await Task.detached(priority: .userInitiated) { () -> LayerImage? in
                guard let data = try? Data(contentsOf: url) else { return nil }
                return await decodeLayer(data, raw: UTType(filenameExtension: url.pathExtension)?.conforms(to: .rawImage) == true)
            }.value
            if let image { layers.append((image, url.deletingPathExtension().lastPathComponent)) }
        }
        return (layers, layers.count != urls.count)
    }

    nonisolated static func develop(_ source: LayerImage.RawSource) -> LayerImage? {
        if source.usesBayerDNG == true { return try? BayerDNG.develop(source) }
        return developCameraRaw(source) ?? (try? BayerDNG.develop(source))
    }

    nonisolated private static func developCameraRaw(_ source: LayerImage.RawSource) -> LayerImage? {
        guard let raw = CIRAWFilter(imageData: source.data, identifierHint: nil) else { return nil }
        let size = raw.nativeSize
        guard size.width > 0, size.height > 0 else { return nil }
        raw.scaleFactor = Float(Bitmap.fittingScale(size))
        var settings = source
        settings.asShotTemperature = raw.neutralTemperature
        raw.exposure = min(5, max(-5, source.exposure))
        if let temperature = source.temperature { raw.neutralTemperature = min(50000, max(2000, temperature)) }
        guard let output = raw.outputImage, Bitmap.fits(output.extent.size),
              let image = ImageProcessing.context.createCGImage(output, from: output.extent) else { return nil }
        settings.temperature = raw.neutralTemperature
        return LayerImage(image, rawSource: settings)
    }

    static func loadLayers(_ dropped: [DroppedImage]) async -> (images: [(image: LayerImage, name: String)], failed: Bool) {
        var images: [(LayerImage, String)] = []
        for item in dropped {
            if let image = await decodeLayer(item.data, raw: item.raw) {
                images.append((image, String(localized: "Layer.DefaultName.Image")))
            }
        }
        return (images, images.count != dropped.count)
    }

    @concurrent
    private static func decodeLayer(_ data: Data, raw: Bool) async -> LayerImage? {
        let type = CGImageSourceCreateWithData(data as CFData, nil).flatMap(CGImageSourceGetType)
        if raw || type.flatMap({ UTType($0 as String) })?.conforms(to: .rawImage) == true {
            if let developed = develop(.init(data: data)) { return developed }
        } else if data.starts(with: [73, 73, 42, 0]) || data.starts(with: [77, 77, 0, 42]),
                  let developed = try? BayerDNG.develop(.init(data: data)) {
            return developed
        }
        return (try? ImageCodec.decode(data)).map { LayerImage($0) }
    }

    enum PasteboardPayload: @unchecked Sendable {
        case data(Data)
        case image(CGImage)
    }

    @MainActor
    static func pasteboardPayload() -> PasteboardPayload? {
        #if os(iOS)
        let pasteboard = UIPasteboard.general
        for type in [UTType.png, .heic, .jpeg, .tiff, .image] {
            if let data = pasteboard.data(forPasteboardType: type.identifier) {
                return .data(data)
            }
        }
        if let image = pasteboard.image?.cgImage {
            return .image(image)
        }
        #else
        let pasteboard = NSPasteboard.general
        for type in [UTType.png, .heic, .jpeg, .tiff, .image] {
            if let data = pasteboard.data(forType: NSPasteboard.PasteboardType(type.identifier)) {
                return .data(data)
            }
        }
        if let image = NSImage(pasteboard: pasteboard)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return .image(image)
        }
        #endif
        return nil
    }

    nonisolated static func decodePasteboard(_ payload: PasteboardPayload) -> Item? {
        let name = String(localized: "Layer.DefaultName.Pasted")
        switch payload {
        case .data(let data):
            guard let image = try? ImageCodec.decode(data) else { return nil }
            return (image, name)
        case .image(let image):
            return (ImageCodec.normalized(image), name)
        }
    }

    /// The picture on the clipboard, if there is one.
    @MainActor
    static func pasteboardImage() -> Item? {
        pasteboardPayload().flatMap(decodePasteboard)
    }

    /// Where a copied layer lay, and on how large a canvas.
    struct Placement: Sendable {
        var center: CGPoint
        var canvasSize: CGSize
    }

    @MainActor private static var copiedPlacement: (changeCount: Int, placement: Placement)?

    @MainActor private static var pasteboardChangeCount: Int {
        #if os(iOS)
        UIPasteboard.general.changeCount
        #else
        NSPasteboard.general.changeCount
        #endif
    }

    /// Where the picture on the clipboard was copied from, if it is still
    /// the layer last copied here.
    @MainActor
    static func pasteboardPlacement() -> Placement? {
        guard let copiedPlacement, copiedPlacement.changeCount == pasteboardChangeCount else { return nil }
        return copiedPlacement.placement
    }

    #if os(macOS)
    /// The files on the clipboard, if it holds any.
    @MainActor
    static func pasteboardFiles() -> [URL]? {
        let urls = NSPasteboard.general.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]
        return urls?.isEmpty == false ? urls : nil
    }

    static func isPicture(_ url: URL) -> Bool {
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: url.pathExtension)
        return type?.conforms(to: .image) == true
    }
    #endif

    @MainActor
    static func copyToPasteboard(_ data: Data, placement: Placement? = nil) {
        defer { copiedPlacement = placement.map { (pasteboardChangeCount, $0) } }
        #if os(iOS)
        UIPasteboard.general.setData(data, forPasteboardType: UTType.png.identifier)
        #else
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(data, forType: .png)
        #endif
    }

    @MainActor
    static func copyToPasteboard(_ image: CGImage) {
        guard let data = try? ImageCodec.encode(image, as: .png) else { return }
        copyToPasteboard(data)
    }
}

/// A picture dropped onto the canvas from another app.
struct DroppedImage: Transferable {
    let data: Data
    var raw = false

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .rawImage) { DroppedImage(data: $0, raw: true) }
        DataRepresentation(importedContentType: .image) { DroppedImage(data: $0) }
    }
}

extension View {
    /// Adds the pictures picked from Files or dropped on the view as layers.
    func importsPictures(into state: EditorState) -> some View {
        modifier(PictureImporter(state: state))
    }
}

private struct PictureImporter: ViewModifier {
    @Bindable var state: EditorState

    func body(content: Content) -> some View {
        content
            .fileImporter(
                isPresented: $state.isImportingFiles, allowedContentTypes: [.image], allowsMultipleSelection: true
            ) { result in
                guard case .success(let urls) = result else { return }
                Task { add(await ImageImport.loadLayers(urls)) }
            }
            .dropDestination(for: DroppedImage.self) { items, _ in
                Task { add(await ImageImport.loadLayers(items)) }
                return true
            }
    }

    private func add(_ loaded: (images: [(image: LayerImage, name: String)], failed: Bool)) {
        state.addSourceLayers(loaded.images)
        if loaded.failed { state.errorMessage = String(localized: "Error.ImportFailed") }
    }
}
