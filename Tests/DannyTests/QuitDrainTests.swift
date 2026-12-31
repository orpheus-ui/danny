@testable import Danny
import Foundation
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct QuitDrainTests {
    private let scratch = TestScratch()
    private let history: URL
    private let url: URL

    init() throws {
        let folder = scratch.folder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        history = folder.appendingPathComponent("history.json")
        url = try #require(URL(string: "https://example.com/video"))
    }

    private func manager(
        _ engine: any DownloadEngine = ExistingFileTests.FakeEngine(), metered: Bool = false,
    ) -> DownloadManager {
        let settings = AppSettings(defaults: scratch.defaults())
        settings.downloadDirectory = history.deletingLastPathComponent()
        settings.downloadsOnlyOnWiFi = true
        settings.maxConcurrentDownloads = 1
        return DownloadManager(
            settings: settings, client: engine,
            binaries: .init(ytdlp: URL(fileURLWithPath: "/bin/sh"), ffmpegDirectory: nil),
            keepAwake: KeepAwakeTests.FakeKeepAwake(),
            network: NetworkTests.FakeNetworkPath(isMetered: metered), historyURL: history,
        )
    }

    @Test func `quit never waits for queued paused or choosing cards`() {
        let manager = manager(metered: true)
        for status in [ItemStatus.queued, .paused, .choosing, .existing] {
            var item = DownloadItem(url: url)
            item.status = status
            manager.enqueue([item])
        }
        let before = manager.items.map(\.status)
        #expect(!manager.beginQuit())
        #expect(manager.flushHistoryBeforeQuit())
        #expect(PersistenceStore.load(from: history).map(\.status) == before)
        #expect(!manager.add(url: url.appendingPathComponent("another")))
        manager.cancelQuit()
        #expect(manager.add(url: url.appendingPathComponent("another")))
        #expect(manager.flushHistoryBeforeQuit())
    }

    private final class Engine: DownloadEngine {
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
            let exit = Task { for await _ in exited.stream {} }
            return Task { await exit.value }
        }
    }

    @Test func `quit requeues live transfers and drains the writer before cookie cleanup`() async throws {
        let engine = Engine()
        let manager = manager(engine)
        let sessions = SignInProbeTests.FakeSessions()
        manager.sessions = sessions
        try #require(manager.add(url: url))
        for await _ in engine.started.stream {}
        let first = try #require(manager.items.first)
        try #require(first.run != nil)
        try #require(manager.add(url: url.appendingPathComponent("second")))
        try #require(manager.beginQuit())
        manager.finishUpdateAttempt()
        #expect(!manager.add(url: url.appendingPathComponent("third")))
        let drain = Task { await manager.waitForQuitDrain() }
        await Task.yield()
        #expect(sessions.finished == 0)
        engine.exited.continuation.finish()
        await drain.value
        #expect(sessions.finished == 1)
        #expect(manager.flushHistoryBeforeQuit())
        let saved = PersistenceStore.load(from: history)
        #expect(saved.map(\.status) == [.queued, .queued])
        #expect(saved.first { $0.id == first.id }?.run == first.run)
        #expect(!manager.isSafeToUpdate)
        manager.cancelQuit()
        #expect(manager.items.contains { $0.status == .resolving })
        #expect(manager.beginQuit())
        await manager.waitForQuitDrain()
        #expect(manager.flushHistoryBeforeQuit())
    }

    @Test func `quit waits for already scheduled cleanup even with an empty queue`() async {
        let manager = manager()
        let gate = AsyncStream<Void>.makeStream()
        var finished = false
        manager.activity.track {
            for await _ in gate.stream {}
            finished = true
        }
        #expect(manager.beginQuit())
        gate.continuation.finish()
        await manager.waitForQuitDrain()
        #expect(finished)
    }

    @Test func `quit cancels an in-flight engine check`() async {
        let manager = manager()
        let started = AsyncStream<Void>.makeStream()
        let never = AsyncStream<Void>.makeStream()
        var updater = YTDLPUpdater()
        updater.fetch = { _ in
            started.continuation.finish()
            for await _ in never.stream {}
            throw CancellationError()
        }
        let check = Task { await manager.checkEngine(with: updater, manual: true) }
        for await _ in started.stream {}
        let checking = manager.engineStatusID
        #expect(manager.beginQuit())
        await manager.waitForQuitDrain()
        await check.value
        #expect(!manager.isCheckingEngine)
        #expect(manager.engineCheck == nil)
        let blocked = manager.engineStatusID
        manager.cancelQuit()
        #expect(manager.engineStatusID != checking)
        #expect(manager.engineStatusID != blocked)
        #expect(await manager.toolVersions() == "yt-dlp unavailable · ffmpeg missing")
    }
}
