import CoreGraphics
import Foundation

package struct RecordedAction: Equatable, Codable, Sendable {
    private enum Step: Equatable, Codable, Sendable {
        case brush(RecordedStroke)
        case paint(RecordedFill)
        case opacity(Double)
        case fill(Double)
        case blend(LayerBlendMode)
        case move(Double, Double)
        case scale(Double, Double)
        case rotate(Double)
        case filters([LayerFilter])
        case effects([LayerEffect])
        case typography(Typography)
        case maskEnabled(Bool)
        case filterMaskEnabled(Bool)
    }

    private struct Typography: Equatable, Codable, Sendable {
        struct Span: Equatable, Codable, Sendable {
            var start: Int
            var end: Int
            var before: TextRun.Style
            var after: TextRun.Style
        }

        var before: TextContent
        var after: TextContent
        var spans: [Span] = []
        var characterCount: Int

        init(_ old: TextContent, _ new: TextContent) {
            before = old
            after = new
            before.string = ""
            after.string = ""
            before.runs = nil
            after.runs = nil
            characterCount = old.string.count
            guard old.runs != new.runs else { return }
            let left = old.unitStyles, right = new.unitStyles
            var offset = 0
            for (index, character) in old.string.enumerated() {
                defer { offset += character.utf16.count }
                let a = left[offset], b = right[offset]
                guard a != b else { continue }
                if let last = spans.last, last.end == index, last.before == a, last.after == b {
                    spans[spans.count - 1].end += 1
                } else {
                    spans.append(Span(start: index, end: index + 1, before: a, after: b))
                }
            }
        }

        func apply(to text: inout TextContent) {
            func copy<Value: Equatable>(_ key: WritableKeyPath<TextContent, Value>) {
                if before[keyPath: key] != after[keyPath: key] { text[keyPath: key] = after[keyPath: key] }
            }
            copy(\.design)
            copy(\.fontName)
            copy(\.isBold)
            copy(\.isItalic)
            copy(\.fontSize)
            copy(\.color)
            copy(\.alignment)
            copy(\.tracking)
            copy(\.lineSpacing)
            copy(\.usesKerning)
            copy(\.boxWidth)
            copy(\.outline)
            copy(\.background)
            guard !spans.isEmpty else { return }
            var styles = text.unitStyles
            var index = 0, offset = 0
            for (position, character) in text.string.enumerated() {
                defer { offset += character.utf16.count }
                while index < spans.count && spans[index].end <= position {
                    if spans[index].start == 0 && spans[index].end == characterCount { break }
                    index += 1
                }
                guard index < spans.count else { break }
                let span = spans[index]
                guard position >= span.start else { continue }
                var style = styles[offset]
                func transfer<Value: Equatable>(_ key: WritableKeyPath<TextRun.Style, Value>) {
                    if span.before[keyPath: key] != span.after[keyPath: key] { style[keyPath: key] = span.after[keyPath: key] }
                }
                transfer(\.color)
                transfer(\.fontName)
                transfer(\.sizeScale)
                transfer(\.isBold)
                transfer(\.isItalic)
                transfer(\.isUnderlined)
                transfer(\.kerning)
                transfer(\.baselineShift)
                for unit in offset..<(offset + character.utf16.count) { styles[unit] = style }
            }
            text.runs = TextContent.runs(from: styles)
        }
    }

    private var steps: [Step] = []
    package var count: Int { steps.count }
    package init() {}

    package mutating func record(_ operation: RecordedFill.Operation, canvas: CGSize, selection: Selection?) {
        append(.paint(RecordedFill(operation: operation, canvas: canvas, clip: selection.map(RecordedSelection.init))))
    }

    package mutating func record(_ stroke: RecordedStroke) {
        append(.brush(stroke))
    }

    package mutating func record(from old: Layer, to new: Layer) {
        guard old.id == new.id, !old.isAdjustment else { return }
        if let before = old.text, let after = new.text, before != after, before.string.utf16.elementsEqual(after.string.utf16) {
            append(.typography(Typography(before, after)))
        }
        if let before = old.mask, let after = new.mask, before.isEnabled != after.isEnabled {
            append(.maskEnabled(after.isEnabled))
        }
        if let before = old.filterMask, let after = new.filterMask, before.isEnabled != after.isEnabled {
            append(.filterMaskEnabled(after.isEnabled))
        }
        if old.opacity != new.opacity { append(.opacity(new.opacity)) }
        if old.fillOpacity != new.fillOpacity { append(.fill(new.fillOpacity)) }
        if old.blendMode != new.blendMode { append(.blend(new.blendMode)) }
        if old.filters != new.filters { append(.filters(new.filters)) }
        if old.effects != new.effects { append(.effects(new.effects)) }
        guard old.image === new.image else { return }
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
        apply(to: &document.layers[0], canvas: document.size)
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

    package func apply(to layer: inout Layer, canvas: CGSize? = nil) {
        guard !layer.isLocked, !layer.isAdjustment else { return }
        var result = layer
        var changedType = false
        for step in steps {
            switch step {
            case .paint(let fill):
                fill.apply(to: &result, canvas: canvas ?? layer.image.size)
            case .brush(let stroke):
                stroke.apply(to: &result, canvas: canvas ?? layer.image.size)
            case .typography(let change):
                if var text = result.text {
                    change.apply(to: &text)
                    result.text = text
                    changedType = true
                }
            case .maskEnabled(let enabled): result.mask?.isEnabled = enabled
            case .filterMaskEnabled(let enabled): result.filterMask?.isEnabled = enabled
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
        if changedType, let text = result.text, text != layer.text {
            result.image = LayerImage(TextRenderer.render(text))
        }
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
            action.apply(to: &layers[index], canvas: size)
        }
    }
}
