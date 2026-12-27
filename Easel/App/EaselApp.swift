import Paintbrush
import SwiftUI

#if DEBUG && ATELIER_SCREENSHOTS && targetEnvironment(simulator)
@main
struct EaselApp: App {
    @State private var document: EaselDocument
    private let title: String

    init() {
        let scene = UserDefaults.standard.string(forKey: "ScreenshotScreen") ?? "paint"
        let words = ClubArtwork.Words(isJapanese: Locale.current.language.languageCode?.identifier == "ja")
        let picture = ClubArtwork.picture(for: scene, in: words)
        title = picture.name
        _document = State(initialValue: EaselDocument(composition: picture.image))
    }

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                DocumentView(document: $document, fileURL: nil)
                    .navigationTitle(Text(verbatim: title))
            }
        }
    }
}
#else
@main
struct EaselApp: App {
    @State private var photoEditLauncher = PhotoEditLauncher()

    init() {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "UITestSeedPSD") {
            Self.seedUITestPSD()
        }
        #endif
    }

    var body: some Scene {
        DocumentGroup(newDocument: EaselDocument()) { configuration in
            DocumentView(document: configuration.$document, fileURL: configuration.fileURL)
        }

        // An empty title, so the painting carries the header on its own.
        // With no title at all, the scene falls back to the app's name.
        DocumentGroupLaunchScene(Text(verbatim: "")) {
            NewDocumentButton("Launch.NewImage")
                .accessibilityIdentifier("newImage")
            // A new image made from the picture on the clipboard. With
            // nothing there, no document is made and the launch screen says so.
            NewDocumentButton(Text("Launch.FromClipboard"), for: EaselDocument.self) { @MainActor in
                guard let item = ImageImport.pasteboardImage() else {
                    photoEditLauncher.errorMessage = String(localized: "Error.NothingToPaste")
                    return nil
                }
                return EaselDocument(composition: Composition(
                    image: item.image, name: String(localized: "Layer.DefaultName.Background")
                ))
            }
            .accessibilityIdentifier("newFromClipboard")
            // Text only: with an icon, the scene splits the label into two
            // actions and tucks them behind a "Show More" menu, the icon's empty.
            Button("Launch.EditPhoto") {
                photoEditLauncher.isPicking = true
            }
            .accessibilityIdentifier("editPhoto")
        } background: {
            DocumentLaunchBackground()
                .modifier(PhotoEditPresenter(launcher: photoEditLauncher))
        } backgroundAccessoryView: { geometry in
            DocumentLaunchPainting(geometry: geometry)
        }
    }

    #if DEBUG
    private static func seedUITestPSD() {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let url = documents.appendingPathComponent("UITestSample.psd")
        let size = CGSize(width: 64, height: 64)
        let back = Layer(name: "Background", image: LayerImage(Bitmap.solid(size: size, color: .white)), canvasSize: size)
        let top = Layer(
            name: "Accent",
            image: LayerImage(Bitmap.solid(size: size, color: RGBAColor(red: 0.2, green: 0.5, blue: 0.9))),
            canvasSize: size
        )
        if let data = try? PSDWriter.data(for: Composition(size: size, layers: [back, top])) {
            try? data.write(to: url, options: .atomic)
        }
    }
    #endif
}
#endif
