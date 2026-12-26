import CoreGraphics
import Foundation

/// A folder of layers. Groups have no pixels of their own: they show, hide,
/// fade and lock the layers in them together, and can sit inside each other.
/// Their layers are always next to each other in the stack.
package struct LayerGroup: Identifiable, Codable, Equatable, Sendable {
    package var id = UUID()
    package var name: String
    /// The group this one is inside, if any.
    package var parentID: UUID?
    package var isVisible = true
    package var opacity = 1.0
    package var isLocked = false
    /// Whether its layers are listed under it in the Layers panel.
    package var isExpanded = true
    /// Nil passes through, as Photoshop's groups do unless told otherwise:
    /// the group's layers mix with what is beneath one by one. Any mode
    /// puts the group's layers together on their own first, and mixes that
    /// with what is beneath as one layer would be.
    package var blendMode: LayerBlendMode?
    /// What its Photoshop file had that Easel does not use, to write back.
    package var photoshop: PhotoshopExtras?
    /// The group's identifier in the Pixelmator Pro document it was read
    /// from, so it is written back in place.
    package var pixelmatorID: String?
    /// A mask over everything in the group. A masked group is put together
    /// on its own, as one in a blend mode is, then masked. Kept in a file of
    /// its own rather than with the group's settings.
    package var mask: GroupMask?

    /// The mask as the Pixelmator Pro document it was read from has it,
    /// which is left there while this one is the same.
    package var pixelmatorMask: GroupMask?

    /// The mask, when it is turned on.
    package var activeMask: GroupMask? { mask?.isEnabled == true ? mask : nil }

    private enum CodingKeys: String, CodingKey {
        case id, name, parentID, isVisible, opacity, isLocked, isExpanded, blendMode, photoshop, pixelmatorID
    }

    package init(
        id: UUID = UUID(),
        name: String,
        parentID: UUID? = nil,
        isVisible: Bool = true,
        opacity: Double = 1.0,
        isLocked: Bool = false,
        isExpanded: Bool = true,
        blendMode: LayerBlendMode? = nil,
        photoshop: PhotoshopExtras? = nil,
        pixelmatorID: String? = nil
    ) {
        self.id = id
        self.name = name
        self.parentID = parentID
        self.isVisible = isVisible
        self.opacity = opacity
        self.isLocked = isLocked
        self.isExpanded = isExpanded
        self.blendMode = blendMode
        self.photoshop = photoshop
        self.pixelmatorID = pixelmatorID
    }
}

/// A group's mask: pixels placed on the canvas as a layer's are, showing
/// the group where they are opaque and hiding it where they are clear and
/// past their edges.
package struct GroupMask: Equatable, Sendable {
    package var image: LayerImage
    package var transform: LayerTransform
    /// Turned off, the whole group shows, but the mask is kept.
    package var isEnabled = true

    package init(image: LayerImage, transform: LayerTransform, isEnabled: Bool = true) {
        self.image = image
        self.transform = transform
        self.isEnabled = isEnabled
    }

    /// The mask drawn at its place on a canvas of `size`.
    package func canvasImage(size: CGSize) -> CGImage {
        Bitmap.render(size: size) { context in
            context.concatenate(transform.affineTransform(for: image.size))
            Bitmap.draw(image.cgImage, in: CGRect(origin: .zero, size: image.size), context: context)
        }
    }

    package static func revealingAll(canvasSize: CGSize) -> GroupMask {
        GroupMask(
            image: LayerImage(Bitmap.solid(size: canvasSize, color: .white)),
            transform: LayerTransform(position: CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2))
        )
    }

    package static func hidingAll(canvasSize: CGSize) -> GroupMask {
        GroupMask(
            image: LayerImage(Bitmap.solid(size: canvasSize, color: .clear)),
            transform: LayerTransform(position: CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2))
        )
    }

    package static func revealing(_ selection: Selection, canvasSize: CGSize) -> GroupMask {
        let image = Bitmap.render(size: canvasSize) { context in
            selection.clip(context, canvasSize: canvasSize)
            context.setFillColor(RGBAColor.white.cgColor)
            context.fill(CGRect(origin: .zero, size: canvasSize))
        }
        return GroupMask(
            image: LayerImage(image),
            transform: LayerTransform(position: CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2))
        )
    }

    package func inverted(canvasSize: CGSize) -> GroupMask {
        let centered = LayerTransform(position: CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2))
        let aligned = image.size == canvasSize && transform == centered
        let source = aligned ? image : LayerImage(canvasImage(size: canvasSize))
        let inverted = LayerMask(image: source, isEnabled: isEnabled).inverted()
        return GroupMask(image: inverted.image, transform: centered, isEnabled: isEnabled)
    }

    package func preview(maxPixelSize: Int = 160) -> CGImage {
        LayerMask(image: image, isEnabled: isEnabled).preview(maxPixelSize: maxPixelSize)
    }
}

