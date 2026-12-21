import CoreGraphics
import Foundation

struct RecordedSelection: Codable, Equatable, Sendable {
    private enum Clip: Codable, Equatable, Sendable {
        case rectangle(CGRect), ellipse(CGRect), lasso([CGPoint]), mask(Data)
    }

    private let clip: Clip
    private let inverted: Bool

    init(_ selection: Selection) {
        inverted = selection.isInverted
        switch selection.shape {
        case .rectangle(let rect): clip = .rectangle(rect)
        case .ellipse(let rect): clip = .ellipse(rect)
        case .lasso(let points): clip = .lasso(points)
        case .mask(let mask): clip = .mask(Data(mask.bytes))
        }
    }

    func selection(from canvas: CGSize, to size: CGSize) -> Selection? {
        let limit = Double(Bitmap.maximumDimension)
        guard (1...limit).contains(canvas.width), (1...limit).contains(canvas.height) else { return nil }
        let transform = CGAffineTransform(scaleX: size.width / canvas.width, y: size.height / canvas.height)
        let shape: Selection.Shape
        switch clip {
        case .rectangle(let rect): shape = .rectangle(rect.applying(transform))
        case .ellipse(let rect): shape = .ellipse(rect.applying(transform))
        case .lasso(let points): shape = .lasso(points.map { $0.applying(transform) })
        case .mask(let data):
            guard let mask = SelectionMask(bytes: Array(data), width: Int(canvas.width), height: Int(canvas.height)) else { return nil }
            if size == canvas { shape = .mask(mask) }
            else if let scaled = mask.applying(transform, canvasSize: size) { shape = .mask(scaled) }
            else { return nil }
        }
        return Selection(shape: shape, isInverted: inverted)
    }
}

package struct RecordedFill: Codable, Equatable, Sendable {
    package enum Operation: Codable, Equatable, Sendable {
        case bucket(CGPoint, tolerance: Double, RGBAColor, PatternChoice?)
        case gradient(PaintGradient, CGPoint, CGPoint, opacity: Double, target: RecordedStroke.Target)
        case fill(RGBAColor, PatternChoice?)
        case border(RGBAColor, Double)
        case clear, heal
    }

    let operation: Operation
    let canvas: CGSize
    let clip: RecordedSelection?

    func apply(to layer: inout Layer, canvas size: CGSize) {
        let limit = Double(Bitmap.maximumDimension)
        guard (1...limit).contains(canvas.width), (1...limit).contains(canvas.height) else { return }
        let selection = clip?.selection(from: canvas, to: size)
        guard clip == nil || selection != nil else { return }
        let scale = CGAffineTransform(scaleX: size.width / canvas.width, y: size.height / canvas.height)
        if case .gradient(let gradient, let start, let end, let opacity, let target) = operation, target != .pixels {
            let key: WritableKeyPath<Layer, LayerMask?> = target == .mask ? \.mask : \.filterMask
            guard let mask = layer[keyPath: key] else { return }
            let coverage = Painter.gradient(gradient, from: start.applying(scale), to: end.applying(scale),
                                            opacity: opacity, clip: selection, onto: Bitmap.solid(size: size, color: .clear))
            let result = Painter.apply(coverage: coverage, toMask: mask.image, of: layer, hides: true)
            layer[keyPath: key]?.image = result
            return
        }
        guard layer.text == nil, layer.vector == nil, !layer.isSmartObject, !layer.isAdjustment else { return }
        var aligned = layer.aligned(in: size)
        let image = aligned.image.cgImage
        let painted: CGImage?
        switch operation {
        case .gradient(let gradient, let start, let end, let opacity, _):
            painted = Painter.gradient(gradient, from: start.applying(scale), to: end.applying(scale),
                                       opacity: opacity, clip: selection, onto: image)
        case .bucket(let point, let tolerance, let color, let pattern):
            let seed = point.applying(scale)
            if let pattern {
                painted = Painter.floodFill(image, at: seed, with: pattern, swatches: [], tolerance: tolerance, clip: selection)
            } else {
                painted = Painter.floodFill(image, at: seed, with: color, tolerance: tolerance, clip: selection)
            }
        case .fill(let color, let pattern):
            guard let selection else { return }
            painted = pattern.map { Painter.fill(selection, with: $0, swatches: [], onto: image) }
                ?? Painter.fill(selection, with: color, onto: image)
        case .border(let color, let width):
            guard let selection else { return }
            let coverage = selection.edgeBand(width: max(1, width * min(scale.a, scale.d)), canvasSize: size)
            guard let mask = SelectionMask(bytes: coverage, width: image.width, height: image.height) else { return }
            painted = Painter.fill(Selection(shape: .mask(mask)), with: color, onto: image)
        case .clear:
            guard let selection else { return }
            painted = Painter.clear(selection, in: image)
        case .heal:
            guard let selection else { return }
            painted = Healer.fill(image, selection: selection)
        }
        guard let painted else { return }
        aligned.image = LayerImage(painted)
        layer = aligned
    }
}
