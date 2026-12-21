import CoreGraphics
import Foundation

package struct RecordedAction: Equatable, Codable, Sendable {
    private enum Step: Equatable, Codable, Sendable {
        case create(Creation, UUID, UUID)
        case focus(UUID?)
        case selection(RecordedSelection?, CGSize)
        case invertSelection
        case remove(UUID)
        case reorder(Int, rows: Bool)
        case folder(UUID, String, Double, LayerBlendMode?, Bool)
        case visibility(Bool)
        case clipped(Bool)
        case rename(String)
        case adjustment(LayerFilter)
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

    package enum Creation: Equatable, Codable, Sendable {
        case blank, duplicate, group
        case adjustment(LayerFilter.Kind)
    }

    private struct Peer: Codable, Equatable, Sendable {
        let offset: Int
        let adjustment: Bool
        let sameGroup: Bool
    }

    private var peers: [UUID: Peer]?
    private var steps: [Step] = []
    private var origin: UUID?
    private var created: [UUID] {
        steps.compactMap { if case .create(_, _, let id) = $0 { return id }; return nil }
    }

    package var count: Int {
        steps.reduce(0) { total, step in
            if case .focus = step { return total }
            return total + 1
        }
    }

    package init() {}

    package init(recording root: UUID, in document: Composition) {
        guard let index = document.index(of: root) else { return }
        origin = root
        var layers: [UUID: Peer] = [:]
        for (i, layer) in document.layers.enumerated() where i != index {
            layers[layer.id] = Peer(offset: i - index, adjustment: layer.isAdjustment,
                                    sameGroup: document.layers[index].groupID == layer.groupID)
        }
        peers = layers
    }

    package func finished() -> RecordedAction {
        var used = Set<UUID>()
        for step in steps {
            switch step {
            case .focus(let id?): used.insert(id)
            case .create(_, let parent, _): used.insert(parent)
            default: break
            }
        }
        var copy = self
        copy.peers = peers?.filter { used.contains($0.key) }
        if copy.peers?.isEmpty == true { copy.peers = nil }
        return copy
    }

    package var acceptsFlatImages: Bool { editsLayers && peers == nil }

    package var editsLayers: Bool {
        steps.contains {
            switch $0 {
            case .selection, .invertSelection, .focus: return false
            default: return true
            }
        }
    }

    package mutating func recordSelection(from old: Selection?, to new: Selection?, canvas: CGSize) {
        guard old != new else { return }
        if let old, let new, old.shape == new.shape, old.isInverted != new.isInverted {
            steps.append(.invertSelection)
        } else {
            let step = Step.selection(new.map(RecordedSelection.init), canvas)
            if case .selection = steps.last { steps[steps.count - 1] = step }
            else { steps.append(step) }
        }
    }

    package func tracks(_ id: UUID, root: UUID?) -> Bool {
        guard let root else { return false }
        return id == root || peers?[id] != nil || created.contains(id)
    }

    package mutating func create(_ kind: Creation, id: UUID, above parent: UUID?, root: UUID?) {
        guard let root, let parent, tracks(parent, root: root), !created.contains(id) else { return }
        origin = root
        steps.append(.create(kind, parent, id))
    }

    package mutating func recordMove(_ id: UUID, by offset: Int, rows: Bool, root: UUID?) {
        guard tracks(id, root: root), offset != 0 else { return }
        focus(id == root ? nil : id)
        steps.append(.reorder(offset, rows: rows))
    }

    package mutating func removeCreated(_ id: UUID) {
        if created.contains(id) { steps.append(.remove(id)) }
    }

    private mutating func focus(_ id: UUID?) {
        let next = id == origin ? nil : id
        for step in steps.reversed() {
            if case .focus(let current) = step {
                if current != next { steps.append(.focus(next)) }
                return
            }
        }
        if let next { steps.append(.focus(next)) }
    }

    package mutating func record(from before: Composition, to after: Composition, root: UUID) {
        guard before.size == after.size else { return }
        let additions = created
        let tracked = Set(additions)
        var updated: [UUID: Layer] = [:]
        for layer in after.layers { updated[layer.id] = layer }
        for old in before.layers {
            let id = old.id
            guard id == root || peers?[id] != nil || tracked.contains(id) else { continue }
            if let new = updated[id], old != new {
                var changes = RecordedAction()
                changes.record(from: old, to: new)
                if !changes.steps.isEmpty {
                    focus(id == root ? nil : id)
                    for step in changes.steps { append(step) }
                }
            }
        }
        for id in additions {
            if let old = before.group(id), let new = after.group(id),
                      old.opacity != new.opacity || old.blendMode != new.blendMode || old.isVisible != new.isVisible || old.name != new.name {
                append(.folder(id, new.name, new.opacity, new.blendMode, new.isVisible))
            }
        }
    }

    package mutating func record(_ operation: RecordedFill.Operation, canvas: CGSize, selection: Selection?, on id: UUID? = nil) {
        focus(origin == nil ? nil : id)
        append(.paint(RecordedFill(operation: operation, canvas: canvas, clip: selection.map(RecordedSelection.init))))
    }

    package mutating func record(_ stroke: RecordedStroke, on id: UUID? = nil) {
        focus(origin == nil ? nil : id)
        append(.brush(stroke))
    }
    package mutating func record(from old: Layer, to new: Layer) {
        guard old.id == new.id else { return }
        if old.name != new.name { append(.rename(new.name)) }
        if old.isVisible != new.isVisible { append(.visibility(new.isVisible)) }
        if old.isClipped != new.isClipped { append(.clipped(new.isClipped)) }
        if old.adjustment != new.adjustment, let adjustment = new.adjustment { append(.adjustment(adjustment)) }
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
        guard acceptsFlatImages, !ImageCodec.isReadSmaller(data) else { throw ImageCodec.Failure.unwritable }
        let image = try ImageCodec.decode(data)
        var document = Composition(image: image, name: "")
        guard fits(document.size, targets: 1) else { throw ImageCodec.Failure.unwritable }
        let root = document.layers[0].id
        replay(on: root, in: &document)
        return try ImageCodec.encode(CompositionRenderer.render(document), as: .png)
    }

    private mutating func append(_ step: Step) {
        // Consecutive events from a single slider or drag are one step.
        switch (steps.last, step) {
        case let (.folder(id, _, _, _, _), .folder(next, _, _, _, _)) where id == next:
            steps[steps.count - 1] = step
        case (.adjustment, .adjustment), (.opacity, .opacity), (.fill, .fill), (.blend, .blend), (.filters, .filters), (.effects, .effects):
            steps[steps.count - 1] = step
        case let (.move(x, y), .move(dx, dy)): steps[steps.count - 1] = .move(x + dx, y + dy)
        case let (.scale(x, y), .scale(dx, dy)): steps[steps.count - 1] = .scale(x * dx, y * dy)
        case let (.rotate(a), .rotate(b)): steps[steps.count - 1] = .rotate(a + b)
        default: steps.append(step)
        }
    }

    package func apply(to layer: inout Layer, canvas: CGSize? = nil) {
        guard !layer.isLocked else { return }
        var result = layer
        var changedType = false
        for step in steps {
            switch step {
            case .create, .focus, .remove, .folder, .selection, .invertSelection, .reorder: continue
            case .visibility(let value): result.isVisible = value
            case .clipped(let value): result.isClipped = value
            case .rename(let name): result.name = name
            case .adjustment(var filter):
                guard let existing = result.adjustment else { continue }
                filter.id = existing.id
                result.adjustment = filter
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

    private func fits(_ size: CGSize, targets: Int) -> Bool {
        var images = 0, folders = 0
        for step in steps {
            switch step {
            case .create(.group, _, _): folders += 1
            case .create: images += 1
            default: break
            }
        }
        guard targets > 0 else { return true }
        return folders <= 128 && images + folders <= 4096 / targets &&
            Double(images) * Double(targets) * size.width * size.height <= 268435456
    }

    private func replay(on root: UUID, peers resolved: [UUID: UUID] = [:], in document: inout Composition) {
        var targets = resolved
        if let origin { targets[origin] = root }
        var active: UUID? = root
        var edits = RecordedAction()
        func flush() {
            defer { edits = RecordedAction() }
            guard !edits.steps.isEmpty, let active, let index = document.index(of: active),
                  !document.isLocked(document.layers[index]) else { return }
            let size = document.size
            edits.apply(to: &document.layers[index], canvas: size)
        }
        for step in steps {
            switch step {
            case .selection, .invertSelection: continue
            case .focus(let id):
                flush()
                active = id == nil ? root : id.flatMap { targets[$0] }
            case .create(let kind, let parent, let id):
                flush()
                guard targets[id] == nil, let base = targets[parent], let layer = document[base], !document.isLocked(layer) else { continue }
                switch kind {
                case .duplicate:
                    targets[id] = document.duplicate(base)
                case .blank, .adjustment:
                    let added: Layer
                    if case .adjustment(let kind) = kind { added = document.adjustmentLayer(kind) }
                    else { added = document.emptyLayer(inheritPrecision: true) }
                    document.insert(added, above: base)
                    targets[id] = added.id
                case .group:
                    let folder = LayerGroup(name: document.nextGroupName(), parentID: layer.groupID)
                    document.groups.append(folder)
                    document[base]?.groupID = folder.id
                    targets[id] = folder.id
                }
            case .folder(let id, let name, let opacity, let mode, let visible):
                flush()
                guard let target = targets[id], let index = document.groups.firstIndex(where: { $0.id == target }) else { continue }
                document.groups[index].name = name
                document.groups[index].opacity = min(1, max(0, opacity))
                document.groups[index].blendMode = mode
                document.groups[index].isVisible = visible
            case .reorder(let offset, let rows):
                flush()
                guard let active, let layer = document[active], !document.isLocked(layer) else { continue }
                if rows {
                    let list = document.layerListRows
                    guard let index = list.firstIndex(where: { $0.id == active }) else { continue }
                    let position = min(list.count - 1, max(0, index + min(list.count, max(-list.count, offset))))
                    if position != index {
                        document.moveLayer(fromRow: index, toRow: position > index ? position + 1 : position)
                    }
                } else {
                    let limit = document.layers.count + document.groups.count * 2
                    document.move(active, by: min(limit, max(-limit, offset)))
                }
            case .remove(let id):
                flush()
                guard resolved[id] == nil, let target = targets[id], target != root, document[target] != nil else { continue }
                document[target] = nil
            default: edits.steps.append(step)
            }
        }
        flush()
    }

    func play(on id: UUID, batch: Bool, in document: inout Composition, selection: inout Selection?) {
        let outputs = Set(created)
        let inputs = document.layers.filter { (!batch && peers == nil) || !outputs.contains($0.id) }
        let source = outputs.contains(id) ? origin : id
        var reserved = Set<UUID>()
        if batch {
            if let source { reserved.insert(source) }
            if let peers {
                reserved.formUnion(peers.keys)
                if let origin { reserved.insert(origin) }
            }
        }
        func eligible(_ layer: Layer) -> Bool {
            !reserved.contains(layer.id) && !document.isLocked(layer)
                && (!batch || (layer.isVisible && document.ancestors(of: layer.groupID).allSatisfy(\.isVisible)))
        }
        var targets: [(UUID, [UUID: UUID])] = []
        // Resolve the whole stack before a replay can insert or reorder its layers.
        for (index, layer) in inputs.enumerated() where batch || layer.id == id {
            guard !layer.isAdjustment, eligible(layer) else { continue }
            var resolved: [UUID: UUID] = [:]
            if let peers {
                for (key, peer) in peers {
                    let other: Layer
                    if layer.id == origin {
                        guard let original = document[key] else { break }
                        other = original
                    } else {
                        let (position, overflow) = index.addingReportingOverflow(peer.offset)
                        guard !overflow, inputs.indices.contains(position) else { break }
                        other = inputs[position]
                        guard (layer.groupID == other.groupID) == peer.sameGroup else { break }
                    }
                    guard other.id != layer.id, other.isAdjustment == peer.adjustment, eligible(other) else { break }
                    resolved[key] = other.id
                }
                guard resolved.count == peers.count, Set(resolved.values).count == peers.count else { continue }
                reserved.insert(layer.id)
                reserved.formUnion(resolved.values)
            }
            targets.append((layer.id, resolved))
        }
        guard !targets.isEmpty, fits(document.size, targets: targets.count) else { return }
        for step in steps {
            switch step {
            case .selection(let clip, let canvas):
                if let clip {
                    guard let scaled = clip.selection(from: canvas, to: document.size) else { continue }
                    selection = scaled
                } else { selection = nil }
            case .invertSelection: selection?.isInverted.toggle()
            default: break
            }
        }
        if editsLayers {
            for (target, resolved) in targets { replay(on: target, peers: resolved, in: &document) }
        }
    }
}

extension Composition {
    package mutating func playAction(on id: UUID, batch: Bool) {
        var selection: Selection?
        playAction(on: id, batch: batch, selection: &selection)
    }

    package mutating func playAction(on id: UUID, batch: Bool, selection: inout Selection?) {
        guard let action = recordedAction else { return }
        action.play(on: id, batch: batch, in: &self, selection: &selection)
    }
}
