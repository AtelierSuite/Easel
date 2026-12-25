import Paintbrush
import PhotosUI
import SwiftUI

/// The settings of the tool in hand, in a glass bar over the canvas: above
/// the carousel on iPhone, along the bottom on iPad.
struct ToolOptionsBar: View {
    @Bindable var state: EditorState

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                options
            }
            .padding(.horizontal, 12)
            .animation(.snappy(duration: 0.2), value: state.tool)
        }
        .frame(height: EditorToolbarMetrics.rowHeight)
    }

    @ViewBuilder
    private var options: some View {
        if let draft = state.selectionEditDraft {
            selectionEditOptions(draft)
        } else {
            toolOptions
        }
    }

    @ViewBuilder
    private var toolOptions: some View {
        switch state.tool {
        case .brush, .eraser, .liquify, .heal: brushOptions
        case .censor:
            censorOptions
            brushOptions
        case .tone:
            toneOptions
            brushOptions
        case .clone:
            brushOptions
            cloneOptions
        case .fill: fillOptions
        case .gradient: gradientOptions
        case .eyedropper: eyedropperOptions
        case .move: moveOptions
        case .select: selectOptions
        case .crop: cropOptions
        case .transform: transformOptions
        case .text: textOptions
        case .shape: shapeOptions
        case .pen: penOptions
        case .nodes: nodeOptions
        }
    }

    private var toneOptions: some View {
        GlassGroup(scrollsHorizontally: true) {
            GlassMenuButton(symbol: state.toneKind.symbolName, label: "Tone.Type") {
                Picker("Tone.Type", selection: $state.toneKind) {
                    ForEach(ToneKind.allCases) { kind in
                        Label(kind.label, systemImage: kind.symbolName).tag(kind)
                            .accessibilityIdentifier("tone.type.\(kind.rawValue)")
                    }
                }
            }
            .accessibilityIdentifier("tone.type")
        }
    }

    private var censorOptions: some View {
        GlassGroup(scrollsHorizontally: true) {
            GlassMenuButton(symbol: state.censorKind.symbolName, label: "Censor.Type") {
                Picker("Censor.Type", selection: $state.censorKind) {
                    ForEach(CensorKind.allCases) { kind in
                        Label(kind.label, systemImage: kind.symbolName).tag(kind)
                            .accessibilityIdentifier("censor.type.\(kind.rawValue)")
                    }
                }
            }
            .accessibilityIdentifier("censor.type")
            if state.censorKind == .motionBlur {
                OptionSlider(
                    value: $state.censorAngle, range: 0...180,
                    label: "LayerFilters.Angle", valueText: "\(Int(state.censorAngle.rounded()))°"
                )
                .accessibilityIdentifier("censor.angle")
            }
        }
    }

    // MARK: - Painting

    private var brushOptions: some View {
        GlassGroup(scrollsHorizontally: true) {
            if state.tool == .brush { ColorWell(state: state) }
            OptionSlider(
                value: Binding(
                    get: { BrushSizeScale.position(for: state.currentBrush.size) },
                    set: { state.currentBrush.size = BrushSizeScale.size(at: $0) }
                ),
                label: "Options.Size", valueText: "\(Int(state.currentBrush.size.rounded())) px",
                entry: (
                    value: Binding(
                        get: { state.currentBrush.size },
                        set: {
                            state.currentBrush.size = $0
                            state.flashBrushSizePreview()
                        }
                    ),
                    range: BrushSettings.sizeRange, suffix: "px"
                ),
                onEditingChanged: { state.previewBrushSize($0) }
            )
            .accessibilityIdentifier("brushSize")
            BrushSettingsButton(state: state)
            if state.tool == .brush || state.tool == .eraser {
                GlassMenuButton(symbol: state.symmetry.symbolName, label: "Symmetry.Title") {
                    Picker("Symmetry.Title", selection: $state.symmetry) {
                        ForEach(Symmetry.allCases) { symmetry in
                            Label(symmetry.label, systemImage: symmetry.symbolName).tag(symmetry)
                        }
                    }
                }
                .accessibilityIdentifier("symmetry")
            }
            if state.tool.usesStrokes && !state.isSmudging {
                GlassIconButton(symbol: "ruler", label: "Ruler.Title", isOn: state.ruler != nil) {
                    state.toggleRuler()
                }
                .accessibilityIdentifier("ruler.toggle")
            }
        }
    }

    /// Lit while the next tap picks where to copy from, which is also the
    /// case until a source has been picked.
    private var cloneOptions: some View {
        GlassIconButton(
            symbol: "dot.scope", label: "Options.CloneSource",
            isOn: state.isPickingCloneSource || state.cloneSource == nil
        ) {
            state.isPickingCloneSource.toggle()
        }
        .accessibilityIdentifier("cloneSource")
    }

    private var fillOptions: some View {
        Group {
            GlassGroup(scrollsHorizontally: true) {
                ColorWell(state: state)
                OptionSlider(
                    value: $state.fillTolerance, label: "Options.Tolerance",
                    valueText: "\(Int((state.fillTolerance * 100).rounded()))%"
                )
            }
            GlassGroup(scrollsHorizontally: true) {
                PatternMenu(state: state)
            }
        }
    }

    private var gradientOptions: some View {
        GlassGroup(scrollsHorizontally: true) {
            GlassMenuButton(symbol: state.gradientKind.symbolName, label: "Gradient.Kind") {
                Picker("Gradient.Kind", selection: $state.gradientKind) {
                    ForEach(PaintGradient.Kind.allCases) { kind in
                        Label(LocalizedStringKey(kind.labelKey), systemImage: kind.symbolName).tag(kind)
                            .accessibilityIdentifier("gradientKind.\(kind.rawValue)")
                    }
                }
            }
            .accessibilityIdentifier("gradientKind")
            ColorWell(state: state)
            GradientWell(stops: state.gradientStopsBinding, choosePreset: state.applyGradientPreset)
            OptionSlider(
                value: $state.gradientOpacity, label: "Options.Opacity",
                valueText: "\(Int((state.gradientOpacity * 100).rounded()))%"
            )
        }
    }

    private var eyedropperOptions: some View {
        GlassGroup(scrollsHorizontally: true) {
            ColorWell(state: state)
            Text(state.color.hexString)
                .font(.subheadline.weight(.medium).monospaced())
                .padding(.trailing, 12)
                .accessibilityIdentifier("sampledColor")
        }
    }

    // MARK: - Arranging

    /// Flipping, turning, sizing and resetting the layer's placement.
    @ViewBuilder private var placementButtons: some View {
        GlassGroup(scrollsHorizontally: true) {
            GlassIconButton(symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right", label: "Options.FlipHorizontal") {
                state.updateTransform { $0.scaleX = -$0.scaleX; $0.rotation = -$0.rotation }
            }
            GlassIconButton(symbol: "arrow.up.and.down.righttriangle.up.righttriangle.down", label: "Options.FlipVertical") {
                state.updateTransform { $0.scaleY = -$0.scaleY; $0.rotation = -$0.rotation }
            }
            GlassIconButton(symbol: "rotate.right", label: "Options.RotateLayer") {
                state.updateTransform { $0.rotation = Self.normalized($0.rotation + .pi / 2) }
            }
            TransformSettingsButton(state: state)
        }
        GlassGroup(scrollsHorizontally: true) {
            GlassIconButton(symbol: "arrow.up.left.and.arrow.down.right", label: "Options.FitToCanvas") {
                state.fitLayerToCanvas()
            }
            GlassIconButton(symbol: "arrow.counterclockwise", label: "Options.ResetTransform") {
                state.resetTransform()
            }
        }
    }

    private var moveOptions: some View {
        let isLocked = state.isActiveLayerLocked
        return Group {
            placementButtons
            GlassGroup(scrollsHorizontally: true) {
                if state.activeGroupID == nil {
                    GlassMenuButton(symbol: "square.stack", label: "Panel.Layers.Title") {
                        ForEach(state.composition.layers.reversed()) { layer in
                            Toggle(layer.name, isOn: Binding(
                                get: { layer.id == state.activeLayerID || state.movePeers.contains(layer.id) },
                                set: { value in
                                    if value { state.movePeers.insert(layer.id) } else { state.movePeers.remove(layer.id) }
                                }
                            )).disabled(layer.id == state.activeLayerID || state.composition.isLocked(layer))
                        }
                        Button("Select.Deselect") { state.movePeers.removeAll() }
                    }
                }
                GlassMenuButton(symbol: "align.horizontal.center", label: "Align.Title") {
                    Section(state.arrangedLayerIDs.count < 2 ? "Align.ToCanvas" : "Align.ToEachOther") {
                        ForEach(AlignEdge.allCases) { edge in
                            Button(edge.label, systemImage: edge.symbolName) { state.align(edge) }
                                .accessibilityIdentifier("align.\(edge.rawValue)")
                        }
                    }
                    if state.arrangedLayerIDs.count > 2 {
                        Section {
                            Button("Align.DistributeAcross", systemImage: "distribute.horizontal.center") {
                                state.distribute(horizontally: true)
                            }
                            Button("Align.DistributeDown", systemImage: "distribute.vertical.center") {
                                state.distribute(horizontally: false)
                            }
                        }
                    }
                }
                .accessibilityIdentifier("align")
                GlassIconButton(symbol: "squareshape.dotted.split.2x2", label: "Options.Snap", isOn: state.snaps) {
                    state.snaps.toggle()
                }
                .accessibilityIdentifier("snap")
            }
        }
        .disabled(isLocked)
    }

    /// An angle brought back into -π...π.
    static func normalized(_ angle: Double) -> Double {
        var value = angle.truncatingRemainder(dividingBy: 2 * .pi)
        if value > .pi { value -= 2 * .pi }
        if value < -.pi { value += 2 * .pi }
        return value
    }

    private var selectOptions: some View {
        Group {
            GlassGroup(scrollsHorizontally: true) {
                GlassMenuButton(symbol: state.selectionMode.symbolName, label: "Select.Mode") {
                    Picker("Select.Mode", selection: $state.selectionMode) {
                        ForEach(SelectionMode.allCases) { mode in
                            Label(mode.label, systemImage: mode.symbolName).tag(mode)
                                .accessibilityIdentifier("selectionMode.\(mode.rawValue)")
                        }
                    }
                }
                .accessibilityIdentifier("selectionMode")
            }
            GlassGroup(scrollsHorizontally: true) {
                ForEach(SelectionKind.allCases) { kind in
                    GlassIconButton(symbol: kind.symbolName, label: kind.label, isOn: state.selectionKind == kind) {
                        state.selectionKind = kind
                    }
                    .accessibilityIdentifier("selectionKind.\(kind.rawValue)")
                }
            }
            if state.selectionKind == .magic {
                GlassGroup(scrollsHorizontally: true) {
                    OptionSlider(
                        value: $state.selectionTolerance, label: "Options.Tolerance",
                        valueText: "\(Int((state.selectionTolerance * 100).rounded()))%"
                    )
                    GlassIconButton(
                        symbol: state.selectsContiguously ? "point.3.connected.trianglepath.dotted" : "circle.grid.cross",
                        label: state.selectsContiguously ? "Select.Contiguous" : "Select.Anywhere",
                        isOn: !state.selectsContiguously
                    ) {
                        state.selectsContiguously.toggle()
                    }
                    .accessibilityIdentifier("selectContiguous")
                }
            }
            GlassGroup(scrollsHorizontally: true) {
                GlassIconButton(symbol: "perspective", label: "Select.Warp", isOn: state.selectionWarps) {
                    state.selectionWarps.toggle()
                }
                .disabled(state.selection == nil)
                .accessibilityIdentifier("selectionWarp")
                GlassIconButton(symbol: SelectionModification.feather.symbolName, label: "Select.Feather") {
                    state.beginSelectionEditDraft(.feather)
                }
                .disabled(state.selection == nil)
                .accessibilityIdentifier("selectionFeather")
                SelectionMenu(state: state)
            }
        }
    }

    /// A feather, grow or shrink being tried: its size on a slider, the
    /// canvas showing the result as it changes.
    private func refineValue(_ key: WritableKeyPath<SelectionEditDraft, Double>) -> Binding<Double> {
        Binding(get: { state.selectionEditDraft?[keyPath: key] ?? 0 }, set: { value in
            state.selectionEditDraft?[keyPath: key] = value
            state.updateSelectionEditPreview()
        })
    }

    private func selectionEditOptions(_ draft: SelectionEditDraft) -> some View {
        Group {
            GlassGroup(scrollsHorizontally: true) {
                Label(draft.refining ? "Select.RefineEdge" : draft.modification.label, systemImage: draft.refining ? "wand.and.sparkles" : draft.modification.symbolName)
                    .labelStyle(.iconOnly)
                    .frame(width: EditorToolbarMetrics.controlSize, height: EditorToolbarMetrics.controlSize)
                    .help(Text(draft.refining ? "Select.RefineEdge" : draft.modification.label))
                OptionSlider(
                    value: Binding(get: { draft.size }, set: { state.setSelectionEditSize($0.rounded()) }),
                    range: 0...draft.limit, label: "Select.Radius",
                    valueText: "\(Int(draft.size.rounded())) px",
                    entry: (
                        value: Binding(get: { draft.size }, set: { state.setSelectionEditSize($0) }),
                        range: 0...draft.limit, suffix: "px"
                    )
                )
                .accessibilityIdentifier("selectionEditSize")
                if draft.refining {
                    Label("Refine.Brush", systemImage: "paintbrush").font(.caption)
                    OptionSlider(value: refineValue(\.brushSize), range: 1...50, label: "Refine.BrushSize",
                                 valueText: "\(Int(draft.brushSize))%")
                    GlassIconButton(symbol: "arrow.uturn.backward", label: "Refine.UndoBrush") {
                        guard state.selectionEditDraft?.brushes.isEmpty == false else { return }
                        state.selectionEditDraft?.brushes.removeLast()
                        state.updateSelectionEditPreview()
                    }.disabled(draft.brushes.isEmpty)
                    GlassMenuButton(symbol: "circle.lefthalf.filled", label: "Refine.View") {
                        Picker("Refine.View", selection: Binding(get: { draft.view }, set: { view in
                            state.selectionEditDraft?.view = view
                            state.updateSelectionEditPreview()
                        })) {
                            ForEach(["Overlay", "Matte", "White", "Black"], id: \.self) { view in
                                Text(LocalizedStringKey("Refine." + view)).tag(view)
                            }
                        }
                    }
                    OptionSlider(value: refineValue(\.feather), range: 0...100, label: "Select.Feather", valueText: "\(Int(draft.feather)) px")
                    OptionSlider(value: refineValue(\.contrast), label: "Adjust.Contrast", valueText: "\(Int(draft.contrast * 100))%")
                    OptionSlider(value: refineValue(\.shift), range: -100...100, label: "LayerFilter.Offset", valueText: "\(Int(draft.shift)) px")
                }
            }
            GlassGroup(scrollsHorizontally: true) {
                GlassIconButton(symbol: "xmark", label: "Common.Cancel") {
                    state.closeSelectionEditDraft()
                }
                .accessibilityIdentifier("selectionEditCancel")
                if draft.refining, let layer = state.activeLayer, layer.mask == nil, !state.composition.isLocked(layer) {
                    if layer.text == nil, layer.vector == nil, layer.smartObject == nil, layer.adjustment == nil, layer.missingLink == nil {
                        GlassIconButton(symbol: "paintbrush.pointed.fill", label: "Refine.CleanCopy") {
                            state.applyRefinedMask(cleanColors: true)
                        }.disabled(draft.size <= 0)
                    }
                    GlassIconButton(symbol: "rectangle.inset.filled", label: "Mask.AddFromSelection") {
                        state.applyRefinedMask()
                    }.disabled(draft.size <= 0)
                }
                GlassIconButton(symbol: "checkmark", label: "Select.Apply", isOn: true) {
                    state.applySelectionEditDraft()
                }
                .accessibilityIdentifier("selectionEditApply")
            }
        }
    }

    private var cropOptions: some View {
        Group {
            GlassGroup(scrollsHorizontally: true) {
                GlassMenuButton(symbol: state.cropMode.symbolName, label: "Crop.Mode") {
                    Picker("Crop.Mode", selection: $state.cropMode) {
                        ForEach(CropMode.allCases) { mode in
                            Label(mode.label, systemImage: mode.symbolName).tag(mode)
                                .accessibilityIdentifier("cropMode.\(mode.rawValue)")
                        }
                    }
                }
                .accessibilityIdentifier("cropMode")
            }
            GlassGroup(scrollsHorizontally: true) {
                GlassMenuButton(symbol: "aspectratio", label: "Options.AspectRatio") {
                    Picker("Options.AspectRatio", selection: $state.cropAspect) {
                        ForEach(CropAspect.allCases) { aspect in
                            Text(aspect.label).tag(aspect)
                        }
                    }
                }
                GlassIconButton(symbol: "rotate.left", label: "Canvas.RotateLeft") {
                    state.rotateCanvas(clockwise: false)
                }
                GlassIconButton(symbol: "rotate.right", label: "Canvas.RotateRight") {
                    state.rotateCanvas(clockwise: true)
                }
                GlassIconButton(symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right", label: "Canvas.FlipHorizontal") {
                    state.flipCanvas(horizontal: true)
                }
            }
            GlassGroup(scrollsHorizontally: true) {
                GlassIconButton(symbol: "xmark", label: "Options.CropReset") {
                    state.resetCrop()
                }
                GlassIconButton(symbol: "checkmark", label: "Options.CropApply", isOn: true) {
                    state.applyCrop()
                }
                .disabled(state.cropMode != .perspective && state.cropRect?.integral == state.composition.canvasRect)
                .accessibilityIdentifier("applyCrop")
            }
        }
    }

    private var transformOptions: some View {
        let draft = state.transformDraft
        return Group {
            GlassGroup(scrollsHorizontally: true) {
                GlassIconButton(symbol: "square.resize", label: "Transform.Free", isOn: state.transformMode == .free) {
                    state.setTransformMode(.free)
                }
                .accessibilityIdentifier("transform.free")
                GlassIconButton(symbol: "perspective", label: "Transform.Distort", isOn: state.transformMode == .distort) {
                    state.setTransformMode(.distort)
                }
                GlassIconButton(symbol: "squareshape.split.3x3", label: "Transform.Warp", isOn: state.transformMode == .warp) {
                    state.setTransformMode(.warp)
                }
                GlassIconButton(symbol: "cylinder", label: "Transform.Cylinder", isOn: state.transformMode == .cylinder) {
                    state.setTransformMode(.cylinder)
                }
            }
            if state.transformMode == .free {
                placementButtons
            } else {
                GlassGroup(scrollsHorizontally: true) {
                    GlassIconButton(symbol: "xmark", label: "Transform.Reset") {
                        state.resetTransformDraft()
                    }
                    GlassIconButton(symbol: "checkmark", label: "Transform.Apply", isOn: true) {
                        state.applyTransform()
                    }
                    .accessibilityIdentifier("applyTransform")
                }
                .disabled(!(draft?.isChanged ?? false))
            }
        }
        .disabled(state.activeLayer.map { state.composition.isLocked($0) } ?? true)
    }

    // MARK: - Adding

    private var textOptions: some View {
        GlassGroup(scrollsHorizontally: true) {
            ColorWell(state: state)
            if state.activeLayer?.isText == true {
                Button("Options.EditText") { state.presentedPanel = .text }
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 12)
                    .frame(minHeight: EditorToolbarMetrics.controlSize)
                    .buttonStyle(.plain)
            } else {
                Text("Options.TapToAddText")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
            }
        }
    }

    private var penOptions: some View {
        Group {
            GlassGroup(scrollsHorizontally: true) {
                ColorWell(state: state)
                GlassIconButton(
                    symbol: state.shapeIsFilled ? "square.fill" : "square", label: "Options.ShapeFilled",
                    isOn: state.shapeIsFilled
                ) {
                    state.shapeIsFilled.toggle()
                }
                OptionSlider(
                    value: Binding(
                        get: { BrushSizeScale.position(for: state.shapeLineWidth) },
                        set: { state.shapeLineWidth = BrushSizeScale.size(at: $0) }
                    ),
                    label: "Options.LineWidth", valueText: "\(Int(state.shapeLineWidth.rounded())) px"
                )
            }
            GlassGroup(scrollsHorizontally: true) {
                GlassIconButton(
                    symbol: state.penAddsToLayer ? "square.stack.3d.up.fill" : "square.stack.3d.up",
                    label: "Options.PenAddsToLayer", isOn: state.penAddsToLayer
                ) {
                    state.penAddsToLayer.toggle()
                }
                .accessibilityIdentifier("penAddsToLayer")
            }
            if state.penPath != nil {
                GlassGroup(scrollsHorizontally: true) {
                    GlassIconButton(symbol: "checkmark", label: "Options.FinishPath", isOn: true) {
                        state.finishPath()
                    }
                    .accessibilityIdentifier("finishPath")
                }
            } else {
                Text("Options.TapToStartPath")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
            }
        }
    }

    /// One of the picked path's live shape settings, redrawing the shape
    /// as it changes.
    private func liveBinding<Value>(_ keyPath: WritableKeyPath<LiveShape, Value>) -> Binding<Value> {
        Binding(
            get: { (state.styledVectorPath?.liveShape ?? LiveShape(kind: .polygon, rect: .zero))[keyPath: keyPath] },
            set: { value in
                state.updateVectorStyle { path in
                    path.liveShape?[keyPath: keyPath] = value
                    path.rebuildLiveShape()
                }
            }
        )
    }

    @ViewBuilder
    private var nodeOptions: some View {
        if let builder = state.shapeBuilder {
            GlassGroup(scrollsHorizontally: true) {
                GlassIconButton(symbol: "xmark", label: "Common.Cancel") { state.cancelShapeBuilder() }
                GlassIconButton(symbol: "trash", label: "ShapeBuilder.Delete") { state.applyShapeBuilder(deleting: true) }
                    .disabled(builder.picked.isEmpty)
                    .accessibilityIdentifier("shapeBuilderDelete")
                GlassIconButton(symbol: "checkmark", label: "ShapeBuilder.Merge", isOn: true) { state.applyShapeBuilder(deleting: false) }
                    .disabled(builder.picked.isEmpty)
                    .accessibilityIdentifier("shapeBuilderMerge")
            }
            Text("ShapeBuilder.Hint")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
        } else {
            vectorNodeOptions
        }
    }

    @ViewBuilder
    private var vectorNodeOptions: some View {
        if state.styledVectorPath != nil {
            GlassGroup(scrollsHorizontally: true) {
                GlassIconButton(
                    symbol: "checklist", label: "Options.SelectMultiplePoints", isOn: state.isSelectingMultiplePoints
                ) {
                    state.isSelectingMultiplePoints.toggle()
                }
                .accessibilityIdentifier("selectMultiplePoints")
                GlassIconButton(symbol: "circle.grid.3x3.fill", label: "Options.SelectAllPoints") {
                    state.selectAllPoints()
                }
            }
        }
        if let path = state.styledVectorPath {
            GlassGroup(scrollsHorizontally: true) {
                GlassIconButton(
                    symbol: path.fill == nil ? "square" : "square.fill", label: "Options.Fill", isOn: path.fill != nil
                ) {
                    state.updateVectorStyle { $0.fill = $0.fill == nil ? state.color : nil }
                }
                .accessibilityIdentifier("vectorFill")
                if let fill = path.fill {
                    if let gradient = path.fillGradient {
                        GlassMenuButton(symbol: gradient.kind.symbolName, label: "Gradient.Kind") {
                            Picker("Gradient.Kind", selection: Binding(
                                get: { gradient.kind },
                                set: { kind in state.updateVectorStyle { $0.fillGradient?.kind = kind } }
                            )) {
                                ForEach(PaintGradient.Kind.allCases) { kind in
                                    Label(LocalizedStringKey(kind.labelKey), systemImage: kind.symbolName).tag(kind)
                                }
                            }
                        }
                        GradientWell(
                            stops: Binding(
                                get: { gradient.stops },
                                set: { stops in state.updateVectorStyle { $0.fillGradient?.stops = stops } }
                            ),
                            choosePreset: { preset in
                                state.updateVectorStyle { $0.fillGradient?.stops = preset.stops(with: state.color) }
                            }
                        )
                        OptionSlider(
                            value: Binding(
                                get: { path.gradientAngle ?? 0 },
                                set: { value in state.updateVectorStyle { $0.gradientAngle = value } }
                            ),
                            range: -180...180, label: "LayerFilters.Angle",
                            valueText: "\(Int((path.gradientAngle ?? 0).rounded()))°"
                        )
                    } else {
                        // A built-in pattern is drawn in its own colour.
                        VectorColorWell(color: path.fillPattern.flatMap { $0.preset == nil ? nil : $0.color } ?? fill) { color in
                            state.updateVectorStyle { path in
                                path.fill = color
                                path.fillPattern?.color = color
                            }
                        }
                    }
                    GlassMenuButton(symbol: path.fillPattern?.preset?.symbolName ?? "square.grid.3x3", label: "Options.PatternFill") {
                        Button("Options.NoPattern", systemImage: "square.fill") {
                            state.updateVectorStyle { $0.fillPattern = nil }
                        }
                        Section("Pattern.BuiltIn") {
                            ForEach(PatternChoice.Preset.allCases) { preset in
                                Button {
                                    state.updateVectorStyle { path in
                                        path.fillPattern = PatternChoice(preset: preset, color: path.fill ?? state.color)
                                        path.fillGradient = nil
                                    }
                                } label: {
                                    Label(LocalizedStringKey(preset.labelKey), systemImage: preset.symbolName)
                                }
                            }
                        }
                        if !state.composition.patterns.isEmpty {
                            Section("Pattern.Document") {
                                ForEach(state.composition.patterns) { swatch in
                                    Button(swatch.name, systemImage: "photo") {
                                        let pattern = PatternChoice(preset: nil, swatchID: swatch.id)
                                            .carryingTile(from: state.composition.patterns)
                                        state.updateVectorStyle { path in
                                            path.fillPattern = pattern
                                            path.fillGradient = nil
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .accessibilityIdentifier("vectorPatternFill")
                    GlassIconButton(
                        symbol: "circle.lefthalf.striped.horizontal", label: "Options.GradientFill",
                        isOn: path.fillGradient != nil
                    ) {
                        state.updateVectorStyle { path in
                            path.fillGradient = path.fillGradient == nil
                                ? PaintGradient(kind: state.gradientKind, stops: state.gradientStopsShown) : nil
                            if path.fillGradient != nil { path.fillPattern = nil }
                        }
                    }
                    .accessibilityIdentifier("vectorGradientFill")
                }
            }
            GlassGroup(scrollsHorizontally: true) {
                GlassIconButton(
                    symbol: "scribble", label: "Options.Stroke", isOn: path.stroke != nil
                ) {
                    state.updateVectorStyle { $0.stroke = $0.stroke == nil ? state.color : nil }
                }
                .accessibilityIdentifier("vectorStroke")
                if let stroke = path.stroke {
                    VectorColorWell(color: stroke) { color in state.updateVectorStyle { $0.stroke = color } }
                    StrokeStyleMenu(style: path.strokeStyleOrDefault, isClosed: path.isClosed) { change in
                        state.updateVectorStyle { path in
                            var style = path.strokeStyleOrDefault
                            change(&style)
                            path.strokeStyle = style == VectorStrokeStyle() ? nil : style
                        }
                    }
                    OptionSlider(
                        value: Binding(
                            get: { BrushSizeScale.position(for: path.strokeWidth) },
                            set: { value in state.updateVectorStyle { $0.strokeWidth = BrushSizeScale.size(at: value) } }
                        ),
                        label: "Options.LineWidth", valueText: "\(Int(path.strokeWidth.rounded())) px"
                    )
                }
            }
            GlassGroup(scrollsHorizontally: true) {
                PathOperationsMenu(state: state, hasStroke: path.stroke != nil)
            }
            if let live = path.liveShape {
                GlassGroup(scrollsHorizontally: true) {
                    LiveShapeControls(
                        kind: live.kind,
                        cornerRadius: liveBinding(\.cornerRadius),
                        sides: liveBinding(\.sides),
                        innerRatio: liveBinding(\.innerRatio)
                    )
                }
            }
            if state.canCombineShapes {
                GlassGroup(scrollsHorizontally: true) {
                    GlassMenuButton(symbol: "square.on.square.squareshape.controlhandles", label: "Vector.Combine") {
                        ForEach(VectorBoolean.allCases) { operation in
                            Button {
                                state.combineShapes(operation)
                            } label: {
                                Label {
                                    Text(verbatim: operation.label)
                                } icon: {
                                    Image(systemName: operation.symbolName)
                                }
                            }
                        }
                    }
                    .accessibilityIdentifier("combineShapes")
                    GlassIconButton(symbol: "square.on.square.intersection.dashed", label: "ShapeBuilder.Title") {
                        state.startShapeBuilder()
                    }
                    .accessibilityIdentifier("shapeBuilder")
                }
            }
            if let node = state.selectedVectorNode {
                GlassGroup(scrollsHorizontally: true) {
                    GlassIconButton(
                        symbol: node.isSmooth ? "point.topleft.down.curvedto.point.bottomright.up" : "chevron.up",
                        label: node.isSmooth ? "Options.MakeCorner" : "Options.MakeSmooth"
                    ) {
                        state.toggleSmooth()
                    }
                    GlassIconButton(symbol: "plus.circle", label: "Options.AddPoint") {
                        state.insertNodeAfterSelected()
                    }
                    GlassIconButton(symbol: "minus.circle", label: "Options.DeletePoint") {
                        state.deleteSelectedNode()
                    }
                    .accessibilityIdentifier("deletePoint")
                    PathTextButton(state: state)
                    GlassIconButton(
                        symbol: state.selectedVectorPath?.isClosed == true ? "circle.dashed" : "circle",
                        label: state.selectedVectorPath?.isClosed == true ? "Options.OpenPath" : "Options.ClosePath"
                    ) {
                        state.toggleClosed()
                    }
                }
            }
        } else {
            Text("Options.PickVectorLayer")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
        }
    }

    private var shapeOptions: some View {
        Group {
            GlassGroup(scrollsHorizontally: true) {
                GlassMenuButton(symbol: state.shapeKind.symbolName, label: "Shape.Kind") {
                    Picker("Shape.Kind", selection: $state.shapeKind) {
                        ForEach(ShapeSpec.Kind.allCases) { kind in
                            Label(kind.label, systemImage: kind.symbolName).tag(kind)
                                .accessibilityIdentifier("shapeKind.\(kind.rawValue)")
                        }
                    }
                }
                .accessibilityIdentifier("shapeKind")
                LiveShapeControls(
                    kind: state.shapeKind.liveKind, cornerRadius: $state.shapeCornerRadius,
                    sides: $state.shapeSides, innerRatio: $state.shapeInnerRatio
                )
            }
            GlassGroup(scrollsHorizontally: true) {
                ColorWell(state: state)
                if state.shapeKind.canFill {
                    GlassIconButton(
                        symbol: state.shapeIsFilled ? "square.fill" : "square", label: "Options.ShapeFilled",
                        isOn: state.shapeIsFilled
                    ) {
                        state.shapeIsFilled.toggle()
                    }
                }
                if !state.shapeIsFilled || !state.shapeKind.canFill {
                    OptionSlider(
                        value: Binding(
                            get: { BrushSizeScale.position(for: state.shapeLineWidth) },
                            set: { state.shapeLineWidth = BrushSizeScale.size(at: $0) }
                        ),
                        label: "Options.LineWidth", valueText: "\(Int(state.shapeLineWidth.rounded())) px"
                    )
                }
            }
        }
    }
}

/// Brush sizes run from one pixel to hundreds; a slider following the
/// square root gives the small sizes, which need the most care, room.
enum BrushSizeScale {
    static func position(for size: Double) -> Double {
        let range = BrushSettings.sizeRange
        return sqrt((size - range.lowerBound) / (range.upperBound - range.lowerBound))
    }

    static func size(at position: Double) -> Double {
        let range = BrushSettings.sizeRange
        return (range.lowerBound + position * position * (range.upperBound - range.lowerBound)).rounded()
    }
}

/// A short slider with its value beside it, sized to sit in a glass bar.
struct OptionSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    let label: LocalizedStringKey
    let valueText: String
    /// Where the value can be typed in instead of shown: the value in the
    /// units it is typed in, and their name.
    var entry: (value: Binding<Double>, range: ClosedRange<Double>, suffix: String)?
    /// Told when the slider is taken hold of, and let go.
    var onEditingChanged: (Bool) -> Void = { _ in }

    var body: some View {
        HStack(spacing: 8) {
            Slider(value: $value, in: range, onEditingChanged: onEditingChanged)
                .frame(width: 120)
                .accessibilityLabel(label)
                .accessibilityValue(valueText)
            if let entry {
                BarNumberField(value: entry.value, range: entry.range, suffix: entry.suffix, label: label)
            } else {
                Text(valueText)
                    .font(.footnote.weight(.medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 46, alignment: .trailing)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.horizontal, 10)
        .frame(height: EditorToolbarMetrics.controlSize)
        .help(Text(label))
    }
}

/// A number typed into a glass bar, kept within `range`, with its unit
/// after it.
private struct BarNumberField: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let suffix: String
    let label: LocalizedStringKey

    var body: some View {
        HStack(spacing: 2) {
            TextField(
                value: Binding(
                    get: { value.rounded() },
                    set: { value = min(max($0.rounded(), range.lowerBound), range.upperBound) }
                ),
                format: .number.grouping(.never)
            ) {
                Text(label)
            }
            .labelsHidden()
            // The punctuation keyboard, for its return key to finish with.
            .numberKeyboard(.signed)
            .textFieldStyle(.plain)
            .multilineTextAlignment(.trailing)
            .font(.footnote.weight(.medium).monospacedDigit())
            .frame(minWidth: 40)
            .padding(.vertical, 4)
            .padding(.horizontal, 4)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 6))
            Text(verbatim: suffix)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .fixedSize()
    }
}


/// Everything about the brush or eraser that does not fit the bar.
private struct BrushSettingsButton: View {
    @Bindable var state: EditorState
    @State private var isNaming = false
    @State private var newName = ""
    @State private var isPickingTipPhoto = false
    @State private var tipPhoto: PhotosPickerItem?
    @State private var isPickingTipFile = false
    private let library = BrushLibrary.shared
    private let customTips = CustomBrushTipLibrary.shared

    /// A built-in tip, or one of the imported ones.
    private enum TipChoice: Hashable {
        case builtIn(BrushTip)
        case custom(UUID)
    }

    private var tipChoice: Binding<TipChoice> {
        Binding(
            get: {
                let brush = state.currentBrush
                guard brush.tip == .custom, let id = brush.customTip else { return .builtIn(brush.tip) }
                return .custom(id)
            },
            set: { choice in
                switch choice {
                case .builtIn(let tip):
                    state.currentBrush.tip = tip
                case .custom(let id):
                    state.currentBrush.tip = .custom
                    state.currentBrush.customTip = id
                }
            }
        )
    }

    var body: some View {
        GlassIconButton(symbol: "slider.horizontal.3", label: "Options.BrushSettings", isOn: state.isShowingInkAttributes) {
            state.isShowingInkAttributes = true
        }
        .popover(isPresented: $state.isShowingInkAttributes) {
            Form {
                if state.tool == .brush || state.tool == .eraser {
                    Section {
                        Picker("Brush.Tip", selection: tipChoice) {
                            ForEach(BrushTip.builtIn) { tip in
                                Label(tip.label, systemImage: tip.symbolName).tag(TipChoice.builtIn(tip))
                            }
                            if !customTips.tips.isEmpty {
                                Section("Brush.CustomTips") {
                                    ForEach(Array(customTips.tips.enumerated()), id: \.element) { index, id in
                                        customTipLabel(id, number: index + 1).tag(TipChoice.custom(id))
                                    }
                                }
                            }
                        }
                        .accessibilityIdentifier("brushTip")
                        Menu {
                            // The pickers are presented from outside the menu,
                            // which is gone by the time one inside it would show.
                            Button("Brush.CustomTip.FromPhotos", systemImage: "photo.on.rectangle") { isPickingTipPhoto = true }
                            Button("Brush.CustomTip.FromFiles", systemImage: "folder") { isPickingTipFile = true }
                            if !customTips.tips.isEmpty {
                                Menu("Brush.CustomTip.Delete", systemImage: "trash") {
                                    ForEach(Array(customTips.tips.enumerated()), id: \.element) { index, id in
                                        Button(role: .destructive) { deleteTip(id) } label: {
                                            customTipLabel(id, number: index + 1)
                                        }
                                    }
                                }
                            }
                        } label: {
                            Label("Brush.CustomTip.Import", systemImage: "photo.badge.plus")
                        }
                        .accessibilityIdentifier("importBrushTip")
                        Menu {
                            ForEach(BrushPreset.builtIn) { preset in
                                presetButton(preset)
                            }
                            if !library.saved.isEmpty {
                                Section("Brush.Saved") {
                                    ForEach(library.saved) { preset in
                                        presetButton(preset)
                                    }
                                }
                                Menu("Brush.DeleteSaved", systemImage: "trash") {
                                    ForEach(library.saved) { preset in
                                        Button(preset.name, role: .destructive) { library.delete(preset) }
                                    }
                                }
                            }
                            Section {
                                Button("Brush.SaveCurrent", systemImage: "plus") {
                                    newName = ""
                                    isNaming = true
                                }
                            }
                        } label: {
                            Label("Brush.Library", systemImage: "paintbrush.pointed")
                        }
                        .accessibilityIdentifier("brushLibrary")
                    }
                }
                Section {
                    LabeledSlider(
                        label: "Options.Size",
                        value: Binding(
                            get: { BrushSizeScale.position(for: state.currentBrush.size) },
                            set: { state.currentBrush.size = BrushSizeScale.size(at: $0) }
                        ),
                        valueText: "\(Int(state.currentBrush.size.rounded())) px"
                    )
                    .onEditingChanged { state.previewBrushSize($0) }
                    // The retouching brushes have a strength where others
                    // have an opacity; heal always heals fully, and a clone
                    // is laid down like paint.
                    if state.tool != .heal {
                        LabeledSlider(
                            label: state.tool.isRetouch && state.tool != .clone ? "Options.Strength" : "Options.Opacity",
                            value: $state.currentBrush.opacity,
                            valueText: "\(Int((state.currentBrush.opacity * 100).rounded()))%"
                        )
                    }
                    LabeledSlider(
                        label: "Options.Softness", value: $state.currentBrush.softness,
                        valueText: "\(Int((state.currentBrush.softness * 100).rounded()))%"
                    )
                }
                if state.tool == .brush || state.tool == .eraser {
                    Section("Brush.Dynamics") {
                        LabeledSlider(
                            label: "Options.Taper", value: $state.currentBrush.dynamics.taper,
                            valueText: "\(Int((state.currentBrush.dynamics.taper * 100).rounded()))%"
                        )
                        LabeledSlider(
                            label: "Options.SpeedThinning", value: $state.currentBrush.dynamics.speed,
                            valueText: "\(Int((state.currentBrush.dynamics.speed * 100).rounded()))%"
                        )
                        LabeledSlider(
                            label: "Options.Scatter", value: $state.currentBrush.dynamics.scatter,
                            valueText: "\(Int((state.currentBrush.dynamics.scatter * 100).rounded()))%"
                        )
                        LabeledSlider(
                            label: "Options.SizeJitter", value: $state.currentBrush.dynamics.sizeJitter,
                            valueText: "\(Int((state.currentBrush.dynamics.sizeJitter * 100).rounded()))%"
                        )
                        if state.tool == .brush {
                            LabeledSlider(
                                label: "Options.ColorJitter", value: $state.currentBrush.dynamics.colorJitter,
                                valueText: "\(Int((state.currentBrush.dynamics.colorJitter * 100).rounded()))%"
                            )
                        }
                        if state.currentBrush.tip.isStamped && !state.currentBrush.tip.followsStroke {
                            Toggle("Options.FollowsStroke", isOn: $state.currentBrush.dynamics.followsStroke)
                        }
                    }
                }
                if !state.isSmudging && state.tool != .liquify {
                    Section {
                        Toggle("Options.PencilPressure", isOn: $state.currentBrush.usesPressure)
                        if state.currentBrush.tip.isStamped {
                            Toggle("Options.PencilTilt", isOn: $state.currentBrush.usesTilt)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .frame(minWidth: 320, minHeight: 340)
            .presentationCompactAdaptation(.popover)
            .alert("Brush.SaveCurrent", isPresented: $isNaming) {
                TextField("Brush.Name", text: $newName)
                Button("Common.Cancel", role: .cancel) {}
                Button("Brush.Save") { library.save(state.currentBrush, as: newName) }
            }
            .photosPicker(isPresented: $isPickingTipPhoto, selection: $tipPhoto, matching: .images)
            .onChange(of: tipPhoto) { _, item in
                guard let item else { return }
                tipPhoto = nil
                Task { importTip(await ImageImport.load([item])) }
            }
            .fileImporter(isPresented: $isPickingTipFile, allowedContentTypes: [.image]) { result in
                guard case .success(let url) = result else { return }
                Task { importTip(await ImageImport.load([url])) }
            }
        }
    }

    private func customTipLabel(_ id: UUID, number: Int) -> some View {
        Label {
            Text(String(format: String(localized: "Brush.Tip.CustomNumbered"), number))
        } icon: {
            // Shown at about a symbol's size.
            Image(
                decorative: BrushTipImage.tinted(.custom, softness: 0, color: .black, custom: id),
                scale: Double(CustomBrushTips.size) / 22
            )
        }
    }

    /// Makes the picture picked a tip and paints with it.
    private func importTip(_ loaded: (images: [ImageImport.Item], failed: Bool)) {
        guard let picture = loaded.images.first?.image, let id = try? customTips.add(picture) else {
            state.errorMessage = String(localized: "Error.TipImportFailed")
            return
        }
        tipChoice.wrappedValue = .custom(id)
    }

    private func deleteTip(_ id: UUID) {
        customTips.delete(id)
        if state.currentBrush.customTip == id {
            state.currentBrush.customTip = nil
            if state.currentBrush.tip == .custom { state.currentBrush.tip = .round }
        }
    }

    private func presetButton(_ preset: BrushPreset) -> some View {
        Button(preset.name, systemImage: preset.tip.symbolName) {
            state.currentBrush = preset.applied(to: state.currentBrush)
        }
    }
}

/// Exact scale and angle for the layer being moved.
private struct TransformSettingsButton: View {
    @Bindable var state: EditorState
    @State private var isPresented = false

    var body: some View {
        GlassIconButton(symbol: "slider.horizontal.3", label: "Options.Transform", isOn: isPresented) {
            isPresented = true
        }
        .popover(isPresented: $isPresented) {
            let transform = state.activeLayer?.transform
            Form {
                Section {
                    LabeledSlider(
                        label: "Options.Scale",
                        value: Binding(
                            get: { transform?.uniformScale ?? 1 },
                            set: { value in state.updateTransform { $0.uniformScale = value } }
                        ),
                        range: 0.05...4,
                        valueText: "\(Int(((transform?.uniformScale ?? 1) * 100).rounded()))%"
                    )
                    LabeledSlider(
                        label: "Options.Rotation",
                        value: Binding(
                            get: { (transform?.rotation ?? 0) * 180 / .pi },
                            set: { value in state.updateTransform { $0.rotation = value * .pi / 180 } }
                        ),
                        range: -180...180,
                        valueText: "\(Int((((transform?.rotation ?? 0) * 180 / .pi)).rounded()))°"
                    )
                }
            }
            .formStyle(.grouped)
            .frame(minWidth: 320, minHeight: 220)
            .presentationCompactAdaptation(.popover)
        }
    }
}

/// A slider in a form, its name above and its value at the end.
struct LabeledSlider: View {
    let label: Text
    var systemImage: String?
    @Binding var value: Double
    var range: ClosedRange<Double> = 0...1
    let valueText: String
    /// How the value is typed in, where it can be.
    private var entry: Entry?
    private var editingChanged: (Bool) -> Void = { _ in }
    @Environment(\.panelPlacement) private var placement

    /// A value typed in beside the slider in the Mac's inspector, in the
    /// units its text shows.
    struct Entry {
        var value: Binding<Double>
        var range: ClosedRange<Double>
        var step: Double = 1
        var suffix = ""
        var fractionDigits = 0
    }

    init(
        label: LocalizedStringKey, systemImage: String? = nil, value: Binding<Double>,
        range: ClosedRange<Double> = 0...1, valueText: String
    ) {
        self.init(title: Text(label), systemImage: systemImage, value: value, range: range, valueText: valueText)
    }

    /// For names already looked up, such as an adjustment's.
    init(
        title: Text, systemImage: String? = nil, value: Binding<Double>,
        range: ClosedRange<Double> = 0...1, valueText: String
    ) {
        label = title
        self.systemImage = systemImage
        _value = value
        self.range = range
        self.valueText = valueText
    }

    /// Lets the value be typed in where there is room for a field: the
    /// slider's own value times `scale`, as its text shows it.
    func typed(scale: Double, suffix: String = "", step: Double = 1, fractionDigits: Int = 0) -> Self {
        let value = $value
        return typed(Entry(
            value: Binding(get: { value.wrappedValue * scale }, set: { value.wrappedValue = $0 / scale }),
            range: (range.lowerBound * scale)...(range.upperBound * scale),
            step: step, suffix: suffix, fractionDigits: fractionDigits
        ))
    }

    /// Lets the value be typed in, in units of its own.
    func typed(_ entry: Entry) -> Self {
        var copy = self
        copy.entry = entry
        return copy
    }

    /// Tells `action` when the slider is taken hold of, and let go.
    func onEditingChanged(_ action: @escaping (Bool) -> Void) -> Self {
        var copy = self
        copy.editingChanged = action
        return copy
    }

    var body: some View {
        #if os(macOS)
        if placement == .inspector {
            inspectorBody
        } else {
            standardBody
        }
        #else
        standardBody
        #endif
    }

    private var title: some View {
        Group {
            if let systemImage {
                Label {
                    label
                } icon: {
                    // Of one width in the Mac's inspector, so the names line up.
                    Image(systemName: systemImage)
                        .frame(width: placement.isMacInspector ? 16 : nil)
                }
            } else {
                label
            }
        }
    }

    private var slider: some View {
        Slider(value: $value, in: range, onEditingChanged: editingChanged)
            .accessibilityLabel(label)
            .accessibilityValue(valueText)
    }

    private var standardBody: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                title
                Spacer()
                Text(valueText)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            slider
        }
    }

    #if os(macOS)
    /// The name above, and the slider beside the number it sets, as in the
    /// inspectors of Pages, Numbers and Keynote.
    private var inspectorBody: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                title
                Spacer()
                if entry == nil {
                    Text(valueText)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 8) {
                slider
                if let entry {
                    InspectorNumberField(
                        value: entry.value, range: entry.range, step: entry.step,
                        suffix: entry.suffix, fractionDigits: entry.fractionDigits
                    )
                }
            }
        }
    }
    #endif
}

/// What can be done with the selection.
struct SelectionMenu: View {
    @State private var showsChannels = false
    @Bindable var state: EditorState

    var body: some View {
        GlassMenuButton(symbol: "ellipsis", label: "Options.SelectionActions") {
            SelectionMenuItems(showsChannels: $showsChannels, state: state)
        }
        .accessibilityIdentifier("selectionMenu")
        .sheet(isPresented: $showsChannels) { ChannelPanel(state: state) }
    }
}

private struct ChannelPanel: View {
    @Bindable var state: EditorState
    @Environment(\.dismiss) private var dismiss
    @State private var previews: [String: CGImage] = [:]
    @State private var name = ""
    @State private var renaming: SavedChannel?
    @State private var renameText = ""
    @State private var spot = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(["red", "green", "blue", "alpha"], id: \.self) { key in
                        row(key, Text(LocalizedStringKey(key == "alpha" ? "Channels.Alpha" : "Color." + key.capitalized)))
                    }
                }
                if !state.composition.channels.isEmpty {
                    Section {
                        ForEach(state.composition.channels) { channel in
                            row(channel.id.uuidString, Text(verbatim: channel.name), isSpot: channel.isSpot)
                                .contextMenu {
                                    Button("Layers.Rename", systemImage: "pencil") {
                                        renameText = channel.name
                                        renaming = channel
                                    }
                                    Button("Channels.Delete", systemImage: "trash", role: .destructive) {
                                        state.update { $0.channels.removeAll { $0.id == channel.id } }
                                    }
                                }
                                .swipeActions {
                                    Button("Channels.Delete", systemImage: "trash", role: .destructive) {
                                        state.update { $0.channels.removeAll { $0.id == channel.id } }
                                    }
                                    Button("Layers.Rename", systemImage: "pencil") {
                                        renameText = channel.name
                                        renaming = channel
                                    }
                                    .tint(.indigo)
                                }
                        }
                    }
                }
                if let selection = state.selection {
                    Section {
                        TextField("Channels.Name", text: $name)
                        Toggle("Channels.Spot", isOn: $spot)
                        Button("Channels.Save", systemImage: "plus") {
                            state.update { $0.saveChannel(selection, name: name, spot: spot ? state.color : nil) }
                            name = ""
                        }
                    }
                }
            }
            .panelListStyle()
            .navigationTitle("Channels.Title")
            .inlineNavigationTitle()
            .navigationBarBackButtonHidden()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) { dismiss() }
                }
            }
            .alert("Channels.Rename.Title", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Channels.Name", text: $renameText)
                Button("Common.Cancel", role: .cancel) { renaming = nil }
                Button("Layers.Rename.Confirm") {
                    if let renaming {
                        let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { state.update { $0.renameChannel(renaming.id.uuidString, to: trimmed) } }
                    }
                    renaming = nil
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 360, idealWidth: 400, minHeight: 420, idealHeight: 480)
        #endif
        .task(id: state.composition.channels.map(\.id)) {
            let snapshot = state.composition
            let images = await Task.detached { snapshot.channelPreviews() }.value
            if !Task.isCancelled { previews = images }
        }
    }

    private func row(_ id: String, _ title: Text, isSpot: Bool = false) -> some View {
        Button {
            if let selection = state.composition.channelSelection(id) { state.select(selection) }
            else if state.selectionMode == .replace { state.deselect() }
            dismiss()
        } label: {
            HStack(spacing: 12) {
                if let image = previews[id] {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 48, height: 36)
                        .clipShape(.rect(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.3)))
                }
                title
                if isSpot {
                    Image(systemName: "circle.inset.filled")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .tint(.primary)
    }
}

