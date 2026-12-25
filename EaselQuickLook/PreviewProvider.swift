import Foundation
import Paintbrush
#if canImport(QuickLookUI)
import QuickLookUI
#else
import QuickLook
#endif
import UniformTypeIdentifiers

final class PreviewProvider: QLPreviewProvider, QLPreviewingController {
    func providePreview(for request: QLFilePreviewRequest) async throws -> QLPreviewReply {
        guard let image = Self.previewImage(at: request.fileURL) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let data = try ImageCodec.encode(image, as: .png)
        let size = CGSize(width: image.width, height: image.height)
        return QLPreviewReply(dataOfContentType: .png, contentSize: size) { _ in data }
    }

    private static func previewImage(at url: URL) -> CGImage? {
        if let wrapper = try? FileWrapper(url: url, options: .immediate),
           let composition = try? CompositionArchive.composition(from: wrapper) {
            return CompositionRenderer.render(composition)
        }
        return DocumentPreview.image(at: url)
    }
}
