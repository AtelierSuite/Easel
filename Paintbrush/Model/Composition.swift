import CoreGraphics
import CoreImage
import Foundation

/// A whole picture: a canvas size and the layers stacked on it.
///
/// A value: copying one to keep for undo shares every layer's pixels, and
/// only an edit replaces the images it touched.
package struct Composition: Equatable, Sendable {
    /// In pixels.
    package var size: CGSize
    /// Bottom first, the order they are drawn in.
    package var layers: [Layer]
    /// The folders layers are kept in; see `LayerGroup`.
    package var groups: [LayerGroup] = []
    /// Lines pulled out of the rulers to line things up against.
    package var guides: [Guide] = []
    /// Colours kept with the picture, to paint with again.
    package var swatches: [RGBAColor] = []
    /// Pattern tiles made from the picture, to fill with again.
    package var patterns: [PatternSwatch] = []
    /// Saved arrangements of the layers; see `LayerComp`.
    package var layerComps: [LayerComp] = []
    package var recordedAction: RecordedAction?
    package var savedFilters: [LayerFilter] = []
    package var channels: [SavedChannel] = []
    /// Parts of the canvas exported as pictures of their own.
    package var artboards: [Artboard] = []
    package var slices: [Artboard] = []
    /// Pixels per inch, when the file it came from said.
    package var resolution: Double?
    /// What its Photoshop file had that Easel does not use, to write back.
    package var sourcePhotoshop: Data?
    package var photoshop: PhotoshopDocumentExtras?
    /// Set by a reader to what the file holds that writing the picture back
    /// to it would lose: such a file is saved as a copy before it is
    /// edited, and is otherwise left as it is.
    package var writeBackLosses: Set<WriteBackLoss> = []
    package var needsCopyBeforeEditing: Bool { !writeBackLosses.isEmpty }
    /// How the canvas has moved the layers since the picture was read:
    /// what it came from has content Easel did not read, which follows the
    /// same way when the picture is written back.
    package var canvasChange = CanvasChange()

    package static let defaultSize = CGSize(width: 2048, height: 1536)

    package init(size: CGSize, layers: [Layer], groups: [LayerGroup] = []) {
        self.size = size
        self.layers = layers
        self.groups = groups
    }

    /// A new picture: a see-through layer to paint on, unless a fill is asked for.
    package static func blank(size: CGSize = defaultSize, fill: RGBAColor = .clear) -> Composition {
        let image = Bitmap.solid(size: size, color: fill)
        let background = Layer(
            name: String(localized: "Layer.DefaultName.Background"),
            image: LayerImage(image, isBlank: true), canvasSize: size
        )
        return Composition(size: size, layers: [background])
    }

    /// A picture that is one image, such as a photo being edited.
    package init(image: CGImage, name: String) {
        size = CGSize(width: image.width, height: image.height)
        layers = [Layer(name: name, image: LayerImage(image), canvasSize: size)]
    }

    package var canvasRect: CGRect { CGRect(origin: .zero, size: size) }

    /// Still the empty sheet a new document begins as, which a first picture
    /// may replace rather than cover.
    package var isUntouchedBlank: Bool {
        layers.count == 1 && layers[0].image.isBlank && layers[0].isAligned(to: size)
    }

    package func index(of id: Layer.ID) -> Int? {
        layers.firstIndex { $0.id == id }
    }

    package subscript(id: Layer.ID) -> Layer? {
        get { index(of: id).map { layers[$0] } }
        set {
            guard let index = index(of: id) else { return }
            if let newValue { layers[index] = newValue } else { layers.remove(at: index) }
        }
    }

    // MARK: - Layers

    /// A name nobody has used yet: "Layer 3" after "Layer 2".
    package func nextLayerName(base: String = String(localized: "Layer.DefaultName.Layer")) -> String {
        Self.unusedName(base, among: layers.map(\.name))
    }

    /// `base` and the first number from the count on that no name has.
    static func unusedName(_ base: String, among names: [String]) -> String {
        var number = names.count + 1
        while names.contains("\(base) \(number)") { number += 1 }
        return "\(base) \(number)"
    }

    /// Puts `layer` just above the layer with `id`, or on top.
    package mutating func insert(_ layer: Layer, above id: Layer.ID?) {
        if let id, let index = index(of: id) {
            var layer = layer
            // Into the same group, so the group stays in one piece.
            if layer.groupID == nil { layer.groupID = layers[index].groupID }
            layers.insert(layer, at: index + 1)
        } else {
            layers.append(layer)
        }
    }

    /// A transparent layer the size of the canvas.
    package func emptyLayer(named name: String? = nil, inheritPrecision: Bool = false) -> Layer {
        let pixels = Bitmap.solid(size: size, color: .clear)
        let source = inheritPrecision ? layers.first?.image.precision?.blank(width: pixels.width, height: pixels.height) : nil
        return Layer(name: name ?? nextLayerName(), image: LayerImage(pixels, precision: source), canvasSize: size)
    }

    /// An adjustment layer the size of the canvas, changing everything
    /// beneath it with a filter of this kind, its mask showing all of it.
    package func adjustmentLayer(_ kind: LayerFilter.Kind) -> Layer {
        var layer = emptyLayer(named: kind.label)
        layer.adjustment = LayerFilter(kind: kind)
        layer.mask = .revealingAll(size: size)
        return layer
    }

    /// The adjustment layer at `index` as pixels: what it makes of the
    /// layers beneath, for files that have nothing like its filter. Its
    /// mask, opacity and blend mode stay settings of the layer.
    package func flattenedAdjustment(at index: Int) -> Layer {
        var layer = layers[index]
        var plain = layer.with(opacity: 1, blendMode: .normal)
        plain.mask = nil
        plain.isVisible = true
        let below = displayLayers[..<index].filter(\.isVisible)
        layer.image = LayerImage(CompositionRenderer.render(layers: below + [plain], size: size))
        layer.adjustment = nil
        layer.transform = LayerTransform(position: CGPoint(x: size.width / 2, y: size.height / 2))
        return layer
    }

    /// A layer showing `image` in the middle of the canvas, shrunk to fit if
    /// it is larger: scaled rather than resampled, so the pixels stay as sharp
    /// as they came until something is painted on them.
    package func layer(showing image: CGImage, named name: String) -> Layer {
        let imageSize = CGSize(width: image.width, height: image.height)
        let fit = min(1, min(size.width / imageSize.width, size.height / imageSize.height))
        return Layer(
            name: name, image: LayerImage(image),
            transform: LayerTransform(position: CGPoint(x: size.width / 2, y: size.height / 2), scaleX: fit, scaleY: fit)
        )
    }

    @discardableResult
    package mutating func duplicate(_ id: Layer.ID) -> Layer.ID? {
        guard let index = index(of: id) else { return nil }
        var copy = layers[index]
        copy.id = UUID()
        copy.name = String(localized: "Layer.CopyName \(copy.name)")
        copy.isLocked = false
        layers.insert(copy, at: index + 1)
        return copy.id
    }

    /// Moves a layer step by step up (towards the top) or down the stack,
    /// as the Layers panel shows it: past a layer in its own group, into
    /// a group it meets, at that group's near end, or out of its own group
    /// at either end of it.
    package mutating func move(_ id: Layer.ID, by offset: Int) {
        for _ in 0..<abs(offset) {
            guard let index = index(of: id) else { return }
            let groupID = layers[index].groupID
            let neighbour = offset > 0 ? index + 1 : index - 1
            guard layers.indices.contains(neighbour) else {
                // At an end of the stack, it can still leave its group.
                guard let group = group(groupID) else { return }
                layers[index].groupID = group.parentID
                continue
            }
            let other = layers[neighbour]
            if other.groupID == groupID {
                layers.swapAt(index, neighbour)
            } else if let child = ancestors(of: other.groupID).first(where: { $0.parentID == groupID }) {
                // Into the group beside it, one level at a time.
                layers[index].groupID = child.id
            } else {
                // At the end of its own group: out into the one around it.
                layers[index].groupID = group(groupID)?.parentID
            }
        }
        normalizeGroups()
    }

    /// Whether a layer can be painted into the one beneath it: both show,
    /// neither is locked, they are in the same group, and the one beneath
    /// has pixels of its own rather than being an adjustment.
    package func canMergeDown(_ id: Layer.ID) -> Bool {
        guard let index = index(of: id), index > 0 else { return false }
        let lower = layers[index - 1], upper = layers[index]
        return lower.groupID == upper.groupID && lower.isVisible && upper.isVisible
            && !lower.isAdjustment && !isLocked(lower) && !isLocked(upper)
    }

    /// Paints a layer into the one beneath it and keeps the result under the
    /// lower layer's name. Returns the merged layer.
    @discardableResult
    package mutating func mergeDown(_ id: Layer.ID) -> Layer.ID? {
        guard canMergeDown(id), let index = index(of: id) else { return nil }
        let lower = layers[index - 1]
        let upper = layers[index]
        // Two vector layers that mix plainly stay one vector layer.
        if var lowerVector = lower.vector, let upperVector = upper.vector,
           upper.blendMode == .normal, upper.opacity >= 1, lower.opacity >= 1, upper.filters.isEmpty, upper.mask == nil,
           lower.filters.isEmpty, lower.mask == nil, upper.fillOpacity >= 1, lower.fillOpacity >= 1,
           upper.effects.isEmpty, lower.effects.isEmpty, !upper.isClipped, !lower.isClipped {
            let toLower = upper.affineTransform.concatenating(lower.affineTransform.inverted())
            lowerVector.paths += upperVector.paths.map { path in
                var path = path.mappingNodes { $0.mapped(toLower) }
                path.id = UUID()
                return path
            }
            var merged = lower
            merged.setVector(lowerVector)
            layers.replaceSubrange((index - 1)...index, with: [merged])
            return merged.id
        }
        // Drawn on their own: the lower layer as the base, the upper clipped
        // to it only if it was clipped to it rather than to a layer below.
        var top = upper
        top.isClipped = upper.isClipped && !lower.isClipped
        // Only a layer clipped to the lower one fades with it.
        let bakesOpacity = !top.isClipped
        var base = lower.with(opacity: bakesOpacity ? lower.opacity : 1, blendMode: .normal)
        base.isClipped = false
        let merged = Composition(size: size, layers: [base, top]).mergedImage()
        var result = Layer(name: lower.name, image: merged, canvasSize: size)
        result.id = lower.id
        result.opacity = bakesOpacity ? 1 : lower.opacity
        result.blendMode = lower.blendMode
        result.groupID = lower.groupID
        result.isClipped = lower.isClipped
        layers.replaceSubrange((index - 1)...index, with: [result])
        normalizeGroups()
        return result.id
    }

    package func mergedImage() -> LayerImage {
        if let stack = PrecisionStack(self) {
            let width = Int(size.width.rounded()), height = Int(size.height.rounded())
            let planes = stack.merged(self, width: width, height: height)
            let raster = PrecisionRaster(mode: stack.format.mode, depth: stack.format.depth,
                                         planes: planes.map { Data($0) }, profile: stack.format.profile)
            if let preview = PSDReader.preview(raster, width: width, height: height) {
                return LayerImage(preview, precision: raster)
            }
        }
        return LayerImage(CompositionRenderer.render(self))
    }

    /// Draws every visible layer into one.
    package mutating func flatten() -> Layer.ID {
        let layer = Layer(
            name: String(localized: "Layer.DefaultName.Background"), image: mergedImage(), canvasSize: size
        )
        layers = [layer]
        groups = []
        return layer.id
    }

    /// Turns a layer into plain pixels covering the canvas one for one, its
    /// filters and effects painted in. Text stops being editable.
    package mutating func rasterize(_ id: Layer.ID) {
        guard let index = index(of: id) else { return }
        layers[index] = layers[index].rasterized(in: size)
    }

    // MARK: - Canvas

    /// Changes the canvas, carrying layers and their placement with it.
    private mutating func transformCanvas(to newSize: CGSize, by transform: CGAffineTransform, rotation: Double = 0,
                                          flipX: Bool = false, flipY: Bool = false) {
        guard Bitmap.fits(newSize) else { return }
        let placement = PrecisionPlacement(source: size, frame: CGRect(origin: .zero, size: newSize), transform: transform)
        channels = channels.map { channel in
            if let placement, let native = channel.moved(by: placement) { return native }
            var moved = channel
            moved.photoshopSamples = nil
            let mask = channel.selection(in: size)?.applying(transform, canvasSize: newSize)
            moved.samples = Data(mask?.coverage(width: Int(newSize.width), height: Int(newSize.height)) ?? [UInt8](repeating: 0, count: Int(newSize.width) * Int(newSize.height)))
            return moved
        }
        size = newSize
        guides = guides.compactMap { $0.applying(transform, in: newSize) }
        func movedRegion(_ artboard: Artboard) -> Artboard? {
            var moved = artboard
            moved.rect = artboard.rect.applying(transform).standardized.intersection(CGRect(origin: .zero, size: newSize))
            return moved.rect.width >= 1 && moved.rect.height >= 1 ? moved : nil
        }
        artboards = artboards.compactMap(movedRegion)
        slices = slices.compactMap(movedRegion)
        canvasChange.apply(transform, rotation: rotation, flipX: flipX, flipY: flipY)
        func moved(_ placement: LayerTransform) -> LayerTransform {
            var placement = placement
            placement.position = placement.position.applying(transform)
            placement.rotation += rotation
            if flipX {
                placement.scaleX = -placement.scaleX
                placement.rotation = -placement.rotation
            }
            if flipY {
                placement.scaleY = -placement.scaleY
                placement.rotation = -placement.rotation
            }
            return placement
        }
        for index in layers.indices {
            layers[index].transform = moved(layers[index].transform)
        }
        for index in groups.indices {
            if let mask = groups[index].mask { groups[index].mask?.transform = moved(mask.transform) }
        }
        for index in layerComps.indices {
            layerComps[index].states = layerComps[index].states.mapValues { state in
                var state = state
                state.transform = moved(state.transform)
                return state
            }
        }
    }

    /// What becomes of the picture when the canvas changes size.
    package enum CanvasResize: String, CaseIterable, Identifiable, Sendable {
        /// The picture keeps its size and sits at the anchor; the canvas
        /// grows around it or crops it.
        case anchor
        /// The picture scales evenly to fit the new canvas, sitting at the
        /// anchor in whatever room is left over.
        case proportional
        /// The picture scales along each side on its own to fill the canvas
        /// exactly.
        case stretch

        package var id: String { rawValue }

        /// Stretching fills the canvas, so there is nothing to anchor.
        package var usesAnchor: Bool { self != .stretch }
    }

    /// Gives the canvas a new size, doing to the picture what `mode` says.
    /// `anchor` is a unit point: where the picture sits in any room left.
    package mutating func resize(to newSize: CGSize, mode: CanvasResize, anchor: CGPoint = CGPoint(x: 0.5, y: 0.5)) {
        switch mode {
        case .anchor:
            resizeCanvas(to: newSize, anchor: anchor)
        case .stretch:
            resizeImage(to: newSize)
        case .proportional:
            let factor = min(newSize.width / size.width, newSize.height / size.height)
            let scaled = CGSize(width: size.width * factor, height: size.height * factor)
            scaleLayers(
                to: newSize, scaleX: factor, scaleY: factor,
                offset: CGPoint(x: (newSize.width - scaled.width) * anchor.x, y: (newSize.height - scaled.height) * anchor.y)
            )
        }
    }

    /// Scales the whole picture to a new size. The layers are scaled where
    /// they are rather than resampled, so nothing is lost until they are
    /// painted on.
    package mutating func resizeImage(to newSize: CGSize) {
        scaleLayers(to: newSize, scaleX: newSize.width / size.width, scaleY: newSize.height / size.height, offset: .zero)
    }

    private mutating func scaleLayers(to newSize: CGSize, scaleX: Double, scaleY: Double, offset: CGPoint) {
        transformCanvas(
            to: newSize,
            by: CGAffineTransform(translationX: offset.x, y: offset.y).scaledBy(x: scaleX, y: scaleY)
        )
        canvasChange.scale(x: scaleX, y: scaleY)
        for index in groups.indices where groups[index].mask != nil {
            groups[index].mask?.transform.scaleX *= scaleX
            groups[index].mask?.transform.scaleY *= scaleY
        }
        for index in layers.indices {
            let oldImageSize = layers[index].image.size, oldTransform = layers[index].transform
            defer {
                let layer = layers[index]
                for comp in layerComps.indices {
                    guard var state = layerComps[comp].states[layer.id] else { continue }
                    if oldTransform.scaleX != 0 { state.transform.scaleX *= layer.transform.scaleX / oldTransform.scaleX }
                    if oldTransform.scaleY != 0 { state.transform.scaleY *= layer.transform.scaleY / oldTransform.scaleY }
                    if state.imageSize == oldImageSize { state.imageSize = layer.image.size }
                    layerComps[comp].states[layer.id] = state
                }
            }
            layers[index].transform.scaleX *= scaleX
            layers[index].transform.scaleY *= scaleY
            if let vector = layers[index].vector {
                // Paths are scaled and drawn again rather than stretched.
                let scaling = CGAffineTransform(scaleX: scaleX, y: scaleY)
                let scaled = VectorContent(paths: vector.paths.map { path in
                    var path = path.mappingNodes { $0.mapped(scaling) }
                    path.strokeWidth *= (scaleX + scaleY) / 2
                    path.paints = path.paints?.map { paint in
                        var copy = paint
                        copy.width = paint.width.map { $0 * (scaleX + scaleY) / 2 }
                        return copy
                    }
                    return path
                }, patternOrigin: vector.patternOrigin?.applying(scaling))
                let center = layers[index].transform.position
                layers[index].transform.scaleX /= scaleX
                layers[index].transform.scaleY /= scaleY
                let rendered = VectorRenderer.render(scaled)
                layers[index].vector = rendered.content
                layers[index].image = LayerImage(rendered.image)
                layers[index].transform.position = center
            }
            if var text = layers[index].text {
                // Text is set again rather than stretched, so it stays crisp.
                let factor = (scaleX + scaleY) / 2
                text.fontSize *= factor
                text.boxWidth = text.boxWidth.map { $0 * factor }
                layers[index].text = text
                layers[index].transform.scaleX /= factor
                layers[index].transform.scaleY /= factor
                layers[index].image = LayerImage(TextRenderer.render(text))
            }
        }
    }

    /// Grows or shrinks the canvas around the picture without scaling it.
    /// `anchor` is the unit point of the old canvas that stays put.
    package mutating func resizeCanvas(to newSize: CGSize, anchor: CGPoint = CGPoint(x: 0.5, y: 0.5), extend: Bool = false) {
        guard Bitmap.fits(newSize) else { return }
        let expands = newSize.width > size.width || newSize.height > size.height
        let source = extend && expands ? Bitmap.pixels(of: CompositionRenderer.render(self)) : nil
        let native = source.flatMap { pixels -> (PrecisionRaster, [[UInt8]])? in
            guard let stack = PrecisionStack(self) else { return nil }
            return (stack.format, stack.merged(self, width: pixels.width, height: pixels.height))
        }
        let dx = (newSize.width - size.width) * anchor.x
        let dy = (newSize.height - size.height) * anchor.y
        transformCanvas(to: newSize, by: CGAffineTransform(translationX: dx, y: dy))
        guard let source else { return }
        let w = Int(newSize.width), h = Int(newSize.height)
        func mirror(_ coordinate: Int, _ side: Int) -> Int {
            let index = abs(coordinate < 0 ? coordinate + 1 : coordinate) % (side * 2)
            return min(index, side * 2 - 1 - index)
        }
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let stride = (native?.0.depth ?? 8) / 8
        var planes = [[UInt8]](repeating: [UInt8](repeating: 0, count: native == nil ? 0 : w * h * stride), count: native?.1.count ?? 0)
        let left = Int(dx.rounded()), top = Int(dy.rounded())
        for y in 0..<h {
            let sy = mirror(y - top, source.height)
            let inside = (0..<source.height).contains(y - top)
            for x in 0..<w {
                if inside && (0..<source.width).contains(x - left) { continue }
                let from = (sy * source.width + mirror(x - left, source.width)) * 4
                let to = (y * w + x) * 4
                for c in 0..<4 { bytes[to + c] = source.bytes[from + c] }
                if let native {
                    for c in planes.indices {
                        for b in 0..<stride { planes[c][to / 4 * stride + b] = native.1[c][from / 4 * stride + b] }
                    }
                }
            }
        }
        guard let image = PixelBuffer(width: w, height: h, bytes: bytes).makeImage() else { return }
        let precision = native.map { PrecisionRaster(mode: $0.0.mode, depth: $0.0.depth, planes: planes.map { Data($0) }, profile: $0.0.profile) }
        layers.insert(Layer(name: String(localized: "Canvas.Extend"), image: LayerImage(image, precision: precision), canvasSize: size), at: 0)
    }

    /// Keeps only `rect` of the canvas.
    package mutating func crop(to rect: CGRect) {
        let rect = rect.standardized.integral.intersection(canvasRect)
        guard rect.width >= 1, rect.height >= 1 else { return }
        transformCanvas(to: rect.size, by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
    }

    /// Turns the picture `angle` radians clockwise about the canvas's middle,
    /// then crops to the largest rectangle of the canvas's own proportions
    /// the turned picture still fills, so no empty corners show.
    package mutating func straighten(by angle: Double) {
        guard abs(angle) > 0.0001 else { return }
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let turn = CGAffineTransform(translationX: center.x, y: center.y)
            .rotated(by: angle)
            .translatedBy(x: -center.x, y: -center.y)
        transformCanvas(to: size, by: turn, rotation: angle)
        let cos = abs(Foundation.cos(angle)), sin = abs(Foundation.sin(angle))
        let factor = min(
            size.width / (size.width * cos + size.height * sin),
            size.height / (size.width * sin + size.height * cos)
        )
        let kept = CGSize(width: (size.width * factor).rounded(.down), height: (size.height * factor).rounded(.down))
        crop(to: CGRect(
            x: ((size.width - kept.width) / 2).rounded(.up), y: ((size.height - kept.height) / 2).rounded(.up),
            width: kept.width, height: kept.height
        ))
    }

    /// Keeps only what lies within `quad` — four canvas points, clockwise
    /// from the top left — flattened square-on into a rectangle as wide and
    /// tall as the quad's longer sides. Every layer becomes plain pixels.
    package mutating func perspectiveCrop(to quad: [CGPoint]) {
        guard quad.count == 4 else { return }
        func distance(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(b.x - a.x, b.y - a.y) }
        let newSize = CGSize(
            width: max(distance(quad[0], quad[1]), distance(quad[3], quad[2])).rounded(),
            height: max(distance(quad[0], quad[3]), distance(quad[1], quad[2])).rounded()
        )
        guard newSize.width >= 2, newSize.height >= 2,
              Bitmap.fits(newSize)
        else { return }
        let oldSize = size
        guard let placement = PrecisionPlacement(source: oldSize, frame: CGRect(origin: .zero, size: newSize), quad: quad) else { return }
        func flattened(_ image: CGImage) -> CGImage {
            Self.flatten(image, quad: quad, canvasSize: oldSize, to: newSize)
        }
        func corrected(_ image: LayerImage, mask: Bool = false) -> LayerImage {
            guard let source = image.precision, source.matches(width: placement.sourceWidth, height: placement.sourceHeight),
                  !mask || source.mode == 1 else { return LayerImage(flattened(image.cgImage)) }
            let planes = mask ? [Array(source.planes[0])] : source.developed()
            let moved = placement.render(source, planes: planes, mask: nil, singlePlane: mask)
            let raster = PrecisionRaster(mode: source.mode, depth: source.depth, planes: moved.planes.map { Data($0) }, profile: source.profile)
            if mask {
                var bytes: [UInt8] = []
                bytes.reserveCapacity(placement.width * placement.height * 4)
                for i in 0..<(placement.width * placement.height) {
                    let value = UInt8((min(1, max(0, raster.sample(moved.planes[0], i))) * 255).rounded())
                    bytes.append(contentsOf: [value, value, value, value])
                }
                if let pixels = PixelBuffer(width: placement.width, height: placement.height, bytes: bytes).makeImage() {
                    return LayerImage(pixels, precision: raster)
                }
            } else if let pixels = PSDReader.preview(raster, width: placement.width, height: placement.height) {
                return LayerImage(pixels, precision: raster)
            }
            return LayerImage(flattened(image.cgImage))
        }
        var nextCanvasChange = canvasChange
        nextCanvasChange.applyProjective(quad: quad, to: newSize)
        layers = layers.map { layer in
            let keptStandIn = layer.pixelmator?.standIn != nil
                && layer.image === layer.pixelmator?.image
                && layer.mask?.image === layer.pixelmator?.mask
                && layer.mask?.isEnabled == layer.pixelmator?.standIn?.isMaskEnabled
            var flat = layer.aligned(in: oldSize)
            flat.image = corrected(flat.image)
            flat.smartObject = nil
            if let mask = flat.mask { flat.mask?.image = corrected(mask.image, mask: true) }
            if let mask = flat.filterMask { flat.filterMask?.image = corrected(mask.image, mask: true) }
            flat.transform = LayerTransform(position: CGPoint(x: newSize.width / 2, y: newSize.height / 2))
            if keptStandIn {
                flat.pixelmator?.image = flat.image
                flat.pixelmator?.mask = flat.mask?.image
                flat.pixelmator?.standIn?.transform = flat.transform
                flat.pixelmator?.standIn?.baseline = nextCanvasChange
            }
            return flat
        }
        for index in groups.indices {
            guard let mask = groups[index].mask else { continue }
            var precision: PrecisionRaster?
            if let source = mask.image.precision, source.mode == 1, source.matches(width: mask.image.width, height: mask.image.height),
               let canvas = PrecisionPlacement(source: mask.image.size, frame: CGRect(origin: .zero, size: oldSize),
                                               transform: mask.transform.affineTransform(for: mask.image.size)) {
                let samples = canvas.render(source, planes: [Array(source.planes[0])], mask: nil, singlePlane: true)
                precision = PrecisionRaster(mode: 1, depth: source.depth, planes: [Data(samples.planes[0])], profile: nil)
            }
            groups[index].mask = GroupMask(
                image: corrected(LayerImage(mask.canvasImage(size: oldSize), precision: precision), mask: true),
                transform: LayerTransform(position: CGPoint(x: newSize.width / 2, y: newSize.height / 2)),
                isEnabled: mask.isEnabled
            )
        }
        for index in channels.indices {
            if let moved = channels[index].moved(by: placement) {
                channels[index] = moved
                continue
            }
            channels[index].photoshopSamples = nil
            if let mask = channels[index].selection(in: oldSize)?.mask(canvasSize: oldSize),
               let pixels = Bitmap.pixels(of: flattened(mask.image(inverted: false))) {
                channels[index].samples = Data(stride(from: 0, to: pixels.bytes.count, by: 4).map { pixels.bytes[$0] })
            } else {
                channels[index].samples = Data(count: Int(newSize.width * newSize.height))
            }
        }
        func movedRegion(_ region: Artboard) -> Artboard? {
            let mask = Selection(shape: .rectangle(region.rect)).mask(canvasSize: oldSize)
            guard let mask, let pixels = Bitmap.pixels(of: flattened(mask.image(inverted: false))) else { return nil }
            let bytes = stride(from: 0, to: pixels.bytes.count, by: 4).map { pixels.bytes[$0] }
            guard let area = SelectionMask(bytes: bytes, width: pixels.width, height: pixels.height) else { return nil }
            var moved = region
            moved.rect = area.bounds
            return moved
        }
        artboards = artboards.compactMap(movedRegion)
        slices = slices.compactMap(movedRegion)
        // Every layer is plain pixels in one place now, whatever a comp had.
        let flatPlace = LayerTransform(position: CGPoint(x: newSize.width / 2, y: newSize.height / 2))
        for index in layerComps.indices {
            layerComps[index].states = layerComps[index].states.mapValues { state in
                var state = state
                state.transform = flatPlace
                state.imageSize = newSize
                return state
            }
        }
        size = newSize
        guides = []
        canvasChange = nextCanvasChange
    }

    /// `image`, the size of a canvas of `canvasSize`, with `quad` pulled out
    /// to fill an image of `newSize`.
    private static func flatten(_ image: CGImage, quad: [CGPoint], canvasSize: CGSize, to newSize: CGSize) -> CGImage {
        let scaleX = Double(image.width) / canvasSize.width, scaleY = Double(image.height) / canvasSize.height
        // Core Image counts y up from the bottom.
        func ci(_ point: CGPoint) -> CGPoint {
            CGPoint(x: point.x * scaleX, y: Double(image.height) - point.y * scaleY)
        }
        let input = CIImage(cgImage: image)
        guard let corrected = CIFilter(name: "CIPerspectiveCorrection", parameters: [
            kCIInputImageKey: input,
            "inputTopLeft": CIVector(cgPoint: ci(quad[0])),
            "inputTopRight": CIVector(cgPoint: ci(quad[1])),
            "inputBottomRight": CIVector(cgPoint: ci(quad[2])),
            "inputBottomLeft": CIVector(cgPoint: ci(quad[3])),
            "inputCrop": true,
        ])?.outputImage, corrected.extent.width > 0, corrected.extent.height > 0 else {
            return Bitmap.solid(size: newSize, color: .clear)
        }
        let fitted = corrected
            .transformed(by: CGAffineTransform(translationX: -corrected.extent.minX, y: -corrected.extent.minY))
            .transformed(by: CGAffineTransform(
                scaleX: newSize.width / corrected.extent.width, y: newSize.height / corrected.extent.height
            ))
        let rect = CGRect(origin: .zero, size: newSize)
        return ImageProcessing.context.createCGImage(
            fitted.cropped(to: rect), from: rect, format: .RGBA8, colorSpace: Bitmap.colorSpace
        ) ?? Bitmap.solid(size: newSize, color: .clear)
    }

    /// The turn that makes a line drawn from `start` to `end` level, or
    /// upright if it is nearer upright: what the Straighten tool applies.
    package static func straighteningAngle(from start: CGPoint, to end: CGPoint) -> Double {
        var angle = atan2(end.y - start.y, end.x - start.x)
        // Which way the line was drawn does not matter.
        if angle > .pi / 2 { angle -= .pi }
        if angle <= -.pi / 2 { angle += .pi }
        if abs(angle) <= .pi / 4 { return -angle }
        return (angle > 0 ? .pi / 2 : -.pi / 2) - angle
    }

    /// The transform `rotate(clockwise:)` applies to canvas points.
    package func rotationTransform(clockwise: Bool) -> CGAffineTransform {
        clockwise
            ? CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: size.height, ty: 0)
            : CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: size.width)
    }

    /// Turns the picture a quarter turn.
    package mutating func rotate(clockwise: Bool) {
        let transform = rotationTransform(clockwise: clockwise)
        transformCanvas(
            to: CGSize(width: size.height, height: size.width), by: transform,
            rotation: clockwise ? .pi / 2 : -.pi / 2
        )
    }

    package func flipTransform(horizontal: Bool) -> CGAffineTransform {
        horizontal
            ? CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: size.width, ty: 0)
            : CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height)
    }

    /// Mirrors the picture.
    package mutating func flip(horizontal: Bool) {
        transformCanvas(to: size, by: flipTransform(horizontal: horizontal), flipX: horizontal, flipY: !horizontal)
    }
}