struct SelectionMenuItems: View {
    @Binding var showsChannels: Bool
    @Bindable var state: EditorState

    var body: some View {
        let hasSelection = state.selection != nil
        Section {
            Button("Select.All", systemImage: "selection.pin.in.out") { state.selectAll() }
            Menu("Slices.Title", systemImage: "rectangle.dashed") {
                Button("Slices.Save") {
                    if let selection = state.selection { state.update { $0.saveSlice(selection) } }
                }.disabled(!hasSelection || state.composition.slices.count >= 256)
                ForEach(state.composition.slices) { slice in
                    Button(slice.name) { state.selection = Selection(shape: .rectangle(slice.rect)) }
                }
                if !state.composition.slices.isEmpty {
                    Menu("Slices.Delete") {
                        ForEach(state.composition.slices) { slice in
                            Button(slice.name, role: .destructive) { state.update { $0.slices.removeAll { $0.id == slice.id } } }
                        }
                    }
                }
            }
            Button("Channels.Title", systemImage: "square.stack.3d.up") { showsChannels = true }
            Button("Select.Subject", systemImage: "person.and.background.dotted") { state.selectObject(at: nil) }
            Button("Select.ColorRange", systemImage: "eyedropper.halffull") { state.selectColorRange(state.color) }
            Button("Select.Deselect", systemImage: "xmark.square") { state.deselect() }
                .disabled(!hasSelection)
            Button("Select.Invert", systemImage: "square.on.square.intersection.dashed") { state.invertSelection() }
                .disabled(!hasSelection)
        }
        Section {
            Button("Select.CopyToLayer", systemImage: "square.on.square") { state.copySelectionToNewLayer(cut: false) }
            Button("Select.CutToLayer", systemImage: "scissors") { state.copySelectionToNewLayer(cut: true) }
            Button("Select.Fill", systemImage: "drop.fill") { state.fillSelection() }
            Button("Pattern.Define", systemImage: "square.grid.3x3.square") { state.definePattern() }
            Button("Select.FillFromSurroundings", systemImage: "bandage") { state.fillSelectionFromSurroundings() }
            Button("Select.Clear", systemImage: "trash", role: .destructive) { state.clearSelection() }
        }
        .disabled(!hasSelection)
        Section {
            Menu("Select.Modify", systemImage: "slider.horizontal.below.rectangle") {
                ForEach(SelectionModification.allCases) { modification in
                    Button(modification.label, systemImage: modification.symbolName) {
                        state.pendingSelectionEdit = .modify(modification)
                    }
                    .accessibilityIdentifier("selectionModify.\(modification.rawValue)")
                }
            }
            Button("Select.RefineEdge", systemImage: "wand.and.sparkles") { state.pendingSelectionEdit = .refine }
            Button("Select.Stroke", systemImage: "pencil.and.outline") { state.pendingSelectionEdit = .stroke }
        }
        .disabled(!hasSelection)
        Section {
            Button("Select.CropToSelection", systemImage: "crop") { state.cropToSelection() }
                .disabled(!hasSelection)
        }
    }
}

