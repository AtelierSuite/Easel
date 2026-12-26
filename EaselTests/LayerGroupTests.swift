import CoreGraphics
import Foundation
import Testing
@testable import Easel
@testable import Paintbrush

@Suite("Layer groups")
struct LayerGroupTests {
    private let size = CGSize(width: 8, height: 8)

    private func layer(_ name: String, _ color: RGBAColor, group: UUID? = nil) -> Layer {
        var layer = Layer(name: name, image: LayerImage(TestImages.solid(color, width: 8, height: 8)), canvasSize: size)
        layer.groupID = group
        return layer
    }

    @Test func hiddenGroupsHideTheirLayers() {
        let group = LayerGroup(name: "G", isVisible: false)
        let composition = Composition(size: size, layers: [
            layer("Red", RGBAColor(red: 1, green: 0, blue: 0)),
            layer("Blue", RGBAColor(red: 0, green: 0, blue: 1), group: group.id),
        ], groups: [group])
        #expect(TestImages.isRed(CompositionRenderer.render(composition), x: 4, y: 4))
    }

    @Test func nestedGroupsMultiplyOpacity() {
        let outer = LayerGroup(name: "Outer", opacity: 0.5)
        let inner = LayerGroup(name: "Inner", parentID: outer.id, opacity: 0.5)
        let composition = Composition(size: size, layers: [layer("Ink", .black, group: inner.id)], groups: [outer, inner])
        #expect(abs(composition.displayLayers[0].opacity - 0.25) < 0.0001)
    }

    /// The middle pixel of the picture with its first group at `opacity`.
    private func middle(_ composition: Composition, groupOpacity: Double) -> (red: Double, green: Double, blue: Double, alpha: Double) {
        var composition = composition
        composition.groups[0].opacity = groupOpacity
        return TestImages.pixel(CompositionRenderer.render(composition), x: 4, y: 4)
    }

    /// Blue covering red in a group at half strength shows half of what
    /// was beneath the group and half of the blue, and none of the red.
    @Test func passThroughGroupsFadeAsOne() {
        let group = LayerGroup(name: "G")
        let composition = Composition(size: size, layers: [
            layer("White", .white),
            layer("Red", RGBAColor(red: 1, green: 0, blue: 0), group: group.id),
            layer("Blue", RGBAColor(red: 0, green: 0, blue: 1), group: group.id),
        ], groups: [group])
        let beneath = middle(composition, groupOpacity: 0), full = middle(composition, groupOpacity: 1)
        let half = middle(composition, groupOpacity: 0.5)
        #expect(abs(half.red - (beneath.red + full.red) / 2) < 2)
        #expect(abs(half.green - (beneath.green + full.green) / 2) < 2)
        #expect(abs(half.blue - (beneath.blue + full.blue) / 2) < 2)
        #expect(abs(half.red - half.green) < 2)
        #expect(half.alpha > 250)
    }

