import CoreGraphics
import Testing
@testable import Easel
@testable import Paintbrush

@MainActor
@Suite("History")
struct HistoryTests {
    @Test func replayExistingLayersInAnotherDocument() throws {
        var source = Composition.blank(size: CGSize(width: 16, height: 12))
        let lower = source.layers[0].id
        let rootID = source.duplicate(lower)
        let root = try #require(rootID)
        let upperID = source.duplicate(root)
        let upper = try #require(upperID)
        let state = EditorState()
        state.attach(to: source) { _ in }
        state.recordingLayer = root
        state.update { picture in
            picture[lower]?.opacity = 0.2
            picture[root]?.opacity = 0.4
            picture[upper]?.opacity = 0.6
        }
        state.finishAction(save: true)
        let saved = try CompositionArchive.composition(fromZip: CompositionArchive.zipped(state.composition))
        let action = try #require(saved.recordedAction)
        #expect(action.count == 3)
        #expect(!action.acceptsFlatImages)
        var target = Composition.blank(size: CGSize(width: 24, height: 18))
        let bottom = target.layers[0].id
        let centerID = target.duplicate(bottom)
        let center = try #require(centerID)
        let topID = target.duplicate(center)
        let top = try #require(topID)
        target.recordedAction = action
        target.playAction(on: bottom, batch: false)
        #expect(target.layers.allSatisfy { $0.opacity == 1 })
        target[top]?.isLocked = true
        target.playAction(on: center, batch: false)
        #expect(target.layers.allSatisfy { $0.opacity == 1 })
        target[top]?.isLocked = false
        target.playAction(on: center, batch: false)
        #expect(target.layers.map(\.opacity) == [0.2, 0.4, 0.6])
    }

    @Test(arguments: [true, false])
    func recordedLayerOrderIsRelative(drag: Bool) throws {
        var document = Composition.blank(size: CGSize(width: 16, height: 16))
        let root = document.layers[0].id
        _ = document.duplicate(root)
        _ = document.duplicate(root)
        let state = EditorState()
        state.attach(to: document) { _ in }
        state.recordingLayer = root
        if drag { state.moveLayers(fromDisplayed: [2], toDisplayed: 0) }
        else { state.moveLayer(root, by: 1) }
        state.finishAction(save: true)
        let saved = try CompositionArchive.composition(fromZip: CompositionArchive.zipped(state.composition))
        #expect(saved.recordedAction?.count == 1)
        document.recordedAction = saved.recordedAction
        let target = document.layers[1].id
        document.playAction(on: target, batch: false)
        #expect(document.layers.last?.id == target)
    }

    @Test(arguments: [true, false])
    func recordedSelectionRestoresWithTheArtwork(editOpacity: Bool) throws {
        let source = EditorState()
        source.attach(to: Composition.blank(size: CGSize(width: 20, height: 10))) { _ in }
        source.recordingLayer = source.composition.layers[0].id
        source.selection = Selection(shape: .ellipse(CGRect(x: 1, y: 2, width: 5, height: 4)))
        source.invertSelection()
        if editOpacity { source.update { $0.layers[0].opacity = 0.25 } }
        source.finishAction(save: true)
        let saved = try CompositionArchive.composition(fromZip: CompositionArchive.zipped(source.composition))
        var target = Composition.blank(size: CGSize(width: 40, height: 30))
        target.recordedAction = try #require(saved.recordedAction)
        #expect(target.recordedAction?.editsLayers == editOpacity)
        let state = EditorState()
        let history = CompositionHistory()
        var published = target
        state.attach(to: target) { published = $0 }
        state.edited = { history.record(from: $0, to: $1) }
        history.attach(to: nil, read: { state.read() }, write: { state.write($0) }, restored: { state.showRestored($0) })
        state.actionSelectionChanged = { before, after in
            history.recordSelection(from: before, to: after) { state.selection = $0 }
        }
        state.selectAll()
        let original = state.selection
        state.playAction(on: target.layers[0].id, batch: false)
        let expected = Selection(shape: .ellipse(CGRect(x: 2, y: 6, width: 10, height: 12)), isInverted: true)
        #expect(state.selection == expected)
        #expect(published.layers[0].opacity == (editOpacity ? 0.25 : 1))
        #expect(history.position == 1)
        history.undo()
        #expect(state.selection == original)
        #expect(published == target)
        history.redo()
        #expect(state.selection == expected)
        #expect(published.layers[0].opacity == (editOpacity ? 0.25 : 1))
    }


    @Test func aDragIsOneUndoStep() {
        let state = EditorState()
        let history = CompositionHistory()
        let start = Composition.blank(size: CGSize(width: 10, height: 10))
        var published = start
        state.attach(to: start) { published = $0 }
        state.edited = { history.record(from: $0, to: $1) }
        history.attach(to: nil, read: { state.read() }, write: { state.write($0) }, restored: { state.showRestored($0) })

        state.tool = .move
        state.toolBegan(at: CGPoint(x: 1, y: 1), pressure: 1)
        for step in 2...10 {
            state.toolMoved(to: [StrokePoint(location: CGPoint(x: Double(step), y: 1))])
        }
        state.toolEnded(isTap: false, at: CGPoint(x: 10, y: 1))
        #expect(published.layers[0].transform.position.x == 14)

        history.undo()
        #expect(published.layers[0].transform.position == start.layers[0].transform.position)
    }

