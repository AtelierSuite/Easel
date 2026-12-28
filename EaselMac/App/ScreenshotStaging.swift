#if DEBUG && ATELIER_SCREENSHOTS
import AppKit
import Paintbrush

@MainActor
enum ScreenshotStaging {
    private static let defaults = UserDefaults.standard
    private static let windowSize = NSSize(width: 1376, height: 852)

    static func run() {
        guard let scene = defaults.string(forKey: "ScreenshotScreen"),
              ["paint", "brushes", "design", "layers", "effects"].contains(scene) else { fail("Unknown artwork") }
        let words = ClubArtwork.Words(isJapanese: Locale.preferredLanguages.first?.hasPrefix("ja") == true)
        let picture = ClubArtwork.picture(for: scene, in: words)
        let document = ImageDocument()
        document.displayName = picture.name
        var image = picture.image
        switch defaults.string(forKey: "ScreenshotPanel") {
        case "comps":
            var background = image
            background.layers[background.layers.count - 1].isVisible = false
            image.layerComps = [
                image.layerComp(named: words.t("Evening light", "夕暮れの光")),
                background.layerComp(named: words.t("Lake and forest", "湖と森"))
            ]
        case "artboards":
            let rect = image.canvasRect
            let side = min(rect.width, rect.height)
            image.artboards = [
                Artboard(name: words.t("Observatory poster", "天文台のポスター"), rect: rect),
                Artboard(name: words.t("Club badge", "部活のバッジ"),
                         rect: CGRect(x: rect.midX - side / 2, y: rect.midY - side / 2, width: side, height: side))
            ]
        default: break
        }
        document.composition = image
        NSApp.appearance = NSAppearance(named: .darkAqua)
        NSDocumentController.shared.addDocument(document)
        document.makeWindowControllers()
        document.showWindows()
        guard let controller = document.windowControllers.first as? EditorWindowController,
              let window = controller.window else { fail("Missing editor") }
        place(window)
        stage(controller.session.state)
        window.contentView?.layoutSubtreeIfNeeded()
        ScreenshotWindow.staged()
    }

    private static func place(_ window: NSWindow) {
        let screen = NSScreen.screens.max { $0.backingScaleFactor < $1.backingScaleFactor } ?? window.screen
        guard let visible = screen?.visibleFrame else { return }
        let origin = NSPoint(x: visible.midX - windowSize.width / 2, y: visible.midY - windowSize.height / 2)
        window.setFrame(NSRect(origin: origin, size: windowSize), display: true)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private static func stage(_ state: EditorState) {
        let composition = state.composition
        if let name = defaults.string(forKey: "ScreenshotLayer") {
            guard let layer = composition.layers.first(where: { $0.name == name }) else { fail("no layer named \(name)") }
            state.activeLayerID = layer.id
        }
        if let raw = defaults.string(forKey: "ScreenshotTool") {
            guard let tool = Tool(rawValue: raw) else { fail("no tool \(raw)") }
            state.tool = tool
        }
        if defaults.object(forKey: "ScreenshotSwatch") != nil {
            let index = defaults.integer(forKey: "ScreenshotSwatch")
            guard composition.swatches.indices.contains(index) else { fail("no swatch \(index)") }
            state.color = composition.swatches[index]
        }
        if let raw = defaults.string(forKey: "ScreenshotPanel") {
            guard let panel = EditorPanel(rawValue: raw) else { fail("no panel \(raw)") }
            state.presentedPanel = panel
        }
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("ScreenshotStaging: \(message)\n".utf8))
        exit(1)
    }
}
#endif
