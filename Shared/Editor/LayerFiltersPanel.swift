import CoreImage
import Paintbrush
import SwiftUI
import UniformTypeIdentifiers

/// The active layer's filters: a chain run top to bottom over its pixels,
/// every link of which stays editable. Filters can be turned off, dragged
/// into a different order, swiped away, or painted in for good.
struct LayerFiltersPanel: View {
    @Bindable var state: EditorState
    @State private var choosingFiles = false
    @State private var exportingBatch = false
    @State private var processing = false
    @State private var batch: ActionArchive?

    var body: some View {
        Group {
            if let layer = state.activeLayer {
                filterList(layer)
            } else {
                ContentUnavailableView("Error.NoLayer", systemImage: "square.3.layers.3d")
            }
        }
        .panelActions(confirm: { state.presentedPanel = nil })
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: [.png, .jpeg], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result, !urls.isEmpty, let action = state.composition.recordedAction else { return }
            processing = true
            Task {
                defer { processing = false }
                do {
                    batch = try await ActionArchive.process(urls, with: action)
                    exportingBatch = true
                } catch { state.errorMessage = error.localizedDescription }
            }
        }
        .fileExporter(isPresented: $exportingBatch, document: batch, contentType: .zip, defaultFilename: "Easel") { result in
            batch = nil
            if case .failure(let error) = result { state.errorMessage = error.localizedDescription }
        }
        .overlay { if processing { ProgressView() } }
    }

    private struct ActionArchive: FileDocument {
        static let readableContentTypes: [UTType] = [.zip]
        let data: Data
        init(data: Data) { self.data = data }
        init(configuration: ReadConfiguration) throws {
            guard let bytes = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
            data = bytes
        }
        func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }

        @concurrent static func process(_ urls: [URL], with action: RecordedAction) async throws -> Self {
            var entries: [ZipArchive.Entry] = []
            var total = 0
            for (index, url) in urls.enumerated() {
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                let image = try action.png(from: Data(contentsOf: url))
                total += image.count
                guard total <= 256 * 1024 * 1024, index < 1000 else { throw ImageCodec.Failure.unwritable }
                let name = url.deletingPathExtension().lastPathComponent
                    .components(separatedBy: CharacterSet(charactersIn: "/:\\?%*|\"<>").union(.controlCharacters)).joined(separator: "-")
                entries.append(.init(name: "\(index + 1)-\(name.prefix(80)).png", contents: image))
            }
            return Self(data: ZipArchive.archive(entries))
        }
    }

    private func filterList(_ layer: Layer) -> some View {
        PanelList {
            if let source = layer.image.precision {
                PrecisionSourceSection(layer: layer, source: source, state: state)
            }
            if let raw = layer.image.rawSource {
                RawSourceSection(layer: layer, raw: raw, state: state)
            }
            Section {
                ForEach(Array(layer.filters.enumerated()), id: \.element.id) { index, filter in
                    FilterRow(
                        filter: filter, state: state,
                        canMoveUp: index > 0, canMoveDown: index < layer.filters.count - 1
                    )
                }
                // No swipe to delete: a slider dragged along its track would
                // set it off. Removing is in each filter's menu.
                .onMove { state.moveFilters(from: $0, to: $1) }
            } footer: {
                if !layer.filters.isEmpty { Text("LayerFilters.Footer") }
            }
            if !layer.filters.isEmpty {
                Section {
                    FilterMaskRow(layer: layer, state: state)
                } footer: {
                    Text("FilterMask.Footer")
                }
            }
        }
        .scrollContentBackground(.hidden)
        // Under the same bar as when there are filters: a menu to add one
        // placed in the empty view itself would not open.
        .overlay {
            if layer.filters.isEmpty && layer.image.precision == nil && layer.image.rawSource == nil {
                ContentUnavailableView {
                    Label("LayerFilters.Empty", systemImage: "camera.filters")
                } description: {
                    Text("LayerFilters.Empty.Detail")
                }
                .allowsHitTesting(false)
            }
        }
        .panelMenus(moreIdentifier: "filtersMore") {
            AddFilterMenu(state: state) {
                Label("LayerFilters.Add", systemImage: "plus")
            }
            .accessibilityIdentifier("addFilter")
        } more: {
            filterActions(layer)
        }
    }

    @ViewBuilder
    private func filterActions(_ layer: Layer) -> some View {
        Menu("Action.Title", systemImage: "record.circle") {
            if state.recordingLayer != nil {
                Button(action: { state.finishAction(save: true) }) {
                    Label {
                        HStack { Text("Action.Stop"); Text(verbatim: "(\(state.actionDraft.count))") }
                    } icon: {
                        Image(systemName: "stop.circle")
                    }
                }
                Button("Action.Cancel", systemImage: "xmark.circle") { state.finishAction(save: false) }
            } else {
                Button("Action.Record", systemImage: "record.circle") { state.recordingLayer = layer.id }
                    .disabled(state.composition.isLocked(layer) || layer.isAdjustment)
                Button("Action.Play", systemImage: "play") { state.playAction(on: layer.id, batch: false) }
                    .disabled(state.composition.recordedAction == nil || state.composition.isLocked(layer) || layer.isAdjustment)
                Button("Action.Batch", systemImage: "square.stack") { state.playAction(on: layer.id, batch: true) }
                    .disabled(state.composition.recordedAction == nil || state.composition.layers.count < 2)
                Button("Action.Files", systemImage: "folder") { choosingFiles = true }
                    .disabled(processing || state.composition.recordedAction?.acceptsFlatImages != true)
            }
        }
        Section {
            Button("Filters.AutoNoise", systemImage: "wand.and.stars") { state.update { $0.runFilters("autoNoise", on: layer.id) } }
                .disabled(state.composition.isLocked(layer))
            Button("Filters.SaveAction", systemImage: "tray.and.arrow.down") { state.update { $0.runFilters("saveFilters", on: layer.id) } }
                .disabled(layer.filters.isEmpty)
            Button("Filters.Replay", systemImage: "arrow.counterclockwise") { state.update { $0.runFilters("replayFilters", on: layer.id) } }
                .disabled(state.composition.savedFilters.isEmpty || state.composition.isLocked(layer))
            Button("Filters.Batch", systemImage: "square.stack.3d.up") { state.update { $0.runFilters("batchFilters", on: layer.id) } }
                .disabled(layer.filters.isEmpty || state.composition.layers.count < 2)
        }
        Section {
            Button("LayerFilters.ApplyAll", systemImage: "square.and.arrow.down.on.square") {
                state.applyFilters(of: layer.id)
            }
            .disabled(!layer.hasActiveFilters || layer.isLocked)
            Button("LayerFilters.RemoveAll", systemImage: "trash", role: .destructive) {
                state.updateActiveLayer { layer in
                    layer.filters = []
                    layer.filterMask = nil
                }
                state.isEditingFilterMask = false
            }
        }
    }
}

