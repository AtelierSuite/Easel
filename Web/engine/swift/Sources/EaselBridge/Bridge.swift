import CoreGraphics
import Foundation
import ImageIO
import Paintbrush

/// Turns the page's requests into Paintbrush calls. Every request is a JSON
/// object with an "op"; every response is one with "ok", and the error's
/// message when it isn't.
@MainActor
final class Bridge {
    static let shared = Bridge()

    private var generations: [Int: GenerativeEdit] = [:]
    private var recordings: [Int: (layer: UUID, draft: RecordedAction)] = [:]
    private var documents: [Int: Composition] = [:]
    private var pixelmatorSources: [Int: Data] = [:]
    private var histories: [Int: History] = [:]
    private var selections: [Int: Selection] = [:]
    /// Each document as it was opened or last saved by the page, and as
    /// it was last exported, which the page may yet save.
    private var saved: [Int: Composition] = [:]
    private var exported: [Int: Composition] = [:]
    private var checkpoints: [Int: [String: Composition]] = [:]
    private var nextID = 1

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private func dimension(_ value: Double) throws -> Double {
        guard value.isFinite, (1...Double(Bitmap.maximumDimension)).contains(value) else {
            throw Failure(message: "Expected a canvas dimension between 1 and \(Bitmap.maximumDimension) pixels")
        }
        return value.rounded()
    }

    func handle(_ request: Data, payload: Data?) -> (Data, Data?) {
        do {
            guard let object = try JSONSerialization.jsonObject(with: request) as? [String: Any],
                  let op = object["op"] as? String else { throw Failure(message: "Bad request") }
            var output: Data?
            var result = try perform(op, object, payload: payload, output: &output)
            result["ok"] = true
            return (try JSONSerialization.data(withJSONObject: result), output)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            let json = (try? JSONSerialization.data(withJSONObject: ["ok": false, "error": message])) ?? Data()
            return (json, nil)
        }
    }

