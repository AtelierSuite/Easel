import AppKit
import os
import Paintbrush
import UniformTypeIdentifiers

/// A picture open in a window: a layered `.easel` package, a plain picture
/// edited where it lies (and so flattened when saved), or a Photoshop or
/// Pixelmator Pro document written back into itself.
///
/// Reading and writing are the iOS app's, through `EaselDocument`; this adds
/// what a Mac document does besides: autosaving, versions, and the copy a
/// file that would lose something is saved as before it is edited.
final class ImageDocument: NSDocument {
    /// The picture as the editor last handed it over.
    var composition: Composition = .blank() {
        didSet {
            let value = composition
            snapshot.withLock { $0.composition = value }
            if !isPublishing { compositionReplaced?(composition) }
        }
    }

    /// Told when the picture changes other than from the editor, such as
    /// when the document reverts to a saved version.
    var compositionReplaced: ((Composition) -> Void)?

    private var isPublishing = false
    /// The picture as last saved or opened, as the file holds it now that
    /// it may have been autosaved since, and as the save under way takes it.
    private var saved: Composition?
    private var autosaved: Composition?
    private var saving: Composition?
    private struct FileBox: @unchecked Sendable {
        var value: FileWrapper?
    }

    private struct Snapshot: @unchecked Sendable {
        var composition: Composition
        var fileContents: FileWrapper?
    }

    private let snapshot = OSAllocatedUnfairLock(initialState: Snapshot(composition: .blank(), fileContents: nil))

    private var fileContents: FileWrapper? {
        get { snapshot.withLock { FileBox(value: $0.fileContents) }.value }
        set {
            let box = FileBox(value: newValue)
            snapshot.withLock { $0.fileContents = box.value }
        }
    }
    /// Set while a Save panel offers only an Easel image, for the copy.
    private var isSavingCopy = false

    override init() {
        super.init()
        saved = composition
        autosaved = composition
    }

    override class var autosavesInPlace: Bool { true }

    override func canAsynchronouslyWrite(
        to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType
    ) -> Bool {
        true
    }

    override func makeWindowControllers() {
        addWindowController(EditorWindowController(document: self))
    }

    /// Takes in a change made in the editor.
    func publish(_ composition: Composition) {
        isPublishing = true
        self.composition = composition
        isPublishing = false
        // Undone back to the saved picture there is nothing to save, unless
        // an autosave since has to be put right first.
        updateChangeCount(composition == saved && composition == autosaved ? .changeCleared : .changeDone)
    }

    override func changeCountToken(for saveOperation: NSDocument.SaveOperationType) -> Any {
        saving = composition
        return super.changeCountToken(for: saveOperation)
    }

    override func updateChangeCount(withToken changeCountToken: Any, for saveOperation: NSDocument.SaveOperationType) {
        super.updateChangeCount(withToken: changeCountToken, for: saveOperation)
        switch saveOperation {
        case .saveToOperation, .autosaveElsewhereOperation:
            // A copy saved elsewhere leaves the document's own file as it was.
            break
        case .autosaveInPlaceOperation:
            autosaved = saving
            if saving == saved, composition == saved { updateChangeCount(.changeCleared) }
        default:
            saved = saving
            autosaved = saving
        }
        saving = nil
    }

    // MARK: - Reading and writing

    override func read(from fileWrapper: FileWrapper, ofType typeName: String) throws {
        guard let contentType = UTType(typeName) else { throw CocoaError(.fileReadUnknown) }
        let read = try EaselDocument.composition(from: fileWrapper, contentType: contentType)
        saved = read
        autosaved = read
        composition = read
        fileContents = fileWrapper
    }

    override func fileWrapper(ofType typeName: String) throws -> FileWrapper {
        guard let contentType = UTType(typeName) else { throw CocoaError(.fileWriteUnknown) }
        let written = try EaselDocument(composition: composition).written(as: contentType, existing: fileContents)
        fileContents = written
        return written
    }

    nonisolated override func write(
        to url: URL, ofType typeName: String, for saveOperation: NSDocument.SaveOperationType,
        originalContentsURL absoluteOriginalContentsURL: URL?
    ) throws {
        guard let contentType = UTType(typeName) else { throw CocoaError(.fileWriteUnknown) }
        let current = snapshot.withLock { $0 }
        unblockUserInteraction()
        let written = try EaselDocument(composition: current.composition).written(as: contentType, existing: current.fileContents)
        try written.write(to: url, options: [], originalContentsURL: absoluteOriginalContentsURL)
        if saveOperation != .saveToOperation && saveOperation != .autosaveElsewhereOperation {
            let box = FileBox(value: written)
            snapshot.withLock { $0.fileContents = box.value }
        }
    }

