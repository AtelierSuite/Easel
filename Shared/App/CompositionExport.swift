import CoreTransferable
import Paintbrush
import Photos
import SwiftUI
import UniformTypeIdentifiers

/// Wraps a composition so it can be handed to `ShareLink`, written only
/// once a destination is picked.
struct CompositionExport: Transferable, Sendable {
    enum Format: String, CaseIterable, Identifiable, Sendable {
        case png, jpeg, heic, tiff, webp, psd, psb, svg, pdf, easel, assets

        var id: String { rawValue }

        var contentType: UTType {
            switch self {
            case .png: return .png
            case .jpeg: return .jpeg
            case .heic: return .heic
            case .tiff: return .tiff
            case .webp: return .webP
            case .psd: return .photoshopImage
            case .psb: return .photoshopLargeImage
            case .svg: return .svg
            case .pdf: return .pdf
            case .assets: return .zip
            case .easel: return .easelImage
            }
        }

        var pathExtension: String {
            switch self {
            case .png: return "png"
            case .jpeg: return "jpg"
            case .heic: return "heic"
            case .tiff: return "tiff"
            case .webp: return "webp"
            case .psd: return "psd"
            case .psb: return "psb"
            case .svg: return "svg"
            case .pdf: return "pdf"
            case .assets: return "zip"
            case .easel: return "easel"
            }
        }

        var label: LocalizedStringKey {
            switch self {
            case .png: return "Export.PNG"
            case .jpeg: return "Export.JPEG"
            case .heic: return "Export.HEIC"
            case .tiff: return "Export.TIFF"
            case .webp: return "Export.WebP"
            case .psd: return "Export.PSD"
            case .psb: return "Export.PSB"
            case .svg: return "Export.SVG"
            case .pdf: return "Export.PDF"
            case .assets: return "Export.Assets"
            case .easel: return "Export.Easel"
            }
        }
    }

    var composition: Composition
    var name: String
    var format: Format

    static var transferRepresentation: some TransferRepresentation {
        imageRepresentations
        documentRepresentations
    }

    @TransferRepresentationBuilder<CompositionExport>
    private static var imageRepresentations: some TransferRepresentation<CompositionExport> {
        representation(for: .png)
        representation(for: .jpeg)
        representation(for: .heic)
        representation(for: .tiff)
        representation(for: .webp)
    }

    @TransferRepresentationBuilder<CompositionExport>
    private static var documentRepresentations: some TransferRepresentation<CompositionExport> {
        representation(for: .psd)
        representation(for: .psb)
        representation(for: .svg)
        representation(for: .pdf)
        representation(for: .easel)
        representation(for: .assets)
    }

    private static func representation(for format: Format) -> some TransferRepresentation<CompositionExport> {
        FileRepresentation(exportedContentType: format.contentType) { export in
            SentTransferredFile(try export.write())
        }
        .suggestedFileName { "\($0.name).\(format.pathExtension)" }
        .exportingCondition { $0.format == format }
    }

    private func write() throws -> URL {
        // A per-export folder keeps concurrent shares from colliding on name.
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "Share-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: "\(sanitizedName).\(format.pathExtension)")
        try write(to: url)
        return url
    }

    /// Writes the composition in this format to `url`, replacing what is there.
    func write(to url: URL) throws {
        if format == .assets {
            try composition.assetArchive().write(to: url, options: .atomic)
        } else if format == .easel {
            try CompositionArchive.fileWrapper(for: composition).write(to: url, options: .atomic, originalContentsURL: nil)
        } else if format == .psd {
            try PSDWriter.data(for: composition).write(to: url, options: .atomic)
        } else if format == .psb {
            try PSDWriter.data(for: composition, large: true).write(to: url, options: .atomic)
        } else if format == .svg {
            try SVGWriter.data(for: composition).write(to: url, options: .atomic)
        } else if format == .pdf {
            try PDFWriter.data(for: composition).write(to: url, options: .atomic)
        } else {
            try ImageCodec.encode(CompositionRenderer.render(composition), as: format.contentType)
                .write(to: url, options: .atomic)
        }
    }

    /// The name, safe to use as a file's.
    var sanitizedName: String {
        Self.sanitizedFilename(name)
    }

    static func sanitizedFilename(_ raw: String) -> String {
        let cleaned = raw.components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<>"))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? String(localized: "Export.DefaultName") : cleaned
    }

    /// Adds the flattened picture to the photo library as a new photo.
    @concurrent
    static func saveToPhotos(_ composition: Composition) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw PhotoLibraryError.accessDenied }
        let data = try ImageCodec.encode(CompositionRenderer.render(composition), as: .heic)
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
        }
    }
}

/// The flattened picture as PNG image data, for sharing straight to Messages,
/// Mail, Copy and the like as a picture rather than a file. Rendered only
/// once a destination is picked.
struct ImageShare: Transferable, Sendable {
    var composition: Composition
    var name: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { share in
            try ImageCodec.encode(CompositionRenderer.render(share.composition), as: .png)
        }
        .suggestedFileName { share in
            "\(CompositionExport.sanitizedFilename(share.name)).png"
        }
    }
}

struct PictureDragItem: Transferable, Sendable {
    var composition: Composition
    var name: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .png) { item in
            let folder = FileManager.default.temporaryDirectory
                .appending(path: "Drag-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: "\(CompositionExport.sanitizedFilename(item.name)).png")
            try ImageCodec.encode(CompositionRenderer.render(item.composition), as: .png)
                .write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
        .suggestedFileName { "\(CompositionExport.sanitizedFilename($0.name)).png" }
        DataRepresentation(exportedContentType: .png) { item in
            try ImageCodec.encode(CompositionRenderer.render(item.composition), as: .png)
        }
        .suggestedFileName { "\(CompositionExport.sanitizedFilename($0.name)).png" }
    }
}

struct LayerExport: Transferable, Sendable {
    var layer: Layer

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .png) { export in
            let folder = FileManager.default.temporaryDirectory
                .appending(path: "Drag-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: "\(CompositionExport.sanitizedFilename(export.layer.name)).png")
            try ImageCodec.encode(export.layer.renderedImage, as: .png)
                .write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
        .suggestedFileName { "\(CompositionExport.sanitizedFilename($0.layer.name)).png" }
        DataRepresentation(exportedContentType: .png) { export in
            try ImageCodec.encode(export.layer.renderedImage, as: .png)
        }
        .suggestedFileName { "\(CompositionExport.sanitizedFilename($0.layer.name)).png" }
    }
}

enum PhotoLibraryError: LocalizedError {
    case accessDenied
    case assetUnavailable

    var errorDescription: String? {
        switch self {
        case .accessDenied: return String(localized: "Error.PhotosAccessDenied")
        case .assetUnavailable: return String(localized: "Error.PhotoUnavailable")
        }
    }
}