    private func perform(_ op: String, _ request: [String: Any], payload: Data?, output: inout Data?) throws -> [String: Any] {
        switch op {
        case "strings":
            LocalizedStrings.table = request["table"] as? [String: String] ?? [:]
            return [:]

        case "picture":
            guard let payload, let key = request["key"] as? String else { throw Failure(message: "No picture") }
            DecodedPictures.add([UInt8](payload), for: key)
            return [:]

        case "open":
            defer { DecodedPictures.removeAll() }
            guard let payload else { throw Failure(message: "Nothing to open") }
            let name = request["name"] as? String ?? ""
            let composition = try Documents.open(payload, name: name, isPackage: request["package"] as? Bool ?? false)
            if payload.starts(with: [0x50, 0x4b]), composition.layers.contains(where: { $0.pixelmator != nil }) {
                pixelmatorSources[nextID] = payload
            }
            return add(composition)

        case "new":
            let width = try dimension(request["width"] as? Double ?? 2048)
            let height = try dimension(request["height"] as? Double ?? 1536)
            guard Bitmap.fits(width: Int(width), height: Int(height)) else { throw Failure(message: "Canvas exceeds 67,108,864 pixels") }
            let fill = (request["fill"] as? [Double]).flatMap { $0.count == 4 ? RGBAColor(red: $0[0], green: $0[1], blue: $0[2], alpha: $0[3]) : nil } ?? RGBAColor.white
            return add(Composition.blank(size: CGSize(width: width, height: height), fill: fill))

        case "sample":
            return add(Sample.composition())

        case "close":
            generations[try id(request)] = nil
            recordings[try id(request)] = nil
            pixelmatorSources[try id(request)] = nil
            documents[try id(request)] = nil
            checkpoints[try id(request)] = nil
            histories[try id(request)] = nil
            selections[try id(request)] = nil
            saved[try id(request)] = nil
            exported[try id(request)] = nil
            return [:]

        case "describe":
            _ = try document(request)
            return describe(try id(request))

        case "openSmartObject", "updateSmartObject":
            let composition = try document(request)
            guard let layerID = (request["layer"] as? String).flatMap(UUID.init(uuidString:)),
                  var layer = composition[layerID], let object = layer.smartObject else {
                throw Failure(message: String(localized: "Error.NoLayer"))
            }
            guard !composition.isLocked(layer) else { throw Failure(message: String(localized: "Error.LayerLocked")) }
            if op == "openSmartObject" { return add(object.contents) }
            guard let child = request["child"] as? Int, let contents = documents[child] else {
                throw Failure(message: "No such document")
            }
            layer.setSmartObjectContents(contents)
            return try edit(request) { $0[layerID] = layer }

        case "styles":
            let composition = try document(request)
            guard let id = (request["layer"] as? String).flatMap(UUID.init(uuidString:)),
                  let layer = composition[id] else { throw Failure(message: "No such layer") }
            return [
                "filters": layer.filters.map(LayerActions.describe),
                "effects": layer.effects.map(StyleControls.describe),
                "filterKinds": LayerFilter.Kind.groups.flatMap { $0 }.filter { $0 != .look }.map { ["id": $0.rawValue, "label": $0.label] },
                "effectKinds": LayerEffect.Kind.allCases.map { ["id": $0.rawValue, "label": $0.label] },
                "looks": FilterPreset.allCases.map { ["id": $0.rawValue, "label": $0.label] },
            ]

        case "board":
            let composition = try document(request)
            guard let board = composition.artboards.first(where: { $0.id.uuidString == request["id"] as? String }),
                  board.rect.width > 0, board.rect.height > 0,
                  Bitmap.fits(board.rect.size) else { throw Failure(message: "Invalid artboard") }
            output = try ImageCodec.encode(composition.render(board), as: .png)
            return [:]

        case "region":
            let composition = try document(request)
            guard let x = request["x"] as? Int, let y = request["y"] as? Int,
                  let width = request["width"] as? Int, let height = request["height"] as? Int,
                  x >= 0, y >= 0, width > 0, height > 0,
                  x <= Int(composition.size.width) - width, y <= Int(composition.size.height) - height
            else { throw Failure(message: "Invalid canvas region") }
            let board = Artboard(name: "", rect: CGRect(x: x, y: y, width: width, height: height))
            output = Pixels.straight(composition.render(board))
            return ["width": width, "height": height]

        case "previewEdit":
            let key = try id(request)
            var picture = try document(request)
            let selection = selections[key]
            switch request["operation"] as? String {
            case "shape": _ = Arranging.shape(request, in: &picture)
            case "place": try Arranging.place(request, in: &picture)
            case "gradient": try Painting.gradient(request, in: &picture, selection: selection)
            case "stroke": try Painting.stroke(request, in: &picture, selection: selection)
            case "transform": try Transforming.apply(request, in: &picture)
            default: throw Failure(message: "Unsupported preview")
            }
            let image = CompositionRenderer.thumbnail(picture, maxPixelSize: 1400)
            output = Pixels.straight(image)
            return ["width": image.width, "height": image.height]

        case "render":
            let composition = try document(request)
            let maxSize = request["maxSize"] as? Int ?? Int(max(composition.size.width, composition.size.height))
            let image = maxSize >= Int(max(composition.size.width, composition.size.height))
                ? CompositionRenderer.render(composition)
                : CompositionRenderer.thumbnail(composition, maxPixelSize: maxSize)
            output = Pixels.straight(image)
            return ["width": image.width, "height": image.height]

        case "canvas":
            let composition = try document(request)
            let split = CanvasParts(composition, active: (request["layer"] as? String).flatMap(UUID.init(uuidString:)))
            let size = CanvasParts.size(of: composition, maxSize: request["maxSize"] as? Int ?? 4096)
            // After a stroke only the part painted on changes.
            let onlyActive = request["only"] as? String == "active"
            var pixels = Data()
            var rendered: [Int] = []
            for (index, part) in split.parts.enumerated() where !onlyActive || part.isActive {
                pixels.append(CanvasParts.pixels(of: part, in: composition, size: size))
                rendered.append(index)
            }
            output = pixels
            return [
                "width": Int(size.width), "height": Int(size.height), "parts": split.describe(),
                "key": split.key, "rendered": rendered,
            ]

        case "copy":
            let composition = try document(request)
            guard let id = (request["layer"] as? String).flatMap(UUID.init(uuidString:)),
                  var layer = composition[id] else { throw Failure(message: "No such layer") }
            layer.isVisible = true
            layer.blendMode = .normal
            layer.isClipped = false
            let selection = selections[try self.id(request)]
            let bounds = selection?.bounds(in: composition.size).integral ?? CGRect(origin: .zero, size: composition.size)
            guard !bounds.isEmpty else { throw Failure(message: "Empty selection") }
            let image = Bitmap.render(size: bounds.size) { context in
                context.translateBy(x: -bounds.minX, y: -bounds.minY)
                selection?.clip(context, canvasSize: composition.size)
                CompositionRenderer.draw([layer], in: context)
            }
            output = try ImageCodec.encode(image, as: .png)
            return [:]

        case "refinePreview":
            let composition = try document(request)
            guard let selection = selections[try id(request)] else { throw Failure(message: "Empty selection") }
            let picture = CompositionRenderer.thumbnail(composition, maxPixelSize: 640)
            let width = picture.width, height = picture.height
            let size = CGSize(width: width, height: height)
            let scale = min(1, 640 / max(composition.size.width, composition.size.height))
            let small = selection.applying(CGAffineTransform(scaleX: size.width / composition.size.width,
                                                             y: size.height / composition.size.height), canvasSize: size)
            let refined = small.refined(along: picture, radius: min(250, max(1, request["radius"] as? Double ?? 4)) * scale,
                                        feather: (request["feather"] as? Double ?? 0) * scale,
                                        contrast: request["contrast"] as? Double ?? 0, shift: (request["shift"] as? Double ?? 0) * scale, brushes: request["brushes"] as? [[[Double]]] ?? [])
            let bytes = refined?.coverage(width: width, height: height) ?? [UInt8](repeating: 0, count: width * height)
            guard let preview = Selection.refinementPreview(picture, coverage: bytes, view: request["view"] as? String ?? "Overlay")
            else { throw Failure(message: "Empty preview") }
            output = try ImageCodec.encode(preview, as: .png)
            return [:]

        case "channelPreviews":
            let previews = try document(request).channelPreviews()
            return ["previews": try previews.mapValues { try ImageCodec.encode($0, as: .png).base64EncodedString() }]

        case "thumbnail":
            let composition = try document(request)
            let size = request["size"] as? Int ?? 96
            guard let layerID = (request["layer"] as? String).flatMap(UUID.init(uuidString:)),
                  let layer = composition.layers.first(where: { $0.id == layerID }) else { throw Failure(message: "No such layer") }
            let image: CGImage
            if request["mask"] as? Bool == true, let mask = layer.mask {
                image = mask.preview(maxPixelSize: size)
            } else {
                image = Thumbnails.image(of: layer, in: composition, size: size)
            }
            output = Pixels.straight(image)
            return ["width": image.width, "height": image.height]

        case "update":
            return try edit(request, undoable: request["expanded"] == nil) { Edits.apply(request, to: &$0) }

        case "actionImage":
            guard let action = try document(request).recordedAction, let payload else { throw ImageCodec.Failure.unwritable }
            output = try action.png(from: payload)
            return [:]

        case "layers":
            let key = try id(request)
            switch request["action"] as? String {
            case "recordAction":
                guard let id = (request["layer"] as? String).flatMap(UUID.init(uuidString:)),
                      let picture = documents[key], let layer = picture[id], !picture.isLocked(layer), !layer.isAdjustment
                else { throw Failure(message: String(localized: "Error.LayerLocked")) }
                recordings[key] = (id, RecordedAction(recording: id, in: picture))
                return describe(key)
            case "playAction", "batchAction":
                guard recordings[key] == nil, let layer = (request["layer"] as? String).flatMap(UUID.init(uuidString:)) else { return describe(key) }
                let before = try document(request)
                let previous = selections[key]
                var composition = before
                composition.playAction(on: layer, batch: request["action"] as? String == "batchAction", selection: &selections[key])
                let changed = previous != selections[key]
                if changed || before != composition {
                    histories[key, default: History()].record(before, label: "Action.Play", restoresSelection: changed,
                                                             selection: changed ? previous : nil)
                    documents[key] = composition
                }
                return describe(key)
            case "cancelAction":
                recordings[key] = nil
                return describe(key)
            case "stopAction":
                guard let draft = recordings.removeValue(forKey: key)?.draft, draft.count > 0 else { return describe(key) }
                return try edit(request) { $0.recordedAction = draft.finished() }
            default: break
            }
            let selection = selections[key]
            var picked: UUID?
            var result = try edit(request) { picked = try LayerActions.perform(request, in: &$0, selection: selection, payload: payload) }
            if let root = recordings[key]?.layer, let parent = (request["layer"] as? String).flatMap(UUID.init(uuidString:)) {
                let action = request["action"] as? String
                if action == "delete", documents[key]?[parent] == nil {
                    recordings[key]?.draft.removeCreated(parent)
                } else if let picked {
                    let kind: RecordedAction.Creation?
                    switch action {
                    case "duplicate": kind = .duplicate
                    case "add": kind = .blank
                    case "addAdjustment": kind = documents[key]?[picked]?.adjustment.map { .adjustment($0.kind) }
                    case "group": kind = .group
                    default: kind = nil
                    }
                    if let kind { recordings[key]?.draft.create(kind, id: picked, above: parent, root: root) }
                }
                result["actionSteps"] = recordings[key]?.draft.count
            }
            result["added"] = picked?.uuidString
            return result

        case "stroke":
            let key = try id(request)
            let selection = selections[key]
            guard let layer = (request["layer"] as? String).flatMap(UUID.init(uuidString:)),
                  let recording = recordings[key], recording.draft.tracks(layer, root: recording.layer) else {
                return try edit(request) { try Painting.stroke(request, in: &$0, selection: selection) }
            }
            var recorded: RecordedStroke?
            let response = try edit(request) { picture in
                let size = picture.size
                try Painting.stroke(request, in: &picture, selection: selection) { strokes, target, hides in
                    recorded = RecordedStroke(strokes, canvas: size, target: target, hides: hides)
                }
            }
            guard let recorded else { return response }
            recordings[key]?.draft.record(recorded, on: layer)
            var updated = response
            updated["actionSteps"] = recordings[key]?.draft.count
            return updated

        case "fill":
            let selection = selections[try id(request)]
            return try edit(request) { try Painting.fill(request, in: &$0, selection: selection) }

        case "gradient":
            let selection = selections[try id(request)]
            return try edit(request) { try Painting.gradient(request, in: &$0, selection: selection) }

        case "clear":
            guard let selection = selections[try id(request)] else { return describe(try id(request)) }
            return try edit(request) { try Painting.clear(request, in: &$0, selection: selection) }

        case "move":
            return try edit(request) { try Arranging.move(request, in: &$0) }

        case "place":
            return try edit(request) { try Arranging.place(request, in: &$0) }

        case "turnCanvas":
            let documentID = try id(request)
            var selection = selections[documentID]
            let clockwise = request["clockwise"] as? Bool
            let horizontal = request["horizontal"] as? Bool ?? true
            let result = try edit(request) { composition in
                let transform = clockwise.map { composition.rotationTransform(clockwise: $0) } ?? composition.flipTransform(horizontal: horizontal)
                if let clockwise { composition.rotate(clockwise: clockwise) } else { composition.flip(horizontal: horizontal) }
                selection = selection.map { $0.applying(transform, canvasSize: composition.size) }
            }
            selections[documentID] = selection
            return describe(documentID).merging(result) { mine, _ in mine }

        case "enlarge":
            let documentID = try id(request)
            _ = try edit(request) { $0 = try $0.enlarged() }
            selections[documentID] = nil
            return describe(documentID)

        case "generationRequest":
            let key = try id(request)
            let generation = try GenerativeEdit(document(request), selection: selections[key],
                                                width: request["width"] as? Int ?? 0, height: request["height"] as? Int ?? 0)
            output = try generation.request(prompt: request["prompt"] as? String ?? "")
            generations[key] = generation
            return ["token": generation.token.uuidString]

        case "generationCancel", "generationApply":
            let key = try id(request)
            guard let generation = generations[key], generation.token.uuidString == request["token"] as? String else {
                throw GenerativeEdit.Failure.stale
            }
            generations[key] = nil
            if op == "generationCancel" { return [:] }
            guard let payload else { throw GenerativeEdit.Failure.response }
            let current = try document(request)
            let (updated, added) = try generation.applying(payload, to: current, selection: selections[key])
            if updated.size != current.size { selections[key] = nil }
            var answer = try edit(request) { $0 = updated }
            answer["added"] = added.uuidString
            return answer

        case "resize":
            let documentID = try id(request)
            let size = try CGSize(width: dimension(request["width"] as? Double ?? 0), height: dimension(request["height"] as? Double ?? 0))
            guard Bitmap.fits(size) else { throw Failure(message: "Canvas exceeds 67,108,864 pixels") }
            let result = try edit(request) { composition in
                if request["canvas"] as? Bool == true { composition.resizeCanvas(to: size, extend: request["extend"] as? Bool == true) } else { composition.resizeImage(to: size) }
            }
            selections[documentID] = nil
            return describe(documentID).merging(result) { mine, _ in mine }

        case "hit":
            let composition = try document(request)
            let point = CGPoint(x: request["x"] as? Double ?? 0, y: request["y"] as? Double ?? 0)
            let layer = Arranging.layer(at: point, in: composition, text: request["text"] as? Bool ?? false)
            return ["layer": layer?.id.uuidString ?? NSNull(), "string": layer?.text?.string ?? NSNull()]

        case "shape":
            var added: Layer.ID?
            var result = try edit(request) { added = Arranging.shape(request, in: &$0) }
            result["added"] = added?.uuidString
            return result

        case "paths":
            let composition = try document(request)
            guard let layerID = (request["layer"] as? String).flatMap(UUID.init(uuidString:)),
                  let layer = composition[layerID] else { return ["paths": []] }
            var result: [String: Any] = ["paths": Vectors.describe(layer), "locked": composition.isLocked(layer)]
            if request["faces"] as? Bool == true { result.merge(Vectors.faces(of: layer)) { mine, _ in mine } }
            return result

        case "vector":
            var picked: Layer.ID?
            var result = try edit(request) { picked = try Vectors.edit(request, in: &$0) }
            result["added"] = picked?.uuidString
            return result

        case "transform":
            switch request["action"] as? String {
            case "handles":
                return try Transforming.handles(request, in: try document(request))
            case "preview":
                let image = try Transforming.preview(request, in: try document(request))
                output = Pixels.straight(image)
                return ["width": image.width, "height": image.height]
            default:
                return try edit(request) { try Transforming.apply(request, in: &$0) }
            }

        case "text":
            var added: Layer.ID?
            var result = try edit(request) { added = try Arranging.text(request, in: &$0) }
            result["added"] = added?.uuidString
            return result

        case "crop":
            let documentID = try id(request)
            var selection = selections[documentID]
            let result = try edit(request) { Arranging.crop(request, in: &$0, selection: &selection) }
            selections[documentID] = selection
            return describe(documentID).merging(result) { mine, _ in mine }

        case "withSelection":
            let documentID = try id(request)
            guard let selection = selections[documentID] else { return describe(documentID) }
            if request["action"] as? String == "crop" {
                let bounds = selection.bounds(in: try document(request).size).integral
                guard bounds.width >= 1, bounds.height >= 1 else { return describe(documentID) }
                let result = try edit(request) { $0.crop(to: bounds.intersection($0.canvasRect)) }
                selections[documentID] = nil
                return describe(documentID).merging(result) { mine, _ in mine }
            }
            var picked: Layer.ID?
            var result = try edit(request) { picked = try Painting.withSelection(request, in: &$0, selection: selection) }
            result["added"] = picked?.uuidString
            return result

        case "select":
            let documentID = try id(request)
            let composition = try document(request)
            let previous = selections[documentID]
            if let shape = request["shape"] as? String, shape == "object" || shape == "subject" {
                let point = shape == "object" ? CGPoint(x: request["x"] as? Double ?? 0, y: request["y"] as? Double ?? 0) : nil
                let made = Selection(shape: .mask(try ObjectSelector.select(in: composition, at: point)))
                let mode = SelectionMode(rawValue: request["mode"] as? String ?? "") ?? .replace
                if let current = selections[documentID] {
                    selections[documentID] = current.combined(with: made, mode: mode, canvasSize: composition.size)
                } else { selections[documentID] = made }
            } else {
                selections[documentID] = Arranging.select(request, in: composition, current: selections[documentID])
            }
            recordings[documentID]?.draft.recordSelection(from: previous, to: selections[documentID], canvas: composition.size)
            return describe(documentID)

        #if os(Windows)
        case "tips":
            if let payload {
                return ["id": try CustomBrushTips.add(ImageCodec.decode(payload)).uuidString]
            }
            return ["tips": CustomBrushTips.saved().map(\.uuidString)]
        #endif

        case "checkpoint":
            let key = try id(request)
            guard let name = request["name"] as? String, !name.isEmpty else { throw Failure(message: "Missing name") }
            switch request["action"] as? String {
            case "restore":
                guard let state = checkpoints[key]?[name] else { throw Failure(message: "Missing checkpoint") }
                selections[key] = nil
                return try edit(request) { $0 = state }
            case "remove": checkpoints[key]?[name] = nil
            default: checkpoints[key, default: [:]][name] = try document(request)
            }
            return describe(key)

        case "history":
            let documentID = try id(request)
            var current = try document(request)
            var history = histories[documentID] ?? History()
            if let target = request["index"] as? Int {
                while target < history.undos.count, let prior = history.undo(current, selection: &selections[documentID]) { current = prior }
                while target > history.undos.count, let next = history.redo(current, selection: &selections[documentID]) { current = next }
            }
            documents[documentID] = current
            histories[documentID] = history
            return describe(documentID)

        case "undo", "redo":
            let documentID = try id(request)
            guard let current = documents[documentID] else { throw Failure(message: "No such document") }
            var history = histories[documentID] ?? History()
            if let state = op == "undo" ? history.undo(current, selection: &selections[documentID]) : history.redo(current, selection: &selections[documentID]) {
                documents[documentID] = state
            }
            histories[documentID] = history
            return describe(documentID)

        case "export":
            let composition = try document(request)
            let format = request["format"] as? String ?? "png"
            if format == "pxd" {
                guard let data = pixelmatorSources[try id(request)], !composition.needsCopyBeforeEditing,
                      composition.channels.isEmpty && composition.slices.isEmpty && composition.recordedAction == nil else { throw PXDReader.Failure.notPixelmator }
                let original = FileWrapper(regularFileWithContents: data)
                let file = try PXDWriter.fileWrapper(for: composition, original: original)
                guard let bytes = file.regularFileContents else { throw PXDReader.Failure.notPixelmator }
                _ = try PXDReader.composition(from: file)
                output = bytes
            } else if let parents = request["parents"] as? [[String: Any]], format == "easel", request["snapshot"] as? Bool == true {
                var current = composition
                for parent in parents {
                    var container = try document(parent)
                    guard let key = (parent["layer"] as? String).flatMap(UUID.init(uuidString:)), var layer = container[key],
                          layer.smartObject != nil else { throw Failure(message: "Missing parent layer") }
                    layer.setSmartObjectContents(current)
                    container[key] = layer
                    current = container
                }
                output = try CompositionArchive.zipped(current)
            } else if let scale = request["scale"] as? Double, format == "png" || format == "jpeg" {
                let background: RGBAColor? = switch request["background"] as? String {
                case "white": .white
                case "black": .black
                default: nil
                }
                let original = CompositionRenderer.render(composition, background: background)
                let side = max(original.width, original.height)
                let target = max(1, Int((Double(side) * min(1, max(0, scale))).rounded()))
                let image = target < side ? Bitmap.scaled(original, toFit: target) ?? original : original
                output = try ImageCodec.encode(image, as: format == "jpeg" ? .jpeg : .png, quality: request["quality"] as? Double ?? 0.92)
            } else {
                output = try Documents.export(composition, as: format, quality: request["quality"] as? Double ?? 0.92)
            }
            if request["snapshot"] as? Bool != true { exported[try id(request)] = composition }
            return [:]

        case "saved":
            // The export the page asked for last has reached a file.
            let documentID = try id(request)
            saved[documentID] = exported[documentID] ?? documents[documentID]
            return describe(documentID)

        default:
            throw Failure(message: "Unknown request \(op)")
        }
    }

