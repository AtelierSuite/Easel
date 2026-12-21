import CoreGraphics
import Foundation

package struct RecordedStroke: Codable, Equatable, Sendable {
    package enum Target: String, Codable, Sendable {
        case pixels, mask, filterMask, liquify, smudge
    }

    private enum Clip: Codable, Equatable, Sendable {
        case rectangle(CGRect), ellipse(CGRect), lasso([CGPoint]), mask(Data)
    }

    private let canvas: CGSize
    private let paths: [[StrokePoint]]
    private let settings: BrushSettings
    private let kind: Stroke.Kind
    private let target: Target
    private let hides: Bool
    private let mixes: Bool
    private let inverted: Bool
    private var clip: Clip?

    package init?(_ strokes: [Stroke], canvas: CGSize, target: Target = .pixels, hides: Bool = false) {
        guard let first = strokes.first, !first.points.isEmpty else { return nil }
        self.canvas = canvas
        self.target = target
        self.hides = hides
        settings = first.settings
        kind = first.kind
        mixes = first.pickup != nil
        paths = strokes.map(\.points)
        inverted = first.clip?.isInverted ?? false
        switch first.clip?.shape {
        case .rectangle(let rect): clip = .rectangle(rect)
        case .ellipse(let rect): clip = .ellipse(rect)
        case .lasso(let points): clip = .lasso(points)
        case .mask(let mask):
            guard mask.width == Int(canvas.width), mask.height == Int(canvas.height) else { return nil }
            clip = .mask(Data(mask.bytes))
        case nil: break
        }
    }

    func apply(to layer: inout Layer, canvas size: CGSize) {
        let limit = Double(Bitmap.maximumDimension)
        guard (1...limit).contains(canvas.width), (1...limit).contains(canvas.height),
              (1...limit).contains(size.width), (1...limit).contains(size.height),
              !paths.isEmpty, paths.count <= 64, BrushSettings.sizeRange.contains(settings.size),
              paths.allSatisfy({ !$0.isEmpty && $0.allSatisfy { abs($0.location.x) <= limit * 4 && abs($0.location.y) <= limit * 4 } })
        else { return }
        let sx = size.width / canvas.width, sy = size.height / canvas.height
        let scale = CGAffineTransform(scaleX: sx, y: sy)
        var selection: Selection?
        if let clip {
            let shape: Selection.Shape
            switch clip {
            case .rectangle(let rect): shape = .rectangle(rect)
            case .ellipse(let rect): shape = .ellipse(rect)
            case .lasso(let points): shape = .lasso(points)
            case .mask(let data):
                guard let mask = SelectionMask(bytes: Array(data), width: Int(canvas.width), height: Int(canvas.height)) else { return }
                shape = .mask(mask)
            }
            selection = Selection(shape: shape, isInverted: inverted)
            if size != canvas { selection = selection?.applying(scale, canvasSize: size) }
        }
        var brush = settings
        brush.size = min(BrushSettings.sizeRange.upperBound, max(1, settings.size * min(sx, sy)))
        var operation = kind
        if case .clone(let offset) = kind {
            operation = .clone(offset: CGVector(dx: offset.dx * sx, dy: offset.dy * sy))
        }
        let strokes = paths.map { path in
            Stroke(points: path.map { point in
                var copy = point
                copy.location = point.location.applying(scale)
                return copy
            }, settings: brush, kind: operation, clip: selection)
        }
        if target == .mask || target == .filterMask {
            let key: WritableKeyPath<Layer, LayerMask?> = target == .mask ? \.mask : \.filterMask
            guard let mask = layer[keyPath: key] else { return }
            let coverage = Bitmap.render(size: size) { context in
                for var stroke in strokes {
                    stroke.kind = .paint
                    stroke.settings.color = .white
                    stroke.paint(in: context, canvasSize: size)
                }
            }
            let image = Painter.apply(coverage: coverage, toMask: mask.image.cgImage, of: layer, hides: hides)
            layer[keyPath: key]?.image = LayerImage(image)
            return
        }
        guard layer.text == nil, layer.vector == nil, !layer.isSmartObject, !layer.isAdjustment else { return }
        var aligned = layer.aligned(in: size)
        let source = aligned.image
        if target == .liquify || target == .smudge {
            guard let pixels = Bitmap.pixels(of: source.cgImage), let first = strokes.first?.points.first else { return }
            var pusher: any PixelPusher = target == .liquify
                ? Liquifier(pixels: pixels, settings: brush, selection: selection, start: first.location)
                : Smudger(pixels: pixels, settings: brush, selection: selection, start: first.location)
            for point in strokes[0].points.dropFirst() { _ = pusher.drag(to: point.location) }
            guard let image = pusher.pixels.makeImage() else { return }
            aligned.image = LayerImage(image)
        } else if let precise = source.precision?.painting(strokes, width: source.width, height: source.height) {
            aligned.image = precise
        } else {
            let pickup = mixes ? PaintSource(pixels: Bitmap.pixels(of: source.cgImage)) : nil
            aligned.image = LayerImage(strokes.reduce(source.cgImage) { image, item in
                var stroke = item
                stroke.pickup = pickup
                switch operation {
                case .paint, .erase: return Painter.paint(stroke, onto: image)
                case .heal: return Healer.heal(image, with: stroke)
                default: return Painter.apply(RetouchEffect.image(operation, settings: brush, of: image), onto: image, through: stroke)
                }
            })
        }
        layer = aligned
    }
}
