import CoreGraphics
import Foundation

/// A named part of the canvas exported as a picture of its own, so one
/// document can hold several designs side by side.
package struct Artboard: Identifiable, Codable, Equatable, Sendable {
    package var id = UUID()
    package var name: String
    /// In canvas pixels.
    package var rect: CGRect
    /// The group holding its layers, for an artboard from Photoshop, where
    /// artboards are groups.
    package var groupID: UUID?

    package init(id: UUID = UUID(), name: String, rect: CGRect, groupID: UUID? = nil) {
        self.id = id
        self.name = name
        self.rect = rect
        self.groupID = groupID
    }
}

extension Composition {
    /// A name nobody has used yet: "Artboard 2" after "Artboard 1".
    package func nextArtboardName() -> String {
        let base = String(localized: "Artboards.DefaultName")
        let names = Set(artboards.map(\.name))
        var number = artboards.count + 1
        while names.contains("\(base) \(number)") { number += 1 }
        return "\(base) \(number)"
    }

    /// What an artboard shows, at its own size.
    package func render(_ artboard: Artboard, background: RGBAColor? = nil) -> CGImage {
        let rect = artboard.rect.integral
        return Bitmap.render(size: rect.size) { context in
            if let background {
                context.setFillColor(background.cgColor)
                context.fill(CGRect(origin: .zero, size: rect.size))
            }
            context.translateBy(x: -rect.minX, y: -rect.minY)
            CompositionRenderer.draw(CompositionRenderer.drawnLayers(self), in: context)
        }
    }
}

extension Composition {
    package mutating func saveSlice(_ selection: Selection, name: String = "") {
        let rect = selection.bounds(in: size).integral.intersection(canvasRect)
        guard !rect.isEmpty, slices.count < 256 else { return }
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = String(localized: "Slices.DefaultName")
        var index = slices.count + 1
        while slices.contains(where: { $0.name == "\(base) \(index)" }) { index += 1 }
        slices.append(Artboard(name: title.isEmpty ? "\(base) \(index)" : title, rect: rect))
    }

    package func assetArchive() throws -> Data {
        var boards = artboards + slices
        if boards.isEmpty { boards = [Artboard(name: "Canvas", rect: canvasRect)] }
        var entries: [ZipArchive.Entry] = []
        for (index, board) in boards.enumerated() {
            let rect = board.rect.integral
            guard !rect.isEmpty, canvasRect.contains(rect), rect.width <= Double(Bitmap.maximumDimension),
                  rect.height <= Double(Bitmap.maximumDimension) else { throw ImageCodec.Failure.unwritable }
            let clean = board.name.components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<>").union(.controlCharacters)).joined(separator: "-")
            let stem = "\(index + 1)-" + String(clean.unicodeScalars.prefix(48))
            let image = render(board)
            let side = max(image.width, image.height)
            for percent in [100, 50, 25] {
                let target = max(1, (side * percent + 50) / 100)
                let scaled = target < side ? Bitmap.scaled(image, toFit: target) : image
                guard let scaled else { throw ImageCodec.Failure.unwritable }
                entries.append(.init(name: "\(stem)@\(percent)%.png", contents: try ImageCodec.encode(scaled, as: .png)))
            }
        }
        return ZipArchive.archive(entries)
    }
}
