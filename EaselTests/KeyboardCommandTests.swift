import CoreGraphics
import Testing
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
@testable import Easel
@testable import Paintbrush

@MainActor
@Suite("Keyboard commands", .serialized)
struct KeyboardCommandTests {
    private func host() -> (EditorState, () -> Composition) {
        let state = EditorState()
        var composition = Composition.blank(size: CGSize(width: 40, height: 20))
        composition.layers[0].image = LayerImage(TestImages.halves(width: 40, height: 20))
        nonisolated(unsafe) var published = composition
        state.attach(to: composition) { published = $0 }
        state.viewportSize = CGSize(width: 400, height: 200)
        return (state, { published })
    }

    @Test func arrowsNudgeTheLayerButNotALockedOne() {
        let (state, published) = host()
        let start = published().layers[0].transform.position
        state.nudge(dx: 1, dy: 0)
        state.nudge(dx: 0, dy: -10)
        #expect(published().layers[0].transform.position == CGPoint(x: start.x + 1, y: start.y - 10))
        state.updateActiveLayer { $0.isLocked = true }
        state.nudge(dx: 5, dy: 5)
        #expect(published().layers[0].transform.position == CGPoint(x: start.x + 1, y: start.y - 10))
    }

    @Test func bracketsStepTheBrushSize() {
        let (state, _) = host()
        state.tool = .brush
        let size = state.currentBrush.size
        state.stepBrushSize(larger: true)
        #expect(state.currentBrush.size > size)
        for _ in 0..<200 { state.stepBrushSize(larger: false) }
        #expect(state.currentBrush.size == BrushSettings.sizeRange.lowerBound)
    }

    @Test func shiftBracketsStepTheSoftnessByQuarters() {
        let (state, _) = host()
        state.tool = .eraser
        state.currentBrush.softness = 0.3
        state.stepBrushSoftness(softer: true)
        #expect(state.eraser.softness == 0.5)
        for _ in 0..<10 { state.stepBrushSoftness(softer: false) }
        #expect(state.eraser.softness == 0)
        for _ in 0..<10 { state.stepBrushSoftness(softer: true) }
        #expect(state.eraser.softness == 1)
    }

    @Test func numbersSetTheBrushOpacityOrElseTheLayers() {
        let (state, published) = host()
        state.tool = .brush
        state.setOpacity(fromDigit: 4)
        #expect(state.brush.opacity == 0.4)
        state.setOpacity(fromDigit: 0)
        #expect(state.brush.opacity == 1)
        state.tool = .move
        state.setOpacity(fromDigit: 7)
        #expect(published().layers[0].opacity == 0.7)
        #expect(state.brush.opacity == 1)
    }

    @Test func optionBracketsStepThroughTheLayers() {
        let (state, published) = host()
        let bottom = published().layers[0].id
        state.addEmptyLayer()
        let top = state.activeLayerID
        state.selectLayer(above: true)
        #expect(state.activeLayerID == top)
        state.selectLayer(above: false)
        #expect(state.activeLayerID == bottom)
        state.selectLayer(above: false)
        #expect(state.activeLayerID == bottom)
        state.selectLayer(above: true)
        #expect(state.activeLayerID == top)
    }

    @Test func cuttingCopiesTheSelectionAndClearsIt() async throws {
        let (state, published) = host()
        state.selection = Selection(shape: .rectangle(CGRect(x: 0, y: 0, width: 10, height: 20)))
        #if canImport(UIKit)
        UIPasteboard.general.items = []
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        #endif
        state.cutToClipboard()
        for _ in 0..<100 where state.isBusy { try await Task.sleep(for: .milliseconds(20)) }
        let copied = try #require(ImageImport.pasteboardImage()?.image)
        #expect((copied.width, copied.height) == (10, 20))
        #expect(TestImages.isRed(copied, x: 5, y: 10))
        #expect(TestImages.isClear(published().layers[0].image.cgImage, x: 5, y: 10))
        state.pasteFromClipboard()
        for _ in 0..<100 where state.isBusy { try await Task.sleep(for: .milliseconds(20)) }
        #expect(published().layers.count == 2)
    }

