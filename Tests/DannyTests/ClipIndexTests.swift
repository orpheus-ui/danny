@testable import Danny
import Foundation
import Testing

struct ClipIndexTests {
    private func word(_ value: Int) -> [UInt8] {
        [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
    }

    private func box(_ type: String, _ payload: [UInt8] = []) -> [UInt8] {
        word(8 + payload.count) + Array(type.utf8) + payload
    }

    private func inspect(_ data: [UInt8]) -> ClipIndex.Result {
        ClipIndex.inspect(Dictionary(uniqueKeysWithValues: zip(data.indices, data)), size: data.count)
    }

    private func index(_ lengths: [Int], version: Int = 0) -> [UInt8] {
        var table = word(version << 24) + word(1) + word(1000)
        table += [UInt8](repeating: 0, count: version == 0 ? 8 : 16)
        table += word(lengths.count)
        for length in lengths {
            table += word(length) + word(1000) + word(0)
        }
        return box("sidx", table)
    }

    @Test func `sparse probes skip large media and sample tables in either order`() {
        let track = box("trak", [UInt8](repeating: 0, count: 3 * ClipIndex.window))
        let movie = box("moov", track + box("udta"))
        let media = box("mdat", [UInt8](repeating: 0, count: 5 * ClipIndex.window))
        for data in [movie + media, media + movie] {
            var bytes: [Int: UInt8] = [:]
            for _ in 0 ..< 3 {
                guard case let .read(offset) = ClipIndex.inspect(bytes, size: data.count) else { break }
                for position in offset ..< min(data.count, offset + ClipIndex.window) {
                    bytes[position] = data[position]
                }
            }
            #expect(ClipIndex.inspect(bytes, size: data.count) == .indexed)
            #expect(bytes.count < data.count / 2)
        }
    }

    @Test(arguments: [0, 1])
    func `a global DASH index covers all fragments`(version: Int) {
        let movie = box("ftyp") + box("moov", box("trak") + box("mvex"))
        let first = box("moof") + box("mdat", [1, 2, 3])
        let last = box("moof") + box("mdat", [4, 5])
        let media = first + last
        let global = index([first.count, last.count], version: version)
        #expect(inspect(movie + global + media) == .indexed)
        #expect(inspect(movie + media) == .unsupported)
        #expect(inspect(movie + index([first.count]) + media) == .unsupported)
        #expect(inspect(movie + index([1, 2]) + media) == .unsupported)
        #expect(inspect(movie + index([0x8000_0001, 2]) + media) == .unsupported)
        #expect(inspect(movie + global + first) == .unsupported)
        #expect(inspect(movie + global + box("free") + media) == .unsupported)
    }

    @Test func `truncated invalid and overflowing box sizes are rejected`() {
        let extended = word(1) + Array("moov".utf8)
        let valid = extended + word(0) + word(24) + box("trak") + box("mdat", [0])
        #expect(inspect(valid) == .indexed)
        let bad: [[UInt8]] = [
            [], word(1), word(4) + word(0), box("moov"), box("mdat"),
            extended + word(0) + word(8), extended + word(-1) + word(-1),
            box("moov", word(99) + word(0)), box("moov", box("trak")) + box("mdat"),
            box("sidx", [0]), box("moov", box("trak") + box("mvex")) + box("mdat", [0]),
        ]
        for data in bad {
            #expect(inspect(data) == .unsupported)
        }
    }

    @Test func `only bounded HTTP partial responses match the requested window`() throws {
        let url = try #require(URL(string: "https://example.invalid/fixture.mp4"))
        func size(_ header: String, offset: Int = 0, status: Int = 206, encoding: String = "identity") -> Int? {
            guard let response = HTTPURLResponse(
                url: url, statusCode: status, httpVersion: nil,
                headerFields: ["Content-Range": header, "Content-Encoding": encoding],
            ) else { return nil }
            return ClipIndex.resourceSize(response, offset: offset)
        }
        #expect(size("bytes 0-8191/9000") == 9000)
        #expect(size("bytes 8192-8999/9000", offset: 8192) == 9000)
        #expect(size("bytes 0-8191/9000", status: 200) == nil)
        #expect(size("bytes 0-8191/9000", encoding: "gzip") == nil)
        #expect(size("bytes 0-8191/9000", offset: 1) == nil)
        #expect(size("bytes 0-8192/9000") == nil)
        #expect(size("bytes 0-8191/100") == nil)
        #expect(size("bytes 0-8191/*") == nil)
        #expect(size("bytes 0-8191/99999999999999999999") == nil)
    }
}
