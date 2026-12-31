@MainActor
extension SponsorBlockMode {
    /// Consent is read at launch, including resumes. Never persist lookup flags in a run.
    func arguments(for item: DownloadItem) -> [String] {
        guard self != .off, let run = item.run, !run.extractsAudio,
              let host = item.sourceURL.host()?.lowercased(),
              host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "youtu.be",
              let id = YouTubeTokens.videoID(in: item.sourceURL), item.videoID == id else { return [] }
        // Cutting the video cannot reliably retime subtitle files beside it.
        if self == .skip, item.subtitleSelection?.isEmpty != false, !run.output.contains("--sub-langs") {
            return ["--sponsorblock-remove", "sponsor"]
        }
        let chapters = run.output.contains("--embed-chapters") ? [] : ["--embed-chapters"]
        return ["--sponsorblock-mark", "sponsor"] + chapters
    }
}

nonisolated struct SponsorBlockAttempt {
    private var lookingUp = false
    private var failed = false
    private var otherError = false
    private(set) var receivedMedia = false

    mutating func consumeLookupError(_ line: String) -> Bool {
        switch line {
        case "@PP|SponsorBlock|started": lookingUp = true
        case "@PP|SponsorBlock|finished": lookingUp = false
        default:
            if lookingUp, line.hasPrefix("ERROR: Preprocessing: Unable to communicate with SponsorBlock API")
                || line.contains("yt_dlp/postprocessor/sponsorblock.py")
                || (!failed && (line.hasPrefix("ERROR: Expecting value:") || line.hasPrefix("ERROR: 'videoID'")
                        || line.hasPrefix("ERROR: 'segment'") || line.hasPrefix("ERROR: 'category'")))
            {
                failed = true
                return true
            } else if line.hasPrefix("ERROR:") {
                otherError = true
            } else if failed, !receivedMedia, YTDLPClient.parseProgressLine(line) != nil {
                receivedMedia = true
            }
        }
        return false
    }

    /// A lookup error can leave a complete file without an after_move event.
    /// Let yt-dlp finish it once, preserving the file and the original output options.
    func retryArguments(for arguments: [String]) -> [String]? {
        guard failed, !otherError,
              let start = arguments.lastIndex(where: { $0 == "--sponsorblock-mark" || $0 == "--sponsorblock-remove" }),
              arguments.dropFirst(start + 1).first == "sponsor" else { return nil }
        var retry = arguments
        let end = start + 2
        let addedChapters = arguments.dropFirst(end).first == "--embed-chapters"
        retry.removeSubrange(start ..< (addedChapters ? end + 1 : end))
        if !retry.contains("--no-overwrites") { retry.append("--no-overwrites") }
        return retry
    }
}

extension DownloadItem {
    /// Recheck the destination immediately before postprocessing. A completed file
    /// can appear after the initial check, especially while a card is paused.
    mutating func sponsorArguments(_ mode: SponsorBlockMode) -> [String]? {
        let options = mode.arguments(for: self)
        guard !options.isEmpty, let run, let videoID,
              let index = run.output.lastIndex(of: "-o"), let template = run.output.dropFirst(index + 1).first,
              let marker = template.range(of: "[%(id)s]", options: .backwards) else { return [] }
        let suffix = String(template[marker.upperBound...].dropLast(".%(ext)s".count))
        let matches = ExistingFiles.sponsorFiles(id: videoID, suffix: suffix, in: run.directory)
        if let video = matches.video {
            existingFile = ExistingFile(path: video.path)
            return nil
        }
        return matches.hasCaption ? SponsorBlockMode.chapters.arguments(for: self) : options
    }
}
