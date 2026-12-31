@testable import Danny
import Foundation
import Synchronization
import Testing

@MainActor
struct CollectionQueueTests {
    private let scratch = TestScratch()

    final class Engine: DownloadEngine {
        let listing: CollectionListing
        let downloads = Mutex<[URL]>([])
        let indices = Mutex<[String]>([])
        let filters = Mutex<[String]>([])
        let skipOutput: Bool

        init(entries: [CollectionEntry], skipOutput: Bool = false) {
            self.skipOutput = skipOutput
            listing = CollectionListing(title: "Workshop", entries: entries)
        }

        @concurrent
        func probe(
            url: URL,
            binaries _: YTDLPClient.Binaries,
            extraArguments: [String],
        ) async throws -> VideoMetadata {
            if let flag = extraArguments.firstIndex(of: "--playlist-items") {
                let number = extraArguments[flag + 1]
                indices.withLock { $0.append("probe-" + number) }
                return VideoMetadata(id: "clip-" + number, title: "Clip")
            }
            let id = url.lastPathComponent
            return VideoMetadata(id: id, title: id, collection: id == "list" ? listing : nil)
        }

        @concurrent
        func version(binaries _: YTDLPClient.Binaries) async -> String? { nil }

        func downloadStream(
            url: URL, into directory: URL, binaries _: YTDLPClient.Binaries, extraArguments: [String],
        ) -> AsyncThrowingStream<DownloadEvent, Error> {
            downloads.withLock { $0.append(url) }
            if let flag = extraArguments.firstIndex(of: "--match-filters") {
                filters.withLock { $0.append(extraArguments[flag + 1]) }
            }
            if skipOutput { return AsyncThrowingStream { $0.finish() } }
            if let flag = extraArguments.firstIndex(of: "--playlist-items") {
                indices.withLock { $0.append("download-" + extraArguments[flag + 1]) }
            }
            let path = directory.appendingPathComponent("Clip [\(url.lastPathComponent)].mp4").path
            return AsyncThrowingStream { continuation in
                continuation.yield(.outputFile(path))
                continuation.finish()
            }
        }
    }

    private func url(_ id: String) throws -> URL {
        try #require(URL(string: "https://example.com/\(id)"))
    }

    private func manager(_ engine: Engine) -> DownloadManager {
        let settings = AppSettings(defaults: scratch.defaults())
        settings.downloadDirectory = scratch.folder()
        settings.maxConcurrentDownloads = 1
        return DownloadManager(
            settings: settings, client: engine,
            binaries: YTDLPClient.Binaries(ytdlp: URL(fileURLWithPath: "/bin/sh"), ffmpegDirectory: nil),
            persists: false, keepAwake: KeepAwakeTests.FakeKeepAwake(),
            network: NetworkTests.FakeNetworkPath(isMetered: true),
        )
    }

