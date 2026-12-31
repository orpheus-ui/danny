import Foundation

extension DownloadManager {
    /// Only video runs have a subtitle prompt. Asking releases the queue slot
    /// before the existing-file check, which can replace a previous download.
    func videoExtras(for id: UUID, choice: QualityChoice, metadata: VideoMetadata) -> [String]? {
        guard case .video = choice else { return [] }
        guard let item = items.first(where: { $0.id == id }) else { return nil }
        guard item.clip == nil else { return [] }
        let chapters = settings.embedVideoChapters ? ["--embed-chapters"] : []
        guard settings.askForSubtitles || item.subtitleSelection != nil else { return chapters }
        let tracks = SubtitleTrack.available(in: metadata)
        if let selection = item.subtitleSelection {
            // A track can disappear when the URL is probed again. Never substitute
            // another language or a generated track without a choice.
            let selected = Set(selection)
            return chapters + SubtitleTrack.arguments(for: tracks.filter(selected.contains))
        }
        guard !tracks.isEmpty else { return chapters }
        updateItem(id) {
            $0.status = .choosing
            $0.quality = choice
            $0.qualityOptions = nil
            $0.choiceDeadline = nil
            $0.subtitleOptions = tracks
        }
        saveSoon()
        return nil
    }

    func chooseSubtitles(id: UUID, tracks: Set<SubtitleTrack>) {
        guard let item = items.first(where: { $0.id == id }), item.status == .choosing,
              let offered = item.subtitleOptions else { return }
        updateItem(id) {
            $0.subtitleSelection = offered.filter(tracks.contains)
            $0.subtitleOptions = nil
            $0.status = .queued
        }
        saveSoon()
        pump()
    }
}

extension DownloadItem {
    mutating func rememberSubtitleTemplate() {
        guard let run, subtitleSelection?.isEmpty == false, run.output.contains("--sub-langs"),
              let index = run.output.lastIndex(of: "-o"), run.output.indices.contains(index + 1)
        else {
            subtitleRetryTemplate = nil
            return
        }
        subtitleRetryTemplate = run.output[index + 1]
    }
}

extension DownloadRun {
    /// Subtitle flags are the last block in video output. Rebuild that block
    /// from the current probe while preserving the saved template and codecs.
    mutating func revalidateSubtitles(_ selection: [SubtitleTrack], in metadata: VideoMetadata) {
        guard let start = output.firstIndex(where: { $0 == "--write-subs" || $0 == "--write-auto-subs" })
        else { return }
        let selected = Set(selection)
        let tracks = SubtitleTrack.available(in: metadata).filter(selected.contains)
        output.removeSubrange(start...)
        if !output.contains("--no-overwrites") { output.append("--no-overwrites") }
        output += SubtitleTrack.arguments(for: tracks)
    }
}