private struct PrecisionSourceSection: View {
    let layer: Layer
    let source: PrecisionRaster
    @Bindable var state: EditorState
    @State private var exposure = 0.0
    @State private var gains: [Double] = [0, 0, 0, 0]

    var body: some View {
        let locked = state.composition.isLocked(layer) || state.isBusy
        Section {
            LabeledSlider(
                label: "Adjust.Exposure",
                value: $exposure,
                range: -8...8,
                valueText: String(format: "%+.1f EV", exposure)
            )
            .typed(LabeledSlider.Entry(
                value: Binding(get: { exposure }, set: { exposure = $0; commitExposure() }),
                range: -8...8, step: 0.1, fractionDigits: 1
            ))
            .onEditingChanged { editing in
                if !editing { commitExposure() }
            }
            .disabled(locked)
            ForEach(source.components.indices, id: \.self) { index in
                LabeledSlider(
                    title: Text(verbatim: source.components[index]),
                    value: Binding(
                        get: { gains.indices.contains(index) ? gains[index] : 0 },
                        set: { if gains.indices.contains(index) { gains[index] = $0 } }
                    ),
                    range: -8...8,
                    valueText: String(format: "%+.1f", gains.indices.contains(index) ? gains[index] : 0)
                )
                .typed(LabeledSlider.Entry(
                    value: Binding(
                        get: { gains.indices.contains(index) ? gains[index] : 0 },
                        set: { if gains.indices.contains(index) { gains[index] = $0; commitGain(index) } }
                    ),
                    range: -8...8, step: 0.1, fractionDigits: 1
                ))
                .onEditingChanged { editing in
                    if !editing { commitGain(index) }
                }
                .disabled(locked)
            }
            Button("Adjust.Reset", systemImage: "arrow.counterclockwise") {
                state.adjustSamples(layer, reset: true)
            }
            .disabled(locked || (source.exposure == 0 && source.gains.allSatisfy { $0 == 0 }))
        } header: {
            Text(verbatim: source.label)
        }
        .onAppear { sync() }
        .onChange(of: layer.image.id) { _, _ in sync() }
    }

    private func commitExposure() {
        let value = (exposure * 10).rounded() / 10
        guard abs(value - source.exposure) >= 0.05 else { return sync() }
        state.setSamples(layer, exposure: value)
    }

    private func commitGain(_ index: Int) {
        guard gains.indices.contains(index) else { return }
        let value = (gains[index] * 10).rounded() / 10
        guard abs(value - source.gains[index]) >= 0.05 else { return sync() }
        state.setSamples(layer, channel: index, value: value)
    }

    private func sync() {
        exposure = source.exposure
        gains = source.gains
    }
}

private struct RawSourceSection: View {
    let layer: Layer
    let raw: LayerImage.RawSource
    @Bindable var state: EditorState
    @State private var exposure = 0.0
    @State private var temperature = 5500.0

    private var temperatures: ClosedRange<Double> {
        2000...(raw.usesBayerDNG == true ? 10000 : 50000)
    }

    var body: some View {
        let locked = state.composition.isLocked(layer) || state.isBusy
        Section("Filters.RAW") {
            LabeledSlider(
                label: "Adjust.Exposure",
                value: $exposure,
                range: -5...5,
                valueText: String(format: "%+.1f EV", exposure)
            )
            .typed(LabeledSlider.Entry(
                value: Binding(get: { exposure }, set: { exposure = $0; commitExposure() }),
                range: -5...5, step: 0.1, fractionDigits: 1
            ))
            .onEditingChanged { editing in
                if !editing { commitExposure() }
            }
            .disabled(locked)
            LabeledSlider(
                label: "Adjust.Temperature",
                value: Binding(get: { log2(temperature) }, set: { temperature = exp2($0) }),
                range: log2(temperatures.lowerBound)...log2(temperatures.upperBound),
                valueText: String(format: "%.0f K", temperature)
            )
            .typed(LabeledSlider.Entry(
                value: Binding(get: { temperature }, set: { temperature = $0; commitTemperature() }),
                range: temperatures, step: 100, suffix: "K"
            ))
            .onEditingChanged { editing in
                if !editing { commitTemperature() }
            }
            .disabled(locked)
            Button("Adjust.Reset", systemImage: "arrow.counterclockwise") {
                state.developRaw(layer, reset: true)
            }
            .disabled(locked || !raw.isAdjusted)
        }
        .onAppear { sync() }
        .onChange(of: raw) { _, _ in sync() }
    }

    private func commitExposure() {
        let value = (exposure * 10).rounded() / 10
        guard abs(value - Double(raw.exposure)) >= 0.05 else { return sync() }
        state.setRaw(layer, exposure: Float(value))
    }

    private func commitTemperature() {
        let value = (temperature / 50).rounded() * 50
        guard abs(value - Double(raw.temperature ?? 5500)) >= 25 else { return sync() }
        state.setRaw(layer, temperature: Float(value))
    }

    private func sync() {
        exposure = Double(raw.exposure)
        temperature = Double(raw.temperature ?? 5500)
    }
}

/// Where the filters show: a mask painted like a layer's, hiding them
/// where it is dark.
private struct FilterMaskRow: View {
    let layer: Layer
    @Bindable var state: EditorState

