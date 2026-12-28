import CoreGraphics
import Foundation

/// Writes a composition as a Photoshop document: one pixel layer per layer,
/// with its name, opacity, blend mode, clipping, visibility and mask, groups
/// as layer folders, and the flattened picture for apps that read only that.
///
/// Supported adjustments, solid paths, effects and smart filters keep their editable records.
package enum PSDWriter {
    /// `large` writes a `.psb`, whose lengths and row counts run longer.
    package static func data(for composition: Composition, large: Bool = false) throws -> Data {
        let width = Int(composition.size.width.rounded())
        let height = Int(composition.size.height.rounded())
        var out = PSDBinaryWriter(isLarge: large)

        let native = PrecisionStack(composition)
        let depth = native?.format.depth ?? 8
        let mode = native?.format.mode ?? 3
        out.ascii("8BPS")
        out.uint16(large ? 2 : 1)
        out.zeros(6)
        guard composition.channels.count <= 52,
              composition.channels.allSatisfy({ $0.samples.count == width * height }) else { throw ImageCodec.Failure.unwritable }
        out.uint16(mode + 1 + composition.channels.count)
        out.uint32(height)
        out.uint32(width)
        out.uint16(depth)
        out.uint16(mode)
        out.uint32(0)

        // Colours go back to the profile the file had, or the app's own.
        // Profiles that cannot be drawn into are left for the app's own.
        let kept = composition.photoshop?.colorProfile.flatMap { data in
            CGColorSpace(iccData: data as CFData).map { (space: $0, data: data) }
        }.flatMap { kept in
            CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: kept.space,
                      bitmapInfo: Bitmap.bitmapInfo) == nil ? nil : kept
        }
        let space = kept?.space ?? Bitmap.colorSpace

        // Image resources: the colour profile the pixels are in, then the
        // resolution, guides and layer comps.
        var resources = PSDBinaryWriter()
        let profile = native == nil ? (kept?.data ?? Bitmap.colorSpace.copyICCData() as Data?) : native?.format.profile
        if let icc = profile {
            resources.resource(1039, [UInt8](icc))
        }
        resources.bytes(PSDDocumentInfo.resources(for: composition))
        if !composition.channels.isEmpty {
            var names = PSDBinaryWriter()
            for channel in composition.channels { names.unicodeString(channel.name) }
            resources.resource(1045, names.data)
            if composition.channels.contains(where: { $0.displayInfo != nil }) {
                var display = PSDBinaryWriter()
                display.uint32(1)
                for channel in composition.channels {
                    let info = channel.displayInfo ?? SavedChannel.display(RGBAColor(red: 1, green: 0, blue: 0), spot: false)
                    guard info.count == 13 else { throw ImageCodec.Failure.unwritable }
                    display.bytes(Array(info))
                }
                resources.resource(1077, display.data)
            }
        }
        // And what the file it came from had besides.
        for resource in composition.photoshop?.resources ?? [] {
            resources.resource(resource.id, name: resource.name, [UInt8](resource.data))
        }
        out.uint32(resources.data.count)
        out.bytes(resources.data)

        // Layers.
        var info = PSDBinaryWriter(isLarge: large)
        let pixelData = try PSDOutput()
        let records = try Self.records(for: composition, space: space, large: large, native: native, pixelData: pixelData)
        // Negative: the first extra channel is the merged transparency.
        info.int16(-records.count)
        for record in records { info.bytes(record.header) }
        let infoCount = info.data.count + pixelData.count
        var lead = PSDBinaryWriter(isLarge: large)
        var section = PSDBinaryWriter(isLarge: large)
        if depth == 8 {
            let padded = infoCount + infoCount % 2
            lead.length(padded)
            section.zeros(padded - infoCount)
            section.uint32(0)
        } else {
            lead.length(0)
            lead.uint32(0)
            let key = depth == 16 ? "Lr16" : "Lr32"
            let padded = (infoCount + 3) / 4 * 4
            lead.taggedBlockHeader(key, length: padded)
            section.zeros(padded - infoCount)
        }
        // The tiles pattern overlays name, once each: the file's own as they
        // were, which its styles and fills name, then any new ones.
        let keptPatterns = composition.photoshop?.patternBlocks ?? []
        let keptIDs = keptPatterns.reduce(into: Set<String>()) { $0.formUnion(PSDPatterns.ids(in: [UInt8]($1.data))) }
        var tiles: [PSDPatterns.Tile] = []
        for tile in records.flatMap(\.tiles) where !keptIDs.contains(tile.id) && !tiles.contains(where: { $0.id == tile.id }) {
            tiles.append(tile)
        }
        var added = tiles.isEmpty ? [] : PSDPatterns.block(for: tiles)
        for block in keptPatterns {
            var data = [UInt8](block.data)
            if block.key == "Patt", !added.isEmpty {
                data += [UInt8](repeating: 0, count: (4 - data.count % 4) % 4) + added
                added = []
            }
            section.taggedBlock(block.key, data, padding: 4)
        }
        if !added.isEmpty {
            section.taggedBlock("Patt", added, padding: 4)
        }
        let filterEffects = records.compactMap(\.filterEffect)
        if !filterEffects.isEmpty {
            section.taggedBlock("FEid", PSDFilterEffects.block(for: filterEffects), padding: 4)
        }
        // The contents of smart objects, embedded once for the document.
        // Layers showing the same file kept as it was name it once.
        var seen = Set<[UInt8]>()
        let embedded = records.compactMap(\.embeddedFile).filter { seen.insert($0).inserted }
        if !embedded.isEmpty {
            section.taggedBlock("lnk2", embedded.flatMap { $0 }, padding: 4)
        }
        let linked = records.compactMap(\.linkedFile).filter { seen.insert($0).inserted }
        if !linked.isEmpty {
            section.taggedBlock("lnkE", linked.flatMap { $0 }, padding: 4)
        }
        for block in composition.photoshop?.blocks ?? [] {
            section.taggedBlock(block.key, [UInt8](block.data), padding: 4)
        }
        out.length(lead.data.count + infoCount + section.data.count)
        let file = try PSDOutput()
        try file.write(out.data)
        try file.write(lead.data)
        try file.write(info.data)
        try file.append(pixelData)
        try file.write(section.data)

        if let native {
            try file.write([0, 0])
            for plane in native.merged(composition, width: width, height: height) { try file.write(plane) }
            for channel in composition.channels {
                try file.write(native.samples(for: channel))
            }
            return try file.finish()
        }
        // The flattened picture.
        let packed = try releasingTemporaries {
            guard let pixels = Self.pixels(of: CompositionRenderer.render(composition), in: space) else { throw ImageCodec.Failure.unwritable }
            return Self.planes(pixels, rect: CGRect(x: 0, y: 0, width: width, height: height))
                .map { Self.packRows($0, width: width, height: height) }
        } + composition.channels.map {
            Self.packRows($0.isSpot ? $0.samples.map { 255 - $0 } : Array($0.samples), width: width, height: height)
        }
        var lengths = PSDBinaryWriter(isLarge: large)
        lengths.uint16(1)
        for plane in packed { for length in plane.lengths { lengths.rowLength(length) } }
        try file.write(lengths.data)
        for plane in packed { try file.write(plane.bytes) }
        return try file.finish()
    }

    // MARK: - Layer records

    private struct Record {
        var header: [UInt8]
        var channels: [UInt8]
        /// A smart object's contents, as an entry of the `lnk2` block.
        var embeddedFile: [UInt8]?
        /// The tiles its pattern overlays show.
        var tiles: [PSDPatterns.Tile] = []
        /// A smart object's pixels before its filters, and their mask.
        var filterEffect: [UInt8]?
        /// A smart object's file it links to, as an entry of the `lnkE` block.
        var linkedFile: [UInt8]?
    }

    /// Records bottom first, with group folders around their layers: a
    /// divider below them and the folder's own record above.
    /// Their channels go to `pixelData` as each is made.
    private static func records(
        for composition: Composition, space: CGColorSpace, large: Bool, native: PrecisionStack?, pixelData: PSDOutput
    ) throws -> [Record] {
        var records: [Record] = []
        func add(_ record: Record) throws {
            var record = record
            try pixelData.write(record.channels)
            record.channels = []
            records.append(record)
        }
        var open: [UUID] = []
        // Each layer and group keeps the id Photoshop gave it, which its
        // comps' settings name it by; copies sharing one, and new layers,
        // take ids of their own past them.
        let known = composition.layers.compactMap(\.photoshop?.layerID) + composition.groups.compactMap(\.photoshop?.layerID)
            + composition.groups.compactMap(\.photoshop?.divider?.layerID)
        var nextID = (known.max() ?? 0) + 1
        var usedIDs = Set<UInt32>()
        func assignID(_ original: UInt32?) -> (id: UInt32, isOriginal: Bool) {
            if let original, usedIDs.insert(original).inserted { return (original, true) }
            while !usedIDs.insert(nextID).inserted { nextID += 1 }
            return (nextID, false)
        }
        // Photoshop's own comps go back while Easel's are as read, and with
        // them each layer's settings, while the layer is as it was.
        let compsKept = composition.photoshop?.comps.map { $0.value == composition.layerComps } ?? false
        func metadata(_ extras: PhotoshopExtras?, state: PhotoshopExtras.CompState, transform: LayerTransform,
                      isOriginal: Bool, settings: () -> PSDDescriptor?) -> [UInt8]? {
            let kept = extras?.metadata
            if compsKept, isOriginal, let kept, kept.value == state, kept.transform == transform {
                return kept.blocks.first.map { [UInt8]($0.data) }
            }
            return PSDDocumentInfo.metadataBlock(settings: settings(), keeping: kept?.blocks.first.map { [UInt8]($0.data) })
        }
        func close(down to: Int) throws {
            while open.count > to, let id = open.popLast(), let group = composition.group(id) {
                var blocks: [(key: String, data: [UInt8])] = []
                let (number, isOriginal) = assignID(group.photoshop?.layerID)
                var layerID = PSDBinaryWriter()
                layerID.uint32(Int(number))
                blocks.append(("lyid", layerID.data))
                // Easel's comps say nothing of groups: only Photoshop's own.
                let state = PhotoshopExtras.CompState(isVisible: group.isVisible, opacity: group.opacity, blendMode: group.blendMode)
                if let block = metadata(group.photoshop, state: state, transform: LayerTransform(position: .zero),
                                        isOriginal: isOriginal, settings: { nil }) {
                    blocks.append(("shmd", block))
                }
                if group.isLocked { blocks.append(("lspf", PSDDocumentInfo.lockBlock)) }
                if let artboard = composition.artboards.first(where: { $0.groupID == id }) {
                    blocks.append(("artb", PSDDocumentInfo.artboardBlock(artboard.rect)))
                }
                blocks += kept(group.photoshop?.blocks.filter { !PhotoshopExtras.contentKeys.contains($0.key) } ?? [], besides: blocks)
                try add(folderRecord(name: group.name, opacity: group.opacity, isVisible: group.isVisible,
                                            type: group.isExpanded ? 1 : 2, blendKey: group.blendMode.map(blendKey) ?? "pass",
                                            blocks: blocks, components: native?.format.mode ?? 3, mask: group.mask.flatMap { groupMask($0, canvasSize: composition.size, large: large, samples: native?.groupMasks[id]) },
                                            maskParameters: group.photoshop?.maskParameters.map { [UInt8]($0) } ?? [], large: large))
            }
        }
        func needsFallback(_ layer: Layer) -> Bool {
            layer.adjustment != nil && layer.photoshop?.adjustmentBlocks(for: layer) == nil
                && layer.adjustment.flatMap(PSDAdjustments.blocks(for:)) == nil
        }
        let hasFallback = composition.layers.contains(where: needsFallback)
        let visibleLayers = hasFallback ? composition.displayLayers.enumerated().filter(\.element.isVisible) : []
        var runningContext: CGContext?
        var compositedCount = 0
        func flattenAdjustment(_ original: Layer, at index: Int) -> Layer {
            var layer = original
            var plain = layer.with(opacity: 1, blendMode: .normal)
            plain.mask = nil
            plain.isVisible = true
            if runningContext == nil { runningContext = Bitmap.context(size: composition.size) }
            guard let context = runningContext else { return composition.flattenedAdjustment(at: index) }
            let upto = visibleLayers.firstIndex { $0.offset >= index } ?? visibleLayers.count
            var commitEnd = upto
            if plain.isClipped {
                while commitEnd > compositedCount {
                    commitEnd -= 1
                    if !visibleLayers[commitEnd].element.isClipped { break }
                }
            }
            if commitEnd > compositedCount {
                CompositionRenderer.draw(visibleLayers[compositedCount..<commitEnd].map(\.element), in: context)
                compositedCount = commitEnd
            }
            let image = Bitmap.render(size: composition.size) { temp in
                if let base = context.makeImage() {
                    Bitmap.draw(base, in: CGRect(origin: .zero, size: composition.size), context: temp)
                }
                let tail = visibleLayers[commitEnd..<upto].map(\.element) + [plain]
                CompositionRenderer.draw(tail, in: temp)
            }
            layer.image = LayerImage(image)
            layer.adjustment = nil
            layer.transform = LayerTransform(position: CGPoint(x: composition.size.width / 2, y: composition.size.height / 2))
            return layer
        }
        for (index, original) in composition.layers.enumerated() {
            var layer = original
            let preservedAdjustment = needsFallback(layer) ? layer.adjustment : nil
            if needsFallback(layer) {
                layer = releasingTemporaries { flattenAdjustment(original, at: index) }
            }
            let chain = composition.ancestors(of: layer.groupID).reversed().map(\.id)
            var common = 0
            while common < min(open.count, chain.count), open[common] == chain[common] { common += 1 }
            try close(down: common)
            for id in chain[common...] {
                // The divider keeps its own id and metadata, as Photoshop gave them.
                let divider = composition.group(id)?.photoshop?.divider
                let (number, isOriginal) = assignID(divider?.layerID)
                var layerID = PSDBinaryWriter()
                layerID.uint32(Int(number))
                var blocks: [(key: String, data: [UInt8])] = [("lyid", layerID.data)]
                if let raw = divider?.metadata.map({ [UInt8]($0) }),
                   let block = compsKept && isOriginal ? raw : PSDDocumentInfo.metadataBlock(settings: nil, keeping: raw) {
                    blocks.append(("shmd", block))
                }
                try add(folderRecord(name: "</Layer group>", opacity: 1, isVisible: true, type: 3, blendKey: "norm",
                                            blocks: blocks, components: native?.format.mode ?? 3, large: large))
                open.append(id)
            }
            // Each layer says how each comp shows it, by its id.
            let (number, isOriginal) = assignID(original.photoshop?.layerID)
            var layerID = PSDBinaryWriter()
            layerID.uint32(Int(number))
            var extra: [(key: String, data: [UInt8])] = [("lyid", layerID.data)]
            let state = PhotoshopExtras.CompState(isVisible: layer.isVisible, opacity: layer.opacity, blendMode: layer.blendMode)
            if let block = metadata(original.photoshop, state: state, transform: original.transform, isOriginal: isOriginal, settings: {
                composition.layerComps.isEmpty ? nil : PSDDocumentInfo.compSettings(
                    for: layer, comps: composition.layerComps, layerID: number
                ) { PSDDocumentInfo.compID($0, in: composition) }
            }) {
                extra.append(("shmd", block))
            }
            try releasingTemporaries {
                try add(layerRecord(layer, canvasSize: composition.size, swatches: composition.patterns, space: space, large: large, native: native, extraBlocks: extra, preservedAdjustment: preservedAdjustment))
            }
        }
        try close(down: 0)
        return records
    }

    private static func layerRecord(
        _ layer: Layer, canvasSize: CGSize, swatches: [PatternSwatch], space: CGColorSpace, large: Bool,
        native: PrecisionStack?, extraBlocks: [(key: String, data: [UInt8])] = [], preservedAdjustment: LayerFilter? = nil
    ) -> Record {
        // An adjustment Photoshop has a record for is written as one, with
        // no pixels; it may take some of its strength from the opacity.
        // Records Photoshop wrote, which say more than Easel keeps, go back
        // as they were while what Easel made of them is unchanged.
        let original = layer.photoshop
        func raw(_ blocks: [PhotoshopExtras.Block]) -> [(key: String, data: [UInt8])] { blocks.map { ($0.key, [UInt8]($0.data)) } }
        let adjustment = layer.adjustment == nil ? nil
            : original?.adjustmentBlocks(for: layer).map { (blocks: raw($0), opacity: 1.0) }
            ?? layer.adjustment.flatMap(PSDAdjustments.blocks(for:))
        var blocks = adjustment?.blocks ?? []
        let preserved = original?.blocks(for: layer) ?? []
        // Styles go as Photoshop's own effects, so the pixels go without them.
        // Photoshop keeps one of a kind, as Easel does when it draws.
        let tile = layer.effects.first { $0.kind == .patternOverlay }.flatMap { PSDPatterns.tile(for: $0, swatches: swatches) }
        let keptEffects = adjustment == nil ? original?.effectBlocks(for: layer) : nil
        let effects = adjustment == nil && keptEffects == nil ? PSDEffects.block(for: layer.effects, tile: tile) : nil
        let writesEffects = effects != nil || keptEffects != nil
        let originalShape = preserved.contains { ["vmsk", "vsms", "SoCo", "GdFl"].contains($0.key) }
        let shapeBlocks = !originalShape && (writesEffects || !layer.hasActiveEffects)
            ? PSDVectorMask.shape(layer, canvas: canvasSize) : nil
        if let shapeBlocks { blocks += shapeBlocks }
        let shape = layer.vector != nil && (originalShape || shapeBlocks != nil)
        if let keptEffects { blocks += raw(keptEffects) }
        if let effects { blocks.append(("lfx2", effects)) }
        if effects != nil, let overlay = layer.effects.first(where: { $0.kind == .patternOverlay }) {
            // Where the pattern starts, on the canvas.
            let point = overlay.patternOrigin.applying(layer.affineTransform)
            var reference = PSDBinaryWriter()
            reference.float64(point.x)
            reference.float64(point.y)
            blocks.append(("fxrp", reference.data))
        }
        // A smart object keeps its contents as a document of their own.
        var embeddedFile: [UInt8]?
        var filterEffect: [UInt8]?
        // Its filters go as smart filters; with any Photoshop has nothing
        // like, it goes as the pixels it shows.
        let smartFilters = layer.filters.isEmpty ? nil
            : PSDSmartFilters.style(for: layer.filters, placement: .init(layer.transform, size: layer.image.size),
                                    maskEnabled: layer.filterMask?.isEnabled ?? false)
        var linkedFile: [UInt8]?
        var contentsToEmbed = layer.smartObject?.contents
        if contentsToEmbed == nil, smartFilters != nil, adjustment == nil, layer.missingLink == nil {
            let size = layer.image.size
            var base = Layer(name: layer.name, image: layer.image, canvasSize: size)
            base.vector = layer.vector
            base.text = layer.text
            contentsToEmbed = Composition(size: size, layers: [base])
        }
        if adjustment == nil, let kept = original?.smartObjectBlocks(for: layer) {
            blocks += raw(kept.blocks)
            if let entry = kept.entry.map({ [UInt8]($0) }) {
                var file = PSDBinaryWriter()
                file.uint64(entry.count)
                file.bytes(entry)
                file.zeros((4 - entry.count % 4) % 4)
                // Files kept in the document, or only linked to.
                if entry.starts(with: Array("liFE".utf8)) { linkedFile = file.data } else { embeddedFile = file.data }
            }
        } else if adjustment == nil, let embedded = contentsToEmbed, layer.filters.isEmpty || smartFilters != nil,
           let contents = try? data(for: embedded) {
            let id = layer.id.uuidString.lowercased()
            blocks += PSDSmartObjects.blocks(for: layer, id: id, filters: smartFilters)
            embeddedFile = PSDSmartObjects.embeddedFile(id: id, name: "\(layer.name).psd", data: [UInt8](contents))
            // Photoshop keeps the pixels before the filters, and their mask.
            if smartFilters != nil { filterEffect = PSDFilterEffects.entry(id: id, layer: layer, canvasSize: canvasSize) }
        }
        let opacity = layer.opacity * (adjustment?.opacity ?? 1)
        // The layer as it shows, without its mask, opacity or blend mode,
        // which are written as settings.
        var plain = layer
        plain.mask = nil
        plain.opacity = 1
        plain.blendMode = .normal
        plain.isVisible = true
        if writesEffects { plain.effects = [] }
        // The fill goes as a setting too, unless effects Photoshop cannot
        // take are drawn into the pixels, which then show it already.
        if layer.fillOpacity < 1, writesEffects || !layer.hasActiveEffects {
            plain.fillOpacity = 1
            blocks.append(("iOpa", [UInt8((min(max(layer.fillOpacity, 0), 1) * 255).rounded()), 0, 0, 0]))
        }
        let frame = drawnFrame(for: plain, canvasSize: canvasSize)
        plain.transform.position.x -= frame.minX
        plain.transform.position.y -= frame.minY
        let entry = native?.entries[layer.id]
        let pixels = adjustment == nil && entry == nil && !frame.isEmpty
            ? Self.pixels(of: CompositionRenderer.render(layers: [plain], size: frame.size), in: space) : nil
        let rect = entry?.rect ?? pixels.map { opaqueBounds($0).offsetBy(dx: frame.minX, dy: frame.minY) } ?? .zero
        // A mask over an adjustment covers the canvas; otherwise the pixels.
        let maskRect: CGRect
        if shape && layer.mask != nil {
            maskRect = layer.bounds.integral.intersection(frame)
        } else {
            maskRect = adjustment == nil ? rect : CGRect(origin: .zero, size: canvasSize)
        }

        var channels: [(id: Int, data: [UInt8])] = []
        var writtenPlanes: [[UInt8]] = [[], [], [], []]
        if let entry {
            channels = entry.planes.enumerated().map { index, plane in
                (index == entry.planes.count - 1 ? -1 : index, [0, 0] + plane)
            }
        } else if let pixels, rect.width > 0 {
            let planes = Self.planes(pixels, rect: rect.offsetBy(dx: -frame.minX, dy: -frame.minY))
            writtenPlanes = planes
            channels = [(-1, planes[3]), (0, planes[0]), (1, planes[1]), (2, planes[2])].map { id, plane in
                (id, channelData(plane, width: Int(rect.width), height: Int(rect.height), large: large))
            }
        } else {
            channels = [-1, 0, 1, 2].map { ($0, [0, 0]) }
        }
        if entry == nil {
            if let preservedAdjustment,
               let easel = PSDEaselBlock.encodeAdjustment(preservedAdjustment, rect: rect, planes: writtenPlanes) {
                blocks.append((PSDEaselBlock.key, easel))
            } else if adjustment == nil, smartFilters == nil, !layer.filters.isEmpty {
                let embeddedPSD = layer.smartObject.flatMap { try? data(for: $0.contents) }
                if let easel = PSDEaselBlock.encodeFilteredLayer(layer, embeddedPSD: embeddedPSD, rect: rect, planes: writtenPlanes) {
                    blocks.append((PSDEaselBlock.key, easel))
                }
            }
        }

        var mask: WrittenMask?
        if let alpha = entry?.mask {
            let data = [UInt8](arrayLiteral: 0, 0) + alpha
            mask = (maskRect, data, layer.mask?.isEnabled != true)
            channels.append((-2, data))
        } else if let layerMask = layer.mask {
            let maskFrame = adjustment == nil ? maskRect : CGRect(origin: .zero, size: canvasSize)
            if maskFrame.width > 0, maskFrame.height > 0 {
                let maskImage = Bitmap.render(size: maskFrame.size) { context in
                    context.setFillColor(RGBAColor.white.cgColor)
                    context.fill(CGRect(origin: .zero, size: maskFrame.size))
                    context.translateBy(x: -maskFrame.minX, y: -maskFrame.minY)
                    context.concatenate(layer.affineTransform)
                    context.clear(CGRect(origin: .zero, size: layer.image.size))
                    Bitmap.draw(layerMask.image.cgImage, in: CGRect(origin: .zero, size: layer.image.size), context: context)
                }
                if let maskPixels = Bitmap.pixels(of: maskImage) {
                    let alpha = planes(maskPixels, rect: CGRect(origin: .zero, size: maskFrame.size))[3]
                    mask = (maskRect, channelData(alpha, width: Int(maskRect.width), height: Int(maskRect.height), large: large), !layerMask.isEnabled)
                    channels.append((-2, mask!.data))
                }
            }
        }

        var header = PSDBinaryWriter(isLarge: large)
        header.int32(Int(rect.minY))
        header.int32(Int(rect.minX))
        header.int32(Int(rect.maxY))
        header.int32(Int(rect.maxX))
        header.uint16(channels.count)
        for channel in channels {
            header.int16(channel.id)
            header.length(channel.data.count)
        }
        header.ascii("8BIM")
        header.ascii(blendKey(layer.blendMode))
        header.uint8(Int((min(max(opacity, 0), 1) * 255).rounded()))
        header.uint8(layer.isClipped ? 1 : 0)
        // Bits 3 and 4 identify the stored pixels as a preview of the shape.
        header.uint8((layer.isVisible ? 0 : 2) | (shape ? 0x18 : 0))
        header.uint8(0)

        if layer.isLocked { blocks.append(("lspf", PSDDocumentInfo.lockBlock)) }
        blocks += extraBlocks
        if !preserved.contains(where: { $0.key == "TySh" }), let type = PSDText.block(for: layer) {
            blocks.append(("TySh", type))
        }
        blocks += kept(preserved, besides: blocks)
        var extra = PSDBinaryWriter(isLarge: large)
        if let mask {
            let body = maskRecord(mask, defaultColor: 255, parameters: layer.photoshop?.maskParameters.map { [UInt8]($0) } ?? [])
            extra.uint32(body.count)
            extra.bytes(body)
        } else {
            extra.uint32(0)
        }
        let ranges = layer.photoshop?.blendingRanges.map { [UInt8]($0) } ?? []
        extra.uint32(ranges.count)
        extra.bytes(ranges)
        extra.pascalName(layer.name)
        extra.unicodeName(layer.name)
        for block in blocks { extra.taggedBlock(block.key, block.data) }
        header.uint32(extra.data.count)
        header.bytes(extra.data)
        return Record(header: header.data, channels: channels.flatMap(\.data), embeddedFile: embeddedFile,
                      tiles: effects == nil ? [] : tile.map { [$0] } ?? [], filterEffect: filterEffect, linkedFile: linkedFile)
    }

    private typealias WrittenMask = (rect: CGRect, data: [UInt8], disabled: Bool)

    /// A mask's record: where it lies, what shows past it, and its density
    /// and feather when the file it came from set them.
    private static func maskRecord(_ mask: WrittenMask, defaultColor: Int, parameters: [UInt8]) -> [UInt8] {
        var body = PSDBinaryWriter()
        func rect() {
            body.int32(Int(mask.rect.minY))
            body.int32(Int(mask.rect.minX))
            body.int32(Int(mask.rect.maxY))
            body.int32(Int(mask.rect.maxX))
        }
        rect()
        body.uint8(defaultColor)
        let flags = (mask.disabled ? 2 : 0) | (parameters.isEmpty ? 0 : 0x10)
        body.uint8(flags)
        if parameters.isEmpty {
            body.zeros(2)
        } else {
            // Density and feather, then the same mask again as the
            // real one, as only a twenty-byte record goes without it.
            body.bytes(parameters)
            body.uint8(flags)
            body.uint8(defaultColor)
            rect()
            if body.data.count % 2 != 0 { body.zeros(1) }
        }
        return body.data
    }

    /// A group's mask over the canvas, hiding everything past it.
    private static func groupMask(_ mask: GroupMask, canvasSize: CGSize, large: Bool, samples: [UInt8]?) -> WrittenMask? {
        let rect = CGRect(x: 0, y: 0, width: Int(canvasSize.width), height: Int(canvasSize.height))
        if let samples { return (rect, [0, 0] + samples, !mask.isEnabled) }
        guard rect.width > 0, rect.height > 0, let pixels = Bitmap.pixels(of: mask.canvasImage(size: rect.size)) else { return nil }
        let alpha = planes(pixels, rect: rect)[3]
        return (rect, channelData(alpha, width: Int(rect.width), height: Int(rect.height), large: large), !mask.isEnabled)
    }

    /// `blendKey` is the group's; Photoshop's `pass` lets its layers mix
    /// one by one.
    private static func folderRecord(
        name: String, opacity: Double, isVisible: Bool, type: Int, blendKey: String, blocks: [(key: String, data: [UInt8])] = [],
        components: Int, mask: WrittenMask? = nil, maskParameters: [UInt8] = [], large: Bool
    ) -> Record {
        var header = PSDBinaryWriter(isLarge: large)
        header.zeros(16)
        header.uint16(components + (mask == nil ? 1 : 2))
        for id in -1..<components {
            header.int16(id)
            header.length(2)
        }
        if let mask {
            header.int16(-2)
            header.length(mask.data.count)
        }
        header.ascii("8BIM")
        header.ascii(blendKey)
        header.uint8(Int((min(max(opacity, 0), 1) * 255).rounded()))
        header.uint8(0)
        header.uint8(isVisible ? 0 : 2)
        header.uint8(0)
        var extra = PSDBinaryWriter(isLarge: large)
        if let mask {
            let body = maskRecord(mask, defaultColor: 0, parameters: maskParameters)
            extra.uint32(body.count)
            extra.bytes(body)
        } else {
            extra.uint32(0)
        }
        extra.uint32(0)
        extra.pascalName(name)
        extra.unicodeName(name)
        extra.ascii("8BIM")
        extra.ascii("lsct")
        extra.uint32(type == 3 ? 4 : 12)
        extra.uint32(type)
        if type != 3 {
            extra.ascii("8BIM")
            extra.ascii(blendKey)
        }
        for block in blocks { extra.taggedBlock(block.key, block.data) }
        header.uint32(extra.data.count)
        header.bytes(extra.data)
        return Record(header: header.data, channels: [UInt8](repeating: 0, count: 2 * (components + 1)) + (mask?.data ?? []))
    }

    /// Blocks kept from the file the layer came from, but not those of a
    /// kind already written.
    private static func kept(_ blocks: [PhotoshopExtras.Block], besides written: [(key: String, data: [UInt8])]) -> [(key: String, data: [UInt8])] {
        let keys = Set(written.map(\.key) + ["luni", "lsct"])
        // Locks as they were, unless the lock on everything has changed:
        // locked, Easel writes its own.
        return blocks.filter { !keys.contains($0.key) && !($0.key == "lspf" && PSDDocumentInfo.isLocked([UInt8]($0.data))) }
            .map { ($0.key, [UInt8]($0.data)) }
    }

    // MARK: - Pixels

    /// An image's pixels in the colour space the file is written in.
    static func pixels(of image: CGImage, in space: CGColorSpace) -> PixelBuffer? {
        guard space !== Bitmap.colorSpace else { return Bitmap.pixels(of: image) }
        #if os(WASI) || os(Windows) || os(Linux)
        if let profile = RGBMatrixProfile(space.copyICCData() as Data?), var pixels = Bitmap.pixels(of: image) {
            profile.convert(&pixels.bytes, toSRGB: false)
            return pixels
        }
        #endif
        let width = image.width, height = image.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: space, bitmapInfo: Bitmap.bitmapInfo
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? PixelBuffer(width: width, height: height, bytes: data) : nil
    }

    private static func drawnFrame(for layer: Layer, canvasSize: CGSize) -> CGRect {
        let canvas = CGRect(origin: .zero, size: canvasSize)
        guard layer.adjustment == nil else { return canvas }
        let bounds: CGRect
        if layer.hasActiveEffects {
            let styled = layer.styledImage
            bounds = layer.paddedRect(imageWidth: styled.composite.width, padding: styled.padding)
                .applying(layer.affineTransform)
        } else {
            bounds = layer.bounds
        }
        guard !bounds.isEmpty else { return .zero }
        let transform = layer.transform
        if transform.scaleX == 1, transform.scaleY == 1, transform.rotation == 0 {
            let own = layer.bounds
            let origin = CGPoint(x: own.minX.rounded(), y: own.minY.rounded())
            if abs(own.minX - origin.x) < 0.001, abs(own.minY - origin.y) < 0.001 {
                let frame = bounds.integral
                if Bitmap.fits(frame.size) { return frame }
            }
        }
        let clipped = bounds.insetBy(dx: -1, dy: -1).integral.intersection(canvas)
        return clipped.isNull ? .zero : clipped
    }

    /// The smallest rectangle holding every visible pixel.
    static func opaqueBounds(_ pixels: PixelBuffer) -> CGRect {
        var minX = pixels.width, minY = pixels.height, maxX = -1, maxY = -1
        pixels.bytes.withUnsafeBufferPointer { bytes in
            for y in 0..<pixels.height {
                let row = y * pixels.width * 4
                for x in 0..<pixels.width where bytes[row + x * 4 + 3] != 0 {
                    minX = min(minX, x)
                    maxX = max(maxX, x)
                    minY = min(minY, y)
                    maxY = max(maxY, y)
                }
            }
        }
        guard maxX >= 0 else { return .zero }
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    /// Red, green, blue and alpha planes of a rectangle, colour no longer
    /// premultiplied, as Photoshop stores it.
    static func planes(_ pixels: PixelBuffer, rect: CGRect) -> [[UInt8]] {
        let width = Int(rect.width), height = Int(rect.height)
        var planes = [[UInt8]](repeating: [UInt8](repeating: 0, count: width * height), count: 4)
        pixels.bytes.withUnsafeBufferPointer { bytes in
            for y in 0..<height {
                for x in 0..<width {
                    let source = ((y + Int(rect.minY)) * pixels.width + x + Int(rect.minX)) * 4
                    let target = y * width + x
                    let alpha = Int(bytes[source + 3])
                    planes[3][target] = UInt8(alpha)
                    guard alpha > 0 else { continue }
                    for channel in 0..<3 {
                        planes[channel][target] = UInt8(min(255, (Int(bytes[source + channel]) * 255 + alpha / 2) / alpha))
                    }
                }
            }
        }
        return planes
    }

    /// One channel, PackBits-compressed row by row.
    private static func channelData(_ plane: [UInt8], width: Int, height: Int, large: Bool) -> [UInt8] {
        let rows = packRows(plane, width: width, height: height)
        var out = PSDBinaryWriter(isLarge: large)
        out.uint16(1)
        for length in rows.lengths { out.rowLength(length) }
        out.bytes(rows.bytes)
        return out.data
    }

    private static func packRows(_ plane: [UInt8], width: Int, height: Int) -> (lengths: [Int], bytes: [UInt8]) {
        var lengths: [Int] = []
        lengths.reserveCapacity(height)
        var bytes: [UInt8] = []
        plane.withUnsafeBufferPointer { plane in
            for y in 0..<height {
                let start = bytes.count
                packBits(UnsafeBufferPointer(rebasing: plane[(y * width)..<((y + 1) * width)]), into: &bytes)
                lengths.append(bytes.count - start)
            }
        }
        return (lengths, bytes)
    }

    package static func packBits(_ row: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        row.withUnsafeBufferPointer { packBits($0, into: &out) }
        return out
    }

    /// PackBits: runs of three or more repeats, and literals between them.
    private static func packBits(_ row: UnsafeBufferPointer<UInt8>, into out: inout [UInt8]) {
        var index = 0
        var literal = 0
        func flush(_ out: inout [UInt8]) {
            while literal < index {
                let end = min(literal + 128, index)
                out.append(UInt8(end - literal - 1))
                out.append(contentsOf: row[literal..<end])
                literal = end
            }
        }
        while index < row.count {
            var run = 1
            while index + run < row.count, row[index + run] == row[index], run < 128 { run += 1 }
            if run >= 3 {
                flush(&out)
                out.append(UInt8(bitPattern: Int8(1 - run)))
                out.append(row[index])
                index += run
                literal = index
            } else {
                index += 1
            }
        }
        flush(&out)
    }

    private static func blendKey(_ mode: LayerBlendMode) -> String {
        switch mode {
        case .normal: return "norm"
        case .multiply: return "mul "
        case .darken: return "dark"
        case .colorBurn: return "idiv"
        case .plusDarker: return "lbrn"
        case .screen: return "scrn"
        case .lighten: return "lite"
        case .colorDodge: return "div "
        case .plusLighter: return "lddg"
        case .overlay: return "over"
        case .softLight: return "sLit"
        case .hardLight: return "hLit"
        case .difference: return "diff"
        case .exclusion: return "smud"
        case .hue: return "hue "
        case .saturation: return "sat "
        case .color: return "colr"
        case .luminosity: return "lum "
        case .dissolve: return "diss"
        case .darkerColor: return "dkCl"
        case .lighterColor: return "lgCl"
        case .vividLight: return "vLit"
        case .linearLight: return "lLit"
        case .pinLight: return "pLit"
        case .hardMix: return "hMix"
        case .subtract: return "fsub"
        case .divide: return "fdiv"
        }
    }
}

