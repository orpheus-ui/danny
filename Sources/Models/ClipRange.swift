import Foundation

/// Milliseconds give equivalent inputs one identity and avoid floating-point
/// rounding in the section request, saved history and file name.
nonisolated struct ClipRange: Hashable, Codable, Sendable {
    let startMilliseconds: Int
    let endMilliseconds: Int

    /// Bound the whole seconds before converting or multiplying user input.
    private static let maxSeconds = Int(Int32.max)

    init?(startMilliseconds: Int, endMilliseconds: Int) {
        guard startMilliseconds >= 0, startMilliseconds < endMilliseconds,
              endMilliseconds / 1000 <= Self.maxSeconds else { return nil }
        self.startMilliseconds = startMilliseconds
        self.endMilliseconds = endMilliseconds
    }

    init?(start: String, end: String) {
        guard let start = Self.milliseconds(start), let end = Self.milliseconds(end) else { return nil }
        self.init(startMilliseconds: start, endMilliseconds: end)
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let start = try fields.decode(Int.self, forKey: .startMilliseconds)
        let end = try fields.decode(Int.self, forKey: .endMilliseconds)
        guard let range = Self(startMilliseconds: start, endMilliseconds: end) else {
            throw DecodingError.dataCorruptedError(
                forKey: .endMilliseconds, in: fields, debugDescription: "Invalid clip range",
            )
        }
        self = range
    }

    /// yt-dlp takes a leading asterisk and decimal seconds regardless of locale.
    var section: String {
        "*\(Self.seconds(startMilliseconds))-\(Self.seconds(endMilliseconds))"
    }

    var startLabel: String { Self.clock(startMilliseconds) }
    var endLabel: String { Self.clock(endMilliseconds) }
    var label: String { "\(startLabel)–\(endLabel)" }

    /// Accept seconds, M:SS and H:MM:SS, with up to three fractional digits.
    static func milliseconds(_ input: String) -> Int? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
        guard let whole = pieces.first, pieces.count <= 2 else { return nil }
        let fields = whole.split(separator: ":", omittingEmptySubsequences: false)
        guard (1 ... 3).contains(fields.count) else { return nil }
        var seconds = 0
        for (index, field) in fields.enumerated() {
            guard let value = digits(field), value <= maxSeconds,
                  index == 0 || (field.count == 2 && value < 60) else { return nil }
            seconds = seconds * 60 + value
            guard seconds <= maxSeconds else { return nil }
        }
        guard pieces.count == 2 else { return seconds * 1000 }
        let decimal = pieces[1]
        guard (1 ... 3).contains(decimal.count), let value = digits(decimal) else { return nil }
        return seconds * 1000 + value * [100, 10, 1][decimal.count - 1]
    }

    private static func digits(_ field: Substring) -> Int? {
        guard !field.isEmpty, field.utf8.allSatisfy({ (48 ... 57).contains($0) }) else { return nil }
        return Int(field)
    }

    private static func fraction(_ milliseconds: Int) -> String {
        let remainder = milliseconds % 1000
        guard remainder != 0 else { return "" }
        var decimal = String(format: ".%03d", remainder)
        while decimal.last == "0" {
            decimal.removeLast()
        }
        return decimal
    }

    private static func seconds(_ milliseconds: Int) -> String {
        String(milliseconds / 1000) + fraction(milliseconds)
    }

    private static func clock(_ milliseconds: Int) -> String {
        let seconds = milliseconds / 1000
        let hours = seconds >= 3600 ? "\(seconds / 3600):" : ""
        return hours + String(format: "%02d:%02d", seconds / 60 % 60, seconds % 60) + fraction(milliseconds)
    }
}
