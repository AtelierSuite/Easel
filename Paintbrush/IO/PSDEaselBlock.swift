import CoreGraphics
import Foundation

package enum PSDEaselBlock {
    package static let key = "Esel"
    package static let preservedKinds: Set<LayerFilter.Kind> = [.matchColor, .hdrToning, .variations]

    package struct Payload: Codable {
        package var version: Int = 1
        package var left: Int
        package var top: Int
        package var right: Int
        package var bottom: Int
        package var pixelHash: UInt64
        package var adjustment: LayerFilter?
        package var filters: [LayerFilter]?
        package var transform: LayerTransform?
        package var sourcePNG: Data?
        package var smartObjectPSD: Data?
        package var warpPoints: [CGPoint]?
        package var filterMaskPNG: Data?
        package var filterMaskEnabled: Bool?
    }

    package static func pixelHash(
        left: Int, top: Int, right: Int, bottom: Int,
        red: [UInt8], green: [UInt8], blue: [UInt8], alpha: [UInt8]
    ) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        func mix(_ value: UInt64) {
            hash ^= value
            hash = hash &* 0x100000001b3
        }
        func mix(_ bytes: [UInt8]) {
            mix(UInt64(bytes.count))
            for byte in bytes { mix(UInt64(byte)) }
        }
        mix(UInt64(bitPattern: Int64(left)))
        mix(UInt64(bitPattern: Int64(top)))
        mix(UInt64(bitPattern: Int64(right)))
        mix(UInt64(bitPattern: Int64(bottom)))
        mix(red)
        mix(green)
        mix(blue)
        mix(alpha)
        return hash
    }

    package static func encodeAdjustment(_ adjustment: LayerFilter, rect: CGRect, planes: [[UInt8]]) -> [UInt8]? {
        guard preservedKinds.contains(adjustment.kind), planes.count == 4 else { return nil }
        let left = Int(rect.minX), top = Int(rect.minY), right = Int(rect.maxX), bottom = Int(rect.maxY)
        let payload = Payload(
            left: left, top: top, right: right, bottom: bottom,
            pixelHash: pixelHash(left: left, top: top, right: right, bottom: bottom,
                                 red: planes[0], green: planes[1], blue: planes[2], alpha: planes[3]),
            adjustment: adjustment
        )
        return (try? JSONEncoder().encode(payload)).map { [UInt8]($0) }
    }

    package static func encodeFilteredLayer(
        _ layer: Layer, embeddedPSD: Data?, rect: CGRect, planes: [[UInt8]]
    ) -> [UInt8]? {
        guard !layer.filters.isEmpty, layer.filters.contains(where: { preservedKinds.contains($0.kind) }),
              planes.count == 4 else { return nil }
        let left = Int(rect.minX), top = Int(rect.minY), right = Int(rect.maxX), bottom = Int(rect.maxY)
        let sourcePNG: Data?
        if embeddedPSD == nil {
            guard let png = try? ImageCodec.encode(layer.image.cgImage, as: .png) else { return nil }
            sourcePNG = png
        } else {
            sourcePNG = nil
        }
        let filterMaskPNG = layer.filterMask.flatMap { try? ImageCodec.encode($0.image.cgImage, as: .png) }
        let payload = Payload(
            left: left, top: top, right: right, bottom: bottom,
            pixelHash: pixelHash(left: left, top: top, right: right, bottom: bottom,
                                 red: planes[0], green: planes[1], blue: planes[2], alpha: planes[3]),
            filters: layer.filters,
            transform: layer.transform,
            sourcePNG: sourcePNG,
            smartObjectPSD: embeddedPSD,
            warpPoints: layer.canvasWarp?.handles,
            filterMaskPNG: filterMaskPNG,
            filterMaskEnabled: layer.filterMask?.isEnabled
        )
        return (try? JSONEncoder().encode(payload)).map { [UInt8]($0) }
    }

    package static func decode(
        _ data: [UInt8], left: Int, top: Int, right: Int, bottom: Int, planes: [Int: [UInt8]]
    ) -> Payload? {
        var trimmed = data
        while trimmed.last == 0 { trimmed.removeLast() }
        guard let payload = try? JSONDecoder().decode(Payload.self, from: Data(trimmed)),
              payload.version == 1,
              payload.left == left, payload.top == top, payload.right == right, payload.bottom == bottom else { return nil }
        let hash = pixelHash(
            left: left, top: top, right: right, bottom: bottom,
            red: planes[0] ?? [], green: planes[1] ?? [], blue: planes[2] ?? [], alpha: planes[-1] ?? []
        )
        guard hash == payload.pixelHash else { return nil }
        return payload
    }
}