/// Big-endian bytes, as Photoshop files are written.
package struct PSDBinaryWriter {
    package var data: [UInt8] = []
    /// Writing a large document (`.psb`), where lengths run longer.
    package var isLarge = false

    /// A section's or channel's length: eight bytes in a large document.
    package mutating func length(_ value: Int) { if isLarge { uint64(value) } else { uint32(value) } }
    /// A compressed row's length: four bytes in a large document.
    package mutating func rowLength(_ value: Int) { if isLarge { uint32(value) } else { uint16(value) } }

    package mutating func bytes(_ bytes: [UInt8]) { data += bytes }
    package mutating func zeros(_ count: Int) { data += [UInt8](repeating: 0, count: count) }
    package mutating func ascii(_ string: String) { data += Array(string.utf8) }
    package mutating func uint8(_ value: Int) { data.append(UInt8(truncatingIfNeeded: value)) }
    package mutating func uint16(_ value: Int) { data += [UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)] }
    package mutating func int16(_ value: Int) { uint16(value & 0xFFFF) }
    package mutating func uint32(_ value: Int) {
        data += [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
    }
    package mutating func int32(_ value: Int) { uint32(Int(truncatingIfNeeded: UInt32(truncatingIfNeeded: value))) }

    /// A Pascal name, at most 255 bytes, padded to four.
    package mutating func pascalName(_ name: String) {
        var bytes = Array(name.utf8.prefix(255))
        // Photoshop reads this as Mac Roman; plain ASCII stays readable.
        bytes = bytes.map { $0 < 128 ? $0 : UInt8(ascii: "?") }
        let start = data.count
        data.append(UInt8(bytes.count))
        data += bytes
        while (data.count - start) % 4 != 0 { data.append(0) }
    }

    /// The name in full, as UTF-16.
    package mutating func unicodeName(_ name: String) {
        let units = Array(name.utf16)
        ascii("8BIM")
        ascii("luni")
        let length = 4 + units.count * 2
        let padded = (length + 3) / 4 * 4
        uint32(padded)
        uint32(units.count)
        for unit in units { uint16(Int(unit)) }
        zeros(padded - length)
    }
}

