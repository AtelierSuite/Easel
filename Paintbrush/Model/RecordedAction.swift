import CoreGraphics
import Foundation

package struct RecordedAction: Equatable, Codable, Sendable {
    private enum Step: Equatable, Codable, Sendable {
        case opacity(Double)
        case fill(Double)
        case blend(LayerBlendMode)
        case move(Double, Double)
        case scale(Double, Double)
        case rotate(Double)
        case filters([LayerFilter])
        case effects([LayerEffect])
    }

    private var steps: [Step] = []
    package var count: Int { steps.count }
    package init() {}

    package mutating func record(from old: Layer, to new: Layer) {
        guard old.id == new.id, !old.isAdjustment, old.image === new.image else { return }
        if old.opacity != new.opacity { append(.opacity(new.opacity)) }
        if old.fillOpacity != new.fillOpacity { append(.fill(new.fillOpacity)) }
        if old.blendMode != new.blendMode { append(.blend(new.blendMode)) }
        if old.filters != new.filters { append(.filters(new.filters)) }
        if old.effects != new.effects { append(.effects(new.effects)) }
        let a = old.transform, b = new.transform
        if a.position != b.position { append(.move(b.position.x - a.position.x, b.position.y - a.position.y)) }
        if a.rotation != b.rotation { append(.rotate(b.rotation - a.rotation)) }
        if (a.scaleX != b.scaleX || a.scaleY != b.scaleY), a.scaleX != 0, a.scaleY != 0 {
            append(.scale(b.scaleX / a.scaleX, b.scaleY / a.scaleY))
        }
    }

    package func png(from data: Data) throws -> Data {
        guard count > 0, !ImageCodec.isReadSmaller(data) else { throw ImageCodec.Failure.unwritable }
        let image = try ImageCodec.decode(data)
        var document = Composition(image: image, name: "")
        apply(to: &document.layers[0])
        return try ImageCodec.encode(CompositionRenderer.render(document), as: .png)
    }

    private mutating func append(_ step: Step) {
        // Consecutive events from a single slider or drag are one step.
        switch (steps.last, step) {
        case (.opacity, .opacity), (.fill, .fill), (.blend, .blend), (.filters, .filters), (.effects, .effects):
            steps[steps.count - 1] = step
        case let (.move(x, y), .move(dx, dy)): steps[steps.count - 1] = .move(x + dx, y + dy)
        case let (.scale(x, y), .scale(dx, dy)): steps[steps.count - 1] = .scale(x * dx, y * dy)
        case let (.rotate(a), .rotate(b)): steps[steps.count - 1] = .rotate(a + b)
        default: steps.append(step)
        }
    }

    package func apply(to layer: inout Layer) {
        guard !layer.isLocked, !layer.isAdjustment else { return }
        var result = layer
        for step in steps {
            switch step {
            case .opacity(let value): result.opacity = min(1, max(0, value))
            case .fill(let value): result.fillOpacity = min(1, max(0, value))
            case .blend(let value): result.blendMode = value
            case .move(let x, let y):
                result.transform.position.x += x
                result.transform.position.y += y
            case .rotate(let angle): result.transform.rotation += angle
            case .scale(let x, let y):
                result.transform.scaleX *= x
                result.transform.scaleY *= y
            case .filters(let filters):
                result.filters = filters.map { var value = $0; value.id = UUID(); return value }
            case .effects(let effects):
                result.effects = effects.map { var value = $0; value.id = UUID(); return value }
            }
        }
        let t = result.transform
        guard t.rotation.isFinite, abs(t.position.x) <= 1000000, abs(t.position.y) <= 1000000,
              (0.00001...10000).contains(abs(t.scaleX)), (0.00001...10000).contains(abs(t.scaleY)) else { return }
        layer = result
    }
}

extension Composition {
    package mutating func playAction(on id: UUID, batch: Bool) {
        guard let action = recordedAction else { return }
        for index in layers.indices {
            let layer = layers[index]
            guard !isLocked(layer) else { continue }
            if batch {
                guard layer.id != id, layer.isVisible, ancestors(of: layer.groupID).allSatisfy(\.isVisible) else { continue }
            } else if layer.id != id { continue }
            action.apply(to: &layers[index])
        }
    }
}
