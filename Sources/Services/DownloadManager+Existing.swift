import AppKit
import Foundation

// MARK: - Already downloaded

extension DownloadManager {
    /// Before a download: extra arguments for where the file goes and what it is called,
    /// or nil when the card now asks what to do with the file already there.
    func existingFileCheck(
        for itemID: UUID, videoID: String, choice: QualityChoice, in directory: URL, subtitles: Bool = false,
    ) async throws -> [String]? {
        guard !Task.isCancelled, let item = items.first(where: { $0.id == itemID }) else { return nil }
        let audio = choice == .audio
        func output(keepBoth: Bool = false, replacing suffixToReuse: String? = nil) async throws -> [String] {
            var suffix = suffixToReuse ?? ""
            // Only a confirmed replacement may refresh an existing caption.
            // Retry reuses the sidecars of its previous attempt.
            let template = settings.filenameTemplate
            let base = directory.appendingPathComponent(template.ytdlp).path
            let retry = item.subtitleRetryTemplate.flatMap { $0.hasPrefix(base) ? $0 : nil }
            let protectSubtitles = subtitles && (suffixToReuse == nil || retry != nil)
            if suffix.isEmpty, audio || keepBoth || protectSubtitles {
                let languages = protectSubtitles ? item.subtitleSelection?.map(\.language) ?? [] : []
                suffix = await ExistingFiles.availableSuffix(
                    id: videoID, in: directory, keepBoth: keepBoth, subtitleLanguages: languages, retryTemplate: retry,
                )
            }
            try Task.checkCancellation()
            let destination = audio ? AudioWorkspace(in: directory, id: itemID).folder : directory
            var arguments = YTDLPClient.outputArguments(
                in: destination,
                template: template,
                suffix: suffix, clip: item.clip,
            )
            if protectSubtitles || (audio && (item.existingFilePolicy ?? settings.existingFiles) == .keepBoth) {
                arguments.append("--no-overwrites")
            }
            return arguments
        }
        let existing: URL
        if item.existingFilePolicy == .replace {
            // A card's Replace authorizes only the file shown, and only once.
            updateItem(itemID) {
                $0.existingFilePolicy = nil
                $0.existingFile = nil
            }
            guard let path = item.existingFile?.path, path.hasPrefix("/") else { throw Self.changedFile }
            existing = URL(fileURLWithPath: path)
        } else if let match = existingFile(id: videoID, audio: audio, url: item.sourceURL) {
            existing = match
        } else {
            return try await output()
        }
        switch item.existingFilePolicy ?? settings.existingFiles {
        case .replace:
            guard let suffix = try await replaceExisting(existing, for: item, videoID: videoID, audio: audio)
            else { return nil }
            return try await output(replacing: suffix)
        case .keepBoth:
            return try await output(keepBoth: true)
        case .ask:
            await askAboutExisting(itemID, file: existing)
            return nil
        }
    }

    private static var changedFile: YTDLPError {
        YTDLPError(message: "The selected file changed or moved. Retry to check the destination again.")
    }