/// Whether fills lay down the brush colour or a pattern, which pattern,
/// and how large its tiles are.
struct PatternMenu: View {
    @Bindable var state: EditorState

    var body: some View {
        GlassMenuButton(
            symbol: state.fillsWithPattern ? (state.fillPattern.preset?.symbolName ?? "photo.stack") : "drop.fill",
            label: "Pattern.Fill"
        ) {
            Toggle("Pattern.UsePattern", systemImage: "square.grid.3x3.fill", isOn: $state.fillsWithPattern)
            Section("Pattern.BuiltIn") {
                ForEach(PatternChoice.Preset.allCases) { preset in
                    Button {
                        state.fillPattern.preset = preset
                        state.fillPattern.swatchID = nil
                        state.fillsWithPattern = true
                    } label: {
                        Label(LocalizedStringKey(preset.labelKey), systemImage: preset.symbolName)
                    }
                    .accessibilityIdentifier("pattern.\(preset.rawValue)")
                }
            }
            if !state.composition.patterns.isEmpty {
                Section("Pattern.Document") {
                    ForEach(state.composition.patterns) { swatch in
                        Button(swatch.name, systemImage: "photo") {
                            state.fillPattern.preset = nil
                            state.fillPattern.swatchID = swatch.id
                            state.fillsWithPattern = true
                        }
                    }
                }
            }
            Picker("Pattern.Scale", selection: $state.fillPattern.scale) {
                ForEach([0.5, 1, 2, 4], id: \.self) { scale in
                    Text(verbatim: "\(Int(scale * 100))%").tag(scale)
                }
            }
            .pickerStyle(.menu)
        }
        .accessibilityIdentifier("patternMenu")
    }
}

