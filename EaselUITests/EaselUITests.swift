import XCTest

final class EaselUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    private func launch(extraArguments: [String] = []) {
        app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + extraArguments
        app.launch()
    }

    @MainActor
    private func createNewPicture() {
        let newButton = app.buttons["newImage"].firstMatch
        let fallback = app.buttons["New Image"].firstMatch
        let button = newButton.waitForExistence(timeout: 15) ? newButton : fallback
        XCTAssertTrue(button.waitForExistence(timeout: 5), "Missing New Image button")
        let canvas = app.descendants(matching: .any).matching(identifier: "canvas").firstMatch
        for _ in 0..<2 {
            button.tap()
            if canvas.waitForExistence(timeout: 12) { return }
        }
        XCTFail("Canvas never appeared for new picture")
    }

    @MainActor
    private func paintStroke() {
        let canvas = app.descendants(matching: .any).matching(identifier: "canvas").firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 10))
        let start = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.45))
        let end = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.55))
        start.press(forDuration: 0.05, thenDragTo: end)
    }

    @MainActor
    func testNewPicturePaintUndoRedo() {
        launch()
        createNewPicture()

        let undo = app.buttons["undo"].firstMatch
        let redo = app.buttons["redo"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 10), "Missing Undo button")
        XCTAssertTrue(redo.waitForExistence(timeout: 5), "Missing Redo button")
        XCTAssertFalse(undo.isEnabled)
        XCTAssertFalse(redo.isEnabled)

        paintStroke()

        let undoEnabled = NSPredicate(format: "isEnabled == true")
        expectation(for: undoEnabled, evaluatedWith: undo)
        waitForExpectations(timeout: 5)
        XCTAssertFalse(redo.isEnabled)

        undo.tap()
        expectation(for: undoEnabled, evaluatedWith: redo)
        waitForExpectations(timeout: 5)
        XCTAssertFalse(undo.isEnabled)

        redo.tap()
        expectation(for: undoEnabled, evaluatedWith: undo)
        waitForExpectations(timeout: 5)
        XCTAssertFalse(redo.isEnabled)
    }

    @MainActor
    func testOpenAndSavePhotoshopDocument() {
        launch(extraArguments: ["-UITestSeedPSD", "YES"])

        let browse = app.buttons["Browse"].firstMatch
        let browseJa = app.buttons["ブラウズ"].firstMatch
        if browse.waitForExistence(timeout: 8) {
            if !browse.isSelected { browse.tap() }
        } else if browseJa.waitForExistence(timeout: 5), !browseJa.isSelected {
            browseJa.tap()
        }

        let cell = app.collectionViews.cells.containing(.staticText, identifier: "UITestSample").firstMatch
        if !cell.waitForExistence(timeout: 5) {
            let onMyDevice = app.staticTexts["On My iPhone"].firstMatch
            let onMyDeviceJa = app.staticTexts["このiPhone内"].firstMatch
            if onMyDevice.exists {
                onMyDevice.tap()
            } else if onMyDeviceJa.exists {
                onMyDeviceJa.tap()
            }
            let easelFolder = app.collectionViews.cells.containing(.staticText, identifier: "Easel").firstMatch
            if easelFolder.waitForExistence(timeout: 5) {
                easelFolder.tap()
            }
        }
        XCTAssertTrue(cell.waitForExistence(timeout: 15), "Seeded PSD did not appear in document browser")
        if !cell.isHittable {
            app.collectionViews.firstMatch.swipeUp()
        }
        cell.tap()

        let canvas = app.descendants(matching: .any).matching(identifier: "canvas").firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 20), "Photoshop document never opened")

        paintStroke()
        let undo = app.buttons["undo"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: undo)
        waitForExpectations(timeout: 5)

        let back = app.navigationBars.buttons.element(boundBy: 0)
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        back.tap()

        XCTAssertTrue(cell.waitForExistence(timeout: 15), "Document browser did not return after saving PSD")
        cell.tap()
        XCTAssertTrue(canvas.waitForExistence(timeout: 20), "Saved Photoshop document failed to reopen")
    }

    @MainActor
    func testExportWithPresets() {
        launch()
        createNewPicture()
        paintStroke()

        let exportButton = app.buttons["export"].firstMatch
        XCTAssertTrue(exportButton.waitForExistence(timeout: 10), "Missing Export button")
        exportButton.tap()

        let exportPresets = app.buttons["exportPresets"].firstMatch
        XCTAssertTrue(exportPresets.waitForExistence(timeout: 5), "Missing Export Presets menu item")
        exportPresets.tap()

        let runExport = app.buttons["exportWithPresets"].firstMatch
        XCTAssertTrue(runExport.waitForExistence(timeout: 10), "Missing Export button in presets sheet")
        runExport.tap()

        let shareExports = app.buttons["shareExports"].firstMatch
        XCTAssertTrue(shareExports.waitForExistence(timeout: 15), "Exported files share control did not appear")
    }
}
