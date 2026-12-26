import Foundation

/// Something in a file that saving it back from Easel would lose.
package enum WriteBackLoss: String, Sendable, CaseIterable {
    case depth
    case colorMode
    /// Alpha or spot channels beside the picture's own.
    case extraChannels
    /// Layers whose pixels could not be read, in either kind of file.
    case layers
    /// Adjustments Easel splits into several, written afresh.
    case adjustments
    /// A user mask and a vector mask, kept only as one.
    case masks
    /// A picture larger than a canvas may be, read smaller.
    case resolution
    /// An animation's or a document's frames or pages after the first.
    case frames

    /// What is lost, as the person is told when asked to save a copy.
    package var label: String {
        switch self {
        case .depth: String(localized: "WriteBackLoss.Depth")
        case .colorMode: String(localized: "WriteBackLoss.ColorMode")
        case .extraChannels: String(localized: "WriteBackLoss.ExtraChannels")
        case .layers: String(localized: "WriteBackLoss.Layers")
        case .adjustments: String(localized: "WriteBackLoss.Adjustments")
        case .masks: String(localized: "WriteBackLoss.Masks")
        case .resolution: String(localized: "WriteBackLoss.Resolution")
        case .frames: String(localized: "WriteBackLoss.Frames")
        }
    }
}