/// Growing, shrinking and outlining the picked paths.
private struct PathOperationsMenu: View {
    let state: EditorState
    let hasStroke: Bool
    @State private var isAskingOffset = false
    @State private var offsetText = ""

    var body: some View {
        GlassMenuButton(symbol: "square.dashed.inset.filled", label: "Vector.PathOperations") {
            Button("Vector.AddFill") { state.updateVectorStyle { $0.addPaint(state.color, width: nil) } }
            Button("Vector.AddStroke") { state.updateVectorStyle { $0.addPaint(state.color, width: max(1, $0.strokeWidth / 2)) } }
            Button("Vector.RemovePaint") { state.updateVectorStyle { $0.removePaint() } }
                .disabled(state.styledVectorPath?.paints?.isEmpty != false)
            Button("Vector.OffsetPath", systemImage: "square.on.square.dashed") {
                let size = state.composition.size
                offsetText = "\(Int(max(4, (max(size.width, size.height) / 200).rounded())))"
                isAskingOffset = true
            }
            Button("Vector.OutlineStroke", systemImage: "pencil.and.outline") { state.outlineStrokes() }
                .disabled(!hasStroke)
        }
        .accessibilityIdentifier("pathOperations")
        .alert("Vector.OffsetPath", isPresented: $isAskingOffset) {
            TextField("Vector.OffsetPath.Distance", text: $offsetText)
                .numberKeyboard(.signed)
            Button("Common.Cancel", role: .cancel) {}
            Button("Common.OK") {
                if let distance = Double(offsetText.replacingOccurrences(of: ",", with: ".")) { state.offsetPaths(by: distance) }
            }
        } message: {
            Text("Vector.OffsetPath.Message")
        }
    }
}

