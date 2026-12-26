import Paintbrush
import SwiftUI

/// The picture on its workspace: a checkerboard where it is transparent,
/// every layer mixed the way it will be exported, and the outlines of
/// whatever the tool in hand is doing.
///
/// Each layer is its own image view, scaled and turned by the GPU, so moving
/// or zooming never redraws pixels and a stroke redraws only its own layer.
struct CanvasView: View {
    let composition: Composition
    @Bindable var state: EditorState
    var history: CompositionHistory
    var showsChrome = true
    @Environment(\.displayScale) private var displayScale
    #if os(iOS)
    @AppStorage("drawWithApplePencilOnly") private var drawWithApplePencilOnly = false
    #endif

    @ViewBuilder
    var body: some View {
        if !showsChrome {
            layerStack(state.viewport)
        } else {
            let viewport = state.viewport
            ZStack(alignment: .topLeading) {
            Color.workspace

            picture(viewport.level)
                .rotationEffect(.radians(viewport.rotation))
                .frame(width: state.viewportSize.width, height: state.viewportSize.height)
                .allowsHitTesting(false)

            CanvasInteraction(
                began: { sample in
                    state.toolBegan(
                        at: state.viewport.canvasPoint(sample.location), pressure: sample.pressure,
                        azimuth: sample.azimuth, altitude: sample.altitude, time: sample.time,
                        modifiers: sample.modifiers, estimationIndex: sample.estimationIndex
                    )
                },
                moved: { samples in
                    let viewport = state.viewport
                    state.toolMoved(to: samples.map {
                        StrokePoint(
                            location: viewport.canvasPoint($0.location), pressure: $0.pressure,
                            azimuth: $0.azimuth, altitude: $0.altitude, time: $0.time
                        )
                    }, estimationIndices: samples.map(\.estimationIndex))
                },
                ended: { isTap, point in
                    state.toolEnded(isTap: isTap, at: state.viewport.canvasPoint(point))
                },
                cancelled: { state.toolCancelled() },
                hovered: { point in state.hoverPoint = point.map { state.viewport.canvasPoint($0) } },
                zoomed: { factor, anchor in state.zoom(by: factor, around: anchor) },
                panned: { state.pan(by: $0) },
                rotates: state.rotatesWithGestures,
                turned: { angle, anchor in state.rotate(by: angle, around: anchor) },
                turnEnded: { withAnimation(.snappy) { state.settleRotation() } },
                undo: { history.undo() },
                redo: { history.redo() },
                rulerContains: { state.rulerContains($0) },
                rulerMoved: { state.moveRuler(by: $0) },
                rulerTurnBegan: { state.beginTurningRuler() },
                rulerTurned: { state.turnRuler(by: $0, around: $1) },
                rulerResized: { state.resizeRuler(by: $0) }
            )
            #if os(iOS)
            .typing(state.presentedPanel == .text)
            .pencilOnly(drawWithApplePencilOnly && (state.tool.usesStrokes || state.tool == .liquify))
            .predicted { samples in
                let viewport = state.viewport
                state.toolPredicted(samples.map {
                    StrokePoint(
                        location: viewport.canvasPoint($0.location), pressure: $0.pressure,
                        azimuth: $0.azimuth, altitude: $0.altitude, time: $0.time
                    )
                })
            }
            .estimatedUpdated { samples in
                state.updateEstimatedStrokePoints(samples.compactMap { sample in
                    guard let index = sample.estimationIndex else { return nil }
                    return EditorState.EstimatedStrokeUpdate(
                        index: index, pressure: sample.pressure, azimuth: sample.azimuth, altitude: sample.altitude
                    )
                })
            }
            .contextMenu { canvasContextMenu() }
            #elseif os(macOS)
            .drawingOwnCursor(state.tool.usesStrokes || state.tool == .liquify)
            .erasingWithEraserTip { state.useEraserTip($0) }
            #endif
            .accessibilityIdentifier("canvas")

            // The scales run along the view's edges, which only line up
            // with the canvas while it is upright.
            if state.showsRulers, viewport.rotation == 0 {
                Rulers(state: state, viewport: viewport)
            }

            if state.isPreviewingBrushSize {
                BrushSizePreview(brush: state.currentBrush, tool: state.tool, scale: viewport.scale)
                    .position(viewport.restingCenter)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        .animation(.snappy(duration: 0.2), value: state.isPreviewingBrushSize)
        // Exactly the size it is offered. The picture is framed to the size
        // last measured, which would otherwise hold the view at least that
        // big, so a window made smaller pushed the bars over the canvas off
        // its edge.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
        .coordinateSpace(.named(Rulers.coordinateSpace))
        .clipped()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { state.viewportSize = $0 }
        }
    }

    /// Everything drawn on the canvas, laid out level on `viewport`.
    private func picture(_ viewport: CanvasViewport) -> some View {
        ZStack(alignment: .topLeading) {
            // Only the part on screen is drawn: zoomed in, the whole canvas
            // would be many screens of squares.
            let visible = viewport.canvasFrame.intersection(CGRect(origin: .zero, size: viewport.viewportSize))
            if !visible.isNull {
                Checkerboard(phase: CGSize(
                    width: visible.minX - viewport.canvasFrame.minX, height: visible.minY - viewport.canvasFrame.minY
                ))
                .frame(width: visible.width, height: visible.height)
                .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
                .offset(x: visible.minX, y: visible.minY)
            }

            layerStack(viewport)

            CanvasOverlay(composition: composition, state: state, viewport: viewport)

            if state.showsRuler, let ruler = state.ruler {
                RulerView(ruler: ruler, viewport: viewport, dockedSide: state.dockedEdge?.side)
            }
        }
        .frame(width: viewport.viewportSize.width, height: viewport.viewportSize.height, alignment: .topLeading)
    }

    private func layerStack(_ viewport: CanvasViewport) -> some View {
        stacked(StackItem.items(composition.drawItems)[...], viewport)
        .frame(width: viewport.viewportSize.width, height: viewport.viewportSize.height, alignment: .topLeading)
        // Blend modes mix with the layers beneath, not with the checkerboard.
        .compositingGroup()
        .mask(alignment: .topLeading) {
            Rectangle()
                .frame(width: viewport.canvasFrame.width, height: viewport.canvasFrame.height)
                .offset(x: viewport.canvasFrame.minX, y: viewport.canvasFrame.minY)
        }
        .allowsHitTesting(false)
    }

    /// One thing in the stack on the canvas: a layer with any clipped to
    /// it, or a group put together on its own before it mixes.
    private enum StackItem: Identifiable {
        case unit(ClippingUnit)
        case group(LayerGroup, [StackItem])
        /// A group whose layers mix with what is beneath one by one, the
        /// result showing at the group's opacity.
        case faded(LayerGroup, [StackItem])

        var id: UUID {
            switch self {
            case .unit(let unit): return unit.id
            case .group(let group, _), .faded(let group, _): return group.id
            }
        }

        var isVisible: Bool {
            switch self {
            case .unit(let unit): return unit.base.isVisible
            case .group(let group, _), .faded(let group, _): return group.isVisible && group.opacity > 0
            }
        }

        var blendMode: LayerBlendMode {
            switch self {
            case .unit(let unit): return unit.base.blendMode
            case .group(let group, _): return group.blendMode ?? .normal
            case .faded: return .normal
            }
        }

        /// Layers next to each other cut into clipping units, as the
        /// renderer does; groups between them stay whole.
        static func items(_ drawn: [DrawItem]) -> [StackItem] {
            var result: [StackItem] = []
            var run: [Layer] = []
            func flush() {
                result += run.clippingUnits.map { .unit($0) }
                run = []
            }
            for item in drawn {
                switch item {
                case .layer(let layer):
                    run.append(layer)
                case .group(let group, let inside):
                    flush()
                    result.append(.group(group, items(inside)))
                case .faded(let group, let inside):
                    flush()
                    result.append(.faded(group, items(inside)))
                }
            }
            flush()
            return result
        }
    }

    /// Layers drawn bottom first, over `bottom` when they lie on something.
    /// An adjustment layer changes everything drawn before it, a layer in
    /// a blend mode SwiftUI does not have is mixed with it by hand, and a
    /// faded group that passes through mixes into it, so the stack is
    /// split at the topmost one.
    private func stacked(_ items: ArraySlice<StackItem>, _ viewport: CanvasViewport, over bottom: AnyView? = nil) -> AnyView {
        let splits: (StackItem) -> Bool = { item in
            guard item.isVisible else { return false }
            if case .unit(let unit) = item, unit.base.isActiveAdjustment { return true }
            if case .faded = item { return true }
            return item.blendMode.isCustom
        }
        if let index = items.lastIndex(where: splits) {
            let item = items[index]
            let below = stacked(items[..<index], viewport, over: bottom)
            return AnyView(ZStack(alignment: .topLeading) {
                if case .unit(let unit) = item, unit.base.isAdjustment {
                    adjusted(below, by: unit.base, viewport)
                } else if case .faded(let group, let inside) = item {
                    // What is beneath, and that with the group's layers
                    // mixed into it, in the group's share of each.
                    ZStack(alignment: .topLeading) {
                        below.compositingGroup().opacity(1 - group.opacity)
                        stacked(inside[...], viewport, over: below).compositingGroup()
                            .opacity(group.opacity)
                            .blendMode(.plusLighter)
                    }
                    .compositingGroup()
                } else {
                    blended(below, itemView(item, mixing: false, viewport), mode: item.blendMode, viewport)
                }
                stacked(items[(index + 1)...], viewport)
            }
            .frame(width: viewport.viewportSize.width, height: viewport.viewportSize.height, alignment: .topLeading))
        }
        return AnyView(ZStack(alignment: .topLeading) {
            if let bottom { bottom }
            ForEach(Array(items)) { item in
                itemView(item, mixing: true, viewport)
            }
        }
        .frame(width: viewport.viewportSize.width, height: viewport.viewportSize.height, alignment: .topLeading))
    }

    /// One item of the stack as it shows, mixing with what is beneath in
    /// its blend mode, or with none when `mixing` is false so the caller can.
    private func itemView(_ item: StackItem, mixing: Bool, _ viewport: CanvasViewport) -> AnyView {
        switch item {
        case .unit(let unit):
            var base = unit.base
            if !mixing { base.blendMode = .normal }
            let clipped = unit.clipped.filter(\.isVisible)
            if base.isVisible, clipped.isEmpty {
                return AnyView(layerView(base, viewport))
            } else if base.isVisible, !base.isAdjustment {
                return AnyView(clippingGroup(base, clipped: clipped, viewport))
            }
            return AnyView(EmptyView())
        case .group(let group, let inside):
            guard item.isVisible else { return AnyView(EmptyView()) }
            var together = AnyView(stacked(inside[...], viewport).compositingGroup())
            if let mask = group.activeMask {
                let strokes = groupMaskStrokes(on: group.id)
                // The mask drawn at its place, as an adjustment layer's is.
                together = AnyView(together.mask(alignment: .topLeading) {
                    LayerView(
                        layer: Layer(name: group.name, image: mask.image, transform: mask.transform),
                        displayed: mask.image.cgImage, masksItself: false,
                        strokes: strokes, maskStrokes: [], retouch: nil,
                        canvasSize: composition.size, viewport: viewport, displayScale: displayScale
                    )
                })
            }
            return AnyView(together
                .opacity(group.opacity)
                .blendMode(mixing ? item.blendMode.swiftUI : .normal))
        case .faded:
            // Shown, it is where the stack splits.
            return AnyView(EmptyView())
        }
    }

    /// Layers clipped to a base, over `bottom`, split at adjustment layers
    /// as `stacked` does.
    private func stackedClipped(_ bottom: AnyView, _ layers: ArraySlice<Layer>, _ viewport: CanvasViewport) -> AnyView {
        if let index = layers.lastIndex(where: { $0.isActiveAdjustment || $0.blendMode.isCustom }) {
            let below = stackedClipped(bottom, layers[..<index], viewport)
            let layer = layers[index]
            var plain = layer
            plain.blendMode = .normal
            let mixed = layer.isAdjustment ? AnyView(adjusted(below, by: layer, viewport))
                : AnyView(blended(below, layerView(plain, viewport), mode: layer.blendMode, viewport))
            return stackedClipped(mixed, layers[(index + 1)...], viewport)
        }
        return AnyView(ZStack(alignment: .topLeading) {
            bottom
            ForEach(Array(layers)) { layer in
                layerView(layer, viewport)
            }
        }
        .frame(width: viewport.viewportSize.width, height: viewport.viewportSize.height, alignment: .topLeading))
    }

    /// `below` as an adjustment layer changes it, where the adjustment's
    /// mask shows, mixed in as the layer says, worked out by one shader on
    /// `below` with the mask handed to it as an image. Drawing `below` more
    /// than once here would multiply with each adjustment stacked over
    /// another, so only while a stroke is on its way into the mask, which
    /// can only show as a view, is the layer drawn the slower way.
    private func adjusted(_ below: AnyView, by layer: Layer, _ viewport: CanvasViewport) -> AnyView {
        let maskStrokes = strokes(on: layer.id, mask: true)
        if !maskStrokes.isEmpty {
            return adjustedWithStrokes(below, by: layer, maskStrokes: maskStrokes, viewport)
        }
        let cube = layer.adjustment.map(ColorCube.image(for:)) ?? Bitmap.empty
        let cubeSize = layer.adjustment.map(ColorCube.size(for:)) ?? ColorCube.size
        let nearest: Float = layer.adjustment.map(ColorCube.isStepped) == true ? 1 : 0
        let mask = layer.activeMask
        let toMask = mask.map { _ in Self.screenToMask(layer, viewport) } ?? .identity
        let canvas = viewport.canvasFrame
        return AnyView(below.colorEffect(ShaderLibrary.adjustLayers(
            .image(Image(decorative: cube, scale: 1)), .float(Float(cubeSize)), .float(nearest),
            .image(Image(decorative: mask?.image.cgImage ?? Bitmap.empty, scale: 1)), .float(mask == nil ? 0 : 1),
            .float4(toMask.a, toMask.b, toMask.c, toMask.d), .float2(toMask.tx, toMask.ty),
            .float(layer.opacity), .float(Float(layer.blendMode.adjustmentShaderMode)),
            .float2(canvas.minX, canvas.minY), .float(viewport.scale)
        )))
    }

    /// From a point of the canvas view to where it falls on a layer's mask,
    /// 0...1 across, as `LayerView` places the layer.
    private static func screenToMask(_ layer: Layer, _ viewport: CanvasViewport) -> CGAffineTransform {
        let size = layer.image.size
        return layer.affineTransform.concatenating(viewport.transform).inverted()
            .concatenating(CGAffineTransform(scaleX: 1 / max(size.width, 1), y: 1 / max(size.height, 1)))
    }

    /// `below`, and over it `below` as an adjustment layer changes it, where
    /// the mask with the strokes on their way into it shows. As when
    /// exporting, the mixing is done on `below` made opaque and its
    /// transparency put back after.
    private func adjustedWithStrokes(_ below: AnyView, by layer: Layer, maskStrokes: [Stroke], _ viewport: CanvasViewport) -> AnyView {
        let cube = layer.adjustment.map(ColorCube.image(for:)) ?? Bitmap.empty
        let cubeSize = layer.adjustment.map(ColorCube.size(for:)) ?? ColorCube.size
        let nearest: Float = layer.adjustment.map(ColorCube.isStepped) == true ? 1 : 0
        var maskLayer = layer.with(opacity: 1, blendMode: .normal)
        maskLayer.mask = nil
        let opaque = AnyView(below.colorEffect(ShaderLibrary.opaqueColor()))
        let changed = opaque
            .colorEffect(ShaderLibrary.colorCube(
                .image(Image(decorative: cube, scale: 1)), .float(Float(cubeSize)), .float(nearest)
            ))
            .mask(alignment: .topLeading) {
                if let mask = layer.activeMask {
                    LayerView(
                        layer: maskLayer, displayed: mask.image.cgImage, masksItself: false,
                        strokes: maskStrokes, maskStrokes: [], retouch: nil,
                        canvasSize: composition.size, viewport: viewport, displayScale: displayScale
                    )
                } else {
                    Rectangle()
                }
            }
            .opacity(layer.opacity)
        let mixed = layer.blendMode.isCustom
            ? AnyView(blended(opaque, changed, mode: layer.blendMode, viewport))
            : AnyView(ZStack(alignment: .topLeading) {
                opaque
                changed.blendMode(layer.blendMode.swiftUI)
            }
            .frame(width: viewport.viewportSize.width, height: viewport.viewportSize.height, alignment: .topLeading))
        return AnyView(mixed.compositingGroup().mask(alignment: .topLeading) { below })
    }

    /// `top` mixed over `below` in a blend mode SwiftUI does not have. A
    /// shader can only read the view it is applied to, so the two are laid
    /// side by side in one view twice the width, each cut to its own half,
    /// and the shader mixes them into the left half.
    private func blended(_ below: AnyView, _ top: some View, mode: LayerBlendMode, _ viewport: CanvasViewport) -> some View {
        let size = viewport.viewportSize
        let width = size.width.rounded(.up)
        let canvas = viewport.canvasFrame
        return HStack(spacing: 0) {
            below
                .frame(width: width, height: size.height, alignment: .topLeading)
                .clipped()
            top
                .frame(width: width, height: size.height, alignment: .topLeading)
                .clipped()
        }
        .frame(width: width * 2, height: size.height, alignment: .topLeading)
        .drawingGroup()
        .layerEffect(
            ShaderLibrary.blendLayers(
                .float(width), .float(Float(BlendModes.Custom(mode)?.rawValue ?? 0)),
                .float2(canvas.minX, canvas.minY), .float(viewport.scale)
            ),
            maxSampleOffset: CGSize(width: width, height: 0)
        )
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .clipped()
    }

    /// Which part of a layer with effects to show; see `StyledLayer`.
    private enum LayerPart {
        case whole, behind, content, front
    }

    /// One layer as it shows, with whatever is being done to it.
    @ViewBuilder
    private func layerView(_ layer: Layer, _ viewport: CanvasViewport, part: LayerPart = .whole) -> some View {
        if let bent = state.transformPreview, bent.layerID == layer.id {
            // A layer being bent shows as it will be: lined up with the
            // canvas, its mask already in it.
            if part == .whole || part == .content {
                LayerView(
                    layer: Self.canvasAligned(layer, image: bent.image, canvasSize: composition.size),
                    displayed: bent.image, strokes: [], maskStrokes: [], retouch: nil,
                    canvasSize: composition.size, viewport: viewport, displayScale: displayScale
                )
            }
        } else if let preview = state.layerPreview, preview.layerID == layer.id {
            if part == .whole || part == .content {
                liveLayerView(layer, displayed: preview.image, viewport)
            }
        } else if let styled = state.styledDisplay(for: layer) {
            switch part {
            case .whole:
                liveLayerView(layer, displayed: styled.composite, padding: styled.padding, viewport)
            case .content:
                liveLayerView(layer, displayed: styled.content, padding: styled.padding, viewport)
            case .behind, .front:
                if let image = part == .behind ? styled.behind : styled.front {
                    LayerView(
                        layer: layer, displayed: image, padding: styled.padding, masksItself: false,
                        strokes: [], maskStrokes: [], retouch: nil,
                        canvasSize: composition.size, viewport: viewport, displayScale: displayScale
                    )
                }
            }
        } else if part == .whole || part == .content {
            liveLayerView(layer, displayed: state.displayImage(for: layer), viewport)
        }
    }

    /// A layer with the strokes and retouching being done to it drawn over.
    /// An image with effects worked out has its mask in it already; strokes
    /// into the mask show over it until the effects are worked out again.
    private func liveLayerView(
        _ layer: Layer, displayed: CGImage, padding: Double? = nil, _ viewport: CanvasViewport
    ) -> some View {
        let maskStrokes = strokes(on: layer.id, mask: true)
        let reveals = padding != nil && maskStrokes.contains { !$0.isEraser }
        return LayerView(
            layer: layer,
            displayed: displayed,
            padding: padding ?? 0,
            masksItself: padding == nil,
            unmasked: reveals ? state.displayImage(for: layer) : nil,
            strokes: strokes(on: layer.id, mask: false),
            maskStrokes: maskStrokes,
            retouch: retouch(on: layer.id),
            canvasSize: composition.size,
            viewport: viewport,
            displayScale: displayScale
        )
    }

    /// A base and the layers clipped to it, as `CompositionRenderer` draws
    /// them: the base made opaque, the clipped layers mixed over it, all cut
    /// back to the base's shape between the base's effects behind and in
    /// front of it, and put down as the base would be.
    private func clippingGroup(_ base: Layer, clipped: [Layer], _ viewport: CanvasViewport) -> some View {
        let plain = base.with(opacity: 1, blendMode: .normal)
        return ZStack(alignment: .topLeading) {
            layerView(plain, viewport, part: .behind)
            stackedClipped(
                AnyView(layerView(plain, viewport, part: .content).colorEffect(ShaderLibrary.opaqueColor())),
                clipped[...], viewport
            )
            .compositingGroup()
            .mask(alignment: .topLeading) { layerView(plain, viewport, part: .content) }
            layerView(plain, viewport, part: .front)
        }
        .frame(width: viewport.viewportSize.width, height: viewport.viewportSize.height, alignment: .topLeading)
        .compositingGroup()
        .opacity(base.opacity)
        .blendMode(base.blendMode.swiftUI)
    }

    /// `layer` showing `image`, a shrunk copy of the whole canvas, instead
    /// of its own pixels.
    private static func canvasAligned(_ layer: Layer, image: CGImage, canvasSize: CGSize) -> Layer {
        var shown = layer
        shown.image = LayerImage(image)
        shown.mask = nil
        shown.transform = LayerTransform(
            position: CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2),
            scaleX: canvasSize.width / Double(image.width), scaleY: canvasSize.height / Double(image.height)
        )
        return shown
    }

    /// What the retouching brushes are doing to a layer right now.
    private func retouch(on layerID: Layer.ID) -> RetouchOverlay? {
        let strokes = strokes(on: layerID, mask: false).filter { !$0.kind.isPaint }
        let smudge = state.smudge?.layerID == layerID ? state.smudge?.patches ?? [] : []
        guard !strokes.isEmpty || !smudge.isEmpty else { return nil }
        let effect = state.retouchEffect.flatMap { $0.layerID == layerID ? $0 : nil }
        return RetouchOverlay(
            effectStrokes: strokes.filter { $0.kind == effect?.kind },
            effectImage: effect?.image,
            healStrokes: strokes.filter { $0.kind == .heal },
            smudgePatches: smudge
        )
    }

    /// Strokes split where the way they mix with the layer changes, each
    /// run with where it starts and the blend mode it is shown in, so they
    /// show in the order they were drawn.
    static func strokeRuns(_ strokes: [Stroke]) -> [(start: Int, mode: CGBlendMode, strokes: [Stroke])] {
        var runs: [(start: Int, mode: CGBlendMode, strokes: [Stroke])] = []
        for (index, stroke) in strokes.enumerated() {
            // Erasers cut within their run; only paint blends.
            let mode: CGBlendMode = switch stroke.isEraser ? .normal : stroke.blendMode {
            case .multiply: .multiply
            case .plusLighter: .plusLighter
            default: .normal
            }
            if let last = runs.last, last.mode == mode {
                runs[runs.count - 1].strokes.append(stroke)
            } else {
                runs.append((index, mode, [stroke]))
            }
        }
        return runs
    }

    private func displayStroke(_ active: Stroke) -> Stroke {
        guard !state.predictedStrokePoints.isEmpty else { return active }
        var combined = active
        combined.points.append(contentsOf: state.predictedStrokePoints)
        return combined
    }

    private func groupMaskStrokes(on groupID: UUID) -> [Stroke] {
        var strokes = state.pendingStrokes.filter { $0.isGroupMask && $0.layerID == groupID && !$0.hasLanded }.map(\.stroke)
        if let active = state.activeStroke, state.editsGroupMask, state.activeGroupID == groupID {
            strokes.append(contentsOf: state.mirrored(displayStroke(active)))
        }
        return strokes
    }

    private func strokes(on layerID: Layer.ID, mask: Bool) -> [Stroke] {
        // Strokes painted in show only until the layer shows them itself.
        let landedShow = composition[layerID].map { !state.showsCurrentPixels(of: $0) } ?? false
        let pending = state.pendingStrokes.filter { !$0.isGroupMask && $0.layerID == layerID && (!$0.hasLanded || landedShow) }
        var strokes = pending.filter { $0.isMask == mask && !$0.isFilterMask }.map(\.stroke)
        if let active = state.activeStroke, state.activeLayerID == layerID, !state.editsFilterMask, state.editsMask == mask {
            strokes.append(contentsOf: state.mirrored(displayStroke(active)))
        }
        guard !mask else { return strokes }
        // Strokes into the filter mask show as a tint over the layer until
        // the filters are worked out again.
        var onFilterMask = pending.filter(\.isFilterMask).map(\.stroke)
        if let active = state.activeStroke, state.activeLayerID == layerID, state.editsFilterMask {
            onFilterMask.append(contentsOf: state.mirrored(displayStroke(active)))
        }
        return strokes + onFilterMask.map { stroke in
            var tinted = stroke
            tinted.kind = .paint
            tinted.settings.color = stroke.kind == .erase ? RGBAColor(red: 1, green: 0.2, blue: 0.3) : RGBAColor(red: 0.2, green: 0.6, blue: 1)
            tinted.settings.opacity = 0.4
            return tinted
        }
    }

    #if os(iOS)
    private func canvasContextMenu() -> UIMenu {
        let hasLayer = state.activeLayer != nil
        let hasSelection = state.selection != nil
        let hasNoGroup = state.activeGroupID == nil
        let canMergeDown = hasNoGroup && state.activeLayerID.flatMap { state.composition.index(of: $0) }.map { $0 > 0 } ?? false

        func action(
            _ key: String.LocalizationValue, symbol: String, enabled: Bool = true, handler: @escaping () -> Void
        ) -> UIAction {
            UIAction(
                title: String(localized: key),
                image: UIImage(systemName: symbol),
                attributes: enabled ? [] : [.disabled]
            ) { _ in handler() }
        }

        let clipboard = UIMenu(options: .displayInline, children: [
            action("Edit.Cut", symbol: "scissors", enabled: hasSelection) { state.cutToClipboard() },
            action("Edit.Copy", symbol: "doc.on.doc", enabled: hasLayer) { state.copyToClipboard() },
            action("Edit.Paste", symbol: "doc.on.clipboard") { state.pasteFromClipboard() },
        ])
        let selection = UIMenu(options: .displayInline, children: [
            action("Select.All", symbol: "selection.pin.in.out") { state.selectAll() },
            action("Select.Deselect", symbol: "xmark.square", enabled: hasSelection) { state.deselect() },
            action("Select.Invert", symbol: "square.on.square.intersection.dashed", enabled: hasSelection) {
                state.invertSelection()
            },
            action("Select.CopyToLayer", symbol: "plus.square.on.square", enabled: hasSelection) {
                state.copySelectionToNewLayer(cut: false)
            },
            action("Select.Fill", symbol: "drop.fill", enabled: hasSelection) { state.fillSelection() },
            action("Select.CropToSelection", symbol: "crop", enabled: hasSelection) { state.cropToSelection() },
        ])
        let layers = UIMenu(options: .displayInline, children: [
            action("Layers.NewLayer", symbol: "plus") { state.addEmptyLayer() },
            action("Layers.Duplicate", symbol: "square.on.square", enabled: hasLayer && hasNoGroup) {
                state.duplicateActiveLayer()
            },
            action("Layers.MergeDown", symbol: "square.3.layers.3d.down.forward", enabled: canMergeDown) {
                state.mergeActiveLayerDown()
            },
        ])
        let view = UIMenu(options: .displayInline, children: [
            action("Canvas.FitToScreen", symbol: "arrow.down.right.and.arrow.up.left") {
                withAnimation(.snappy) { state.fitCanvas() }
            },
            action("Canvas.ActualSize", symbol: "1.magnifyingglass") {
                withAnimation(.snappy) { state.zoomToActualSize(displayScale: displayScale) }
            },
        ])
        return UIMenu(children: [clipboard, selection, layers, view])
    }
    #endif
}

/// Retouching shown over a layer before it is painted in.
struct RetouchOverlay {
    /// Blur or mosaic strokes, and the blurred or tiled layer they reveal.
    var effectStrokes: [Stroke]
    var effectImage: CGImage?
    /// Where the healing brush has been, shown until it heals.
    var healStrokes: [Stroke]
    /// The smudged pixels so far, canvas-aligned.
    var smudgePatches: [(rect: CGRect, image: CGImage)]
}

/// One layer, placed on screen, with any strokes not yet painted into it.
private struct LayerView: View {
    let layer: Layer
    /// The layer's pixels as they show, filters applied.
    let displayed: CGImage
    /// How far `displayed` reaches past the layer's edges, in its own pixels.
    var padding = 0.0
    /// Whether the layer's mask still has to be applied to `displayed`.
    var masksItself = true
    /// The layer's pixels without its mask, when `displayed` has the mask in
    /// it already: what strokes revealing more of it show.
    var unmasked: CGImage?
    let strokes: [Stroke]
    /// Strokes on their way into the layer's mask.
    let maskStrokes: [Stroke]
    let retouch: RetouchOverlay?
    let canvasSize: CGSize
    let viewport: CanvasViewport
    let displayScale: Double