    private func id(_ request: [String: Any]) throws -> Int {
        guard let id = request["doc"] as? Int else { throw Failure(message: "No document named") }
        return id
    }

    private func document(_ request: [String: Any]) throws -> Composition {
        guard let composition = documents[try id(request)] else { throw Failure(message: "No such document") }
        return composition
    }

    private func add(_ composition: Composition) -> [String: Any] {
        let id = nextID
        nextID += 1
        documents[id] = composition
        saved[id] = composition
        var result = describe(id)
        result["doc"] = id
        return result
    }

    /// Changes a document as one step that Undo takes back.
    private func edit(
        _ request: [String: Any], undoable: Bool = true, _ change: (inout Composition) throws -> Void
    ) throws -> [String: Any] {
        let documentID = try id(request)
        guard var composition = documents[documentID] else { throw Failure(message: "No such document") }
        let before = composition
        if request["filterMask"] as? Bool == true {
            let operation = request["op"] as? String
            let action = request["action"] as? String ?? ""
            guard operation == "stroke" || operation == "gradient" || operation == "fill" ||
                    (operation == "layers" && ["maskSelection", "deleteMask", "enableMask", "invertMask"].contains(action)) else {
                throw Failure(message: String(localized: "Error.MaskTool"))
            }
            guard let id = (request["layer"] as? String).flatMap(UUID.init(uuidString:)), let layer = composition[id],
                  layer.filterMask != nil else { throw Failure(message: String(localized: "Error.MaskTool")) }
            composition[id]?.mask = layer.filterMask
            try change(&composition)
            let modified = composition[id]?.mask
            composition[id]?.filterMask = modified
            composition[id]?.mask = layer.mask
        } else {
            try change(&composition)
        }
        documents[documentID] = composition
        if undoable && composition != before {
            if let recording = recordings[documentID], before.size == composition.size {
                if let id = (request["layer"] as? String).flatMap(UUID.init(uuidString:)),
                   recording.draft.tracks(id, root: recording.layer), let fill = Painting.recordedFill(request, in: before) {
                    recordings[documentID]?.draft.record(fill, canvas: before.size, selection: selections[documentID], on: id)
                }
                recordings[documentID]?.draft.record(from: before, to: composition, root: recording.layer)
                if request["op"] as? String == "layers" {
                    switch request["action"] as? String {
                    case "moveBy":
                        if let id = (request["layer"] as? String).flatMap(UUID.init(uuidString:)), let offset = request["offset"] as? Int {
                            recordings[documentID]?.draft.recordMove(id, by: offset, rows: false, root: recording.layer)
                        }
                    case "moveRow":
                        let rows = before.layerListRows
                        if let from = request["from"] as? Int, let to = request["to"] as? Int,
                           rows.indices.contains(from), case .layer(let moved, _) = rows[from] {
                            let offset = to - from - (to > from ? 1 : 0)
                            recordings[documentID]?.draft.recordMove(moved.id, by: offset, rows: true, root: recording.layer)
                        }
                    default: break
                    }
                }
            }
            let label: String = switch request["op"] as? String {
            case "stroke", "gradient", "fill", "clear", "withSelection": "History.EditPixels"
            case "place", "move", "transform": "History.Move"
            case "generationApply": "History.AddLayer"
            case "enlarge", "resize", "turnCanvas", "crop": "History.Canvas"
            case "shape", "vector": "History.Shape"
            case "text": "History.Text"
            case "layers":
                switch request["action"] as? String {
                case "capture", "applyComp", "updateComp": "History.Comps"
                case "board": "History.Artboards"
                case "guide", "clearGuides": "History.Guides"
                case "swatch": "History.Swatches"
                case "textRun": "History.Text"
                case "style": request["effect"] as? Bool == true ? "History.Effects" : "History.Filters"
                case "add", "addImage", "duplicate": "History.AddLayer"
                case "delete": "History.DeleteLayer"
                default: "History.EditLayers"
                }
            default: "History.EditLayers"
            }
            histories[documentID, default: History()].record(before, label: label)
        }
        return describe(documentID)
    }