/// The settings a live shape keeps: corner radius, sides or points, and
/// how deep a star's points go.
private struct LiveShapeControls: View {
    let kind: LiveShape.Kind?
    @Binding var cornerRadius: Double
    @Binding var sides: Int
    @Binding var innerRatio: Double

    var body: some View {
        switch kind {
        case .roundedRectangle:
            OptionSlider(value: $cornerRadius, range: 0...400, label: "Shape.CornerRadius", valueText: "\(Int(cornerRadius.rounded())) px")
                .accessibilityIdentifier("shapeCornerRadius")
        case .polygon, .star:
            OptionSlider(
                value: Binding(get: { Double(sides) }, set: { sides = Int($0.rounded()) }), range: 3...16,
                label: kind == .star ? "Shape.Points" : "Shape.Sides", valueText: "\(sides)"
            )
            .accessibilityIdentifier("shapeSides")
            if kind == .star {
                OptionSlider(value: $innerRatio, range: 0.1...0.95, label: "Shape.InnerRadius", valueText: "\(Int((innerRatio * 100).rounded()))%")
            }
        case nil:
            EmptyView()
        }
    }
}

/// The stroke's dashes, ends, corners, alignment, arrowheads and width
/// profile, each a picker in one menu.
private struct StrokeStyleMenu: View {
    let style: VectorStrokeStyle
    let isClosed: Bool
    let change: ((inout VectorStrokeStyle) -> Void) -> Void