    private func replaceExisting(
        _ file: URL, for item: DownloadItem, videoID: String, audio: Bool,
    ) async throws -> String? {
        // Automatic replacement still needs the history to confirm the site.
        if item.existingFilePolicy == nil, await !downloadedFromSameSite(file, as: item) {
            await askAboutExisting(item.id, file: file)
            return nil
        }
        guard !Task.isCancelled, let current = items.first(where: { $0.id == item.id }),
              current.status == .queued || current.status == .resolving else { return nil }
        // Validate after the history check and immediately before moving the file.
        let root = outputDirectory.resolvingSymlinksInPath()
        let parent = file.deletingLastPathComponent().resolvingSymlinksInPath()
        let kinds = audio ? ExistingFiles.audioExtensions : ExistingFiles.videoExtensions
        let stem = file.deletingPathExtension().lastPathComponent
        guard current.outputID == videoID,
              parent.path == root.path || parent.deletingLastPathComponent().path == root.path,
              directories(for: current.sourceURL).contains(where: { $0.resolvingSymlinksInPath().path == parent.path }),
              let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              kinds.contains(file.pathExtension.lowercased()),
              let marker = stem.range(of: "[\(ExistingFiles.filenameID(videoID))]", options: .backwards)
        else { throw Self.changedFile }
        let suffix = String(stem[marker.upperBound...])
        guard suffix.isEmpty || suffix.wholeMatch(of: #/ \([0-9]+\)/#) != nil else { throw Self.changedFile }
        do {
            try moveToTrash(file)
        } catch {
            throw YTDLPError(message: "Danny couldn't move the old file to the Trash.")
        }
        return suffix
    }

    var outputDirectory: URL { settings.downloadDirectory }

    /// Where a link's file goes: the chosen folder, or the site's folder inside it.
    func downloadDirectory(for url: URL) -> URL {
        SiteFolder.directory(for: url, in: outputDirectory, perSite: settings.folderPerSite)
    }

    /// Where files of this link's video may be, the one a download goes to first: then the
    /// chosen folder, the link's site folder (whether or not the setting is on now, so
    /// switching it loses nothing) and the Danny folder earlier builds made inside the chosen one.
    func directories(for url: URL) -> [URL] {
        let candidates = [
            downloadDirectory(for: url),
            outputDirectory,
            SiteFolder.directory(for: url, in: outputDirectory, perSite: true),
            outputDirectory.appendingPathComponent("Danny", isDirectory: true),
        ]
        var folders: [URL] = []
        for candidate in candidates where !folders.contains(candidate) {
            folders.append(candidate)
        }
        return folders
    }

    /// The file already downloaded for this video, in any of those folders.
    func existingFile(id: String, audio: Bool, url: URL) -> URL? {
        directories(for: url).lazy.compactMap { ExistingFiles.find(id: id, audio: audio, in: $0) }.first
    }

    /// Whether a card from the same site last wrote this file. The newest card on a file is
    /// the one that last wrote it: a replacement from another site takes the file over.
    func downloadedFromSameSite(_ file: URL, as item: DownloadItem) async -> Bool {
        let cards = items.sorted { $0.addedAt > $1.addedAt }
            .compactMap { card in card.filePath.map { (path: $0, host: card.host) } }
        return await ExistingFiles.owner(of: file, newestFirst: cards) == item.host
    }

    /// Puts the card in `.existing`, showing the file found. Like a quality pick, the
    /// run ends here; the user's answer queues the card again.
    func askAboutExisting(_ itemID: UUID, file: URL) async {
        let resolution = await ExistingFiles.resolution(of: file)
        // A cancel during the lookup leaves the card queued, which still counts as active.
        guard !Task.isCancelled, items.contains(where: { $0.id == itemID && $0.status.isActive }) else { return }
        updateItem(itemID) {
            $0.status = .existing
            $0.existingFile = ExistingFile(path: file.path, resolution: resolution)
            $0.fractionCompleted = nil
            $0.speedBytesPerSecond = nil
        }
        saveSoon()
    }

    /// Answers the card's question: download again, replacing the file or beside it.
    func resolveExisting(id: UUID, with policy: ExistingFilePolicy) {
        guard policy != .ask, items.contains(where: { $0.id == id && $0.status == .existing }) else { return }
        updateItem(id) {
            $0.existingFilePolicy = policy
            if policy != .replace { $0.existingFile = nil }
            $0.run = nil
            $0.status = .queued
        }
        saveSoon()
        pump()
    }

    /// Ends a run: the card shows the file made, or asks about the one yt-dlp found
    /// already there, which the check before the download didn't predict.
    func finish(itemID: UUID, path: String?) async {
        guard let item = items.first(where: { $0.id == itemID }) else { return }
        if let skipped = item.existingFile {
            await askAboutExisting(itemID, file: URL(fileURLWithPath: skipped.path))
            return
        }
        // A match filter can skip a reordered clip and still exit successfully.
        if item.clip != nil, path == nil {
            fail(itemID: itemID, message: ClipRange.unsupported)
            return
        }
        if item.playlistIndex != nil, path == nil {
            fail(itemID: itemID, message: "This collection changed. Add its link again and choose the video.")
            return
        }
        updateItem(itemID) {
            $0.status = .finished
            $0.fractionCompleted = 1
            $0.speedBytesPerSecond = nil
            $0.filePath = path
            $0.run = nil
        }
        saveSoon()
    }

    /// Deletes what an unfinished download left: `.part` files and merge parts. The
    /// card's run is stopped first; yt-dlp gets a moment to exit before its files go,
    /// also when a Pause just stopped it and no run is left to wait for.
    func removePartials(of item: DownloadItem, after run: Task<Void, Never>?) {
        guard let videoID = item.outputID else { return }
        // The run's own folder too: the settings may have moved on since it started.
        let folders = (item.run.map { [$0.directory] } ?? []) + directories(for: item.sourceURL)
        activity.track { [self] in
            await run?.value
            try? await Task.sleep(for: .seconds(1))
            // A paused clip starts from its selected time again. Its old FFmpeg output cannot resume.
            let active = items.filter {
                let stopped = $0.status == .paused || (activity.quitting && $0.status == .queued)
                return $0.status.isActive && !($0.clip != nil && stopped)
            }
            if let run = item.run, run.extractsAudio {
                guard !active.contains(where: { $0.id == item.id }) else { return }
                let shared = active.contains { $0.outputID == videoID }
                await run.removeAudioPartials(for: LegacyAudioSource(item), shared: shared)
                return
            }
            // Another card for the same video (another link to it) may be using them.
            guard !active.contains(where: { $0.outputID == videoID }) else { return }
            for file in folders.flatMap({ ExistingFiles.partials(id: videoID, in: $0) }) {
                // Direct clips use a single FFmpeg writer, never intermediate merge tracks.
                if item.clip != nil, !file.pathExtension.lowercased().hasPrefix("part") { continue }
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    /// Keeps the file already there: the card ends on it.
    func keepExisting(id: UUID) {
        guard let existing = items.first(where: { $0.id == id && $0.status == .existing })?.existingFile
        else { return }
        updateItem(id) {
            $0.status = .finished
            $0.filePath = existing.path
            $0.resolution = existing.resolution ?? $0.resolution
            $0.fractionCompleted = 1
            $0.existingFile = nil
            $0.run = nil
        }
        saveSoon()
    }
}