    /// Whether the document has changes no export has saved. A group
    /// opened or closed in the Layers list is not one.
    private func isEdited(_ documentID: Int) -> Bool {
        guard var now = documents[documentID], var then = saved[documentID], now != then else { return false }
        for index in now.groups.indices { now.groups[index].isExpanded = true }
        for index in then.groups.indices { then.groups[index].isExpanded = true }
        return now != then
    }

    private func describe(_ documentID: Int) -> [String: Any] {
        guard let composition = documents[documentID] else { return [:] }
        var result = describe(composition)
        let history = histories[documentID] ?? History()
        result["canExportPXD"] = pixelmatorSources[documentID] != nil && !composition.needsCopyBeforeEditing && composition.channels.isEmpty && composition.slices.isEmpty && composition.recordedAction == nil
        result["canEnlarge"] = composition.canEnlarge
        result["actionEditsLayers"] = composition.recordedAction?.acceptsFlatImages ?? false
        result["recordingAction"] = recordings[documentID] != nil
        result["actionSteps"] = recordings[documentID]?.draft.count ?? composition.recordedAction?.count ?? 0
        result["checkpoints"] = checkpoints[documentID]?.keys.sorted() ?? []
        result["historyLabels"] = history.labels
        result["historyIndex"] = history.undos.count
        result["historyCount"] = history.undos.count + history.redos.count + 1
        result["canUndo"] = history.canUndo
        result["canRedo"] = history.canRedo
        result["edited"] = isEdited(documentID)
        result["selection"] = Arranging.outline(of: selections[documentID], in: composition.size) ?? NSNull()
        return result
    }

