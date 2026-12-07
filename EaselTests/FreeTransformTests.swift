import CoreGraphics
import SwiftUI
import Testing
@testable import Easel
@testable import Paintbrush

@MainActor
@Suite("Transform tool in 2D")
struct FreeTransformTests {
    private func host(_ transform: LayerTransform = LayerTransform(position: CGPoint(x: 50, y: 50))) -> (EditorState, () -> Composition) {
        let state = EditorState()
        var composition = Composition.blank(size: CGSize(width: 200, height: 200))
        composition.layers[0].image = LayerImage(TestImages.solid(.white, width: 20, height: 20))
        composition.layers[0].transform = transform
        nonisolated(unsafe) var published = composition
        state.attach(to: composition) { published = $0 }
        state.viewportSize = CGSize(width: 200, height: 200)
        state.snaps = false
        state.tool = .transform
        state.setTransformMode(.free)
        return (state, { published })
    }

    private func drag(_ state: EditorState, from start: CGPoint, to end: CGPoint, modifiers: EventModifiers = []) {
        state.toolBegan(at: start, pressure: 1, modifiers: modifiers)
        state.toolMoved(to: [StrokePoint(location: end)])
        state.toolEnded(isTap: false, at: end)
    }

    @Test func aCornerKeepsProportionsAndTheOppositeCornerStill() {
        let (state, published) = host()
        drag(state, from: CGPoint(x: 60, y: 60), to: CGPoint(x: 70, y: 66))
        let transform = published().layers[0].transform
        #expect(abs(transform.scaleX - 1.4) < 0.001)
        #expect(abs(transform.scaleY - 1.4) < 0.001)
        #expect(abs(transform.position.x - 54) < 0.001)
        #expect(abs(transform.position.y - 54) < 0.001)
    }

    @Test func shiftOnACornerStretches() {
        let (state, published) = host()
        drag(state, from: CGPoint(x: 60, y: 60), to: CGPoint(x: 80, y: 60), modifiers: .shift)
        let transform = published().layers[0].transform
        #expect(abs(transform.scaleX - 2) < 0.001)
        #expect(abs(transform.scaleY - 1) < 0.001)
        #expect(abs(transform.position.x - 60) < 0.001)
    }

    @Test func anEdgeStretchesOneWay() {
        let (state, published) = host()
        drag(state, from: CGPoint(x: 50, y: 40), to: CGPoint(x: 50, y: 30))
        let transform = published().layers[0].transform
        #expect(abs(transform.scaleX - 1) < 0.001)
        #expect(abs(transform.scaleY - 1.5) < 0.001)
        #expect(abs(transform.position.y - 45) < 0.001)
    }

    @Test func optionSizesFromTheCentre() {
        let (state, published) = host()
        drag(state, from: CGPoint(x: 60, y: 60), to: CGPoint(x: 70, y: 70), modifiers: .option)
        let transform = published().layers[0].transform
        #expect(abs(transform.uniformScale - 2) < 0.001)
        #expect(transform.position == CGPoint(x: 50, y: 50))
    }

    @Test func aFlippedLayerStaysFlipped() {
        let (state, published) = host(LayerTransform(position: CGPoint(x: 50, y: 50), scaleX: -1))
        drag(state, from: CGPoint(x: 60, y: 50), to: CGPoint(x: 70, y: 50))
        #expect(abs(published().layers[0].transform.scaleX + 1.5) < 0.001)
    }

    @Test func aTurnedLayerResizesAlongItsOwnAxes() {
        let (state, published) = host(LayerTransform(position: CGPoint(x: 50, y: 50), rotation: .pi / 2))
        // Turned a quarter, its right edge faces down.
        drag(state, from: CGPoint(x: 50, y: 60), to: CGPoint(x: 50, y: 70))
        let transform = published().layers[0].transform
        #expect(abs(transform.scaleX - 1.5) < 0.001)
        #expect(abs(transform.scaleY - 1) < 0.001)
        #expect(abs(transform.position.y - 55) < 0.001)
    }

    @Test func draggingOutsideTurnsAndShiftSnaps() {
        let (state, published) = host()
        drag(state, from: CGPoint(x: 120, y: 50), to: CGPoint(x: 50, y: 120))
        #expect(abs(published().layers[0].transform.rotation - .pi / 2) < 0.001)
        drag(state, from: CGPoint(x: 120, y: 50), to: CGPoint(x: 120, y: 54), modifiers: .shift)
        #expect(abs(published().layers[0].transform.rotation - .pi / 2) < 0.001)
    }

    @Test func draggingInsideMoves() {
        let (state, published) = host()
        drag(state, from: CGPoint(x: 52, y: 52), to: CGPoint(x: 82, y: 42))
        #expect(published().layers[0].transform.position == CGPoint(x: 80, y: 40))
    }
}