    var body: some View {
        let image = displayed
        let transform = layer.transform
        let scale = viewport.scale
        // Past twice the screen's resolution, pixels show as squares, which
        // is what someone zoomed that far in is looking for.
        let pixelScale = scale * abs(transform.scaleX) * displayScale
        let content = placed(
            Image(decorative: image, scale: 1).interpolation(pixelScale > 2 ? .none : .high),
            rect: layer.paddedRect(imageWidth: image.width, padding: padding)
        )

        let paintStrokes = strokes.filter(\.kind.isPaint)
        // The eraser on a mask paints it white, revealing the layer.
        let reveals = masksItself || unmasked == nil ? [] : maskStrokes.filter { !$0.isEraser }
        Group {
            if paintStrokes.isEmpty && retouch == nil && reveals.isEmpty {
                content
            } else {
                ZStack(alignment: .topLeading) {
                    content
                    if let unmasked, !reveals.isEmpty {
                        // Its own pixels, until its effects are worked out
                        // with them.
                        ZStack(alignment: .topLeading) {
                            placed(Image(decorative: unmasked, scale: 1))
                        }
                        .frame(width: viewport.viewportSize.width, height: viewport.viewportSize.height, alignment: .topLeading)
                        .mask(alignment: .topLeading) {
                            StrokePreview(strokes: reveals, canvasSize: canvasSize, viewport: viewport)
                        }
                    }
                    if let retouch { RetouchPreview(retouch: retouch, canvasSize: canvasSize, viewport: viewport) }
                    // Strokes that blend with the layer under them can only
                    // do so as views of their own: each run of strokes in
                    // one mode is a view, in the order they were drawn.
                    ForEach(CanvasView.strokeRuns(paintStrokes), id: \.start) { run in
                        StrokePreview(strokes: run.strokes, canvasSize: canvasSize, viewport: viewport)
                            .blendMode(run.mode == .multiply ? .multiply : run.mode == .plusLighter ? .plusLighter : .normal)
                    }
                }
                // The strokes and the layer become one before the layer's
                // opacity and blend mode apply, and the eraser cuts only
                // this layer.
                .compositingGroup()
            }
        }
        .frame(width: viewport.viewportSize.width, height: viewport.viewportSize.height, alignment: .topLeading)
        .mask(alignment: .topLeading) { maskView }
        .opacity(layer.opacity)
        .blendMode(layer.blendMode.swiftUI)
    }

