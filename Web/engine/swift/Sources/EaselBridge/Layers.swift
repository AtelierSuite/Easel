import CoreGraphics
import Foundation
import Paintbrush

/// The Layers inspector's actions, as EditorState does them. Each answers
/// the layer or group to pick next, if that changes.
enum LayerActions {
    static func perform(
        _ request: [String: Any], in composition: inout Composition, selection: Selection?, payload: Data?
    ) throws -> UUID? {
        let id = (request["layer"] as? String).flatMap(UUID.init(uuidString:))
        let group = (request["group"] as? String).flatMap(UUID.init(uuidString:))
        switch request["action"] as? String {
        case "precisionAdjust", "precisionReset":
            let layer = try unlocked(id, in: composition)
            guard let source = layer.image.precision,
                  let image = source.adjusting(width: layer.image.width, height: layer.image.height,
                                               delta: request["delta"] as? Double ?? 0, channel: request["channel"] as? Int,
                                               reset: request["action"] as? String == "precisionReset")
            else { throw PSDReader.Failure.unsupported }
            composition[layer.id]?.image = image
        case "rawDarker", "rawBrighter", "rawCooler", "rawWarmer", "rawReset":
            let layer = try unlocked(id, in: composition)
            guard var settings = layer.image.rawSource else { throw BayerDNG.Failure.unsupported }
            switch request["action"] as? String {
            case "rawDarker": settings.exposure = max(-5, settings.exposure - 0.5)
            case "rawBrighter": settings.exposure = min(5, settings.exposure + 0.5)
            case "rawCooler": settings.temperature = max(2200, (settings.temperature ?? 5500) - 500)
            case "rawWarmer": settings.temperature = min(11000, (settings.temperature ?? 5500) + 500)
            default: settings.exposure = 0; settings.temperature = nil
            }
            let image = try BayerDNG.develop(settings)
            guard image.size == layer.image.size else { throw BayerDNG.Failure.unsupported }
            composition[layer.id]?.image = image
        case "autoNoise", "saveFilters", "replayFilters", "batchFilters":
            if let id, let action = request["action"] as? String { composition.runFilters(action, on: id) }
        case "removeBackground":
            let layer = try unlocked(id, in: composition)
            guard !layer.isAdjustment, layer.mask == nil else { throw ObjectSelector.Failure.notHere }
            let mask = try ObjectSelector.subjects(of: layer, in: composition)
            let size = composition.size
            composition[layer.id]?.mask = LayerMask.revealing(Selection(shape: .mask(mask)), of: layer, canvasSize: size)
        case "trace":
            let layer = try unlocked(id, in: composition)
            guard !layer.isAdjustment else { return nil }
            let image = layer.rasterized(in: composition.size).image.cgImage
            let paths = ImageTracer.trace(image, colors: min(32, max(1, request["colors"] as? Int ?? 8)))
            guard !paths.isEmpty else { throw ObjectSelector.Failure.nothingFound }
            let traced = Layer.vector(paths, name: String(localized: "Trace.LayerName \(layer.name)"))
            composition.insert(traced, above: layer.id)
            composition[layer.id]?.isVisible = false
            return traced.id
        case "saveSlice":
            if let selection { composition.saveSlice(selection, name: request["name"] as? String ?? "") }
        case "deleteSlice":
            composition.slices.removeAll { $0.id.uuidString == request["id"] as? String }
        case "saveChannel":
            if let selection { composition.saveChannel(selection, name: request["name"] as? String ?? "", spot: request["spot"].map { Painting.color($0) }) }
        case "renameChannel":
            if let key = request["id"] as? String, let name = request["name"] as? String {
                composition.renameChannel(key, to: name)
            }
        case "deleteChannel":
            composition.channels.removeAll { $0.id.uuidString == request["id"] as? String }
        case "manage":
            let key = request["id"] as? String
            let name = request["name"] as? String
            if let index = composition.layerComps.firstIndex(where: { $0.id.uuidString == key }) {
                if let name { composition.layerComps[index].name = name }
                else { composition.layerComps.remove(at: index) }
            } else if let index = composition.artboards.firstIndex(where: { $0.id.uuidString == key }) {
                if let name { composition.artboards[index].name = name }
                else { composition.artboards.remove(at: index) }
            }
        case "addFilterMask":
            let layer = try unlocked(id, in: composition)
            guard layer.filterMask == nil else { return nil }
            let size = composition.size
            composition[layer.id]?.filterMask = selection.map { LayerMask.revealing($0, of: layer, canvasSize: size) }
                ?? .revealingAll(size: layer.image.size)
        case "relink":
            let source = try unlocked(id, in: composition)
            guard let name = source.missingLink?.fileName, let payload else { return nil }
            let bytes = [UInt8](payload)
            for layer in composition.layers where layer.missingLink?.fileName == name {
                guard !composition.isLocked(layer), let updated = PSDSmartObjects.relinked(layer, file: bytes) else {
                    throw Bridge.Failure(message: String(localized: "Error.LinkedFileUnreadable"))
                }
                composition[layer.id] = updated
            }
        case "textRun":
            var layer = try unlocked(id, in: composition)
            guard var text = layer.text, let start = request["start"] as? Int, let count = request["length"] as? Int,
                  start >= 0, count > 0, start <= text.string.utf16.count - count else { return nil }
            let range = (text.string as NSString).rangeOfComposedCharacterSequences(for: NSRange(location: start, length: count))
            if request["clear"] as? Bool == true { text.clearStyle(range) }
            else {
                text.restyle(range) { style in
                    if let script = request["script"] as? String { style.setScript(script) }
                    if let font = request["fontName"] as? String {
                        let family = font.trimmingCharacters(in: .whitespacesAndNewlines)
                        style.fontName = family.isEmpty ? nil : String(family.prefix(256))
                    }
                    if let shift = request["baseline"] as? Double { style.baselineShift = shift == 0 ? nil : max(-1, min(1, shift)) }
                    if let spacing = request["kerning"] as? Double { style.kerning = spacing == 0 ? nil : max(-0.3, min(1, spacing)) }
                    if let bold = request["bold"] as? Bool { style.isBold = bold }
                    if let italic = request["italic"] as? Bool { style.isItalic = italic }
                    if let underline = request["underline"] as? Bool { style.isUnderlined = underline }
                    if let color = request["color"] { style.color = Painting.color(color) }
                    if let size = request["size"] as? Double { style.sizeScale = min(8, max(0.1, size)) }
                }
            }
            layer.text = text
            layer.image = LayerImage(TextRenderer.render(text))
            composition[layer.id] = layer
        case "capture":
            let comp = composition.layerComp(named: composition.nextLayerCompName())
            composition.layerComps.append(comp)
        case "updateComp":
            if let index = composition.layerComps.firstIndex(where: { $0.id.uuidString == request["id"] as? String }) {
                let old = composition.layerComps[index]
                var replacement = composition.layerComp(named: old.name)
                replacement.id = old.id
                composition.layerComps[index] = replacement
            }
        case "applyComp":
            if let comp = composition.layerComps.first(where: { $0.id.uuidString == request["id"] as? String }) {
                composition = composition.applying(comp)
            }
        case "board":
            let rect = selection?.bounds(in: composition.size) ?? CGRect(origin: .zero, size: composition.size)
            if !rect.isEmpty {
                let board = Artboard(name: composition.nextArtboardName(), rect: rect)
                composition.artboards.append(board)
            }
        case "guide":
            guard let axis = (request["axis"] as? String).flatMap(LineAxis.init(rawValue:)),
                  let position = request["position"] as? Double, position >= 0,
                  position <= (axis == .vertical ? composition.size.width : composition.size.height) else { return nil }
            composition.guides.append(Guide(axis: axis, position: position))
        case "clearGuides":
            composition.guides.removeAll()
        case "swatch":
            let color = Painting.color(request["color"])
            if !composition.swatches.contains(color) { composition.swatches.append(color) }
        case "style":
            var layer = try unlocked(id, in: composition)
            guard !layer.isAdjustment else { return nil }
            let kind = request["kind"] as? String ?? ""
            let value = request["value"] as? Double
            if let effect = LayerEffect.Kind(rawValue: kind), request["effect"] as? Bool == true {
                layer.effects.append(LayerEffect(kind: effect))
            } else if let preset = FilterPreset(rawValue: kind), request["look"] as? Bool == true {
                var filter = LayerFilter(kind: .look)
                filter.lookPreset = preset
                layer.filters.append(filter)
            } else if let filter = LayerFilter.Kind(rawValue: kind) {
                layer.filters.append(LayerFilter(kind: filter))
            } else if let index = request["filterIndex"] as? Int, layer.filters.indices.contains(index) {
                if request["remove"] as? Bool == true {
                    layer.filters.remove(at: index)
                } else if let value, request["field"] == nil, request["parameter"] == nil {
                    layer.filters[index] = layer.filters[index].withoutPhotoshopSettings
                    let range = layer.filters[index].kind.amountRange
                    layer.filters[index].amount = min(range.upperBound, max(range.lowerBound, value))
                } else {
                    StyleControls.apply(request, to: &layer.filters[index])
                }
            } else if let index = request["effectIndex"] as? Int, layer.effects.indices.contains(index) {
                if request["remove"] as? Bool == true { layer.effects.remove(at: index) }
                else if let value, request["field"] == nil { layer.effects[index].opacity = min(1, max(0, value)) }
                else { StyleControls.apply(request, to: &layer.effects[index]) }
            }
            composition[layer.id] = layer
        case "add":
            let layer = composition.emptyLayer(inheritPrecision: true)
            composition.insert(layer, above: id)
            return layer.id
        case "addAdjustment":
            guard let kind = (request["kind"] as? String).flatMap(LayerFilter.Kind.init(rawValue:)) else { return nil }
            let layer = composition.adjustmentLayer(kind)
            composition.insert(layer, above: id)
            return layer.id
        case "addImage":
            guard let payload else { throw Bridge.Failure(message: String(localized: "Error.ImportFailed")) }
            let filename = request["name"] as? String ?? ""
            let image: LayerImage
            if filename.lowercased().hasSuffix(".dng") {
                image = try BayerDNG.develop(.init(data: payload))
            } else {
                image = LayerImage(try ImageCodec.decode(payload))
            }
            let name = (filename as NSString).deletingPathExtension
            var layer = composition.layer(showing: image.cgImage, named: name.isEmpty ? composition.emptyLayer().name : name)
            layer.image = image
            composition.insert(layer, above: id)
            return layer.id
        case "duplicate":
            guard let id else { return nil }
            return composition.duplicate(id)
        case "delete":
            guard let id, composition.layers.count > 1, let index = composition.index(of: id) else { return nil }
            composition[id] = nil
            return composition.layers[max(0, min(index - 1, composition.layers.count - 1))].id
        case "mergeDown":
            guard let id, composition.canMergeDown(id) else { return nil }
            return composition.mergeDown(id)
        case "flatten":
            guard composition.layers.count > 1 else { return nil }
            return composition.flatten()
        case "convertSmartObject":
            if let group {
                let members = composition.layers(in: group)
                guard !members.contains(where: { composition.isLocked($0) }) else {
                    throw Bridge.Failure(message: String(localized: "Error.LayerLocked"))
                }
                return composition.convertToSmartObject(members.map(\.id), replacingGroup: group)
            }
            let layer = try unlocked(id, in: composition)
            guard !layer.isAdjustment, !layer.isSmartObject else { return nil }
            return composition.convertToSmartObject([layer.id])
        case "moveFilter":
            var layer = try unlocked(id, in: composition)
            guard let from = request["from"] as? Int, let to = request["to"] as? Int,
                  layer.filters.indices.contains(from), layer.filters.indices.contains(to) else { return nil }
            let filter = layer.filters.remove(at: from)
            layer.filters.insert(filter, at: to)
            composition[layer.id] = layer
        case "rasterize":
            let layer = try unlocked(id, in: composition)
            composition.rasterize(layer.id)
            return nil
        case "moveBy":
            guard let id, let offset = request["offset"] as? Int else { return nil }
            let limit = composition.layers.count + 2 * composition.groups.count
            composition.move(id, by: min(limit, max(-limit, offset)))
            return nil
        case "moveRow":
            guard let from = request["from"] as? Int, let to = request["to"] as? Int,
                  (0...composition.layerListRows.count).contains(to) else { return nil }
            composition.moveLayer(fromRow: from, toRow: to)
            return nil
        case "clip":
            let layer = try unlocked(id, in: composition)
            let clipped = request["clipped"] as? Bool ?? !layer.isClipped
            guard !clipped || composition.canClip(layer.id) else { return nil }
            composition[layer.id]?.isClipped = clipped
            return nil
        case "group":
            guard let id, let layer = composition[id] else { return nil }
            let created = LayerGroup(name: composition.nextGroupName(), parentID: layer.groupID)
            composition.groups.append(created)
            composition[id]?.groupID = created.id
            composition.normalizeGroups()
            return created.id
        case "moveToGroup":
            guard let id else { return nil }
            moveLayer(id, toGroup: group, in: &composition)
            return nil
        case "ungroup":
            guard let group else { return nil }
            ungroup(group, in: &composition)
            return composition.layers.last?.id
        case "deleteGroup":
            guard let group, composition.layers(in: group).count < composition.layers.count else { return nil }
            let doomed = Set(composition.layers(in: group).map(\.id))
            composition.layers.removeAll { doomed.contains($0.id) }
            composition.normalizeGroups()
            return composition.layers.last?.id
        case "mergeGroup":
            guard let group else { return nil }
            return mergeGroup(group, in: &composition)
        case "refineMask":
            let layer = try unlocked(id, in: composition)
            guard layer.mask == nil, let selection,
                  let refined = selection.refined(along: CompositionRenderer.render(composition),
                                                  radius: min(250, max(1, request["radius"] as? Double ?? 4)),
                                                  feather: request["feather"] as? Double ?? 0,
                                                  contrast: request["contrast"] as? Double ?? 0, shift: request["shift"] as? Double ?? 0, brushes: request["brushes"] as? [[[Double]]] ?? [])
            else { throw ObjectSelector.Failure.nothingFound }
            let size = composition.size
            let mask = LayerMask.revealing(refined, of: layer, canvasSize: size)
            guard let result = composition.applyEdgeMask(mask, to: layer.id, cleanColors: request["cleanColors"] as? Bool == true)
            else { throw ObjectSelector.Failure.nothingFound }
            return result
        case "addMask":
            let layer = try unlocked(id, in: composition)
            guard layer.mask == nil else { return nil }
            let size = composition.size
            composition[layer.id]?.mask = selection.map { LayerMask.revealing($0, of: layer, canvasSize: size) }
                ?? .revealingAll(size: layer.image.size)
            return nil
        case "deleteMask":
            let layer = try unlocked(id, in: composition)
            guard !layer.isAdjustment else { return nil }
            composition[layer.id]?.mask = nil
            return nil
        case "enableMask":
            let layer = try unlocked(id, in: composition)
            composition[layer.id]?.mask?.isEnabled = request["enabled"] as? Bool ?? true
            return nil
        case "invertMask":
            let layer = try unlocked(id, in: composition)
            composition[layer.id]?.mask = layer.mask?.inverted()
            return nil
        case "applyMask":
            let layer = try unlocked(id, in: composition)
            guard !layer.isAdjustment, layer.mask != nil else { return nil }
            var masked = layer
            masked.filters = []
            masked.filterMask = nil
            var result = masked.rasterized(in: composition.size)
            result.filters = layer.filters
            result.filterMask = layer.filterMask
            composition[layer.id] = result
            return nil
        case "maskSelection":
            let layer = try unlocked(id, in: composition)
            guard let mask = layer.mask, let selection else { return nil }
            let reveal = request["reveal"] as? Bool ?? true
            let size = composition.size
            let transform = layer.affineTransform.inverted()
            let image = Bitmap.render(size: mask.image.size) { context in
                Bitmap.draw(mask.image.cgImage, in: CGRect(origin: .zero, size: mask.image.size), context: context)
                context.concatenate(transform)
                selection.clip(context, canvasSize: size)
                if reveal {
                    context.setFillColor(RGBAColor.white.cgColor)
                    context.fill(CGRect(origin: .zero, size: size))
                } else {
                    context.clear(CGRect(origin: .zero, size: size))
                }
            }
            composition[layer.id]?.mask?.image = LayerImage(image)
            return nil
        default:
            throw Bridge.Failure(message: "Unknown layer action")
        }
        return nil
    }

