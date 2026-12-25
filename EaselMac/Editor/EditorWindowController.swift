import AppKit
import Paintbrush
import SwiftUI
import UniformTypeIdentifiers

/// A document's window: the editor, and the toolbar and File menu commands
/// that belong to the document: sharing, exporting, keeping layers.
@MainActor
final class EditorWindowController: NSWindowController, NSWindowDelegate {
    let session: EditorSession
    private let editor: EditorViewController
    private var smartObjectSheet: SmartObjectSheetController?
    private weak var zoomItem: NSMenuToolbarItem?
    private var lastSavedViewState: DocumentViewState?

    private var imageDocument: ImageDocument? { document as? ImageDocument }

    init(document: ImageDocument) {
        let session = EditorSession(composition: document.composition) { [weak document] in
            document?.publish($0)
        }
        if let url = document.fileURL, let saved = DocumentViewStateStore.load(for: url) {
            saved.apply(to: session.state)
        }
        self.session = session
        let editor = EditorViewController(session: session) { [weak document] in
            document?.displayName ?? String(localized: "Export.DefaultName")
        }
        self.editor = editor

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.minSize = NSSize(width: 820, height: 560)
        window.contentViewController = editor
        // The editor's views would size the window to their smallest.
        window.setContentSize(NSSize(width: 1280, height: 820))
        window.center()
        window.titlebarSeparatorStyle = .automatic
        window.toolbarStyle = .unified
        window.tabbingMode = .automatic
        super.init(window: window)
        window.delegate = self

        let toolbar = NSToolbar(identifier: "EditorToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = true
        window.toolbar = toolbar

        // Read again, as by Revert To, the picture starts over: its edits
        // are not there to undo back to.
        document.compositionReplaced = { [weak session] in
            session?.state.revert(to: $0)
            session?.history.reset()
        }
        if document.requiresCopyBeforeEditing {
            let losses = WriteBackLoss.allCases.filter(document.composition.writeBackLosses.contains)
            session.state.copyBeforeEditing = CopyBeforeEditing(
                isRequired: { [weak document] in document?.requiresCopyBeforeEditing ?? false },
                reasons: losses.map(\.label),
                save: { [weak document] completion in
                    guard let document else { return completion(false) }
                    document.saveCopy(completion: completion)
                }
            )
        }
        observeChanges { [weak self] in self?.followSmartObjectEditing() }
        observeChanges { [weak self] in self?.showZoomAndSize() }
        observeChanges { [weak self] in self?.persistViewStateIfChanged() }
    }

    /// The zoom in the toolbar's pop-up, and the picture's size under the
    /// window's title.
    private func showZoomAndSize() {
        zoomItem?.title = zoomTitle
        let size = session.state.composition.size
        window?.subtitle = String(localized: "Window.Subtitle \(Int(size.width)) \(Int(size.height))")
    }

    private var zoomTitle: String {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        return "\(session.state.zoomPercent(displayScale: scale))%"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The document's name without its extension, which the title bar's
    /// icon already stands for.
    override func windowTitle(forDocumentDisplayName displayName: String) -> String {
        guard let pathExtension = imageDocument?.fileURL?.pathExtension, !pathExtension.isEmpty,
              displayName.hasSuffix(".\(pathExtension)") else { return displayName }
        return String(displayName.dropLast(pathExtension.count + 1))
    }

    /// Undo and Redo in the toolbar follow the window that is in front.
    func windowDidBecomeKey(_ notification: Notification) {
        window?.toolbar?.validateVisibleItems()
    }

    func windowWillClose(_ notification: Notification) {
        persistViewState()
    }

    private static let viewStateRestorationKey = "editorViewState"

    override func encodeRestorableState(with coder: NSCoder) {
        super.encodeRestorableState(with: coder)
        let snapshot = currentViewState
        if let data = try? JSONEncoder().encode(snapshot) {
            coder.encode(data, forKey: Self.viewStateRestorationKey)
        }
    }

    override func restoreState(with coder: NSCoder) {
        super.restoreState(with: coder)
        guard let data = coder.decodeObject(of: NSData.self, forKey: Self.viewStateRestorationKey) as Data?,
              let restored = try? JSONDecoder().decode(DocumentViewState.self, from: data) else { return }
        restored.apply(to: session.state)
        editor.setInspectorCollapsed(!restored.isInspectorPresented)
        lastSavedViewState = restored
    }

    private var currentViewState: DocumentViewState {
        let inspectorOpen = editor.inspectorItem.map { !$0.isCollapsed } ?? session.state.isInspectorPresented
        return DocumentViewState(from: session.state, inspectorPresented: inspectorOpen)
    }

    private func persistViewStateIfChanged() {
        let snapshot = currentViewState
        guard snapshot != lastSavedViewState else { return }
        lastSavedViewState = snapshot
        invalidateRestorableState()
        if let url = imageDocument?.fileURL {
            DocumentViewStateStore.save(snapshot, for: url)
        }
    }

    private func persistViewState() {
        let snapshot = currentViewState
        lastSavedViewState = snapshot
        if let url = imageDocument?.fileURL {
            DocumentViewStateStore.save(snapshot, for: url)
        }
    }

    // MARK: - Smart objects

    /// Opens a smart object's contents in a sheet of their own when the
    /// editor asks to.
    private func followSmartObjectEditing() {
        let editing = session.state.editingSmartObject
        guard let editing, smartObjectSheet == nil, let window else { return }
        let sheet = SmartObjectSheetController(parent: session.state, layerID: editing.layerID) { [weak self] in
            self?.smartObjectSheet = nil
            self?.session.state.editingSmartObject = nil
        }
        smartObjectSheet = sheet
        window.beginSheet(sheet.window!)
    }

    // MARK: - File menu

    /// Exports the picture in the format a menu item's tag picks out of
    /// `CompositionExport.Format`, to a file chosen in a Save panel.
    @objc func exportAs(_ sender: NSMenuItem) {
        guard CompositionExport.Format.allCases.indices.contains(sender.tag), let window else { return }
        let format = CompositionExport.Format.allCases[sender.tag]
        let export = CompositionExport(
            composition: session.state.composition, name: imageDocument?.displayName ?? "", format: format
        )
        let panel = NSSavePanel()
        panel.allowedContentTypes = [format.contentType]
        panel.nameFieldStringValue = "\(export.sanitizedName).\(format.pathExtension)"
        panel.isExtensionHidden = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task {
                do {
                    try await Self.write(export, to: url)
                } catch {
                    self?.session.state.errorMessage = error.localizedDescription
                }
            }
        }
    }

    @concurrent
    private static func write(_ export: CompositionExport, to url: URL) async throws {
        try export.write(to: url)
    }

    @objc func exportWithPresets(_ sender: Any?) {
        session.sheets.isExportingWithPresets = true
    }

    /// Saves a plain picture, flattened when saved, as an Easel image that
    /// keeps its layers.
    @objc func convertToEasel(_ sender: Any?) {
        imageDocument?.convertToEasel()
    }

    private var canConvert: Bool {
        guard let url = imageDocument?.fileURL else { return false }
        return DocumentConversion.canConvert(url)
    }
}

extension EditorWindowController: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(convertToEasel(_:)): canConvert
        default: true
        }
    }
}