    /// An image covering `rect` of the layer's own pixels — all of them
    /// unless told otherwise — placed where the layer is on screen.
    private func placed(_ image: Image, rect: CGRect? = nil) -> some View {
        let transform = layer.transform
        let size = (rect ?? CGRect(origin: .zero, size: layer.image.size)).size
        let scale = viewport.scale
        return image
            .resizable()
            .frame(width: size.width * abs(transform.scaleX) * scale, height: size.height * abs(transform.scaleY) * scale)
            .scaleEffect(x: transform.scaleX < 0 ? -1 : 1, y: transform.scaleY < 0 ? -1 : 1)
            .rotationEffect(.radians(transform.rotation))
            .position(viewport.screenPoint(transform.position))
    }

    /// What of the layer shows: its mask with any strokes on their way into
    /// it, or everything when it has no mask in use.
    @ViewBuilder
    private var maskView: some View {
        if masksItself, let mask = layer.activeMask {
            ZStack(alignment: .topLeading) {
                placed(Image(decorative: mask.image.cgImage, scale: 1))
                if !maskStrokes.isEmpty {
                    StrokePreview(strokes: maskStrokes, canvasSize: canvasSize, viewport: viewport)
                }
            }
            .frame(width: viewport.viewportSize.width, height: viewport.viewportSize.height, alignment: .topLeading)
            .compositingGroup()
        } else if maskStrokes.contains(where: \.isEraser) {
            // The mask is in the image already: the brush on a mask hides,
            // so only its strokes are cut out of what shows.
            ZStack(alignment: .topLeading) {
                Rectangle()
                StrokePreview(strokes: maskStrokes.filter(\.isEraser), canvasSize: canvasSize, viewport: viewport)
            }
            .frame(width: viewport.viewportSize.width, height: viewport.viewportSize.height, alignment: .topLeading)
            .compositingGroup()
        } else {
            Rectangle()
        }
    }
}

/// The retouching brushes' work in progress: the blur or mosaic showing
/// through the stroke, the smear so far, and a translucent band where the
/// healing brush has been.
private struct RetouchPreview: View {
    let retouch: RetouchOverlay
    let canvasSize: CGSize
    let viewport: CanvasViewport

