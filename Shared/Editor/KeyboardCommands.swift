import Paintbrush
import SwiftUI

extension EditorState {
    // MARK: - Clipboard

    /// Puts the selection, or the whole active layer, on the clipboard.
    func copyToClipboard() {
        guard let layer = activeLayer else { return }
        let size = read().size
        let selection = selection
        enqueue({ () -> (data: Data, placement: ImageImport.Placement?)? in
            if selection == nil, let visible = layer.visiblePixels(in: size) {
                guard let data = try? ImageCodec.encode(visible.image, as: .png) else { return nil }
                return (data, .init(center: CGPoint(x: visible.frame.midX, y: visible.frame.midY), canvasSize: size))
            }
            let image = Self.copiedImage(from: layer, size: size, selection: selection)
            return (try? ImageCodec.encode(image, as: .png)).map { ($0, nil) }
        }, apply: { copied in
            ImageImport.copyToPasteboard(copied.data, placement: copied.placement)
        })
    }

    /// Copies the selection and clears it from the layer.
    func cutToClipboard() {
        guard selection != nil else { return }
        copyToClipboard()
        clearSelection()
    }

    /// Adds the picture on the clipboard as a layer of its own: a layer
    /// copied from a canvas of the same size goes back where it was.
    func pasteFromClipboard() {
        #if os(macOS)
        // Finder puts a file's icon on the clipboard beside the file.
        if let urls = ImageImport.pasteboardFiles() {
            let pictures = urls.filter(ImageImport.isPicture)
            guard !pictures.isEmpty else {
                errorMessage = String(localized: "Error.NothingToPaste")
                return
            }
            Task {
                let loaded = await ImageImport.loadLayers(pictures)
                addSourceLayers(loaded.images)
                if loaded.failed { errorMessage = String(localized: "Error.ImportFailed") }
            }
            return
        }
        #endif
        guard let payload = ImageImport.pasteboardPayload() else {
            errorMessage = String(localized: "Error.NothingToPaste")
            return
        }
        let placement = ImageImport.pasteboardPlacement()
        enqueue({ PasteResult(item: ImageImport.decodePasteboard(payload)) }, apply: { [weak self] result in
            guard let self else { return }
            if let item = result.item {
                addImageLayers([item], at: placement?.canvasSize == read().size ? placement?.center : nil)
            } else {
                errorMessage = String(localized: "Error.NothingToPaste")
            }
        })
    }

    // MARK: - Keys

    /// Moves the active layer, or the group picked, by whole canvas pixels.
    func nudge(dx: Double, dy: Double) {
        if let groupID = activeGroupID, let group = composition.group(groupID), !group.isLocked {
            let members = composition.layers(in: groupID).filter { !composition.isLocked($0) }.map(\.id)
            update { composition in
                for id in members {
                    composition[id]?.transform.position.x += dx
                    composition[id]?.transform.position.y += dy
                }
            }
            return
        }
        guard let layer = activeLayer, !composition.isLocked(layer) else { return }
        updateTransform { transform in
            transform.position.x += dx
            transform.position.y += dy
        }
    }

    /// Steps the brush in hand larger or smaller, as [ and ] do on the
    /// desktop: by even steps along the size slider.
    func stepBrushSize(larger: Bool) {
        let position = BrushSizeScale.position(for: currentBrush.size) + (larger ? 0.03 : -0.03)
        currentBrush.size = max(BrushSettings.sizeRange.lowerBound, BrushSizeScale.size(at: min(max(position, 0), 1)))
        flashBrushSizePreview()
    }

    /// Feathers the brush in hand's edge more or less, as Shift with the
    /// brackets does on the desktop: by quarters, from hard to soft.
    func stepBrushSoftness(softer: Bool) {
        let quarters = (currentBrush.softness * 4).rounded() + (softer ? 1 : -1)
        currentBrush.softness = min(max(quarters, 0), 4) / 4
    }

    /// Sets the opacity a number key stands for, 1 for 10% up to 0 for all
    /// of it, as on the desktop: the brush's while one is in hand, and
    /// otherwise the active layer's.
    func setOpacity(fromDigit digit: Int) {
        let opacity = digit == 0 ? 1 : Double(digit) / 10
        if tool.usesStrokes || tool == .liquify {
            currentBrush.opacity = opacity
        } else if activeLayer != nil {
            updateActiveLayer { $0.opacity = opacity }
        }
    }

    func toggleActiveLayerVisibility() {
        if let groupID = activeGroupID, composition.group(groupID) != nil {
            updateGroup(groupID) { $0.isVisible.toggle() }
            return
        }
        if let layer = activeLayer { setVisibility(!layer.isVisible, of: layer.id) }
    }

    func toggleActiveLayerLock() {
        if let groupID = activeGroupID, composition.group(groupID) != nil {
            updateGroup(groupID) { $0.isLocked.toggle() }
            return
        }
        if let layer = activeLayer { setLocked(!layer.isLocked, of: layer.id) }
    }

    func ungroupActive() {
        if let groupID = activeGroupID ?? activeLayer?.groupID {
            ungroup(groupID)
        }
    }

