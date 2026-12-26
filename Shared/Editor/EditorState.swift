import Paintbrush
import SwiftUI

/// A file that must be saved as a copy before it is edited: whether it still
/// has to be, and how to save the copy, reporting whether one was saved.
struct CopyBeforeEditing {
    var isRequired: () -> Bool
    /// What writing back to the file would lose, to say so when asking.
    var reasons: [String] = []
    var save: (_ completion: @escaping (_ saved: Bool) -> Void) -> Void
}

/// Everything about an editing session that is not part of the picture
/// itself: the tool in hand, its settings, the selection, the view onto the
/// canvas, and edits still being worked out.
@MainActor
@Observable
final class EditorState {
    // MARK: Tools

    var tool: Tool = .brush {
        didSet { toolDidChange(from: oldValue) }
    }
    private(set) var previousTool: Tool = .brush
    var isShowingColorPalette = false
    var isShowingInkAttributes = false

    enum PencilAction: Equatable {
        case ignore
        case switchEraser
        case switchPrevious
        case showColorPalette
        case showInkAttributes
        case showContextualPalette
    }

    func performPencilAction(_ action: PencilAction) {
        switch action {
        case .ignore:
            break
        case .switchEraser:
            tool = tool == .eraser ? (previousTool == .eraser ? .brush : previousTool) : .eraser
        case .switchPrevious:
            tool = previousTool
        case .showColorPalette:
            isShowingColorPalette.toggle()
        case .showInkAttributes:
            if !tool.usesStrokes && tool != .liquify { tool = .brush }
            isShowingInkAttributes.toggle()
        case .showContextualPalette:
            if tool == .eraser {
                isShowingInkAttributes.toggle()
            } else {
                isShowingColorPalette.toggle()
            }
        }
    }
    /// The tool in hand before a tablet pen was turned over to its eraser end.
    @ObservationIgnored private var toolBeforeEraserTip: Tool?

    /// Takes up the eraser while a tablet pen's eraser end is near the
    /// tablet, and puts the tool back when the pen is turned over again.
    func useEraserTip(_ isEraser: Bool) {
        if isEraser {
            guard tool != .eraser else { return }
            toolBeforeEraserTip = tool
            tool = .eraser
        } else if let previous = toolBeforeEraserTip {
            toolBeforeEraserTip = nil
            if tool == .eraser { tool = previous }
        }
    }
    var recordingLayer: Layer.ID? {
        didSet {
            if let recordingLayer { actionDraft = RecordedAction(recording: recordingLayer, in: composition) }
        }
    }
    var actionDraft = RecordedAction()

    func finishAction(save: Bool) {
        recordingLayer = nil
        if save, actionDraft.count > 0 { update { $0.recordedAction = actionDraft.finished() } }
        actionDraft = RecordedAction()
    }

    var movePeers = Set<Layer.ID>()
    var activeLayerID: Layer.ID? {
        didSet {
            if activeLayerID != oldValue {
                movePeers.removeAll()
                isEditingMask = false
                isEditingFilterMask = false
                activeGroupID = nil
                if tool == .transform { cancelTransform() }
            }
        }
    }
    /// A group picked in the Layers panel, which the Move tool moves whole.
    var activeGroupID: UUID? {
        didSet {
            if activeGroupID != oldValue {
                isEditingMask = false
                isEditingFilterMask = false
            }
        }
    }
    /// Whether painting goes into the active layer's mask rather than its
    /// pixels: the brush hides, the eraser reveals.
    var isEditingMask = false {
        didSet { if isEditingMask { isEditingFilterMask = false } }
    }
    /// Whether painting goes into the active layer's filter mask: the brush
    /// hides the filters, the eraser brings them back.
    var isEditingFilterMask = false {
        didSet { if isEditingFilterMask { isEditingMask = false } }
    }
    var brush = BrushSettings(size: 12, color: .black)
    var eraser = BrushSettings(size: 60, softness: 0.3)
    /// For the retouching brushes, opacity is strength: how far a smear
    /// carries, how blurred or how coarse the tiles, how fully a spot heals.
    var liquifyBrush = BrushSettings(size: 120, opacity: 0.6, softness: 0.5, usesPressure: false)
    var censorBrush = BrushSettings(size: 80, opacity: 0.5, softness: 0.5, usesPressure: false)
    var censorKind: CensorKind = .gaussianBlur {
        didSet {
            guard censorKind != oldValue else { return }
            activeStroke = nil
            smudge = nil
            retouchEffect = nil
            dockedEdge = nil
        }
    }
    /// Motion blur direction in degrees.
    var censorAngle = 0.0
    /// For the Tone tool, opacity is how much each stroke does.
    var toneBrush = BrushSettings(size: 80, opacity: 0.3, softness: 0.6, usesPressure: false)
    var toneKind: ToneKind = .dodge {
        didSet { if toneKind != oldValue { retouchEffect = nil } }
    }
    var isSmudging: Bool { tool == .censor && censorKind == .smudge }
    var healBrush = BrushSettings(size: 40, softness: 0.3, usesPressure: false)
    var cloneBrush = BrushSettings(size: 60, softness: 0.4, usesPressure: false)
    /// Where the clone stamp copies from, in canvas pixels. It moves with
    /// the brush, so after a stroke it sits as far from where the stroke
    /// ended as it was from where it began.
    var cloneSource: CGPoint?
    /// How far the copy is from the brush. Set by the first stroke after the
    /// source is picked and kept for later ones, so separate strokes go on
    /// copying the same picture.
    var cloneOffset: CGVector?
    /// Whether the next tap picks the clone stamp's source.
    var isPickingCloneSource = false
    var fillTolerance = 0.12
    /// Whether the fill tool and Fill Selection lay down a pattern rather
    /// than the brush colour.
    var fillsWithPattern = false
    var fillPattern = PatternChoice()
    /// Whether the brush and eraser paint mirrored copies of each stroke.
    var symmetry: Symmetry = .off
    /// The straightedge strokes run along, when it is out.
    var ruler: Ruler?
    /// How the ruler was turned when fingers came down to turn it.
    @ObservationIgnored var rulerTurnStart = 0.0
    /// The ruler's edge the stroke under the finger runs along.
    var dockedEdge: Ruler.Edge?
    /// Whether moved layers snap to the canvas's edges and middle.
    var snaps = true
    /// What a layer being moved has snapped to.
    var snapLines: [SnapLine] = []
    /// Whether rulers run along the canvas.
    var showsRulers = false
    /// Whether the canvas shows the picture as it was opened, for comparing.
    var isComparing = false
    /// Where Apple Pencil or the pointer hovers over the canvas.
    var hoverPoint: CGPoint?
    /// Whether the brush in hand is shown at its size in the middle of the
    /// canvas, as while its size slider is dragged.
    private(set) var isPreviewingBrushSize = false
    @ObservationIgnored private var brushSizePreviewTask: Task<Void, Never>?
    /// A guide being pulled out of a ruler.
    var draftGuide: Guide?
    /// The guide the Move tool is dragging.
    @ObservationIgnored var draggedGuide: Guide.ID?
    var gradientOpacity = 1.0
    var gradientKind: PaintGradient.Kind = .linear
    /// The Gradient tool's colours; nil for the brush colour fading out.
    var gradientStops: [PaintGradient.Stop]?
    var shapeKind: ShapeSpec.Kind = .rectangle
    var shapeIsFilled = false
    var shapeLineWidth = 12.0
    var shapeCornerRadius = 24.0
    var shapeSides = 6
    var shapeInnerRatio = 0.45
    var selectionKind: SelectionKind = .rectangle
    /// How a new selection meets the one already there.
    var selectionMode: SelectionMode = .replace
    /// A change to the selection waiting for its size to be given.
    var pendingSelectionEdit: SelectionEdit?
    /// How different a colour may be and still be picked by magic select.
    var selectionTolerance = 0.15
    /// Set while the Adjustments panel waits for a tap on something that
    /// should be grey, to balance the picture's colour by it.
    @ObservationIgnored var neutralPick: ((RGBAColor) -> Void)?
    var isPickingNeutral = false
    /// Whether the touch now down picked the neutral grey, which is all it does.
    @ObservationIgnored private var touchPickedNeutral = false
    /// Whether magic select picks only the run of colour touching the tap,
    /// or that colour anywhere in the picture.
    var selectsContiguously = true
    /// The picture's edges, for magnetic select to cling to; worked out
    /// when a magnetic drag starts.
    @ObservationIgnored var edgeMap: EdgeMap?
    @ObservationIgnored private var edgeMapSource: Composition?
    /// The picture drawn out for the eyedropper, let go when it lifts.
    @ObservationIgnored private var colorSampler: ColorSampler?
    @ObservationIgnored private var colorSamplerSource: Composition?
    @ObservationIgnored private var pendingSamplePoint: CGPoint?
    @ObservationIgnored private var isSamplingColor = false
    var cropAspect: CropAspect = .free {
        didSet { constrainCropRect() }
    }

    /// The colour brushes, fills, shapes and new text use.
    var color: RGBAColor {
        get { brush.color }
        set { brush.color = newValue.withAlpha(1) }
    }

    // MARK: Selection and drafts

    var selection: Selection? {
        didSet {
            if recordingLayer != nil { actionDraft.recordSelection(from: oldValue, to: selection, canvas: composition.size) }
            if selection == nil, selectionEditDraft != nil { closeSelectionEditDraft() }
            if oldValue != selection, !isSuppressingSelectionHistory, unsaved == nil {
                selectionEdited(oldValue, selection)
            }
        }
    }

    @ObservationIgnored var selectionEdited: (_ old: Selection?, _ new: Selection?) -> Void = { _, _ in }
    @ObservationIgnored private var isSuppressingSelectionHistory = false
    @ObservationIgnored var actionSelectionChanged: (Selection?, Selection?) -> Void = { _, _ in }

    func restoreSelection(_ selection: Selection?) {
        isSuppressingSelectionHistory = true
        defer { isSuppressingSelectionHistory = false }
        self.selection = selection
        selectionTransform = nil
        selectionOutlinePreview = nil
    }

