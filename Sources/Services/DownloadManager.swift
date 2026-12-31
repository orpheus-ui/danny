import AppKit
import Foundation
import Observation

@Observable
@MainActor
final class DownloadManager {
    private(set) var items: [DownloadItem] = [] {
        didSet {
            updatePauseAll()
            regroup()
        }
    }

    /// Running downloads' progress, by item (`LiveProgress`).
    private(set) var liveProgress: [UUID: LiveProgress] = [:]

    /// What Pause All and Resume All would change. Stored, so the menu and the bottom
    /// bar redraw when these flip, not on every progress line.
    private(set) var canPauseAll = false
    private(set) var canResumeAll = false
    var sortOrder: SortOrder = .newest { didSet { regroup() } }
    var filter = DownloadFilter() { didSet { regroup() } }
    /// The day the list groups against; the window sets it when the calendar day changes.
    var today = Date.now { didSet { regroup() } }
    /// The list as shown: active items, then Today, then Earlier, each in the sort order.
    /// Stored, so reading it neither filters nor sorts: `regroup` redoes it when the
    /// items, the filter, the sort order or the day change.
    private(set) var visibleGroups: [ItemGroup] = []
    /// The list in display order: the sections one after the other.
    private(set) var visibleItems: [DownloadItem] = []
    var pendingManualAdd = false
    var pendingFollowing = false
    let activity = DownloadActivity()
    let followingState = FollowingState()
    private(set) var following: [FollowedCollection] = []
    /// Shared by overlapping follows until the last one is removed.
    private(set) var automaticEpisodes: Set<String> = []
    var collections: [UUID: CollectionListing] = [:]
    private(set) var lastFailureMessage: String?
    /// The last yt-dlp update check, for Settings: nil until one has run.
    private(set) var engineCheck: YTDLPUpdater.Check?
    private(set) var isCheckingEngine = false

    let settings: AppSettings
    @ObservationIgnored var checkClipIndex: @Sendable (URL) async throws -> Void = { try await ClipIndex.validate($0) }
    /// Signed-in sites; a run passes the link's site cookies to yt-dlp when present.
    var sessions: (any CookieSource)?
    let youTubeTokens = YouTubeTokens()

    let client: any DownloadEngine
    private(set) var binaries: YTDLPClient.Binaries = .missing
    /// The runs in flight; the Mac stays awake while there are any.
    private var runningTasks: [UUID: Task<Void, Never>] = [:] {
        didSet { keepAwake.isHeld = !runningTasks.isEmpty }
    }

