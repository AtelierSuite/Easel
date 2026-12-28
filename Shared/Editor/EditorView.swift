import Paintbrush
import SwiftUI
import UniformTypeIdentifiers

#if os(iOS)
/// The editor: the canvas, the tools over it, and the panels beside it.
///
/// On iPhone the tools are a carousel along the bottom, with the settings
/// of the tool in hand just above it, and panels rise as sheets. On iPad the
/// tools are a rail down the side and panels live in an inspector.
///
/// Hosts — a document window, a photo opened from the library, the Photos
/// editing extension — supply the picture and add their own toolbar items.
/// A host's own action, such as sharing, goes in `actions`, grouped with the
/// "…" menu. A host whose file is never edited in place supplies
/// `copyBeforeEditing`, and the person is asked to save a copy at their
/// first edit.
struct EditorView<Actions: View>: View {
    @Binding var composition: Composition
    private let documentURL: URL?
    private let copyBeforeEditing: CopyBeforeEditing?
    private let onExportWithPresets: (() -> Void)?
    private let actions: Actions
    @State private var state = EditorState()
    @State private var history = CompositionHistory()
    @SceneStorage("editorViewState") private var sceneViewStateData: Data?
    @State private var hasRestoredViewState = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.displayScale) private var displayScale
    @Namespace private var panelTransition
    /// The height of the panel sheet on iPhone. Set afresh for each panel:
    /// one panel opening from another would otherwise keep its height.
    @State private var panelDetent: PresentationDetent = .medium
    @State private var bottomToolbarInset: CGFloat = 0
    @State private var isShowingUnsupportedFeatures = false
    @AppStorage("drawWithApplePencilOnly") private var drawWithApplePencilOnly = false

    init(
        composition: Binding<Composition>, documentURL: URL? = nil, copyBeforeEditing: CopyBeforeEditing? = nil,
        onExportWithPresets: (() -> Void)? = nil,
        @ViewBuilder actions: () -> Actions
    ) {
        _composition = composition
        self.documentURL = documentURL
        self.copyBeforeEditing = copyBeforeEditing
        self.onExportWithPresets = onExportWithPresets
        self.actions = actions()
    }

    private var isCompact: Bool { horizontalSizeClass != .regular }

    var body: some View {
        // While comparing, the picture as it was opened, untouchable.
        CanvasView(
            composition: state.isComparing ? history.original ?? state.composition : state.composition,
            state: state, history: history
        )
        .allowsHitTesting(!state.isComparing)
            .background(Color.workspace.ignoresSafeArea())
            .background { KeyboardCommands(state: state, onExportWithPresets: onExportWithPresets) }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isCompact {
                    VStack(spacing: 8) {
                        LinkedFilesBanner(state: state)
                        HStack(spacing: 0) {
                            ToolOptionsBar(state: state)
                            layersButton
                                .padding(.trailing, 12)
                        }
                        ToolPicker(layout: .carousel, state: state, namespace: panelTransition)
                    }
                    .canvasStatus(state)
                    .padding(.bottom, 8 + bottomToolbarInset)
                } else {
                    VStack(spacing: 8) {
                        LinkedFilesBanner(state: state)
                        ToolOptionsBar(state: state)
                    }
                    .canvasStatus(state)
                    .padding(.leading, 72)
                    .padding(.bottom, 12 + bottomToolbarInset)
                }
            }
            .background {
                EditorBottomSafeAreaReader { bottomToolbarInset = $0 }
            }
            .overlay(alignment: .leading) {
                if !isCompact {
                    ToolPicker(layout: .rail, state: state, namespace: panelTransition)
                        .padding(.leading, 12)
                }
            }
            .onChange(of: isCompact, initial: true) { _, _ in updateInsets() }
            .onChange(of: state.presentedPanel) { _, panel in
                panelDetent = panel?.keepsCanvasVisible == false ? .large : .medium
                updateInsets()
                if hasRestoredViewState, !isCompact, panel != nil { state.isInspectorPresented = true }
            }
            .animation(.snappy(duration: 0.3), value: state.canvasInsets)
            .animation(.snappy(duration: 0.3), value: state.missingLinkNames + state.missingMapNames)
            .modifier(InspectorPresentation(isEnabled: !isCompact, isPresented: $state.isInspectorPresented) {
                let panel = state.presentedPanel ?? .layers
                InspectorNavigation(
                    content: EditorPanelContent(panel: panel, state: state, history: history)
                        .navigationTitle(panel.title)
                        .navigationBarTitleDisplayMode(.inline)
                        .environment(\.panelPlacement, .inspector)
                )
                .id(panel)
                .ignoresSafeArea()
                .inspectorColumnWidth(min: 300, ideal: 340, max: 420)
            })
            .sheet(item: Binding(
                get: { isCompact ? state.presentedPanel : nil },
                set: { state.presentedPanel = $0 }
            )) { panel in
                NavigationStack {
                    EditorPanelContent(panel: panel, state: state, history: history)
                        .navigationTitle(panel.title)
                        .navigationBarTitleDisplayMode(.inline)
                        .navigationBarBackButtonHidden()
                }
                .navigationTransition(.zoom(sourceID: panel, in: panelTransition))
                .presentationDetents(panel.keepsCanvasVisible ? [.medium, .large] : [.large], selection: $panelDetent)
                // Undimmed, so the picture the panel is changing can be seen.
                .presentationBackgroundInteraction(panel.keepsCanvasVisible ? .enabled(upThrough: .medium) : .disabled)
                .presentationDragIndicator(.visible)
                .presentationContentInteraction(.scrolls)
                .presentationBackground(.regularMaterial)
                // A sheet covers the editor, so what goes wrong in a panel
                // is told from the panel.
                .errorAlert(state, isActive: true)
                .copyBeforeEditingAlert(state, isActive: true)
            }
            .toolbar { editingToolbar }
            .sheet(isPresented: $isShowingUnsupportedFeatures) {
                UnsupportedFeatureNotice(losses: composition.writeBackLosses)
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.visible)
                    .presentationContentInteraction(.scrolls)
            }
            .importsPictures(into: state)
            .onPencilDoubleTap { _ in
                state.performPencilAction(EditorState.PencilAction(UIPencilInteraction.preferredTapAction))
            }
            .onPencilSqueeze { phase in
                guard case .ended = phase else { return }
                state.performPencilAction(EditorState.PencilAction(UIPencilInteraction.preferredSqueezeAction))
            }
            .sensoryFeedback(.selection, trigger: state.tool)
            .errorAlert(state, isActive: !isCompact || state.presentedPanel == nil)
            .copyBeforeEditingAlert(state, isActive: !isCompact || state.presentedPanel == nil)
            .selectionEditAlert(state)
            .fullScreenCover(item: $state.editingSmartObject) { editing in
                SmartObjectEditor(state: state, layerID: editing.layerID)
            }
            .onAppear(perform: attach)
            .onDisappear(perform: persistViewState)
            .onChange(of: currentViewState) { _, _ in
                if hasRestoredViewState { persistViewState() }
            }
            .onChange(of: composition) { _, new in state.sync(new) }
            #if DEBUG
            .modifier(ScreenshotFocus(state: state))
            #endif
    }

    private func attach() {
        let binding = $composition
        state.attach(to: composition) { binding.wrappedValue = $0 }
        state.copyBeforeEditing = copyBeforeEditing
        let state = state
        let history = history
        state.edited = { [weak state, weak history] in history?.record(from: $0, to: $1, tool: state?.tool) }
        state.selectionEdited = { [weak state, weak history] before, after in
            history?.recordSelection(from: before, to: after) { [weak state] in state?.restoreSelection($0) }
        }
        // Always the editor's own undo manager; see `CompositionHistory`.
        history.attach(
            to: nil,
            read: { [weak state] in state?.read() ?? .blank() },
            write: { [weak state] in state?.write($0) },
            restored: { [weak state] in state?.showRestored($0) }
        )
        if !hasRestoredViewState {
            #if DEBUG && ATELIER_SCREENSHOTS && targetEnvironment(simulator)
            let scene = UserDefaults.standard.string(forKey: "ScreenshotScreen")
            if let swatch = composition.swatches.first { state.color = swatch }
            state.isInspectorPresented = ["layers", "filters", "effects", "adjustments", "size"].contains(scene ?? "")
            switch scene {
            case "layers":
                state.presentedPanel = .layers
            case "filters":
                state.activeLayerID = composition.layers.first { ["Sky", "空"].contains($0.name) }?.id
                state.presentedPanel = .filters
            case "design":
                state.tool = .nodes
            case "effects":
                state.activeLayerID = composition.layers.first { ["Summer Festival", "夏まつり"].contains($0.name) }?.id
                state.presentedPanel = .effects
            case "adjustments":
                state.activeLayerID = composition.layers.first { ["Petals", "花びら"].contains($0.name) }?.id
                state.presentedPanel = .adjustments
            case "size":
                state.presentedPanel = .imageSize
            default:
                break
            }
            #else
            let restored = documentURL.flatMap { DocumentViewStateStore.load(for: $0) }
                ?? sceneViewStateData.flatMap { try? JSONDecoder().decode(DocumentViewState.self, from: $0) }
            restored?.apply(to: state)
            #endif
            hasRestoredViewState = true
        }
    }

    private var currentViewState: DocumentViewState {
        DocumentViewState(from: state)
    }

    private func persistViewState() {
        let snapshot = currentViewState
        if let data = try? JSONEncoder().encode(snapshot) {
            sceneViewStateData = data
        }
        if let documentURL {
            DocumentViewStateStore.save(snapshot, for: documentURL)
        }
    }

    /// Room kept clear for the bars over the canvas, so a fitted picture is
    /// never under them; on iPhone, a half-height panel takes the bottom half.
    private func updateInsets() {
        if isCompact {
            let panelIsUp = state.presentedPanel?.keepsCanvasVisible == true
            let bottom = panelIsUp ? state.viewportSize.height * 0.5 : 0
            state.canvasInsets = EdgeInsets(top: 8, leading: 0, bottom: bottom, trailing: 0)
        } else {
            state.canvasInsets = EdgeInsets(top: 8, leading: 72, bottom: 0, trailing: 0)
        }
    }

    // MARK: - Pieces

    private var layersButton: some View {
        GlassEffectContainer {
            GlassGroup {
                GlassIconButton(
                    symbol: EditorPanel.layers.symbolName, label: EditorPanel.layers.title,
                    isOn: state.presentedPanel == .layers
                ) {
                    state.presentedPanel = .layers
                }
            }
        }
        .matchedTransitionSource(id: EditorPanel.layers, in: panelTransition)
        .accessibilityIdentifier("panel.layers")
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var editingToolbar: some ToolbarContent {
        // On iPad the clipboard sits out in the bar, ahead of Undo and Redo;
        // on iPhone there is no room, and it is in the "…" menu instead.
        if !isCompact {
            ToolbarItemGroup(placement: .topBarTrailing) { clipboardButtons }
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
        }
        // Pinned to the trailing edge: as primary actions the bar would fold
        // Redo into the "…" menu once it ran short of room.
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button("Toolbar.Undo", systemImage: "arrow.uturn.backward") { history.undo() }
                .disabled(!history.canUndo)
                .keyboardShortcut("z", modifiers: .command)
                .accessibilityIdentifier("undo")
            Button("Toolbar.Redo", systemImage: "arrow.uturn.forward") { history.redo() }
                .disabled(!history.canRedo)
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .accessibilityIdentifier("redo")
        }
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        // On iPhone the bar has no room for the host's action beside the
        // menu, and would fold both into a menu of its own; inside the "…"
        // menu, the action is one tap away instead of two.
        if isCompact {
            ToolbarItem(placement: .topBarTrailing) {
                moreMenu {
                    Section { actions }
                    Section { clipboardButtons }
                }
            }
        } else {
            ToolbarItemGroup(placement: .topBarTrailing) {
                actions
                moreMenu()
            }
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
            ToolbarItem(placement: .topBarTrailing) {
                Button("Toolbar.Inspector", systemImage: "sidebar.trailing") {
                    state.isInspectorPresented.toggle()
                }
                .accessibilityIdentifier("toggleInspector")
            }
        }
    }

    /// A menu of its own rather than secondary actions, which iPad would
    /// spread across the bar. The layer actions live with the layers, in
    /// their panel.
    private func moreMenu(@ViewBuilder leading: () -> some View = { EmptyView() }) -> some View {
        Menu {
            leading()
            Section {
                Button("Panel.History.Title", systemImage: EditorPanel.history.symbolName) {
                    state.presentedPanel = .history
                }
            }
            Section {
                Button("Canvas.ImageSize", systemImage: EditorPanel.imageSize.symbolName) {
                    state.presentedPanel = .imageSize
                }
                Button("Canvas.RotateLeft", systemImage: "rotate.left") { state.rotateCanvas(clockwise: false) }
                Button("Canvas.RotateRight", systemImage: "rotate.right") { state.rotateCanvas(clockwise: true) }
                Button("Canvas.FlipHorizontal", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right") {
                    state.flipCanvas(horizontal: true)
                }
                Button("Canvas.FlipVertical", systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down") {
                    state.flipCanvas(horizontal: false)
                }
            }
            Section {
                Button("Select.All", systemImage: "selection.pin.in.out") { state.selectAll() }
                Button("Select.Deselect", systemImage: "xmark.square") { state.deselect() }
                    .disabled(state.selection == nil)
                Button("Select.Invert", systemImage: "square.on.square.intersection.dashed") { state.invertSelection() }
                    .disabled(state.selection == nil)
            }
            Section {
                Button("Canvas.FitToScreen", systemImage: "arrow.down.right.and.arrow.up.left") {
                    withAnimation(.snappy) { state.fitCanvas() }
                }
                Button("Canvas.ActualSize", systemImage: "1.magnifyingglass") {
                    withAnimation(.snappy) { state.zoomToActualSize(displayScale: displayScale) }
                }
                Toggle(
                    "Canvas.RotateWithGestures", systemImage: "arrow.trianglehead.2.clockwise.rotate.90",
                    isOn: Binding(
                        get: { state.rotatesWithGestures },
                        set: { isOn in withAnimation(.snappy) { state.rotatesWithGestures = isOn } }
                    )
                )
                Toggle("Canvas.DrawWithApplePencilOnly", systemImage: "pencil.tip", isOn: $drawWithApplePencilOnly)
            }
            Section {
                Toggle("Canvas.ShowRulers", systemImage: "ruler", isOn: $state.showsRulers)
                Button("Canvas.ClearGuides", systemImage: "xmark.square.fill") { state.clearGuides() }
                    .disabled(composition.guides.isEmpty)
            }
            Section {
                if Bundle.main.bundleURL.pathExtension != "appex", UIPrintInteractionController.isPrintingAvailable {
                    Button("Toolbar.Print", systemImage: "printer") {
                        printComposition()
                    }
                    .keyboardShortcut("p", modifiers: .command)
                    .accessibilityIdentifier("print")
                }
                if !composition.writeBackLosses.isEmpty {
                    Button("Toolbar.UnsupportedFeatures", systemImage: "exclamationmark.triangle") {
                        isShowingUnsupportedFeatures = true
                    }
                    .accessibilityIdentifier("unsupportedFeatures")
                }
                // An extension cannot open a link, so the Photos one leaves it out.
                if Bundle.main.bundleURL.pathExtension != "appex" {
                    Link(destination: URL(string: "https://github.com/AtelierSuite/Easel")!) {
                        Label("Toolbar.SourceCode", systemImage: "chevron.left.forwardslash.chevron.right")
                    }
                }
            }
        } label: {
            Label("Toolbar.More", systemImage: "ellipsis")
        }
        .accessibilityIdentifier("more")
    }

    @ViewBuilder
    private var clipboardButtons: some View {
        Button("Edit.Cut", systemImage: "scissors") { state.cutToClipboard() }
            .disabled(state.selection == nil)
        Button("Edit.Copy", systemImage: "doc.on.doc") { state.copyToClipboard() }
            .disabled(state.activeLayer == nil)
        Button("Edit.Paste", systemImage: "doc.on.clipboard") { state.pasteFromClipboard() }
    }

    private func printComposition() {
        let snapshot = state.composition
        Task {
            let rendered = await Task.detached(priority: .userInitiated) {
                CompositionRenderer.render(snapshot)
            }.value
            let controller = UIPrintInteractionController.shared
            let info = UIPrintInfo(dictionary: nil)
            info.outputType = .photo
            info.jobName = String(localized: "Export.DefaultName")
            controller.printInfo = info
            controller.printingItem = UIImage(cgImage: rendered)
            controller.present(animated: true)
        }
    }
}

