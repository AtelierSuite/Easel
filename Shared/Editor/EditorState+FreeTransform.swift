import CoreGraphics
import Foundation
import Paintbrush
import SwiftUI

/// The box the Transform tool's 2D mode draws round a layer: its centre,
/// its turn, and how far it reaches along its own axes, in canvas pixels.
struct FreeTransformBox {
    var center: CGPoint
    var rotation: Double
    var halfWidth: CGFloat
    var halfHeight: CGFloat

    init(_ layer: Layer) {
        let transform = layer.transform
        center = transform.position
        rotation = transform.rotation
        halfWidth = abs(transform.scaleX) * layer.image.size.width / 2
        halfHeight = abs(transform.scaleY) * layer.image.size.height / 2
    }

    var across: CGVector { CGVector(dx: cos(rotation), dy: sin(rotation)) }
    var down: CGVector { CGVector(dx: -sin(rotation), dy: cos(rotation)) }

    /// A point given along the box's axes, back on the canvas.
    func canvas(_ local: CGPoint) -> CGPoint {
        CGPoint(
            x: center.x + local.x * across.dx + local.y * down.dx,
            y: center.y + local.x * across.dy + local.y * down.dy
        )
    }

    /// A canvas offset measured along the box's axes.
    func local(_ offset: CGVector) -> CGPoint {
        CGPoint(x: offset.dx * across.dx + offset.dy * across.dy, y: offset.dx * down.dx + offset.dy * down.dy)
    }

    func contains(_ point: CGPoint) -> Bool {
        let local = local(CGVector(dx: point.x - center.x, dy: point.y - center.y))
        return abs(local.x) <= halfWidth && abs(local.y) <= halfHeight
    }

    /// Where the handle on `side` sits: -1 left or top, 1 right or bottom.
    func handle(_ side: (x: Int, y: Int)) -> CGPoint {
        canvas(CGPoint(x: CGFloat(side.x) * halfWidth, y: CGFloat(side.y) * halfHeight))
    }

    var corners: [CGPoint] { [handle((-1, -1)), handle((1, -1)), handle((1, 1)), handle((-1, 1))] }

    /// The knob above the top edge that turns the layer, `offset` canvas
    /// pixels out.
    func rotationKnob(offset: CGFloat) -> CGPoint {
        canvas(CGPoint(x: 0, y: -halfHeight - offset))
    }

    /// The knob's distance from the box, in screen points.
    static let knobOffset: CGFloat = 32
}

/// A 2D transform drag in progress.
struct FreeTransformDrag {
    enum Kind {
        case move
        case resize(side: (x: Int, y: Int))
        case rotate
    }

    var layerID: Layer.ID
    var kind: Kind
    var start: CGPoint
    var origin: LayerTransform
    var box: FreeTransformBox
    /// Shift: corners stretch freely and turns snap. Option: sizes from the centre.
    var modifiers: EventModifiers
}

extension EditorState {
    func freeTransformBegan(at point: CGPoint, modifiers: EventModifiers) {
        guard let layer = activeLayer, !composition.isLocked(layer), !layer.isAdjustment else { return }
        let box = FreeTransformBox(layer)
        let scale = max(viewport.scale, 0.0001)
        let reach = 22 / scale
        func distance(_ handle: CGPoint) -> CGFloat { hypot(handle.x - point.x, handle.y - point.y) }
        let kind: FreeTransformDrag.Kind
        let nearest = TransformResizeHandle.all.map(\.side).min { distance(box.handle($0)) < distance(box.handle($1)) }
        if distance(box.rotationKnob(offset: FreeTransformBox.knobOffset / scale)) <= reach {
            kind = .rotate
        } else if let nearest, distance(box.handle(nearest)) <= handleReach(box, point, reach) {
            kind = .resize(side: nearest)
        } else if box.contains(point) {
            kind = .move
        } else {
            // Outside the box, a drag turns the layer.
            kind = .rotate
        }
        freeTransformDrag = FreeTransformDrag(
            layerID: layer.id, kind: kind, start: point, origin: layer.transform, box: box, modifiers: modifiers
        )
    }