    var body: some View {
        GlassMenuButton(symbol: "line.3.horizontal.decrease", label: "Stroke.Style") {
            // A line whose width varies is filled as an outline, so it has
            // no dashes, ends, corners or alignment to choose.
            let isUniform = style.profile == .uniform
            if isUniform { picker("Stroke.Dash", \.dash) }
            picker("Stroke.Profile", \.profile)
            if isUniform {
                picker("Stroke.Cap", \.cap)
                picker("Stroke.Join", \.join)
            }
            if isClosed {
                if isUniform { picker("Stroke.Align", \.alignment) }
            } else {
                picker("Stroke.StartArrow", \.startArrow)
                picker("Stroke.EndArrow", \.endArrow)
            }
        }
        .accessibilityIdentifier("strokeStyle")
    }

    private func picker<Value: CaseIterable & Identifiable & Hashable & RawRepresentable>(
        _ title: LocalizedStringKey, _ keyPath: WritableKeyPath<VectorStrokeStyle, Value>
    ) -> some View where Value.AllCases: RandomAccessCollection, Value.RawValue == String {
        Picker(title, selection: Binding(get: { style[keyPath: keyPath] }, set: { value in change { $0[keyPath: keyPath] = value } })) {
            ForEach(Value.allCases) { value in
                Text(LocalizedStringKey(Self.labelKey(value))).tag(value)
            }
        }
        .pickerStyle(.menu)
    }