    /// Picks the layer above or below the active one in the stack.
    func selectLayer(above: Bool) {
        let layers = composition.layers
        guard let id = activeLayerID, let index = layers.firstIndex(where: { $0.id == id }) else {
            activeLayerID = above ? layers.last?.id : layers.first?.id
            return
        }
        let next = index + (above ? 1 : -1)
        if layers.indices.contains(next) { activeLayerID = layers[next].id }
    }

    /// Zooms around the middle of the canvas's room.
    func zoomStep(larger: Bool) {
        let center = CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2)
        zoom(by: larger ? 1.25 : 0.8, around: center)
    }

    /// Zooms about the middle of the view until a pixel of the picture
    /// takes up `percent` percent of a pixel on screen.
    func zoom(toPercent percent: Double, displayScale: Double) {
        let current = viewport.scale
        guard current > 0, displayScale > 0 else { return }
        let center = CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2)
        zoom(by: percent / 100 / displayScale / current, around: center)
    }

    /// How large the picture shows, as a percentage of its pixels.
    func zoomPercent(displayScale: Double) -> Int {
        Int((viewport.scale * displayScale * 100).rounded())
    }
}

private struct PasteResult: @unchecked Sendable {
    var item: ImageImport.Item?
}

/// The editor's keys: nudging with the arrows, brush size with the
/// brackets and softness with Shift and them, opacity with the numbers,
/// zoom, and the commands whose buttons are in the "…" menu or
/// the layers panel, where a shortcut only answers while the menu is open.
/// Plain keys, and the clipboard's, stand down while text is being typed,
/// when they are the text's.
struct KeyboardCommands: View {
    @Bindable var state: EditorState
    var onExportWithPresets: (() -> Void)?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let typing = state.presentedPanel == .text
        ZStack {
            if !typing {
                key(.leftArrow) { state.nudge(dx: -1, dy: 0) }
                key(.rightArrow) { state.nudge(dx: 1, dy: 0) }
                key(.upArrow) { state.nudge(dx: 0, dy: -1) }
                key(.downArrow) { state.nudge(dx: 0, dy: 1) }
                key(.leftArrow, .shift) { state.nudge(dx: -10, dy: 0) }
                key(.rightArrow, .shift) { state.nudge(dx: 10, dy: 0) }
                key(.upArrow, .shift) { state.nudge(dx: 0, dy: -10) }
                key(.downArrow, .shift) { state.nudge(dx: 0, dy: 10) }
                key("[") { state.stepBrushSize(larger: false) }
                key("]") { state.stepBrushSize(larger: true) }
                key("[", .shift) { state.stepBrushSoftness(softer: true) }
                key("]", .shift) { state.stepBrushSoftness(softer: false) }
                ForEach(0..<10) { digit in
                    key(KeyEquivalent(Character(String(digit)))) { state.setOpacity(fromDigit: digit) }
                }
                key(.delete) { state.clearSelection() }
                key(.deleteForward) { state.clearSelection() }
                key(.delete, .option) { state.fillSelection() }
                key("x", .command) { state.cutToClipboard() }
                key("c", .command) { state.copyToClipboard() }
                key("v", .command) { state.pasteFromClipboard() }
                key("a", .command) { state.selectAll() }
            }
            key("d", .command) { state.deselect() }
            key("i", [.command, .shift]) { state.invertSelection() }
            key("i", [.command, .control]) { state.presentedPanel = .imageSize }
            key("i", [.command, .option]) { state.isImportingFiles = true }
            if let onExportWithPresets {
                key("e", [.command, .shift], action: onExportWithPresets)
            }
            key("0", .command) { withAnimation(.snappy) { state.fitCanvas() } }
            key("1", .command) {
                withAnimation(.snappy) { state.zoomToActualSize(displayScale: displayScale) }
            }
            key("r", .command) { state.showsRulers.toggle() }
            key("=", .command) { state.zoomStep(larger: true) }
            key("+", .command) { state.zoomStep(larger: true) }
            key("-", .command) { state.zoomStep(larger: false) }
            key("n", [.command, .shift]) { state.addEmptyLayer() }
            key("j", .command) {
                state.duplicateActiveLayer()
            }
            key("e", .command) {
                state.mergeActiveLayerDown()
            }
            key("g", .command) { state.groupActiveLayer() }
            key("g", [.command, .shift]) { state.ungroupActive() }
            key("]", .command) {
                if let id = state.activeLayerID { state.moveLayer(id, by: 1) }
            }
            key("[", .command) {
                if let id = state.activeLayerID { state.moveLayer(id, by: -1) }
            }
            key("]", .option) { state.selectLayer(above: true) }
            key("[", .option) { state.selectLayer(above: false) }
            key(",", .command) { state.toggleActiveLayerVisibility() }
            key("/", .command) { state.toggleActiveLayerLock() }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func key(_ key: KeyEquivalent, _ modifiers: EventModifiers = [], action: @escaping () -> Void) -> some View {
        Button(action: action) { EmptyView() }
            .keyboardShortcut(key, modifiers: modifiers)
    }
}
