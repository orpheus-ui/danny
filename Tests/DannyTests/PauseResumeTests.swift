@testable import Danny
import Foundation
import Synchronization
import Testing

/// Pause stops a card's yt-dlp but keeps what it downloaded, so the next run continues
/// it; Cancel stops it for good and deletes those files. Paused cards stay paused
/// across a quit.
@MainActor
struct PauseResumeTests {
    /// Where a run was told to download, and with which arguments.
    struct Destination: Equatable {
        var directory: URL
        var arguments: [String]
    }

    /// Stands in for yt-dlp: a download that reports half its bytes, then waits until
    /// its run is stopped, like a long download.
    final class HangingEngine: DownloadEngine {
        private let runs = Mutex(0)
        var downloadRuns: Int { runs.withLock { $0 } }
        let destinations = Mutex<[Destination]>([])

        @concurrent
        func probe(url _: URL, binaries _: YTDLPClient.Binaries, extraArguments _: [String]) async throws
            -> VideoMetadata
        {
            try JSONDecoder().decode(VideoMetadata.self, from: Data(#"{"id":"abc","title":"Clip"}"#.utf8))
        }

        @concurrent
        func version(binaries _: YTDLPClient.Binaries) async -> String? { nil }

        func downloadStream(
            url _: URL, into directory: URL, binaries _: YTDLPClient.Binaries, extraArguments: [String],
        ) -> AsyncThrowingStream<DownloadEvent, Error> {
            runs.withLock { $0 += 1 }
            destinations.withLock { $0.append(Destination(directory: directory, arguments: extraArguments)) }
            return AsyncThrowingStream { continuation in
                continuation.yield(.progress(downloaded: 50, total: 100, speedBytesPerSecond: 1000))
            }
        }
    }

    private let scratch = TestScratch()
    private let folder: URL
    private let engine = HangingEngine()

    init() throws {
        folder = scratch.folder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func manager(maxConcurrent: Int = 3) -> DownloadManager {
        let settings = AppSettings(defaults: scratch.defaults())
        settings.downloadDirectory = folder
        settings.maxConcurrentDownloads = maxConcurrent
        let binaries = YTDLPClient.Binaries(ytdlp: URL(fileURLWithPath: "/bin/sh"), ffmpegDirectory: nil)
        return DownloadManager(settings: settings, client: engine, binaries: binaries, persists: false)
    }

    @discardableResult
    private func add(_ manager: DownloadManager, _ link: String = "https://example.com/watch?v=abc") throws -> UUID {
        try manager.add(url: #require(URL(string: link)))
        return try #require(manager.items.first?.id)
    }

    /// The card as shown: with its run's progress while it runs.
    private func item(_ manager: DownloadManager, _ id: UUID) -> DownloadItem? {
        manager.items.first { $0.id == id }.map(manager.withProgress)
    }

    /// Waits until the card is downloading and has reported its half.
    private func halfway(_ manager: DownloadManager, _ id: UUID) async throws {
        for _ in 0 ..< 200 where item(manager, id)?.fractionCompleted == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(item(manager, id)?.status == .downloading)
        #expect(item(manager, id)?.fractionCompleted == 0.5)
    }

    private func partial() throws -> URL {
        let url = folder.appendingPathComponent("Clip [abc].mp4.part")
        try Data("half".utf8).write(to: url)
        return url
    }

    @Test func `pause keeps the card's progress and its partial file`() async throws {
        let manager = manager()
        let id = try add(manager)
        try await halfway(manager, id)
        let part = try partial()

        manager.pause(id: id)
        #expect(item(manager, id)?.status == .paused)
        #expect(manager.liveProgress[id] == nil)
        #expect(item(manager, id)?.fractionCompleted == 0.5)
        #expect(item(manager, id)?.speedBytesPerSecond == nil)

        // The stopped run must neither finish the card nor take its file.
        try await Task.sleep(for: .milliseconds(1500))
        #expect(item(manager, id)?.status == .paused)
        #expect(FileManager.default.fileExists(atPath: part.path))
    }

    @Test func `resume starts the paused card again`() async throws {
        let manager = manager()
        let id = try add(manager)
        try await halfway(manager, id)
        manager.pause(id: id)

        manager.resume(id: id)
        #expect(item(manager, id)?.status == .resolving)
        for _ in 0 ..< 200 where engine.downloadRuns < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(engine.downloadRuns == 2)
        #expect(item(manager, id)?.status == .downloading)
    }

    /// Settings changed while paused must not move the card: yt-dlp would start over and
    /// the `.part` files would stay behind.
    @Test func `resume keeps the destination and format the run started with`() async throws {
        let manager = manager()
        let id = try add(manager)
        try await halfway(manager, id)
        manager.pause(id: id)

        manager.settings.downloadDirectory = scratch.folder()
        manager.settings.folderPerSite = true
        manager.settings.filenameTemplate = .dateAndTitle
        manager.settings.format = .highest
        manager.settings.quality = .upTo720
        manager.resume(id: id)
        for _ in 0 ..< 200 where engine.downloadRuns < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        let runs = engine.destinations.withLock { $0 }
        #expect(runs.count == 2)
        #expect(runs.first?.directory == folder)
        #expect(runs.last == runs.first)
    }

    @Test func `audio resumes with the original conversion even after changing the defaults`() async throws {
        let manager = manager()
        manager.settings.quality = .audioOnly
        manager.settings.audioFormat = .mp3
        manager.settings.audioBitrate = .kbps192
        let id = try add(manager)
        try await halfway(manager, id)
        manager.pause(id: id)
        let saved = try JSONEncoder().encode(manager.items)
        let restored = try JSONDecoder().decode([DownloadItem].self, from: saved)
        let run = try #require(DownloadManager.restored(restored).first?.run)
        #expect(run.format == ["-f", "ba/b"])
        let conversion = manager.settings.audioOutput.outputArguments(sourceExtension: nil)
        #expect(run.output.suffix(conversion.count) == conversion[...])

        manager.settings.audioFormat = .m4a
        manager.settings.audioBitrate = .automatic
        manager.settings.quality = .best
        manager.resume(id: id)
        for _ in 0 ..< 200 where engine.downloadRuns < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        let runs = engine.destinations.withLock { $0 }
        #expect(runs.count == 2)
        #expect(runs.first == runs.last)
        manager.cancel(id: id)
    }

    @Test func `cancel after a settings change deletes the partial file where the run started`() async throws {
        let manager = manager()
        let id = try add(manager)
        try await halfway(manager, id)
        let part = try partial()
        manager.pause(id: id)

        manager.settings.downloadDirectory = scratch.folder()
        manager.cancel(id: id)
        for _ in 0 ..< 300 where FileManager.default.fileExists(atPath: part.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!FileManager.default.fileExists(atPath: part.path))
    }

    @Test func `a retry after a failure uses the current settings`() async throws {
        let manager = manager()
        let id = try add(manager)
        try await halfway(manager, id)
        manager.pause(id: id)
        manager.fail(itemID: id, message: "Network down")

        manager.settings.folderPerSite = true
        manager.retry(id: id)
        for _ in 0 ..< 200 where engine.downloadRuns < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(engine.destinations.withLock { $0.last?.directory.path } == folder.appendingPathComponent("example.com")
            .path)
    }

    @Test func `a saved run without a stored destination still loads`() throws {
        let item = try DownloadItem(url: #require(URL(string: "https://example.com/watch?v=abc")))
        let encoded = try JSONEncoder().encode([item])
        var json = try #require(JSONSerialization.jsonObject(with: encoded) as? [[String: Any]])
        json[0].removeValue(forKey: "run")
        let old = try JSONSerialization.data(withJSONObject: json)
        #expect(try JSONDecoder().decode([DownloadItem].self, from: old).first?.run == nil)
    }

    @Test func `a paused card's destination survives a quit`() throws {
        var item = try DownloadItem(url: #require(URL(string: "https://example.com/watch?v=abc")))
        item.status = .paused
        item.run = DownloadRun(directory: folder, format: ["-f", "best"], output: ["-o", "x"])
        let file = folder.appendingPathComponent("history.json")
        PersistenceStore.save([item], to: file)
        #expect(PersistenceStore.load(from: file).first?.run == item.run)
    }

    @Test func `a paused card frees its slot for the next one`() throws {
        let manager = manager(maxConcurrent: 1)
        let first = try add(manager, "https://example.com/watch?v=one")
        let second = try add(manager, "https://example.com/watch?v=two")
        #expect(item(manager, second)?.status == .queued)
        manager.pause(id: first)
        #expect(item(manager, second)?.status == .resolving)
    }

    @Test func `pause all and resume all`() throws {
        let manager = manager(maxConcurrent: 1)
        let running = try add(manager, "https://example.com/watch?v=one")
        let waiting = try add(manager, "https://example.com/watch?v=two")
        #expect(manager.canPauseAll)

        manager.pauseAll()
        #expect(item(manager, running)?.status == .paused)
        #expect(item(manager, waiting)?.status == .paused)
        #expect(!manager.canPauseAll)
        #expect(manager.canResumeAll)

        manager.resumeAll()
        #expect(manager.items.allSatisfy { $0.status != .paused })
        // The older card gets the one slot again.
        #expect(item(manager, running)?.status == .resolving)
        #expect(item(manager, waiting)?.status == .queued)
    }

    @Test func `the menu offers pause while something runs and resume while something is paused`() throws {
        let manager = manager(maxConcurrent: 2)
        let first = try add(manager, "https://example.com/watch?v=one")
        #expect(manager.canPauseAll && !manager.canResumeAll)

        let second = try add(manager, "https://example.com/watch?v=two")
        manager.pause(id: first)
        #expect(manager.canPauseAll && manager.canResumeAll)

        manager.pause(id: second)
        #expect(!manager.canPauseAll && manager.canResumeAll)
    }

    @Test func `cancel stops the card and deletes its partial file`() async throws {
        let manager = manager()
        let id = try add(manager)
        try await halfway(manager, id)
        let part = try partial()

        manager.cancel(id: id)
        #expect(item(manager, id)?.status == .failed)
        #expect(item(manager, id)?.errorMessage == "Cancelled")
        for _ in 0 ..< 300 where FileManager.default.fileExists(atPath: part.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(!FileManager.default.fileExists(atPath: part.path))
        // No new run starts behind it.
        try await Task.sleep(for: .milliseconds(200))
        #expect(engine.downloadRuns == 1)
        #expect(item(manager, id)?.status == .failed)
    }

    @Test func `a paused card's history survives a quit`() throws {
        var item = try DownloadItem(url: #require(URL(string: "https://example.com/watch?v=abc")))
        item.status = .paused
        item.fractionCompleted = 0.59
        let file = folder.appendingPathComponent("history.json")
        PersistenceStore.save([item], to: file)
        let loaded = try #require(PersistenceStore.load(from: file).first)
        #expect(loaded.id == item.id)
        #expect(loaded.status == .paused)
        #expect(loaded.fractionCompleted == 0.59)
    }

    @Test func `on launch, paused cards stay paused and running ones start again`() throws {
        let url = try #require(URL(string: "https://example.com/watch?v=abc"))
        var paused = DownloadItem(url: url)
        paused.status = .paused
        paused.fractionCompleted = 0.59
        var running = DownloadItem(url: url)
        running.status = .downloading
        running.fractionCompleted = 0.3
        running.speedBytesPerSecond = 1000
        var done = DownloadItem(url: url)
        done.status = .finished

        let restored = DownloadManager.restored([paused, running, done])
        #expect(restored[0].status == .paused)
        #expect(restored[0].fractionCompleted == 0.59)
        #expect(restored[1].status == .queued)
        #expect(restored[1].speedBytesPerSecond == nil)
        #expect(restored[2].status == .finished)
    }
}

extension PauseResumeTests {
    @Test func `a cancelled migration leaves the saved run unchanged`() async throws {
        let manager = manager()
        let id = try add(manager)
        manager.pause(id: id)
        let run = DownloadRun(directory: folder, format: ["-x"], output: YTDLPClient.outputArguments(in: folder))
        manager.updateItem(id) { $0.run = run }
        let url = try #require(manager.items.first?.sourceURL)
        let task = Task { @MainActor in
            try await manager.destination(
                for: id, url: url, metadata: VideoMetadata(id: "abc", title: "Clip"),
                preset: manager.settings.qualityPreset,
            )
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(manager.items.first?.run == run)
    }

    @Test(arguments: [true, false])
    func `audio never resumes a truncated conversion after pause or abrupt exit`(paused: Bool) throws {
        let workspace = AudioWorkspace(in: folder, id: UUID())
        var arguments = YTDLPClient.outputArguments(in: workspace.folder) + ["-x", "--audio-format", "mp3"]
        _ = try AudioWorkspace.prepare(in: folder, arguments: &arguments)
        let inputs = ["clip.webm", "other.webm.part", "other.webm.ytdl", "other.webm.part-Frag2"]
        for name in inputs + ["clip.mp3", "clip.temp.m4a", "clip.opus", "clip.webp"] {
            try Data([1]).write(to: workspace.folder.appendingPathComponent(name))
        }
        if paused { workspace.clean(keepingPartials: true) }
        _ = try AudioWorkspace.prepare(in: folder, arguments: &arguments)
        let files = try FileManager.default.contentsOfDirectory(atPath: workspace.folder.path)
        #expect(files.sorted() == inputs.sorted())
    }

    @Test func `legacy audio resumes in the card workspace and moves only its own partials`() async throws {
        let manager = manager()
        let id = try add(manager)
        manager.pause(id: id)
        let output = YTDLPClient.outputArguments(in: folder, suffix: " (2)")
        let format = ["-f", "ba/b", "-x", "--audio-format", "m4a"]
        manager.updateItem(id) {
            $0.title = "Clip"
            $0.videoID = "abc"
            $0.run = DownloadRun(directory: folder, format: format, output: output)
        }
        let own = "Clip [abc] (2).webm.part"
        let others = [
            "Clip [abc].webm.part",
            "Other [abc] (2).webm.part",
            "Clip [abc] (2).m4a",
            "Clip [abc] (2).en.vtt.part",
            "Clip [xyz] (2).webm.part",
        ]
        for name in others + [own] {
            try Data([1]).write(to: folder.appendingPathComponent(name))
        }
        let restored = try #require(DownloadManager.restored(manager.items).first)
        #expect(restored.run?.format == ["-f", "ba/b"])
        manager.updateItem(id) { $0.run = restored.run }
        manager.resume(id: id)
        try await halfway(manager, id)
        manager.pause(id: id)
        let workspace = AudioWorkspace(in: folder, id: id)
        let stored = try #require(item(manager, id)?.run)
        let template = YTDLPClient.outputArguments(in: workspace.folder, suffix: " (2)")
        #expect(stored.output == template + ["-x", "--audio-format", "m4a"])
        #expect(try Data(contentsOf: workspace.folder.appendingPathComponent(own)) == Data([1]))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(own).path))
        #expect(others.allSatisfy { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) })
        let history = try JSONDecoder().decode([DownloadItem].self, from: JSONEncoder().encode(manager.items))
        #expect(DownloadManager.restored(history).first?.run == stored)
    }

    @Test func `the Keep Both policy reaches audio publication before a destination conflict exists`() async throws {
        let manager = manager()
        manager.settings.quality = .audioOnly
        manager.settings.existingFiles = .keepBoth
        let id = try add(manager)
        try await halfway(manager, id)
        let output = try #require(item(manager, id)?.run?.output)
        let destination = AudioWorkspace(in: folder, id: id)
        #expect(output.prefix(2) == YTDLPClient.outputArguments(in: destination.folder)[...])
        #expect(output.contains("--no-overwrites"))
        manager.pause(id: id)
    }
}
