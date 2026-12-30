import Foundation

/// Audio only used to follow the video compatibility setting.
nonisolated enum AudioFormat: String, CaseIterable, Codable, Identifiable, Sendable {
    case m4a, mp3, original

    var id: String { rawValue }

    var label: String {
        switch self {
        case .m4a: "M4A (AAC)"
        case .mp3: "MP3"
        case .original: "Original audio"
        }
    }

    static func legacyDefault(for videoFormat: FormatPreference) -> Self {
        videoFormat == .compatible ? .m4a : .original
    }
}

nonisolated enum AudioBitrate: Int, CaseIterable, Codable, Identifiable, Sendable {
    case automatic = 0, kbps128 = 128, kbps192 = 192, kbps256 = 256, kbps320 = 320

    var id: Int { rawValue }
    var label: String { self == .automatic ? "Automatic" : "\(rawValue) kbps" }
}

nonisolated struct AudioOutput: Codable, Hashable, Sendable {
    static let copyOriginal = "ExtractAudio+ffmpeg_o:-c:a copy"
    var format: AudioFormat
    var bitrate: AudioBitrate

    /// Prefer a native AAC stream for M4A. A combined stream can supply the
    /// audio when the site has no separate audio track.
    var selection: [String] {
        ["-f", format == .m4a ? "ba[acodec^=mp4a]/ba/b" : "ba/b"]
    }

    /// These postprocessors only run on the downloaded file. yt-dlp copies a
    /// matching codec and applies the bitrate only when it needs to encode.
    func outputArguments(sourceExtension: String?, thumbnail: String? = nil) -> [String] {
        var arguments = ["-x"]
        if format == .original {
            // For unknown codecs yt-dlp defaults to MP3. Limit extraction to
            // stream copy so an unsupported track never gets re-encoded.
            arguments += ["--postprocessor-args", Self.copyOriginal]
            // yt-dlp keeps these files as-is. Its cover processor would reject them.
            if let sourceExtension, ["wav", "aiff", "aif", "alac", "wma"].contains(sourceExtension.lowercased()) {
                return arguments
            }
        } else {
            arguments += ["--audio-format", format.rawValue]
            if bitrate != .automatic {
                arguments += ["--audio-quality", "\(bitrate.rawValue)K"]
            }
        }
        // Other image codecs can fail the whole download during artwork conversion.
        if let thumbnail, let url = URL(string: thumbnail),
           ["jpg", "jpeg", "png", "webp"].contains(url.pathExtension.lowercased())
        {
            arguments.append("--embed-thumbnail")
        }
        return arguments + ["--embed-chapters"]
    }
}
