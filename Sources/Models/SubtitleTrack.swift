import Foundation

/// A track's source matters on retry. A supplied caption should not quietly
/// become an automatic one if the site's list changes between probes.
nonisolated struct SubtitleTrack: Codable, Hashable, Identifiable, Sendable {
    let language: String
    let automatic: Bool

    var id: String { language }

    /// yt-dlp also reports the bytes fetched for each sidecar.
    static let fileExtensions: Set<String> = [
        "vtt", "srt", "ttml", "dfxp", "ass", "ssa", "lrc", "json3", "srv1", "srv2", "srv3",
        "webvtt", "smi", "sbv", "scc", "xml", "txt", "tt", "ismt", "json",
    ]

    static func failedToFetch(_ message: String) -> Bool {
        let error = message.lowercased()
        return error.contains("download video subtitle") || error.contains("download subtitle")
            || error.contains("write video subtitle")
    }

    static func isSidecar(_ path: String) -> Bool {
        fileExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    var label: String {
        Locale.current.localizedString(forIdentifier: language) ?? language
    }

    /// yt-dlp prefers supplied subtitles when both lists have a language.
    /// It accepts aliases, exclusions and regexes, so pass only language codes.
    static func available(in metadata: VideoMetadata) -> [SubtitleTrack] {
        let supplied = metadata.subtitles?.codes ?? []
        let generated = metadata.automaticCaptions?.codes ?? []
        return supplied.union(generated).sorted().map { language in
            SubtitleTrack(language: language, automatic: !supplied.contains(language))
        }
    }

    static func arguments(for tracks: [SubtitleTrack]) -> [String] {
        guard !tracks.isEmpty else { return [] }
        var arguments: [String] = []
        if tracks.contains(where: { !$0.automatic }) { arguments.append("--write-subs") }
        if tracks.contains(where: \.automatic) { arguments.append("--write-auto-subs") }
        // The default subtitle template follows the video's -o, including Keep Both.
        arguments += ["--sub-langs", tracks.map(\.language).joined(separator: ",")]
        arguments += ["--sub-format", "vtt/srt/best", "--abort-on-error"]
        // A failed caption should stop before the video starts. These markers
        // distinguish exhausted subtitle retries from a media transfer failure.
        arguments += ["--print", "video:@SUBTITLES", "--print", "before_dl:@MEDIA"]
        return arguments
    }
}

/// Read only keys with at least one rendition. URLs, credentials and the
/// potentially large caption payloads never enter the download history.
nonisolated struct SubtitleLanguages: Decodable, Sendable {
    let codes: Set<String>

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Language.self)
        codes = Set(container.allKeys.compactMap { key -> String? in
            let code = key.stringValue
            guard !["all", "live_chat", "comments"].contains(code.lowercased()),
                  code.wholeMatch(of: /[A-Za-z][A-Za-z0-9_-]{0,63}/) != nil,
                  let formats = try? container.nestedUnkeyedContainer(forKey: key), !formats.isAtEnd
            else { return nil }
            return code
        })
    }

    private struct Language: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue _: Int) { nil }
    }
}
