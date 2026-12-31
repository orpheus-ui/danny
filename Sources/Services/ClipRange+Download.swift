import Foundation

nonisolated extension ClipRange {
    static let unsupported = "This source can’t provide that clip. Try a seekable video or download the full file."

    var fileSuffix: String { " clip-\(startMilliseconds)-\(endMilliseconds)" }

    func validate(_ metadata: VideoMetadata, hasFFmpeg: Bool) throws {
        guard hasFFmpeg else { throw YTDLPError(message: "Downloading a clip requires FFmpeg.") }
        guard metadata.collection == nil else {
            throw YTDLPError(
                message: "Clips need a single video link. Open a video in this collection and use its URL.",
            )
        }
        guard metadata.isLive != true, let duration = metadata.duration, duration.isFinite, duration > 0 else {
            throw YTDLPError(message: "Clips need a video with a known duration. Live streams aren’t supported.")
        }
        guard Double(endMilliseconds) / 1000 <= duration else {
            let length = duration.formatted(.number.precision(.fractionLength(0 ... 3)))
            throw YTDLPError(message: "The clip ends after the video. Choose an end at or before \(length) seconds.")
        }
    }

    /// Limit the input to direct HTTP streams before applying the format preference.
    /// Live manifests and fragmented protocols can otherwise fall back to a full transfer.
    func selection(_ arguments: [String]) -> [String] {
        let direct = "[protocol~='^https?$']"
        var result = arguments
        guard let index = result.lastIndex(of: "-f"), result.indices.contains(index + 1) else {
            return result + ["-f", "(bv*+ba/b)" + direct]
        }
        let selector = result[index + 1]
        if !selector.hasSuffix(direct) { result[index + 1] = "(\(selector))" + direct }
        return result
    }

    /// Require seeking, and fail if FFmpeg receives an empty stream or cannot seek.
    var arguments: [String] {
        [
            "--download-sections", section,
            "--downloader-args", "ffmpeg_i:-seekable 1",
            "--downloader-args", "ffmpeg_o:-xerror -abort_on empty_output+empty_output_stream",
        ]
    }

    func failureMessage(_ message: String) -> String {
        let lower = message.lowercased()
        if lower.contains("requested format is not available") || lower.contains("ffmpeg exited")
            || lower.contains("unable to download video data: invalid data found")
        {
            return Self.unsupported
        }
        return message
    }
}

extension DownloadItem {
    var outputID: String? { videoID.map { $0 + (clip?.fileSuffix ?? "") } }
}

nonisolated extension VideoMetadata {
    /// Only direct streams are eligible, and a source size describes the entire video.
    mutating func restrictToClipFormats() {
        filesizeApprox = nil
        formats = formats?.compactMap { format in
            guard format.transport == "https" || format.transport == "http" else { return nil }
            var option = format
            option.filesize = nil
            option.filesizeApprox = nil
            return option
        }
    }
}
