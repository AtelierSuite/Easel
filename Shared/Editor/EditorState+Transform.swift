import CoreGraphics
import Foundation
import Paintbrush
import SwiftUI

/// A layer being bent by the Transform tool, shown on the canvas until it is
/// applied or cancelled.
struct TransformDraft: Equatable {
    var layerID: Layer.ID
    var mode: TransformMode
    /// Where the handles are, in canvas pixels: four corners for distort,
    /// those and the top's middle for cylinder, sixteen points for warp.
    var points: [CGPoint]
    /// Where they started, so an untouched draft is not applied.
    var original: [CGPoint]

    var shape: WarpShape { WarpShape(points: points) }
    /// A cylinder always bends the layer; the others, once a handle moves.
    var isChanged: Bool { mode == .cylinder || points != WarpShape.points(for: mode, quad: original) }

    /// The handles that move with the one at `index`: in warp, a corner's
    /// neighbours go with it so its curves keep their shape.
    func handlesMoving(with index: Int) -> [Int] {
        guard mode == .warp else { return [index] }
        let row = index / 4, column = index % 4
        guard (row == 0 || row == 3) && (column == 0 || column == 3) else { return [index] }
        let nextRow = row == 0 ? 1 : 2, nextColumn = column == 0 ? 1 : 2
        return [index, row * 4 + nextColumn, nextRow * 4 + column, nextRow * 4 + nextColumn]
    }

    /// How far outside the warp's box its resize handles sit, in screen
    /// points, so they stay clear of the grid's corners.
    static let resizeMargin: CGFloat = 18

    /// The box round every handle, which warp's resize handles scale.
    var bounds: CGRect {
        let xs = points.map(\.x), ys = points.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return .null }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Warp's eight resize handles, on the corners and edges of its box
    /// pushed out by `margin` canvas pixels; none in the other modes.
    func resizeHandles(margin: CGFloat) -> [TransformResizeHandle] {
        guard mode == .warp, !bounds.isNull else { return [] }
        let box = bounds.insetBy(dx: -margin, dy: -margin)
        return TransformResizeHandle.all.map { handle in
            var handle = handle
            handle.location = CGPoint(
                x: box.midX + CGFloat(handle.side.x) * box.width / 2,
                y: box.midY + CGFloat(handle.side.y) * box.height / 2
            )
            return handle
        }
    }

    /// The handles scaled from `box` to fill `target`, as a plain resize.
    static func resized(_ points: [CGPoint], from box: CGRect, to target: CGRect) -> [CGPoint] {
        points.map { point in
            CGPoint(
                x: box.width > 0 ? target.minX + (point.x - box.minX) / box.width * target.width : point.x + target.minX - box.minX,
                y: box.height > 0 ? target.minY + (point.y - box.minY) / box.height * target.height : point.y + target.minY - box.minY
            )
        }
    }
}

/// One of warp's eight resize handles: which side of the box it pulls.
struct TransformResizeHandle {
    /// -1 for the left or top, 1 for the right or bottom, 0 for neither.
    var side: (x: Int, y: Int)
    var location: CGPoint = .zero

    static let all: [TransformResizeHandle] = [
        (-1, -1), (0, -1), (1, -1), (1, 0), (1, 1), (0, 1), (-1, 1), (-1, 0),
    ].map { TransformResizeHandle(side: (x: $0.0, y: $0.1)) }
}

/// A transform drag in progress.
struct TransformDrag {
    var start: CGPoint
    /// The handles being moved and where each began.
    var handles: [(index: Int, origin: CGPoint)]
    /// A warp being resized: which side of the box is pulled, and the box
    /// it started from.
    var resize: (side: (x: Int, y: Int), box: CGRect)?
}

extension EditorState {
    /// Starts bending the active layer, its handles on its corners.
    func beginTransformDraft() {
        guard let layer = activeLayer else {
            transformDraft = nil
            return
        }
        guard transformMode != .free else {
            transformPreviewTask?.cancel()
            transformDraft = nil
            transformPreview = nil
            return
        }
        if let draft = transformDraft, draft.layerID == layer.id { return }
        let quad = layer.corners
        var points = WarpShape.points(for: transformMode, quad: quad)
        // A bent smart object picks up its bend where it left off.
        if let shape = layer.canvasWarp {
            points = Self.points(of: shape, as: transformMode)
        }
        transformDraft = TransformDraft(layerID: layer.id, mode: transformMode, points: points, original: quad)
        transformPreview = nil
    }

    /// The handles for `shape` in `mode`: a warp grid laid over a
    /// perspective, or a shape's corners, a cylinder keeping its depth.
    private static func points(of shape: WarpShape, as mode: TransformMode) -> [CGPoint] {
        switch mode {
        case .warp:
            return (0..<16).map { shape.point(Double($0 % 4) / 3, Double($0 / 4) / 3) }
        case .distort, .free:
            return shape.corners
        case .cylinder:
            if case .cylinder(let points) = shape { return points }
            return WarpShape.points(for: .cylinder, quad: shape.corners)
        }
    }

