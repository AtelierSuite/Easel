import Foundation
import Paintbrush

struct DocumentViewState: Codable, Equatable, Sendable {
    var zoom: Double
    var panX: Double
    var panY: Double
    var tool: String
    var presentedPanel: String?
    var isInspectorPresented: Bool
    var activeLayerID: UUID?
    var activeGroupID: UUID?

    init(
        zoom: Double = 1,
        panX: Double = 0,
        panY: Double = 0,
        tool: String = Tool.brush.rawValue,
        presentedPanel: String? = nil,
        isInspectorPresented: Bool = true,
        activeLayerID: UUID? = nil,
        activeGroupID: UUID? = nil
    ) {
        self.zoom = zoom
        self.panX = panX
        self.panY = panY
        self.tool = tool
        self.presentedPanel = presentedPanel
        self.isInspectorPresented = isInspectorPresented
        self.activeLayerID = activeLayerID
        self.activeGroupID = activeGroupID
    }

    @MainActor
    init(from state: EditorState, inspectorPresented: Bool? = nil) {
        zoom = state.zoom
        panX = state.pan.width
        panY = state.pan.height
        tool = state.tool.rawValue
        presentedPanel = state.presentedPanel?.rawValue
        isInspectorPresented = inspectorPresented ?? state.isInspectorPresented
        activeLayerID = state.activeLayerID
        activeGroupID = state.activeGroupID
    }

    @MainActor
    func apply(to state: EditorState) {
        if zoom.isFinite {
            state.zoom = min(max(zoom, EditorState.zoomRange.lowerBound), EditorState.zoomRange.upperBound)
        }
        if panX.isFinite, panY.isFinite {
            state.pan = CGSize(width: panX, height: panY)
        }
        if let parsedTool = Tool(rawValue: tool) {
            state.tool = parsedTool
        }
        if let presentedPanel, let panel = EditorPanel(rawValue: presentedPanel) {
            state.presentedPanel = panel
        } else {
            state.presentedPanel = nil
        }
        state.isInspectorPresented = isInspectorPresented
        if let activeGroupID, state.composition.group(activeGroupID) != nil {
            state.activeGroupID = activeGroupID
        } else if let activeLayerID, state.composition[activeLayerID] != nil {
            state.activeGroupID = nil
            state.activeLayerID = activeLayerID
        }
    }
}

enum DocumentViewStateStore {
    private static let defaultsKey = "Easel.DocumentViewStates"
    private static let maxEntries = 200

    private struct Entry: Codable {
        var state: DocumentViewState
        var updatedAt: Date
    }

    static func load(for url: URL, defaults: UserDefaults = .standard) -> DocumentViewState? {
        let key = storageKey(for: url)
        return entries(from: defaults)[key]?.state
    }

    static func save(_ state: DocumentViewState, for url: URL, defaults: UserDefaults = .standard) {
        let key = storageKey(for: url)
        var all = entries(from: defaults)
        all[key] = Entry(state: state, updatedAt: Date())
        if all.count > maxEntries {
            let overflow = all.count - maxEntries
            let oldestKeys = all.sorted { $0.value.updatedAt < $1.value.updatedAt }.prefix(overflow).map(\.key)
            for oldKey in oldestKeys { all.removeValue(forKey: oldKey) }
        }
        if let encoded = try? JSONEncoder().encode(all) {
            defaults.set(encoded, forKey: defaultsKey)
        }
    }

    private static func entries(from defaults: UserDefaults) -> [String: Entry] {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private static func storageKey(for url: URL) -> String {
        url.standardizedFileURL.path
    }
}