    func playAction(on id: Layer.ID, batch: Bool) {
        guard let action = composition.recordedAction, recordingLayer == nil else { return }
        if action.editsLayers, holdsEdits, !isHoldingEdits {
            heldEdit = { [weak self] in self?.playAction(on: id, batch: batch) }
            return
        }
        var picture = composition
        var next = selection
        picture.playAction(on: id, batch: batch, selection: &next)
        if next != selection {
            actionSelectionChanged(selection, next)
            selection = next
        }
        if picture != composition { write(picture) }
    }
    /// A stroke still under the finger.
    var activeStroke: Stroke?
    var predictedStrokePoints: [StrokePoint] = []
    @ObservationIgnored private var estimatedPointIndices: [Int: Int] = [:]

    struct EstimatedStrokeUpdate {
        var index: Int
        var pressure: Double
        var azimuth: Double?
        var altitude: Double?
    }
    /// Strokes lifted but not yet painted into their layer, drawn over it
    /// in the meantime so nothing flickers.
    var pendingStrokes: [PendingStroke] = []
    /// The blur or mosaic the blur and mosaic brushes reveal.
    var retouchEffect: RetouchPreparation?
    /// A smear being made.
    var smudge: SmudgeSession?
    /// The path the pen is adding points to.
    var penPath: VectorPathRef?
    /// Whether a new pen path joins the active vector layer rather than
    /// starting a layer of its own.
    var penAddsToLayer = true
    /// The point picked out for editing.
    var selectedNode: VectorNodeRef?
    /// Points picked alongside it, which move and go with it.
    var additionalNodes: [VectorNodeRef] = []
    /// Whether tapping a point adds it to those picked.
    var isSelectingMultiplePoints = false
    /// The Shape Builder at work on a vector layer's overlapping shapes.
    var shapeBuilder: ShapeBuilderSession?
    /// The smart object layer whose contents are open for editing.
    var editingSmartObject: SmartObjectEditing?
    /// Something to do once the file is saved as a copy, such as opening a
    /// smart object's contents, which the person is asked about; see
    /// `copyBeforeEditing`.
    var heldEdit: (() -> Void)? {
        didSet { if heldEdit != nil { isAskingToCopy = true } }
    }
    /// Whether the person is being asked about the held edits.
    var isAskingToCopy = false
    @ObservationIgnored var vectorDrag: VectorDrag?
    /// The vector layer as it was when the drag began, to go back to if
    /// the drag is called off.
    @ObservationIgnored var vectorDragOrigin: Layer?
    /// What a touch with the Pen changed, to go back to in the same way.
    @ObservationIgnored var penOrigin: PenOrigin?
    var draftSelection: Selection?
    /// The mode a held Shift or Option key picks for the selection being
    /// made, over `selectionMode`.
    @ObservationIgnored var heldSelectionMode: SelectionMode?
    /// The selection being resized, moved or bent by its handles.
    var selectionTransform: SelectionTransformSession?
    @ObservationIgnored var selectionHandleDrag: SelectionHandleDrag?
    /// The selection's outline while its handles are dragged, in place of
    /// the selection's own.
    var selectionOutlinePreview: CGPath?
    /// Whether the selection's handles bend it as a grid rather than
    /// resizing its box.
    var selectionWarps = false
    /// A feather, grow or shrink being tried, with a slider for its size.
    var edgeStroke: [CGPoint] = []
    var selectionEditDraft: SelectionEditDraft?
    /// What the selection edit being tried would make, small.
    var selectionEditPreview: SelectionEditPreview?
    @ObservationIgnored var selectionEditPreviewTask: Task<Void, Never>?
    var draftShape: ShapeSpec?
    var draftGradient: (start: CGPoint, end: CGPoint)?
    /// The crop tool's frame, in canvas pixels; nil until the tool is picked.
    var cropRect: CGRect?
    var cropMode: CropMode = .frame {
        didSet {
            draftStraighten = nil
            perspectiveQuad = cropMode == .perspective ? Self.startingQuad(in: read().canvasRect) : nil
        }
    }
    /// The four corners a perspective crop flattens, clockwise from the top
    /// left, in canvas pixels.
    var perspectiveQuad: [CGPoint]?
    @ObservationIgnored private var quadDrag: (corner: Int, start: CGPoint, origin: CGPoint)?
    /// The line being drawn to straighten the picture along.
    var draftStraighten: (start: CGPoint, end: CGPoint)?
    /// The layer the Transform tool is bending, and how.
    var transformDraft: TransformDraft?
    var transformMode: TransformMode = .free
    /// The bent layer as it will look, canvas-aligned and shrunk.
    var transformPreview: LayerPreview?
    @ObservationIgnored var transformDrag: TransformDrag?
    @ObservationIgnored var freeTransformDrag: FreeTransformDrag?
    @ObservationIgnored var transformPreviewTask: Task<Void, Never>?

    // MARK: View

    /// 1 shows the whole canvas fitted to the screen.
    var zoom: Double = 1
    var pan: CGSize = .zero
    /// How far the view is turned, in radians clockwise, about its middle.
    var rotation: Double = 0
    /// Whether two fingers turning on the canvas turn the view.
    var rotatesWithGestures = UserDefaults.standard.object(forKey: EditorState.rotatesWithGesturesKey) as? Bool
        ?? true {
        didSet {
            UserDefaults.standard.set(rotatesWithGestures, forKey: Self.rotatesWithGesturesKey)
            if !rotatesWithGestures { rotate(by: -rotation, around: viewport.center) }
        }
    }
    private static let rotatesWithGesturesKey = "RotatesCanvasWithGestures"
    static let zoomRange: ClosedRange<Double> = 0.25...32
    /// The size of the area the canvas is drawn in.
    var viewportSize: CGSize = .zero
    /// Room kept clear around the canvas for the tool bars over it.
    var canvasInsets = EdgeInsets()

    // MARK: Panels and progress

    var presentedPanel: EditorPanel?
    /// On iPad, whether the inspector beside the canvas is open.
    var isInspectorPresented = true
    /// A stand-in for one layer's pixels while an adjustment or filter is
    /// being tried; shown until it is applied or abandoned.
    var layerPreview: LayerPreview?
    var isImportingFiles = false
    var errorMessage: String?
    /// How many edits are being worked on off the main thread.
    private(set) var runningJobs = 0
    var isBusy: Bool { runningJobs > 0 }

    /// The picture being edited. Kept here as well as in the host's binding:
    /// a document's binding hands back its old value until the next update,
    /// so an edit that reads straight after another would undo it.
    private(set) var composition: Composition = .blank() {
        didSet { dropUnusedPreviews() }
    }
    /// Hands each edit on to the host, which keeps or saves it.
    @ObservationIgnored private var publish: (Composition) -> Void = { _ in /* Replaced on attach. */ }
    /// What was handed to the host lately, newest last. A document reports
    /// its value back some time after it is set, so during a drag it can
    /// report a step the editor has already moved past — or, after an undo,
    /// one the undo took away. Those are echoes, not changes.
    @ObservationIgnored private var recentlyPublished: [Composition] = []
    @ObservationIgnored private var hasSizedBrushes = false
    /// The picture the latest write replaced.
    @ObservationIgnored private var replaced: Composition?
    /// The selection on each side of the latest changes to the canvas —
    /// turning, flipping, resizing, cropping — which an undo or redo across
    /// one puts back with the picture.
    @ObservationIgnored private var canvasSelections: [(composition: Composition, selection: Selection?)] = []
    /// Set by a host whose file is never edited in place: until a copy is
    /// saved, each edit is held back and the person asked first.
    @ObservationIgnored var copyBeforeEditing: CopyBeforeEditing?
    /// The editor as it was before the edits held back while a copy is
    /// asked for and saved: shown, and built on, but not handed to the host
    /// until there is a copy to take them, or undone if there is none.
    @ObservationIgnored private var unsaved: UnsavedEdits?

    private struct UnsavedEdits {
        var composition: Composition
        var selection: Selection?
        var activeLayerID: Layer.ID?
        var activeGroupID: UUID?
    }
    /// Told of every change made here, which is what undo records. Changes
    /// the host makes — such as a document reading itself back after its
    /// first save — are not edits and are not undoable.
    @ObservationIgnored var edited: (_ old: Composition, _ new: Composition) -> Void = { _, _ in
        // Replaced by the editor view.
    }
    /// Where edits worked out off the main thread wait their turn, so each
    /// starts from the result of the one before.
    @ObservationIgnored private var queue: Task<Void, Never>?
    @ObservationIgnored private var moveOrigin: MoveOrigin?
    @ObservationIgnored private var groupMoveOrigin: (start: CGPoint, layers: [(Layer.ID, LayerTransform)])?
    @ObservationIgnored private var cropDrag: CropDrag?
    /// The adjustment or filter preview being worked out, which a newer one
    /// replaces.
    @ObservationIgnored var previewTask: Task<Void, Never>?
    var isDraggingFilterSlider = false
    /// For each layer with filters, its newest filtered pixels and what they
    /// were worked out from. Kept on screen while newer ones are worked out,
    /// and observed, so the canvas redraws as each arrives.
    private var filteredDisplay: [Layer.ID: (key: FilterCache.Key, image: CGImage)] = [:]
    @ObservationIgnored private var filterTasks: [Layer.ID: (key: FilterCache.Key, task: Task<Void, Never>)] = [:]
    /// The same for layers with effects.
    private var styledDisplay: [Layer.ID: (key: StyleCache.Key, styled: StyledLayer)] = [:]
    @ObservationIgnored private var styleTasks: [Layer.ID: (key: StyleCache.Key, task: Task<Void, Never>)] = [:]

    struct PendingStroke: Identifiable {
        let id = UUID()
        var layerID: Layer.ID
        var stroke: Stroke
        /// Painted into the layer's mask rather than its pixels.
        var isMask = false
        /// Painted into the layer's filter mask.
        var isFilterMask = false
        /// Painted into a group's mask (layerID holds the group's id).
        var isGroupMask = false
        /// Painted in already, and kept only until the layer's filters or
        /// effects are worked out again with it.
        var hasLanded = false
    }

    struct LayerPreview {
        var layerID: Layer.ID
        var image: CGImage
    }

    private struct MoveOrigin {
        var layerID: Layer.ID
        var start: CGPoint
        var transform: LayerTransform
    }

    private struct CropDrag {
        /// Which edges move: -1 the minimum edge, 1 the maximum, 0 neither.
        var horizontal: Int
        var vertical: Int
        var start: CGPoint
        var rect: CGRect
    }

    init() {}

    // MARK: - Document access

    func read() -> Composition { composition }

