import CoreGraphics
import SwiftUI
import Testing
@testable import Easel
@testable import Paintbrush

@MainActor
@Suite("Canvas parity")
struct CanvasParityTests {
    private let size = CGSize(width: 32, height: 32)

    private func solid(_ red: Double, _ green: Double, _ blue: Double, alpha: Double = 1, size: CGSize? = nil) -> CGImage {
        Bitmap.solid(size: size ?? self.size, color: RGBAColor(red: red, green: green, blue: blue, alpha: alpha))
    }

    private func gray(_ white: Double, alpha: Double = 1, size: CGSize? = nil) -> CGImage {
        solid(white, white, white, alpha: alpha, size: size)
    }

    private func halfMask(size: CGSize? = nil) -> LayerMask {
        let size = size ?? self.size
        let image = Bitmap.render(size: size) { context in
            context.setFillColor(RGBAColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: size.width / 2, height: size.height))
        }
        return LayerMask(image: LayerImage(image))
    }

    private func centerSquare(size: CGSize? = nil, color: RGBAColor) -> CGImage {
        let size = size ?? self.size
        return Bitmap.render(size: size) { context in
            context.setFillColor(color.cgColor)
            context.fill(CGRect(x: size.width / 4, y: size.height / 4, width: size.width / 2, height: size.height / 2))
        }
    }

    private func renderLive(_ composition: Composition, background: RGBAColor? = nil) async -> CGImage {
        let state = EditorState()
        let history = CompositionHistory()
        state.attach(to: composition) { _ in }
        state.viewportSize = CGSize(width: composition.size.width + 32, height: composition.size.height + 32)

        for layer in composition.layers {
            if layer.isStyled { _ = state.styledDisplay(for: layer) }
            if layer.hasActiveFilters { _ = state.displayImage(for: layer) }
        }
        for _ in 0..<200 {
            if composition.layers.allSatisfy({ state.showsCurrentPixels(of: $0) }) { break }
            try? await Task.sleep(for: .milliseconds(10))
        }

        let viewport = state.viewport
        let view = ZStack(alignment: .topLeading) {
            if let background {
                Rectangle()
                    .fill(background.color)
                    .frame(width: viewport.canvasFrame.width, height: viewport.canvasFrame.height)
                    .offset(x: viewport.canvasFrame.minX, y: viewport.canvasFrame.minY)
            }
            CanvasView(composition: composition, state: state, history: history, showsChrome: false)
        }
        .frame(width: viewport.viewportSize.width, height: viewport.viewportSize.height, alignment: .topLeading)

        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        renderer.isOpaque = false
        let full = renderer.cgImage!
        return full.cropping(to: viewport.canvasFrame.integral)!
    }

    private func assertParity(
        _ composition: Composition,
        background: RGBAColor? = nil,
        tolerance: Int = 3,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        let live = await renderLive(composition, background: background)
        let exported = CompositionRenderer.render(composition, background: background)
        #expect(live.width == exported.width, sourceLocation: sourceLocation)
        #expect(live.height == exported.height, sourceLocation: sourceLocation)

        let livePixels = Bitmap.pixels(of: live)!
        let exportedPixels = Bitmap.pixels(of: exported)!
        var maxDelta = 0
        var worstIndex = 0
        for index in livePixels.bytes.indices {
            let delta = abs(Int(livePixels.bytes[index]) - Int(exportedPixels.bytes[index]))
            if delta > maxDelta {
                maxDelta = delta
                worstIndex = index
            }
        }
        let pixelIndex = worstIndex / 4
        let x = pixelIndex % live.width
        let y = pixelIndex / live.width
        let channel = worstIndex % 4
        #expect(
            maxDelta <= tolerance,
            "Max channel delta \(maxDelta) > \(tolerance) at (\(x), \(y)) channel \(channel): live=\(livePixels.bytes[worstIndex]) exported=\(exportedPixels.bytes[worstIndex])",
            sourceLocation: sourceLocation
        )
    }

    @Test(arguments: [
        LayerBlendMode.normal,
        .multiply,
        .screen,
        .overlay,
        .darken,
        .lighten,
        .difference,
        .exclusion,
        .softLight,
        .hardLight,
        .colorDodge,
        .colorBurn,
    ])
    func standardBlendModesMatchExport(mode: LayerBlendMode) async {
        let back = Layer(name: "Back", image: LayerImage(gray(0.65)), canvasSize: size)
        var top = Layer(name: "Top", image: LayerImage(gray(0.35, alpha: 0.75)), canvasSize: size)
        top.blendMode = mode
        await assertParity(Composition(size: size, layers: [back, top]))
    }

    @Test(arguments: [
        LayerBlendMode.linearLight,
        .vividLight,
        .pinLight,
        .hardMix,
        .subtract,
        .divide,
        .darkerColor,
        .lighterColor,
        .dissolve,
    ])
    func customBlendModesMatchExport(mode: LayerBlendMode) async {
        let back = Layer(name: "Back", image: LayerImage(gray(0.65)), canvasSize: size)
        var top = Layer(name: "Top", image: LayerImage(gray(0.35, alpha: 0.5)), canvasSize: size)
        top.blendMode = mode
        await assertParity(Composition(size: size, layers: [back, top]))
    }

    @Test func adjustmentLayerWithMaskMatchesExport() async {
        let back = Layer(name: "Back", image: LayerImage(gray(0.7)), canvasSize: size)
        var adjustment = Composition(size: size, layers: []).adjustmentLayer(.invert)
        adjustment.opacity = 0.8
        adjustment.mask = halfMask()
        await assertParity(Composition(size: size, layers: [back, adjustment]))
    }

    @Test func colorAdjustmentLayerWithBlendModeAndMaskMatchesExport() async {
        let back = Layer(name: "Back", image: LayerImage(solid(0.55, 0.35, 0.65)), canvasSize: size)
        var adjustment = Composition(size: size, layers: []).adjustmentLayer(.blackAndWhite)
        adjustment.blendMode = .multiply
        adjustment.opacity = 0.75
        adjustment.mask = halfMask()
        await assertParity(Composition(size: size, layers: [back, adjustment]), tolerance: 6)
    }

    @Test func clippingGroupMatchesExport() async {
        let bg = Layer(name: "BG", image: LayerImage(gray(0.9)), canvasSize: size)
        let base = Layer(
            name: "Base",
            image: LayerImage(centerSquare(color: RGBAColor(red: 0.5, green: 0.5, blue: 0.5))),
            canvasSize: size
        )
        var clipped = Layer(name: "Clipped", image: LayerImage(gray(0.3, alpha: 0.7)), canvasSize: size)
        clipped.isClipped = true
        clipped.blendMode = .multiply
        var clippedCustom = Layer(name: "ClippedCustom", image: LayerImage(gray(0.2, alpha: 0.5)), canvasSize: size)
        clippedCustom.isClipped = true
        clippedCustom.blendMode = .subtract
        await assertParity(Composition(size: size, layers: [bg, base, clipped, clippedCustom]))
    }

    @Test func groupOpacityAndPassThroughMatchExport() async {
        let bg = Layer(name: "BG", image: LayerImage(gray(0.75)), canvasSize: size)

        var passThroughGroup = LayerGroup(name: "PassThrough")
        passThroughGroup.opacity = 0.6
        passThroughGroup.blendMode = nil
        var passChild = Layer(name: "Child", image: LayerImage(gray(0.3)), canvasSize: size)
        passChild.blendMode = .multiply
        passChild.groupID = passThroughGroup.id

        await assertParity(Composition(size: size, layers: [bg, passChild], groups: [passThroughGroup]))

        var isolatedGroup = LayerGroup(name: "Isolated")
        isolatedGroup.opacity = 0.65
        isolatedGroup.blendMode = .normal
        isolatedGroup.mask = GroupMask(
            image: halfMask().image,
            transform: LayerTransform(position: CGPoint(x: size.width / 2, y: size.height / 2))
        )
        var isolatedChild = Layer(name: "IsolatedChild", image: LayerImage(gray(0.25)), canvasSize: size)
        isolatedChild.groupID = isolatedGroup.id

        await assertParity(Composition(size: size, layers: [bg, isolatedChild], groups: [isolatedGroup]))
    }

    @Test func layerEffectsMatchExport() async {
        let bg = Layer(name: "BG", image: LayerImage(solid(0.95, 0.95, 0.95)), canvasSize: size)
        var styled = Layer(
            name: "Styled",
            image: LayerImage(centerSquare(color: RGBAColor(red: 0.2, green: 0.45, blue: 0.85))),
            canvasSize: size
        )
        var shadow = LayerEffect(kind: .dropShadow)
        shadow.opacity = 0.6
        shadow.angle = 90
        shadow.distance = 3
        shadow.size = 3
        var stroke = LayerEffect(kind: .stroke)
        stroke.color = RGBAColor(red: 0.9, green: 0.2, blue: 0.2)
        stroke.size = 2
        var overlay = LayerEffect(kind: .colorOverlay)
        overlay.color = RGBAColor(red: 0.1, green: 0.7, blue: 0.3)
        overlay.opacity = 0.35
        styled.effects = [shadow, stroke, overlay]
        await assertParity(Composition(size: size, layers: [bg, styled]), tolerance: 6)
    }
}
