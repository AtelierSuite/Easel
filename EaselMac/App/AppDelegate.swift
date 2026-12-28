import AppKit

/// Easel on the Mac: a document app, each picture in a window of its own.
@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.mainMenu = MainMenu.make()
        app.run()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        #if DEBUG && ATELIER_SCREENSHOTS && os(macOS)
        ScreenshotWindow.listen()
        #endif
        // Every point a pen or mouse passes through, not one per frame, so
        // a quick stroke keeps its shape.
        NSEvent.isMouseCoalescingEnabled = false
        CanvasInputView.contextMenu = { MainMenu.canvasMenu() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if DEBUG && ATELIER_SCREENSHOTS
        ScreenshotStaging.run()
        #endif
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        #if DEBUG && ATELIER_SCREENSHOTS
        return false
        #else
        return true
        #endif
    }

    /// With no picture open, at launch or from the Dock, the open panel
    /// rather than a blank canvas, as in other Mac document apps; New Image
    /// stays in the File menu.
    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        NSDocumentController.shared.openDocument(nil)
        return true
    }

    @objc func showKeyboardShortcuts(_ sender: Any?) {
        KeyboardShortcutsWindowController.shared.showWindow(sender)
    }

    @objc func openSourceCode(_ sender: Any?) {
        NSWorkspace.shared.open(URL(string: "https://github.com/AtelierSuite/Easel")!)
    }
}
