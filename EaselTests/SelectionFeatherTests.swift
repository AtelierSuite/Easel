import CoreGraphics
import SwiftUI
import Testing
@testable import Easel
@testable import Paintbrush

@Suite("Feathering with a preview")
struct SelectionFeatherTests {
    private let canvas = CGSize(width: 40, height: 40)

    @Test func brushedStrandsRecoverPartialCoverageOnlyInMarkedRegion() throws {
        var bytes = [UInt8](repeating: 255, count: 40 * 40 * 4)
        for y in 0..<40 {
            for x in 0..<26 {
                let color: UInt8 = x < 20 || y == 18 ? 0 : y == 19 ? 128 : 255
                for c in 0..<3 { bytes[(y * 40 + x) * 4 + c] = color }
            }
        }
        let picture = try #require(PixelBuffer(width: 40, height: 40, bytes: bytes).makeImage())
        let selection = Selection(shape: .rectangle(CGRect(x: 0, y: 0, width: 20, height: 40)))
        let base = try #require(selection.refined(along: picture, radius: 2))
        let marked = try #require(selection.refined(along: picture, radius: 2, brushes: [[[0.5, 0.47, 0.1], [0.66, 0.47, 0.1]]]))
        let samples = marked.coverage(width: 40, height: 40)
        #expect(samples[18 * 40 + 24] >= 250)
        #expect((120...135).contains(samples[19 * 40 + 24]))
        #expect(samples[20 * 40 + 24] < 5)
        #expect(samples[0..<400] == base.coverage(width: 40, height: 40)[0..<400])
    }

    @MainActor
    @Test func refinementCapturesCanvasInputWithoutReplacingSelection() throws {
        let state = editor()
        let original = Selection(shape: .rectangle(CGRect(x: 0, y: 0, width: 20, height: 40)))
        state.selection = original
        state.beginSelectionEditDraft(.feather, refining: true)
        state.toolBegan(at: CGPoint(x: 20, y: 12), pressure: 1)
        state.toolCancelled()
        #expect(state.edgeStroke.isEmpty)
        state.toolBegan(at: CGPoint(x: 20, y: 12), pressure: 1)
        state.toolEnded(isTap: false, at: CGPoint(x: 20, y: 24))
        #expect(state.selectionEditDraft?.brushes == [[[0.5, 0.3, 0.05], [0.5, 0.6, 0.05]]])
        state.closeSelectionEditDraft()
        #expect(state.selection == original)
    }

    @MainActor
    private func editor() -> EditorState {
        let state = EditorState()
        state.attach(to: Composition(size: canvas, layers: [
            Layer(name: "Halves", image: LayerImage(TestImages.halves(width: 40, height: 40)), canvasSize: canvas),
        ])) { _ in }
        state.viewportSize = CGSize(width: 400, height: 400)
        state.tool = .select
        return state
    }

    @MainActor
    @Test func refinementPreviewsLeaveSelectionIntactAndCanCreateAMask() async throws {
        let state = editor()
        let original = Selection(shape: .rectangle(CGRect(x: 10, y: 10, width: 20, height: 20)))
        state.selection = original
        state.beginSelectionEditDraft(.feather, refining: true)
        state.selectionEditDraft?.view = "Matte"
        state.updateSelectionEditPreview()
        for _ in 0..<200 where state.selectionEditPreview?.draft.view != "Matte" { try await Task.sleep(for: .milliseconds(10)) }
        let image = try #require(state.selectionEditPreview?.shade)
        let pixels = try #require(Bitmap.pixels(of: image))
        #expect(pixels.bytes[3] == 255)
        #expect(pixels.bytes[0] < pixels.bytes[(20 * 40 + 20) * 4])
        #expect(state.activeLayer?.mask == nil)
        state.applyRefinedMask()
        for _ in 0..<200 where state.activeLayer?.mask == nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(state.activeLayer?.mask != nil)
        #expect(state.selection == original)
    }

    @MainActor
    @Test func featherIsPreviewedBeforeItIsApplied() async throws {
        let state = editor()
        state.selection = Selection(shape: .rectangle(CGRect(x: 10, y: 10, width: 20, height: 20)))
        state.beginSelectionEditDraft(.feather)
        state.setSelectionEditSize(6)
        for _ in 0..<200 where state.selectionEditPreview?.draft.size != 6 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(state.selectionEditPreview?.draft.size == 6)
        #expect(state.selection?.shape == .rectangle(CGRect(x: 10, y: 10, width: 20, height: 20)))
        state.applySelectionEditDraft()
        #expect(state.selectionEditDraft == nil)
        for _ in 0..<200 where !(state.selection.map { if case .mask = $0.shape { true } else { false } } ?? false) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let coverage = try #require(state.selection).coverage(width: 40, height: 40)
        // Soft at the edge, full in the middle.
        #expect(coverage[20 * 40 + 10] > 40 && coverage[20 * 40 + 10] < 215)
        #expect(coverage[20 * 40 + 20] > 250)
    }
}
