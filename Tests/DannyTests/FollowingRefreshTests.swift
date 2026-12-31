@testable import Danny
import Foundation
import Observation
import Synchronization
import Testing

@MainActor
struct FollowingRefreshTests {
    private let scratch = TestScratch()

    @Observable
    final class Path: NetworkPath {
        var isConnected = true
        var isMetered = false
    }

    enum Reply: Sendable {
        case updated, empty, unavailable, single, failed, signIn, stalled
    }

    final class Engine: DownloadEngine {
        let calls = Mutex<[(URL, [String])]>([])
        let replies: Mutex<[Reply]>
        let cancelled = Mutex(false)
        let gate = AsyncStream<Void>.makeStream()

        init(_ responses: [Reply]) {
            replies = Mutex(responses)
        }

        @concurrent
        func probe(
            url: URL, binaries _: YTDLPClient.Binaries, extraArguments: [String],
        ) async throws -> VideoMetadata {
            calls.withLock { $0.append((url, extraArguments)) }
            let reply = replies.withLock { $0.isEmpty ? .failed : $0.removeFirst() }
            var entries = [CollectionEntry(id: "one", title: "First", url: url.appendingPathComponent("one"))]
            switch reply {
            case .updated: break
            case .single: return VideoMetadata(id: "one", title: "Single")
            case .empty: entries = []
            case .unavailable: entries = [CollectionEntry(id: "two", title: "Private", url: nil)]
            case .signIn: throw YTDLPError(message: "Sign in to see \(url.absoluteString)")
            case .failed: throw YTDLPError(message: "Could not open \(url.absoluteString)")
            case .stalled:
                for await _ in gate.stream {}
                cancelled.withLock { $0 = Task.isCancelled }
                // Return a usable result even if the caller cancelled.
                entries.append(CollectionEntry(id: "two", title: "Second", url: url.appendingPathComponent("two")))
            }
            let listing = CollectionListing(title: "Updated", entries: entries)
            return VideoMetadata(id: "list", title: listing.title, collection: listing)
        }

        @concurrent
        func version(binaries _: YTDLPClient.Binaries) async -> String? { nil }

        func downloadStream(
            url _: URL, into _: URL, binaries _: YTDLPClient.Binaries, extraArguments _: [String],
        ) -> AsyncThrowingStream<DownloadEvent, Error> {
            Issue.record("No new videos were expected")
            return AsyncThrowingStream { $0.finish() }
        }
    }

    private func manager(
        _ engine: Engine, path: Path = Path(), links: [String] = ["https://example.com/list"],
    ) throws -> DownloadManager {
        let folder = scratch.folder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let history = folder.appendingPathComponent("history.json")
        let subscriptions = try links.map { link in
            let url = try #require(URL(string: link))
            return FollowedCollection(id: UUID(), url: url, title: "Saved", seen: [(url.host ?? "") + "/one"])
        }
        try #require(PersistenceStore.save([], following: subscriptions, to: history))
        let settings = AppSettings(defaults: scratch.defaults())
        settings.downloadDirectory = folder
        return DownloadManager(
            settings: settings, client: engine,
            binaries: .init(ytdlp: URL(fileURLWithPath: "/bin/sh"), ffmpegDirectory: nil),
            keepAwake: KeepAwakeTests.FakeKeepAwake(), network: path, historyURL: history,
        )
    }

    private func settle(until ready: () -> Bool) async throws {
        for _ in 0 ..< 200 where !ready() {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(ready())
    }

    @Test func `launch checks exactly once and overlapping requests coalesce`() async throws {
        let engine = Engine([.updated, .updated])
        let manager = try manager(engine)
        manager.checkFollowingOnLaunch()
        manager.checkFollowing()
        try await settle { !manager.followingState.isChecking }
        manager.checkFollowingOnLaunch()
        #expect(!manager.followingState.isChecking)
        #expect(engine.calls.withLock { $0.count } == 1)
        #expect(manager.following.first?.title == "Updated")
        #expect(manager.items.isEmpty)
        manager.checkFollowing()
        try await settle { !manager.followingState.isChecking }
        #expect(engine.calls.withLock { $0.count } == 2)
    }

    @Test(arguments: [Reply.empty, .unavailable, .single, .failed, .signIn])
    func `unreadable results keep the baseline and a manual retry clears the warning`(reply: Reply) async throws {
        let engine = Engine([reply, .updated])
        let manager = try manager(engine)
        let id = try #require(manager.following.first?.id)
        manager.checkFollowingOnLaunch()
        try await settle { !manager.followingState.isChecking }
        let warning = try #require(manager.followingState.failures[id])
        #expect(!warning.contains("example.com"))
        #expect(manager.following.first?.title == "Saved")
        #expect(manager.following.first?.seen == ["example.com/one"])
        #expect(manager.items.isEmpty)
        manager.checkFollowing()
        try await settle { !manager.followingState.isChecking }
        #expect(manager.followingState.failures.isEmpty)
        #expect(manager.following.first?.title == "Updated")
    }

    @Test func `private YouTube listings retry only after a sign-in request and return the cookie file`() async throws {
        let engine = Engine([.signIn, .updated])
        let manager = try manager(engine, links: ["https://www.youtube.com/playlist?list=sample"])
        let sessions = SignInProbeTests.FakeSessions()
        manager.sessions = sessions
        manager.checkFollowingOnLaunch()
        try await settle { !manager.followingState.isChecking }
        let arguments = engine.calls.withLock { $0.map(\.1) }
        #expect(arguments == [[], sessions.file.arguments])
        #expect(sessions.finished == 1)
        #expect(manager.followingState.failures.isEmpty)
    }

    @Test(arguments: [false, true])
    func `offline and metered paths defer until eligible`(metered: Bool) async throws {
        let path = Path()
        path.isConnected = metered
        path.isMetered = metered
        let engine = Engine([.updated])
        let manager = try manager(engine, path: path)
        manager.settings.downloadsOnlyOnWiFi = metered
        manager.checkFollowingOnLaunch()
        #expect(manager.followingState.waitingForNetwork)
        #expect(!manager.followingState.isChecking)
        #expect(engine.calls.withLock { $0.isEmpty })
        if metered { manager.settings.downloadsOnlyOnWiFi = false } else { path.isConnected = true }
        try await settle { manager.following.first?.title == "Updated" }
        #expect(!manager.followingState.waitingForNetwork)
        #expect(engine.calls.withLock { $0.count } == 1)
    }

    @Test func `unfollowing cancels one active probe and continues with the next collection`() async throws {
        let engine = Engine([.stalled, .failed])
        defer { engine.gate.continuation.finish() }
        let links = ["https://example.com/a", "https://example.com/b"]
        let manager = try manager(engine, links: links)
        let sessions = SignInProbeTests.FakeSessions()
        manager.sessions = sessions
        let first = try #require(manager.following.first?.id)
        let second = try #require(manager.following.last?.id)
        manager.checkFollowingOnLaunch()
        try await settle { engine.calls.withLock { $0.count } == 1 }
        #expect(manager.unfollow(id: first))
        try await settle { !manager.followingState.isChecking }
        #expect(engine.cancelled.withLock { $0 })
        #expect(engine.calls.withLock { $0.map(\.0.absoluteString) } == links)
        #expect(sessions.finished == 2)
        #expect(manager.items.isEmpty)
        #expect(manager.followingState.failures[first] == nil)
        #expect(manager.followingState.failures[second] != nil)
        #expect(manager.unfollow(id: second))
        #expect(manager.followingState.failures.isEmpty)
    }
}
