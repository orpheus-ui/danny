@testable import Danny
import Foundation
import Testing

struct ClipRangeTests {
    @Test(arguments: [
        ("0", 0),
        ("0.001", 1),
        ("12.5", 12500),
        ("12.05", 12050),
        ("012.500", 12500),
        (" 1:30.50 ", 90500),
        ("90:00", 5_400_000),
        ("1:02:03.004", 3_723_004),
        ("25:00:00", 90_000_000),
        ("2147483647.999", 2_147_483_647_999),
    ])
    func `clock values convert to exact integer milliseconds`(text: String, expected: Int) {
        #expect(ClipRange.milliseconds(text) == expected)
    }

    @Test(arguments: [
        "", " ", ".", "1.", ".2", "1.2345", "000.1.1", "-1", "+2", "1e3", "nan", "inf", "2,5",
        "2:", ":45", "1:2", "2:60", "1:00:60", "1:60:00", "1:02:03:04", "1::23", "0:3.2", "1 :00", "1: 30",
        "https://example.com", "*1-3", "2147483648", "596524:00:00", "9223372036854775807:59:59",
    ])
    func `invalid, ambiguous and overflowing timestamps cannot become arguments`(input: String) {
        #expect(ClipRange.milliseconds(input) == nil)
        #expect(ClipRange(start: input, end: "10") == nil)
        #expect(ClipRange(start: "0", end: input) == nil)
    }

    @Test func `the end is strictly later than the start`() {
        #expect(ClipRange(start: "1:00", end: "60.000") == nil)
        #expect(ClipRange(start: "10.001", end: "10") == nil)
        #expect(ClipRange(startMilliseconds: -1, endMilliseconds: 1000) == nil)
        #expect(ClipRange(startMilliseconds: 0, endMilliseconds: Int.max) == nil)
    }

    @Test func `equivalent times identify one clip and produce a canonical section`() throws {
        let clip = try #require(ClipRange(start: "12.500", end: "1:05"))
        let equivalent = try #require(ClipRange(start: "00:12.5", end: "65"))
        let other = try #require(ClipRange(start: "12.501", end: "65"))
        #expect(Set([clip, equivalent, other]).count == 2)
        #expect(clip.startMilliseconds == 12500)
        #expect(clip.endMilliseconds == 65000)
        #expect(clip.label == "00:12.5–01:05")
        #expect(clip.section == "*12.5-65")
        #expect(other.section == "*12.501-65")
    }

    @Test func `clock labels and saved ranges round trip across an hour boundary`() throws {
        let clip = try #require(ClipRange(start: "59:59.999", end: "1:00:00.001"))
        #expect(clip.label == "59:59.999–1:00:00.001")
        #expect(clip.section == "*3599.999-3600.001")
        #expect(ClipRange(start: clip.startLabel, end: clip.endLabel) == clip)
        let data = try JSONEncoder().encode(clip)
        let decoded = try JSONDecoder().decode(ClipRange.self, from: data)
        #expect(decoded == clip)
    }

    @Test func `an invalid stored range cannot bypass ordering checks`() {
        let data = Data(#"{"startMilliseconds":5000,"endMilliseconds":0}"#.utf8)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(ClipRange.self, from: data)
        }
    }
}
