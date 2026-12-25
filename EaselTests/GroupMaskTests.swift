import CoreGraphics
import Foundation
import Testing
@testable import Easel
@testable import Paintbrush

@Suite("Group masks")
struct GroupMaskTests {
    /// A red 8×4 canvas in a group whose mask, a 4×4 square, covers the left
    /// half.
    private func masked(blendMode: LayerBlendMode? = nil) -> Composition {
        let size = CGSize(width: 8, height: 4)
        var group = LayerGroup(name: "Group", blendMode: blendMode)
        group.mask = GroupMask(
            image: LayerImage(TestImages.solid(.white, width: 4, height: 4)),
            transform: LayerTransform(position: CGPoint(x: 2, y: 2))
        )
        var layer = Layer(name: "Red", image: LayerImage(TestImages.solid(RGBAColor(red: 1, green: 0, blue: 0), width: 8, height: 4)), canvasSize: size)
        layer.groupID = group.id
        return Composition(size: size, layers: [layer], groups: [group])
    }

    @Test func masksHideWhatIsInTheGroupPastThem() {
        let image = CompositionRenderer.render(masked())
        #expect(TestImages.isRed(image, x: 1, y: 1))
        #expect(TestImages.isClear(image, x: 6, y: 1))
    }

    /// A masked group that passes through is put together on its own first,
    /// so the mask can cover it.
    @Test func maskedGroupsAreDrawnTogether() throws {
        let items = masked().drawItems
        guard case .group = try #require(items.first) else {
            Issue.record("Expected the masked group to be drawn as one")
            return
        }
    }

    @Test func turnedOffMasksShowEverything() {
        var composition = masked()
        composition.groups[0].mask?.isEnabled = false
        #expect(TestImages.isRed(CompositionRenderer.render(composition), x: 6, y: 1))
    }

    /// The mask goes where the canvas takes the layers.
    @Test func masksFollowTheCanvas() {
        var composition = masked()
        composition.flip(horizontal: true)
        let flipped = CompositionRenderer.render(composition)
        #expect(TestImages.isClear(flipped, x: 1, y: 1))
        #expect(TestImages.isRed(flipped, x: 6, y: 1))

        composition.resizeImage(to: CGSize(width: 16, height: 8))
        let grown = CompositionRenderer.render(composition)
        #expect(TestImages.isClear(grown, x: 4, y: 4))
        #expect(TestImages.isRed(grown, x: 12, y: 4))
    }

    @Test func masksAreWrittenToPhotoshopFiles() throws {
        var composition = masked()
        let read = try PSDReader.composition(from: try PSDWriter.data(for: composition))
        #expect(read.groups.first?.mask?.isEnabled == true)
        let image = CompositionRenderer.render(read)
        #expect(TestImages.isRed(image, x: 1, y: 1))
        #expect(TestImages.isClear(image, x: 6, y: 1))

        composition.groups[0].mask?.isEnabled = false
        let off = try PSDReader.composition(from: try PSDWriter.data(for: composition, large: true))
        #expect(off.groups.first?.mask?.isEnabled == false)
        #expect(TestImages.isRed(CompositionRenderer.render(off), x: 6, y: 1))
        // Turned back on, it still hides what it hid.
        var on = off
        on.groups[0].mask?.isEnabled = true
        #expect(TestImages.isClear(CompositionRenderer.render(on), x: 6, y: 1))
    }

    @Test func masksAreSavedWithTheDocument() throws {
        var composition = masked()
        composition.groups[0].mask?.isEnabled = false
        let read = try CompositionArchive.composition(from: try CompositionArchive.fileWrapper(for: composition))
        let mask = try #require(read.groups.first?.mask)
        #expect(mask.isEnabled == false)
        #expect(mask.transform == composition.groups[0].mask?.transform)
        #expect(mask.image.size == CGSize(width: 4, height: 4))
    }
}

@MainActor
@Suite("Group mask editing")
struct GroupMaskEditingTests {
    private func host(size: CGSize = CGSize(width: 20, height: 20), mask: GroupMask? = nil) -> (EditorState, () -> Composition, UUID) {
        let state = EditorState()
        var group = LayerGroup(name: "Group")
        group.mask = mask
        var layer = Layer(
            name: "Red",
            image: LayerImage(TestImages.solid(RGBAColor(red: 1, green: 0, blue: 0), width: Int(size.width), height: Int(size.height))),
            canvasSize: size
        )
        layer.groupID = group.id
        let composition = Composition(size: size, layers: [layer], groups: [group])
        nonisolated(unsafe) var published = composition
        state.attach(to: composition) { published = $0 }
        state.activeGroupID = group.id
        return (state, { published }, group.id)
    }

