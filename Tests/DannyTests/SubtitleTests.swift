@testable import Danny
import Foundation
import Testing

@MainActor
struct SubtitleTests {
    private let scratch = TestScratch()
    private let supplied = SubtitleTrack(language: "en", automatic: false)
    private let generated = SubtitleTrack(language: "fr", automatic: true)

    private func metadata() throws -> VideoMetadata {
        let json = #"""
        {
            "id": "abc", "title": "Clip",
            "subtitles": {
                "en": [{"ext": "vtt", "url": "https://example.com/captions.vtt"}],
                "live_chat": [{}], "all": [{}], ".*": [{}], "de,en": [{}], "-es": [{}], "it": []
            },
            "automatic_captions": {"en": [{}], "fr": [{"ext": "srt"}], "es": null}
        }
        """#
        return try JSONDecoder().decode(VideoMetadata.self, from: Data(json.utf8))
    }

    /// Hold the queue offline while driving the same probe answers on every run.
    private func parkedCard(
        engine: NetworkTests.RecordingEngine = NetworkTests.RecordingEngine(),
    ) throws -> (DownloadManager, DownloadItem) {
        let settings = AppSettings(defaults: scratch.defaults())
        settings.downloadDirectory = scratch.folder()
        settings.downloadsOnlyOnWiFi = true
        settings.askForSubtitles = true
        settings.embedVideoChapters = true
        let manager = DownloadManager(
            settings: settings, client: engine,
            binaries: YTDLPClient.Binaries(ytdlp: URL(fileURLWithPath: "/bin/sh"), ffmpegDirectory: nil),
            persists: false, keepAwake: KeepAwakeTests.FakeKeepAwake(),
            network: NetworkTests.FakeNetworkPath(isMetered: true),
        )
        try manager.add(url: #require(URL(string: "https://example.com/watch?v=abc")))
        return try (manager, #require(manager.items.first))
    }

    @Test func `only interested video probes request simulated caption discovery`() async throws {
        let engine = NetworkTests.RecordingEngine()
        let (manager, item) = try parkedCard(engine: engine)
        func check(_ expected: Bool, override: QualityPreset? = nil) async throws {
            manager.updateItem(item.id) { $0.status = .resolving }
            _ = try await manager.probe(
                itemID: item.id, url: item.sourceURL, cookies: [], preset: override ?? manager.settings.qualityPreset,
            )
            let arguments = try #require(engine.probes.withLock { $0.last })
            for flag in ["--simulate", "--write-subs", "--write-auto-subs"] {
                #expect(arguments.contains(flag) == expected)
            }
            #expect(!arguments.contains("--sub-langs"))
            #expect(!arguments.contains("--embed-chapters"))
        }
        try await check(true)
        var audio = manager.settings.qualityPreset
        audio.quality = .audioOnly
        try await check(false, override: audio)
        manager.settings.quality = .ask
        try await check(true)
        manager.settings.quality = .audioOnly
        try await check(false)
        manager.settings.quality = .best
        manager.updateItem(item.id) { $0.subtitleSelection = [] }
        try await check(false)
        manager.settings.askForSubtitles = false
        manager.updateItem(item.id) { $0.subtitleSelection = nil }
        try await check(false)
        manager.updateItem(item.id) { $0.subtitleSelection = [generated] }
        try await check(true)
    }

    @Test func `retry offers Skip for a failed subtitle while a video failure keeps the selection`() throws {
        let (manager, item) = try parkedCard()
        let probe = try metadata()
        let choice = QualityChoice.video(maxHeight: 720)
        manager.updateItem(item.id) { $0.subtitleSelection = [supplied] }
        manager.fail(itemID: item.id, message: "Unable to download video data")
        manager.retry(id: item.id)
        #expect(manager.items.first?.subtitleSelection == [supplied])
        manager.fail(itemID: item.id, message: "Unable to download video subtitles for 'en': HTTP Error 404")
        manager.retry(id: item.id)
        #expect(manager.videoExtras(for: item.id, choice: choice, metadata: probe) == nil)
        #expect(manager.items.first?.subtitleOptions != nil)
        manager.chooseSubtitles(id: item.id, tracks: [])
        #expect(manager.videoExtras(for: item.id, choice: choice, metadata: probe) == ["--embed-chapters"])
    }

    @Test(arguments: [true, false])
    func `split retry exhaustion reports the transfer and offers Skip for subtitles only`(captions: Bool) throws {
        let (manager, item) = try parkedCard()
        manager.updateItem(item.id) { $0.subtitleSelection = [supplied] }
        var report = DownloadReport()
        _ = report.read("@SUBTITLES", staged: false)
        if !captions { _ = report.read("@MEDIA", staged: false) }
        _ = report.read("ERROR: ", staged: false)
        _ = report.read("[download] Got error: HTTP Error 503. Giving up after 10 retries", staged: false)
        let message = try #require(report.errors.first)
        #expect(message.contains("HTTP Error 503"))
        manager.fail(itemID: item.id, message: message)
        manager.retry(id: item.id)
        #expect((manager.items.first?.subtitleSelection == nil) == captions)
    }

    @Test func `sidecar transfers do not advance video progress or prompt about existing media`() {
        var report = DownloadReport()
        _ = report.read("FILE:Clip [abc].mp4", staged: false)
        _ = report.read("FILE:Clip [abc].fr.vtt", staged: false)
        #expect(report.outputs == ["Clip [abc].mp4"])
        for ext in ["vtt", "ttml", "tt", "ismt", "json"] {
            #expect(YTDLPClient.parseEvent("@P|200|200|1.0KiB/s|NA|\(ext)") == nil)
            #expect(SubtitleTrack.isSidecar("Clip [abc].fr.\(ext)"))
        }
        #expect(YTDLPClient.parseEvent("[download] Clip [abc].fr.srt has already been downloaded") == nil)
        #expect(YTDLPClient.parseEvent("@P|10|100|NA|17|mp4") ==
            .progress(downloaded: 10, total: 100, speedBytesPerSecond: nil, file: "17"))
    }

    @Test func `settings are opt in and persist between launches`() {
        let defaults = scratch.defaults()
        let settings = AppSettings(defaults: defaults)
        #expect(!settings.askForSubtitles)
        #expect(!settings.embedVideoChapters)
        settings.askForSubtitles = true
        settings.embedVideoChapters = true
        let restored = AppSettings(defaults: defaults)
        #expect(restored.askForSubtitles)
        #expect(restored.embedVideoChapters)
    }

    @Test func `the picker offers real languages and prefers supplied captions`() throws {
        let tracks = try SubtitleTrack.available(in: metadata())
        #expect(tracks == [supplied, generated])
        #expect(!SubtitleTrack.arguments(for: [supplied]).contains("--write-auto-subs"))
        #expect(!SubtitleTrack.arguments(for: [generated]).contains("--write-subs"))
        #expect(SubtitleTrack.arguments(for: []).isEmpty)
    }

    @Test func `missing tracks never block a video and audio never receives video extras`() throws {
        let (manager, item) = try parkedCard()
        let missing = VideoMetadata(id: "abc", title: "Clip")
        let video = QualityChoice.video(maxHeight: nil)
        #expect(manager.videoExtras(for: item.id, choice: video, metadata: missing) == ["--embed-chapters"])
        let probe = try metadata()
        #expect(manager.videoExtras(for: item.id, choice: .audio, metadata: probe) == [])
        manager.settings.askForSubtitles = false
        manager.settings.embedVideoChapters = false
        #expect(manager.videoExtras(for: item.id, choice: video, metadata: probe) == [])
        #expect(manager.items.first?.status == .queued)
    }

    @Test func `skipping subtitles releases the card without a second prompt`() throws {
        let (manager, item) = try parkedCard()
        let probe = try metadata()
        let video = QualityChoice.video(maxHeight: 720)
        #expect(manager.videoExtras(for: item.id, choice: video, metadata: probe) == nil)
        #expect(manager.items.first?.status == .choosing)
        #expect(manager.items.first?.choiceDeadline == nil)
        manager.choose(id: item.id, choice: .audio)
        #expect(manager.items.first?.status == .choosing)
        manager.chooseSubtitles(id: item.id, tracks: [])
        #expect(manager.items.first?.quality == video)
        #expect(manager.items.first?.status == .queued)
        #expect(manager.videoExtras(for: item.id, choice: video, metadata: probe) == ["--embed-chapters"])
    }

    @Test func `subtitles share the Keep Both template and survive resume`() async throws {
        let (manager, item) = try parkedCard()
        let folder = manager.settings.downloadDirectory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("Clip [abc].mp4"))
        manager.settings.existingFiles = .keepBoth
        var probe = try metadata()
        probe.fileExtension = "mov"
        probe.vcodec = "avc1"
        probe.acodec = "aac"
        var preset = manager.settings.qualityPreset
        preset.container = .mp4
        func destination() async throws -> DownloadRun? {
            try await manager.destination(for: item.id, url: item.sourceURL, metadata: probe, preset: preset)
        }
        let waiting = try await destination()
        #expect(waiting == nil)
        let options = try #require(manager.items.first?.subtitleOptions)
        #expect(options == [supplied, generated])
        manager.chooseSubtitles(id: item.id, tracks: [supplied, generated, .init(language: "all", automatic: true)])
        let started = try await destination()
        let run = try #require(started)
        #expect(!run.format.contains("--sub-langs"))
        #expect(!run.format.contains("--simulate"))
        #expect(!run.output.contains("--simulate"))
        #expect(!run.format.contains("--embed-chapters"))
        #expect(run.directory == folder)
        let template = try #require(run.output.lastIndex(of: "-o"))
        #expect(run.output[template + 1].hasSuffix("[%(id)s] (2).%(ext)s"))
        #expect(run.output.contains("--remux-video"))
        #expect(run.output.contains("--embed-chapters"))
        #expect(run.output.contains("--no-overwrites"))
        #expect(run.output.contains("--write-subs"))
        #expect(run.output.contains("--write-auto-subs"))
        #expect(run.output.contains("video:@SUBTITLES"))
        #expect(run.output.contains("before_dl:@MEDIA"))
        let languages = try #require(run.output.firstIndex(of: "--sub-langs"))
        #expect(run.output[languages + 1] == "en,fr")
        manager.pause(id: item.id)
        let saved = try JSONEncoder().encode(manager.items)
        let history = try JSONDecoder().decode([DownloadItem].self, from: saved)
        #expect(DownloadManager.restored(history).first?.run?.output == run.output)
        let json = try #require(String(data: saved, encoding: .utf8))
        #expect(!json.contains("captions.vtt"))
        manager.settings.embedVideoChapters = false
        manager.settings.askForSubtitles = false
        manager.resume(id: item.id)
        let resumed = try await destination()
        #expect(resumed?.output == run.output)
        manager.retry(id: item.id)
        let retried = try await destination()
        #expect(retried?.output.contains("en,fr") == true)
        #expect(retried?.output.contains("--no-overwrites") == true)
    }

    @Test func `fresh subtitles avoid previous captions but Retry can reuse its own sidecars`() async throws {
        let (manager, item) = try parkedCard()
        let folder = manager.settings.downloadDirectory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = folder.appendingPathComponent("Clip [abc].en.vtt")
        try Data([1]).write(to: old)
        manager.updateItem(item.id) { $0.subtitleSelection = [supplied] }
        let probe = try metadata()
        func destination() async throws -> DownloadRun? {
            try await manager.destination(
                for: item.id, url: item.sourceURL, metadata: probe, preset: manager.settings.qualityPreset,
            )
        }
        let initial = try await destination()
        let run = try #require(initial)
        #expect(run.output[1].hasSuffix("[%(id)s] (2).%(ext)s"))
        #expect(run.output.contains("--no-overwrites"))
        try Data([2]).write(to: folder.appendingPathComponent("Clip [abc] (2).en.vtt"))
        manager.fail(itemID: item.id, message: "Unable to download video data")
        manager.retry(id: item.id)
        let retry = try await destination()
        #expect(retry?.output == run.output)
        #expect(try Data(contentsOf: old) == Data([1]))
    }

    @Test func `explicit Replace refreshes subtitles once then protects them on resume`() async throws {
        let (manager, item) = try parkedCard()
        let folder = manager.settings.downloadDirectory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent("Clip [abc].mp4"))
        try Data().write(to: folder.appendingPathComponent("Clip [abc].en.vtt"))
        manager.moveToTrash = { try FileManager.default.removeItem(at: $0) }
        manager.updateItem(item.id) {
            $0.videoID = "abc"
            $0.existingFile = ExistingFile(path: folder.appendingPathComponent("Clip [abc].mp4").path)
            $0.existingFilePolicy = .replace
            $0.subtitleSelection = [supplied, generated]
        }
        let preset = manager.settings.qualityPreset
        let started = try await manager.destination(
            for: item.id,
            url: item.sourceURL,
            metadata: metadata(),
            preset: preset,
        )
        let run = try #require(started)
        #expect(run.output[1].hasSuffix("[%(id)s].%(ext)s"))
        #expect(!run.output.contains("--no-overwrites"))
        manager.pause(id: item.id)
        manager.resume(id: item.id)
        var changed = try metadata()
        changed.subtitles = nil
        let resumed = try await manager.destination(
            for: item.id,
            url: item.sourceURL,
            metadata: changed,
            preset: preset,
        )
        let output = try #require(resumed?.output)
        #expect(resumed?.format == run.format)
        #expect(resumed?.directory == run.directory)
        #expect(output[1] == run.output[1])
        #expect(output.contains("--no-overwrites"))
        #expect(!output.contains("--write-subs"))
        #expect(output.contains("--write-auto-subs"))
        let index = try #require(output.firstIndex(of: "--sub-langs"))
        #expect(output[index + 1] == "fr")
        #expect(manager.items.first?.run?.output == output)
    }
}