    var body: some View {
        let frame = viewport.canvasFrame
        ZStack(alignment: .topLeading) {
            if !retouch.smudgePatches.isEmpty {
                Canvas { context, _ in
                    for patch in retouch.smudgePatches {
                        context.draw(
                            Image(decorative: patch.image, scale: 1),
                            in: patch.rect.applying(viewport.transform)
                        )
                    }
                }
            }
            if let image = retouch.effectImage, !retouch.effectStrokes.isEmpty {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
                    .frame(width: viewport.viewportSize.width, height: viewport.viewportSize.height, alignment: .topLeading)
                    .mask(alignment: .topLeading) {
                        StrokePreview(
                            strokes: retouch.effectStrokes.map(\.asMask), canvasSize: canvasSize, viewport: viewport
                        )
                    }
            }
            if !retouch.healStrokes.isEmpty {
                StrokePreview(
                    strokes: retouch.healStrokes.map {
                        var band = $0.asMask
                        band.settings.color = RGBAColor(red: 1, green: 0.55, blue: 0.4)
                        band.settings.opacity = 0.45
                        return band
                    },
                    canvasSize: canvasSize, viewport: viewport
                )
            }
        }
        .frame(width: viewport.viewportSize.width, height: viewport.viewportSize.height, alignment: .topLeading)
    }
}

/// Strokes drawn the way `Stroke.paint` will paint them, in screen space.
private struct StrokePreview: View {
    let strokes: [Stroke]
    let canvasSize: CGSize
    let viewport: CanvasViewport