extension PSDBinaryWriter {
    package mutating func uint64(_ value: Int) {
        uint32(Int(UInt64(value) >> 32))
        uint32(Int(truncatingIfNeeded: UInt32(truncatingIfNeeded: value)))
    }

    package mutating func float64(_ value: Double) {
        let bits = value.bitPattern
        data += [56, 48, 40, 32, 24, 16, 8, 0].map { UInt8(truncatingIfNeeded: bits >> UInt64($0)) }
    }

    /// A length-prefixed UTF-16 string, ending in a zero unit, as
    /// descriptors write names and text.
    package mutating func unicodeString(_ string: String) {
        let units = Array(string.utf16) + [0]
        uint32(units.count)
        for unit in units { uint16(Int(unit)) }
    }

    /// An image resource: signature, id, name and data, each padded to be even.
    package mutating func resource(_ id: Int, name: [UInt8] = [], _ body: [UInt8]) {
        ascii("8BIM")
        uint16(id)
        uint8(name.count)
        bytes(name)
        if (name.count + 1) % 2 != 0 { zeros(1) }
        uint32(body.count)
        bytes(body)
        if body.count % 2 != 0 { zeros(1) }
    }

    /// A tagged block: signature, key, length and data, padded to `padding`.
    /// Some keys take a longer length in a large document.
    package mutating func taggedBlock(_ key: String, _ body: [UInt8], padding: Int = 2) {
        let padded = (body.count + padding - 1) / padding * padding
        taggedBlockHeader(key, length: padded)
        bytes(body)
        zeros(padded - body.count)
    }

    package mutating func taggedBlockHeader(_ key: String, length: Int) {
        ascii("8BIM")
        ascii(key)
        if isLarge && PSDReader.longKeys.contains(key) { uint64(length) } else { uint32(length) }
    }
}

