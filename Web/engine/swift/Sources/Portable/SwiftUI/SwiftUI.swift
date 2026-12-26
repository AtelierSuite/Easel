@_exported import CoreGraphics

// The few SwiftUI values Paintbrush's model uses: colours and localised labels.

public struct LocalizedStringKey: ExpressibleByStringInterpolation, Hashable, Sendable {
    public let key: String
    public init(_ key: String) { self.key = key }
    public init(stringLiteral value: String) { key = value }
}

public struct EnvironmentValues: Sendable {
    public init() {}
}

public struct Color: Hashable, Sendable {
    public enum RGBColorSpace: Sendable { case sRGB }

    public struct Resolved: Hashable, Sendable {
        public var red: Float
        public var green: Float
        public var blue: Float
        public var opacity: Float
    }

    let resolved: Resolved

    public init(_ space: RGBColorSpace = .sRGB, red: Double, green: Double, blue: Double, opacity: Double = 1) {
        resolved = Resolved(red: Float(red), green: Float(green), blue: Float(blue), opacity: Float(opacity))
    }

    public func resolve(in environment: EnvironmentValues) -> Resolved { resolved }
}

public enum BlendMode: Sendable {
    case normal, multiply, screen, overlay, darken, lighten, colorDodge, colorBurn, softLight, hardLight, difference,
         exclusion, hue, saturation, color, luminosity, sourceAtop, destinationOver, destinationOut, plusDarker, plusLighter
}

extension Array {
    /// Moves the elements at `offsets` to before `destination`, as SwiftUI's lists do.
    public mutating func move(fromOffsets offsets: IndexSet, toOffset destination: Int) {
        let moving = offsets.sorted().filter { indices.contains($0) }.map { self[$0] }
        let before = offsets.filter { $0 < destination }.count
        for offset in offsets.sorted(by: >) where indices.contains(offset) { remove(at: offset) }
        insert(contentsOf: moving, at: Swift.min(Swift.max(destination - before, 0), count))
    }
}