    private func waitUntilIdle(_ state: EditorState) async throws {
        for _ in 0..<200 where state.isBusy { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func addMaskRevealsAllOrSelectionAndTargetsGroupMask() {
        let (state, published, _) = host()
        state.selection = Selection(shape: .rectangle(CGRect(x: 0, y: 0, width: 10, height: 20)))
        state.addMask()
        #expect(state.isEditingMask)
        #expect(state.editsGroupMask)
        #expect(!state.editsMask)
        #expect(state.editsAnyMask)
        let image = CompositionRenderer.render(published())
        #expect(TestImages.isRed(image, x: 5, y: 10))
        #expect(TestImages.isClear(image, x: 15, y: 10))
    }

    @Test func toggleInvertFillSelectionAndDeleteGroupMask() {
        let (state, published, _) = host()
        state.selection = Selection(shape: .rectangle(CGRect(x: 0, y: 0, width: 10, height: 20)))
        state.addMask()

        state.setMaskEnabled(false)
        #expect(published().groups[0].mask?.isEnabled == false)
        #expect(TestImages.isRed(CompositionRenderer.render(published()), x: 15, y: 10))

        state.setMaskEnabled(true)
        state.invertMask()
        let inverted = CompositionRenderer.render(published())
        #expect(TestImages.isClear(inverted, x: 5, y: 10))
        #expect(TestImages.isRed(inverted, x: 15, y: 10))

        state.selection = Selection(shape: .rectangle(CGRect(x: 0, y: 0, width: 10, height: 20)))
        state.maskSelection(reveal: true)
        let revealed = CompositionRenderer.render(published())
        #expect(TestImages.isRed(revealed, x: 5, y: 10))
        #expect(TestImages.isRed(revealed, x: 15, y: 10))

        state.maskSelection(reveal: false)
        let hidden = CompositionRenderer.render(published())
        #expect(TestImages.isClear(hidden, x: 5, y: 10))
        #expect(TestImages.isRed(hidden, x: 15, y: 10))

        state.fillMask(reveal: false)
        let allHidden = CompositionRenderer.render(published())
        #expect(TestImages.isClear(allHidden, x: 5, y: 10))
        #expect(TestImages.isClear(allHidden, x: 15, y: 10))

        state.fillMask(reveal: true)
        let allRevealed = CompositionRenderer.render(published())
        #expect(TestImages.isRed(allRevealed, x: 5, y: 10))
        #expect(TestImages.isRed(allRevealed, x: 15, y: 10))

        state.deleteMask()
        #expect(published().groups[0].mask == nil)
        #expect(!state.isEditingMask)
        #expect(!state.editsGroupMask)
    }

    @Test func paintingOnGroupMaskHidesWithBrushAndRevealsWithEraser() async throws {
        let (state, published, _) = host()
        state.addMask()
        state.tool = .brush
        state.brush.size = 6
        state.brush.softness = 0
        state.toolBegan(at: CGPoint(x: 2, y: 10), pressure: 1)
        state.toolMoved(to: [StrokePoint(location: CGPoint(x: 18, y: 10), pressure: 1)])
        state.toolEnded(isTap: false, at: CGPoint(x: 18, y: 10))
        try await waitUntilIdle(state)

        let afterBrush = CompositionRenderer.render(published())
        #expect(TestImages.isClear(afterBrush, x: 10, y: 10))
        #expect(TestImages.isRed(afterBrush, x: 10, y: 2))
        // Layer pixels themselves are untouched.
        #expect(TestImages.isRed(published().layers[0].image.cgImage, x: 10, y: 10))

        state.tool = .eraser
        state.eraser.size = 6
        state.eraser.softness = 0
        state.toolBegan(at: CGPoint(x: 8, y: 10), pressure: 1)
        state.toolMoved(to: [StrokePoint(location: CGPoint(x: 12, y: 10), pressure: 1)])
        state.toolEnded(isTap: false, at: CGPoint(x: 12, y: 10))
        try await waitUntilIdle(state)

        let afterEraser = CompositionRenderer.render(published())
        #expect(TestImages.isRed(afterEraser, x: 10, y: 10))
    }

    @Test func subCanvasGroupMaskInvertsAndRevealsPastOriginalBounds() async throws {
        let subMask = GroupMask(
            image: LayerImage(TestImages.solid(.white, width: 10, height: 20)),
            transform: LayerTransform(position: CGPoint(x: 5, y: 10))
        )
        let (state, published, _) = host(mask: subMask)
        state.isEditingMask = true
        state.tool = .eraser
        state.eraser.size = 6
        state.eraser.softness = 0
        state.toolBegan(at: CGPoint(x: 15, y: 10), pressure: 1)
        state.toolMoved(to: [StrokePoint(location: CGPoint(x: 16, y: 10), pressure: 1)])
        state.toolEnded(isTap: false, at: CGPoint(x: 16, y: 10))
        try await waitUntilIdle(state)

        let afterReveal = CompositionRenderer.render(published())
        #expect(TestImages.isRed(afterReveal, x: 5, y: 10))
        #expect(TestImages.isRed(afterReveal, x: 15, y: 10))

        state.invertMask()
        let afterInvert = CompositionRenderer.render(published())
        #expect(TestImages.isClear(afterInvert, x: 5, y: 10))
        #expect(TestImages.isClear(afterInvert, x: 15, y: 10))
        #expect(TestImages.isRed(afterInvert, x: 15, y: 2))
    }

    @Test func gradientOnGroupMaskFadesGroup() async throws {
        let (state, published, _) = host()
        state.addMask()
        state.tool = .gradient
        state.toolBegan(at: CGPoint(x: 0, y: 10), pressure: 1)
        state.toolMoved(to: [StrokePoint(location: CGPoint(x: 20, y: 10), pressure: 1)])
        state.toolEnded(isTap: false, at: CGPoint(x: 20, y: 10))
        try await waitUntilIdle(state)

        let image = CompositionRenderer.render(published())
        #expect(TestImages.pixel(image, x: 1, y: 10).alpha < TestImages.pixel(image, x: 18, y: 10).alpha)
    }

    @Test func blockersAndSwitchingSelection() {
        let (state, _, groupID) = host()
        state.addMask()
        state.tool = .censor
        #expect(state.paintingBlocker() != nil)
        state.tool = .brush
        #expect(state.paintingBlocker() == nil)

        state.updateGroup(groupID) { $0.isLocked = true }
        #expect(state.paintingBlocker() != nil)
        state.updateGroup(groupID) { $0.isLocked = false; $0.isVisible = false }
        #expect(state.paintingBlocker() != nil)
        state.updateGroup(groupID) { $0.isVisible = true }
        #expect(state.paintingBlocker() == nil)

        state.activeGroupID = nil
        #expect(!state.isEditingMask)
        #expect(!state.editsGroupMask)
    }

    @Test func editedAndAddedGroupMasksRoundTripThroughArchivePSDAndPXD() async throws {
        let red = PXDPixels.bgra(0, 0, 255, width: 8, height: 4)
        let original = try PXDBuilder(canvas: (8, 4), layers: [
            .init(identifier: "GROUP", index: 0, type: 4, name: "Group", position: CGPoint(x: 4, y: 2),
                  size: CGSize(width: 8, height: 4), blend: "pass"),
            .init(identifier: "RED", parent: "GROUP", index: 0, type: 1, name: "Red", position: CGPoint(x: 4, y: 2),
                  size: CGSize(width: 8, height: 4), pixels: red),
        ], zipped: true).build()

        let composition = try PXDReader.composition(from: original)
        let state = EditorState()
        nonisolated(unsafe) var published = composition
        state.attach(to: composition) { published = $0 }
        state.activeGroupID = try #require(composition.groups.first?.id)

        // Add a mask from selection (left half) to an existing unmasked PXD group.
        state.selection = Selection(shape: .rectangle(CGRect(x: 0, y: 0, width: 4, height: 4)))
        state.addMask()

        // Round-trip through Easel archive, PSD, and PXD.
        let archived = try CompositionArchive.composition(from: try CompositionArchive.fileWrapper(for: published))
        #expect(TestImages.isRed(CompositionRenderer.render(archived), x: 1, y: 1))
        #expect(TestImages.isClear(CompositionRenderer.render(archived), x: 6, y: 1))

        let psd = try PSDReader.composition(from: try PSDWriter.data(for: published))
        #expect(psd.groups.first?.mask?.isEnabled == true)
        #expect(TestImages.isRed(CompositionRenderer.render(psd), x: 1, y: 1))
        #expect(TestImages.isClear(CompositionRenderer.render(psd), x: 6, y: 1))

        let pxdWrapper = try PXDWriter.fileWrapper(for: published, original: original)
        let pxd = try PXDReader.composition(from: pxdWrapper)
        #expect(pxd.groups.first?.mask?.isEnabled == true)
        #expect(TestImages.isRed(CompositionRenderer.render(pxd), x: 1, y: 1))
        #expect(TestImages.isClear(CompositionRenderer.render(pxd), x: 6, y: 1))

        // Invert and disable the mask, then round-trip through PSD and PXD again.
        state.invertMask()
        state.setMaskEnabled(false)

        let psdOff = try PSDReader.composition(from: try PSDWriter.data(for: published))
        #expect(psdOff.groups.first?.mask?.isEnabled == false)
        #expect(TestImages.isRed(CompositionRenderer.render(psdOff), x: 1, y: 1))
        var psdReenabled = psdOff
        psdReenabled.groups[0].mask?.isEnabled = true
        #expect(TestImages.isClear(CompositionRenderer.render(psdReenabled), x: 1, y: 1))
        #expect(TestImages.isRed(CompositionRenderer.render(psdReenabled), x: 6, y: 1))

        let pxdOffWrapper = try PXDWriter.fileWrapper(for: published, original: pxdWrapper)
        let pxdOff = try PXDReader.composition(from: pxdOffWrapper)
        #expect(pxdOff.groups.first?.mask?.isEnabled == false)
        var pxdReenabled = pxdOff
        pxdReenabled.groups[0].mask?.isEnabled = true
        #expect(TestImages.isClear(CompositionRenderer.render(pxdReenabled), x: 1, y: 1))
        #expect(TestImages.isRed(CompositionRenderer.render(pxdReenabled), x: 6, y: 1))
    }
}