    var body: some View {
        Canvas { context, _ in
            let transform = viewport.transform
            let scale = viewport.scale
            for stroke in strokes {
                var layer = context
                if let clip = stroke.clip {
                    layer.clip(to: Path(clip.path(in: canvasSize)).applying(transform), style: FillStyle(eoFill: true))
                }
                layer.blendMode = stroke.isEraser ? .destinationOut : .normal
                layer.opacity = stroke.settings.opacity
                layer.drawLayer { group in
                    // As when painting: the stroke is drawn solid, and only
                    // put down at the brush's opacity and blend mode.
                    group.opacity = 1
                    group.blendMode = .normal
                    if stroke.settings.tip == .watercolor && !stroke.isEraser {
                        drawWash(of: stroke, in: &group, transform: transform)
                        return
                    }
                    if stroke.usesDabs {
                        drawDabs(of: stroke, in: &group, transform: transform, scale: scale)
                        return
                    }
                    if stroke.settings.tip == .neon && !stroke.isEraser {
                        drawGlow(of: stroke, in: &group, transform: transform, scale: scale)
                        return
                    }
                    if stroke.settings.featherRadius > 0.5 {
                        group.addFilter(.blur(radius: stroke.settings.featherRadius * scale * 0.5))
                    }
                    let color = stroke.isEraser ? Color.black : stroke.settings.color.withAlpha(1).color
                    drawLine(of: stroke, in: &group, color: color, transform: transform, scale: scale)
                }
            }
        }
        .frame(width: viewport.viewportSize.width, height: viewport.viewportSize.height)
    }
}

extension StrokePreview {
    /// The stroke's line as `Stroke.drawShape` draws it, `widthScale` as wide.
    fileprivate func drawLine(
        of stroke: Stroke, in context: inout GraphicsContext, color: Color, transform: CGAffineTransform,
        scale: Double, widthScale: Double = 1
    ) {
        if stroke.usesVaryingWidth {
            for segment in stroke.segments {
                var path = Path()
                path.move(to: segment.from.applying(transform))
                path.addLine(to: segment.to.applying(transform))
                context.stroke(path, with: .color(color), style: StrokeStyle(
                    lineWidth: segment.width * scale * widthScale, lineCap: .round, lineJoin: .round
                ))
            }
        } else {
            context.stroke(
                Path(stroke.smoothedPath).applying(transform), with: .color(color),
                style: StrokeStyle(lineWidth: stroke.settings.size * scale * widthScale, lineCap: .round, lineJoin: .round)
            )
        }
    }

