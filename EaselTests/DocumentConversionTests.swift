import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Easel
@testable import Paintbrush

@Suite("Keep Layers")
struct DocumentConversionTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func picturesAreReplaced() async throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let picture = folder.appending(path: "Photo.png")
        try ImageCodec.encode(TestImages.solid(.white, width: 4, height: 4), as: .png).write(to: picture)
        let easel = try await DocumentConversion.convert(fileAt: picture, composition: .blank())
        #expect(easel.lastPathComponent == "Photo.easel")
        #expect(FileManager.default.fileExists(atPath: easel.path))
        #expect(!FileManager.default.fileExists(atPath: picture.path))
        // The package took the picture's place, and nothing else was left.
        var isFolder: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: easel.path, isDirectory: &isFolder) && isFolder.boolValue)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["Photo.easel"])
    }

    /// Photoshop and Pixelmator Pro files are never converted where they
    /// lie; they are saved as an Easel copy before they are edited only when
    /// writing them back would lose something.
    @Test func layeredDocumentsRequireACopyOnlyWhenTheyWouldLoseSomething() {
        let composition = Composition.blank()
        var lossy = composition
        lossy.writeBackLosses = [.layers]
        for name in ["Poster.psb", "Layers.PSD", "Sketch.pxd"] {
            let url = URL(filePath: "/tmp/\(name)")
            #expect(!DocumentConversion.requiresCopy(url, composition: composition))
            #expect(DocumentConversion.requiresCopy(url, composition: lossy))
            #expect(!DocumentConversion.canConvert(url))
        }
        #expect(!DocumentConversion.requiresCopy(URL(filePath: "/tmp/Painting.easel"), composition: lossy))
    }

    /// A picture too large for a canvas is read smaller, so it is never
    /// written back over the file it came from.
    @Test func oversizePicturesAreLeftAsTheyWere() throws {
        let size = CGSize(width: Bitmap.maximumDimension + 8, height: 2)
        let source = try #require(CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                            bytesPerRow: 0, space: Bitmap.colorSpace, bitmapInfo: Bitmap.bitmapInfo))
        source.setFillColor(RGBAColor.white.cgColor)
        source.fill(CGRect(origin: .zero, size: size))
        let panorama = try ImageCodec.encode(#require(source.makeImage()), as: .png)
        let file = FileWrapper(regularFileWithContents: panorama)
        let document = EaselDocument(composition: try EaselDocument.composition(from: file, contentType: .png))
        #expect(Int(document.composition.size.width) == Bitmap.maximumDimension)
        #expect(document.composition.writeBackLosses == [.resolution])
        #expect(DocumentConversion.requiresCopy(URL(filePath: "/tmp/Panorama.png"), composition: document.composition))
        #expect(try document.written(as: .png, existing: file).regularFileContents == panorama)
        // Written anywhere else, it is the picture as Easel shows it.
        let other = try #require(try document.written(as: .jpeg, existing: file).regularFileContents)
        #expect(try ImageCodec.decode(other).width == Bitmap.maximumDimension)

        let small = try ImageCodec.encode(TestImages.solid(.white), as: .png)
        let read = try EaselDocument.composition(from: FileWrapper(regularFileWithContents: small), contentType: .png)
        #expect(read.writeBackLosses.isEmpty)
    }

    /// Only the first frame or page is read, so the file is left whole.
    @Test(arguments: [UTType.gif, .tiff]) func picturesWithSeveralFramesAreLeftAsTheyWere(type: UTType) throws {
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, 3, nil))
        for color in [RGBAColor.white, .black, .white] { CGImageDestinationAddImage(destination, TestImages.solid(color), nil) }
        #expect(CGImageDestinationFinalize(destination))
        let file = FileWrapper(regularFileWithContents: data as Data)
        var document = EaselDocument(composition: try EaselDocument.composition(from: file, contentType: type))
        #expect(document.composition.writeBackLosses == [.frames])
        document.composition.layers[0].opacity = 0.5
        let saved = try #require(try document.written(as: type, existing: file).regularFileContents)
        let source = try #require(CGImageSourceCreateWithData(saved as CFData, nil))
        #expect(CGImageSourceGetCount(source) == 3)

        let single = try ImageCodec.encode(TestImages.solid(.white), as: type)
        let read = try EaselDocument.composition(from: FileWrapper(regularFileWithContents: single), contentType: type)
        #expect(read.writeBackLosses.isEmpty)
    }

    @Test func picturesSavedInPlaceKeepTheirMetadata() throws {
        let taken: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2024:05:06 07:08:09"],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 35.5, kCGImagePropertyGPSLatitudeRef: "N"],
        ]
        let photo = try ImageCodec.encode(TestImages.solid(.white, width: 4, height: 4), as: .jpeg, metadata: taken)
        let document = EaselDocument(composition: try EaselDocument.composition(
            from: FileWrapper(regularFileWithContents: photo), contentType: .jpeg
        ))
        let saved = try #require(try document.written(
            as: .jpeg, existing: FileWrapper(regularFileWithContents: photo)
        ).regularFileContents)
        let kept = try #require(ImageCodec.metadata(of: saved))
        let exif = kept[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let gps = kept[kCGImagePropertyGPSDictionary] as? [CFString: Any]
        #expect(exif?[kCGImagePropertyExifDateTimeOriginal] as? String == "2024:05:06 07:08:09")
        #expect(gps?[kCGImagePropertyGPSLatitude] as? Double == 35.5)
    }

    /// Asking for a copy says what writing back would lose, each in words.
    @Test func everyLossIsDescribed() {
        let labels = WriteBackLoss.allCases.map(\.label)
        #expect(Set(labels).count == labels.count)
        #expect(labels.allSatisfy { !$0.isEmpty && !$0.hasPrefix("WriteBackLoss.") })
    }
}
