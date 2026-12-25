import CoreGraphics
import Foundation
import Testing
@testable import Paintbrush

@Suite("Filter cancellation")
struct FilterCancellationTests {
    private func solidImage(width: Int, height: Int) -> CGImage {
        Bitmap.render(size: CGSize(width: width, height: height)) { context in
            context.setFillColor(red: 0.8, green: 0.2, blue: 0.3, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    @Test func preCancelledFilterRenderReturnsNilWithoutCaching() async {
        let image = LayerImage(solidImage(width: 64, height: 64))
        var filter = LayerFilter(kind: .median)
        filter.setValue(4, at: 0)
        var layer = Layer(name: "Test", image: image, canvasSize: CGSize(width: 64, height: 64))
        layer.filters = [filter]
        let key = FilterCache.Key(layer: layer, maxPixelSize: nil)

        let task = Task<CGImage?, Never> {
            await Task.yield()
            return await FilterCache.shared.render(for: key, source: image)
        }
        task.cancel()
        let result = await task.value

        #expect(result == nil)
        #expect(FilterCache.shared.cached(key) == nil)
    }

    @Test func cancellingInFlightHeavyFilterAbortsCleanly() async {
        let image = LayerImage(solidImage(width: 512, height: 512))
        var filter = LayerFilter(kind: .surfaceBlur)
        filter.setValue(24, at: 0)
        filter.setValue(30, at: 1)
        var layer = Layer(name: "Heavy", image: image, canvasSize: CGSize(width: 512, height: 512))
        layer.filters = [filter]
        let key = FilterCache.Key(layer: layer, maxPixelSize: nil)

        let task = Task<CGImage?, Never> {
            await FilterCache.shared.render(for: key, source: image)
        }
        try? await Task.sleep(for: .milliseconds(5))
        task.cancel()
        let result = await task.value

        if result == nil {
            #expect(FilterCache.shared.cached(key) == nil)
        }
    }

    @Test func uncancelledFilterRenderSucceeds() async {
        let image = LayerImage(solidImage(width: 32, height: 32))
        var filter = LayerFilter(kind: .invert)
        filter.amount = 1
        var layer = Layer(name: "Invert", image: image, canvasSize: CGSize(width: 32, height: 32))
        layer.filters = [filter]
        let key = FilterCache.Key(layer: layer, maxPixelSize: nil)

        let result = await FilterCache.shared.render(for: key, source: image)
        #expect(result != nil)
        #expect(FilterCache.shared.cached(key) != nil)
    }
}
