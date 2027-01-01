import Foundation

// MARK: - Engine

/// What Danny asks yt-dlp before a download: the link's details, and the tools' versions.
extension DownloadManager {
    /// The engine updater can restore a missing yt-dlp without a separate install.
    func engineIsInstalled(for itemID: UUID) -> Bool {
        if binaries.hasYTDLP { return true }
        fail(
            itemID: itemID,
            message: "yt-dlp not found. Open Settings → Engine & Updates and click Check Now to install it.",
        )
        return false
    }

    struct EngineStatusID: Equatable {
        let check: YTDLPUpdater.Check?
        let checking: Bool
        let blocked: Bool
    }

    /// A cancelled quit can reopen the queue without publishing a check.
    var engineStatusID: EngineStatusID {
        EngineStatusID(check: engineCheck, checking: isCheckingEngine, blocked: activity.installingUpdate)
    }

    /// Reuse the launch or manual check only while it describes the same binary.
    func toolVersions() async -> String? {
        let request = engineStatusID
        guard !request.blocked, !Task.isCancelled else { return nil }
        let ytdlpText: String
        if !binaries.hasYTDLP {
            ytdlpText = "not found"
        } else if let engineCheck, let identity = engineCheck.identity,
                  identity == YTDLPUpdater.BinaryIdentity(binaries.ytdlp)
        {
            ytdlpText = engineCheck.installedVersion ?? "unavailable"
        } else if isCheckingEngine {
            return "Checking…"
        } else {
            let version = await activity.checkVersion(client: client, binaries: binaries)
            guard !Task.isCancelled, request == engineStatusID else { return nil }
            ytdlpText = version ?? "unavailable"
        }
        let ffmpegInstalled = binaries.ffmpegDirectory != nil
        return "yt-dlp \(ytdlpText) · ffmpeg \(ffmpegInstalled ? "found" : "missing")"
    }

    /// Probes signed out first where the site prefers it, and again signed in when the
    /// link asks for it. `cookies` ends as the set the download uses.
    func probe(
        itemID: UUID,
        url: URL,
        signedIn cookies: inout [String],
        preset: QualityPreset,
    ) async throws -> VideoMetadata? {
        let signedIn = cookies
        cookies = Self.firstTryCookies(for: url, signedIn: signedIn)
        do {
            return try await probe(itemID: itemID, url: url, cookies: cookies, preset: preset)
        } catch let error as YTDLPError where cookies != signedIn && DownloadItem.asksForSignIn(error.message) {
            cookies = signedIn
            return try await probe(itemID: itemID, url: url, cookies: cookies, preset: preset)
        }
    }

    /// Reads the link's details and puts them on the card. With the quality known,
    /// the probe lists the very files the download fetches. Nil when the card was
    /// cancelled or removed meanwhile.
    func probe(itemID: UUID, url: URL, cookies: [String], preset: QualityPreset) async throws -> VideoMetadata? {
        let item = items.first(where: { $0.id == itemID })
        let choice = item?.quality ?? preset.quality.choice
        let presetArguments = item?.run?.format ?? choice.map { preset.arguments(for: $0) } ?? []
        // Some sites only enumerate captions on request. Simulation keeps this
        // metadata lookup from writing a sidecar before a language is chosen.
        let wantsCaptions = item?.subtitleSelection
            .map { !$0.isEmpty } ?? (settings.askForSubtitles && item?.run == nil)
        let discovery = choice != .audio && wantsCaptions && item?.clip == nil
            ? ["--simulate", "--write-subs", "--write-auto-subs"] : []
        let selection = item?.clip?.selection(presetArguments) ?? presetArguments
        let options = selection + discovery + (item?.playlistArguments ?? [])
        let arguments = await youTubeTokens.arguments(cookies + options, for: url)
        var metadata = try await client.probe(url: url, binaries: binaries, extraArguments: arguments)
        guard !Task.isCancelled, items.contains(where: { $0.id == itemID && $0.status == .resolving })
        else { return nil }
        try item?.clip?.validate(metadata, hasFFmpeg: binaries.ffmpegDirectory != nil)
        if let clip = item?.clip {
            let options = clip.arguments + SystemProxy.current() + YTDLPClient.limitRateArguments(settings.speedLimit)
            try ClipRange.checkTransport(options)
            if let previous = item?.videoID, previous != metadata.id {
                throw YTDLPError(message: "This link now points to a different video. Add a new clip.")
            }
            metadata.restrictToClipFormats()
        }
        if let listing = metadata.collection {
            try offerCollection(listing, for: itemID)
            return nil
        }
        if item?.playlistIndex != nil, item?.collectionEntryID != metadata.id {
            throw YTDLPError(message: "This collection changed. Add its link again and choose the video.")
        }
        // One change to the list, not one per field.
        updateItem(itemID) {
            $0.title = metadata.title.isEmpty ? $0.title : metadata.title
            $0.videoID = metadata.id
            $0.resolution = metadata.resolutionLabel
            $0.totalBytes = $0.clip == nil ? metadata.filesizeApprox : nil
            $0.thumbnailURL = metadata.thumbnail.flatMap(URL.init(string:))
        }
        saveSoon()
        return metadata
    }
}
