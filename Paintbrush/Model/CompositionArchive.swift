import CoreGraphics
import Foundation

/// How a composition is kept on disk: a package holding a manifest and one
/// PNG per layer, plus a thumbnail for the file browser.
///
/// The same records, flattened into one blob, travel with a photo edited in
/// place so its layers come back the next time it is opened.
package enum CompositionArchive {
    package static let manifestName = "Manifest.json"
    package static let layersFolderName = "Layers"
    package static let thumbnailFolderName = "QuickLook"
    package static let thumbnailName = "Thumbnail.png"
    package static let currentVersion = 1
    /// Stands in for a layer file when the layer is the photo it was opened
    /// from, which the Photos library keeps already.
    package static let originalImageMarker = "@original"

    package enum Failure: LocalizedError {
        case missingManifest
        case newerVersion
        case missingLayer(String)

        package var errorDescription: String? {
            switch self {
            case .missingManifest, .missingLayer: return String(localized: "Error.DocumentDamaged")
            case .newerVersion: return String(localized: "Error.DocumentTooNew")
            }
        }
    }

    package struct Manifest: Codable {
        package var version: Int
        package var width: Double
        package var height: Double
        package var layers: [LayerRecord]
        package var groups: [LayerGroup]?
        /// Groups' masks, which the groups' own records leave out.
        package var groupMasks: [GroupMaskRecord]?
        package var guides: [Guide]?
        package var swatches: [RGBAColor]?
        package var patterns: [PatternRecord]?
        package var layerComps: [LayerComp]?
        package var recordedAction: RecordedAction?
        package var savedFilters: [LayerFilter]?
        package var channels: [SavedChannel]?
        package var artboards: [Artboard]?
        package var slices: [Artboard]?
        package var sourceFile: String?
        package var resolution: Double?
        /// What the Photoshop file it came from had beyond its layers, kept
        /// as a file of its own.
        package var photoshopFile: String?
    }

    /// What a layer's Photoshop file had that Easel does not use, and the
    /// pixels and mask it was true of when it was saved, which are new
    /// images once read again.
    private struct KeptPhotoshop: Codable {
        var extras: PhotoshopExtras
        var image: UUID
        var mask: UUID?
    }

    package struct GroupMaskRecord: Codable {
        package var groupID: UUID
        package var file: String
        package var precisionFile: String?
        package var transform: LayerTransform
        package var isEnabled: Bool
    }

    package struct PatternRecord: Codable {
        package var id: UUID
        package var name: String
        package var file: String
    }

    package struct LayerRecord: Codable {
        package var id: UUID
        package var name: String
        package var file: String
        package var rawFile: String?
        package var precisionFile: String?
        package var text: TextContent?
        package var vector: VectorContent?
        package var filters: [LayerFilter]?
        package var effects: [LayerEffect]?
        package var adjustment: LayerFilter?
        /// A smart object's contents, kept as a file of their own.
        package var smartFile: String?
        /// How a smart object's contents are bent.
        package var smartWarp: SmartObjectWarp?
        /// A linked file a Photoshop smart object is waiting for.
        package var missingLink: SmartObjectLink?
        package var maskFile: String?
        package var maskPrecisionFile: String?
        package var maskEnabled: Bool?
        /// The filter mask's pixels, and whether it is on.
        package var filterMaskFile: String?
        package var filterMaskEnabled: Bool?
        package var transform: LayerTransform
        package var opacity: Double
        /// Absent when full.
        package var fillOpacity: Double?
        package var blendMode: LayerBlendMode
        package var isClipped: Bool?
        package var isVisible: Bool
        package var isLocked: Bool
        package var groupID: UUID?
        /// Whether the layer is still the plain fill a new document starts
        /// with; absent when it is not.
        package var isBlank: Bool?
        /// The layer's identifier in the Pixelmator Pro document it came from.
        package var pixelmatorID: String?
        /// What its Photoshop file had that Easel does not use, kept as a
        /// file of its own.
        package var photoshopFile: String?
    }

    // MARK: - Package

    package static func fileWrapper(for composition: Composition, prefix: String = "") throws -> FileWrapper {
        var files: [String: FileWrapper] = [:]
        let manifest = try manifest(for: composition, original: nil, prefix: prefix) { name, data in
            files[name] = FileWrapper(regularFileWithContents: data)
        }
        let layers = FileWrapper(directoryWithFileWrappers: files)
        layers.preferredFilename = layersFolderName

        let thumbnail = CompositionRenderer.thumbnail(composition, maxPixelSize: 512)
        let quickLook = FileWrapper(directoryWithFileWrappers: [
            thumbnailName: FileWrapper(regularFileWithContents: try ImageCodec.encode(thumbnail, as: .png)),
        ])
        quickLook.preferredFilename = thumbnailFolderName

        return FileWrapper(directoryWithFileWrappers: [
            manifestName: FileWrapper(regularFileWithContents: try encoder.encode(manifest)),
            layersFolderName: layers,
            thumbnailFolderName: quickLook,
        ])
    }

    package static func composition(from wrapper: FileWrapper) throws -> Composition {
        guard wrapper.isDirectory, let manifest = wrapper.fileWrappers?[manifestName],
              manifest.isRegularFile, let data = manifest.regularFileContents,
              wrapper.fileWrappers?[layersFolderName]?.isDirectory != false else { throw Failure.missingManifest }
        let files = wrapper.fileWrappers?[layersFolderName]?.fileWrappers ?? [:]
        return try composition(from: try JSONDecoder().decode(Manifest.self, from: data), original: nil) { name in
            files[name]?.isRegularFile == true ? files[name]?.regularFileContents : nil
        }
    }

    // MARK: - Single blob

    private struct Blob: Codable {
        var manifest: Manifest
        var files: [String: Data]
    }

    /// The composition as one piece of data. A layer showing `original`
    /// untouched is recorded as a reference to it rather than copied.
    package static func data(for composition: Composition, original: LayerImage?) throws -> Data {
        var files: [String: Data] = [:]
        let manifest = try manifest(for: composition, original: original) { files[$0] = $1 }
        return try PropertyListEncoder.binary.encode(Blob(manifest: manifest, files: files))
    }

    /// Reads back `data(for:original:)`, with `original` standing in for the
    /// layers that referred to it.
    package static func composition(from data: Data, original: LayerImage?) throws -> Composition {
        let blob = try PropertyListDecoder().decode(Blob.self, from: data)
        return try composition(from: blob.manifest, original: original) { blob.files[$0] }
    }

    // MARK: - Shared

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    private static func manifest(
        for composition: Composition, original: LayerImage?, prefix: String = "", write: (String, Data) throws -> Void
    ) throws -> Manifest {
        func writeMask(_ image: LayerImage, file: String) throws -> String? {
            try write(file, try image.pngData())
            guard let precision = image.precision else { return nil }
            let samples = file + ".plist"
            try write(samples, try PropertyListEncoder.binary.encode(precision))
            return samples
        }
        var written: [ObjectIdentifier: String] = [:]
        var rawFiles: [String: String] = [:]
        var precisionFiles: [String: String] = [:]
        var records: [LayerRecord] = []
        for layer in composition.layers {
            let file: String
            if let original, layer.image === original {
                file = originalImageMarker
            } else if let existing = written[ObjectIdentifier(layer.image)] {
                // Duplicated layers share their pixels until one is painted on.
                file = existing
            } else {
                file = prefix + "\(layer.id.uuidString).png"
                try write(file, try layer.image.pngData())
                written[ObjectIdentifier(layer.image)] = file
            }
            var smartFile: String?
            if let smart = layer.smartObject {
                let name = prefix + "\(layer.id.uuidString)-contents.plist"
                try write(name, try data(for: smart.contents, original: nil))
                smartFile = name
            }
            var maskFile: String?
            var maskPrecisionFile: String?
            if let mask = layer.mask {
                let name = prefix + "\(layer.id.uuidString)-mask.png"
                maskPrecisionFile = try writeMask(mask.image, file: name)
                maskFile = name
            }
            var filterMaskFile: String?
            if let mask = layer.filterMask {
                let name = prefix + "\(layer.id.uuidString)-filtermask.png"
                try write(name, try mask.image.pngData())
                filterMaskFile = name
            }
            var photoshopFile: String?
            if let extras = layer.photoshop {
                let name = prefix + "\(layer.id.uuidString)-photoshop.plist"
                let kept = KeptPhotoshop(extras: extras, image: layer.image.id, mask: layer.mask?.image.id)
                try write(name, try PropertyListEncoder.binary.encode(kept))
                photoshopFile = name
            }
            if let source = layer.image.rawSource, file != originalImageMarker, rawFiles[file] == nil {
                let name = prefix + "\(layer.id.uuidString)-raw.plist"
                try write(name, try PropertyListEncoder.binary.encode(source))
                rawFiles[file] = name
            }
            if let precision = layer.image.precision, file != originalImageMarker, precisionFiles[file] == nil {
                let name = prefix + "\(layer.id.uuidString)-samples.plist"
                try write(name, try PropertyListEncoder.binary.encode(precision))
                precisionFiles[file] = name
            }
            records.append(LayerRecord(
                id: layer.id, name: layer.name, file: file, rawFile: rawFiles[file], precisionFile: precisionFiles[file], text: layer.text, vector: layer.vector,
                filters: layer.filters.isEmpty ? nil : layer.filters,
                effects: layer.effects.isEmpty ? nil : layer.effects,
                adjustment: layer.adjustment,
                smartFile: smartFile, smartWarp: layer.smartObject?.warp, missingLink: layer.missingLink,
                maskFile: maskFile, maskPrecisionFile: maskPrecisionFile, maskEnabled: layer.mask.map(\.isEnabled),
                filterMaskFile: filterMaskFile, filterMaskEnabled: layer.filterMask.map(\.isEnabled), transform: layer.transform,
                opacity: layer.opacity, fillOpacity: layer.fillOpacity < 1 ? layer.fillOpacity : nil,
                blendMode: layer.blendMode, isClipped: layer.isClipped ? true : nil,
                isVisible: layer.isVisible, isLocked: layer.isLocked,
                groupID: layer.groupID,
                isBlank: layer.image.isBlank ? true : nil,
                pixelmatorID: layer.pixelmator.flatMap { $0.isPreview ? nil : $0.identifier },
                photoshopFile: photoshopFile
            ))
        }
        var groupMasks: [GroupMaskRecord] = []
        for group in composition.groups {
            guard let mask = group.mask else { continue }
            let file = prefix + "group-\(group.id.uuidString)-mask.png"
            let samples = try writeMask(mask.image, file: file)
            groupMasks.append(GroupMaskRecord(groupID: group.id, file: file, precisionFile: samples,
                                              transform: mask.transform, isEnabled: mask.isEnabled))
        }
        var patterns: [PatternRecord] = []
        for pattern in composition.patterns {
            let file = prefix + "pattern-\(pattern.id.uuidString).png"
            try write(file, try pattern.image.pngData())
            patterns.append(PatternRecord(id: pattern.id, name: pattern.name, file: file))
        }
        var sourceFile: String?
        if let source = composition.sourcePhotoshop {
            let name = prefix + (source.prefix(6).last == 2 ? "Original.psb" : "Original.psd")
            try write(name, source)
            sourceFile = name
        }
        var photoshopFile: String?
        if let extras = composition.photoshop {
            photoshopFile = prefix + "photoshop.plist"
            try write(prefix + "photoshop.plist", try PropertyListEncoder.binary.encode(extras))
        }
        return Manifest(
            version: currentVersion, width: composition.size.width, height: composition.size.height, layers: records,
            groups: composition.groups.isEmpty ? nil : composition.groups,
            groupMasks: groupMasks.isEmpty ? nil : groupMasks,
            guides: composition.guides.isEmpty ? nil : composition.guides,
            swatches: composition.swatches.isEmpty ? nil : composition.swatches,
            patterns: patterns.isEmpty ? nil : patterns,
            layerComps: composition.layerComps.isEmpty ? nil : composition.layerComps,
            recordedAction: composition.recordedAction,
            savedFilters: composition.savedFilters.isEmpty ? nil : composition.savedFilters,
            channels: composition.channels.isEmpty ? nil : composition.channels,
            artboards: composition.artboards.isEmpty ? nil : composition.artboards,
            slices: composition.slices.isEmpty ? nil : composition.slices,
            sourceFile: sourceFile,
            resolution: composition.resolution,
            photoshopFile: photoshopFile
        )
    }

    private static func composition(
        from manifest: Manifest, original: LayerImage?, read: (String) -> Data?
    ) throws -> Composition {
        guard manifest.version <= currentVersion else { throw Failure.newerVersion }
        guard Bitmap.fits(CGSize(width: manifest.width, height: manifest.height)) else { throw Failure.missingManifest }
        func readMask(_ maskFile: String, samples: String?) throws -> LayerImage {
            guard let data = read(maskFile) else { throw Failure.missingLayer(maskFile) }
            let pixels = try ImageCodec.decode(data)
            var precision: PrecisionRaster?
            if let file = samples {
                guard let bytes = read(file) else { throw Failure.missingLayer(file) }
                let samples = try PropertyListDecoder().decode(PrecisionRaster.self, from: bytes)
                guard samples.mode == 1, samples.planes.count == 1, samples.matches(width: pixels.width, height: pixels.height)
                else { throw Failure.missingLayer(file) }
                precision = samples
            }
            return LayerImage(pixels, encoded: data, precision: precision)
        }
        var images: [String: LayerImage] = [:]
        if let original { images[originalImageMarker] = original }
        let layers = try manifest.layers.map { record in
            let image: LayerImage
            if let loaded = images[record.file] {
                image = loaded
            } else {
                guard let data = read(record.file) else { throw Failure.missingLayer(record.file) }
                // Kept with its PNG, so saving again does not encode it again.
                var source: LayerImage.RawSource?
                if let file = record.rawFile {
                    guard let bytes = read(file) else { throw Failure.missingLayer(file) }
                    source = try PropertyListDecoder().decode(LayerImage.RawSource.self, from: bytes)
                }
                let pixels = try ImageCodec.decode(data)
                var precision: PrecisionRaster?
                if let file = record.precisionFile {
                    guard let bytes = read(file) else { throw Failure.missingLayer(file) }
                    let samples = try PropertyListDecoder().decode(PrecisionRaster.self, from: bytes)
                    guard samples.matches(width: pixels.width, height: pixels.height) else { throw Failure.missingLayer(file) }
                    precision = samples
                }
                image = LayerImage(pixels, isBlank: record.isBlank ?? false, encoded: data, rawSource: source, precision: precision)
                images[record.file] = image
            }
            var mask: LayerMask?
            if let maskFile = record.maskFile {
                let image = try readMask(maskFile, samples: record.maskPrecisionFile)
                mask = LayerMask(image: image, isEnabled: record.maskEnabled ?? true)
            }
            var layer = Layer(
                id: record.id, name: record.name, image: image, text: record.text, vector: record.vector,
                filters: record.filters ?? [], mask: mask, transform: record.transform,
                opacity: record.opacity, blendMode: record.blendMode, isVisible: record.isVisible,
                isLocked: record.isLocked
            )
            layer.groupID = record.groupID
            layer.isClipped = record.isClipped ?? false
            layer.fillOpacity = record.fillOpacity ?? 1
            layer.effects = record.effects ?? []
            layer.adjustment = record.adjustment
            layer.missingLink = record.missingLink
            layer.pixelmator = record.pixelmatorID.map { PixelmatorSource(identifier: $0) }
            if let kept = record.photoshopFile.flatMap(read).flatMap({ try? PropertyListDecoder().decode(KeptPhotoshop.self, from: $0) }) {
                // Still true of the layer if it was when it was saved.
                var extras = kept.extras
                if extras.source?.image == kept.image { extras.source?.image = image.id }
                if let mask, extras.source?.mask == kept.mask { extras.source?.mask = mask.image.id }
                if extras.smartObject?.value.image == kept.image { extras.smartObject?.value.image = image.id }
                layer.photoshop = extras
            }
            if let file = record.filterMaskFile {
                guard let data = read(file) else { throw Failure.missingLayer(file) }
                layer.filterMask = LayerMask(
                    image: LayerImage(try ImageCodec.decode(data), encoded: data), isEnabled: record.filterMaskEnabled ?? true
                )
            }
            if let smartFile = record.smartFile {
                guard let data = read(smartFile) else { throw Failure.missingLayer(smartFile) }
                layer.smartObject = SmartObject(contents: try composition(from: data, original: nil), warp: record.smartWarp)
            }
            return layer
        }
        var groups = manifest.groups ?? []
        for record in manifest.groupMasks ?? [] {
            guard let index = groups.firstIndex(where: { $0.id == record.groupID }) else { continue }
            groups[index].mask = GroupMask(
                image: try readMask(record.file, samples: record.precisionFile), transform: record.transform,
                isEnabled: record.isEnabled
            )
        }
        var composition = Composition(
            size: CGSize(width: manifest.width, height: manifest.height), layers: layers, groups: groups
        )
        composition.guides = manifest.guides ?? []
        composition.swatches = manifest.swatches ?? []
        composition.layerComps = manifest.layerComps ?? []
        if let file = manifest.sourceFile {
            guard let source = read(file), source.starts(with: "8BPS".utf8) else { throw Failure.missingLayer(file) }
            composition.sourcePhotoshop = source
        }
        composition.recordedAction = manifest.recordedAction
        composition.savedFilters = manifest.savedFilters ?? []
        composition.channels = manifest.channels ?? []
        guard composition.channels.allSatisfy({ $0.samples.count == Int(composition.size.width) * Int(composition.size.height)
            && [nil, $0.samples.count * 2, $0.samples.count * 4].contains($0.photoshopSamples?.count)
            && ($0.displayInfo?.count ?? 13) == 13 && ($0.displayInfo?.last ?? 0) <= 2 }),
              Set(composition.channels.map(\.id)).count == composition.channels.count else { throw CocoaError(.fileReadCorruptFile) }
        composition.artboards = manifest.artboards ?? []
        composition.slices = manifest.slices ?? []
        guard composition.slices.count <= 256, Set(composition.slices.map(\.id)).count == composition.slices.count,
              composition.slices.allSatisfy({ !$0.rect.isEmpty && composition.canvasRect.contains($0.rect) })
        else { throw CocoaError(.fileReadCorruptFile) }
        composition.resolution = manifest.resolution
        composition.photoshop = manifest.photoshopFile.flatMap(read).flatMap {
            try? PropertyListDecoder().decode(PhotoshopDocumentExtras.self, from: $0)
        }
        composition.patterns = try (manifest.patterns ?? []).map { record in
            guard let data = read(record.file) else { throw Failure.missingLayer(record.file) }
            return PatternSwatch(id: record.id, name: record.name, image: LayerImage(try ImageCodec.decode(data), encoded: data))
        }
        composition.normalizeGroups()
        return composition
    }
}