    var body: some View {
        if let mask = layer.filterMask {
            HStack(spacing: 12) {
                Image(decorative: mask.preview(maxPixelSize: 96), scale: 1)
                    .resizable()
                    .interpolation(.medium)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 40, height: 40)
                    .clipShape(.rect(cornerRadius: 6))
                    // A mask showing everything is all white.
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.secondary.opacity(0.3)))
                    .opacity(mask.isEnabled ? 1 : 0.4)
                Toggle("FilterMask.Paint", systemImage: "paintbrush.pointed", isOn: $state.isEditingFilterMask)
                    .toggleStyle(.button)
                    .accessibilityIdentifier("paintFilterMask")
                Spacer()
                Menu {
                    Button("Mask.Invert", systemImage: "circle.lefthalf.filled.inverse") { state.invertFilterMask() }
                    Button("FilterMask.Delete", systemImage: "trash", role: .destructive) { state.deleteFilterMask() }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Layers.More")
                .accessibilityIdentifier("filterMaskMenu")
                Button {
                    state.setFilterMaskEnabled(!mask.isEnabled)
                } label: {
                    Image(systemName: mask.isEnabled ? "eye" : "eye.slash")
                        .foregroundStyle(mask.isEnabled ? Color.primary : Color.secondary)
                        .frame(width: 36, height: 32)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(mask.isEnabled ? "FilterMask.Disable" : "FilterMask.Enable")
                .accessibilityIdentifier("filterMaskEnabled")
            }
        } else {
            Button("FilterMask.Add", systemImage: "circle.lefthalf.filled") { state.addFilterMask() }
                .disabled(layer.isLocked)
                .accessibilityIdentifier("addFilterMask")
        }
    }
}

