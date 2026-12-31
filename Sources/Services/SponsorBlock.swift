import Foundation

@MainActor
extension SponsorBlockMode {
    /// Consent is read at launch, including resumes. Never persist lookup flags in a run.
    func arguments(for item: DownloadItem) -> [String] {
        guard self != .off, item.clip == nil, let run = item.run, !run.extractsAudio,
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
    /// Some yt-dlp builds catch malformed API responses without printing a traceback.
    private static let malformed = [
        "ERROR: 'videoID'", "ERROR: 'segments'", "ERROR: 'segment'", "ERROR: 'category'",
        "ERROR: 'videoDuration'", "ERROR: 'actionType'", "ERROR: 'description'",
        "ERROR: Expecting value:", "ERROR: Expecting property name enclosed in double quotes",
        "ERROR: Expecting ',' delimiter", "ERROR: Expecting ':' delimiter",
        "ERROR: Unterminated string starting at:", "ERROR: Extra data: line ",
    ]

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
                || (!failed && Self.malformed.contains(where: { line.hasPrefix($0) }))
            {
                failed = true
                return true
            } else if line.hasPrefix("ERROR:") {
                otherError = true
                lookingUp = false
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

nonisolated struct SponsorPlan: Sendable {
    let arguments: [String]
    let conflict: URL?
}

extension DownloadItem {
    /// Recheck the destination immediately before postprocessing. A completed file
    /// can appear after the initial check, especially while a card is paused.
    func sponsorPlan(_ mode: SponsorBlockMode) async -> SponsorPlan {
        let options = mode.arguments(for: self)
        guard !options.isEmpty, let run, let videoID,
              let index = run.output.lastIndex(of: "-o"), let template = run.output.dropFirst(index + 1).first,
              let marker = template.range(of: "[%(id)s]", options: .backwards)
        else { return SponsorPlan(arguments: [], conflict: nil) }
        let suffix = String(template[marker.upperBound...].dropLast(".%(ext)s".count))
        let matches = await ExistingFiles.sponsorFiles(id: videoID, suffix: suffix, in: run.directory)
        if let video = matches.video {
            return SponsorPlan(arguments: [], conflict: video)
        }
        let arguments = matches.hasCaption ? SponsorBlockMode.chapters.arguments(for: self) : options
        return SponsorPlan(arguments: arguments, conflict: nil)
    }
}

extension DownloadManager {
    func sponsorArguments(for id: UUID) async throws -> [String]? {
        guard let item = items.first(where: { $0.id == id }) else { return nil }
        let mode = settings.sponsorBlockMode
        let plan = await item.sponsorPlan(mode)
        try Task.checkCancellation()
        guard let current = items.first(where: { $0.id == id }), current.run == item.run else { return nil }
        if let conflict = plan.conflict {
            updateItem(id) { $0.existingFile = ExistingFile(path: conflict.path) }
            return nil
        }
        return settings.sponsorBlockMode == mode ? plan.arguments : []
    }
}
