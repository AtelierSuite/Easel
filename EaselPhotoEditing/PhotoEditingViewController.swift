@preconcurrency import Photos
import Paintbrush
import PhotosUI
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

#if canImport(UIKit)
final class PhotoEditingViewController: UIViewController, PHContentEditingController {
    private let model = PhotoEditingModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: PhotoEditingRoot(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    func canHandle(_ adjustmentData: PHAdjustmentData) -> Bool {
        PhotoEditingSession.canHandle(adjustmentData)
    }

    func startContentEditing(with contentEditingInput: PHContentEditingInput, placeholderImage: UIImage) {
        model.load(contentEditingInput)
    }

    func finishContentEditing(completionHandler: @escaping (PHContentEditingOutput?) -> Void) {
        model.finish(completionHandler: completionHandler)
    }

    var shouldShowCancelConfirmation: Bool {
        model.hasChanges
    }

    func cancelContentEditing() {
        model.cancel()
    }
}
#elseif canImport(AppKit)
final class PhotoEditingViewController: NSViewController, PHContentEditingController {
    private let model = PhotoEditingModel()

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 960, height: 640))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let host = NSHostingController(rootView: PhotoEditingRoot(model: model))
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    func canHandle(_ adjustmentData: PHAdjustmentData) -> Bool {
        PhotoEditingSession.canHandle(adjustmentData)
    }

    func startContentEditing(with contentEditingInput: PHContentEditingInput, placeholderImage: NSImage) {
        model.load(contentEditingInput)
    }

    func finishContentEditing(completionHandler: @escaping (PHContentEditingOutput?) -> Void) {
        model.finish(completionHandler: completionHandler)
    }

    var shouldShowCancelConfirmation: Bool {
        model.hasChanges
    }

    func cancelContentEditing() {
        model.cancel()
    }
}
#endif

@MainActor
@Observable
final class PhotoEditingModel {
    var session: PhotoEditingSession?
    var composition: Composition?
    var loaded: Composition?
    var errorMessage: String?
    var saveError: String?
    private var pendingCompletion: ((PHContentEditingOutput?) -> Void)?

    var hasChanges: Bool { composition != nil && composition != loaded }

    func start(_ session: PhotoEditingSession) {
        self.session = session
        composition = session.composition
        loaded = session.composition
    }

    func load(_ input: PHContentEditingInput) {
        Task { @MainActor in
            do {
                let session = try await PhotoEditingSession.load(input)
                start(session)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func finish(completionHandler: @escaping (PHContentEditingOutput?) -> Void) {
        nonisolated(unsafe) let completionHandler = completionHandler
        Task { @MainActor in
            guard let session, let composition else {
                completionHandler(nil)
                return
            }
            do {
                let output = try await session.output(for: composition)
                guard self.session != nil else {
                    PhotoEditPayload.discard(output.adjustmentData?.data)
                    completionHandler(nil)
                    return
                }
                if let data = output.adjustmentData?.data {
                    PhotoEditPayload.discard(session.previousPayload, onceSaved: data)
                }
                completionHandler(output)
            } catch {
                guard self.session != nil else {
                    completionHandler(nil)
                    return
                }
                pendingCompletion?(nil)
                pendingCompletion = completionHandler
                saveError = error.localizedDescription
            }
        }
    }

    func dismissSaveError() {
        saveError = nil
        let completion = pendingCompletion
        pendingCompletion = nil
        completion?(nil)
    }

    func cancel() {
        dismissSaveError()
        session = nil
    }
}

private struct PhotoEditingRoot: View {
    @Bindable var model: PhotoEditingModel

    var body: some View {
        NavigationStack {
            Group {
                if let composition = Binding($model.composition) {
                    #if os(iOS)
                    EditorView(composition: composition)
                    #else
                    MacPhotoEditorView(composition: composition)
                    #endif
                } else if let message = model.errorMessage {
                    ContentUnavailableView(
                        "Alert.Error.Title", systemImage: "exclamationmark.triangle", description: Text(message)
                    )
                } else {
                    ProgressView()
                        .controlSize(.large)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
        .alert(
            "Alert.Error.Title",
            isPresented: Binding(get: { model.saveError != nil }, set: { if !$0 { model.dismissSaveError() } })
        ) {
            Button("Common.OK", role: .cancel) { model.dismissSaveError() }
        } message: {
            Text(model.saveError ?? "")
        }
    }
}

#if os(macOS)
private struct MacPhotoEditorView: View {
    @Binding var composition: Composition
    @State private var state = EditorState()
    @State private var history = CompositionHistory()
    @State private var undoManager = UndoManager()
    @Namespace private var toolNamespace

    var body: some View {
        HSplitView {
            CanvasView(composition: composition, state: state, history: history)
                .overlay(alignment: .bottom) {
                    ToolOptionsBar(state: state)
                        .padding(.bottom, 12)
                }
                .overlay(alignment: .leading) {
                    ToolPicker(layout: .rail, state: state, namespace: toolNamespace)
                        .padding(.leading, 12)
                }
                .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)

            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Button { history.undo() } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .disabled(!history.canUndo)
                    Button { history.redo() } label: {
                        Image(systemName: "arrow.uturn.forward")
                    }
                    .disabled(!history.canRedo)
                    Spacer()
                    Picker(
                        "",
                        selection: Binding(
                            get: { state.presentedPanel ?? .layers },
                            set: { state.presentedPanel = $0 }
                        )
                    ) {
                        Text("Panel.Layers").tag(EditorPanel.layers)
                        Text("Panel.Adjustments").tag(EditorPanel.adjustments)
                        Text("Panel.Filters").tag(EditorPanel.filters)
                        Text("Panel.Effects").tag(EditorPanel.effects)
                        Text("Panel.History").tag(EditorPanel.history)
                    }
                    .labelsHidden()
                }
                .padding(8)
                Divider()
                EditorPanelContent(panel: state.presentedPanel ?? .layers, state: state, history: history)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(minWidth: 280, idealWidth: 300, maxWidth: 360)
        }
        .onAppear {
            state.attach(to: composition) { composition = $0 }
            state.edited = { [weak state, weak history] in history?.record(from: $0, to: $1, tool: state?.tool) }
            state.selectionEdited = { [weak state, weak history] before, after in
                history?.recordSelection(from: before, to: after) { [weak state] in state?.restoreSelection($0) }
            }
            history.attach(
                to: undoManager,
                read: { [weak state] in state?.read() ?? .blank() },
                write: { [weak state] in state?.write($0) },
                restored: { [weak state] in state?.showRestored($0) }
            )
            state.presentedPanel = .layers
        }
    }
}
#endif
