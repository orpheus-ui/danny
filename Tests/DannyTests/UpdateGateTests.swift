@testable import Danny
import Foundation
import Observation
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct UpdateGateTests {
    private let scratch = TestScratch()
    private let path = FollowingRefreshTests.Path()
    private let url: URL
    private let history: URL

    init() throws {
        url = try #require(URL(string: "https://example.com/video"))
        let folder = scratch.folder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        history = folder.appendingPathComponent("history.json")
    }

    private func manager(
        _ engine: any DownloadEngine = ExistingFileTests.FakeEngine(), historyURL: URL? = nil,
    ) -> DownloadManager {
        let settings = AppSettings(defaults: scratch.defaults())
        settings.downloadDirectory = history.deletingLastPathComponent()
        settings.downloadsOnlyOnWiFi = true
        return DownloadManager(
            settings: settings, client: engine,
            binaries: .init(ytdlp: URL(fileURLWithPath: "/bin/sh"), ffmpegDirectory: nil),
            keepAwake: KeepAwakeTests.FakeKeepAwake(), network: path, historyURL: historyURL ?? history,
        )
    }

    /// Exercise the same one-shot invalidation an installer waits for.
    private func waitForIdle(_ manager: DownloadManager) async throws {
        while true {
            let change = AsyncStream<Void>.makeStream()
            let idle = withObservationTracking { manager.isSafeToUpdate } onChange: {
                change.continuation.finish()
            }
            if idle { return }
            for await _ in change.stream {}
            try Task.checkCancellation()
        }
    }

    @Test(arguments: ItemStatus.allCases)
    func `only finished and failed cards permit an update`(status: ItemStatus) {
        path.isMetered = true
        let manager = manager()
        var item = DownloadItem(url: url)
        item.status = status
        manager.enqueue([item])
        let idle = status == .finished || status == .failed
        #expect(manager.isSafeToUpdate == idle)
        #expect(manager.prepareForUpdate() == idle)
    }

    @Test func `handoff flushes history and refuses new jobs until aborted`() throws {
        path.isMetered = true
        let feed = FollowedCollection(id: UUID(), url: url, title: "Example", seen: ["one"])
        try #require(PersistenceStore.save([], following: [feed], automatic: ["one"], to: history))
        let manager = manager()
        try #require(manager.add(url: url))
        let id = try #require(manager.items.first?.id)
        manager.cancel(id: id)
        try #require(manager.prepareForUpdate())
        let saved = PersistenceStore.history(from: history)
        #expect(saved.items.first?.status == .failed)
        #expect(saved.following.first?.id == feed.id)
        #expect(saved.automatic == ["one"])
        #expect(!manager.isSafeToUpdate)
        #expect(!manager.prepareForUpdate())
        #expect(!manager.add(url: url))
        manager.retry(id: id)
        manager.clearFinished()
        manager.remove(id: id)
        #expect(manager.items.first?.status == .failed)
        manager.finishUpdateAttempt()
        #expect(manager.isSafeToUpdate)
        manager.retry(id: id)
        #expect(manager.items.first?.status == .queued)
        #expect(!manager.prepareForUpdate())
    }

    @Test func `quitting with no edits leaves unrecognized history untouched`() throws {
        let future = Data(#"{"version":9999}"#.utf8)
        try future.write(to: history)
        let manager = manager()
        #expect(manager.prepareForUpdate())
        #expect(try Data(contentsOf: history) == future)
    }

    @Test func `a successful deferred save resumes a postponed update`() async throws {
        let folder = scratch.folder()
        let manager = manager(historyURL: folder.appendingPathComponent("history.json"))
        let updater = AppUpdater(manager: manager)
        manager.saveSoon()
        var installs = 0
        let delayed = updater.postponeIfBusy { installs += 1 }
        #expect(delayed)
        #expect(installs == 0)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        await manager.saveDebounce?.value
        for _ in 0 ..< 100 where installs == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(installs == 1)
        #expect(manager.activity.installingUpdate)
    }

    @Test func `failed history write leaves the queue open`() {
        path.isMetered = true
        let manager = manager(historyURL: scratch.folder().appendingPathComponent("history.json"))
        manager.saveSoon()
        #expect(!manager.prepareForUpdate())
        #expect(manager.add(url: url))
    }

    @Test func `removing a card waits for its cancelled run to unwind`() async throws {
        let manager = manager()
        try #require(manager.add(url: url))
        try manager.remove(id: #require(manager.items.first?.id))
        #expect(manager.items.isEmpty)
        #expect(!manager.prepareForUpdate())
        try await waitForIdle(manager)
        #expect(manager.prepareForUpdate())
    }

    @Test func `engine checks and update handoffs exclude one another`() async throws {
        let manager = manager()
        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        var updater = YTDLPUpdater()
        updater.fetch = { _ in
            started.continuation.finish()
            for await _ in release.stream {}
            throw URLError(.cancelled)
        }
        let check = Task { await manager.checkEngine(with: updater, manual: true) }
        for await _ in started.stream {}
        #expect(!manager.prepareForUpdate())
        release.continuation.finish()
        await check.value
        let result = manager.engineCheck
        try #require(manager.prepareForUpdate())
        await manager.checkEngine(with: updater, manual: true)
        #expect(manager.engineCheck == result)
    }

    @Test func `network recovery defers refresh until the handoff aborts`() async throws {
        path.isConnected = false
        let feed = FollowedCollection(id: UUID(), url: url, title: "Example", seen: [])
        try #require(PersistenceStore.save([], following: [feed], to: history))
        let manager = manager(FollowingRefreshTests.Engine([.failed]))
        manager.checkFollowing()
        try #require(manager.followingState.waitingForNetwork)
        try #require(manager.prepareForUpdate())
        path.isConnected = true
        manager.resumeFollowingCheck()
        #expect(!manager.followingState.isChecking)
        manager.finishUpdateAttempt()
        #expect(manager.followingState.isChecking)
        #expect(!manager.prepareForUpdate())
        try await waitForIdle(manager)
        #expect(manager.prepareForUpdate())
    }

    /// Stream cancellation ends the reader immediately. Its producer can still be
    /// waiting for the child process to terminate.
    private final class DrainingEngine: DownloadEngine {
        let started = AsyncStream<Void>.makeStream()
        let exited = AsyncStream<Void>.makeStream()

        @concurrent
        func probe(url _: URL, binaries _: YTDLPClient.Binaries, extraArguments _: [String]) async throws
            -> VideoMetadata
        {
            VideoMetadata(id: "one", title: "Example")
        }

        @concurrent
        func version(binaries _: YTDLPClient.Binaries) async -> String? { nil }

        func downloadStream(
            url _: URL, into _: URL, binaries _: YTDLPClient.Binaries, extraArguments _: [String],
        ) -> AsyncThrowingStream<DownloadEvent, Error> {
            AsyncThrowingStream { _ in started.continuation.finish() }
        }

        func downloadWorker(for _: URL, in _: URL, extraArguments _: [String]) -> Task<Void, Never>? {
            Task { for await _ in exited.stream {} }
        }
    }

    @Test func `a cancelled stream waits for its producer to exit`() async throws {
        let engine = DrainingEngine()
        let manager = manager(engine)
        try #require(manager.add(url: url))
        for await _ in engine.started.stream {}
        let id = try #require(manager.items.first?.id)
        let run = try #require(manager.stopRun(id))
        manager.fail(itemID: id, message: "Cancelled")
        #expect(!manager.prepareForUpdate())
        engine.exited.continuation.finish()
        await run.value
        try await waitForIdle(manager)
        #expect(manager.prepareForUpdate())
    }
}