// MARK: - Toolbar

extension NSToolbarItem.Identifier {
    static let undoRedo = NSToolbarItem.Identifier("undoRedo")
    static let zoom = NSToolbarItem.Identifier("zoom")
    static let dragImage = NSToolbarItem.Identifier("dragImage")
    static let share = NSToolbarItem.Identifier("share")
    static let export = NSToolbarItem.Identifier("export")
    static let inspectorPages = NSToolbarItem.Identifier("inspectorPages")
}

extension EditorWindowController: NSToolbarDelegate {
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, .undoRedo, .space, .zoom, .flexibleSpace,
         .dragImage, .export, .share, .inspectorTrackingSeparator, .flexibleSpace, .inspectorPages]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.undoRedo, .zoom, .dragImage, .export, .share,
         .inspectorTrackingSeparator, .inspectorPages, .toggleInspector, .space, .flexibleSpace]
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch identifier {
        case .undoRedo:
            let undo = button(.undoRedo, "Toolbar.Undo", "arrow.uturn.backward", #selector(EditorViewController.undo(_:)))
            let redo = button(.undoRedo, "Toolbar.Redo", "arrow.uturn.forward", #selector(EditorViewController.redo(_:)))
            let group = NSToolbarItemGroup(itemIdentifier: identifier)
            group.subitems = [undo, redo]
            group.label = String(localized: "Menu.UndoRedo")
            return group
        case .zoom:
            // The zoom as a pop-up of sizes, as in Preview and Pages.
            let item = NSMenuToolbarItem(itemIdentifier: identifier)
            item.label = String(localized: "Menu.ZoomGroup")
            item.toolTip = item.label
            item.title = zoomTitle
            item.menu = MainMenu.zoomMenu()
            item.showsIndicator = true
            zoomItem = item
            return item
        case .inspectorPages:
            // As in Pages, Numbers and Keynote: a button for each page of
            // the inspector, the one showing pressed in, which hides it.
            let pages = InspectorPage.allCases
            let group = NSToolbarItemGroup(
                itemIdentifier: identifier,
                images: pages.map { NSImage(systemSymbolName: $0.symbolName, accessibilityDescription: $0.label)! },
                // Either may be pressed, so neither is while the inspector
                // is hidden; the editor keeps them in step with it.
                selectionMode: .selectAny,
                labels: pages.map(\.label),
                target: nil,
                action: #selector(EditorViewController.showInspectorPage(_:))
            )
            for (subitem, page) in zip(group.subitems, pages) { subitem.toolTip = page.label }
            group.label = String(localized: "Toolbar.Inspector")
            // Two buttons always, never folded into a pop-up.
            group.controlRepresentation = .expanded
            return group
        case .dragImage:
            let item = NSToolbarItem(itemIdentifier: identifier)
            item.label = String(localized: "Toolbar.DragImage")
            item.toolTip = item.label
            item.view = PictureDragButton(
                composition: { [weak self] in self?.session.state.composition ?? .blank() },
                name: { [weak self] in self?.imageDocument?.displayName ?? "" }
            )
            return item
        case .export:
            let item = NSMenuToolbarItem(itemIdentifier: identifier)
            item.image = NSImage(systemSymbolName: "square.and.arrow.down", accessibilityDescription: nil)
            item.label = String(localized: "Menu.Export")
            item.toolTip = item.label
            item.menu = MainMenu.exportMenu()
            item.showsIndicator = true
            return item
        case .share:
            let item = NSSharingServicePickerToolbarItem(itemIdentifier: identifier)
            item.label = String(localized: "Toolbar.Share")
            item.toolTip = item.label
            item.delegate = self
            return item
        default:
            return nil
        }
    }

    private func button(
        _ identifier: NSToolbarItem.Identifier, _ label: String.LocalizationValue, _ symbol: String, _ action: Selector
    ) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: identifier)
        item.label = String(localized: label)
        item.toolTip = item.label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: item.label)
        item.action = action
        item.isBordered = true
        return item
    }
}

