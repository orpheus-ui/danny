@testable import Danny
import Foundation
import Testing

@MainActor
struct FollowingTests {
    private let scratch = TestScratch()

    private func history() throws -> URL {
        let folder = scratch.folder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("history.json")
    }

    /// Hold the queue on a metered connection. No process needs to run.
    private func manager(_ file: URL) -> DownloadManager {
        let settings = AppSettings(defaults: scratch.defaults())
        settings.downloadsOnlyOnWiFi = true
        settings.downloadDirectory = scratch.folder()
        return DownloadManager(
            settings: settings, client: CollectionQueueTests.Engine(entries: []),
            keepAwake: KeepAwakeTests.FakeKeepAwake(), network: NetworkTests.FakeNetworkPath(isMetered: true),
            historyURL: file,
        )
    }

    private func listing(_ ids: [String]) -> CollectionListing {
        CollectionListing(title: "Workshop", entries: ids.map {
            CollectionEntry(id: $0, title: "Clip \($0)", url: URL(string: "https://example.com/\($0)"))
        })
    }

    private func keys(_ ids: [String]) -> Set<String> {
        var result = Set<String>()
        for entry in listing(ids).entries {
            EpisodeIdentity(entry)?.insert(into: &result)
        }
        return result
    }

    private func offer(
        _ listing: CollectionListing, to manager: DownloadManager,
        source: String = "https://example.com/list",
    ) throws -> UUID {
        let url = try #require(URL(string: source))
        var preset = manager.settings.qualityPreset
        preset.quality = .audioOnly
        try #require(manager.add(url: url, qualityOverride: preset))
        let id = try #require(manager.items.first?.id)
        try manager.offerCollection(listing, for: id)
        return id
    }

