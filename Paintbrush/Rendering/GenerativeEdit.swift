import CoreGraphics
import Foundation
import UniformTypeIdentifiers

package struct GenerativeEdit: Sendable {
    package enum Failure: LocalizedError {
        case invalid, stale, response

        package var errorDescription: String? {
            switch self {
            case .invalid: return String(localized: "Generate.Invalid")
            case .stale: return String(localized: "Generate.Stale")
            case .response: return String(localized: "Generate.Response")
            }
        }
    }

    package let token = UUID()
    private let original: Composition
    private let selection: Selection?
    private let region: CGRect
    private let canvas: CGSize
    private let anchor: CGPoint
    private let modelSize: CGSize
    private let coverage: [UInt8]

    package init(_ source: Composition, selection: Selection?, width: Int = 0, height: Int = 0,
                 anchor: CGPoint = CGPoint(x: 0.5, y: 0.5)) throws {
        original = source
        self.selection = selection
        let bounds: CGRect
        if width == 0 && height == 0 {
            guard let selection else { throw Failure.invalid }
            canvas = source.size
            self.anchor = .zero
            let area = selection.bounds(in: canvas).integral
            guard !area.isEmpty else { throw Failure.invalid }
            let margin = max(64, max(area.width, area.height) / 2).rounded()
            bounds = area.insetBy(dx: -margin, dy: -margin).intersection(source.canvasRect).integral
            let w = Int(canvas.width), h = Int(canvas.height)
            let full = selection.coverage(width: w, height: h)
            var bytes = [UInt8]()
            bytes.reserveCapacity(Int(bounds.width * bounds.height))
            for y in Int(bounds.minY)..<Int(bounds.maxY) {
                let start = y * w + Int(bounds.minX)
                bytes.append(contentsOf: full[start..<(start + Int(bounds.width))])
            }
            guard bytes.contains(where: { $0 != 0 }) else { throw Failure.invalid }
            coverage = bytes
        } else {
            guard (1...Bitmap.maximumDimension).contains(width), (1...Bitmap.maximumDimension).contains(height),
                  width >= Int(source.size.width), height >= Int(source.size.height),
                  (0...1).contains(anchor.x), (0...1).contains(anchor.y) else { throw Failure.invalid }
            canvas = CGSize(width: width, height: height)
            guard canvas != source.size else { throw Failure.invalid }
            let dx = canvas.width - source.size.width, dy = canvas.height - source.size.height
            let x = (dx * anchor.x).rounded(), y = (dy * anchor.y).rounded()
            self.anchor = CGPoint(x: dx == 0 ? 0 : x / dx, y: dy == 0 ? 0 : y / dy)
            bounds = CGRect(origin: .zero, size: canvas)
            var bytes = [UInt8](repeating: 255, count: width * height)
            for row in Int(y)..<(Int(y) + Int(source.size.height)) {
                let start = row * width + Int(x)
                let length = Int(source.size.width)
                bytes.replaceSubrange(start..<(start + length), with: repeatElement(0, count: length))
            }
            coverage = bytes
        }
        region = bounds
        let longest = max(bounds.width, bounds.height)
        let scale = min(1024, max(512, longest)) / longest
        func side(_ value: CGFloat) -> CGFloat { max(64, (value * scale / 8).rounded() * 8) }
        modelSize = CGSize(width: side(bounds.width), height: side(bounds.height))
    }

    private func maskImage(opaque: Bool) throws -> CGImage {
        var pixels = PixelBuffer(width: Int(region.width), height: Int(region.height),
                                 bytes: [UInt8](repeating: 255, count: coverage.count * 4))
        for i in coverage.indices {
            let value = coverage[i]
            pixels.bytes[i * 4] = value
            pixels.bytes[i * 4 + 1] = value
            pixels.bytes[i * 4 + 2] = value
            if !opaque { pixels.bytes[i * 4 + 3] = value }
        }
        guard let mask = pixels.makeImage() else { throw Failure.invalid }
        return mask
    }

    package func request(prompt: String) throws -> Data {
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, prompt.utf8.count <= 4096 else { throw Failure.invalid }
        let target = CGRect(origin: .zero, size: modelSize)
        let dx = ((canvas.width - original.size.width) * anchor.x).rounded()
        let dy = ((canvas.height - original.size.height) * anchor.y).rounded()
        let input = Bitmap.render(size: modelSize) { context in
            context.setFillColor(RGBAColor.white.cgColor)
            context.fill(target)
            context.scaleBy(x: modelSize.width / region.width, y: modelSize.height / region.height)
            context.translateBy(x: dx - region.minX, y: dy - region.minY)
            Bitmap.draw(CompositionRenderer.render(original), in: original.canvasRect, context: context)
        }
        let matte = try maskImage(opaque: true)
        let mask = Bitmap.render(size: modelSize) { Bitmap.draw(matte, in: target, context: $0) }
        let json: [String: Any] = [
            "init_images": [try ImageCodec.encode(input, as: .png).base64EncodedString()],
            "mask": try ImageCodec.encode(mask, as: .png).base64EncodedString(),
            "prompt": prompt, "width": Int(modelSize.width), "height": Int(modelSize.height),
            "inpainting_fill": 2, "inpaint_full_res": false, "mask_blur": 4,
            "denoising_strength": 0.95, "steps": 24, "batch_size": 1, "n_iter": 1,
            "send_images": true, "save_images": false, "include_init_images": false
        ]
        return try JSONSerialization.data(withJSONObject: json)
    }

    package func applying(_ response: Data, to current: Composition, selection currentSelection: Selection?) throws -> (Composition, UUID) {
        guard current == original, currentSelection == selection else { throw Failure.stale }
        struct Reply: Decodable { let images: [String] }
        guard response.count <= 24 * 1024 * 1024, let reply = try? JSONDecoder().decode(Reply.self, from: response),
              let first = reply.images.first, let encoded = first.split(separator: ",").last,
              let png = Data(base64Encoded: String(encoded)), png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]),
              png.count >= 24 else { throw Failure.response }
        let dimensions: [UInt8] = [Int(modelSize.width), Int(modelSize.height)].flatMap { value -> [UInt8] in
            [UInt8(0), 0, UInt8(value >> 8), UInt8(truncatingIfNeeded: value)]
        }
        guard png.subdata(in: 16..<24) == Data(dimensions) else { throw Failure.response }
        guard let image = try? ImageCodec.decode(png),
              image.width == Int(modelSize.width), image.height == Int(modelSize.height) else { throw Failure.response }
        let scaled = Bitmap.render(size: region.size) { Bitmap.draw(image, in: CGRect(origin: .zero, size: region.size), context: $0) }
        guard scaled.width == Int(region.width), scaled.height == Int(region.height) else { throw Failure.response }
        let mask = LayerMask(image: LayerImage(try maskImage(opaque: false)))
        var result = current
        let expands = canvas != current.size
        if expands { result.resizeCanvas(to: canvas, anchor: anchor) }
        let layer = Layer(name: expands ? String(localized: "Generate.Expand") : String(localized: "Generate.Fill"),
                          image: LayerImage(scaled), mask: mask,
                          transform: LayerTransform(position: CGPoint(x: region.midX, y: region.midY)))
        result.layers.insert(layer, at: expands ? 0 : result.layers.count)
        return (result, layer.id)
    }
}
