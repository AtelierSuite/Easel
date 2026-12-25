import Foundation

/// Where a layer came from in a Pixelmator Pro document, so the document can
/// be written back in place changing only what was edited.
package struct PixelmatorSource: Equatable, Sendable {
    /// The layer's identifier in the document's layer table.
    package var identifier: String
    /// The pixels as they were read. Every edit makes a new image, so a
    /// layer still showing this one has pixels the document already holds.
    package var image: LayerImage?
    /// The layer's bitmap mask in the document, and its pixels as read.
    package var maskIdentifier: String?
    package var mask: LayerImage?
    /// A colour adjustments layer's filter as it was read.
    package var adjustment: LayerFilter?
    /// Set on Pixelmator's own preview, brought in to compare against: it is
    /// not part of the document, and is written back only once painted on.
    package var isPreview = false
    /// Set on a layer standing in for a group Pixelmator bends as one, which
    /// Easel shows drawn bent: how the layer was read. While its pixels,
    /// place and mask stay as they were, the group is kept as it is.
    package var standIn: StandIn?

    package struct StandIn: Equatable, Sendable {
        package var transform: LayerTransform
        package var isMaskEnabled: Bool?
        package var baseline: CanvasChange?
    }
}
