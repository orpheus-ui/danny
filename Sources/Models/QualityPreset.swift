import Foundation

/// Values, rather than a reference to a saved name. Editing or deleting a preset
/// never changes the choice attached to a queued or paused download.
struct QualityPreset: Codable, Hashable {
    var quality: QualityPreference
    var format: FormatPreference
    var codec: VideoCodec
    var container: VideoContainer
    var audio: AudioOutput

    func arguments(for choice: QualityChoice) -> [String] {
        QualitySelection.arguments(
            for: choice, format: format, audio: audio, codec: codec, container: container,
        )
    }

    /// Remux compatible single files. Separate streams already use the merge
    /// preference, which allows MKV when the codecs need it.
    func videoOutputArguments(for metadata: VideoMetadata) -> [String] {
        guard container == .mp4,
              metadata.requestedFormats?.isEmpty != false,
              let ext = metadata.fileExtension?.lowercased(), ext != "mp4",
              VideoCodec.h264.matches(metadata.vcodec) || VideoCodec.hevc.matches(metadata.vcodec),
              let audioCodec = metadata.acodec?.lowercased(),
              audioCodec == "aac" || audioCodec.hasPrefix("mp4a")
        else { return [] }
        return ["--remux-video", "mp4"]
    }
}

nonisolated enum VideoCodec: String, CaseIterable, Identifiable, Codable {
    case automatic, h264, hevc, vp9, av1

    var id: String { rawValue }

    var label: String {
        switch self {
        case .automatic: "Automatic"
        case .h264: "H.264"
        case .hevc: "HEVC"
        case .vp9: "VP9"
        case .av1: "AV1"
        }
    }

    /// The probe's codec IDs differ by extractor. Use the same prefixes for
    /// the card options and yt-dlp's format selector.
    var prefixes: [String] {
        switch self {
        case .automatic: []
        case .h264: ["avc1", "h264"]
        case .hevc: ["hvc1", "hev1", "h265", "hevc"]
        case .vp9: ["vp9", "vp09"]
        case .av1: ["av01", "av1"]
        }
    }

    func matches(_ identifier: String?) -> Bool {
        guard let codec = identifier?.lowercased() else { return false }
        return prefixes.contains { codec.hasPrefix($0) }
    }
}

nonisolated enum VideoContainer: String, CaseIterable, Identifiable, Codable {
    case automatic, mp4, mkv

    var id: String { rawValue }

    var label: String {
        switch self {
        case .automatic: "Automatic"
        case .mp4: "Prefer MP4"
        case .mkv: "MKV"
        }
    }
}