    /// A neon stroke's haze and core, as `Stroke` paints them.
    fileprivate func drawGlow(of stroke: Stroke, in context: inout GraphicsContext, transform: CGAffineTransform, scale: Double) {
        let color = stroke.settings.color.withAlpha(1).color
        context.drawLayer { haze in
            // A shadow's blur reaches about twice as far as this blur's radius.
            haze.addFilter(.blur(radius: stroke.settings.size * 0.6 * scale))
            drawLine(of: stroke, in: &haze, color: color, transform: transform, scale: scale, widthScale: 0.9)
            drawLine(of: stroke, in: &haze, color: color, transform: transform, scale: scale, widthScale: 0.5)
        }
        drawLine(of: stroke, in: &context, color: color, transform: transform, scale: scale, widthScale: 0.55)
        drawLine(of: stroke, in: &context, color: stroke.glowCore.color, transform: transform, scale: scale, widthScale: 0.3)
    }

    /// A watercolour's wash, as `Stroke.wash` works it out: the part that
    /// can no longer change drawn already, and around the end of the
    /// stroke, worked out again.
    fileprivate func drawWash(of stroke: Stroke, in context: inout GraphicsContext, transform: CGAffineTransform) {
        let raster = StrokeRasterCache.shared.raster(for: stroke, canvasSize: canvasSize)
        var settled = context
        if let tail = raster.tailWash {
            let around = raster.tiles.reduce(tail.rect) { $0.union($1.rect) }
            var outside = Path(around.applying(transform))
            outside.addRect(tail.rect.applying(transform))
            settled.clip(to: outside, style: FillStyle(eoFill: true))
        }
        for tile in raster.tiles {
            settled.draw(Image(decorative: tile.image, scale: 1), in: tile.rect.applying(transform))
        }
        if let tail = raster.tailWash {
            context.draw(Image(decorative: tail.image, scale: 1), in: tail.rect.applying(transform))
        }
    }