    private func describe(_ composition: Composition) -> [String: Any] {
        let rows: [[String: Any]] = composition.layerListRows.map { row in
            switch row {
            case .group(let group, let depth):
                return [
                    "kind": "group", "id": group.id.uuidString, "name": group.name, "depth": depth,
                    "visible": group.isVisible, "opacity": group.opacity, "blendMode": group.blendMode?.rawValue ?? "passThrough",
                    "locked": group.isLocked, "expanded": group.isExpanded, "masked": group.mask != nil,
                ]
            case .layer(let layer, let depth):
                return [
                    "kind": "layer", "id": layer.id.uuidString, "name": layer.name, "depth": depth,
                    "visible": layer.isVisible, "opacity": layer.opacity, "blendMode": layer.blendMode.rawValue,
                    "locked": layer.isLocked, "clipped": layer.isClipped, "masked": layer.mask != nil,
                    "precision": layer.image.precision?.label ?? "",
                    "components": layer.image.precision?.components ?? [],
                    "gains": layer.image.precision?.gains ?? [],
                    "exposure": layer.image.precision?.exposure ?? 0,
                    "raw": layer.image.rawSource != nil, "rawExposure": layer.image.rawSource?.exposure ?? 0,
                    "rawTemperature": layer.image.rawSource?.temperature ?? 5500,
                    "type": Self.type(of: layer), "effects": layer.effects.count, "filters": layer.filters.count,
                    "filterMask": layer.filterMask != nil, "filterMaskEnabled": layer.filterMask?.isEnabled ?? false,
                    "missingLink": layer.missingLink?.fileName ?? NSNull(),
                    "fillOpacity": layer.fillOpacity, "maskEnabled": layer.mask?.isEnabled ?? false,
                    "canClip": composition.canClip(layer.id), "canMergeDown": composition.canMergeDown(layer.id),
                    "groupID": layer.groupID?.uuidString ?? NSNull(), "groupLocked": composition.isLocked(layer),
                    "adjustment": layer.adjustment.map(LayerActions.describe) ?? NSNull(),
                    "scale": layer.transform.uniformScale, "rotation": layer.transform.rotation * 180 / .pi,
                    "text": layer.text.map(TextSettings.describe) ?? NSNull(),
                ]
            }
        }
        return [
            "width": Double(composition.size.width), "height": Double(composition.size.height),
            "resolution": composition.resolution ?? 72, "rows": rows, "layerCount": composition.layers.count,
            "blendModes": LayerBlendMode.allCases.map { ["id": $0.rawValue, "label": $0.label] },
            "comps": composition.layerComps.map { ["id": $0.id.uuidString, "name": $0.name] },
            "hasSavedFilters": !composition.savedFilters.isEmpty,
            "slices": composition.slices.map { ["id": $0.id.uuidString, "name": $0.name] },
            "channels": composition.channels.map { ["id": $0.id.uuidString, "name": $0.name, "spot": $0.isSpot] as [String: Any] },
            "boards": composition.artboards.map { ["id": $0.id.uuidString, "name": $0.name] },
            "guides": composition.guides.map { ["axis": $0.axis.rawValue, "position": $0.position] },
            "swatches": composition.swatches.map(\.hexString),
            "adjustmentKinds": LayerActions.adjustmentKinds,
            "groups": composition.groups.map { ["id": $0.id.uuidString, "name": $0.name,
                "layerCount": composition.layers(in: $0.id).count] as [String: Any] },
            "patterns": composition.patterns.map { ["id": $0.id.uuidString, "name": $0.name] },
            "hasSmartObjects": composition.layers.contains { $0.isSmartObject || $0.missingLink != nil },
            "losses": WriteBackLoss.allCases.filter(composition.writeBackLosses.contains).map(\.label),
        ]
    }

    private static func type(of layer: Layer) -> String {
        if layer.text != nil { return "text" }
        if layer.vector != nil { return "vector" }
        if layer.adjustment != nil { return "adjustment" }
        if layer.smartObject != nil { return "smart" }
        return "pixel"
    }
}