/// One thing in the stack as it is drawn: a layer, or a group whose layers
/// are put together on their own before they mix with what is beneath.
package enum DrawItem {
    case layer(Layer)
    case group(LayerGroup, [DrawItem])
    /// A group that passes through, faded: its layers mix with what is
    /// beneath one by one, and the result shows at the group's opacity
    /// over what was there before.
    case faded(LayerGroup, [DrawItem])

    /// Whether the item mixes with what is beneath as a plain layer does,
    /// so that items like it can be put together first and give the same.
    fileprivate var mixesPlainly: Bool {
        switch self {
        case .layer(let layer): return !layer.isVisible || (layer.blendMode == .normal && !layer.isAdjustment)
        case .group(let group, _): return !group.isVisible || (group.blendMode ?? .normal) == .normal
        case .faded(let group, _): return !group.isVisible
        }
    }
}

extension Composition {
    package func group(_ id: UUID?) -> LayerGroup? {
        guard let id else { return nil }
        return groups.first { $0.id == id }
    }

    /// The groups a layer or group sits in, innermost first.
    package func ancestors(of groupID: UUID?) -> [LayerGroup] {
        var chain: [LayerGroup] = []
        var current = group(groupID)
        while let found = current, !chain.contains(where: { $0.id == found.id }) {
            chain.append(found)
            current = group(found.parentID)
        }
        return chain
    }

    /// Whether a group is, or is inside, another.
    package func group(_ id: UUID, isInside other: UUID) -> Bool {
        ancestors(of: id).contains { $0.id == other }
    }

    /// The layers with their groups' settings counted in: hidden when any
    /// group they are in is hidden, and faded by every group's opacity.
    package var displayLayers: [Layer] {
        guard !groups.isEmpty else { return layers }
        return layers.map { layer in
            var shown = layer
            for group in ancestors(of: layer.groupID) {
                shown.isVisible = shown.isVisible && group.isVisible
                shown.opacity *= group.opacity
            }
            return shown
        }
    }