    private func settle(until ready: () -> Bool) async throws {
        for _ in 0 ..< 200 where !ready() {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(ready())
    }

    @Test func `partial selection releases the slot and respects order, duplicates and a one-time preset`(
    ) async throws {
        let first = try url("one")
        let last = try url("two")
        let entries = try [
            CollectionEntry(id: "one", title: "First", url: first),
            CollectionEntry(id: "other", title: "Unselected", url: url("other")),
            CollectionEntry(id: "private", title: "Private", url: nil),
            CollectionEntry(id: "repeat", title: "Repeated", url: url("one#again")),
            CollectionEntry(id: "two", title: "Last", url: last),
        ]
        let engine = Engine(entries: entries)
        let manager = manager(engine)
        var preset = manager.settings.qualityPreset
        preset.quality = .audioOnly
        try manager.add(url: url("list"), qualityOverride: preset)
        let parent = try #require(manager.items.first?.id)
        let plain = try url("plain")
        manager.add(url: plain)
        try await settle { manager.items.first?.status == .finished }
        let waiting = try #require(manager.items.last)
        #expect(waiting.status == .choosing)
        #expect(waiting.choiceDeadline == nil)
        #expect(waiting.videoID == nil)
        #expect(DownloadManager.restored([waiting]).first?.status == .queued)
        #expect(engine.downloads.withLock { $0 } == [plain])
        manager.chooseVideos(id: parent, entries: [entries[4], entries[2], entries[0], entries[3]])
        #expect(manager.collections.isEmpty)
        #expect(manager.items.map(\.status) == [.queued, .resolving, .finished])
        #expect(manager.items.map(\.qualityOverride) == [preset, preset, nil])
        try await settle { manager.items.allSatisfy { $0.status == .finished } }
        #expect(engine.downloads.withLock { $0 } == [plain, first, last])
    }

    @Test func `active watch links block a selected copy and retry of the same video`() throws {
        let watch = try #require(URL(string: "https://www.youtube.com/watch?v=abcdefghijk&list=series"))
        let short = try #require(URL(string: "https://youtu.be/abcdefghijk"))
        let manager = manager(Engine(entries: []))
        manager.settings.downloadsOnlyOnWiFi = true
        manager.add(url: short)
        let id = try #require(manager.items.first?.id)
        manager.cancel(id: id)
        manager.add(url: watch)
        #expect(!manager.add(url: short))
        let entry = CollectionEntry(id: "abcdefghijk", title: "Clip", url: short)
        #expect(manager.collectionItems([entry], preset: nil).isEmpty)
        manager.retry(id: id)
        #expect(manager.activeCount == 1)
    }

    @Test func `a selected video still asks about an existing file`() async throws {
        let entry = try CollectionEntry(id: "one", title: "Clip", url: url("one"))
        let engine = Engine(entries: [entry])
        let manager = manager(engine)
        let file = manager.settings.downloadDirectory.appendingPathComponent("Clip [one].mp4")
        try FileManager.default.createDirectory(
            at: manager.settings.downloadDirectory,
            withIntermediateDirectories: true,
        )
        try Data().write(to: file)
        try manager.add(url: url("list"))
        try await settle { !manager.collections.isEmpty }
        try manager.chooseVideos(id: #require(manager.items.first?.id), entries: [entry])
        try await settle { manager.items.first?.status == .existing }
        let path = try #require(manager.items.first?.existingFile?.path)
        #expect(URL(fileURLWithPath: path).resolvingSymlinksInPath() == file.resolvingSymlinksInPath())
        #expect(engine.downloads.withLock { $0.isEmpty })
    }

    @Test(arguments: [true, false])
    func `late choices after cancellation or removal are ignored`(cancel: Bool) async throws {
        let entry = try CollectionEntry(id: "one", title: "Clip", url: url("one"))
        let engine = Engine(entries: [entry])
        let manager = manager(engine)
        try manager.add(url: url("list"))
        try await settle { !manager.collections.isEmpty }
        let id = try #require(manager.items.first?.id)
        if cancel { manager.cancel(id: id) } else { manager.remove(id: id) }
        manager.chooseVideos(id: id, entries: [entry])
        #expect(manager.collections.isEmpty)
        #expect(manager.activeCount == 0)
        #expect(engine.downloads.withLock { $0.isEmpty })
    }

    @Test func `empty and nested collections cannot start bulk downloads`() async throws {
        let engine = Engine(entries: [])
        let manager = manager(engine)
        try manager.add(url: url("list"))
        try await settle { manager.items.first?.status == .failed }
        #expect(manager.items.first?.asksForSignIn == false)
        let entry = try CollectionEntry(id: "nested", title: "Nested", url: url("list"))
        manager.enqueue(manager.collectionItems([entry], preset: nil))
        try await settle { manager.items.first?.status == .failed }
        #expect(manager.collections.isEmpty)
        #expect(engine.downloads.withLock { $0.isEmpty })
    }

    @Test func `one post supplies multiple choices and a changed index stops the wrong clip`() async throws {
        let post = try url("list")
        let entries = [1, 2, 3].map { index in
            CollectionEntry(
                id: index == 1 ? "changed" : "clip-\(index)",
                title: "Clip",
                url: post,
                playlistIndex: index,
            )
        }
        let engine = Engine(entries: entries)
        let manager = manager(engine)
        manager.add(url: post)
        try await settle { !manager.collections.isEmpty }
        try manager.chooseVideos(id: #require(manager.items.first?.id), entries: entries)
        try await settle { manager.activeCount == 0 }
        #expect(manager.items.map(\.status) == [.finished, .finished, .failed])
        #expect(engine.indices.withLock { $0 } == ["probe-1", "probe-2", "download-2", "probe-3", "download-3"])
    }

    @Test func `a post reordered after probing filters out the wrong clip and leaves a retryable card`() async throws {
        let post = try url("list")
        let entry = CollectionEntry(id: "clip-2", title: "Clip", url: post, playlistIndex: 2)
        let engine = Engine(entries: [entry], skipOutput: true)
        let manager = manager(engine)
        manager.enqueue(manager.collectionItems([entry], preset: nil))
        try await settle { manager.activeCount == 0 }
        #expect(engine.filters.withLock { $0 } == ["id = 'clip-2'"])
        #expect(manager.items.first?.status == .failed)
        #expect(manager.items.first?.filePath == nil)
    }

    @Test(arguments: [ItemStatus.paused, .finished])
    func `a follow recognizes both a fallback page ID and its resolved video ID`(status: ItemStatus) throws {
        let manager = manager(Engine(entries: []))
        let page = try url("episode")
        var card = DownloadItem(url: page)
        card.collectionEntryID = page.absoluteString
        card.videoID = "clip-42"
        card.status = status
        manager.enqueue([card])

        let resolved = try CollectionEntry(id: "clip-42", title: "Clip", url: url("episode?ref=other"))
        let original = try CollectionEntry(id: page.absoluteString, title: "Clip", url: url("episode?ref=source"))
        #expect(manager.collectionItems([resolved, original], preset: nil, skipFinished: true).isEmpty)
        let manual = manager.collectionItems([resolved], preset: nil)
        #expect(manual.count == (status == .finished ? 1 : 0))
    }

    @Test func `duplicate checks ignore host case but preserve case-sensitive paths`() throws {
        let manager = manager(Engine(entries: []))
        manager.settings.downloadsOnlyOnWiFi = true
        try manager.add(url: #require(URL(string: "https://EXAMPLE.com/Clip")))
        let entry = try CollectionEntry(id: "one", title: "Clip", url: url("Clip"))
        #expect(manager.collectionItems([entry], preset: nil).isEmpty)
        let different = try url("clip")
        #expect(manager.add(url: different))
    }
}