/// One filter: what it is, whether it is on, and its settings. An
/// adjustment layer's filter is shown the same way, without the moves.
struct FilterRow: View {
    let filter: LayerFilter
    let state: EditorState
    var canMoveUp = false
    var canMoveDown = false
    var isAdjustment = false
    /// The colour band the HSL sliders change.
    @State private var band = 0
    /// The channel the Channel Mixer sliders make.
    @State private var mixerOutput = 0
    /// The channel the Curves editor shows (0 RGB, 1 Red, 2 Green, 3 Blue).
    @State private var curveChannel = 0
    /// Which colour or tone a filter set range by range is showing.
    @State private var rangeShown = 0
    @State private var isChoosingMap = false
    @State private var histogram: [Double] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            Group {
                if filter.kind == .levels { levelsControls }
                if filter.kind == .colorBalance { balanceControls }
                if filter.kind == .gradientMap { gradientControls }
                if filter.kind == .lensCorrection { lensControls }
                if filter.kind == .hsl { hslControls }
                if filter.kind == .replaceColor { replaceControls }
                if filter.kind == .curves {
                    curvesControls
                }
                if !filter.kind.parameters.isEmpty { parameterControls }
                if filter.kind.hasAmount {
                LabeledSlider(
                    label: "LayerFilters.Amount",
                    value: binding(\.amount),
                    range: filter.kind.amountRange,
                    valueText: "\(Int((filter.amount * 100).rounded()))"
                )
                .typed(scale: 100)
                .onEditingChanged { state.isDraggingFilterSlider = $0 }
                .accessibilityIdentifier("filterAmount.\(filter.kind.rawValue)")
                }
                if filter.kind.hasAngle {
                    LabeledSlider(
                        label: "LayerFilters.Angle", value: binding(\.angle), range: -180...180,
                        valueText: "\(Int(filter.angle.rounded()))°"
                    )
                    .typed(scale: 1, suffix: "°")
                    .onEditingChanged { state.isDraggingFilterSlider = $0 }
                }
                if filter.kind.hasRadius {
                    LabeledSlider(
                        label: "LayerFilters.Radius", value: optionalBinding(\.radius, default: 0.3),
                        valueText: "\(Int(((filter.radius ?? 0.3) * 100).rounded()))"
                    )
                    .typed(scale: 100)
                    .onEditingChanged { state.isDraggingFilterSlider = $0 }
                }
                if filter.kind.hasCenter {
                    LabeledSlider(
                        label: "LayerFilters.CenterX", value: binding(\.centerX),
                        valueText: "\(Int((filter.centerX * 100).rounded()))%"
                    )
                    .typed(scale: 100, suffix: "%")
                    .onEditingChanged { state.isDraggingFilterSlider = $0 }
                    LabeledSlider(
                        label: "LayerFilters.CenterY", value: binding(\.centerY),
                        valueText: "\(Int((filter.centerY * 100).rounded()))%"
                    )
                    .typed(scale: 100, suffix: "%")
                    .onEditingChanged { state.isDraggingFilterSlider = $0 }
                }
            }
            .disabled(!filter.isEnabled)
            .opacity(filter.isEnabled ? 1 : 0.5)
        }
        .padding(.vertical, 4)
        .contextMenu { menuItems }
        .onDisappear { state.isDraggingFilterSlider = false }
        // Keyed on what lies beneath an adjustment layer too, so the
        // histogram follows changes there.
        .task(id: filter.kind == .levels || filter.kind == .curves ? state.histogramSourceForActiveLayer() : nil) {
            guard filter.kind == .levels || filter.kind == .curves,
                  let source = state.histogramSourceForActiveLayer() else { return }
            let values = await Task.detached(priority: .userInitiated) { source.values() }.value
            guard !Task.isCancelled else { return }
            histogram = values
        }
    }

    @Environment(\.panelPlacement) private var placement

    @ViewBuilder
    private var header: some View {
        #if os(macOS)
        if placement == .inspector {
            if isAdjustment {
                Text(verbatim: filter.kind.label)
                    .font(.callout.bold())
            } else {
                InspectorItemHeader(
                    title: Text(verbatim: filter.kind.label),
                    isOn: Binding(
                        get: { filter.isEnabled },
                        set: { value in state.updateFilter(filter.id) { $0.isEnabled = value } }
                    ),
                    menuIdentifier: "filterMenu.\(filter.kind.rawValue)"
                ) {
                    menuItems
                }
                .accessibilityIdentifier("filterEnabled.\(filter.kind.rawValue)")
            }
        } else {
            standardHeader
        }
        #else
        standardHeader
        #endif
    }

    private var standardHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: filter.kind.symbolName)
                .foregroundStyle(filter.isEnabled ? Color.accentColor : .secondary)
                .frame(width: 24)
            Text(verbatim: filter.kind.label)
                .font(.headline)
            Spacer()
            if !isAdjustment {
            Menu {
                menuItems
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Layers.More")
            .accessibilityIdentifier("filterMenu.\(filter.kind.rawValue)")
            }
            // An eye, as for layers: a switch in a reorderable row loses
            // its taps to the row.
            Button {
                state.updateFilter(filter.id) { $0.isEnabled.toggle() }
            } label: {
                Image(systemName: filter.isEnabled ? "eye" : "eye.slash")
                    .foregroundStyle(filter.isEnabled ? Color.primary : Color.secondary)
                    .frame(width: 36, height: 32)
                    .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(filter.isEnabled ? "LayerFilters.Hide" : "LayerFilters.Show")
            .accessibilityIdentifier("filterEnabled.\(filter.kind.rawValue)")
        }
    }

    @ViewBuilder
    private var menuItems: some View {
        if !isAdjustment { filterMenuItems }
    }

    @ViewBuilder
    private var filterMenuItems: some View {
        Section {
            Button("Layers.MoveUp", systemImage: "arrow.up") { move(by: -1) }
                .disabled(!canMoveUp)
            Button("Layers.MoveDown", systemImage: "arrow.down") { move(by: 1) }
                .disabled(!canMoveDown)
        }
        Button("LayerFilters.Remove", systemImage: "trash", role: .destructive) {
            state.removeFilter(filter.id)
        }
    }

    private func move(by offset: Int) {
        guard let index = state.activeLayer?.filters.firstIndex(where: { $0.id == filter.id }) else { return }
        // `move(fromOffsets:toOffset:)` counts the destination before removal.
        state.moveFilters(from: [index], to: offset > 0 ? index + 2 : index - 1)
    }

    /// Controls for each of a filter's own settings.
    @ViewBuilder
    private var parameterControls: some View {
        if filter.kind == .custom {
            customControls
        } else if filter.kind == .channelMixer {
            mixerControls
        } else if filter.kind == .matchColor {
            settingControls(from: 0, to: 4)
        } else if filter.kind == .variations {
            rangedControls(
                ranges: ["Adjust.Shadows", "LayerFilters.Midtones", "Adjust.Highlights"],
                labels: ["LayerFilters.Red", "LayerFilters.Green", "LayerFilters.Blue", "LayerFilters.Lightness"],
                range: -100...100, extra: 12
            )
        } else if filter.kind == .selectiveColor {
            rangedControls(
                ranges: ["LayerFilters.Reds", "LayerFilters.Yellows", "LayerFilters.Greens", "LayerFilters.Cyans", "LayerFilters.Blues",
                         "LayerFilters.Magentas", "LayerFilters.Whites", "LayerFilters.Neutrals", "LayerFilters.Blacks"],
                labels: ["LayerFilters.Cyan", "LayerFilters.Magenta", "LayerFilters.Yellow", "LayerFilters.BlackInk"],
                range: -100...100, extra: 36
            )
        } else {
            settingControls
        }
        if filter.kind == .shear { shearControls }
        if filter.kind == .displace { mapControls }
        if filter.kind == .matchColor { sourceControls }
        if filter.kind.hasColor, filter.kind != .blackAndWhite || filter.value(6) >= 0.5 {
            ColorPicker(filter.kind.hasBackgroundColor ? "LayerFilters.Foreground" : "LayerFilters.Color", selection: Binding(
                get: { (filter.color ?? filter.kind.defaultColor ?? .white).color },
                set: { color in state.updateFilter(filter.id) { $0.color = RGBAColor(color) } }
            ), supportsOpacity: false)
            .font(.subheadline)
        }
        if filter.kind.hasBackgroundColor {
            ColorPicker("LayerFilters.Background", selection: Binding(
                get: { (filter.backgroundColor ?? .white).color },
                set: { color in state.updateFilter(filter.id) { $0.backgroundColor = RGBAColor(color) } }
            ), supportsOpacity: false)
            .font(.subheadline)
        }
    }

    /// One output channel's mix of red, green and blue and its constant,
    /// or grey's when the mix is monochrome.
    @ViewBuilder
    private var mixerControls: some View {
        let mono = filter.value(16) >= 0.5
        Toggle("LayerFilters.Monochrome", isOn: Binding(
            get: { mono },
            set: { value in state.updateFilter(filter.id) { $0.setValue(value ? 1 : 0, at: 16) } }
        ))
        .font(.subheadline)
        if !mono {
            Picker("LayerFilters.OutputChannel", selection: $mixerOutput) {
                Text("LayerFilters.Red").tag(0)
                Text("LayerFilters.Green").tag(1)
                Text("LayerFilters.Blue").tag(2)
            }
            .pickerStyle(.segmented)
        }
        let row = mono ? 3 : mixerOutput
        let labels: [LocalizedStringKey] = ["LayerFilters.Red", "LayerFilters.Green", "LayerFilters.Blue", "LayerFilters.Constant"]
        ForEach(0..<4, id: \.self) { column in
            let index = row * 4 + column
            LabeledSlider(
                label: labels[column],
                value: Binding(
                    get: { filter.value(index) },
                    set: { value in state.updateFilter(filter.id) { $0.setValue(value, at: index) } }
                ),
                range: -200...200, valueText: "\(Int(filter.value(index).rounded()))%"
            )
            .onEditingChanged { state.isDraggingFilterSlider = $0 }
        }
    }

    /// Settings kept range by range, `labels.count` to each: a menu of the
    /// ranges, sliders for the one shown, then any settings from `extra` on
    /// as they usually are.
    @ViewBuilder
    private func rangedControls(
        ranges: [LocalizedStringKey], labels: [LocalizedStringKey], range: ClosedRange<Double>, extra: Int
    ) -> some View {
        Picker("LayerFilters.Range", selection: $rangeShown) {
            ForEach(ranges.indices, id: \.self) { Text(ranges[$0]).tag($0) }
        }
        .font(.subheadline)
        let shown = min(rangeShown, ranges.count - 1)
        ForEach(labels.indices, id: \.self) { column in
            let index = shown * labels.count + column
            LabeledSlider(
                label: labels[column],
                value: Binding(
                    get: { filter.value(index) },
                    set: { value in state.updateFilter(filter.id) { $0.setValue(value, at: index) } }
                ),
                range: range, valueText: "\(Int(filter.value(index).rounded()))%"
            )
            .onEditingChanged { state.isDraggingFilterSlider = $0 }
        }
        settingControls(from: extra)
    }

    /// Match Color's source: another layer whose colours it takes on.
    private var sourceControls: some View {
        let others = state.composition.layers.filter { $0.id != state.activeLayer?.id && !$0.isAdjustment }
        return Menu {
            Button("LayerFilters.NoSource") {
                state.updateFilter(filter.id) { $0.setValue(0, at: 10) }
            }
            ForEach(others.reversed()) { layer in
                Button(layer.name) {
                    let activeID = state.activeLayerID
                    let filterID = filter.id
                    state.enqueue({ () -> [Double]? in
                        guard let pixels = PixelFilters.pixels(of: CIImage(cgImage: layer.renderedImage)) else { return nil }
                        let statistics = LayerFilter.labStatistics(pixels)
                        return [
                            statistics.mean.x, statistics.mean.y, statistics.mean.z,
                            statistics.spread.x, statistics.spread.y, statistics.spread.z, 1,
                        ]
                    }, apply: { [state] values in
                        guard state.activeLayerID == activeID else { return }
                        state.updateFilter(filterID) { filter in
                            for (index, value) in values.enumerated() {
                                filter.setValue(value, at: 4 + index)
                            }
                        }
                    })
                }
            }
        } label: {
            Label(filter.value(10) >= 0.5 ? "LayerFilters.SourceChosen" : "LayerFilters.ChooseSource", systemImage: "square.2.layers.3d")
                .font(.subheadline)
        }
        .accessibilityIdentifier("matchColorSource")
    }

    /// Displace's map: which file it is, and a way to choose another.
    private var mapControls: some View {
        HStack {
            Image(systemName: filter.displacementMap == nil ? "exclamationmark.triangle" : "photo")
                .foregroundStyle(filter.displacementMap == nil ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            if let name = filter.displacementMapName {
                Text(name).lineLimit(1).truncationMode(.middle)
            } else {
                Text("LayerFilters.NoMap")
            }
            Spacer(minLength: 8)
            Button("LayerFilters.ChooseMap") { isChoosingMap = true }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("chooseDisplacementMap")
        }
        .font(.subheadline)
        .fileImporter(isPresented: $isChoosingMap, allowedContentTypes: [
            .image, UTType("com.adobe.photoshop-image") ?? UTType(importedAs: "com.adobe.photoshop-image"),
        ]) { result in
            guard case .success(let url) = result else { return }
            let id = filter.id
            state.setDisplacementMap(from: url) { $0.id == id }
        }
    }

    /// How far each of Shear's points pushes its row across, top first.
    @ViewBuilder
    private var shearControls: some View {
        let points = filter.shearPoints
        ForEach(points.indices, id: \.self) { index in
            LabeledSlider(
                label: "LayerFilters.Point \(index + 1)",
                value: Binding(
                    get: { points[index].x },
                    set: { value in
                        state.updateFilter(filter.id) { filter in
                            var moved = filter.shearPoints
                            moved[index].x = value
                            filter.curvePoints = [moved.flatMap { [$0.x, $0.y] }]
                        }
                    }
                ),
                range: -64...64, valueText: "\(Int(points[index].x.rounded()))"
            )
            .onEditingChanged { state.isDraggingFilterSlider = $0 }
        }
    }

    /// Custom's five by five weights, its divisor and its offset.
    private var customControls: some View {
        VStack(spacing: 6) {
            Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                ForEach(0..<5, id: \.self) { row in
                    GridRow {
                        ForEach(0..<5, id: \.self) { column in
                            numberField(index: row * 5 + column)
                        }
                    }
                }
            }
            HStack {
                Text("LayerFilters.Scale").font(.subheadline)
                numberField(index: 25)
                Text("LayerFilters.Offset").font(.subheadline)
                numberField(index: 26)
            }
        }
    }

    private func numberField(index: Int) -> some View {
        TextField("", value: Binding(
            get: { Int(filter.value(index).rounded()) },
            set: { newValue in state.updateFilter(filter.id) { $0.setValue(Double(newValue), at: index) } }
        ), format: .number)
        .multilineTextAlignment(.center)
        .numberKeyboard(.signed)
        .textFieldStyle(.roundedBorder)
        .font(.subheadline.monospacedDigit())
        .accessibilityIdentifier("customWeight.\(index)")
    }

    private var settingControls: some View { settingControls(from: 0) }

    /// Controls for the settings from `first` on, up to `end` if given.
    @ViewBuilder
    private func settingControls(from first: Int, to end: Int? = nil) -> some View {
        let parameters = filter.kind.parameters
        ForEach(Array(parameters.indices[first..<min(end ?? parameters.count, parameters.count)]), id: \.self) { index in
            let parameter = parameters[index]
            let value = Binding(
                get: { filter.value(index) },
                set: { newValue in state.updateFilter(filter.id) { $0.setValue(newValue, at: index) } }
            )
            switch parameter.style {
            case .toggle:
                Toggle(LocalizedStringKey(parameter.labelKey), isOn: Binding(
                    get: { value.wrappedValue >= 0.5 }, set: { value.wrappedValue = $0 ? 1 : 0 }
                ))
                .font(.subheadline)
            case .choice(let keys):
                Picker(LocalizedStringKey(parameter.labelKey), selection: Binding(
                    get: { Int(value.wrappedValue.rounded()) }, set: { value.wrappedValue = Double($0) }
                )) {
                    ForEach(keys.indices, id: \.self) { choice in
                        Text(LocalizedStringKey(keys[choice])).tag(choice)
                    }
                }
                .pickerStyle(.menu)
                .font(.subheadline)
            default:
                LabeledSlider(
                    label: LocalizedStringKey(parameter.labelKey), value: value, range: parameter.range,
                    valueText: valueText(value.wrappedValue, style: parameter.style)
                )
                .onEditingChanged { state.isDraggingFilterSlider = $0 }
            }
        }
    }

    private func valueText(_ value: Double, style: FilterParameter.Style) -> String {
        switch style {
        case .integer: return "\(Int(value.rounded()))"
        case .decimal: return String(format: "%.2f", value)
        case .percent: return "\(Int((value * 100).rounded()))%"
        case .signedPercent: return "\(Int(value.rounded()))%"
        case .degrees: return "\(Int(value.rounded()))°"
        case .length:
            // In the layer's own pixels.
            let size = state.activeLayer?.image.size ?? .zero
            return String(format: "%.1f px", value * max(size.width, size.height) / 1000)
        case .choice, .toggle: return ""
        }
    }

    @ViewBuilder
    private var levelsControls: some View {
        HistogramView(values: histogram)
            .frame(height: 64)
            .background(Color.secondary.opacity(0.08), in: .rect(cornerRadius: 6))
        LabeledSlider(
            label: "LayerFilters.Black", value: optionalBinding(\.black, default: 0), range: 0...0.9,
            valueText: "\(Int(((filter.black ?? 0) * 255).rounded()))"
        )
        .onEditingChanged { state.isDraggingFilterSlider = $0 }
        LabeledSlider(
            label: "LayerFilters.Gamma", value: optionalBinding(\.gamma, default: 1), range: 0.2...3,
            valueText: String(format: "%.2f", filter.gamma ?? 1)
        )
        .onEditingChanged { state.isDraggingFilterSlider = $0 }
        LabeledSlider(
            label: "LayerFilters.White", value: optionalBinding(\.white, default: 1), range: 0.1...1,
            valueText: "\(Int(((filter.white ?? 1) * 255).rounded()))"
        )
        .onEditingChanged { state.isDraggingFilterSlider = $0 }
    }

    @ViewBuilder
    private var hslControls: some View {
        let hues = LayerFilter.hslBandHues
        HStack(spacing: 6) {
            ForEach(hues.indices, id: \.self) { index in
                Button {
                    band = index
                } label: {
                    Circle()
                        .fill(Color(hue: hues[index], saturation: 0.85, brightness: 0.95))
                        .frame(width: 24, height: 24)
                        .overlay(Circle().strokeBorder(Color.primary, lineWidth: band == index ? 2 : 0).padding(-3))
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .contentShape(.rect)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(Text(verbatim: "\(Int(hues[index] * 360))°"))
                .accessibilityIdentifier("hslBand.\(index)")
            }
        }
        let labels: [LocalizedStringKey] = ["LayerFilters.Hue", "Adjust.Saturation", "LayerFilters.Lightness"]
        ForEach(0..<3, id: \.self) { part in
            LabeledSlider(
                label: labels[part],
                value: Binding(
                    get: { (filter.hslBands ?? LayerFilter.neutralHSL)[band * 3 + part] },
                    set: { value in
                        state.updateFilter(filter.id) { filter in
                            var bands = filter.hslBands ?? LayerFilter.neutralHSL
                            bands[band * 3 + part] = value
                            filter.hslBands = bands
                        }
                    }
                ),
                range: -1...1,
                valueText: "\(Int(((filter.hslBands ?? LayerFilter.neutralHSL)[band * 3 + part] * 100).rounded()))"
            )
            .onEditingChanged { state.isDraggingFilterSlider = $0 }
        }
    }

    @ViewBuilder
    private var replaceControls: some View {
        ColorPicker("LayerFilters.ReplaceSource", selection: colorBinding(\.replaceSource, default: .init(red: 1, green: 0, blue: 0)), supportsOpacity: false)
            .font(.subheadline)
        LabeledSlider(
            label: "LayerFilters.Fuzziness", value: binding(\.amount), range: 0.02...1,
            valueText: "\(Int((filter.amount * 100).rounded()))"
        )
        .onEditingChanged { state.isDraggingFilterSlider = $0 }
        let labels: [LocalizedStringKey] = ["LayerFilters.Hue", "Adjust.Saturation", "LayerFilters.Lightness"]
        ForEach(0..<3, id: \.self) { part in
            LabeledSlider(
                label: labels[part],
                value: Binding(
                    get: { (filter.replaceShift ?? [0, 0, 0])[part] },
                    set: { value in
                        state.updateFilter(filter.id) { filter in
                            var shift = filter.replaceShift ?? [0, 0, 0]
                            shift[part] = value
                            filter.replaceShift = shift
                        }
                    }
                ),
                range: -1...1,
                valueText: "\(Int(((filter.replaceShift ?? [0, 0, 0])[part] * 100).rounded()))"
            )
            .onEditingChanged { state.isDraggingFilterSlider = $0 }
        }
    }

    @ViewBuilder
    private var lensControls: some View {
        LabeledSlider(
            label: "LayerFilters.Distortion", value: binding(\.amount), range: -1...1,
            valueText: "\(Int((filter.amount * 100).rounded()))"
        )
        .onEditingChanged { state.isDraggingFilterSlider = $0 }
        .accessibilityIdentifier("lensDistortion")
        LabeledSlider(
            label: "LayerFilters.Fringing", value: optionalBinding(\.fringing, default: 0), range: -1...1,
            valueText: "\(Int(((filter.fringing ?? 0) * 100).rounded()))"
        )
        .onEditingChanged { state.isDraggingFilterSlider = $0 }
        LabeledSlider(
            label: "LayerFilters.VignetteFix", value: optionalBinding(\.vignetteFix, default: 0), range: -1...1,
            valueText: "\(Int(((filter.vignetteFix ?? 0) * 100).rounded()))"
        )
        .onEditingChanged { state.isDraggingFilterSlider = $0 }
    }

    @ViewBuilder
    private var balanceControls: some View {
        let labels: [LocalizedStringKey] = ["LayerFilters.CyanRed", "LayerFilters.MagentaGreen", "LayerFilters.YellowBlue"]
        ForEach(0..<3, id: \.self) { channel in
            LabeledSlider(
                label: labels[channel],
                value: Binding(
                    get: { (filter.balance ?? LayerFilter.neutralBalance)[channel] },
                    set: { value in
                        state.updateFilter(filter.id) { filter in
                            var balance = filter.balance ?? LayerFilter.neutralBalance
                            balance[channel] = value
                            filter.balance = balance
                        }
                    }
                ),
                range: -1...1,
                valueText: "\(Int(((filter.balance ?? LayerFilter.neutralBalance)[channel] * 100).rounded()))"
            )
            .onEditingChanged { state.isDraggingFilterSlider = $0 }
        }
    }

    @ViewBuilder
    private var gradientControls: some View {
        HStack(spacing: 16) {
            ColorPicker("LayerFilters.Shadows", selection: colorBinding(\.shadowColor, default: LayerFilter.defaultShadowColor), supportsOpacity: false)
            ColorPicker("LayerFilters.Highlights", selection: colorBinding(\.highlightColor, default: LayerFilter.defaultHighlightColor), supportsOpacity: false)
        }
        .font(.subheadline)
    }

    @ViewBuilder
    private var curvesControls: some View {
        let channelColor: Color = switch curveChannel {
        case 1: .red
        case 2: .green
        case 3: .blue
        default: .accentColor
        }
        Picker("LayerFilters.OutputChannel", selection: $curveChannel) {
            Text("LayerFilters.RGB").tag(0)
            Text("LayerFilters.Red").tag(1)
            Text("LayerFilters.Green").tag(2)
            Text("LayerFilters.Blue").tag(3)
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("curveChannel")
        CurveEditor(
            points: filter.curvePoints(for: curveChannel),
            channelColor: channelColor,
            histogram: histogram,
            onEditingChanged: { state.isDraggingFilterSlider = $0 }
        ) { points in
            state.updateFilter(filter.id) { filter in
                filter.setCurvePoints(points, for: curveChannel)
            }
        }
        .accessibilityIdentifier("curveEditor")
    }

    private func colorBinding(_ keyPath: WritableKeyPath<LayerFilter, RGBAColor?>, default fallback: RGBAColor) -> Binding<Color> {
        Binding(
            get: { (filter[keyPath: keyPath] ?? fallback).color },
            set: { value in state.updateFilter(filter.id) { $0[keyPath: keyPath] = RGBAColor(value) } }
        )
    }

    private func optionalBinding(_ keyPath: WritableKeyPath<LayerFilter, Double?>, default fallback: Double) -> Binding<Double> {
        Binding(
            get: { filter[keyPath: keyPath] ?? fallback },
            set: { value in state.updateFilter(filter.id) { $0[keyPath: keyPath] = value } }
        )
    }

    private func binding(_ keyPath: WritableKeyPath<LayerFilter, Double>) -> Binding<Double> {
        Binding(
            get: { filter[keyPath: keyPath] },
            set: { value in state.updateFilter(filter.id) { $0[keyPath: keyPath] = value } }
        )
    }
}

/// The kinds of filter that can be added, grouped as tone and colour, then
/// blurs and mosaic.
struct AddFilterMenu<Label: View>: View {
    let state: EditorState
    @ViewBuilder var label: Label

    var body: some View {
        Menu {
            ForEach(Array(LayerFilter.Kind.categories.enumerated()), id: \.offset) { _, category in
                if let title = category.titleKey {
                    Menu(LocalizedStringKey(title)) { buttons(category.kinds) }
                } else {
                    Section { buttons(category.kinds) }
                }
            }
        } label: {
            label
        }
    }

    private func buttons(_ kinds: [LayerFilter.Kind]) -> some View {
        ForEach(kinds) { kind in
            Button {
                state.addFilter(kind)
            } label: {
                SwiftUI.Label {
                    Text(verbatim: kind.label)
                } icon: {
                    Image(systemName: kind.symbolName)
                }
            }
            .accessibilityIdentifier("addFilter.\(kind.rawValue)")
        }
    }
}

struct CurveEditor: View {
    let points: [CurvePoint]
    var channelColor: Color = .accentColor
    /// The picture's shades, drawn behind the curve.
    var histogram: [Double] = []
    var onEditingChanged: (Bool) -> Void = { _ in }
    let change: ([CurvePoint]) -> Void
    @State private var selectedIndex: Int?
    @State private var draggingIndex: Int?
    @State private var draggingOff = false

    /// Room around the plot so the knobs at its ends show whole.
    private static let inset = 8.0
    private static let hitRadius = 20.0
    private static let removeMargin = 36.0

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { geometry in
                let plot = CGRect(origin: .zero, size: geometry.size).insetBy(dx: Self.inset, dy: Self.inset)
                let displayed = displayedPoints
                let spline = NaturalSpline(displayed.map { ($0.x, $0.y) })
                Canvas { context, _ in
                    var grid = Path()
                    for step in 1..<4 {
                        let x = plot.minX + plot.width * Double(step) / 4
                        let y = plot.minY + plot.height * Double(step) / 4
                        grid.move(to: CGPoint(x: x, y: plot.minY))
                        grid.addLine(to: CGPoint(x: x, y: plot.maxY))
                        grid.move(to: CGPoint(x: plot.minX, y: y))
                        grid.addLine(to: CGPoint(x: plot.maxX, y: y))
                    }
                    context.stroke(grid, with: .color(.secondary.opacity(0.3)), lineWidth: 0.5)
                    var diagonal = Path()
                    diagonal.move(to: CGPoint(x: plot.minX, y: plot.maxY))
                    diagonal.addLine(to: CGPoint(x: plot.maxX, y: plot.minY))
                    context.stroke(diagonal, with: .color(.secondary.opacity(0.4)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))

                    var curve = Path()
                    let samples = 64
                    for step in 0...samples {
                        let xNorm = Double(step) / Double(samples)
                        let yNorm = min(max(spline.value(at: xNorm), 0), 1)
                        let pt = screenPoint(CurvePoint(x: xNorm, y: yNorm), in: plot)
                        if step == 0 { curve.move(to: pt) } else { curve.addLine(to: pt) }
                    }
                    context.stroke(curve, with: .color(channelColor), lineWidth: 2)

                    for (index, point) in points.enumerated() {
                        let isRemoving = draggingOff && draggingIndex == index
                        let isSelected = selectedIndex == index
                        let center = screenPoint(point, in: plot)
                        let radius = isSelected ? 7.5 : 6.5
                        let knob = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
                        let fillColor = (isSelected ? channelColor : Color.white).opacity(isRemoving ? 0.35 : 1)
                        let strokeColor = (isSelected ? Color.white : channelColor).opacity(isRemoving ? 0.45 : 1)
                        context.fill(knob, with: .color(fillColor))
                        context.stroke(knob, with: .color(strokeColor), lineWidth: 2)
                    }
                }
                .background {
                    HistogramView(values: histogram)
                        .padding(Self.inset)
                        .accessibilityHidden(true)
                }
                .background(Color.secondary.opacity(0.08), in: .rect(cornerRadius: 8))
                .accessibilityHidden(true)
                .overlay {
                    ForEach(points.indices, id: \.self) { index in
                        let point = points[index]
                        let center = screenPoint(point, in: plot)
                        let isInterior = index > 0 && index < points.count - 1
                        Color.clear
                            .frame(width: 28, height: 28)
                            .position(center)
                            .allowsHitTesting(false)
                            .accessibilityElement()
                            .accessibilityLabel(pointLabel(for: index))
                            .accessibilityValue("\(Int((point.x * 100).rounded()))%, \(Int((point.y * 100).rounded()))%")
                            .accessibilityAdjustableAction { direction in
                                let delta = direction == .increment ? 0.05 : -0.05
                                let target = CurvePoint(x: point.x, y: point.y + delta)
                                change(LayerFilter.moveCurvePoint(at: index, to: target, in: points))
                            }
                            .accessibilityAction(named: Text("LayerFilters.RemovePoint")) {
                                guard isInterior else { return }
                                removePoint(at: index)
                            }
                            .accessibilityIdentifier("curvePoint.\(index)")
                    }
                }
                .contentShape(.rect)
                .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { value in
                    if let hit = nearestPointIndex(to: value.location, in: plot), hit > 0, hit < points.count - 1 {
                        removePoint(at: hit)
                    }
                })
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    let location = drag.location
                    if draggingIndex == nil {
                        onEditingChanged(true)
                        if let hit = nearestPointIndex(to: drag.startLocation, in: plot) {
                            draggingIndex = hit
                            selectedIndex = hit
                        } else {
                            let target = normalizedPoint(from: drag.startLocation, in: plot)
                            if let added = LayerFilter.addCurvePoint(target, to: points) {
                                draggingIndex = added.insertedIndex
                                selectedIndex = added.insertedIndex
                                change(added.points)
                                return
                            }
                        }
                    }
                    guard let index = draggingIndex, points.indices.contains(index) else { return }
                    let isInterior = index > 0 && index < points.count - 1
                    let outside = location.x < plot.minX - Self.removeMargin
                        || location.x > plot.maxX + Self.removeMargin
                        || location.y < plot.minY - Self.removeMargin
                        || location.y > plot.maxY + Self.removeMargin
                    draggingOff = isInterior && outside
                    if !draggingOff {
                        let target = normalizedPoint(from: location, in: plot)
                        change(LayerFilter.moveCurvePoint(at: index, to: target, in: points))
                    }
                }.onEnded { _ in
                    if draggingOff, let index = draggingIndex {
                        removePoint(at: index)
                    }
                    draggingIndex = nil
                    draggingOff = false
                    onEditingChanged(false)
                })
                .contextMenu {
                    if let selected = selectedIndex, selected > 0, selected < points.count - 1 {
                        Button("LayerFilters.RemovePoint", systemImage: "trash", role: .destructive) {
                            removePoint(at: selected)
                        }
                    }
                    Button("LayerFilters.ResetChannel", systemImage: "arrow.counterclockwise") {
                        selectedIndex = nil
                        change(LayerFilter.defaultCurvePoints)
                    }
                    .disabled(points == LayerFilter.defaultCurvePoints)
                }
            }
            .frame(height: 200)
            .accessibilityElement(children: .contain)

            HStack(spacing: 8) {
                if let selected = selectedIndex, points.indices.contains(selected) {
                    let pt = points[selected]
                    Text(verbatim: "\(Int((pt.x * 255).rounded())) → \(Int((pt.y * 255).rounded()))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if selected > 0, selected < points.count - 1 {
                        Button("LayerFilters.RemovePoint", systemImage: "trash", role: .destructive) {
                            removePoint(at: selected)
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .accessibilityIdentifier("removeCurvePoint")
                    }
                }
                Spacer()
                if points != LayerFilter.defaultCurvePoints {
                    Button("LayerFilters.ResetChannel", systemImage: "arrow.counterclockwise") {
                        selectedIndex = nil
                        change(LayerFilter.defaultCurvePoints)
                    }
                    .font(.caption)
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .accessibilityIdentifier("resetCurveChannel")
                }
            }
        }
        .onChange(of: points.count) { _, count in
            if let selected = selectedIndex, selected >= count {
                selectedIndex = nil
            }
        }
    }

    private var displayedPoints: [CurvePoint] {
        if draggingOff, let index = draggingIndex {
            return LayerFilter.removeCurvePoint(at: index, from: points)
        }
        return points
    }

    private func screenPoint(_ point: CurvePoint, in plot: CGRect) -> CGPoint {
        CGPoint(x: plot.minX + point.x * plot.width, y: plot.minY + (1 - point.y) * plot.height)
    }

    private func normalizedPoint(from location: CGPoint, in plot: CGRect) -> CurvePoint {
        let x = min(max((location.x - plot.minX) / max(plot.width, 1), 0), 1)
        let y = min(max(1 - (location.y - plot.minY) / max(plot.height, 1), 0), 1)
        return CurvePoint(x: x, y: y)
    }

    private func nearestPointIndex(to location: CGPoint, in plot: CGRect) -> Int? {
        var best: (index: Int, distance: Double)?
        for (index, point) in points.enumerated() {
            let center = screenPoint(point, in: plot)
            let distance = hypot(location.x - center.x, location.y - center.y)
            if distance <= Self.hitRadius, best == nil || distance < best!.distance {
                best = (index, distance)
            }
        }
        return best?.index
    }

    private func removePoint(at index: Int) {
        let updated = LayerFilter.removeCurvePoint(at: index, from: points)
        selectedIndex = nil
        change(updated)
    }

    private func pointLabel(for index: Int) -> LocalizedStringKey {
        if index == 0 { return "LayerFilters.Black" }
        if index == points.count - 1 { return "LayerFilters.White" }
        return "LayerFilters.Point \(index + 1)"
    }
}