    @Test func `new videos only survives repeated launches, missing entries and temporary unavailability`(
    ) async throws {
        let file = try history()
        let first = manager(file)
        var original = listing(["one", "two"])
        original.entries.append(CollectionEntry(id: "three", title: "Private", url: nil))
        let parent = try offer(original, to: first)
        try #require(first.follow(id: parent, including: []))
        #expect(first.items.isEmpty)
        let second = manager(file)
        let feed = try #require(second.following.first)
        #expect(feed.seen == keys(["one", "two"]))
        #expect(await !(second.acceptRefresh(id: feed.id, listing: listing([]))))
        try #require(await second.acceptRefresh(id: feed.id, listing: listing(["two", "three"])))
        let third = manager(file)
        #expect(third.items.map(\.collectionEntryID) == ["three"])
        #expect(third.items.first?.qualityOverride == nil)
        await third.acceptRefresh(id: feed.id, listing: listing(["one", "two", "three", "three"]))
        #expect(third.items.count == 1)
        #expect(third.following.first?.seen == keys(["one", "two", "three"]))
        try third.remove(id: #require(third.items.first?.id))
        await third.acceptRefresh(id: feed.id, listing: original)
        #expect(third.items.isEmpty)
    }

    @Test func `the initial selection is explicit and no pending save overwrites a follow or unfollow`() async throws {
        let file = try history()
        let queue = manager(file)
        let series = listing(["one", "two", "three"])
        let parent = try offer(series, to: queue)
        let selection = [series.entries[1], listing(["unknown"]).entries[0]]
        try #require(queue.follow(id: parent, including: selection))
        #expect(queue.collections.isEmpty)
        #expect(queue.items.map(\.collectionEntryID) == ["two"])
        #expect(queue.items.first?.qualityOverride?.quality == .audioOnly)
        let feed = try #require(queue.following.first)
        #expect(feed.seen == keys(["one", "two", "three"]))
        queue.saveSoon()
        try #require(await queue.acceptRefresh(id: feed.id, listing: listing(["four"])))
        #expect(queue.items.first?.qualityOverride == nil)
        let saved = PersistenceStore.history(from: file)
        #expect(saved.items.map(\.id) == queue.items.map(\.id))
        #expect(saved.following.first?.seen == keys(["one", "two", "three", "four"]))
        queue.saveSoon()
        try #require(queue.unfollow(id: feed.id))
        #expect(await !(queue.acceptRefresh(id: feed.id, listing: listing(["five"]))))
        try await Task.sleep(for: .milliseconds(500))
        let next = manager(file)
        #expect(next.following.isEmpty)
        #expect(next.items.map(\.collectionEntryID) == ["four", "two"])
    }

    @Test func `launch after a failure downloads the new episode once even when the card is cleared`() async throws {
        let file = try history()
        let first = manager(file)
        let parent = try offer(listing(["one"]), to: first)
        try #require(first.follow(id: parent, including: []))
        let settings = AppSettings(defaults: scratch.defaults())
        settings.downloadDirectory = scratch.folder()
        func launch(_ ids: [String]) async throws -> (DownloadManager, [URL]) {
            let engine = CollectionQueueTests.Engine(entries: listing(ids).entries)
            let queue = DownloadManager(
                settings: settings, client: engine,
                binaries: .init(ytdlp: URL(fileURLWithPath: "/bin/sh"), ffmpegDirectory: nil),
                keepAwake: KeepAwakeTests.FakeKeepAwake(), network: NetworkTests.FakeNetworkPath(isMetered: false),
                historyURL: file,
            )
            queue.checkFollowingOnLaunch()
            for _ in 0 ..< 200 where queue.followingState.isChecking || queue.activeCount > 0 {
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(!queue.followingState.isChecking && queue.activeCount == 0)
            return (queue, engine.downloads.withLock { $0 })
        }
        let (offline, _) = try await launch([])
        #expect(!offline.followingState.failures.isEmpty)
        let (second, downloads) = try await launch(["one", "two"])
        #expect(downloads.map(\.lastPathComponent) == ["two"])
        second.clearFinished()
        try await Task.sleep(for: .milliseconds(500))
        let (third, repeated) = try await launch(["two", "one"])
        #expect(third.items.isEmpty)
        #expect(repeated.isEmpty)
    }

    @Test func `legacy cards survive a first follow and overlapping feeds queue a video once`() async throws {
        let file = try history()
        let item = try DownloadItem(url: #require(URL(string: "https://example.com/old")))
        try #require(PersistenceStore.save([item], to: file))
        let queue = manager(file)
        #expect(queue.items.first?.id == item.id)
        let parent = try offer(listing(["one"]), to: queue)
        try #require(queue.follow(id: parent, including: []))
        let other = try offer(listing(["two"]), to: queue, source: "https://example.com/another")
        try #require(queue.follow(id: other, including: []))
        for feed in queue.following {
            try #require(await queue.acceptRefresh(id: feed.id, listing: listing(["shared"])))
        }
        #expect(queue.items.map(\.collectionEntryID) == ["shared", nil])
        let next = manager(file)
        #expect(next.items.count == 2)
        #expect(next.following.allSatisfy { $0.seen.contains("example.com/shared") })
    }

    @Test(arguments: [true, false])
    func `an optional site ID can appear or disappear without queueing old videos`(firstHasID: Bool) async throws {
        let queue = try manager(history())
        let page = try #require(URL(string: "https://example.com/episode"))
        func snapshot(hasID: Bool) -> CollectionListing {
            let entry = CollectionEntry(id: hasID ? "episode" : page.absoluteString, title: "Clip", url: page)
            return CollectionListing(title: "Workshop", entries: [entry])
        }
        let parent = try offer(snapshot(hasID: firstHasID), to: queue)
        try #require(queue.follow(id: parent, including: []))
        let feed = try #require(queue.following.first)
        await queue.acceptRefresh(id: feed.id, listing: snapshot(hasID: !firstHasID))
        #expect(queue.items.isEmpty)
    }

    @Test func `the same episode reached via different playlists still has one card per site`() async throws {
        let queue = try manager(history())
        let parent = try offer(listing(["one"]), to: queue)
        try #require(queue.follow(id: parent, including: []))
        let feed = try #require(queue.following.first)
        let manual = listing(["shared"])
        queue.enqueue(queue.collectionItems(manual.entries, preset: nil))
        let page = try #require(URL(string: "https://example.com/shared?ref=playlist"))
        let same = CollectionEntry(id: "shared", title: "Clip", url: page)
        await queue.acceptRefresh(id: feed.id, listing: .init(title: "Workshop", entries: [same]))
        #expect(queue.items.count == 1)
        let other = CollectionEntry(id: "shared", title: "Other", url: URL(string: "https://example.org/shared"))
        #expect(queue.collectionItems([other], preset: nil).count == 1)
    }

    @Test func `cannot follow a duplicate channel or an unavailable listing`() throws {
        let queue = try manager(history())
        let series = listing(["one"])
        let parent = try offer(series, to: queue, source: "https://youtube.com/@workshop")
        try #require(queue.follow(id: parent, including: []))
        let duplicate = try offer(series, to: queue, source: "https://www.youtube.com/@workshop/videos?feature=share")
        #expect(queue.isFollowing(id: duplicate))
        #expect(!queue.follow(id: duplicate, including: series.entries))
        let hidden = CollectionEntry(id: "private", title: "Private", url: nil)
        let unavailable = try offer(.init(title: "Private", entries: [hidden]), to: queue)
        #expect(!queue.follow(id: unavailable, including: []))
        #expect(queue.following.count == 1)
    }

    @Test func `a failed write leaves the previous baseline intact and retries the episode`() async throws {
        let file = try history()
        let queue = manager(file)
        let parent = try offer(listing(["one"]), to: queue)
        try #require(queue.follow(id: parent, including: []))
        let feed = try #require(queue.following.first)
        // A directory at the target prevents atomic replacement even for a privileged test runner.
        let backup = file.appendingPathExtension("backup")
        try FileManager.default.moveItem(at: file, to: backup)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        #expect(await !(queue.acceptRefresh(id: feed.id, listing: listing(["two"]))))
        #expect(!queue.unfollow(id: feed.id))
        #expect(queue.items.isEmpty)
        #expect(queue.following.first?.seen == keys(["one"]))
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: backup, to: file)
        #expect(await queue.acceptRefresh(id: feed.id, listing: listing(["two"])))
        #expect(manager(file).items.map(\.collectionEntryID) == ["two"])
    }

    @Test func `a follow pins the resolved tab and cannot switch to a different tab`() async throws {
        let queue = try manager(history())
        let root = "https://www.youtube.com/@workshop"
        var series = listing(["one"])
        series.resolvedURL = URL(string: root + "/videos")
        let parent = try offer(series, to: queue, source: root)
        try #require(queue.follow(id: parent, including: []))
        let feed = try #require(queue.following.first)
        #expect(feed.url == series.resolvedURL)
        var different = listing(["two"])
        different.resolvedURL = URL(string: root + "/shorts")
        #expect(await !(queue.acceptRefresh(id: feed.id, listing: different)))
        #expect(queue.items.isEmpty)
    }

    @Test func `a late collection cannot requeue a failed or cleared automatic episode`() async throws {
        let file = try history()
        let queue = manager(file)
        for site in ["first", "second", "third"] {
            let parent = try offer(listing(["one"]), to: queue, source: "https://example.com/\(site)")
            try #require(queue.follow(id: parent, including: []))
        }
        let feeds = queue.following
        let shared = listing(["two"])
        try #require(await queue.acceptRefresh(id: feeds[0].id, listing: shared))
        let id = try #require(queue.items.first?.id)
        queue.cancel(id: id)
        try #require(await queue.acceptRefresh(id: feeds[1].id, listing: shared))
        #expect(queue.items.count == 1)
        queue.clearFinished()
        try #require(queue.unfollow(id: feeds[0].id))
        let reopened = manager(file)
        try #require(await reopened.acceptRefresh(id: feeds[2].id, listing: shared))
        #expect(reopened.items.isEmpty)
        let page = try #require(shared.entries.first?.url)
        #expect(reopened.add(url: page))
    }

    @Test func `a rolling listing can reuse a site ID on another host`() async throws {
        let queue = try manager(history())
        let parent = try offer(listing(["one"]), to: queue)
        try #require(queue.follow(id: parent, including: []))
        let id = try #require(queue.following.first?.id)
        let entry = CollectionEntry(id: "one", title: "Other", url: URL(string: "https://example.org/one"))
        await queue.acceptRefresh(id: id, listing: .init(title: "Workshop", entries: [entry]))
        #expect(queue.items.first?.host == "example.org")
    }

    @Test func `a follow ignores host case and retains path case`() throws {
        let queue = try manager(history())
        let parent = try offer(listing(["one"]), to: queue, source: "https://EXAMPLE.com/list")
        try #require(queue.follow(id: parent, including: []))
        let duplicate = try offer(listing(["one"]), to: queue)
        #expect(queue.isFollowing(id: duplicate))
        let other = try offer(listing(["one"]), to: queue, source: "https://example.com/List")
        #expect(!queue.isFollowing(id: other))
    }
}