    /// With a layer that mixes with what is beneath, the group still
    /// passes through: multiplied into the white, then shown at half.
    @Test func fadedGroupsStillPassThrough() throws {
        var group = LayerGroup(name: "G")
        var red = layer("Red", RGBAColor(red: 1, green: 0, blue: 0), group: group.id)
        red.blendMode = .multiply
        let composition = Composition(size: size, layers: [layer("White", .white), red], groups: [group])
        let beneath = middle(composition, groupOpacity: 0), full = middle(composition, groupOpacity: 1)
        let half = middle(composition, groupOpacity: 0.5)
        #expect(full.green < 100 && beneath.green > 250)
        #expect(abs(half.red - (beneath.red + full.red) / 2) < 2)
        #expect(abs(half.green - (beneath.green + full.green) / 2) < 2)
        #expect(half.alpha > 250)

        group.opacity = 0.5
        var faded = Composition(size: size, layers: [layer("White", .white), red], groups: [group])
        guard case .faded = try #require(faded.drawItems.last) else {
            Issue.record("Expected the group to fade over what is beneath")
            return
        }
        // Over nothing, multiplying shows the layer itself, at half.
        faded.layers.removeFirst()
        let alone = TestImages.pixel(CompositionRenderer.render(faded), x: 4, y: 4)
        #expect(abs(alone.red - full.red) < 3)
        #expect(alone.alpha > 120 && alone.alpha < 135)
    }

    @Test func normalizingKeepsGroupsTogetherAndDropsEmptyOnes() {
        let group = LayerGroup(name: "G")
        let empty = LayerGroup(name: "Empty")
        var composition = Composition(size: size, layers: [
            layer("A", .black, group: group.id), layer("B", .white), layer("C", .black, group: group.id),
        ], groups: [group, empty])
        composition.normalizeGroups()
        #expect(composition.layers.map(\.name) == ["A", "C", "B"])
        #expect(composition.groups.map(\.name) == ["G"])
    }

    @Test func rowsListHeadersAboveTheirLayers() {
        var group = LayerGroup(name: "G")
        let composition = Composition(size: size, layers: [
            layer("Bottom", .black), layer("In", .black, group: group.id), layer("Top", .black),
        ], groups: [group])
        let names = composition.layerListRows.map { row -> String in
            switch row {
            case .group(let group, let depth): return "[\(group.name)]\(depth)"
            case .layer(let layer, let depth): return "\(layer.name)\(depth)"
            }
        }
        #expect(names == ["Top0", "[G]0", "In1", "Bottom0"])
        group.isExpanded = false
        let collapsed = Composition(size: size, layers: composition.layers, groups: [group])
        #expect(collapsed.layerListRows.count == 3)
    }

    @Test func draggingUnderAHeaderJoinsTheGroup() {
        let group = LayerGroup(name: "G")
        var composition = Composition(size: size, layers: [
            layer("Bottom", .black), layer("In", .black, group: group.id), layer("Top", .black),
        ], groups: [group])
        // Rows: Top, [G], In, Bottom. Drag Top to just under the header.
        composition.moveLayer(fromRow: 0, toRow: 2)
        #expect(composition.layers.first { $0.name == "Top" }?.groupID == group.id)
        #expect(composition.layers.map(\.name) == ["Bottom", "In", "Top"])
        // Drag it back out above the group.
        let rows = composition.layerListRows
        let from = rows.firstIndex { $0.id == composition.layers[2].id }!
        composition.moveLayer(fromRow: from, toRow: 0)
        #expect(composition.layers.last?.groupID == nil)
    }

    @Test func mergingDownInAGroupStaysInIt() throws {
        let group = LayerGroup(name: "G")
        var lower = layer("Lower", RGBAColor(red: 1, green: 0, blue: 0), group: group.id)
        lower.isClipped = true
        var composition = Composition(size: size, layers: [
            layer("Base", .black), lower, layer("Upper", RGBAColor(red: 0, green: 0, blue: 1), group: group.id),
        ], groups: [group])
        // The base is outside the group, so the clipped lower layer stands
        // on its own; it stays clipped all the same.
        let mergedID = composition.mergeDown(composition.layers[2].id)
        let merged = try #require(mergedID)
        let result = try #require(composition[merged])
        #expect(result.groupID == group.id)
        #expect(result.isClipped)
        #expect(composition.groups == [group])
        #expect(TestImages.isBlue(result.image.cgImage, x: 4, y: 4))
    }

    @Test func mergingDownIsRefusedWhereItWouldLoseSomething() {
        let group = LayerGroup(name: "G")
        let lockedGroup = LayerGroup(name: "Locked", isLocked: true)
        let red = RGBAColor(red: 1, green: 0, blue: 0)
        var hidden = layer("Hidden", red)
        hidden.isVisible = false
        var adjustment = Composition(size: size, layers: []).adjustmentLayer(.invert)
        adjustment.groupID = nil
        let composition = Composition(size: size, layers: [
            layer("A", red), layer("In group", red, group: group.id),
            layer("B", red), hidden, layer("C", red),
            adjustment, layer("D", red),
            layer("E", red, group: lockedGroup.id), layer("F", red, group: lockedGroup.id),
        ], groups: [group, lockedGroup])
        let mergeable = composition.layers.map { composition.canMergeDown($0.id) }
        // Only the adjustment can go down, into C.
        #expect(mergeable == [false, false, false, false, false, true, false, false, false])
    }

    @Test func groupsAreSaved() throws {
        let group = LayerGroup(name: "Saved", opacity: 0.4, isLocked: true)
        let composition = Composition(size: size, layers: [layer("In", .black, group: group.id)], groups: [group])
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).easel")
        try CompositionArchive.fileWrapper(for: composition).write(to: url, originalContentsURL: nil)
        defer { try? FileManager.default.removeItem(at: url) }
        let read = try CompositionArchive.composition(from: FileWrapper(url: url))
        #expect(read.groups == [group])
        #expect(read.layers[0].groupID == group.id)
    }

    /// Passing through, a group's layers mix with what is beneath it; in
    /// any other mode, only with each other.
    @Test func groupsInABlendModeMixAsOne() {
        let red = RGBAColor(red: 1, green: 0, blue: 0), green = RGBAColor(red: 0, green: 1, blue: 0)
        for mode in [nil, LayerBlendMode.normal] {
            let group = LayerGroup(name: "G", blendMode: mode)
            var screened = layer("Green", green, group: group.id)
            screened.blendMode = .screen
            let composition = Composition(size: size, layers: [layer("Red", red), screened], groups: [group])
            let pixel = TestImages.pixel(CompositionRenderer.render(composition), x: 4, y: 4)
            let alone = TestImages.pixel(screened.image.cgImage, x: 4, y: 4)
            // Screened with red, yellow; on its own, green.
            #expect(mode == nil ? pixel.red > alone.red + 60 : abs(pixel.red - alone.red) < 3)
        }
    }

    @Test func aGroupsOpacityFadesItAsOne() {
        let group = LayerGroup(name: "G", opacity: 0.5, blendMode: .normal)
        let composition = Composition(size: size, layers: [
            layer("White", .white),
            layer("Red", RGBAColor(red: 1, green: 0, blue: 0), group: group.id),
            layer("Black", .black, group: group.id),
        ], groups: [group])
        // Half black over white: the red under the black never shows.
        let pixel = TestImages.pixel(CompositionRenderer.render(composition), x: 4, y: 4)
        #expect(abs(pixel.red - pixel.green) < 4)
        #expect(pixel.red > 100 && pixel.red < 160)
    }

    @Test func groupBlendModesAreSavedAndOldFilesPassThrough() throws {
        let group = LayerGroup(name: "Saved", blendMode: .multiply)
        let data = try JSONEncoder().encode(group)
        #expect(try JSONDecoder().decode(LayerGroup.self, from: data) == group)
        var older = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        older["blendMode"] = nil
        let read = try JSONDecoder().decode(LayerGroup.self, from: JSONSerialization.data(withJSONObject: older))
        #expect(read.blendMode == nil)
    }

    @Test func groupBlendModesSurviveAPhotoshopRoundTrip() throws {
        let multiplied = LayerGroup(name: "Multiplied", blendMode: .multiply)
        let passing = LayerGroup(name: "Passing")
        let composition = Composition(size: size, layers: [
            layer("A", .black, group: multiplied.id), layer("B", .white, group: passing.id),
        ], groups: [multiplied, passing])
        let read = try PSDReader.composition(from: try PSDWriter.data(for: composition))
        #expect(read.groups.map(\.name) == ["Multiplied", "Passing"])
        #expect(read.groups.map(\.blendMode) == [.multiply, nil])
    }

    @Test func groupThumbnailsAndColorSamplingMatchFullRender() throws {
        let canvas = CGSize(width: 64, height: 64)
        func solid(_ name: String, _ color: RGBAColor, group: UUID? = nil, blend: LayerBlendMode = .normal) -> Layer {
            var layer = Layer(name: name, image: LayerImage(TestImages.solid(color, width: 64, height: 64)), canvasSize: canvas)
            layer.groupID = group
            layer.blendMode = blend
            return layer
        }
        var masked = LayerGroup(name: "Masked", opacity: 0.6, blendMode: .multiply)
        masked.mask = GroupMask(
            image: LayerImage(TestImages.solid(.white, width: 32, height: 64)),
            transform: LayerTransform(position: CGPoint(x: 16, y: 32))
        )
        let faded = LayerGroup(name: "Faded", opacity: 0.5)
        let composition = Composition(size: canvas, layers: [
            solid("Base", RGBAColor(red: 0.9, green: 0.8, blue: 0.6)),
            solid("Blue", RGBAColor(red: 0.2, green: 0.4, blue: 1), group: masked.id),
            solid("Green", RGBAColor(red: 0, green: 0.8, blue: 0.2), group: faded.id, blend: .screen),
        ], groups: [masked, faded])

        let full = CompositionRenderer.render(composition)
        let thumb = CompositionRenderer.thumbnail(composition, maxPixelSize: 16)
        #expect(thumb.width == 16 && thumb.height == 16)
        for (tx, fx) in [(4, 16), (12, 48)] {
            let a = TestImages.pixel(thumb, x: tx, y: 8)
            let b = TestImages.pixel(full, x: fx, y: 32)
            #expect(abs(a.red - b.red) <= 2)
            #expect(abs(a.green - b.green) <= 2)
            #expect(abs(a.blue - b.blue) <= 2)
            #expect(abs(a.alpha - b.alpha) <= 2)
        }

        let sampler = ColorSampler(composition)
        for point in [CGPoint(x: 8, y: 12), CGPoint(x: 48, y: 40)] {
            let sampled = try #require(CompositionRenderer.color(at: point, in: composition))
            let expected = try #require(sampler.color(at: point))
            #expect(abs(sampled.red - expected.red) < 0.01)
            #expect(abs(sampled.green - expected.green) < 0.01)
            #expect(abs(sampled.blue - expected.blue) < 0.01)
            #expect(abs(sampled.alpha - expected.alpha) < 0.01)
        }
    }
}

