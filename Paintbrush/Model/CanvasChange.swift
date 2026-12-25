import CoreGraphics
import Foundation

/// How changes to the canvas — resizing, cropping, turning and flipping it —
/// have moved the layers on it: where each point of the canvas went, and
/// what became of each layer's own scale and turn.
///
/// A file Easel reads may hold content it does not, such as a Pixelmator
/// Pro document's text; this is what moves that content the way the layers
/// went when the picture is written back.
package struct CanvasChange: Codable, Equatable, Sendable {
    /// Where each point of the canvas went, measured from its top left.
    package var positions = CGAffineTransform.identity
    /// What a layer's scale was multiplied by: negative where it was flipped.
    package var scaleX = 1.0
    package var scaleY = 1.0
    /// Clockwise radians added to a layer's turn, after flips reversed it.
    package var rotation = 0.0
    /// Cleared once the canvas changed in a way no transform describes, such
    /// as a perspective crop: there is no saying where anything went.
    package var isAffine = true
    package var projective: [Double]?

    package var isIdentity: Bool {
        isAffine && positions == .identity && scaleX == 1 && scaleY == 1 && rotation == 0
    }

    package var canMapPoints: Bool { isAffine || projective?.count == 9 }

    package var reversesTurns: Bool { (scaleX < 0) != (scaleY < 0) }

    package var matrix: [Double] {
        if let projective, projective.count == 9 { return projective }
        return [Double(positions.a), Double(positions.c), Double(positions.tx),
                Double(positions.b), Double(positions.d), Double(positions.ty), 0, 0, 1]
    }

    package func map(_ point: CGPoint) -> CGPoint? {
        if isAffine { return point.applying(positions) }
        guard let m = projective, m.count == 9 else { return nil }
        let w = m[6] * point.x + m[7] * point.y + m[8]
        guard abs(w) > 1e-9 else { return nil }
        let x = (m[0] * point.x + m[1] * point.y + m[2]) / w
        let y = (m[3] * point.x + m[4] * point.y + m[5]) / w
        guard x.isFinite, y.isFinite else { return nil }
        return CGPoint(x: x, y: y)
    }

    package mutating func apply(_ transform: CGAffineTransform, rotation: Double, flipX: Bool, flipY: Bool) {
        positions = positions.concatenating(transform)
        self.rotation += rotation
        if flipX {
            scaleX = -scaleX
            self.rotation = -self.rotation
        }
        if flipY {
            scaleY = -scaleY
            self.rotation = -self.rotation
        }
        if let existing = projective, existing.count == 9 {
            let affine: [Double] = [Double(transform.a), Double(transform.c), Double(transform.tx),
                                    Double(transform.b), Double(transform.d), Double(transform.ty), 0, 0, 1]
            projective = Self.multiply(affine, existing)
        }
    }

    package mutating func applyProjective(quad: [CGPoint], to newSize: CGSize) {
        guard quad.count == 4, let homography = Self.homography(from: quad, to: newSize) else {
            isAffine = false
            projective = nil
            return
        }
        projective = Self.multiply(homography, matrix)
        isAffine = false
    }

    package mutating func scale(x: Double, y: Double) {
        scaleX *= x
        scaleY *= y
    }

    package func applied(to placement: LayerTransform) -> LayerTransform {
        LayerTransform(
            position: placement.position.applying(positions),
            scaleX: placement.scaleX * scaleX, scaleY: placement.scaleY * scaleY,
            rotation: (reversesTurns ? -placement.rotation : placement.rotation) + rotation
        )
    }

    package func since(_ earlier: CanvasChange) -> CanvasChange {
        var change = CanvasChange()
        change.scaleX = scaleX / earlier.scaleX
        change.scaleY = scaleY / earlier.scaleY
        change.rotation = rotation - (change.reversesTurns ? -earlier.rotation : earlier.rotation)
        if isAffine && earlier.isAffine {
            change.positions = earlier.positions.inverted().concatenating(positions)
            change.isAffine = true
            return change
        }
        guard canMapPoints, earlier.canMapPoints, let inv = Self.invert(earlier.matrix) else {
            change.isAffine = false
            return change
        }
        let delta = Self.multiply(matrix, inv)
        if abs(delta[6]) < 1e-9, abs(delta[7]) < 1e-9, abs(delta[8]) > 1e-9 {
            let s = delta[8]
            change.positions = CGAffineTransform(
                a: delta[0] / s, b: delta[3] / s, c: delta[1] / s, d: delta[4] / s, tx: delta[2] / s, ty: delta[5] / s
            )
            change.isAffine = true
        } else {
            change.isAffine = false
            change.projective = delta
        }
        return change
    }

    private static func homography(from quad: [CGPoint], to size: CGSize) -> [Double]? {
        let sx = quad[0].x - quad[1].x + quad[2].x - quad[3].x
        let sy = quad[0].y - quad[1].y + quad[2].y - quad[3].y
        var g = 0.0, h = 0.0
        if abs(sx) > 1e-9 || abs(sy) > 1e-9 {
            let dx1 = quad[1].x - quad[2].x, dx2 = quad[3].x - quad[2].x
            let dy1 = quad[1].y - quad[2].y, dy2 = quad[3].y - quad[2].y
            let denom = dx1 * dy2 - dx2 * dy1
            if abs(denom) > 1e-12 {
                g = (sx * dy2 - dx2 * sy) / denom
                h = (dx1 * sy - sx * dy1) / denom
            }
        }
        let a = quad[1].x - quad[0].x + g * quad[1].x
        let b = quad[3].x - quad[0].x + h * quad[3].x
        let c = quad[0].x
        let d = quad[1].y - quad[0].y + g * quad[1].y
        let e = quad[3].y - quad[0].y + h * quad[3].y
        let f = quad[0].y
        guard let inv = invert([a, b, c, d, e, f, g, h, 1]) else { return nil }
        return [
            inv[0] * size.width, inv[1] * size.width, inv[2] * size.width,
            inv[3] * size.height, inv[4] * size.height, inv[5] * size.height,
            inv[6], inv[7], inv[8],
        ]
    }

    private static func multiply(_ a: [Double], _ b: [Double]) -> [Double] {
        var out = [Double](repeating: 0, count: 9)
        for row in 0..<3 {
            for col in 0..<3 {
                out[row * 3 + col] = a[row * 3] * b[col] + a[row * 3 + 1] * b[3 + col] + a[row * 3 + 2] * b[6 + col]
            }
        }
        return out
    }

    private static func invert(_ m: [Double]) -> [Double]? {
        let c00 = m[4] * m[8] - m[5] * m[7]
        let c01 = m[5] * m[6] - m[3] * m[8]
        let c02 = m[3] * m[7] - m[4] * m[6]
        let det = m[0] * c00 + m[1] * c01 + m[2] * c02
        guard abs(det) > 1e-12 else { return nil }
        return [
            c00 / det, (m[2] * m[7] - m[1] * m[8]) / det, (m[1] * m[5] - m[2] * m[4]) / det,
            c01 / det, (m[0] * m[8] - m[2] * m[6]) / det, (m[2] * m[3] - m[0] * m[5]) / det,
            c02 / det, (m[1] * m[6] - m[0] * m[7]) / det, (m[0] * m[4] - m[1] * m[3]) / det,
        ]
    }
}