extension EditorState.PencilAction {
    init(_ preferred: UIPencilPreferredAction) {
        switch preferred {
        case .ignore, .runSystemShortcut: self = .ignore
        case .switchEraser: self = .switchEraser
        case .switchPrevious: self = .switchPrevious
        case .showColorPalette: self = .showColorPalette
        case .showInkAttributes: self = .showInkAttributes
        case .showContextualPalette: self = .showContextualPalette
        @unknown default: self = .ignore
        }
    }
}

extension EditorView where Actions == EmptyView {
    init(composition: Binding<Composition>) {
        self.init(composition: composition) { EmptyView() }
    }
}

#if DEBUG
/// For the App Store screenshots: launched with `-ScreenshotFocus "zoom x y"`,
/// x and y as fractions of the canvas, the editor frames that point at that
/// zoom, and again whenever the view changes, such as when a panel comes up.
private struct ScreenshotFocus: ViewModifier {
    let state: EditorState

    private static let focus: (zoom: Double, x: Double, y: Double)? = {
        let parts = UserDefaults.standard.string(forKey: "ScreenshotFocus")?.split(separator: " ").compactMap { Double($0) }
        guard let parts, parts.count == 3 else { return nil }
        return (parts[0], parts[1], parts[2])
    }()

    func body(content: Content) -> some View {
        if let focus = Self.focus {
            content.onChange(of: state.viewport, initial: true) {
                let size = state.viewport.canvasSize
                state.focus(on: CGPoint(x: focus.x * size.width, y: focus.y * size.height), zoom: focus.zoom)
            }
        } else {
            content
        }
    }
}
#endif