    private static func unlocked(_ id: Layer.ID?, in composition: Composition) throws -> Layer {
        guard let id, let layer = composition[id] else { throw Bridge.Failure(message: String(localized: "Error.NoLayer")) }
        if composition.isLocked(layer) { throw Bridge.Failure(message: String(localized: "Error.LayerLocked")) }
        return layer
    }

    private static func moveLayer(_ id: Layer.ID, toGroup groupID: UUID?, in composition: inout Composition) {
        guard let index = composition.index(of: id) else { return }
        var layer = composition.layers.remove(at: index)
        layer.groupID = groupID
        // On top of the group it joins, or of the whole stack.
        let snapshot = composition
        if let groupID, let last = composition.layers.lastIndex(where: { other in
            other.groupID == groupID || snapshot.ancestors(of: other.groupID).contains { $0.id == groupID }
        }) {
            composition.layers.insert(layer, at: last + 1)
        } else {
            composition.layers.append(layer)
        }
        composition.normalizeGroups()
    }

    private static func ungroup(_ groupID: UUID, in composition: inout Composition) {
        guard let group = composition.group(groupID) else { return }
        for index in composition.layers.indices where composition.layers[index].groupID == groupID {
            composition.layers[index].groupID = group.parentID
        }
        for index in composition.groups.indices where composition.groups[index].parentID == groupID {
            composition.groups[index].parentID = group.parentID
        }
        composition.groups.removeAll { $0.id == groupID }
        composition.normalizeGroups()
    }

