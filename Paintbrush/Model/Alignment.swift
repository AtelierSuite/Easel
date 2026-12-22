import CoreGraphics
import Foundation
import SwiftUI

/// The edge or middle layers are lined up along.
package enum AlignEdge: String, CaseIterable, Identifiable, Sendable {
    case left, centerX, right, top, centerY, bottom

    package var id: String { rawValue }

    package var label: LocalizedStringKey {
        switch self {
        case .left: return "Align.Left"
        case .centerX: return "Align.CenterX"
        case .right: return "Align.Right"
        case .top: return "Align.Top"
        case .centerY: return "Align.CenterY"
        case .bottom: return "Align.Bottom"
        }
    }

    package var symbolName: String {
        switch self {
        case .left: return "align.horizontal.left"
        case .centerX: return "align.horizontal.center"
        case .right: return "align.horizontal.right"
        case .top: return "align.vertical.top"
        case .centerY: return "align.vertical.center"
        case .bottom: return "align.vertical.bottom"
        }
    }

    /// Where `rect` has this edge, along its axis.
    package func value(of rect: CGRect) -> Double {
        switch self {
        case .left: return rect.minX
        case .centerX: return rect.midX
        case .right: return rect.maxX
        case .top: return rect.minY
        case .centerY: return rect.midY
        case .bottom: return rect.maxY
        }
    }

    package var isHorizontal: Bool { [.left, .centerX, .right].contains(self) }
}

extension Composition {
    /// Moves each layer so its edge lines up with the same edge of `target`.
    package mutating func align(_ ids: [Layer.ID], _ edge: AlignEdge, to target: CGRect) {
        let goal = edge.value(of: target)
        for id in ids {
            guard let index = index(of: id) else { continue }
            let shift = goal - edge.value(of: layers[index].bounds)
            if edge.isHorizontal {
                layers[index].transform.position.x += shift
            } else {
                layers[index].transform.position.y += shift
            }
        }
    }

    /// Moves the layers between the outermost two so the gaps between them
    /// all come out the same, across or down.
    package mutating func distribute(_ ids: [Layer.ID], horizontally: Bool) {
        let members = ids.compactMap { id in index(of: id).map { (index: $0, bounds: layers[$0].bounds) } }
        guard members.count > 2 else { return }
        let sorted = members.sorted { horizontally ? $0.bounds.midX < $1.bounds.midX : $0.bounds.midY < $1.bounds.midY }
        let start = horizontally ? sorted.first!.bounds.minX : sorted.first!.bounds.minY
        let end = horizontally ? sorted.last!.bounds.maxX : sorted.last!.bounds.maxY
        let filled = sorted.reduce(0.0) { $0 + (horizontally ? $1.bounds.width : $1.bounds.height) }
        let gap = (end - start - filled) / Double(sorted.count - 1)
        var cursor = start
        for member in sorted {
            let current = horizontally ? member.bounds.minX : member.bounds.minY
            if horizontally {
                layers[member.index].transform.position.x += cursor - current
                cursor += member.bounds.width + gap
            } else {
                layers[member.index].transform.position.y += cursor - current
                cursor += member.bounds.height + gap
            }
        }
    }
}

extension Composition {
    package mutating func transformTogether(_ ids: [Layer.ID], fit: Bool = false, reset: Bool = false,
                                           change: (inout LayerTransform) -> Void) {
        var seen = Set<Layer.ID>()
        let indices = ids.compactMap { id -> Int? in
            guard seen.insert(id).inserted, let i = index(of: id), !isLocked(layers[i]) else { return nil }
            return i
        }
        guard let first = indices.first else { return }
        let bounds = indices.reduce(CGRect.null) { $0.union(layers[$1].bounds) }
        guard bounds.width > 0, bounds.height > 0 else { return }
        let pivot = CGPoint(x: bounds.midX, y: bounds.midY)
        let anchor = layers[first].transform
        var target = anchor
        change(&target)
        let centered = fit || reset
        let destination = centered ? CGPoint(x: size.width / 2, y: size.height / 2)
            : CGPoint(x: pivot.x + (target.position.x - anchor.position.x), y: pivot.y + (target.position.y - anchor.position.y))
        let scale = fit ? min(size.width / bounds.width, size.height / bounds.height)
            : target.uniformScale / max(0.000001, anchor.uniformScale)
        let sx = (anchor.scaleX < 0) == (target.scaleX < 0) ? scale : -scale
        let sy = (anchor.scaleY < 0) == (target.scaleY < 0) ? scale : -scale
        let sign = (sx < 0) == (sy < 0) ? 1.0 : -1.0
        let angle = target.rotation - sign * anchor.rotation
        let matrix = CGAffineTransform(translationX: destination.x, y: destination.y)
            .rotated(by: angle).scaledBy(x: sx, y: sy).translatedBy(x: -pivot.x, y: -pivot.y)
        for i in indices {
            var t = layers[i].transform
            t.position = t.position.applying(matrix)
            t.scaleX *= sx
            t.scaleY *= sy
            let rotation = sign * t.rotation + angle
            t.rotation = atan2(sin(rotation), cos(rotation))
            layers[i].transform = t
        }
    }
}
