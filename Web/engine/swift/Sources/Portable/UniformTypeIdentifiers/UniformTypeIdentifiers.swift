import Foundation

public struct UTType: Hashable, Sendable, CustomStringConvertible {
    public let identifier: String
    public var description: String { identifier }

    public func conforms(to type: UTType) -> Bool { self == type }

    public static let png = UTType(identifier: "public.png")
    public static let jpeg = UTType(identifier: "public.jpeg")
    public static let heic = UTType(identifier: "public.heic")
    public static let tiff = UTType(identifier: "public.tiff")
    public static let gif = UTType(identifier: "com.compuserve.gif")
    public static let webP = UTType(identifier: "org.webmproject.webp")
}