    /// Changes between distort and warp, keeping the shape as near as the
    /// new mode can.
    func setTransformMode(_ mode: TransformMode) {
        transformMode = mode
        guard mode != .free, let current = transformDraft else {
            // 2D works on the layer itself; the others start a fresh draft.
            beginTransformDraft()
            return
        }
        var draft = current
        guard draft.mode != mode else { return }
        let shape = draft.shape
        draft.mode = mode
        draft.points = Self.points(of: shape, as: mode)
        transformDraft = draft
        updateTransformPreview()
    }

    func transformBegan(at point: CGPoint, modifiers: EventModifiers = []) {
        if transformMode == .free {
            freeTransformBegan(at: point, modifiers: modifiers)
            return
        }
        guard let draft = transformDraft, let layer = activeLayer, !composition.isLocked(layer) else { return }
        // A handle from this far away on screen.
        let scale = max(viewport.scale, 0.0001)
        let reach = 30 / scale
        func distance(_ handle: CGPoint) -> CGFloat { hypot(handle.x - point.x, handle.y - point.y) }
        let nearest = draft.points.indices.min { distance(draft.points[$0]) < distance(draft.points[$1]) }
        let nearestResize = draft.resizeHandles(margin: TransformDraft.resizeMargin / scale)
            .min { distance($0.location) < distance($1.location) }
        if let resize = nearestResize, distance(resize.location) <= reach,
           nearest.map({ distance(resize.location) < distance(draft.points[$0]) }) ?? true {
            // A resize handle scales the whole grid from the opposite side.
            transformDrag = TransformDrag(
                start: point, handles: draft.points.enumerated().map { ($0.offset, $0.element) },
                resize: (resize.side, draft.bounds)
            )
        } else if let nearest, distance(draft.points[nearest]) <= reach {
            transformDrag = TransformDrag(
                start: point, handles: draft.handlesMoving(with: nearest).map { ($0, draft.points[$0]) }
            )
        } else {
            // Elsewhere, the whole shape moves.
            transformDrag = TransformDrag(start: point, handles: draft.points.enumerated().map { ($0.offset, $0.element) })
        }
    }

    func transformMoved(to point: CGPoint) {
        if freeTransformDrag != nil {
            freeTransformMoved(to: point)
            return
        }
        guard let drag = transformDrag, var draft = transformDraft else { return }
        let dx = point.x - drag.start.x, dy = point.y - drag.start.y
        if let resize = drag.resize {
            var box = resize.box
            // The pulled sides follow the pointer; the box never turns inside out.
            let minimum: CGFloat = 1
            if resize.side.x < 0 { box = CGRect(x: min(box.minX + dx, box.maxX - minimum), y: box.minY, width: max(box.width - dx, minimum), height: box.height) }
            if resize.side.x > 0 { box.size.width = max(box.width + dx, minimum) }
            if resize.side.y < 0 { box = CGRect(x: box.minX, y: min(box.minY + dy, box.maxY - minimum), width: box.width, height: max(box.height - dy, minimum)) }
            if resize.side.y > 0 { box.size.height = max(box.height + dy, minimum) }
            draft.points = TransformDraft.resized(drag.handles.map(\.origin), from: resize.box, to: box)
            transformDraft = draft
            updateTransformPreview()
            return
        }
        // A cylinder's curve stays as deep while its corners move.
        let depth = draft.mode == .cylinder ? WarpShape.cylinderDepth(draft.points) : nil
        for handle in drag.handles {
            draft.points[handle.index] = CGPoint(x: handle.origin.x + dx, y: handle.origin.y + dy)
        }
        if let depth, drag.handles.count == 1, drag.handles[0].index < 4 {
            draft.points[4] = WarpShape.projective(Array(draft.points.prefix(4)), 0.5, depth)
        }
        transformDraft = draft
        updateTransformPreview()
    }

    func transformEnded() {
        freeTransformEnded()
        transformDrag = nil
    }

    /// Puts the handles back on the layer's corners.
    func resetTransformDraft() {
        guard var draft = transformDraft else { return }
        draft.points = WarpShape.points(for: draft.mode, quad: draft.original)
        transformDraft = draft
        transformPreview = nil
    }