    @Test(arguments: [CGPoint(x: 12, y: 8), CGPoint(x: 2, y: 8)])
    func copyingAWholeLayerKeepsItsSizeAndPlace(center: CGPoint) async throws {
        let (state, published) = host()
        state.addImageLayers([(TestImages.halves(width: 10, height: 6), "Small")], at: center)
        state.copyToClipboard()
        for _ in 0..<100 where state.isBusy { try await Task.sleep(for: .milliseconds(20)) }
        let copied = try #require(ImageImport.pasteboardImage()?.image)
        #expect((copied.width, copied.height) == (10, 6))
        state.pasteFromClipboard()
        for _ in 0..<100 where state.isBusy { try await Task.sleep(for: .milliseconds(20)) }
        let layers = published().layers
        try #require(layers.count == 3)
        #expect(layers[2].transform.position == center)
        #expect(layers[2].image.size == CGSize(width: 10, height: 6))
        #expect(TestImages.isRed(layers[2].image.cgImage, x: 2, y: 3))
        #expect(TestImages.isBlue(layers[2].image.cgImage, x: 7, y: 3))
    }

    @Test func copyingAPaintedLayerLeavesOutTheEmptyCanvas() async throws {
        let (state, published) = host()
        state.addEmptyLayer()
        let painted = Bitmap.render(size: CGSize(width: 40, height: 20)) { context in
            context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
            context.fill(CGRect(x: 20, y: 4, width: 8, height: 6))
        }
        state.updateActiveLayer { $0.image = LayerImage(painted) }
        state.copyToClipboard()
        for _ in 0..<100 where state.isBusy { try await Task.sleep(for: .milliseconds(20)) }
        state.pasteFromClipboard()
        for _ in 0..<100 where state.isBusy { try await Task.sleep(for: .milliseconds(20)) }
        let pasted = try #require(published().layers.last)
        #expect(pasted.bounds == CGRect(x: 20, y: 4, width: 8, height: 6))
    }

    #if os(macOS)
    @Test func pastingAFileBringsInItsPixelsNotItsIcon() async throws {
        let (state, published) = host()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        try ImageCodec.encode(TestImages.halves(width: 10, height: 6), as: .png).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        item.setData(try #require(NSWorkspace.shared.icon(forFile: url.path).tiffRepresentation), forType: .tiff)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([item])
        state.pasteFromClipboard()
        for _ in 0..<100 where published().layers.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        let pasted = try #require(published().layers.last)
        #expect(pasted.name == url.deletingPathExtension().lastPathComponent)
        #expect(pasted.image.size == CGSize(width: 10, height: 6))
        #expect(TestImages.isRed(pasted.image.cgImage, x: 2, y: 3))
    }
    #endif

    @Test func zoomStepsGrowAndShrink() {
        let (state, _) = host()
        state.zoomStep(larger: true)
        #expect(abs(state.zoom - 1.25) < 0.0001)
        state.zoomStep(larger: false)
        #expect(abs(state.zoom - 1) < 0.0001)
    }

    @Test func togglingVisibilityAndLockAppliesToActiveLayerOrGroup() {
        let (state, published) = host()
        state.toggleActiveLayerVisibility()
        #expect(published().layers[0].isVisible == false)
        state.toggleActiveLayerVisibility()
        #expect(published().layers[0].isVisible == true)

        state.toggleActiveLayerLock()
        #expect(published().layers[0].isLocked == true)
        state.toggleActiveLayerLock()
        #expect(published().layers[0].isLocked == false)

        state.groupActiveLayer()
        #expect(state.activeGroupID != nil)
        state.toggleActiveLayerVisibility()
        #expect(published().groups[0].isVisible == false)
        state.toggleActiveLayerLock()
        #expect(published().groups[0].isLocked == true)
        state.ungroupActive()
        #expect(published().groups.isEmpty)
        #expect(state.activeGroupID == nil)
    }
}

@MainActor
@Suite("Pencil hover")
struct HoverTests {
    @Test func aHoveringPencilShowsTheBrushOnlyForBrushTools() {
        let state = EditorState()
        state.attach(to: .blank(size: CGSize(width: 40, height: 20))) { _ in }
        state.tool = .brush
        state.brush.size = 12
        state.hoverPoint = CGPoint(x: 5, y: 6)
        #expect(state.brushOutline?.center == CGPoint(x: 5, y: 6))
        #expect(state.brushOutline?.diameter == 12)
        state.tool = .move
        #expect(state.brushOutline == nil)
        state.tool = .liquify
        #expect(state.brushOutline?.diameter == state.liquifyBrush.size)
    }