    private let keepAwake: any KeepAwake
    /// Whether the path is metered, for "Download only on Wi-Fi".
    let network: any NetworkPath
    private var fallbackAttempted: Set<UUID> = []
    var saveDebounce: Task<Void, Never>?
    /// `-sample-queue` (one card per state) or `-showcase-queue` (README shots), debug builds: in memory only.
    private(set) var isSampleQueue = false
    /// Nil for in-memory queues.
    let historyURL: URL?
    /// Replace's way to drop the old file; tests delete their own file instead.
    var moveToTrash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }

    var activeCount: Int { items.count { $0.status.isActive } }

    init(
        settings: AppSettings, client: any DownloadEngine = YTDLPClient(),
        binaries: YTDLPClient.Binaries? = nil, persists: Bool = true, keepAwake: any KeepAwake = SystemKeepAwake(),
        network: any NetworkPath = SystemNetworkPath(), historyURL: URL? = nil,
    ) {
        self.keepAwake = keepAwake
        self.network = network
        self.settings = settings
        self.client = client
        self.historyURL = persists ? (historyURL ?? PersistenceStore.historyURL()) : nil
        self.binaries = binaries ?? YTDLPClient.locateBinaries()
        #if DEBUG
            let arguments = ProcessInfo.processInfo.arguments
            if arguments.contains("-sample-queue") || arguments.contains("-showcase-queue") {
                items = arguments.contains("-showcase-queue") ? DownloadItem.showcase : DownloadItem.samples
                isSampleQueue = true
                updatePauseAll()
                regroup()
                return
            }
        #endif
        let history = self.historyURL.map(PersistenceStore.history(from:)) ?? QueueHistory()
        following = history.following
        automaticEpisodes = history.automatic
        items = Self.restored(history.items).sorted { $0.addedAt > $1.addedAt }
        // `didSet` doesn't run in an initializer.
        updatePauseAll()
        regroup()
        watchNetwork()
        pump()
    }

    func refreshBinaries() {
        binaries = YTDLPClient.locateBinaries()
    }

    func retry(id: UUID) {
        guard !activity.installingUpdate, let index = items.firstIndex(where: { $0.id == id }),
              !hasActiveDownload(matching: Self.downloadKey(for: items[index]))
        else { return }
        items[index].status = .queued
        items[index].fractionCompleted = nil
        items[index].downloadedBytes = nil
        items[index].speedBytesPerSecond = nil
        items[index].errorMessage = nil
        items[index].filePath = nil
        items[index].rememberSubtitleTemplate()
        items[index].run = nil
        saveSoon()
        pump()
    }

    /// Removes the card; an unfinished one takes its partial files with it.
    func remove(id: UUID) {
        guard !activity.installingUpdate else { return }
        collections[id] = nil
        let item = items.first { $0.id == id }
        let run = stopRun(id)
        items.removeAll { $0.id == id }
        saveSoon()
        if let item, item.status != .finished { removePartials(of: item, after: run) }
    }

    func clearFinished() {
        guard !activity.installingUpdate else { return }
        let failed = items.filter { $0.status == .failed }
        items.removeAll { !$0.status.isActive }
        saveSoon()
        for item in failed {
            removePartials(of: item, after: nil)
        }
    }

    func pump() {
        guard !activity.installingUpdate, !isSampleQueue, !waitsForWiFi else { return }
        // Running downloads only: queued cards and cards waiting for a pick don't
        // hold a slot.
        while runningTasks.count < max(1, settings.maxConcurrentDownloads),
              let next = items.last(where: { $0.status == .queued && runningTasks[$0.id] == nil })
        {
            start(item: next)
        }
    }

    private func start(item: DownloadItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index].status = .resolving
        items[index].errorMessage = nil
        if items[index].existingFilePolicy != .replace { items[index].existingFile = nil }
        runningTasks[item.id] = activity.track { [weak self] in
            await self?.run(itemID: item.id)
        }
    }

    private func run(itemID: UUID) async {
        defer {
            // A stopped run's entry is gone already, and a resumed run may hold it now.
            if !Task.isCancelled { runningTasks[itemID] = nil }
            pump()
        }

        guard let index = items.firstIndex(where: { $0.id == itemID }) else { return }
        let url = items[index].sourceURL
        // Keep the same settings through the probe, sign-in retries and the download.
        let preset = items[index].qualityOverride ?? settings.qualityPreset
        let clip = items[index].clip

        guard engineIsInstalled(for: itemID) else { return }

        // The signed-in site's cookies, on disk only while this run lasts; refreshed
        // ones go back to the browser store afterwards.
        let cookieFile = await sessions?.cookieFile(for: url)
        defer {
            if let cookieFile {
                activity.track { [sessions] in
                    if let sessions { await sessions.finish(cookieFile, for: url) } else { cookieFile.remove() }
                }
            }
        }
        let signedIn = cookieFile?.arguments ?? []
        var cookies = signedIn

        do {
            guard let metadata = try await probe(itemID: itemID, url: url, signedIn: &cookies, preset: preset),
                  let started = try await destination(for: itemID, url: url, metadata: metadata, preset: preset)
            else { return }

            let path = try await download(
                itemID: itemID, url: url, arguments: cookies + started.format + started.output, signedIn: signedIn,
                planned: clip == nil ? metadata.plannedFiles : [:],
            )
            await finish(itemID: itemID, path: path)
        } catch is CancellationError {
            return
        } catch {
            if Task.isCancelled { return }
            let detail = clip?.failureMessage(error.localizedDescription) ?? error.localizedDescription
            fail(itemID: itemID, message: Self.hinted(detail, updates: settings.keepsEngineCurrent))
        }
    }

    /// Downloads, retrying once with other YouTube clients when the first try is refused,
    /// and with the session's `signedIn` cookies when a signed-out try asks for a sign-in.
    private func download(
        itemID: UUID, url: URL, arguments: [String], signedIn: [String], planned: [String: Int64],
    ) async throws -> String? {
        do {
            return try await downloadPhase(itemID: itemID, url: url, extraArguments: arguments, planned: planned)
        } catch let error as YTDLPError
            where !fallbackAttempted.contains(itemID)
            && Self.shouldRetry(after: error.message, tried: arguments, signedIn: signedIn)
        {
            fallbackAttempted.insert(itemID)
            return try await downloadPhase(
                itemID: itemID, url: url,
                extraArguments: Self.retryArguments(after: error.message, tried: arguments, signedIn: signedIn),
                planned: planned,
            )
        }
    }

    private func downloadPhase(
        itemID: UUID, url: URL, extraArguments: [String], planned: [String: Int64],
    ) async throws -> String? {
        // Thrown, not nil: a nil path would mark a stopped card finished.
        let arguments = await youTubeTokens.arguments(extraArguments, for: url)
        try Task.checkCancellation()
        guard let sponsor = try await sponsorArguments(for: itemID),
              let index = items.firstIndex(where: { $0.id == itemID }) else { return nil }
        items[index].status = .downloading
        var finalPath: String?
        var progress = DownloadProgress(planned: planned)
        let live = LiveProgress(.init(fraction: items[index].fractionCompleted, totalBytes: items[index].totalBytes))
        liveProgress[itemID] = live
        var throttle = Throttle<LiveProgress.Line>(interval: LiveProgress.interval)
        var latest = live.line
        // The last line reaches the item; a stopped run's was handed over by `stopRun`.
        defer {
            if liveProgress[itemID] === live {
                live.line = latest
                endLiveProgress(itemID)
            }
        }
        let selection = (items[index].clip?.arguments ?? []) + items[index].playlistDownloadArguments
        let directory = items[index].run?.directory ?? downloadDirectory(for: url)
        let options = arguments + selection + sponsor + YTDLPClient.limitRateArguments(settings.speedLimit)
        let events = client.downloadStream(url: url, into: directory, binaries: binaries, extraArguments: options)
        let worker = client.downloadWorker(for: url, in: directory, extraArguments: options)
        return try await activity.reading(worker) {
            for try await event in events {
                try Task.checkCancellation()
                guard let index = items.firstIndex(where: { $0.id == itemID }) else { return nil }
                switch event {
                case let .progress(downloaded, total, speed, file):
                    latest = LiveProgress.Line(
                        fraction: progress.update(file: file, downloaded: downloaded, total: total),
                        totalBytes: progress.totalBytes ?? latest.totalBytes, speed: speed,
                    )
                    if throttle.admit(latest, at: .now) {
                        let resized = live.line.totalBytes != latest.totalBytes
                        live.line = latest
                        // Sorted by size, the list follows the sizes as they become known.
                        if resized, sortOrder == .size { regroup() }
                    }
                case let .merging(active):
                    latest.speed = nil
                    live.line = latest
                    items[index].status = active ? .processing : .downloading
                case let .outputFile(path):
                    finalPath = path
                case let .alreadyDownloaded(path):
                    items[index].existingFile = ExistingFile(path: path)
                }
            }
            // A stopped run's stream just ends; it mustn't mark the card finished.
            try Task.checkCancellation()
            return finalPath
        }
    }

    /// Changes one item in place; how the manager's extensions in other files write.
    func updateItem(_ id: UUID, _ body: (inout DownloadItem) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        body(&items[index])
    }

    func fail(itemID: UUID, message: String) {
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { return }
        items[index].status = .failed
        items[index].errorMessage = message
        if SubtitleTrack.failedToFetch(message) { items[index].subtitleSelection = nil }
        items[index].speedBytesPerSecond = nil
        lastFailureMessage = message
        saveSoon()
    }
}