@MainActor
@Suite("Group commands")
struct GroupCommandTests {
    private func editor() -> EditorState {
        let state = EditorState()
        state.attach(to: .blank(size: CGSize(width: 10, height: 10))) { _ in }
        return state
    }

    @Test func groupingAndUngrouping() throws {
        let state = editor()
        state.groupActiveLayer()
        let groupID = try #require(state.activeGroupID)
        #expect(state.composition.layers[0].groupID == groupID)
        state.ungroup(groupID)
        #expect(state.composition.groups.isEmpty)
        #expect(state.composition.layers[0].groupID == nil)
    }

    @Test func lockedGroupsLockTheirLayers() throws {
        let state = editor()
        let layerID = try #require(state.activeLayerID)
        state.groupActiveLayer()
        state.updateGroup(state.activeGroupID!) { $0.isLocked = true }
        state.activeLayerID = layerID
        #expect(state.paintingBlocker() != nil)
    }

    @Test func aLockedGroupKeepsItsLayersFromEveryEdit() throws {
        let state = editor()
        let layerID = try #require(state.activeLayerID)
        state.addMask()
        state.groupActiveLayer()
        state.updateGroup(state.activeGroupID!) { $0.isLocked = true }
        state.activeGroupID = nil
        state.activeLayerID = layerID
        let before = state.composition
        state.updateTransform { $0.rotation = 1 }
        state.addFilter(.sepia)
        state.addEffect(.dropShadow)
        state.invertMask()
        state.applyMask()
        state.setClipped(true, of: layerID)
        state.rasterizeLayer(layerID)
        #expect(state.composition == before)
        #expect(state.isActiveLayerLocked)
    }