    /// The stack as it is drawn, bottom first. Groups that pass through
    /// leave their layers in the stack, hidden with the group; the others
    /// hold theirs. A faded group fades as one, whichever it is.
    package var drawItems: [DrawItem] {
        guard !groups.isEmpty else { return layers.map { .layer($0) } }
        func items(_ members: [Layer], in parent: UUID?, isVisible: Bool, opacity: Double) -> [DrawItem] {
            var result: [DrawItem] = []
            var placed = Set<UUID>()
            for layer in members {
                guard let child = child(under: parent, holding: layer), let folder = group(child) else {
                    var shown = layer
                    shown.isVisible = shown.isVisible && isVisible
                    shown.opacity *= opacity
                    result.append(.layer(shown))
                    continue
                }
                guard placed.insert(child).inserted else { continue }
                let inside = members.filter { member in
                    member.groupID == child || ancestors(of: member.groupID).contains { $0.id == child }
                }
                let passes = folder.blendMode == nil && folder.activeMask == nil
                let fades = isVisible && folder.isVisible && folder.opacity > 0 && folder.opacity * opacity < 1
                if passes, fades {
                    let drawn = items(inside, in: child, isVisible: true, opacity: 1)
                    var shown = folder
                    shown.opacity = folder.opacity * opacity
                    if drawn.allSatisfy(\.mixesPlainly) {
                        // Put together first, plain layers fade the same.
                        shown.blendMode = .normal
                        result.append(.group(shown, drawn))
                    } else {
                        result.append(.faded(shown, drawn))
                    }
                } else if passes {
                    result += items(inside, in: child, isVisible: isVisible && folder.isVisible, opacity: opacity * folder.opacity)
                } else {
                    var shown = folder
                    shown.isVisible = folder.isVisible && isVisible
                    shown.opacity = folder.opacity * opacity
                    result.append(.group(shown, items(inside, in: child, isVisible: true, opacity: 1)))
                }
            }
            return result
        }
        return items(layers, in: nil, isVisible: true, opacity: 1)
    }

    /// Whether a layer or any group it is in is locked.
    package func isLocked(_ layer: Layer) -> Bool {
        layer.isLocked || ancestors(of: layer.groupID).contains(where: \.isLocked)
    }

    package func isLocked(_ group: LayerGroup) -> Bool {
        group.isLocked || ancestors(of: group.parentID).contains(where: \.isLocked)
    }

    package func isVisible(_ group: LayerGroup) -> Bool {
        group.isVisible && !ancestors(of: group.parentID).contains(where: { !$0.isVisible })
    }

    /// The layers in a group and in the groups inside it.
    package func layers(in groupID: UUID) -> [Layer] {
        layers.filter { layer in
            layer.groupID == groupID || ancestors(of: layer.groupID).contains { $0.id == groupID }
        }
    }

    /// A name nobody has used yet: "Group 2" after "Group 1".
    package func nextGroupName() -> String {
        Self.unusedName(String(localized: "Layer.DefaultName.Group"), among: groups.map(\.name))
    }

    /// The group directly under `parent` that holds `layer`.
    private func child(under parent: UUID?, holding layer: Layer) -> UUID? {
        let chain = ancestors(of: layer.groupID).map(\.id)
        guard let parent else { return chain.last }
        return chain.firstIndex(of: parent).flatMap { $0 > 0 ? chain[$0 - 1] : nil }
    }

    /// Moves a layer into a group, or out of every group with nil: on top of
    /// the group it joins, or of the whole stack.
    package mutating func moveLayer(_ id: Layer.ID, toGroup groupID: UUID?) {
        guard let index = index(of: id) else { return }
        var layer = layers.remove(at: index)
        layer.groupID = groupID
        if let groupID, let last = layers.lastIndex(where: { other in
            other.groupID == groupID || ancestors(of: other.groupID).contains { $0.id == groupID }
        }) {
            layers.insert(layer, at: last + 1)
        } else {
            layers.append(layer)
        }
        normalizeGroups()
    }

    /// Lets go of a group, its layers and groups moving up into its parent.
    package mutating func ungroup(_ groupID: UUID) {
        guard let group = group(groupID) else { return }
        for index in layers.indices where layers[index].groupID == groupID { layers[index].groupID = group.parentID }
        for index in groups.indices where groups[index].parentID == groupID { groups[index].parentID = group.parentID }
        groups.removeAll { $0.id == groupID }
        normalizeGroups()
    }

