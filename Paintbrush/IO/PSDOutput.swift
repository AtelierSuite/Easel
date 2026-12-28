import Foundation

/// Where a Photoshop document's bytes collect: a temporary file on Apple's
/// platforms, as a tall stack of layers outgrows what iOS lets an app hold,
/// and memory elsewhere.
final class PSDOutput {
    private(set) var count = 0

    #if canImport(Darwin)
    private let url: URL
    private let handle: FileHandle

    init() throws {
        url = FileManager.default.temporaryDirectory.appending(path: "PSD-\(UUID().uuidString)")
        try Data().write(to: url)
        handle = try FileHandle(forUpdating: url)
    }

    deinit {
        try? handle.close()
        try? FileManager.default.removeItem(at: url)
    }

    func write(_ bytes: [UInt8]) throws {
        try autoreleasepool { try handle.write(contentsOf: bytes) }
        count += bytes.count
    }

    /// Moves everything in `other` to the end of this one.
    func append(_ other: PSDOutput) throws {
        try other.handle.seek(toOffset: 0)
        while try autoreleasepool(invoking: {
            guard let chunk = try other.handle.read(upToCount: 1 << 22), !chunk.isEmpty else { return false }
            try handle.write(contentsOf: chunk)
            return true
        }) {}
        count += other.count
        try other.handle.truncate(atOffset: 0)
        other.count = 0
    }

    /// Mapped rather than read; the pages outlive the file's removal.
    func finish() throws -> Data {
        try Data(contentsOf: url, options: .alwaysMapped)
    }
    #else
    private var chunks: [[UInt8]] = []

    init() throws {}

    func write(_ bytes: [UInt8]) throws {
        chunks.append(bytes)
        count += bytes.count
    }

    func append(_ other: PSDOutput) throws {
        chunks += other.chunks
        count += other.count
        other.chunks = []
        other.count = 0
    }

    func finish() throws -> Data {
        var data = Data(capacity: count)
        for index in chunks.indices {
            data.append(contentsOf: chunks[index])
            chunks[index] = []
        }
        chunks = []
        return data
    }
    #endif
}

/// Lets go of what drawing leaves behind before the next layer is drawn.
func releasingTemporaries<Result>(_ body: () throws -> Result) rethrows -> Result {
    #if canImport(ObjectiveC)
    try autoreleasepool(invoking: body)
    #else
    try body()
    #endif
}