    /// A stamped stroke's dabs, placed as `Stroke.drawDabs` places them.
    fileprivate func drawDabs(of stroke: Stroke, in context: inout GraphicsContext, transform: CGAffineTransform, scale: Double) {
        let color = stroke.isEraser ? RGBAColor.black : stroke.settings.color
        // What of the stroke can no longer change is drawn already; only
        // the dabs at its end are stamped here.
        let raster = StrokeRasterCache.shared.raster(for: stroke, canvasSize: canvasSize)
        for tile in raster.tiles {
            context.draw(
                Image(decorative: tile.image, scale: 1).interpolation(stroke.settings.tip == .pixel ? .none : .high),
                in: tile.rect.applying(transform)
            )
        }
        let dabs = raster.tail
        if stroke.settings.tip == .pixel {
            for dab in dabs {
                var square = context
                square.opacity = dab.opacity
                square.fill(
                    Path(dab.square.applying(transform)),
                    with: .color(stroke.paint(of: dab, brush: color).withAlpha(1).color)
                )
            }
            return
        }
        if stroke.pickup != nil, !stroke.isEraser {
            // Mixed paint: the white tip, coloured dab by dab.
            let tip = context.resolve(Image(decorative: stroke.tipImage(in: .white), scale: 1))
            for dab in dabs {
                var stamp = context
                let center = dab.center.applying(transform)
                stamp.translateBy(x: center.x, y: center.y)
                stamp.rotate(by: .radians(dab.angle))
                stamp.scaleBy(x: 1, y: dab.roundness)
                stamp.opacity = dab.opacity
                stamp.addFilter(.colorMultiply(stroke.paint(of: dab, brush: color).withAlpha(1).color))
                let size = dab.diameter * scale
                stamp.draw(tip, in: CGRect(x: -size / 2, y: -size / 2, width: size, height: size))
            }
            return
        }
        var tips: [RGBAColor: GraphicsContext.ResolvedImage] = [:]
        for dab in dabs {
            let paint = stroke.paint(of: dab, brush: color)
            let tip = tips[paint] ?? context.resolve(Image(decorative: stroke.tipImage(in: paint), scale: 1))
            tips[paint] = tip
            var stamp = context
            let center = dab.center.applying(transform)
            stamp.translateBy(x: center.x, y: center.y)
            stamp.rotate(by: .radians(dab.angle))
            stamp.scaleBy(x: 1, y: dab.roundness)
            stamp.opacity = dab.opacity
            let size = dab.diameter * scale
            stamp.draw(tip, in: CGRect(x: -size / 2, y: -size / 2, width: size, height: size))
        }
        if let grain = PaperGrain.image(for: stroke.settings.tip) {
            // The paper, pinned to the canvas so the grain stays put. Each
            // tile upside down, as `Stroke.drawDabs` tiles it into a
            // context whose y runs down.
            var paper = context
            paper.blendMode = .destinationIn
            let origin = CGPoint.zero.applying(transform)
            paper.fill(
                Path(stroke.bounds.applying(transform)),
                with: .tiledImage(
                    Image(decorative: grain, scale: 1, orientation: .downMirrored), origin: origin,
                    scale: stroke.grainScale * scale
                )
            )
        }
    }
}

/// The grey and white squares that stand for transparency.
struct Checkerboard: View {
    var squareSize: CGFloat = 8
    /// How far into the pattern the view starts, so a part of a larger
    /// board lines up with the rest of it.
    var phase: CGSize = .zero

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
            var path = Path()
            let firstColumn = Int((phase.width / squareSize).rounded(.down))
            let firstRow = Int((phase.height / squareSize).rounded(.down))
            let columns = Int(ceil(size.width / squareSize)) + 1
            let rows = Int(ceil(size.height / squareSize)) + 1
            for row in firstRow..<(firstRow + rows) {
                for column in firstColumn..<(firstColumn + columns) where (row + column) % 2 != 0 {
                    path.addRect(CGRect(
                        x: CGFloat(column) * squareSize - phase.width, y: CGFloat(row) * squareSize - phase.height,
                        width: squareSize, height: squareSize
                    ))
                }
            }
            context.fill(path, with: .color(Color(white: 0.86)))
        }
    }
}

private extension LayerBlendMode {
    /// How `adjustLayers` in Shaders.metal knows the mode.
    var adjustmentShaderMode: Int {
        if let custom = BlendModes.Custom(self) { return custom.rawValue }
        switch self {
        case .multiply: return 101
        case .screen: return 102
        case .overlay: return 103
        case .darken: return 104
        case .lighten: return 105
        case .colorDodge: return 106
        case .colorBurn: return 107
        case .softLight: return 108
        case .hardLight: return 109
        case .difference: return 110
        case .exclusion: return 111
        case .hue: return 112
        case .saturation: return 113
        case .color: return 114
        case .luminosity: return 115
        case .plusDarker: return 116
        case .plusLighter: return 117
        default: return 100
        }
    }
}