    /// Replaces the picture and passes it to the host.
    func write(_ composition: Composition) {
        if unsaved == nil, holdsEdits {
            // The whole command goes ahead here, and so does every edit
            // after it — a drag's every step, strokes still being worked
            // out — so they build on each other as usual.
            unsaved = UnsavedEdits(
                composition: self.composition, selection: selection, activeLayerID: activeLayerID,
                activeGroupID: activeGroupID
            )
            isAskingToCopy = true
        }
        let previous = self.composition
        if let id = recordingLayer { actionDraft.record(from: previous, to: composition, root: id) }
        replaced = previous
        self.composition = composition
        guard unsaved == nil else { return }
        recentlyPublished.append(composition)
        if recentlyPublished.count > 64 { recentlyPublished.removeFirst(recentlyPublished.count - 64) }
        publish(composition)
        edited(previous, composition)
    }

    func attach(to composition: Composition, publish: @escaping (Composition) -> Void) {
        self.publish = publish
        if !hasSizedBrushes {
            sizeBrushes(for: composition.size)
            hasSizedBrushes = true
        }
        self.composition = composition
        if activeLayerID.flatMap({ composition.index(of: $0) }) == nil {
            activeLayerID = composition.layers.last?.id
        }
    }

    /// The brush sizes above suit a canvas about a thousand pixels across;
    /// a 12-megapixel photo needs them several times larger to make the
    /// same mark on screen.
    private func sizeBrushes(for canvasSize: CGSize) {
        resizeBrushes(by: max(0.5, max(canvasSize.width, canvasSize.height) / 1024))
    }

    /// Scales every brush, as when a picture replaces the canvas it was
    /// sized for.
    func resizeBrushes(by factor: Double) {
        func scaled(_ settings: inout BrushSettings) {
            settings.size = min(BrushSettings.sizeRange.upperBound, (settings.size * factor).rounded())
        }
        scaled(&brush)
        scaled(&eraser)
        scaled(&liquifyBrush)
        scaled(&censorBrush)
        scaled(&toneBrush)
        scaled(&healBrush)
        scaled(&cloneBrush)
        shapeLineWidth = (shapeLineWidth * factor).rounded()
    }

    /// Takes in a change the host made, such as an undo, or the host catching
    /// up with an edit made here.
    func sync(_ composition: Composition) {
        guard composition != self.composition, composition != unsaved?.composition else { return }
        if recentlyPublished.contains(composition) {
            // Behind the editor: either a late report of an earlier step, or
            // the system's own undo stepping the document back. Either way
            // the editor's picture is the real one, and the file must say so.
            publish(self.composition)
            return
        }
        self.composition = composition
        if activeLayerID.flatMap({ composition.index(of: $0) }) == nil {
            activeLayerID = composition.layers.last?.id
        }
    }

    /// Notes the selection before and after a change to the canvas, made
    /// from `before` while `selection` was selected.
    func noteCanvasChange(from before: Composition, selection previous: Selection?) {
        canvasSelections.append((before, previous))
        canvasSelections.append((composition, selection))
        let limit = 2 * (CompositionHistory.levels + 1)
        if canvasSelections.count > limit { canvasSelections.removeFirst(canvasSelections.count - limit) }
    }

    /// Whether an edit has to wait for the file to be saved as a copy.
    var holdsEdits: Bool { copyBeforeEditing?.isRequired() == true }

    /// Whether edits are being held back until a copy is saved.
    var isHoldingEdits: Bool { unsaved != nil }

