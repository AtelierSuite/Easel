import Paintbrush
import SwiftUI

/// A change to the whole selection that needs a size: how far to feather,
/// grow or shrink it, how wide a line to stroke it with.
enum SelectionEdit: Identifiable, Hashable, Sendable {
    case modify(SelectionModification)
    case refine
    case stroke

    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .modify(let modification): return modification.label
        case .refine: return "Select.RefineEdge"
        case .stroke: return "Select.Stroke"
        }
    }

    var fieldLabel: LocalizedStringKey {
        self == .stroke ? "Select.Width" : "Select.Radius"
    }
}

extension SelectionMode {
    /// The mode held keys pick, as in desktop editors: Shift adds, Option
    /// takes away, both keep only the overlap. Nil when neither is held.
    init?(modifiers: EventModifiers) {
        switch (modifiers.contains(.shift), modifiers.contains(.option)) {
        case (true, true): self = .intersect
        case (true, false): self = .add
        case (false, true): self = .subtract
        case (false, false): return nil
        }
    }
}

extension EditorState {
    /// Takes a newly made selection in, the way `mode` says: by default a
    /// held modifier key's, or else the selection mode's.
    func select(_ new: Selection, mode: SelectionMode? = nil) {
        let mode = mode ?? heldSelectionMode ?? selectionMode
        guard let current = selection, mode != .replace else {
            selection = new
            return
        }
        let size = composition.size
        replaceSelection { current.combined(with: new, mode: mode, canvasSize: size) }
    }

    /// Works a new selection out off the main thread; nil lets go of it.
    private func replaceSelection(_ work: @escaping @Sendable () -> Selection?) {
        enqueue({ PickedSelection(selection: work()) }, apply: { [weak self] picked in
            self?.selection = picked.selection
        })
    }

    /// A size the edit starts from: a little of the picture.
    func defaultSize(for edit: SelectionEdit) -> Double {
        let longest = max(composition.size.width, composition.size.height)
        switch edit {
        case .stroke: return max(2, (longest / 400).rounded())
        case .refine: return max(4, (longest / 150).rounded())
        case .modify: return max(2, (longest / 200).rounded())
        }
    }

    /// Carries out a selection edit `size` canvas pixels big.
    func perform(_ edit: SelectionEdit, size: Double, feather: Double = 0, contrast: Double = 0, shift: Double = 0, brushes: [[[Double]]] = []) {
        guard let selection else { return }
        let canvasSize = composition.size
        switch edit {
        case .modify(let modification):
            replaceSelection { selection.modified(modification, radius: size, canvasSize: canvasSize) }
        case .refine:
            let snapshot = composition
            replaceSelection {
                let picture = CompositionRenderer.render(snapshot)
                return selection.refined(along: picture, radius: size, feather: feather, contrast: contrast, shift: shift, brushes: brushes)
            }
        case .stroke:
            strokeSelection(width: size)
        }
    }

    /// Paints a line in the brush colour along the selection's edge, onto
    /// the active layer.
    func strokeSelection(width: Double) {
        if let blocker = paintingBlocker(byTool: false) {
            errorMessage = blocker
            return
        }
        guard let selection, let layerID = activeLayerID else { return }
        let color = color
        if actionDraft.tracks(layerID, root: recordingLayer) { actionDraft.record(.border(color, width), canvas: composition.size, selection: selection, on: layerID) }
        editPixels(of: layerID) { image, size in
            let band = selection.edgeBand(width: width, canvasSize: size)
            guard let line = SelectionMask(bytes: band, width: image.width, height: image.height) else { return nil }
            return Painter.fill(Selection(shape: .mask(line)), with: color, onto: image)
        }
    }
}

/// A selection worked out off the main thread, or nothing left selected.
private struct PickedSelection: Sendable {
    var selection: Selection?
}

extension View {
    /// Asks for the size of a pending selection edit, then carries it out.
    func selectionEditAlert(_ state: EditorState) -> some View {
        modifier(SelectionEditAlert(state: state))
    }
}

private struct SelectionEditAlert: ViewModifier {
    @Bindable var state: EditorState
    @State private var text = ""
    @State private var shown: SelectionEdit?

    func body(content: Content) -> some View {
        content
            .onChange(of: state.pendingSelectionEdit) { _, edit in
                guard let edit else { return }
                if case .refine = edit {
                    state.pendingSelectionEdit = nil
                    state.beginSelectionEditDraft(.feather, refining: true)
                    return
                }
                if case .modify(let modification) = edit {
                    // Tried on a slider over the canvas, to see it as it changes.
                    state.pendingSelectionEdit = nil
                    state.beginSelectionEditDraft(modification)
                    return
                }
                text = "\(Int(state.defaultSize(for: edit)))"
                shown = edit
            }
            .alert(
                shown?.title ?? "",
                isPresented: Binding(get: { shown != nil }, set: { if !$0 { close() } })
            ) {
                TextField(shown?.fieldLabel ?? "", text: $text)
                    .numberKeyboard(.decimal)
                Button("Common.Cancel", role: .cancel) { close() }
                Button("Common.OK") {
                    if let shown, let size = Double(text.replacingOccurrences(of: ",", with: ".")), size > 0 {
                        state.perform(shown, size: size)
                    }
                    close()
                }
            } message: {
                Text(shown?.fieldLabel ?? "")
            }
    }

    private func close() {
        shown = nil
        state.pendingSelectionEdit = nil
    }
}
