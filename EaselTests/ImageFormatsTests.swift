import CoreGraphics
import Foundation
import ImageIO
import Paintbrush
import Testing
import UniformTypeIdentifiers
@testable import Easel

struct ImageFormatsTests {
    @Test func documentTypesIncludeTIFFWebPGIFAndPSB() {
        for type in [UTType.tiff, .webP, .gif, .photoshopLargeImage] {
            #expect(EaselDocument.readableContentTypes.contains { type.conforms(to: $0) })
            #expect(EaselDocument.writableContentTypes.contains { type.conforms(to: $0) })
        }
    }

    @Test func tiffExportAndReadPreservesPixelsAndAlpha() throws {
        let composition = sampleComposition()
        let url = temporaryFile("sample.tiff")
        defer { try? FileManager.default.removeItem(at: url) }

        try CompositionExport(composition: composition, name: "sample", format: .tiff).write(to: url)
        let data = try Data(contentsOf: url)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let detected = try #require(CGImageSourceGetType(source) as String?)
        #expect(UTType(detected)?.conforms(to: .tiff) == true)

        let reopened = try EaselDocument.composition(from: FileWrapper(regularFileWithContents: data), contentType: .tiff)
        #expect(reopened.size == CGSize(width: 4, height: 4))
        let rendered = CompositionRenderer.render(reopened)
        let topLeft = pixel(of: rendered, x: 0, y: 0)
        let bottomRight = pixel(of: rendered, x: 3, y: 3)
        #expect(topLeft.r > 240 && topLeft.g < 15 && topLeft.b < 15 && topLeft.a > 240)
        #expect(bottomRight.a < 15)
    }

    @Test func heicSavedInPlaceKeepsItsTransparency() throws {
        let image = Bitmap.render(size: CGSize(width: 64, height: 64)) { context in
            context.setFillColor(RGBAColor(red: 1, green: 0, blue: 0, alpha: 1).cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 32, height: 64))
        }
        let original = FileWrapper(regularFileWithContents: try ImageCodec.encode(image, as: .heic))
        let opened = EaselDocument(composition: try EaselDocument.composition(from: original, contentType: .heic))
        let saved = try opened.written(as: .heic, existing: original)
        let rendered = CompositionRenderer.render(try EaselDocument.composition(from: saved, contentType: .heic))
        let left = pixel(of: rendered, x: 8, y: 32)
        #expect(left.r > 230 && left.g < 30 && left.a > 250)
        #expect(pixel(of: rendered, x: 56, y: 32).a < 5)
    }

    @Test func webPExportAndReadPreservesPixelsOrientationAndAlpha() throws {
        let composition = sampleComposition()
        let url = temporaryFile("sample.webp")
        defer { try? FileManager.default.removeItem(at: url) }

        try CompositionExport(composition: composition, name: "sample", format: .webp).write(to: url)
        let data = try Data(contentsOf: url)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let detected = try #require(CGImageSourceGetType(source) as String?)
        #expect(UTType(detected)?.conforms(to: .webP) == true)

        let reopened = try EaselDocument.composition(from: FileWrapper(regularFileWithContents: data), contentType: .webP)
        #expect(reopened.size == CGSize(width: 4, height: 4))
        let rendered = CompositionRenderer.render(reopened)
        let topLeft = pixel(of: rendered, x: 0, y: 0)
        let topRight = pixel(of: rendered, x: 3, y: 0)
        let bottomLeft = pixel(of: rendered, x: 0, y: 3)
        let bottomRight = pixel(of: rendered, x: 3, y: 3)
        #expect(topLeft.r > 240 && topLeft.g < 15 && topLeft.b < 15 && topLeft.a > 240)
        #expect(topRight.g > 240 && topRight.r < 15 && topRight.b < 15 && topRight.a > 240)
        #expect(bottomLeft.b > 240 && bottomLeft.r < 15 && bottomLeft.g < 15 && bottomLeft.a > 240)
        #expect(bottomRight.a < 15)
    }

    @Test func gifReadThroughEaselDocument() throws {
        let composition = sampleComposition()
        let gifData = try ImageCodec.encode(CompositionRenderer.render(composition), as: .gif)
        let source = try #require(CGImageSourceCreateWithData(gifData as CFData, nil))
        let detected = try #require(CGImageSourceGetType(source) as String?)
        #expect(UTType(detected)?.conforms(to: .gif) == true)

        let reopened = try EaselDocument.composition(from: FileWrapper(regularFileWithContents: gifData), contentType: .gif)
        #expect(reopened.size == CGSize(width: 4, height: 4))
        let rendered = CompositionRenderer.render(reopened)
        let topLeft = pixel(of: rendered, x: 0, y: 0)
        #expect(topLeft.r > 200 && topLeft.g < 40 && topLeft.b < 40)
    }

    @Test func psbExportAndReadPreservesLayersAndVersion2Header() throws {
        let base = Bitmap.render(size: CGSize(width: 8, height: 8)) { context in
            context.setFillColor(RGBAColor(red: 1, green: 0, blue: 0, alpha: 1).cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let top = Bitmap.render(size: CGSize(width: 8, height: 8)) { context in
            context.setFillColor(RGBAColor(red: 0, green: 0, blue: 1, alpha: 1).cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 8))
        }
        var composition = Composition(image: base, name: "Base")
        composition.layers.append(Layer(name: "Overlay", image: LayerImage(top), canvasSize: composition.size))

        let url = temporaryFile("sample.psb")
        defer { try? FileManager.default.removeItem(at: url) }

        try CompositionExport(composition: composition, name: "sample", format: .psb).write(to: url)
        let data = try Data(contentsOf: url)
        #expect(data.prefix(4) == Data("8BPS".utf8))
        #expect(data[4] == 0 && data[5] == 2)

        let reopened = try EaselDocument.composition(
            from: FileWrapper(regularFileWithContents: data), contentType: .photoshopLargeImage
        )
        #expect(reopened.size == CGSize(width: 8, height: 8))
        #expect(reopened.layers.count == 2)
        #expect(reopened.layers.map(\.name) == ["Base", "Overlay"])
    }

    private func sampleComposition() -> Composition {
        let image = Bitmap.render(size: CGSize(width: 4, height: 4)) { context in
            context.setFillColor(RGBAColor(red: 1, green: 0, blue: 0, alpha: 1).cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
            context.setFillColor(RGBAColor(red: 0, green: 1, blue: 0, alpha: 1).cgColor)
            context.fill(CGRect(x: 2, y: 0, width: 2, height: 2))
            context.setFillColor(RGBAColor(red: 0, green: 0, blue: 1, alpha: 1).cgColor)
            context.fill(CGRect(x: 0, y: 2, width: 2, height: 2))
        }
        return Composition(image: image, name: "Sample")
    }

    private func temporaryFile(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)-\(name)")
    }

    private func pixel(of image: CGImage, x: Int, y: Int) -> (r: UInt8, g: UInt8, b: UInt8, a: UInt8) {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let context = CGContext(
            data: &bytes, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let offset = (y * image.width + x) * 4
        return (bytes[offset], bytes[offset + 1], bytes[offset + 2], bytes[offset + 3])
    }
}