/// A navigation bar for the inspector alone: a `NavigationStack` there takes
/// the document's toolbar away.
private struct InspectorNavigation<Content: View>: UIViewControllerRepresentable {
    let content: Content

    func makeUIViewController(context: Context) -> UINavigationController {
        let host = UIHostingController(rootView: content)
        host.view.backgroundColor = .clear
        let navigation = UINavigationController(rootViewController: host)
        navigation.view.backgroundColor = .clear
        return navigation
    }

    func updateUIViewController(_ navigation: UINavigationController, context: Context) {
        (navigation.viewControllers.first as? UIHostingController<Content>)?.rootView = content
    }
}

/// The inspector beside the canvas, only where there is room for one. On
/// iPhone the panels are sheets, and an inspector there — even a closed one —
/// would compete with them for the window.
private struct InspectorPresentation<Inspector: View>: ViewModifier {
    let isEnabled: Bool
    @Binding var isPresented: Bool
    @ViewBuilder var inspector: Inspector

    func body(content: Content) -> some View {
        if isEnabled {
            content.inspector(isPresented: $isPresented) { inspector }
        } else {
            content
        }
    }
}

/// The document host can extend past the window's bottom safe area even
/// when SwiftUI reports a smaller inset. Measure that overlap in the
/// editor's own window, including when embedded in the Photos extension.
private struct EditorBottomSafeAreaReader: UIViewRepresentable {
    let insetChanged: (CGFloat) -> Void

    func makeUIView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.insetChanged = insetChanged
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: ObserverView, context: Context) {
        view.insetChanged = insetChanged
        view.setNeedsLayout()
    }

    final class ObserverView: UIView {
        var insetChanged: ((CGFloat) -> Void)?
        private var lastInset: CGFloat?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            setNeedsLayout()
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            setNeedsLayout()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let window else { return }
            let frameInWindow = convert(bounds, to: window)
            let safeBottom = window.bounds.maxY - window.safeAreaInsets.bottom
            let inset = max(0, frameInWindow.maxY - safeBottom)
            guard lastInset != inset else { return }
            lastInset = inset
            let insetChanged = insetChanged
            DispatchQueue.main.async { insetChanged?(inset) }
        }
    }
}
#endif
