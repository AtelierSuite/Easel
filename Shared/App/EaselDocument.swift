import ImageIO
import Paintbrush
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let illustratorArtwork = UTType("com.adobe.illustrator.ai-image") ?? UTType(importedAs: "com.adobe.illustrator.ai-image")
    /// Easel's own layered document, declared in Info.plist.
    static let easelImage = UTType(exportedAs: "com.tsubuzaki.Easel.image", conformingTo: .package)
    /// Photoshop documents, declared by the system.
    static let photoshopImage = UTType("com.adobe.photoshop-image") ?? UTType(importedAs: "com.adobe.photoshop-image")
    /// Large Photoshop documents (`.psb`), declared by the system.
    static let photoshopLargeImage = UTType("com.adobe.photoshop-large-image")
        ?? UTType(importedAs: "com.adobe.photoshop-large-image")
    /// Pixelmator Pro documents saved as a single ZIP file, declared in Info.plist.
    static let pixelmatorProImage = UTType(importedAs: "com.pixelmatorteam.pixelmator.document.binary")
    /// Pixelmator Pro documents saved as a package folder, declared in Info.plist.
    static let pixelmatorProPackage = UTType(importedAs: "com.pixelmatorteam.pixelmator.document.package")
}

/// The app's document: a layered composition, kept as an `.easel` package,
/// or a plain picture file edited where it lies — which keeps its format
/// and so is flattened when it is saved.
struct EaselDocument: FileDocument {
    /// Every type Easel opens it can also write back. Photoshop and
    /// Pixelmator Pro files are edited where they lie, written back into
    /// themselves, unless their reader found something that would be lost;
    /// then they are saved as an Easel copy before they are edited, as is
    /// a picture too large to be read whole.
    static let readableContentTypes: [UTType] = [
        .easelImage, .pdf, .illustratorArtwork, .zip, .png, .jpeg, .heic, .tiff, .webP, .gif,
        .photoshopImage, .photoshopLargeImage, .pixelmatorProImage, .pixelmatorProPackage,
    ]
    static let writableContentTypes: [UTType] = [
        .easelImage, .zip, .png, .jpeg, .heic, .tiff, .webP, .gif,
        .photoshopImage, .photoshopLargeImage, .pixelmatorProImage, .pixelmatorProPackage,
    ]

    var composition: Composition

    init() {
        composition = .blank()
    }

    init(composition: Composition) {
        self.composition = composition
    }

    init(configuration: ReadConfiguration) throws {
        composition = try Self.composition(from: configuration.file, contentType: configuration.contentType)
    }

    static func composition(from file: FileWrapper, contentType: UTType) throws -> Composition {
        if contentType.conforms(to: .pdf) || contentType.conforms(to: .illustratorArtwork) {
            guard let data = file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
            return try PDFImport.composition(from: data)
        }
        // Earlier builds saved Easel packages over Pixelmator files, keeping
        // their names; those open as the Easel images they now are.
        if contentType.conforms(to: .zip), !isPixelmator(contentType) {
            guard let data = file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
            return try CompositionArchive.composition(fromZip: data)
        }
        if isPixelmator(contentType), !(file.isDirectory && file.fileWrappers?[PXDFormat.databaseName] == nil) {
            return try PXDReader.composition(from: file)
        } else if file.isDirectory {
            return try CompositionArchive.composition(from: file)
        } else if contentType.conforms(to: .photoshopImage) || contentType.conforms(to: .photoshopLargeImage) {
            guard let data = file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
            return try PSDReader.composition(from: data)
        } else {
            guard let data = file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
            var composition = Composition(image: try ImageCodec.decode(data), name: String(localized: "Layer.DefaultName.Background"))
            if ImageCodec.isReadSmaller(data) { composition.writeBackLosses = [.resolution] }
            return composition
        }
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try written(as: configuration.contentType, existing: configuration.existingFile)
    }

    /// The document as a file of this type, given the file it is saved over.
    func written(as contentType: UTType, existing: FileWrapper?) throws -> FileWrapper {
        if contentType.conforms(to: .pdf) || contentType.conforms(to: .illustratorArtwork) {
            guard let existing else { throw CocoaError(.fileWriteUnknown) }
            return existing
        }
        // A file that would lose something is left exactly as it was until
        // it has been saved as a copy.
        if composition.needsCopyBeforeEditing, let existing,
           Self.isLayeredDocument(contentType) || Self.isPicture(existing, of: contentType) {
            return existing
        }
        if contentType.conforms(to: .zip), !Self.isPixelmator(contentType) {
            return FileWrapper(regularFileWithContents: try CompositionArchive.zipped(composition))
        }
        if contentType.conforms(to: .photoshopLargeImage) {
            return FileWrapper(regularFileWithContents: try PSDWriter.data(for: composition, large: true))
        }
        if contentType.conforms(to: .photoshopImage) {
            return FileWrapper(regularFileWithContents: try PSDWriter.data(for: composition))
        }
        if Self.isPixelmator(contentType) {
            return try pixelmatorFileWrapper(existing: existing)
        }
        // Only a picture format named outright is flattened; anything else,
        // including a type the system has not resolved yet, keeps the layers.
        guard let type = Self.pictureType(for: contentType) else {
            return try CompositionArchive.fileWrapper(for: composition)
        }
        let image = CompositionRenderer.render(composition)
        // Where and when the picture was taken stay with it.
        let metadata = existing?.regularFileContents.flatMap(ImageCodec.metadata(of:))
        return FileWrapper(regularFileWithContents: try ImageCodec.encode(image, as: type, metadata: metadata))
    }

    /// A Pixelmator Pro document is written by patching the file it was read
    /// from, so there has to be one.
    private func pixelmatorFileWrapper(existing: FileWrapper?) throws -> FileWrapper {
        guard let existing else { throw CocoaError(.fileWriteUnsupportedScheme) }
        // An Easel package an earlier build saved under the Pixelmator name
        // stays one.
        if existing.isDirectory, existing.fileWrappers?[PXDFormat.databaseName] == nil {
            return try CompositionArchive.fileWrapper(for: composition)
        }
        return try PXDWriter.fileWrapper(for: composition, original: existing)
    }

    static func isPixelmator(_ contentType: UTType) -> Bool {
        contentType.conforms(to: .pixelmatorProImage) || contentType.conforms(to: .pixelmatorProPackage)
    }

    /// Photoshop and Pixelmator Pro documents, which Easel writes back into
    /// rather than replaces.
    static func isLayeredDocument(_ contentType: UTType) -> Bool {
        contentType.conforms(to: .zip) || isPixelmator(contentType) || contentType.conforms(to: .photoshopImage)
            || contentType.conforms(to: .photoshopLargeImage)
    }

    /// Whether the file is a picture of the type being written.
    private static func isPicture(_ file: FileWrapper, of contentType: UTType) -> Bool {
        guard let type = pictureType(for: contentType), let data = file.regularFileContents,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let held = CGImageSourceGetType(source) else { return false }
        return UTType(held as String)?.conforms(to: type) ?? false
    }

    private static func pictureType(for contentType: UTType) -> UTType? {
        [UTType.png, .heic, .jpeg, .tiff, .webP, .gif].first { contentType.conforms(to: $0) }
    }
}