    /// The layer as it will look, worked out small and off the main thread;
    /// only the newest is kept.
    func updateTransformPreview() {
        guard let draft = transformDraft, let layer = composition[draft.layerID] else { return }
        let displayed = displayImage(for: layer)
        let mask = layer.activeMask?.image.cgImage
        let size = composition.size
        let scale = min(1, 1200 / max(size.width, size.height))
        transformPreviewTask?.cancel()
        transformPreviewTask = Task { @MainActor in
            let image = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                guard !Task.isCancelled else { return nil }
                let source = Bitmap.scaled(Self.masked(displayed, by: mask), toFit: 1200) ?? displayed
                return MeshWarp.render(source, shape: draft.shape, size: size, scale: scale, divisions: 12)
            }.value
            guard !Task.isCancelled, let image, transformDraft == draft else { return }
            transformPreview = LayerPreview(layerID: draft.layerID, image: image)
        }
    }

    /// `image` showing only where `mask` does.
    nonisolated static func masked(_ image: CGImage, by mask: CGImage?) -> CGImage {
        guard let mask else { return image }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        return Bitmap.render(size: rect.size) { context in
            Bitmap.draw(mask, in: rect, context: context)
            context.setBlendMode(.sourceIn)
            Bitmap.draw(image, in: rect, context: context)
        }
    }

    /// Bends the layer and its mask for good. The layer comes out lined up
    /// with the canvas; its filters stay.
    func applyTransform() {
        guard let draft = transformDraft, draft.isChanged, let layer = composition[draft.layerID],
              !composition.isLocked(layer) else { return }
        let size = composition.size
        let shape = draft.shape
        if layer.isSmartObject {
            applySmartObjectWarp(shape, to: layer)
            return
        }
        enqueue({ () -> TransformedPixels? in
            let image = MeshWarp.render(layer.image.cgImage, shape: shape, size: size)
            let mask = layer.mask.map { MeshWarp.renderMask($0.image.cgImage, shape: shape, size: size) }
            let filterMask = layer.filterMask.map { MeshWarp.renderMask($0.image.cgImage, shape: shape, size: size) }
            return TransformedPixels(image: image, mask: mask, filterMask: filterMask)
        }, apply: { [weak self] result in
            guard let self else { return }
            update { composition in
                guard var current = composition[draft.layerID] else { return }
                current.image = LayerImage(result.image)
                if let mask = result.mask { current.mask?.image = LayerImage(mask) }
                if let mask = result.filterMask { current.filterMask?.image = LayerImage(mask) }
                current.text = nil
                current.vector = nil
                current.transform = LayerTransform(position: CGPoint(x: size.width / 2, y: size.height / 2))
                composition[draft.layerID] = current
            }
            transformDraft = nil
            transformPreview = nil
            beginTransformDraft()
        })
    }

    /// Bends a smart object's contents to `shape`, keeping them whole: the
    /// bend is kept, and drawn again whenever the contents change.
    private func applySmartObjectWarp(_ shape: WarpShape, to layer: Layer) {
        let layerID = layer.id
        enqueue({ () -> Layer? in
            var bent = layer
            bent.setSmartObjectWarp(shape)
            let bounds = shape.bounds
            /// One of the layer's masks, bent with the contents if it was
            /// painted on them as they were; painted on the bent layer, it
            /// stays where it was.
            func bend(_ mask: LayerMask) -> CGImage {
                guard layer.smartObject?.warp == nil else { return Self.mask(mask.image.cgImage, of: layer, in: bounds) }
                let local = shape.handles.map { CGPoint(x: $0.x - bounds.minX, y: $0.y - bounds.minY) }
                return MeshWarp.renderMask(mask.image.cgImage, shape: WarpShape(points: local), size: bounds.size)
            }
            if let mask = layer.mask { bent.mask?.image = LayerImage(bend(mask)) }
            if let mask = layer.filterMask { bent.filterMask?.image = LayerImage(bend(mask)) }
            return bent
        }, apply: { [weak self] bent in
            guard let self else { return }
            update { composition in
                guard composition[layerID] != nil else { return }
                composition[layerID] = bent
            }
            transformDraft = nil
            transformPreview = nil
            beginTransformDraft()
        })
    }

    /// `layer`'s mask as it lies on the canvas, cut to `rect`; off the layer
    /// it shows everything.
    nonisolated private static func mask(_ mask: CGImage, of layer: Layer, in rect: CGRect) -> CGImage {
        let size = layer.image.size
        let transform = layer.affineTransform
        return Bitmap.render(size: rect.size) { context in
            context.setFillColor(RGBAColor.white.cgColor)
            context.fill(CGRect(origin: .zero, size: rect.size))
            context.translateBy(x: -rect.minX, y: -rect.minY)
            context.concatenate(transform)
            context.clear(CGRect(origin: .zero, size: size))
            Bitmap.draw(mask, in: CGRect(origin: .zero, size: size), context: context)
        }
    }

    func cancelTransform() {
        transformPreviewTask?.cancel()
        transformDraft = nil
        transformPreview = nil
        beginTransformDraft()
    }
}

/// A layer's pixels and mask after bending, carried back from the work.
struct TransformedPixels: @unchecked Sendable {
    // Unchecked: `CGImage` is immutable once made.
    var image: CGImage
    var mask: CGImage?
    var filterMask: CGImage?
}