private extension PropertyListEncoder {
    static var binary: PropertyListEncoder {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return encoder
    }
}

extension CompositionArchive {
    /// A tree of files from a zip's entries.
    package static func folder(fromZip data: Data) throws -> FileWrapper {
        let entries = try ZipArchive.entries(in: data)
        final class Node {
            var files: [String: Data] = [:]
            var folders: [String: Node] = [:]
            func wrapper() -> FileWrapper {
                var children: [String: FileWrapper] = [:]
                for (name, data) in files { children[name] = FileWrapper(regularFileWithContents: data) }
                for (name, node) in folders { children[name] = node.wrapper() }
                return FileWrapper(directoryWithFileWrappers: children)
            }
        }
        let root = Node()
        for (path, contents) in entries {
            var parts = path.split(separator: "/").map(String.init)
            guard let file = parts.popLast(), !file.isEmpty, !path.hasSuffix("/") else { continue }
            if parts.first == "__MACOSX" || file == ".DS_Store" { continue }
            guard parts.count < 64, (parts + [file]).allSatisfy({ $0 != "." && $0 != ".." && !$0.contains("\0") }) else {
                throw Failure.missingManifest
            }
            var node = root
            for part in parts {
                if node.folders[part] == nil { node.folders[part] = Node() }
                node = node.folders[part]!
            }
            node.files[file] = contents
        }
        return root.wrapper()
    }

    package static func composition(fromZip data: Data) throws -> Composition {
        let wrapper = try folder(fromZip: data)
        let root = wrapper.fileWrappers?.count == 1 && wrapper.fileWrappers?[CompositionArchive.manifestName] == nil
            ? wrapper.fileWrappers!.values.first! : wrapper
        return try CompositionArchive.composition(from: root)
    }

    package static func zipped(_ composition: Composition, updating: Bool = false) throws -> Data {
        // Commit the new manifest only after its files exist beside the previous generation.
        let wrapper = try fileWrapper(for: composition, prefix: updating ? "web-\(UUID().uuidString)-" : "")
        var entries: [ZipArchive.Entry] = []
        func add(_ node: FileWrapper, path: String) {
            if node.isDirectory, let children = node.fileWrappers {
                for (name, child) in children.sorted(by: { $0.key < $1.key }) { add(child, path: path.isEmpty ? name : "\(path)/\(name)") }
            } else if let contents = node.regularFileContents {
                entries.append(ZipArchive.Entry(name: path, contents: contents, deflate: !path.hasSuffix(".png")))
            }
        }
        add(wrapper, path: "")
        return ZipArchive.archive(entries)
    }
}