    override func writableTypes(for saveOperation: NSDocument.SaveOperationType) -> [String] {
        if isSavingCopy { return [UTType.easelImage.identifier] }
        // A Pixelmator Pro document is written by patching the one it was read from.
        return super.writableTypes(for: saveOperation).filter { identifier in
            guard let type = UTType(identifier), EaselDocument.isPixelmator(type) else { return true }
            return identifier == fileType && isPixelmatorFile
        }
    }

    private var isPixelmatorFile: Bool {
        guard let fileContents else { return false }
        return !fileContents.isDirectory || fileContents.fileWrappers?[PXDFormat.databaseName] != nil
    }

    /// A new picture is saved as an Easel image, which keeps its layers.
    override func fileNameExtension(forType typeName: String, saveOperation: NSDocument.SaveOperationType) -> String? {
        UTType(typeName)?.preferredFilenameExtension ?? super.fileNameExtension(forType: typeName, saveOperation: saveOperation)
    }

    // MARK: - Copying before editing

    /// Whether the file would lose something written back, and is not yet
    /// saved as an Easel copy.
    var requiresCopyBeforeEditing: Bool {
        guard let fileURL else { return false }
        return DocumentConversion.requiresCopy(fileURL, composition: composition)
    }

    /// Asks where to save the Easel copy, and from then on edits that copy,
    /// leaving the original file as it was.
    func saveCopy(completion: @escaping (Bool) -> Void) {
        isSavingCopy = true
        let handler = SaveCompletion { [weak self] saved in
            self?.isSavingCopy = false
            completion(saved)
        }
        runModalSavePanel(
            for: .saveAsOperation, delegate: handler,
            didSave: #selector(SaveCompletion.document(_:didSave:contextInfo:)), contextInfo: nil
        )
    }

    /// Saves a plain picture, which is flattened when saved, as an Easel
    /// image that keeps its layers; the window follows the new file. On iOS
    /// the picture is moved aside in place, but a sandboxed Mac app may only
    /// touch the file that was opened, so the person picks where it goes.
    func convertToEasel() {
        saveCopy { _ in /* The window follows the copy, or stays as it was. */ }
    }

    // MARK: - Printing

    override func printOperation(withSettings printSettings: [NSPrintInfo.AttributeKey: Any]) throws -> NSPrintOperation {
        let info = printInfo.copy() as! NSPrintInfo
        info.dictionary().addEntries(from: printSettings)
        info.horizontalPagination = .fit
        info.verticalPagination = .fit
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = true

        let rendered = CompositionRenderer.render(composition)
        let view = PrintableImageView(image: rendered)
        let operation = NSPrintOperation(view: view, printInfo: info)
        operation.jobTitle = displayName
        operation.printPanel.options.insert([.showsPaperSize, .showsOrientation, .showsScaling])
        return operation
    }
}

private final class PrintableImageView: NSView {
    private let image: CGImage

    init(image: CGImage) {
        self.image = image
        super.init(frame: NSRect(x: 0, y: 0, width: image.width, height: image.height))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.interpolationQuality = .high
        context.draw(image, in: bounds)
    }
}

/// Hands the result of a Save panel run for a document to a closure, as the
/// Objective-C style callback asks for an object and selector.
private final class SaveCompletion: NSObject {
    private let completion: (Bool) -> Void
    private var keepAlive: SaveCompletion?

    init(_ completion: @escaping (Bool) -> Void) {
        self.completion = completion
        super.init()
        keepAlive = self
    }

    @objc func document(_ document: NSDocument, didSave: Bool, contextInfo: UnsafeMutableRawPointer?) {
        completion(didSave)
        keepAlive = nil
    }
}

extension ImageDocument {
    /// What pictures made from the document are named after. The display
    /// name ends in the extension when Finder shows extensions.
    var exportName: String { withoutExtension(displayName) }

    func withoutExtension(_ name: String) -> String {
        guard let pathExtension = fileURL?.pathExtension, !pathExtension.isEmpty,
              name.hasSuffix(".\(pathExtension)") else { return name }
        return String(name.dropLast(pathExtension.count + 1))
    }
}