    @Test func revertingForgetsTheStepsBeforeIt() {
        let state = EditorState()
        let history = CompositionHistory()
        let start = Composition.blank(size: CGSize(width: 10, height: 10))
        var published = start
        state.attach(to: start) { published = $0 }
        state.edited = { history.record(from: $0, to: $1) }
        history.attach(to: nil, read: { state.read() }, write: { state.write($0) }, restored: { state.showRestored($0) })

        state.updateActiveLayer { $0.opacity = 0.5 }
        #expect(history.canUndo)
        // The file is read again, as it was saved before the edit.
        state.revert(to: start)
        history.reset()
        #expect(state.composition == start)
        #expect(!history.canUndo && !history.canRedo)
        #expect(history.steps.count == 1 && history.position == 0)
        history.undo()
        #expect(state.composition == start)
        #expect(published.layers[0].opacity == 0.5)
    }

    @Test func undoingATurnPutsTheSelectionBackWithIt() {
        let state = EditorState()
        let history = CompositionHistory()
        state.attach(to: Composition.blank(size: CGSize(width: 40, height: 20))) { _ in }
        state.edited = { history.record(from: $0, to: $1) }
        history.attach(to: nil, read: { state.read() }, write: { state.write($0) }, restored: { state.showRestored($0) })
        let selected = Selection(shape: .rectangle(CGRect(x: 0, y: 0, width: 10, height: 5)))
        state.selection = selected
        state.rotateCanvas(clockwise: true)
        let turned = state.selection
        #expect(turned != selected)
        history.undo()
        #expect(state.composition.size == CGSize(width: 40, height: 20))
        #expect(state.selection == selected)
        history.redo()
        #expect(state.selection == turned)
    }

    @Test func aGroupDragCoalescesLikeALayerDrag() {
        var before = Composition.blank(size: CGSize(width: 10, height: 10))
        before.layers.append(before.emptyLayer())
        var after = before
        for index in after.layers.indices { after.layers[index].transform.position.x += 3 }
        let scope = EditScope(from: before, to: after)
        #expect(scope.kind == .transform)
        #expect(scope.coalesces)
        // Anything besides placement is a step of its own.
        after.layers[1].opacity = 0.5
        #expect(!EditScope(from: before, to: after).coalesces)
    }

    @Test func largeCanvasesKeepFewerSteps() {
        let gigabytes: UInt64 = 8 << 30
        #expect(CompositionHistory.levels(for: CGSize(width: 1000, height: 1000), memory: gigabytes) == CompositionHistory.levels)
        #expect(CompositionHistory.levels(for: CGSize(width: 4000, height: 3000), memory: gigabytes) == 22)
        #expect(CompositionHistory.levels(for: CGSize(width: 16000, height: 16000), memory: gigabytes) == 3)
    }

    @Test func adjustmentAndFillSlidersCoalesce() {
        var before = Composition.blank(size: CGSize(width: 10, height: 10))
        before.layers[0].adjustment = LayerFilter(kind: .levels)
        var adjusted = before
        adjusted.layers[0].adjustment?.amount = 0.3
        #expect(EditScope(from: before, to: adjusted).kind == .adjustment)
        #expect(EditScope(from: before, to: adjusted).coalesces)

        var filled = before
        filled.layers[0].fillOpacity = 0.4
        #expect(EditScope(from: before, to: filled).kind == .fill)
        #expect(EditScope(from: before, to: filled).coalesces)

        var removed = before
        removed.layers[0].adjustment = nil
        #expect(!EditScope(from: before, to: removed).coalesces)
    }

    #if os(iOS)
    private func selectionHost(size: CGSize = CGSize(width: 40, height: 20)) -> (EditorState, CompositionHistory) {
        let state = EditorState()
        let history = CompositionHistory()
        var start = Composition.blank(size: size)
        start.layers[0].image = LayerImage(TestImages.solid(RGBAColor(red: 1, green: 0, blue: 0), width: Int(size.width), height: Int(size.height)))
        state.attach(to: start) { _ in }
        state.viewportSize = CGSize(width: 400, height: 200)
        state.edited = { history.record(from: $0, to: $1, tool: state.tool) }
        state.selectionEdited = { before, after in
            history.recordSelection(from: before, to: after) { state.restoreSelection($0) }
        }
        history.attach(to: nil, read: { state.read() }, write: { state.write($0) }, restored: { state.showRestored($0) })
        return (state, history)
    }

    private func nextEvent() async throws {
        try await Task.sleep(for: .milliseconds(20))
    }

