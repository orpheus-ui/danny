import Foundation

// MARK: - Pause and resume

extension DownloadManager {
    /// Stops the card's run where Retry can start it again, and deletes what it downloaded.
    func cancel(id: UUID) {
        collections[id] = nil
        let run = stopRun(id)
        guard let item = items.first(where: { $0.id == id }), item.status.isActive else { return }
        updateItem(id) {
            $0.qualityOptions = nil
            $0.subtitleOptions = nil
            $0.choiceDeadline = nil
            $0.existingFile = nil
        }
        fail(itemID: id, message: "Cancelled")
        removePartials(of: item, after: run)
    }

    /// Stops the card's yt-dlp and keeps its `.part` files: yt-dlp continues them on
    /// the next run, so the card keeps its progress.
    func pause(id: UUID) {
        hold(id)
        saveSoon()
        pump()
    }

    func resume(id: UUID) {
        release(id)
        saveSoon()
        pump()
    }

    func pauseAll() {
        for item in items where item.status.canPause {
            hold(item.id)
        }
        saveSoon()
    }

    func resumeAll() {
        for item in items where item.status == .paused {
            release(item.id)
        }
        saveSoon()
        pump()
    }

    /// The folder, name and format of this run. A resumed card keeps the ones its run
    /// started with: with new settings yt-dlp would start over and leave its `.part`
    /// files behind. Otherwise they come from the current settings, and nil means the
    /// card now waits for an answer.
    func destination(
        for itemID: UUID,
        url: URL,
        metadata: VideoMetadata,
        preset: QualityPreset,
    ) async throws -> DownloadRun? {
        let clip = items.first { $0.id == itemID }?.clip
        if let item = items.first(where: { $0.id == itemID }), var kept = item.run {
            if clip != nil { try await validateClipStreams(metadata) }
            if kept.extractsAudio {
                let shared = items.contains { $0.id != itemID && $0.videoID == item.videoID && $0.status.isActive }
                let source = LegacyAudioSource(item, metadata: metadata)
                try await kept.stageLegacyAudio(for: source, shared: shared)
                try Task.checkCancellation()
            } else if let selection = item.subtitleSelection {
                kept.revalidateSubtitles(selection, in: metadata)
            }
            if kept != item.run {
                updateItem(itemID) { $0.run = kept }
                saveSoon()
            }
            return kept
        }
        guard let choice = qualityChoice(for: itemID, metadata: metadata, preset: preset),
              let extras = videoExtras(for: itemID, choice: choice, metadata: metadata) else { return nil }
        if clip != nil { try await validateClipStreams(metadata) }
        let selection = preset.arguments(for: choice)
        let format = clip?.selection(selection) ?? selection
        let directory = downloadDirectory(for: url)
        guard var output = try await existingFileCheck(
            for: itemID, videoID: metadata.id + (clip?.fileSuffix ?? ""),
            choice: choice, in: directory, subtitles: extras.contains("--sub-langs"),
        ) else { return nil }
        if choice == .audio {
            output += preset.audio.outputArguments(
                sourceExtension: metadata.fileExtension, thumbnail: metadata.thumbnail,
            )
        } else {
            output += preset.videoOutputArguments(for: metadata) + extras
        }
        if clip != nil { output.removeAll { $0 == "--embed-chapters" } }
        let started = DownloadRun(directory: directory, format: format, output: output)
        updateItem(itemID) { $0.run = started }
        saveSoon()
        return started
    }

    private func hold(_ id: UUID) {
        guard items.contains(where: { $0.id == id && $0.status.canPause }) else { return }
        let run = stopRun(id)
        if let item = items.first(where: { $0.id == id }), item.clip != nil { removePartials(of: item, after: run) }
        updateItem(id) {
            if $0.clip != nil { $0.fractionCompleted = nil }
            $0.status = .paused
            $0.speedBytesPerSecond = nil
        }
    }

    private func release(_ id: UUID) {
        guard items.contains(where: { $0.id == id && $0.status == .paused }) else { return }
        updateItem(id) { $0.status = .queued }
    }

    /// The history as it comes back at launch: paused cards stay paused, and cards that
    /// were running when Danny quit are queued to start again.
    static func restored(_ items: [DownloadItem]) -> [DownloadItem] {
        items.map { item in
            var item = item
            item.run?.separateAudioArguments()
            guard item.status.isActive, item.status != .paused else { return item }
            item.status = .queued
            item.subtitleOptions = nil
            item.qualityOptions = nil
            item.choiceDeadline = nil
            item.fractionCompleted = nil
            item.speedBytesPerSecond = nil
            return item
        }
    }
}