extension EditorWindowController: NSSharingServicePickerToolbarItemDelegate {
    /// The picture, flattened to a PNG named after the document. AppKit asks
    /// for the items whenever it checks the toolbar, so the file is only
    /// written once a service is picked.
    func items(for pickerToolbarItem: NSSharingServicePickerToolbarItem) -> [Any] {
        let export = CompositionExport(
            composition: session.state.composition, name: imageDocument?.displayName ?? "", format: .png
        )
        let provider = NSItemProvider()
        provider.suggestedName = export.sanitizedName
        // Run off the main thread, when a service asks for the file.
        provider.registerFileRepresentation(for: .png, visibility: .all) { completion in
            let folder = FileManager.default.temporaryDirectory
                .appending(path: "Share-\(UUID().uuidString)", directoryHint: .isDirectory)
            let url = folder.appending(path: "\(export.sanitizedName).png")
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try export.write(to: url)
                completion(url, false, nil)
            } catch {
                completion(nil, false, error)
            }
            return nil
        }
        return [provider]
    }
}

@MainActor
private final class PictureDragButton: NSView, NSDraggingSource, NSFilePromiseProviderDelegate {
    private let composition: () -> Composition
    private let name: () -> String
    private let iconView: NSImageView
    private var mouseDownLocation: NSPoint?
    private nonisolated let workQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.qualityOfService = .userInitiated
        return queue
    }()

    init(composition: @escaping () -> Composition, name: @escaping () -> String) {
        self.composition = composition
        self.name = name
        iconView = NSImageView()
        iconView.image = NSImage(
            systemSymbolName: "photo.on.rectangle.angled",
            accessibilityDescription: String(localized: "Toolbar.DragImage")
        )
        iconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        super.init(frame: NSRect(x: 0, y: 0, width: 32, height: 24))
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)
        NSLayoutConstraint.activate([
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var intrinsicContentSize: NSSize { NSSize(width: 32, height: 24) }

    override func mouseDown(with event: NSEvent) {
        mouseDownLocation = convert(event.locationInWindow, from: nil)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownLocation else { return }
        let current = convert(event.locationInWindow, from: nil)
        guard hypot(current.x - start.x, current.y - start.y) >= 3 else { return }
        mouseDownLocation = nil

        let currentComposition = composition()
        let export = CompositionExport(composition: currentComposition, name: name(), format: .png)
        let provider = NSFilePromiseProvider(fileType: UTType.png.identifier, delegate: self)
        provider.userInfo = export

        let preview = CompositionRenderer.render(currentComposition)
        let maxSide: CGFloat = 96
        let aspect = CGFloat(preview.width) / max(1, CGFloat(preview.height))
        let previewSize = aspect >= 1
            ? NSSize(width: maxSide, height: max(24, maxSide / aspect))
            : NSSize(width: max(24, maxSide * aspect), height: maxSide)
        let draggingItem = NSDraggingItem(pasteboardWriter: provider)
        let origin = NSPoint(x: current.x - previewSize.width / 2, y: current.y - previewSize.height / 2)
        draggingItem.setDraggingFrame(NSRect(origin: origin, size: previewSize), contents: NSImage(cgImage: preview, size: previewSize))
        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        mouseDownLocation = nil
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    nonisolated func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        let name = (filePromiseProvider.userInfo as? CompositionExport)?.sanitizedName ?? "Image"
        return "\(name).png"
    }

    nonisolated func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void
    ) {
        guard let export = filePromiseProvider.userInfo as? CompositionExport else {
            completionHandler(CocoaError(.fileWriteUnknown))
            return
        }
        do {
            try export.write(to: url)
            completionHandler(nil)
        } catch {
            completionHandler(error)
        }
    }

    nonisolated func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        workQueue
    }
}