    @Test func deselectAndInvertAreUndoable() async throws {
        let (state, history) = selectionHost()
        let rect = Selection(shape: .rectangle(CGRect(x: 4, y: 4, width: 12, height: 8)))
        state.select(rect)
        try await nextEvent()
        state.invertSelection()
        let inverted = state.selection
        try await nextEvent()
        state.deselect()
        try await nextEvent()

        #expect(state.selection == nil)
        #expect(history.steps == [
            String(localized: "History.Opened"),
            String(localized: "Tool.Select"),
            String(localized: "Select.Invert"),
            String(localized: "Select.Deselect"),
        ])

        history.undo()
        #expect(state.selection == inverted)
        history.undo()
        #expect(state.selection == rect)
        history.undo()
        #expect(state.selection == nil)
        history.redo()
        #expect(state.selection == rect)
        history.redo()
        #expect(state.selection == inverted)
        history.redo()
        #expect(state.selection == nil)
    }

    @Test func transformingASelectionIsUndoable() async throws {
        let (state, history) = selectionHost()
        state.tool = .select
        let original = Selection(shape: .rectangle(CGRect(x: 4, y: 4, width: 10, height: 8)))
        state.select(original)
        try await nextEvent()

        #expect(state.beginSelectionHandleDrag(at: CGPoint(x: 9, y: 8)))
        state.continueSelectionHandleDrag(to: CGPoint(x: 19, y: 12))
        state.endSelectionHandleDrag()
        try await nextEvent()
        let moved = try #require(state.selection)
        #expect(moved != original)

        history.undo()
        #expect(state.selection == original)
        history.redo()
        #expect(state.selection == moved)
    }

    @Test func selectionUndoInterleavesWithClearAndCanvasEdits() async throws {
        let (state, history) = selectionHost()
        let selected = Selection(shape: .rectangle(CGRect(x: 0, y: 0, width: 10, height: 10)))
        state.select(selected)
        try await nextEvent()

        state.clearSelection()
        for _ in 0..<100 where state.isBusy { try await Task.sleep(for: .milliseconds(20)) }
        try await nextEvent()
        #expect(TestImages.isClear(state.composition.layers[0].image.cgImage, x: 5, y: 5))

        state.rotateCanvas(clockwise: true)
        let rotated = state.selection
        try await nextEvent()
        #expect(state.composition.size == CGSize(width: 20, height: 40))
        #expect(history.steps.last == String(localized: "History.Canvas"))

        state.deselect()
        try await nextEvent()
        #expect(state.selection == nil)

        history.undo()
        #expect(state.selection == rotated)
        #expect(state.composition.size == CGSize(width: 20, height: 40))

        history.undo()
        #expect(state.selection == selected)
        #expect(state.composition.size == CGSize(width: 40, height: 20))
        #expect(TestImages.isClear(state.composition.layers[0].image.cgImage, x: 5, y: 5))

        history.undo()
        #expect(state.selection == selected)
        #expect(TestImages.isRed(state.composition.layers[0].image.cgImage, x: 5, y: 5))

        history.undo()
        #expect(state.selection == nil)

        history.jump(to: 3)
        #expect(state.composition.size == CGSize(width: 20, height: 40))
        #expect(state.selection == rotated)
    }
    #endif
}

@MainActor
@Suite("Host echoes")
struct HostEchoTests {
    @Test func aLateEchoOfAnOlderEditIsIgnoredAndCorrected() {
        let state = EditorState()
        var published = Composition.blank(size: CGSize(width: 10, height: 10))
        state.attach(to: published) { published = $0 }
        state.updateActiveLayer { $0.opacity = 0.5 }
        let middle = state.composition
        state.updateActiveLayer { $0.opacity = 0.2 }
        // The document is stepped back behind the editor's back.
        published = middle
        state.sync(middle)
        #expect(state.composition.layers[0].opacity == 0.2)
        #expect(published.layers[0].opacity == 0.2)
    }

    @Test func aChangeFromTheHostIsTakenIn() {
        let state = EditorState()
        state.attach(to: .blank(size: CGSize(width: 10, height: 10))) { _ in }
        var reverted = Composition.blank(size: CGSize(width: 20, height: 20))
        reverted.layers[0].name = "Reverted"
        state.sync(reverted)
        #expect(state.composition.layers[0].name == "Reverted")
    }
}

@Suite("Group mask history")
struct GroupMaskHistoryTests {
    @Test func maskStrokesAreStepsOfTheirOwn() {
        var before = Composition.blank(size: CGSize(width: 8, height: 8))
        before.groups = [LayerGroup(name: "Folder")]
        before.layers[0].groupID = before.groups[0].id
        func scope(_ change: (inout LayerGroup) -> Void) -> EditScope {
            var after = before
            change(&after.groups[0])
            return EditScope(from: before, to: after)
        }
        #expect(!scope { $0.mask = .revealingAll(canvasSize: CGSize(width: 8, height: 8)) }.coalesces)
        #expect(!scope { $0.blendMode = .multiply }.coalesces)
        #expect(!scope { $0.isLocked = true }.coalesces)
        #expect(scope { $0.name = "Renamed" }.coalesces)
        #expect(scope { $0.opacity = 0.5 }.coalesces)
    }
}