    /// How near a handle a touch must be: inside a small box, the handles
    /// leave room in the middle to move it by.
    private func handleReach(_ box: FreeTransformBox, _ point: CGPoint, _ reach: CGFloat) -> CGFloat {
        box.contains(point) ? min(reach, min(box.halfWidth, box.halfHeight) / 2) : reach
    }

    func freeTransformMoved(to point: CGPoint) {
        guard let drag = freeTransformDrag, var layer = composition[drag.layerID] else { return }
        var transform = drag.origin
        let box = drag.box
        switch drag.kind {
        case .move:
            transform.position.x += point.x - drag.start.x
            transform.position.y += point.y - drag.start.y
            layer.transform = transform
            let snap = snappedOffset(for: layer.bounds)
            transform.position.x += snap.dx
            transform.position.y += snap.dy
        case .rotate:
            let before = atan2(drag.start.y - box.center.y, drag.start.x - box.center.x)
            let now = atan2(point.y - box.center.y, point.x - box.center.x)
            var angle = drag.origin.rotation + now - before
            if drag.modifiers.contains(.shift) {
                let step = Double.pi / 12
                angle = (angle / step).rounded() * step
            }
            transform.rotation = atan2(sin(angle), cos(angle))
        case .resize(let side):
            transform = Self.resized(drag, side: side, to: point, imageSize: layer.image.size)
        }
        update { $0[drag.layerID]?.transform = transform }
    }

    /// The layer's placement with the box's `side` pulled to `point`, the
    /// other side or the centre staying put.
    private static func resized(
        _ drag: FreeTransformDrag, side: (x: Int, y: Int), to point: CGPoint, imageSize: CGSize
    ) -> LayerTransform {
        let box = drag.box
        let fromCenter = drag.modifiers.contains(.option)
        let moved = box.local(CGVector(dx: point.x - drag.start.x, dy: point.y - drag.start.y))
        let sx = CGFloat(side.x), sy = CGFloat(side.y)
        let handle = CGPoint(x: sx * box.halfWidth + moved.x, y: sy * box.halfHeight + moved.y)
        let anchor = fromCenter ? CGPoint.zero : CGPoint(x: -sx * box.halfWidth, y: -sy * box.halfHeight)
        let minimum: CGFloat = 0.5
        var halfWidth = box.halfWidth, halfHeight = box.halfHeight
        if side.x != 0 && side.y != 0 && !drag.modifiers.contains(.shift) {
            // A corner keeps the layer's proportions, following the pointer
            // along the diagonal.
            let diagonal = CGVector(dx: sx * box.halfWidth - anchor.x, dy: sy * box.halfHeight - anchor.y)
            let length = diagonal.dx * diagonal.dx + diagonal.dy * diagonal.dy
            guard length > 0 else { return drag.origin }
            let ratio = ((handle.x - anchor.x) * diagonal.dx + (handle.y - anchor.y) * diagonal.dy) / length
            let factor = max(ratio, minimum / max(min(box.halfWidth, box.halfHeight), minimum))
            halfWidth *= factor
            halfHeight *= factor
        } else {
            let span = fromCenter ? 1 : 2 as CGFloat
            if side.x != 0 { halfWidth = max((sx * (handle.x - anchor.x)) / span, minimum) }
            if side.y != 0 { halfHeight = max((sy * (handle.y - anchor.y)) / span, minimum) }
        }
        let center = CGPoint(
            x: fromCenter || side.x == 0 ? 0 : anchor.x + sx * halfWidth,
            y: fromCenter || side.y == 0 ? 0 : anchor.y + sy * halfHeight
        )
        var transform = drag.origin
        transform.position = box.canvas(center)
        if imageSize.width > 0 {
            transform.scaleX = (drag.origin.scaleX < 0 ? -1 : 1) * halfWidth * 2 / imageSize.width
        }
        if imageSize.height > 0 {
            transform.scaleY = (drag.origin.scaleY < 0 ? -1 : 1) * halfHeight * 2 / imageSize.height
        }
        return transform
    }

    func freeTransformEnded() {
        freeTransformDrag = nil
        snapLines = []
    }

    /// Puts the layer back where the drag found it.
    func cancelFreeTransformDrag() {
        guard let drag = freeTransformDrag else { return }
        freeTransformDrag = nil
        snapLines = []
        update { $0[drag.layerID]?.transform = drag.origin }
    }
}