    /// Saves the copy the held edits are waiting on, then hands them on as
    /// one step, or takes them back if no copy was saved.
    func saveCopyForHeldEdit() {
        guard let copyBeforeEditing else { return }
        let save = {
            copyBeforeEditing.save { [weak self] saved in
                guard let self else { return }
                let edit = heldEdit
                heldEdit = nil
                if saved {
                    keepHeldEdits()
                    edit?()
                } else {
                    dropHeldEdits()
                }
            }
        }
        guard presentedPanel != nil else {
            save()
            return
        }
        // A panel's sheet goes down first; nothing else can come up over it.
        presentedPanel = nil
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            save()
        }
    }

    /// Takes in the picture as its file has it, read again, in place of
    /// the one being edited and whatever was held back or handed over.
    func revert(to composition: Composition) {
        finishAction(save: false)
        heldEdit = nil
        isAskingToCopy = false
        unsaved = nil
        recentlyPublished = []
        replaced = nil
        canvasSelections = []
        self.composition = composition
        isSuppressingSelectionHistory = true
        selection = nil
        isSuppressingSelectionHistory = false
        showRestored(composition)
    }

    /// Lets go of the held edits, putting the editor back as it was.
    func cancelHeldEdit() {
        heldEdit = nil
        isAskingToCopy = false
        dropHeldEdits()
    }

    private func keepHeldEdits() {
        guard let unsaved else { return }
        self.unsaved = nil
        if composition != unsaved.composition {
            recentlyPublished.append(composition)
            publish(composition)
            edited(unsaved.composition, composition)
        }
        if selection != unsaved.selection {
            selectionEdited(unsaved.selection, selection)
        }
    }

    private func dropHeldEdits() {
        guard let unsaved else { return }
        self.unsaved = nil
        replaced = nil
        composition = unsaved.composition
        isSuppressingSelectionHistory = true
        selection = unsaved.selection
        isSuppressingSelectionHistory = false
        activeLayerID = unsaved.activeLayerID
        activeGroupID = unsaved.activeGroupID
        showRestored(unsaved.composition)
    }

    /// Changes the picture.
    func update(_ change: (inout Composition) -> Void) {
        var composition = read()
        change(&composition)
        write(composition)
    }

    var activeLayer: Layer? {
        activeLayerID.flatMap { read()[$0] }
    }

    func updateActiveLayer(_ change: (inout Layer) -> Void) {
        guard let id = activeLayerID else { return }
        update { composition in
            guard var layer = composition[id] else { return }
            change(&layer)
            composition[id] = layer
        }
    }

    /// After an undo or redo, lets go of whatever the change took away.
    func showRestored(_ composition: Composition) {
        if activeLayerID.flatMap({ composition.index(of: $0) }) == nil {
            activeLayerID = composition.layers.last?.id
        }
        pendingStrokes.removeAll { composition.index(of: $0.layerID) == nil }
        if let preview = layerPreview, composition.index(of: preview.layerID) == nil { layerPreview = nil }
        if tool == .crop { cropRect = composition.canvasRect }
        if tool == .transform { cancelTransform() }
        if let replaced, canvasSelections.contains(where: { $0.composition == replaced }),
           let kept = canvasSelections.last(where: { $0.composition == composition }) {
            // Across a change to the canvas, the selection goes back with it.
            selection = kept.selection
        } else if let selection, !composition.canvasRect.intersects(selection.bounds(in: composition.size)) {
            self.selection = nil
        }
        if let groupID = activeGroupID, composition.group(groupID) == nil { activeGroupID = nil }
        func resolves(_ ref: VectorNodeRef) -> Bool {
            guard let paths = composition[ref.layerID]?.vector?.paths, paths.indices.contains(ref.path) else { return false }
            return paths[ref.path].nodes.indices.contains(ref.node)
        }
        if let node = selectedNode, !resolves(node) { selectedNode = nil }
        additionalNodes.removeAll { !resolves($0) }
        if let path = penPath, composition[path.layerID]?.vector?.paths.indices.contains(path.path) != true {
            penPath = nil
        }
        // Its regions were cut from paths the change may have taken away.
        shapeBuilder = nil
        vectorDrag = nil
        vectorDragOrigin = nil
        penOrigin = nil
    }

    // MARK: - Filtered layers

    /// Longest side of the copy a filtered layer is shown from: plenty for a
    /// screen, and small enough for filters to follow a slider.
    nonisolated static let filterDisplaySize = 3000
    nonisolated static let filterDragPreviewSize = 800

    var currentFilterDisplaySize: Int {
        isDraggingFilterSlider ? Self.filterDragPreviewSize : Self.filterDisplaySize
    }

    /// What to show for a layer: its own pixels, or — when it has filters —
    /// the newest filtered copy ready, asking for a fresher one if needed.
    func displayImage(for layer: Layer) -> CGImage {
        guard layer.hasActiveFilters else { return layer.image.cgImage }
        let key = FilterCache.Key(layer: layer, maxPixelSize: currentFilterDisplaySize)
        let shown = filteredDisplay[layer.id]
        if let shown, shown.key == key { return shown.image }
        requestFiltering(layer.id, key: key, source: layer.image, filterMask: layer.activeFilterMask)
        return shown?.image ?? layer.image.cgImage
    }

    private func requestFiltering(_ layerID: Layer.ID, key: FilterCache.Key, source: LayerImage, filterMask: LayerMask?) {
        if filterTasks[layerID]?.key == key { return }
        filterTasks[layerID]?.task.cancel()
        let task = Task { @MainActor in
            let image = await FilterCache.shared.render(for: key, source: source, filterMask: filterMask)
            guard !Task.isCancelled, let image else { return }
            if filterTasks[layerID]?.key == key { filterTasks[layerID] = nil }
            filteredDisplay[layerID] = (key, image)
            dropLandedStrokes()
        }
        filterTasks[layerID] = (key, task)
    }

    /// Lets go of the filtered and styled copies of layers that are gone or
    /// no longer have filters or effects.
    private func dropUnusedPreviews() {
        guard !filteredDisplay.isEmpty || !styledDisplay.isEmpty || !filterTasks.isEmpty || !styleTasks.isEmpty else { return }
        let layers = Dictionary(composition.layers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for id in filteredDisplay.keys where layers[id]?.hasActiveFilters != true {
            filteredDisplay[id] = nil
        }
        for id in filterTasks.keys where layers[id]?.hasActiveFilters != true {
            filterTasks.removeValue(forKey: id)?.task.cancel()
        }
        for id in styledDisplay.keys where layers[id]?.isStyled != true {
            styledDisplay[id] = nil
        }
        for id in styleTasks.keys where layers[id]?.isStyled != true {
            styleTasks.removeValue(forKey: id)?.task.cancel()
        }
    }

    /// What to show for a layer with effects: the newest copy with them
    /// worked out, asking for a fresher one if needed. Nil for a layer
    /// without effects, or before the first copy is ready.
    func styledDisplay(for layer: Layer) -> StyledLayer? {
        guard layer.isStyled else { return nil }
        let key = StyleCache.Key(layer: layer, maxPixelSize: currentFilterDisplaySize)
        let shown = styledDisplay[layer.id]
        if let shown, shown.key == key { return shown.styled }
        if styleTasks[layer.id]?.key != key {
            styleTasks[layer.id]?.task.cancel()
            let layerID = layer.id
            let task = Task { @MainActor in
                let styled = await StyleCache.shared.render(for: key, layer: layer)
                guard !Task.isCancelled, let styled else { return }
                if styleTasks[layerID]?.key == key { styleTasks[layerID] = nil }
                styledDisplay[layerID] = (key, styled)
                dropLandedStrokes()
            }
            styleTasks[layerID] = (key, task)
        }
        return shown?.styled
    }

    /// Whether the canvas shows a layer's pixels as they are now, rather
    /// than an older filtered or styled copy while a new one is worked out.
    func showsCurrentPixels(of layer: Layer) -> Bool {
        if layer.hasActiveEffects {
            return styledDisplay[layer.id]?.key == StyleCache.Key(layer: layer, maxPixelSize: Self.filterDisplaySize)
        }
        if layer.hasActiveFilters {
            return filteredDisplay[layer.id]?.key == FilterCache.Key(layer: layer, maxPixelSize: Self.filterDisplaySize)
        }
        return true
    }

    /// Strokes painted into their layer. Each stays drawn over the layer
    /// until the canvas shows the layer with it painted in, so it does not
    /// flicker away while filters or effects are worked out again.
    func strokesLanded(_ ids: Set<PendingStroke.ID>) {
        for index in pendingStrokes.indices where ids.contains(pendingStrokes[index].id) {
            pendingStrokes[index].hasLanded = true
        }
        dropLandedStrokes()
    }

    /// Lets go of the strokes painted in that the canvas now shows.
    private func dropLandedStrokes() {
        guard pendingStrokes.contains(where: \.hasLanded) else { return }
        let composition = read()
        pendingStrokes.removeAll { pending in
            guard pending.hasLanded else { return false }
            return composition[pending.layerID].map(showsCurrentPixels(of:)) ?? true
        }
    }

    // MARK: - Viewport

    /// Where the canvas sits on screen.
    var viewport: CanvasViewport {
        CanvasViewport(
            canvasSize: read().size, viewportSize: viewportSize, insets: canvasInsets, zoom: zoom, pan: pan,
            rotation: rotation
        )
    }

    func zoom(by factor: Double, around anchor: CGPoint) {
        let before = viewport
        let canvasPoint = before.canvasPoint(anchor)
        zoom = min(max(zoom * factor, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        // Keep the canvas point under the fingers where it was.
        let drifted = viewport.screenPoint(canvasPoint)
        pan(by: CGSize(width: anchor.x - drifted.x, height: anchor.y - drifted.y))
    }

    func pan(by translation: CGSize) {
        // The pan is taken before the turn, so a drag on screen is turned back.
        let level = CGPoint(x: translation.width, y: translation.height)
            .applying(CGAffineTransform(rotationAngle: -rotation))
        pan.width += level.x
        pan.height += level.y
    }

    /// Turns the view `angle` radians clockwise, keeping the canvas point
    /// under `anchor` where it was.
    func rotate(by angle: Double, around anchor: CGPoint) {
        let canvasPoint = viewport.canvasPoint(anchor)
        rotation = remainder(rotation + angle, 2 * .pi)
        if abs(rotation) < 0.0001 { rotation = 0 }
        let drifted = viewport.screenPoint(canvasPoint)
        pan(by: CGSize(width: anchor.x - drifted.x, height: anchor.y - drifted.y))
    }

    /// Settles a turn that ended near upright, or on its side, square.
    func settleRotation() {
        let quarter = Double.pi / 2
        let nearest = (rotation / quarter).rounded() * quarter
        guard rotation != nearest, abs(rotation - nearest) < Self.rotationSnap else { return }
        rotate(by: nearest - rotation, around: viewport.center)
    }

    /// How close to a quarter turn a turn has to end to settle on it.
    static let rotationSnap = 8 * Double.pi / 180

    func fitCanvas() {
        zoom = 1
        pan = .zero
        rotation = 0
    }

    /// Zooms to `newZoom` times the fitted size with `canvasPoint` in the
    /// middle of the clear area.
    func focus(on canvasPoint: CGPoint, zoom newZoom: Double) {
        zoom = min(max(newZoom, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        let size = read().size
        let scale = viewport.scale
        pan = CGSize(width: (size.width / 2 - canvasPoint.x) * scale, height: (size.height / 2 - canvasPoint.y) * scale)
    }

    /// Shows canvas pixels one for one with screen pixels.
    func zoomToActualSize(displayScale: Double) {
        let fit = viewport.fitScale
        guard fit > 0 else { return }
        zoom = min(max(1 / (fit * displayScale), Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        pan = .zero
    }

    // MARK: - Tools

    private func toolDidChange(from old: Tool) {
        shapeBuilder = nil
        guard tool != old else { return }
        previousTool = old
        penPath = nil
        activeStroke = nil
        predictedStrokePoints = []
        estimatedPointIndices.removeAll()
        smudge = nil
        draftShape = nil
        draftSelection = nil
        draftGradient = nil
        if tool == .crop {
            cropRect = read().canvasRect
            constrainCropRect()
        } else {
            cropRect = nil
        }
        if tool == .transform {
            beginTransformDraft()
        } else if old == .transform {
            transformPreviewTask?.cancel()
            transformDraft = nil
            transformPreview = nil
        }
    }

    /// The settings the brush, eraser or retouching brush in hand uses.
    var currentBrush: BrushSettings {
        get {
            switch tool {
            case .eraser: return eraser
            case .liquify: return liquifyBrush
            case .censor: return censorBrush
            case .tone: return toneBrush
            case .heal: return healBrush
            case .clone: return cloneBrush
            default: return brush
            }
        }
        set {
            switch tool {
            case .eraser: eraser = newValue
            case .liquify: liquifyBrush = newValue
            case .censor: censorBrush = newValue
            case .tone: toneBrush = newValue
            case .heal: healBrush = newValue
            case .clone: cloneBrush = newValue
            default: brush = newValue
            }
        }
    }

    /// Shows the brush at its size in the middle of the canvas for as long
    /// as `isOn`, as while a size slider is held.
    func previewBrushSize(_ isOn: Bool) {
        brushSizePreviewTask?.cancel()
        isPreviewingBrushSize = isOn
    }

    /// Shows the brush at its size for a moment, as after a size is typed
    /// in or stepped with the brackets.
    func flashBrushSizePreview() {
        brushSizePreviewTask?.cancel()
        isPreviewingBrushSize = true
        brushSizePreviewTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.8))
            guard !Task.isCancelled else { return }
            self?.isPreviewingBrushSize = false
        }
    }

    /// The brush's outline under a hovering pencil or pointer, in canvas
    /// pixels, when the tool in hand paints with a brush.
    var brushOutline: (center: CGPoint, diameter: Double)? {
        guard let hoverPoint, activeStroke == nil, tool.usesStrokes || tool == .liquify else {
            return nil
        }
        return (hoverPoint, currentBrush.size)
    }

    /// What a stroke made with the tool in hand does.
    var strokeKind: Stroke.Kind {
        switch tool {
        case .eraser: return .erase
        case .censor:
            switch censorKind {
            case .gaussianBlur: return .blur
            case .mosaic: return .mosaic
            case .motionBlur: return .motionBlur(angle: censorAngle)
            case .smudge: return .paint
            }
        case .heal: return .heal
        case .tone: return .tone(toneKind)
        case .clone: return .clone(offset: cloneOffset ?? .zero)
        default: return .paint
        }
    }

    /// Why the active layer cannot be painted on, if it cannot: by the tool
    /// in hand, or, not `byTool`, by a command such as Fill that changes its
    /// pixels whatever the tool.
    func paintingBlocker(byTool: Bool = true) -> String? {
        if editsGroupMask, let group = activeGroup {
            if composition.isLocked(group) { return String(localized: "Error.LayerLocked") }
            if ![Tool.brush, .eraser, .gradient].contains(tool) {
                return String(localized: "Error.MaskTool")
            }
            if !composition.isVisible(group) { return String(localized: "Error.LayerHidden") }
            return nil
        }
        guard let layer = activeLayer else { return String(localized: "Error.NoLayer") }
        if composition.isLocked(layer) { return String(localized: "Error.LayerLocked") }
        if editsAnyMask, ![Tool.brush, .eraser, .gradient].contains(tool) {
            return String(localized: "Error.MaskTool")
        }
        // Liquify bends a smart object through its Liquify filter instead.
        if layer.isSmartObject, byTool ? !editsAnyMask && tool.paintsPixels && tool != .liquify : true {
            return String(localized: "Error.SmartObject")
        }
        if !layer.isVisible || composition.ancestors(of: layer.groupID).contains(where: { !$0.isVisible }) {
            return String(localized: "Error.LayerHidden")
        }
        return nil
    }

    var activeGroup: LayerGroup? {
        activeGroupID.flatMap { composition.group($0) }
    }

    var editsGroupMask: Bool {
        !editsFilterMask && isEditingMask && activeGroup?.mask != nil
    }

    /// Whether painting goes into a mask right now.
    /// An adjustment layer has nothing else to paint on.
    var editsMask: Bool {
        !editsFilterMask && activeGroupID == nil
            && (isEditingMask || activeLayer?.isAdjustment == true) && activeLayer?.mask != nil
    }

    /// Whether painting goes into the active layer's filter mask right now.
    var editsFilterMask: Bool { activeGroupID == nil && isEditingFilterMask && activeLayer?.filterMask != nil }

    var editsAnyMask: Bool { editsGroupMask || editsMask || editsFilterMask }

    /// Selection outline for clipping, in canvas pixels.
    var selectionPath: CGPath? {
        selection.map { $0.path(in: read().size) }
    }

    // MARK: - Gestures

    /// A finger or pencil came down on the canvas.
    func toolBegan(
        at point: CGPoint, pressure: Double, azimuth: Double? = nil, altitude: Double? = nil, time: TimeInterval? = nil,
        modifiers: EventModifiers = [], estimationIndex: Int? = nil
    ) {
        predictedStrokePoints = []
        estimatedPointIndices.removeAll()
        if selectionEditDraft?.refining == true {
            edgeStroke = composition.canvasRect.contains(point) ? [point] : []
            return
        }
        // Touching down ends a hover.
        hoverPoint = nil
        touchPickedNeutral = isPickingNeutral
        if isPickingNeutral {
            isPickingNeutral = false
            if let color = CompositionRenderer.color(at: point, in: composition) { neutralPick?(color) }
            neutralPick = nil
            return
        }
        // An adjustment being tried stands in for the layer; painting under
        // it would be hidden, then lost when it is applied.
        guard layerPreview == nil else { return }
        if isSmudging {
            guard paintingBlocker() == nil else { return }
            beginSmudge(at: point)
            return
        }
        switch tool {
        case .brush, .eraser, .censor, .tone, .heal, .clone:
            guard paintingBlocker() == nil else { return }
            // Started beside the ruler, the whole stroke runs along it.
            dockedEdge = rulerEdge(near: point)
            let point = dockedEdge?.project(point) ?? point
            if tool == .clone {
                // Until there is a source, a touch only picks one.
                guard let source = cloneSource, !isPickingCloneSource else { return }
                if cloneOffset == nil { cloneOffset = CGVector(dx: source.x - point.x, dy: source.y - point.y) }
            }
            if editsAnyMask {
                // On a mask the brush hides and the eraser reveals.
                var settings = currentBrush
                settings.color = .white
                activeStroke = Stroke(
                    points: [StrokePoint(location: point, pressure: pressure, azimuth: azimuth, altitude: altitude, time: time)],
                    settings: settings, kind: tool == .brush ? .erase : .paint, clip: selection
                )
                if let estimationIndex { estimatedPointIndices[estimationIndex] = 0 }
                return
            }
            if tool == .censor || tool == .clone || tool == .tone { prepareRetouchEffect() }
            activeStroke = Stroke(
                points: [StrokePoint(location: point, pressure: pressure, azimuth: azimuth, altitude: altitude, time: time)],
                settings: currentBrush, kind: strokeKind, clip: selection
            )
            if let estimationIndex { estimatedPointIndices[estimationIndex] = 0 }
            if tool == .brush, currentBrush.tip == .oil, let layerID = activeLayerID {
                // Oil paint mixes with the layer as it is once the strokes
                // before it are painted in, read off the main thread.
                let source = PaintSource()
                activeStroke?.pickup = source
                readPaintSource(source, from: layerID)
            }
        case .liquify:
            guard paintingBlocker() == nil else { return }
            beginSmudge(at: point)
        case .move:
            // A guide under the finger moves before any layer does.
            if let guide = guide(near: point) {
                draggedGuide = guide.id
                return
            }
            if let groupID = activeGroupID, let group = composition.group(groupID) {
                guard !group.isLocked else { return }
                let members = composition.layers(in: groupID).filter { !composition.isLocked($0) }
                groupMoveOrigin = (point, members.map { ($0.id, $0.transform) })
                return
            }
            guard let layer = activeLayer, !composition.isLocked(layer) else { return }
            if !movePeers.isEmpty {
                groupMoveOrigin = (point, arrangedLayerIDs.compactMap { id in composition[id].map { (id, $0.transform) } })
                return
            }
            moveOrigin = MoveOrigin(layerID: layer.id, start: point, transform: layer.transform)
        case .select:
            heldSelectionMode = SelectionMode(modifiers: modifiers)
            if heldSelectionMode == nil, beginSelectionHandleDrag(at: point) { return }
            guard selectionKind.isDrawn else { return }
            if selectionKind == .magnetic { prepareEdgeMap() }
            draftSelection = Selection(shape: shape(for: selectionKind, from: point, to: point))
        case .pen:
            penBegan(at: point)
        case .nodes:
            if shapeBuilder != nil {
                pickShapeBuilderFace(at: point)
                return
            }
            nodesBegan(at: point)
        case .transform:
            transformBegan(at: point, modifiers: modifiers)
        case .shape:
            draftShape = ShapeSpec(
                kind: shapeKind, start: point, end: point, isFilled: shapeIsFilled,
                lineWidth: shapeLineWidth, color: color, cornerRadius: shapeCornerRadius, sides: shapeSides,
                innerRatio: shapeInnerRatio
            )
        case .gradient:
            guard paintingBlocker() == nil else { return }
            draftGradient = (point, point)
        case .crop:
            if cropMode == .straighten {
                draftStraighten = (point, point)
            } else if cropMode == .perspective, let quad = perspectiveQuad {
                // The nearest corner follows the finger.
                let nearest = quad.indices.min {
                    hypot(quad[$0].x - point.x, quad[$0].y - point.y) < hypot(quad[$1].x - point.x, quad[$1].y - point.y)
                } ?? 0
                quadDrag = (nearest, point, quad[nearest])
            } else {
                beginCropDrag(at: point)
            }
        case .eyedropper:
            isSamplingColor = true
            sampleColor(at: point)
        case .fill, .text:
            break
        }
    }

    func toolMoved(to points: [StrokePoint], estimationIndices: [Int?] = []) {
        predictedStrokePoints = []
        if selectionEditDraft?.refining == true {
            if !edgeStroke.isEmpty {
                let rect = composition.canvasRect
                edgeStroke.append(contentsOf: points.map(\.location).filter { rect.contains($0) })
            }
            return
        }
        guard let last = points.last, !touchPickedNeutral else { return }
        if isSmudging {
            continueSmudge(to: points.map(\.location))
            return
        }
        switch tool {
        case .brush, .eraser, .censor, .tone, .heal, .clone:
            let startIndex = activeStroke?.points.count ?? 0
            if let edge = dockedEdge {
                activeStroke?.points.append(contentsOf: points.map { point in
                    var docked = point
                    docked.location = edge.project(point.location)
                    return docked
                })
            } else {
                activeStroke?.points.append(contentsOf: points)
            }
            for (offset, estimationIndex) in estimationIndices.enumerated() {
                if let estimationIndex { estimatedPointIndices[estimationIndex] = startIndex + offset }
            }
            return
        case .liquify:
            continueSmudge(to: points.map(\.location))
        case .move:
            if let guide = draggedGuide {
                moveGuide(guide, to: last.location)
                return
            }
            if let group = groupMoveOrigin {
                var dx = last.location.x - group.start.x, dy = last.location.y - group.start.y
                let indices = Dictionary(
                    composition.layers.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first }
                )
                let bounds = group.layers.reduce(CGRect.null) { bounds, member in
                    guard let index = indices[member.0] else { return bounds }
                    var layer = composition.layers[index]
                    layer.transform = member.1
                    return bounds.union(layer.bounds)
                }
                if !bounds.isNull {
                    let snap = snappedOffset(for: bounds.offsetBy(dx: dx, dy: dy))
                    dx += snap.dx
                    dy += snap.dy
                }
                update { composition in
                    for (id, transform) in group.layers {
                        guard let index = indices[id], composition.layers.indices.contains(index),
                              composition.layers[index].id == id else { continue }
                        var moved = transform
                        moved.position.x += dx
                        moved.position.y += dy
                        composition.layers[index].transform = moved
                    }
                }
                return
            }
            guard let origin = moveOrigin else { return }
            var transform = origin.transform
            transform.position.x += last.location.x - origin.start.x
            transform.position.y += last.location.y - origin.start.y
            if var layer = composition[origin.layerID] {
                layer.transform = transform
                let snap = snappedOffset(for: layer.bounds)
                transform.position.x += snap.dx
                transform.position.y += snap.dy
            }
            update { $0[origin.layerID]?.transform = transform }
        case .select:
            if selectionHandleDrag != nil {
                continueSelectionHandleDrag(to: last.location)
                return
            }
            guard let draft = draftSelection else { return }
            switch draft.shape {
            case .lasso(let existing) where selectionKind == .magnetic:
                draftSelection = Selection(shape: .lasso(existing + magneticPoints(points.map(\.location), after: existing.last)))
            case .lasso(let existing):
                draftSelection = Selection(shape: .lasso(existing + points.map(\.location)))
            case .rectangle(let rect), .ellipse(let rect):
                draftSelection = Selection(shape: shape(for: selectionKind, from: rect.origin, to: last.location))
            case .mask:
                break
            }
        case .pen:
            penMoved(to: last.location)
        case .nodes:
            if shapeBuilder != nil {
                for point in points { pickShapeBuilderFace(at: point.location) }
                return
            }
            nodesMoved(to: last.location)
        case .transform:
            transformMoved(to: last.location)
        case .shape:
            draftShape?.end = last.location
        case .gradient:
            draftGradient?.end = last.location
        case .crop:
            if draftStraighten != nil {
                draftStraighten?.end = last.location
            } else if let drag = quadDrag {
                let canvas = read().canvasRect
                perspectiveQuad?[drag.corner] = CGPoint(
                    x: min(max(drag.origin.x + last.location.x - drag.start.x, canvas.minX), canvas.maxX),
                    y: min(max(drag.origin.y + last.location.y - drag.start.y, canvas.minY), canvas.maxY)
                )
            } else {
                continueCropDrag(to: last.location)
            }
        case .eyedropper:
            sampleColor(at: last.location)
        case .fill, .text:
            break
        }
    }

    func toolPredicted(_ points: [StrokePoint]) {
        guard activeStroke != nil, tool.usesStrokes else {
            predictedStrokePoints = []
            return
        }
        if let edge = dockedEdge {
            predictedStrokePoints = points.map { point in
                var docked = point
                docked.location = edge.project(point.location)
                return docked
            }
        } else {
            predictedStrokePoints = points
        }
    }

    func updateEstimatedStrokePoints(_ updates: [EstimatedStrokeUpdate]) {
        guard activeStroke != nil else { return }
        for update in updates {
            guard let pointIndex = estimatedPointIndices[update.index],
                  activeStroke?.points.indices.contains(pointIndex) == true else { continue }
            activeStroke?.points[pointIndex].pressure = update.pressure
            activeStroke?.points[pointIndex].azimuth = update.azimuth
            activeStroke?.points[pointIndex].altitude = update.altitude
        }
    }

    /// The finger lifted. `isTap` when it barely moved.
    func toolEnded(isTap: Bool, at point: CGPoint) {
        predictedStrokePoints = []
        estimatedPointIndices.removeAll()
        if selectionEditDraft?.refining == true {
            if !edgeStroke.isEmpty, composition.canvasRect.contains(point) { edgeStroke.append(point) }
            finishEdgeStroke()
            return
        }
        if touchPickedNeutral {
            touchPickedNeutral = false
            return
        }
        if isSmudging {
            if let blocker = paintingBlocker(), isTap {
                errorMessage = blocker
                return
            }
            finishSmudge()
            return
        }
        switch tool {
        case .liquify:
            if let blocker = paintingBlocker(), isTap {
                errorMessage = blocker
                return
            }
            finishSmudge()
        case .brush, .eraser, .censor, .tone, .heal, .clone:
            dockedEdge = nil
            if let blocker = paintingBlocker(), isTap {
                errorMessage = blocker
                return
            }
            if tool == .clone, cloneSource == nil || isPickingCloneSource {
                pickCloneSource(at: point)
                return
            }
            guard let stroke = activeStroke else { return }
            activeStroke = nil
            if case .clone(let offset) = stroke.kind, let last = stroke.points.last?.location {
                cloneSource = CGPoint(x: last.x + offset.dx, y: last.y + offset.dy)
            }
            if editsGroupMask, let groupID = activeGroupID {
                commitGroupMask(stroke, to: groupID)
            } else if let layerID = activeLayerID {
                if editsAnyMask {
                    commitMask(stroke, to: layerID, filters: editsFilterMask)
                } else {
                    commit(stroke, to: layerID)
                }
            }
        case .move:
            if let guide = draggedGuide {
                draggedGuide = nil
                dropGuide(guide)
                return
            }
            moveOrigin = nil
            groupMoveOrigin = nil
            snapLines = []
            if isTap { selectLayer(at: point) }
        case .select:
            defer {
                draftSelection = nil
                heldSelectionMode = nil
            }
            if selectionHandleDrag != nil {
                // A tap inside the selection is a tap, not a move.
                guard isTap else {
                    endSelectionHandleDrag()
                    return
                }
                cancelSelectionHandleDrag()
            }
            if !selectionKind.isDrawn {
                guard isTap else { return }
                if selectionKind == .object { selectObject(at: point) } else { magicSelect(at: point) }
            } else if isTap {
                if (heldSelectionMode ?? selectionMode) == .replace { selection = nil }
            } else if var draft = draftSelection, draft.isMeaningful {
                if selectionKind == .magnetic, case .lasso(let points) = draft.shape, let first = points.first,
                   let last = points.last, let edgeMap {
                    // Closed along the edge too, when the ends are near.
                    let radius = max(4, 16 / max(viewport.scale, 0.0001))
                    draft.shape = .lasso(points + edgeMap.trace(from: last, to: first, margin: radius).dropLast())
                }
                select(draft)
            }
        case .pen:
            vectorDrag = nil
            penOrigin = nil
        case .nodes:
            guard shapeBuilder == nil else { return }
            nodesEnded(isTap: isTap, at: point)
        case .transform:
            transformEnded()
        case .shape:
            defer { draftShape = nil }
            guard let spec = draftShape, spec.isMeaningful else { return }
            addShapeLayer(spec)
        case .gradient:
            defer { draftGradient = nil }
            if isTap, let blocker = paintingBlocker() {
                errorMessage = blocker
                return
            }
            guard let draft = draftGradient, hypot(draft.end.x - draft.start.x, draft.end.y - draft.start.y) > 2 else {
                return
            }
            applyGradient(from: draft.start, to: draft.end)
        case .crop:
            cropDrag = nil
            quadDrag = nil
            if let line = draftStraighten {
                draftStraighten = nil
                guard hypot(line.end.x - line.start.x, line.end.y - line.start.y) > 4 else { return }
                straighten(by: Composition.straighteningAngle(from: line.start, to: line.end))
            }
        case .fill:
            guard isTap else { return }
            floodFill(at: point)
        case .text:
            guard isTap else { return }
            placeText(at: point)
        case .eyedropper:
            isSamplingColor = false
            if colorSampler != nil {
                colorSampler = nil
                colorSamplerSource = nil
                pendingSamplePoint = nil
            }
        }
    }

    /// A second finger came down, or the system took the touch: nothing the
    /// gesture had started is kept.
    func toolCancelled() {
        touchPickedNeutral = false
        edgeStroke = []
        activeStroke = nil
        predictedStrokePoints = []
        estimatedPointIndices.removeAll()
        isSamplingColor = false
        colorSampler = nil
        colorSamplerSource = nil
        pendingSamplePoint = nil
        dockedEdge = nil
        smudge = nil
        draftSelection = nil
        heldSelectionMode = nil
        cancelSelectionHandleDrag()
        draftShape = nil
        draftGradient = nil
        cropDrag = nil
        draftStraighten = nil
        snapLines = []
        draggedGuide = nil
        cancelFreeTransformDrag()
        if let drag = transformDrag, var draft = transformDraft {
            for handle in drag.handles { draft.points[handle.index] = handle.origin }
            transformDraft = draft
            transformDrag = nil
            updateTransformPreview()
        }
        // Asking to save a copy calls off the touch that made the first
        // edit; that edit stays, to be kept or dropped with the answer.
        let restores = unsaved == nil
        if let origin = moveOrigin, restores {
            update { $0[origin.layerID]?.transform = origin.transform }
        }
        moveOrigin = nil
        if let group = groupMoveOrigin, restores {
            update { composition in
                for (id, transform) in group.layers { composition[id]?.transform = transform }
            }
        }
        groupMoveOrigin = nil
        if vectorDrag != nil, let origin = vectorDragOrigin, restores {
            update { $0[origin.id] = origin }
        }
        if let penOrigin, restores { restorePen(penOrigin) }
        penOrigin = nil
        vectorDrag = nil
        vectorDragOrigin = nil
    }

    private func shape(for kind: SelectionKind, from start: CGPoint, to end: CGPoint) -> Selection.Shape {
        let rect = CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y)
        switch kind {
        case .rectangle: return .rectangle(rect)
        case .ellipse: return .ellipse(rect)
        case .lasso, .magnetic, .magic, .object: return .lasso([start])
        }
    }

    // MARK: - Magnetic select

    /// Works out the picture's edges, unless they are already known for it.
    private func prepareEdgeMap() {
        let composition = composition
        guard edgeMapSource != composition else { return }
        edgeMapSource = composition
        edgeMap = nil
        Task { @MainActor in
            let map = await Task.detached(priority: .userInitiated) { EdgeMap(composition: composition) }.value
            if edgeMapSource == composition { edgeMap = map }
        }
    }

    /// The finger's path laid along the picture's edges.
    private func magneticPoints(_ points: [CGPoint], after previous: CGPoint?) -> [CGPoint] {
        guard let edgeMap else { return points }
        // About a fingertip's reach on screen.
        let radius = max(4, 16 / max(viewport.scale, 0.0001))
        return edgeMap.magnetic(points, after: previous, radius: radius)
    }

    // MARK: - Simple tool actions

    func sampleColor(at point: CGPoint) {
        let composition = read()
        if let sampler = colorSampler, sampler.composition == composition {
            if let sampled = sampler.color(at: point) { color = sampled }
            return
        }
        pendingSamplePoint = point
        guard colorSamplerSource != composition else { return }
        colorSamplerSource = composition
        colorSampler = nil
        Task { @MainActor [weak self] in
            let sampler = await Task.detached(priority: .userInitiated) { ColorSampler(composition) }.value
            guard let self, self.colorSamplerSource == composition else { return }
            self.colorSampler = sampler
            if let pending = self.pendingSamplePoint, let sampled = sampler.color(at: pending) {
                self.color = sampled
            }
            self.pendingSamplePoint = nil
            if !self.isSamplingColor {
                self.colorSampler = nil
                self.colorSamplerSource = nil
            }
        }
    }

    /// Picks the topmost visible layer under the point, the way tapping an
    /// object picks it.
    func selectLayer(at point: CGPoint) {
        let composition = read()
        if let hit = composition.layers.last(where: { $0.isVisible && $0.contains(point) }) {
            activeLayerID = hit.id
        }
    }

    // MARK: - Crop

    private func beginCropDrag(at point: CGPoint) {
        guard let rect = cropRect else { return }
        // Grab an edge from this far away, in canvas pixels.
        let reach = 28 / max(viewport.scale, 0.0001)
        func edge(_ value: CGFloat, _ min: CGFloat, _ max: CGFloat) -> Int {
            if abs(value - min) < reach { return -1 }
            if abs(value - max) < reach { return 1 }
            return 0
        }
        cropDrag = CropDrag(
            horizontal: edge(point.x, rect.minX, rect.maxX), vertical: edge(point.y, rect.minY, rect.maxY),
            start: point, rect: rect
        )
    }

    private func continueCropDrag(to point: CGPoint) {
        guard let drag = cropDrag else { return }
        let canvas = read().canvasRect
        let dx = point.x - drag.start.x
        let dy = point.y - drag.start.y
        var rect = drag.rect
        if drag.horizontal == 0 && drag.vertical == 0 {
            // Inside: the frame moves, kept on the canvas.
            rect.origin.x = min(max(rect.minX + dx, 0), canvas.width - rect.width)
            rect.origin.y = min(max(rect.minY + dy, 0), canvas.height - rect.height)
            cropRect = rect
            return
        }
        var minX = rect.minX, maxX = rect.maxX, minY = rect.minY, maxY = rect.maxY
        let minimum: CGFloat = 16
        if drag.horizontal < 0 { minX = min(max(0, minX + dx), maxX - minimum) }
        if drag.horizontal > 0 { maxX = max(min(canvas.width, maxX + dx), minX + minimum) }
        if drag.vertical < 0 { minY = min(max(0, minY + dy), maxY - minimum) }
        if drag.vertical > 0 { maxY = max(min(canvas.height, maxY + dy), minY + minimum) }
        rect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        if let ratio = cropAspect.ratio(for: canvas.size) {
            rect = Self.fit(rect, to: ratio, anchoredOpposite: drag, in: canvas)
        }
        cropRect = rect
    }

    /// Bends a dragged frame to a fixed shape, keeping the corner or edge
    /// opposite the one being dragged where it was.
    private static func fit(_ rect: CGRect, to ratio: Double, anchoredOpposite drag: CropDrag, in canvas: CGRect) -> CGRect {
        var width = rect.width
        var height = rect.height
        if drag.vertical == 0 || (drag.horizontal != 0 && width / height > ratio) {
            height = width / ratio
        } else {
            width = height * ratio
        }
        let anchorX = drag.horizontal < 0 ? rect.maxX : rect.minX
        let anchorY = drag.vertical < 0 ? rect.maxY : rect.minY
        var result = CGRect(
            x: drag.horizontal < 0 ? anchorX - width : anchorX,
            y: drag.vertical < 0 ? anchorY - height : anchorY,
            width: width, height: height
        )
        if !canvas.contains(result) {
            let clipped = result.intersection(canvas)
            let scale = min(clipped.width / result.width, clipped.height / result.height)
            result.size = CGSize(width: result.width * scale, height: result.height * scale)
            result.origin.x = drag.horizontal < 0 ? anchorX - result.width : anchorX
            result.origin.y = drag.vertical < 0 ? anchorY - result.height : anchorY
        }
        return result
    }

    /// Fits the crop frame to the chosen proportions, centred where it was.
    func constrainCropRect() {
        guard let rect = cropRect else { return }
        let canvas = read().canvasRect
        guard let ratio = cropAspect.ratio(for: canvas.size) else { return }
        var size = rect.size
        if size.width / size.height > ratio {
            size.width = size.height * ratio
        } else {
            size.height = size.width / ratio
        }
        cropRect = CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
            .intersection(canvas)
    }

    func applyCrop() {
        if cropMode == .perspective, let quad = perspectiveQuad {
            applyPerspectiveCrop(quad)
            return
        }
        guard let rect = cropRect?.integral else { return }
        let canvas = read().canvasRect
        guard rect != canvas else { return }
        let before = (read(), selection)
        update { $0.crop(to: rect) }
        selection = selection.map {
            $0.applying(CGAffineTransform(translationX: -rect.minX, y: -rect.minY), canvasSize: rect.size)
        }
        noteCanvasChange(from: before.0, selection: before.1)
        cropRect = read().canvasRect
        cropAspect = .free
        fitCanvas()
    }

    /// Turns the picture and crops off the corners the turn leaves empty.
    func straighten(by angle: Double) {
        guard abs(angle) > 0.0001 else { return }
        let before = (read(), selection)
        update { $0.straighten(by: angle) }
        selection = nil
        noteCanvasChange(from: before.0, selection: before.1)
        cropRect = read().canvasRect
        cropAspect = .free
        cropMode = .frame
        fitCanvas()
    }

    /// Flattens what lies within `quad` square-on, off the main thread.
    func applyPerspectiveCrop(_ quad: [CGPoint]) {
        enqueue(reading: { [weak self] in self?.read() }, { composition -> Composition? in
            var cropped = composition
            cropped.perspectiveCrop(to: quad)
            return cropped.size == composition.size && cropped.layers == composition.layers ? nil : cropped
        }, apply: { [weak self] source, cropped in
            guard let self else { return }
            guard read() == source else {
                // Edited meanwhile: worked out again with those edits in.
                if read().size == source.size { applyPerspectiveCrop(quad) }
                return
            }
            let before = (read(), selection)
            self.write(cropped)
            self.selection = nil
            noteCanvasChange(from: before.0, selection: before.1)
            self.cropMode = .frame
            self.cropRect = cropped.canvasRect
            self.fitCanvas()
        })
    }

    /// Where a perspective crop's corners start: a little in from the
    /// canvas's own.
    static func startingQuad(in canvas: CGRect) -> [CGPoint] {
        let inset = canvas.insetBy(dx: canvas.width * 0.1, dy: canvas.height * 0.1)
        return [
            CGPoint(x: inset.minX, y: inset.minY), CGPoint(x: inset.maxX, y: inset.minY),
            CGPoint(x: inset.maxX, y: inset.maxY), CGPoint(x: inset.minX, y: inset.maxY),
        ]
    }

    func resetCrop() {
        if cropMode == .perspective { perspectiveQuad = Self.startingQuad(in: read().canvasRect) }
        cropAspect = .free
        cropRect = read().canvasRect
    }

    // MARK: - Work off the main thread

    /// Runs `work` off the main thread, after every edit queued before it,
    /// and hands its result to `apply` back on the main thread.
    func enqueue<Result: Sendable>(
        _ work: @escaping @Sendable () -> Result?,
        apply: @escaping @MainActor (Result) -> Void,
        finally: @escaping @MainActor () -> Void = {}
    ) {
        enqueue(reading: { () }, { _ in work() }, apply: { apply($1) }, finally: finally)
    }

    /// The same, with what `work` starts from read once its turn comes, so
    /// queued edits build on each other.
    func enqueue<Input: Sendable, Result: Sendable>(
        reading input: @escaping @MainActor () -> Input?,
        _ work: @escaping @Sendable (Input) -> Result?,
        apply: @escaping @MainActor (Input, Result) -> Void,
        finally: @escaping @MainActor () -> Void = {}
    ) {
        let previous = queue
        runningJobs += 1
        queue = Task { @MainActor in
            await previous?.value
            if let input = input(),
               let result = await Task.detached(priority: .userInitiated, operation: { work(input) }).value {
                apply(input, result)
            }
            finally()
            runningJobs -= 1
        }
    }

    /// Fills `source` with a layer's pixels lined up with the canvas, once
    /// every edit queued before has landed, so paint not yet painted in is
    /// picked up too. Read off the main thread; edits queued after wait.
    private func readPaintSource(_ source: PaintSource, from layerID: Layer.ID) {
        let previous = queue
        queue = Task { @MainActor in
            await previous?.value
            let composition = read()
            guard let layer = composition[layerID] else { return }
            let size = composition.size
            let pixels = await Task.detached(priority: .userInitiated) {
                Bitmap.pixels(of: layer.aligned(in: size).image.cgImage)
            }.value
            source.fill(with: pixels)
        }
    }

    /// Replaces a layer's pixels with ones worked out from it, after making
    /// its pixels line up with the canvas. The layer is read when the work
    /// starts, so queued edits build on each other. Its filters stay.
    func editPixels(
        of layerID: Layer.ID, mask: Bool = false, strokes: [Stroke] = [], finally: @escaping @MainActor () -> Void = {},
        _ edit: @escaping @Sendable (CGImage, CGSize) -> CGImage?
    ) {
        let previous = queue
        runningJobs += 1
        queue = Task { @MainActor in
            await previous?.value
            let composition = read()
            if let layer = composition[layerID] {
                let size = composition.size
                let result = await Task.detached(priority: .userInitiated) { () -> Layer? in
                    let aligned = layer.aligned(in: size)
                    var edited = aligned
                    if mask {
                        guard let target = aligned.mask, let image = edit(target.image.cgImage, size) else { return nil }
                        edited.mask?.image = LayerImage(image)
                    } else if let image = aligned.image.precision?.painting(strokes, width: aligned.image.width, height: aligned.image.height) {
                        edited.image = image
                    } else {
                        guard let image = edit(aligned.image.cgImage, size) else { return nil }
                        edited.image = LayerImage(image)
                    }
                    return edited
                }.value
                if let result { update { Self.land(result, from: layer, in: &$0) } }
            }
            finally()
            runningJobs -= 1
        }
    }

    /// Puts the pixels of `result`, worked out from `layer`, on the layer.
    /// Whatever happened to it meanwhile besides its pixels — a rename, a
    /// new opacity, a move — is kept.
    static func land(_ result: Layer, from layer: Layer, in composition: inout Composition) {
        guard var current = composition[layer.id] else { return }
        if current.transform == layer.transform {
            current.transform = result.transform
        } else if result.transform != layer.transform {
            // Moved while the edit was worked out, from pixels lined up
            // anew: they follow the move.
            current.transform = placement(of: result, carriedFrom: layer, to: current)
        }
        current.image = result.image
        current.text = nil
        current.vector = nil
        // Its pixels are no longer drawn from its contents.
        current.smartObject = nil
        if let mask = result.mask { current.mask?.image = mask.image }
        if let mask = result.filterMask { current.filterMask?.image = mask.image }
        composition[layer.id] = current
    }

    /// Where `edited` — worked out from `original` — goes when the layer has
    /// since been moved, turned or scaled to where `moved` is: carried by
    /// that same change. A skew, which a placement cannot hold, is dropped.
    nonisolated static func placement(of edited: Layer, carriedFrom original: Layer, to moved: Layer) -> LayerTransform {
        let change = original.affineTransform.inverted().concatenating(moved.affineTransform)
        let size = edited.image.size
        // The placement without its last step, moving the centre to the origin.
        let placed = CGAffineTransform(translationX: size.width / 2, y: size.height / 2)
            .concatenating(edited.affineTransform)
            .concatenating(change)
        let scaleX = hypot(placed.a, placed.b)
        guard scaleX > 0 else { return edited.transform }
        return LayerTransform(
            position: CGPoint(x: placed.tx, y: placed.ty), scaleX: scaleX,
            scaleY: (placed.a * placed.d - placed.b * placed.c) / scaleX, rotation: atan2(placed.b, placed.a)
        )
    }

    /// Hides or reveals parts of a layer's mask where `coverage` — drawn on
    /// a canvas-sized image — is opaque. The mask is changed where the layer
    /// sits, however it is moved or turned, so text, vector and smart object
    /// layers stay what they are.
    /// `filters` edits the filter mask instead.
    func editMask(
        of layerID: Layer.ID, hides: Bool, filters: Bool = false, finally: @escaping @MainActor () -> Void = {},
        coverage: @escaping @Sendable (CGSize) -> CGImage?
    ) {
        let target: WritableKeyPath<Layer, LayerMask?> = filters ? \.filterMask : \.mask
        let previous = queue
        runningJobs += 1
        queue = Task { @MainActor in
            await previous?.value
            let composition = read()
            if let layer = composition[layerID], let mask = layer[keyPath: target] {
                let size = composition.size
                let result = await Task.detached(priority: .userInitiated) { () -> LayerImage? in
                    guard let painted = coverage(size) else { return nil }
                    return Painter.apply(coverage: painted, toMask: mask.image, of: layer, hides: hides)
                }.value
                if let result {
                    update { composition in
                        guard var current = composition[layerID], current[keyPath: target] != nil else { return }
                        current[keyPath: target]?.image = result
                        composition[layerID] = current
                    }
                }
            }
            finally()
            runningJobs -= 1
        }
    }

    /// The stroke and, with symmetry on, its mirror images. Only the brush
    /// and eraser paint mirrored.
    func mirrored(_ stroke: Stroke) -> [Stroke] {
        guard stroke.kind.isPaint else { return [stroke] }
        return symmetry.strokes(for: stroke, in: composition.size)
    }

    private func commitMask(_ stroke: Stroke, to layerID: Layer.ID, filters: Bool) {
        let strokes = mirrored(stroke)
        let pending = strokes.map { PendingStroke(layerID: layerID, stroke: $0, isMask: !filters, isFilterMask: filters) }
        pendingStrokes.append(contentsOf: pending)
        let ids = Set(pending.map(\.id))
        // The brush hides and the eraser reveals; mirrored copies alike.
        let hides = stroke.kind == .erase
        if actionDraft.tracks(layerID, root: recordingLayer),
           let pass = RecordedStroke(strokes, canvas: composition.size, target: filters ? .filterMask : .mask, hides: hides) {
            actionDraft.record(pass, on: layerID)
        }
        editMask(of: layerID, hides: hides, filters: filters, finally: { [weak self] in
            self?.strokesLanded(ids)
        }) { size in
            Bitmap.render(size: size) { context in
                for var stroke in strokes {
                    stroke.kind = .paint
                    stroke.settings.color = .white
                    stroke.paint(in: context, canvasSize: size)
                }
            }
        }
    }

    func editGroupMask(
        of groupID: UUID, hides: Bool, finally: @escaping @MainActor () -> Void = {},
        coverage: @escaping @Sendable (CGSize) -> CGImage?
    ) {
        let previous = queue
        runningJobs += 1
        queue = Task { @MainActor in
            await previous?.value
            let composition = read()
            if let group = composition.group(groupID), let mask = group.mask {
                let size = composition.size
                let result = await Task.detached(priority: .userInitiated) { () -> GroupMask? in
                    guard let painted = coverage(size) else { return nil }
                    return Painter.apply(coverage: painted, toMask: mask, canvasSize: size, hides: hides)
                }.value
                if let result {
                    updateGroup(groupID) { group in
                        guard group.mask != nil else { return }
                        group.mask = result
                    }
                }
            }
            finally()
            runningJobs -= 1
        }
    }

    private func commitGroupMask(_ stroke: Stroke, to groupID: UUID) {
        let strokes = mirrored(stroke)
        let pending = strokes.map { PendingStroke(layerID: groupID, stroke: $0, isGroupMask: true) }
        pendingStrokes.append(contentsOf: pending)
        let ids = Set(pending.map(\.id))
        let hides = stroke.kind == .erase
        editGroupMask(of: groupID, hides: hides, finally: { [weak self] in
            self?.strokesLanded(ids)
        }) { size in
            Bitmap.render(size: size) { context in
                for var stroke in strokes {
                    stroke.kind = .paint
                    stroke.settings.color = .white
                    stroke.paint(in: context, canvasSize: size)
                }
            }
        }
    }

    private func commit(_ stroke: Stroke, to layerID: Layer.ID) {
        if actionDraft.tracks(layerID, root: recordingLayer), let pass = RecordedStroke(mirrored(stroke), canvas: composition.size) {
            actionDraft.record(pass, on: layerID)
        }
        if stroke.kind.isPaint, symmetry != .off {
            // Every copy in one edit, so one undo takes the whole stroke.
            let strokes = mirrored(stroke)
            let pending = strokes.map { PendingStroke(layerID: layerID, stroke: $0) }
            pendingStrokes.append(contentsOf: pending)
            let ids = Set(pending.map(\.id))
            editPixels(of: layerID, strokes: strokes, finally: { [weak self] in
                self?.strokesLanded(ids)
            }) { image, _ in
                strokes.reduce(image) { Painter.paint($1, onto: $0) }
            }
            return
        }
        let pending = PendingStroke(layerID: layerID, stroke: stroke)
        pendingStrokes.append(pending)
        // The blurred or tiled layer worked out for showing the stroke, if
        // it is still for these pixels; otherwise it is made again.
        let prepared = retouchEffect
        editPixels(of: layerID, strokes: [stroke], finally: { [weak self] in
            self?.strokesLanded([pending.id])
        }) { image, _ in
            switch stroke.kind {
            case .paint, .erase:
                return Painter.paint(stroke, onto: image)
            case .blur, .mosaic, .motionBlur, .clone, .tone:
                let effect = prepared.flatMap { $0.matches(stroke, source: image) ? $0.image : nil }
                    ?? RetouchEffect.image(stroke.kind, settings: stroke.settings, of: image)
                return Painter.apply(effect, onto: image, through: stroke)
            case .heal:
                return Healer.heal(image, with: stroke)
            }
        }
    }

    private func floodFill(at point: CGPoint) {
        if let blocker = paintingBlocker() {
            errorMessage = blocker
            return
        }
        guard let layerID = activeLayerID else { return }
        let color = color
        let tolerance = fillTolerance
        let selection = selection
        if actionDraft.tracks(layerID, root: recordingLayer) {
            let tile = fillsWithPattern ? currentFillPattern.carryingTile(from: composition.patterns) : nil
            actionDraft.record(.bucket(point, tolerance: tolerance, color, tile), canvas: composition.size, selection: selection, on: layerID)
        }
        if fillsWithPattern {
            let pattern = currentFillPattern
            let swatches = composition.patterns
            editPixels(of: layerID) { image, size in
                Painter.floodFill(image, at: point, with: pattern, swatches: swatches, tolerance: tolerance, clip: selection)
            }
            return
        }
        editPixels(of: layerID) { image, size in
            Painter.floodFill(image, at: point, with: color, tolerance: tolerance, clip: selection)
        }
    }

    private func applyGradient(from start: CGPoint, to end: CGPoint) {
        if editsGroupMask, let groupID = activeGroupID {
            let gradient = PaintGradient.fading(.white, kind: gradientKind)
            let opacity = gradientOpacity
            let selection = selection
            editGroupMask(of: groupID, hides: true) { size in
                Painter.gradient(
                    gradient, from: start, to: end, opacity: opacity, clip: selection,
                    onto: Bitmap.solid(size: size, color: .clear)
                )
            }
            return
        }
        guard let layerID = activeLayerID else { return }
        // On a mask, a gradient fades the layer out from where it starts.
        let onMask = editsAnyMask
        let onFilterMask = editsFilterMask
        let gradient = onMask
            ? PaintGradient.fading(.white, kind: gradientKind)
            : PaintGradient(kind: gradientKind, stops: gradientStopsShown)
        let opacity = gradientOpacity
        let selection = selection
        if actionDraft.tracks(layerID, root: recordingLayer) {
            let target: RecordedStroke.Target = onFilterMask ? .filterMask : onMask ? .mask : .pixels
            actionDraft.record(.gradient(gradient, start, end, opacity: opacity, target: target), canvas: composition.size, selection: selection, on: layerID)
        }
        if onMask {
            editMask(of: layerID, hides: true, filters: onFilterMask) { size in
                Painter.gradient(
                    gradient, from: start, to: end, opacity: opacity, clip: selection,
                    onto: Bitmap.solid(size: size, color: .clear)
                )
            }
            return
        }
        editPixels(of: layerID) { image, size in
            Painter.gradient(gradient, from: start, to: end, opacity: opacity, clip: selection, onto: image)
        }
    }
}

/// The mapping between canvas pixels and the points of the view showing them.
struct CanvasViewport: Equatable {
    var canvasSize: CGSize
    var viewportSize: CGSize
    var insets: EdgeInsets
    var zoom: Double
    var pan: CGSize
    /// Radians clockwise, about the middle of the view.
    var rotation: Double = 0

    /// The scale at which the canvas just fits the clear area.
    var fitScale: Double {
        let width = viewportSize.width - insets.leading - insets.trailing - 32
        let height = viewportSize.height - insets.top - insets.bottom - 32
        guard canvasSize.width > 0, canvasSize.height > 0, width > 0, height > 0 else { return 1 }
        return min(width / canvasSize.width, height / canvasSize.height)
    }

    /// Points per canvas pixel.
    var scale: Double { fitScale * zoom }

    /// The middle of the clear area, where a fitted canvas is centred.
    var restingCenter: CGPoint {
        CGPoint(
            x: insets.leading + (viewportSize.width - insets.leading - insets.trailing) / 2,
            y: insets.top + (viewportSize.height - insets.top - insets.bottom) / 2
        )
    }

    /// Where the canvas sits before the view is turned.
    var canvasFrame: CGRect {
        let size = CGSize(width: canvasSize.width * scale, height: canvasSize.height * scale)
        return CGRect(
            x: restingCenter.x + pan.width - size.width / 2,
            y: restingCenter.y + pan.height - size.height / 2,
            width: size.width, height: size.height
        )
    }

    /// The middle of the view, which the view turns about.
    var center: CGPoint {
        CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2)
    }

    /// Canvas pixels to view points.
    var transform: CGAffineTransform {
        let frame = canvasFrame
        let level = CGAffineTransform(translationX: frame.minX, y: frame.minY).scaledBy(x: scale, y: scale)
        guard rotation != 0 else { return level }
        let center = center
        return level
            .concatenating(CGAffineTransform(translationX: -center.x, y: -center.y))
            .concatenating(CGAffineTransform(rotationAngle: rotation))
            .concatenating(CGAffineTransform(translationX: center.x, y: center.y))
    }

    /// The view before it is turned, on a square wide enough that, turned
    /// about the view's middle, it still covers every corner of the view.
    /// Centred on the view and turned by `rotation`, it shows what this
    /// viewport does.
    var level: CanvasViewport {
        guard rotation != 0 else { return self }
        let side = hypot(viewportSize.width, viewportSize.height).rounded(.up)
        let marginX = (side - viewportSize.width) / 2
        let marginY = (side - viewportSize.height) / 2
        var level = self
        level.rotation = 0
        level.viewportSize = CGSize(width: side, height: side)
        level.insets = EdgeInsets(
            top: insets.top + marginY, leading: insets.leading + marginX,
            bottom: insets.bottom + marginY, trailing: insets.trailing + marginX
        )
        return level
    }

    func screenPoint(_ canvasPoint: CGPoint) -> CGPoint {
        canvasPoint.applying(transform)
    }

    func canvasPoint(_ screenPoint: CGPoint) -> CGPoint {
        screenPoint.applying(transform.inverted())
    }
}
