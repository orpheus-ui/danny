import Foundation

nonisolated extension ClipRange {
    static let unsupported = "This source can’t provide that clip. Try a seekable video or download the full file."

    var fileSuffix: String { " clip-\(startMilliseconds)-\(endMilliseconds)" }

    /// FFmpeg's section downloader ignores yt-dlp's byte cap and SOCKS proxies.
    /// Reject both before resolving existing files and again at process launch.
    static func checkTransport(_ options: [String]) throws {
        guard options.contains("--download-sections") else { return }
        if options.contains("--limit-rate") {
            throw YTDLPError(message: "Clips can’t enforce a speed cap. They require Full Speed in Network settings.")
        }
        if let index = options.lastIndex(of: "--proxy"),
           options.dropFirst(index + 1).first?.lowercased().hasPrefix("socks") == true
        {
            throw YTDLPError(message: "Clips can’t use the current SOCKS proxy. Choose the full download instead.")
        }
    }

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
        let direct = "[protocol~='^https?$'][ext~='^(mp4|m4a)$']"
        var result = arguments
        guard let index = result.lastIndex(of: "-f"), result.indices.contains(index + 1) else {
            return result + ["-f", "(bv*+ba/b/ba)" + direct]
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
            "--downloader-args", "ffmpeg_o:-xerror -abort_on empty_output+empty_output_stream -map_chapters -1",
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
            guard format.transport == "https" || format.transport == "http",
                  format.fileExtension == "mp4" || format.fileExtension == "m4a" else { return nil }
            var option = format
            option.filesize = nil
            option.filesizeApprox = nil
            return option
        }
    }
}

extension DownloadManager {
    /// Inspect only the selected streams. Signed media links stay in memory for this probe.
    func validateClipStreams(_ metadata: VideoMetadata) async throws {
        let streams = metadata.requestedFormats?.map(\.mediaURL) ?? [metadata.mediaURL]
        guard !streams.isEmpty, streams.count <= 2 else { throw YTDLPError(message: ClipRange.unsupported) }
        for link in streams {
            guard let link, let url = URL(string: link), let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https", url.host() != nil, url.user == nil, url.password == nil
            else { throw YTDLPError(message: ClipRange.unsupported) }
            try await checkClipIndex(url)
            try Task.checkCancellation()
        }
    }
}