    @Test func touchingDownEndsTheHover() {
        let state = EditorState()
        state.attach(to: .blank(size: CGSize(width: 40, height: 20))) { _ in }
        state.tool = .brush
        state.hoverPoint = CGPoint(x: 5, y: 6)
        state.toolBegan(at: CGPoint(x: 5, y: 6), pressure: 1)
        #expect(state.hoverPoint == nil)
        #expect(state.brushOutline == nil)
    }
}

@MainActor
@Suite("Apple Pencil")
struct ApplePencilTests {
    private func makeState() -> EditorState {
        let state = EditorState()
        state.attach(to: .blank(size: CGSize(width: 40, height: 20))) { _ in }
        return state
    }

    @Test func pencilActionsFollowPreferredAction() {
        let state = makeState()
        state.tool = .brush
        state.tool = .pen

        state.performPencilAction(.switchEraser)
        #expect(state.tool == .eraser)
        state.performPencilAction(.switchEraser)
        #expect(state.tool == .pen)

        state.performPencilAction(.switchPrevious)
        #expect(state.tool == .eraser)
        state.performPencilAction(.switchPrevious)
        #expect(state.tool == .pen)

        state.performPencilAction(.showColorPalette)
        #expect(state.isShowingColorPalette == true)
        state.performPencilAction(.showColorPalette)
        #expect(state.isShowingColorPalette == false)

        state.performPencilAction(.showInkAttributes)
        #expect(state.tool == .brush)
        #expect(state.isShowingInkAttributes == true)

        state.performPencilAction(.ignore)
        #expect(state.tool == .brush)
    }

    @Test func predictedPointsStayProvisionalAndClearOnMoveOrEnd() {
        let state = makeState()
        state.tool = .brush
        state.toolBegan(at: CGPoint(x: 4, y: 4), pressure: 0.5)
        state.toolPredicted([StrokePoint(location: CGPoint(x: 10, y: 10), pressure: 0.5)])
        #expect(state.predictedStrokePoints.count == 1)
        #expect(state.activeStroke?.points.count == 1)

        state.toolMoved(to: [StrokePoint(location: CGPoint(x: 8, y: 8), pressure: 0.6)])
        #expect(state.predictedStrokePoints.isEmpty)
        #expect(state.activeStroke?.points.count == 2)

        state.toolPredicted([StrokePoint(location: CGPoint(x: 14, y: 14), pressure: 0.6)])
        #expect(state.predictedStrokePoints.count == 1)
        state.toolEnded(isTap: false, at: CGPoint(x: 8, y: 8))
        #expect(state.predictedStrokePoints.isEmpty)
    }

    @Test func estimatedStrokePropertiesUpdateInPlace() {
        let state = makeState()
        state.tool = .brush
        state.toolBegan(at: CGPoint(x: 4, y: 4), pressure: 0.2, azimuth: 0.1, altitude: 0.5, estimationIndex: 42)
        state.toolMoved(
            to: [StrokePoint(location: CGPoint(x: 10, y: 10), pressure: 0.3, azimuth: 0.2, altitude: 0.6)],
            estimationIndices: [43]
        )
        state.updateEstimatedStrokePoints([
            EditorState.EstimatedStrokeUpdate(index: 42, pressure: 0.85, azimuth: 0.4, altitude: 0.9),
            EditorState.EstimatedStrokeUpdate(index: 43, pressure: 0.95, azimuth: 0.5, altitude: 1.0),
        ])
        #expect(state.activeStroke?.points[0].pressure == 0.85)
        #expect(state.activeStroke?.points[0].azimuth == 0.4)
        #expect(state.activeStroke?.points[0].altitude == 0.9)
        #expect(state.activeStroke?.points[1].pressure == 0.95)
        #expect(state.activeStroke?.points[1].azimuth == 0.5)
        #expect(state.activeStroke?.points[1].altitude == 1.0)
    }
}
