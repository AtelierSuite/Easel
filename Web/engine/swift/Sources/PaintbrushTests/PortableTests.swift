import Compression
import CoreGraphics
import Foundation
import Testing
@testable import Paintbrush

@Suite("Stand-ins for Apple's frameworks")
struct PortableTests {
    @Test func laterLZ4BlocksCopyFromEarlierOnes() {
        func size(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(value >> ($0 * 8) & 0xFF) } }
        let first = Array("abcdefgh".utf8)
        let source = Array("bv41".utf8) + size(8) + size(9) + [0x80] + first
            + Array("bv41".utf8) + size(8) + size(3) + [0x04, 8, 0] + Array("bv4$".utf8)
        var out = [UInt8](repeating: 0, count: 16)
        #expect(compression_decode_buffer(&out, 16, source, source.count, nil, COMPRESSION_LZ4) == 16)
        #expect(out == first + first)
    }

    @Test func grownSelectionsStayRound() throws {
        let dot = Selection(shape: .rectangle(CGRect(x: 30, y: 30, width: 1, height: 1)))
        let grown = try #require(dot.modified(.expand, radius: 20, canvasSize: CGSize(width: 61, height: 61)))
        let coverage = grown.coverage(width: 61, height: 61)
        func covers(_ x: Int, _ y: Int) -> Bool { coverage[y * 61 + x] > 127 }
        #expect(covers(30, 11))
        #expect(covers(49, 30))
        #expect(covers(43, 43))
        #expect(!covers(47, 47))
    }
}
