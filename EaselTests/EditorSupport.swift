import CoreGraphics
@testable import Easel
@testable import Paintbrush

/// An editor selecting on a 40 pixel picture, red on the left and blue on the right.
@MainActor
func editor() -> EditorState {
    let canvas = CGSize(width: 40, height: 40)
    let state = EditorState()
    state.attach(to: Composition(size: canvas, layers: [
        Layer(name: "Halves", image: LayerImage(TestImages.halves(width: 40, height: 40)), canvasSize: canvas),
    ])) { _ in }
    state.viewportSize = CGSize(width: 400, height: 400)
    state.tool = .select
    return state
}