    /// Draws a group's layers into one, which takes the group's place.
    private static func mergeGroup(_ groupID: UUID, in composition: inout Composition) -> Layer.ID? {
        guard let group = composition.group(groupID) else { return nil }
        let members = composition.layers(in: groupID)
        guard let first = members.first, let position = composition.index(of: first.id) else { return nil }
        let original = composition
        var inner = composition
        inner.groups = inner.groups.map { other in
            var other = other
            if other.id == groupID || original.group(groupID, isInside: other.id) {
                other.isVisible = true
                other.opacity = 1
                other.blendMode = nil
            }
            return other
        }
        inner.layers.removeAll { layer in !members.contains { $0.id == layer.id } }
        var merged = Layer(name: group.name, image: LayerImage(CompositionRenderer.render(inner)), canvasSize: composition.size)
        merged.opacity = group.opacity
        merged.blendMode = group.blendMode ?? .normal
        merged.isVisible = group.isVisible
        merged.groupID = group.parentID
        let doomed = Set(members.map(\.id))
        composition.layers.removeAll { doomed.contains($0.id) }
        composition.layers.insert(merged, at: min(position, composition.layers.count))
        composition.normalizeGroups()
        return merged.id
    }

    /// An adjustment layer's settings, for the inspector to show.
    static func describe(_ filter: LayerFilter) -> [String: Any] {
        let kind = filter.kind
        var result: [String: Any] = ["kind": kind.rawValue, "label": kind.label, "enabled": filter.isEnabled]
        result["fields"] = StyleControls.fields(filter)
        if let preset = filter.lookPreset { result["label"] = preset.label }
        if kind.hasAmount {
            result["amount"] = ["value": filter.amount, "min": kind.amountRange.lowerBound, "max": kind.amountRange.upperBound]
        }
        result["parameters"] = kind.parameters.enumerated().map { index, parameter -> [String: Any] in
            var entry: [String: Any] = [
                "label": String(localized: String.LocalizationValue(parameter.labelKey)),
                "min": parameter.range.lowerBound, "max": parameter.range.upperBound, "value": filter.value(index),
            ]
            switch parameter.style {
            case .toggle: entry["style"] = "toggle"
            case .choice(let keys):
                entry["style"] = "choice"
                entry["choices"] = keys.map { String(localized: String.LocalizationValue($0)) }
            case .percent: entry["style"] = "percent"
            case .signedPercent: entry["style"] = "signedPercent"
            case .degrees: entry["style"] = "degrees"
            case .integer, .length: entry["style"] = "integer"
            case .decimal: entry["style"] = "decimal"
            }
            return entry
        }
        return result
    }

    /// The kinds an adjustment layer can be, in the add menu's groups.
    static var adjustmentKinds: [[[String: String]]] {
        LayerFilter.Kind.groups.map { group in
            group.filter(\.isPerPixel).map { ["id": $0.rawValue, "label": $0.label] }
        }.filter { !$0.isEmpty }
    }
}