extension Layer {
    package func with(opacity: Double, blendMode: LayerBlendMode) -> Layer {
        var copy = self
        copy.opacity = opacity
        copy.blendMode = blendMode
        copy.isVisible = true
        return copy
    }

    /// The layer's own pixels drawn into canvas-sized ones at its place, so
    /// they line up with the canvas, which is what painting needs. Its
    /// filters are kept as filters. Unchanged if it already lines up.
    package func aligned(in canvasSize: CGSize) -> Layer {
        guard !isAligned(to: canvasSize) else { return self }
        var placed = self
        placed.filters = []
        placed.effects = []
        placed.mask = nil
        placed.opacity = 1
        placed.fillOpacity = 1
        placed.blendMode = .normal
        placed.isVisible = true
        var result = self
        let placement = PrecisionPlacement(self, frame: CGRect(origin: .zero, size: canvasSize))
        var nativeMask: PrecisionRaster?
        if let source = image.precision, source.matches(width: image.width, height: image.height),
           let placement, text == nil, vector == nil, smartObject == nil, adjustment == nil {
            let maskData = mask?.image.precision.flatMap { mask -> [UInt8]? in
                guard mask.mode == 1, mask.depth == source.depth, mask.matches(width: image.width, height: image.height) else { return nil }
                return Array(mask.planes[0])
            }
            let samples = placement.render(source, planes: source.developed(), mask: maskData)
            let raster = PrecisionRaster(mode: source.mode, depth: source.depth, planes: samples.planes.map { Data($0) }, profile: source.profile)
            if let pixels = PSDReader.preview(raster, width: placement.width, height: placement.height) {
                result.image = LayerImage(pixels, precision: raster)
            } else {
                result.image = LayerImage(CompositionRenderer.render(layers: [placed], size: canvasSize))
            }
            if let values = samples.mask {
                nativeMask = PrecisionRaster(mode: 1, depth: source.depth, planes: [Data(values)], profile: nil)
            }
        } else {
            result.image = LayerImage(CompositionRenderer.render(layers: [placed], size: canvasSize))
        }
        result.text = nil
        result.vector = nil
        // Moved off its own pixels, it can no longer be drawn from its contents.
        result.smartObject = nil
        result.transform = LayerTransform(position: CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2))
        if let mask { result.mask?.image = LayerImage(onCanvas(mask, canvasSize: canvasSize), precision: nativeMask) }
        if let filterMask { result.filterMask?.image = LayerImage(onCanvas(filterMask, canvasSize: canvasSize)) }
        return result
    }

    /// One of the layer's masks drawn where it lies on the canvas. Off the
    /// layer's old edges it shows everything, so paint added there later
    /// is seen.
    private func onCanvas(_ mask: LayerMask, canvasSize: CGSize) -> CGImage {
        let transform = affineTransform
        let size = image.size
        return Bitmap.render(size: canvasSize) { context in
            context.setFillColor(RGBAColor.white.cgColor)
            context.fill(CGRect(origin: .zero, size: canvasSize))
            context.concatenate(transform)
            context.clear(CGRect(origin: .zero, size: size))
            Bitmap.draw(mask.image.cgImage, in: CGRect(origin: .zero, size: size), context: context)
        }
    }

    /// The layer as it shows, filters and all, drawn into plain pixels that
    /// line up with the canvas.
    package func rasterized(in canvasSize: CGSize) -> Layer {
        guard !isAligned(to: canvasSize) || hasActiveFilters || activeMask != nil || isStyled else {
            var result = self
            result.smartObject = nil
            result.filters = []
            result.filterMask = nil
            result.effects = []
            result.mask = nil
            return result
        }
        var placed = self
        placed.opacity = 1
        placed.blendMode = .normal
        placed.isVisible = true
        let image = CompositionRenderer.render(layers: [placed], size: canvasSize)
        var result = self
        result.image = LayerImage(image)
        result.text = nil
        result.vector = nil
        result.smartObject = nil
        result.filters = []
        result.filterMask = nil
        result.effects = []
        result.fillOpacity = 1
        result.mask = nil
        result.transform = LayerTransform(position: CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2))
        return result
    }

    /// The layer's visible pixels as they look on the canvas, past its edges
    /// too, and where they lie on it. Nothing if none can be seen.
    package func visiblePixels(in canvasSize: CGSize) -> (image: CGImage, frame: CGRect)? {
        guard !isAdjustment else { return nil }
        var placed = self
        placed.opacity = 1
        placed.blendMode = .normal
        placed.isVisible = true
        let styled = placed.styledImage
        var frame = placed.paddedRect(imageWidth: styled.composite.width, padding: styled.padding)
            .applying(affineTransform).integral
        if !Bitmap.fits(frame.size) { frame = frame.intersection(CGRect(origin: .zero, size: canvasSize)) }
        guard !frame.isEmpty else { return nil }
        let image = Bitmap.render(size: frame.size) { context in
            context.translateBy(x: -frame.minX, y: -frame.minY)
            CompositionRenderer.draw([placed], in: context)
        }
        guard let pixels = Bitmap.pixels(of: image) else { return nil }
        let visible = PSDWriter.opaqueBounds(pixels)
        guard !visible.isEmpty, let cropped = image.cropping(to: visible) else { return nil }
        return (cropped, visible.offsetBy(dx: frame.minX, dy: frame.minY))
    }
}