    private static func labelKey(_ value: some RawRepresentable<String>) -> String {
        switch value {
        case let dash as VectorStrokeStyle.Dash: return dash.labelKey
        case let cap as VectorStrokeStyle.Cap: return cap.labelKey
        case let join as VectorStrokeStyle.Join: return join.labelKey
        case let alignment as VectorStrokeStyle.Alignment: return alignment.labelKey
        case let arrow as VectorStrokeStyle.Arrowhead: return arrow.labelKey
        case let profile as VectorStrokeStyle.Profile: return profile.labelKey
        default: return value.rawValue
        }
    }
}

/// A colour well for one of a vector path's colours.
private struct VectorColorWell: View {
    let color: RGBAColor
    let set: (RGBAColor) -> Void

    var body: some View {
        ColorPicker(
            "Options.Color",
            selection: Binding(get: { color.color }, set: { set(RGBAColor($0)) }),
            supportsOpacity: true
        )
        .labelsHidden()
        .frame(width: EditorToolbarMetrics.controlSize, height: EditorToolbarMetrics.controlSize)
    }
}

/// Sets or changes the text running along the picked point's path.
private struct PathTextButton: View {
    @Bindable var state: EditorState
    @State private var isPresented = false
    @State private var draft = ""

    var body: some View {
        GlassIconButton(symbol: "point.topleft.down.to.point.bottomright.curvepath.fill", label: "Options.PathText",
                        isOn: state.selectedVectorPath?.text != nil) {
            draft = state.selectedVectorPath?.text?.string ?? ""
            isPresented = true
        }
        .accessibilityIdentifier("pathText")
        .popover(isPresented: $isPresented) {
            Form {
                Section {
                    TextField("Text.Placeholder", text: $draft)
                        .onSubmit { state.setPathText(draft) }
                        .accessibilityIdentifier("pathTextField")
                    Button("Options.PathText.Apply") { state.setPathText(draft) }
                }
                if let text = state.selectedVectorPath?.text {
                    Section {
                        LabeledSlider(
                            label: "Text.Size",
                            value: Binding(
                                get: { BrushSizeScale.position(for: text.fontSize) },
                                set: { value in state.updatePathText { $0.fontSize = max(4, BrushSizeScale.size(at: value)) } }
                            ),
                            valueText: "\(Int(text.fontSize.rounded())) px"
                        )
                        LabeledSlider(
                            label: "Options.PathText.Start",
                            value: Binding(get: { text.start }, set: { value in state.updatePathText { $0.start = value } }),
                            valueText: "\(Int((text.start * 100).rounded()))%"
                        )
                        ColorPicker("Text.Color", selection: Binding(
                            get: { text.color.color }, set: { value in state.updatePathText { $0.color = RGBAColor(value) } }
                        ))
                        Toggle("Text.Bold", isOn: Binding(
                            get: { text.isBold }, set: { value in state.updatePathText { $0.isBold = value } }
                        ))
                        Button("Options.PathText.Remove", role: .destructive) { state.setPathText("") }
                    }
                }
            }
            .formStyle(.grouped)
            .frame(minWidth: 320, minHeight: 360)
            .presentationCompactAdaptation(.popover)
        }
    }
}