// MARK: - Run bookkeeping

/// In this file for the class's private state, outside its body for its length.
extension DownloadManager {
    /// Commit a change to the followed collections before any corresponding
    /// downloads start. A failed write leaves the old queue and baseline intact.
    @discardableResult
    func enqueue(
        _ additions: [DownloadItem], replacing id: UUID? = nil, following updated: [FollowedCollection]? = nil,
        automatic: Set<String>? = nil,
    ) -> Bool {
        guard !activity.installingUpdate else { return false }
        var queue = items
        if let id { queue.removeAll { $0.id == id } }
        queue.insert(contentsOf: additions.reversed(), at: 0)
        if let updated {
            let saved = updated.isEmpty ? [] : (automatic ?? automaticEpisodes)
            if !isSampleQueue, let historyURL,
               !PersistenceStore.save(queue, following: updated, automatic: saved, to: historyURL) { return false }
            saveDebounce?.cancel()
            following = updated
            automaticEpisodes = saved
        }
        if let id { collections[id] = nil }
        if id != nil || !additions.isEmpty {
            items = queue
            if updated == nil { saveSoon() }
            pump()
        }
        return true
    }

    /// Ends the card's run, if any, and returns it so its files can wait for it to exit.
    @discardableResult
    func stopRun(_ id: UUID) -> Task<Void, Never>? {
        let run = runningTasks.removeValue(forKey: id)
        run?.cancel()
        endLiveProgress(id)
        return run
    }