    @Test func movingAGroupMovesItsLayers() throws {
        let state = editor()
        state.addEmptyLayer()
        let top = try #require(state.activeLayerID)
        state.groupActiveLayer()
        let groupID = try #require(state.activeGroupID)
        state.moveLayer(state.composition.layers[0].id, toGroup: groupID)
        state.activeGroupID = groupID
        state.tool = .move
        state.toolBegan(at: CGPoint(x: 1, y: 1), pressure: 1)
        state.toolMoved(to: [StrokePoint(location: CGPoint(x: 4, y: 3))])
        state.toolEnded(isTap: false, at: CGPoint(x: 4, y: 3))
        #expect(state.composition.layers.allSatisfy { $0.transform.position == CGPoint(x: 8, y: 7) })
        _ = top
    }

    @Test func movingUpAndDownStepsInAndOutOfGroups() throws {
        let state = editor()
        state.addEmptyLayer()
        state.addEmptyLayer()
        let layers = state.composition.layers.map(\.id)
        state.activeLayerID = layers[1]
        state.groupActiveLayer()
        let groupID = try #require(state.activeGroupID)
        func order() -> [Layer.ID] { state.composition.layers.map(\.id) }
        func group(_ id: Layer.ID) -> UUID? { state.composition[id]?.groupID }
        // Moving down onto the group goes into it, at its top.
        state.moveLayer(layers[2], by: -1)
        #expect(order() == layers)
        #expect(group(layers[2]) == groupID)
        // Within it, past the layer beneath.
        state.moveLayer(layers[2], by: -1)
        #expect(order() == [layers[0], layers[2], layers[1]])
        #expect(group(layers[2]) == groupID)
        // From its bottom, out of it.
        state.moveLayer(layers[2], by: -1)
        #expect(order() == [layers[0], layers[2], layers[1]])
        #expect(group(layers[2]) == nil)
        // Up past a layer outside it, then into it from beneath.
        state.moveLayer(layers[0], by: 1)
        #expect(order() == [layers[2], layers[0], layers[1]])
        state.moveLayer(layers[0], by: 1)
        #expect(group(layers[0]) == groupID)
        // From its top, out of it.
        state.moveLayer(layers[1], by: 1)
        #expect(order() == [layers[2], layers[0], layers[1]])
        #expect(group(layers[1]) == nil)
        #expect(group(layers[0]) == groupID)
    }

    @Test func commandsOnASelectedGroupLeaveOtherLayersAlone() throws {
        let state = editor()
        let outside = state.composition.layers[0].id
        state.addEmptyLayer()
        state.groupActiveLayer()
        let groupID = try #require(state.activeGroupID)
        state.activeLayerID = outside
        state.activeGroupID = groupID
        let before = state.composition
        state.duplicateActiveLayer()
        state.mergeActiveLayerDown()
        #expect(state.composition == before)
        state.deleteActive()
        #expect(state.composition.layers.map(\.id) == [outside])
        #expect(state.composition.groups.isEmpty)
    }

    @Test func mergingAGroupLeavesOneLayer() async throws {
        let state = editor()
        state.addEmptyLayer()
        state.groupActiveLayer()
        let groupID = try #require(state.activeGroupID)
        state.moveLayer(state.composition.layers[0].id, toGroup: groupID)
        state.mergeGroup(groupID)
        for _ in 0..<100 where state.isBusy { try await Task.sleep(for: .milliseconds(20)) }
        #expect(state.composition.layers.count == 1)
        #expect(state.composition.groups.isEmpty)
    }
}
