#if os(iOS) && DEBUG
import Foundation
import XCTest
@testable import Easel
@testable import Paintbrush

final class AppStoreSamples: XCTestCase {
    static func poppies(_ words: ClubArtwork.Words) -> Composition {
        ClubArtwork.poppies(words)
    }

    func testWriteSamples() throws {
        guard let path = ProcessInfo.processInfo.environment["SAMPLES_DIR"], !path.isEmpty else {
            throw XCTSkip("Set SAMPLES_DIR to an empty sample directory")
        }
        for language in ["en", "ja"] {
            let words = ClubArtwork.Words(isJapanese: language == "ja")
            let directory = URL(fileURLWithPath: path).appendingPathComponent(language)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for scene in ["paint", "layers", "brushes", "design"] {
                let picture = ClubArtwork.picture(for: scene, in: words)
                let url = directory.appendingPathComponent(picture.name).appendingPathExtension("easel")
                try XCTSkipIf(FileManager.default.fileExists(atPath: url.path()))
                let archive = try CompositionArchive.fileWrapper(for: picture.image)
                try archive.write(to: url, options: .atomic, originalContentsURL: nil)
                XCTAssertGreaterThan(picture.image.layers.count, 2)
            }
        }
    }
}
#endif