    /// Hands a run's last progress to its item, which keeps it from here on.
    private func endLiveProgress(_ id: UUID) {
        guard let line = liveProgress.removeValue(forKey: id)?.line else { return }
        updateItem(id) {
            $0.fractionCompleted = line.fraction
            $0.totalBytes = line.totalBytes
        }
    }

    private func regroup() {
        let matching = filter.isEmpty ? items : items.filter(filter.matches)
        let sorted = Self.sorted(matching, by: sortOrder) { withProgress($0).totalBytes }
        visibleGroups = Self.grouped(sorted, now: today)
        visibleItems = visibleGroups.flatMap(\.items)
    }

    private func updatePauseAll() {
        let pausable = items.contains { $0.status.canPause }
        let paused = items.contains { $0.status == .paused }
        if canPauseAll != pausable { canPauseAll = pausable }
        if canResumeAll != paused { canResumeAll = paused }
    }
}

// MARK: - Engine updates

extension DownloadManager {
    /// Fetches the latest yt-dlp: at launch when the setting allows, and whenever
    /// Settings' Check Now asks (`manual`). A new copy is used from the next download
    /// on; running ones keep theirs.
    func checkEngine(with updater: YTDLPUpdater = YTDLPUpdater(), manual: Bool = false) async {
        guard !activity.installingUpdate, manual || settings.keepsEngineCurrent, !isSampleQueue, !isCheckingEngine
        else { return }
        isCheckingEngine = true
        defer { isCheckingEngine = false }
        await activity.runEngineCheck { [self] in
            guard !Task.isCancelled else { return }
            var identity = YTDLPUpdater.BinaryIdentity(binaries.ytdlp)
            let installed = await client.version(binaries: binaries)
            guard !Task.isCancelled else { return }
            let outcome = await updater.update(from: installed)
            if case .updated = outcome {
                refreshBinaries()
                identity = .init(updater.directory.appendingPathComponent("yt-dlp"))
            }
            guard !Task.isCancelled else { return }
            engineCheck = YTDLPUpdater.Check(outcome: outcome, installed: installed, identity: identity)
        }
    }
}