    /// Puts every group's layers next to each other, keeping the stack's
    /// order otherwise, and lets go of groups with nothing left in them.
    /// A group sits where its lowest layer was.
    package mutating func normalizeGroups() {
        guard !groups.isEmpty else { return }
        // Groups pointing at groups that are gone move up a level.
        let ids = Set(groups.map(\.id))
        for index in groups.indices where groups[index].parentID.map({ !ids.contains($0) }) ?? false {
            groups[index].parentID = nil
        }
        for index in layers.indices where layers[index].groupID.map({ !ids.contains($0) }) ?? false {
            layers[index].groupID = nil
        }

        func arrange(_ members: [Layer], parent: UUID?) -> [Layer] {
            var result: [Layer] = []
            var placed = Set<UUID>()
            for layer in members {
                guard let child = child(under: parent, holding: layer) else {
                    result.append(layer)
                    continue
                }
                guard placed.insert(child).inserted else { continue }
                let inside = members.filter { member in
                    member.groupID == child || ancestors(of: member.groupID).contains { $0.id == child }
                }
                result += arrange(inside, parent: child)
            }
            return result
        }
        layers = arrange(layers, parent: nil)

        // Groups with no layers anywhere inside them are gone.
        let used = Set(layers.flatMap { layer in ancestors(of: layer.groupID).map(\.id) })
        groups.removeAll { !used.contains($0.id) }
    }
}

/// One line of the Layers panel: a group's header or a layer, and how far
/// it is indented.
package enum LayerListRow: Identifiable, Equatable {
    case group(LayerGroup, depth: Int)
    case layer(Layer, depth: Int)

    package var id: UUID {
        switch self {
        case .group(let group, _): return group.id
        case .layer(let layer, _): return layer.id
        }
    }

    package var depth: Int {
        switch self {
        case .group(_, let depth), .layer(_, let depth): return depth
        }
    }
}

extension Composition {
    /// The Layers panel's lines, top layer first, each group's header above
    /// its layers, and nothing under a collapsed group.
    package var layerListRows: [LayerListRow] {
        var rows: [LayerListRow] = []
        var open: [UUID] = []
        for layer in layers.reversed() {
            let chain = Array(ancestors(of: layer.groupID).reversed().map(\.id))
            // Close groups this layer is not in.
            var common = 0
            while common < min(open.count, chain.count), open[common] == chain[common] { common += 1 }
            open.removeSubrange(common...)
            // Open the ones it is in, unless an outer one is collapsed.
            var hidden = open.contains { group($0)?.isExpanded == false }
            for id in chain[common...] {
                if !hidden, let group = group(id) {
                    rows.append(.group(group, depth: open.count))
                    hidden = !group.isExpanded
                }
                open.append(id)
            }
            if !hidden { rows.append(.layer(layer, depth: open.count)) }
        }
        return rows
    }

    /// Moves a layer from one line of the Layers panel to another. It joins
    /// whatever group it lands in: the group of the layer just above it, or
    /// the group whose header it lands under.
    package mutating func moveLayer(fromRow source: Int, toRow destination: Int) {
        var rows = layerListRows
        guard rows.indices.contains(source), case .layer(var moved, _) = rows[source] else { return }
        rows.move(fromOffsets: [source], toOffset: destination)
        guard let position = rows.firstIndex(where: { $0.id == moved.id }) else { return }

        moved.groupID = nil
        if position > 0 {
            switch rows[position - 1] {
            case .group(let group, _): moved.groupID = group.isExpanded ? group.id : group.parentID
            case .layer(let above, _): moved.groupID = above.groupID
            }
        }
        // Above whatever is now below it in the panel.
        var order = Array(layers.reversed())
        order.removeAll { $0.id == moved.id }
        var insertAt = order.count
        if position + 1 < rows.count {
            let below: Layer.ID? = switch rows[position + 1] {
            case .layer(let layer, _): layer.id
            case .group(let group, _): order.first { member in
                member.groupID == group.id || ancestors(of: member.groupID).contains { $0.id == group.id }
            }?.id
            }
            if let below, let index = order.firstIndex(where: { $0.id == below }) { insertAt = index }
        }
        order.insert(moved, at: insertAt)
        layers = order.reversed()
        normalizeGroups()
    }
}
