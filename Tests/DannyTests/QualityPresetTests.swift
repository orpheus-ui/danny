@testable import Danny
import Foundation
import Synchronization
import Testing

@MainActor
struct QualityPresetTests {
    private let scratch = TestScratch()

    private var preset: QualityPreset {
        QualityPreset(
            quality: .upTo1080, format: .highest, codec: .vp9, container: .mkv,
            audio: AudioOutput(format: .mp3, bitrate: .kbps192),
        )
    }

    @Test func `existing defaults and old cards do not require a preset`() throws {
        let defaults = scratch.defaults()
        defaults.set("upTo720", forKey: "quality")
        defaults.set("highest", forKey: "format")
        let settings = AppSettings(defaults: defaults)
        #expect(settings.qualityPresets.isEmpty)
        #expect(settings.quality == .upTo720)
        #expect(settings.format == .highest)
        #expect(settings.videoCodec == .automatic)
        #expect(settings.videoContainer == .automatic)
        let choice = QualityChoice.video(maxHeight: 720)
        #expect(settings.qualityPreset.arguments(for: choice) == QualitySelection.arguments(
            for: choice,
            format: .highest,
        ))
        let oldItem = try DownloadItem(url: #require(URL(string: "https://example.com/clip")))
        let data = try JSONEncoder().encode(oldItem)
        let history = try #require(String(data: data, encoding: .utf8))
        #expect(!history.contains("qualityOverride"))
        let item = try JSONDecoder().decode(DownloadItem.self, from: data)
        #expect(item.qualityOverride == nil)
    }

    @Test func `named presets save separate copies including the audio bitrate`() throws {
        let defaults = scratch.defaults()
        let settings = AppSettings(defaults: defaults)
        let original = settings.qualityPreset
        settings.qualityPreset = preset
        settings.savePreset(named: "  Laptop ")
        settings.qualityPreset = original
        settings.savePreset(named: "laptop")
        settings.savePreset(named: "   ")
        let restored = AppSettings(defaults: defaults)
        #expect(restored.presetNames == ["Laptop"])
        #expect(restored.qualityPreset == original)
        restored.qualityPreset = try #require(restored.qualityPresets["Laptop"])
        restored.qualityPresets["Laptop"] = nil
        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.qualityPreset == preset)
        #expect(reloaded.qualityPresets.isEmpty)
    }

    @Test func `the chosen codec stays under the cap and keeps the original fallback order`() throws {
        var preferences = preset
        preferences.format = .compatible
        let choice = QualityChoice.video(maxHeight: 1080)
        let args = preferences.arguments(for: choice)
        let selector = try #require(args.dropFirst().first)
        #expect(selector.hasPrefix("bv*[vcodec~='(?i)^(vp9|vp09)'][height<=1080][acodec~="))
        let fallback = QualitySelection.arguments(for: choice, format: .compatible)
        #expect(selector.hasSuffix("/" + fallback[1]))
        #expect(args.contains("res:1080"))
        #expect(args.prefix(4).suffix(2) == ["--merge-output-format", "mkv"])
        #expect(args.suffix(2) == ["--remux-video", "mkv"])
    }

    @Test func `ask follows the chosen codec and falls back to compatible resolutions if unavailable`() {
        let formats = [
            FormatInfo(formatID: "1", height: 2160, vcodec: "vp09", acodec: "none"),
            FormatInfo(formatID: "2", height: 720, vcodec: "avc1.640028", acodec: "none"),
            FormatInfo(formatID: "3", vcodec: "none", acodec: "mp4a"),
        ]
        let preferred = QualitySelection.options(from: formats, format: .compatible, codec: .vp9)
        #expect(preferred.map(\.label) == ["4K", "Audio"])
        let fallback = QualitySelection.options(from: formats, format: .compatible, codec: .av1)
        #expect(fallback.map(\.label) == ["720p", "Audio"])
        let mp4 = QualitySelection.options(from: formats, format: .highest, codec: .av1, container: .mp4)
        #expect(mp4 == fallback)
        let any = QualitySelection.options(from: formats, format: .highest, codec: .av1)
        #expect(any.map(\.label) == ["4K", "720p", "Audio"])
    }

    @Test func `a preferred video-only stream needs a separate audio track when a combined stream exists`() {
        let silent = FormatInfo(formatID: "vp4k", height: 2160, vcodec: "vp9", acodec: "none")
        let combined = FormatInfo(formatID: "clip", height: 720, vcodec: "avc1", acodec: "mp4a")
        let audio = FormatInfo(formatID: "aac", vcodec: "none", acodec: "mp4a")
        func labels(_ streams: [FormatInfo]) -> [String] {
            QualitySelection.options(from: streams, format: .compatible, codec: .vp9).map(\.label)
        }
        #expect(labels([silent, combined]) == ["720p", "Audio"])
        #expect(labels([silent, combined, audio]) == ["4K", "Audio"])
        #expect(labels([silent]) == ["4K"])
    }

    @Test(arguments: [FormatPreference.highest, .compatible])
    func `a preferred codec ranks combined and separate video streams together`(format: FormatPreference) throws {
        let formats = [
            FormatInfo(formatID: "small", height: 720, vcodec: "avc1", acodec: "none"),
            FormatInfo(formatID: "full", height: 1080, vcodec: "h264", acodec: "mp4a"),
            FormatInfo(formatID: "audio", vcodec: "none", acodec: "mp4a"),
        ]
        let options = QualitySelection.options(from: formats, format: format, codec: .h264)
        #expect(options.map(\.label) == ["1080p", "720p", "Audio"])
        let choice = try #require(options.first?.choice)
        let selector = QualitySelection.arguments(for: choice, format: format, codec: .h264)[1]
        let video = "bv*[vcodec~='(?i)^(avc1|h264)'][height<=1080]"
        #expect(selector.hasPrefix(video))
        #expect(selector.contains(video + "+ba"))
    }

    @Test func `the picker and selector both accept uppercase preferred codecs`() throws {
        let formats = [
            FormatInfo(formatID: "chosen", height: 720, vcodec: "VP9", acodec: "opus"),
            FormatInfo(formatID: "other", height: 1080, vcodec: "avc1", acodec: "mp4a"),
        ]
        let options = QualitySelection.options(from: formats, format: .compatible, codec: .vp9)
        #expect(options.map(\.label) == ["720p", "Audio"])
        let choice = try #require(options.first?.choice)
        let selector = QualitySelection.arguments(for: choice, format: .compatible, codec: .vp9)[1]
        let pattern = try #require(selector.split(separator: "'").dropFirst().first)
        #expect("VP9".range(of: String(pattern), options: .regularExpression) != nil)
        #expect("H264".range(of: String(pattern), options: .regularExpression) == nil)
    }

    @Test func `the selected preset keeps its own name even if another has the same values`() {
        let settings = AppSettings(defaults: scratch.defaults())
        settings.qualityPreset = preset
        settings.savePreset(named: "Desktop")
        settings.savePreset(named: "Travel")
        let selection = DownloadPresetSelection(name: "Travel", preset: settings.qualityPresets["Travel"])
        settings.qualityPresets["Travel"] = nil
        #expect(selection.title == "Preset · Travel")
        #expect(selection.preset == preset)
        #expect(DownloadPresetSelection(name: "Use Defaults", preset: preset).title != DownloadPresetSelection().title)
        let custom = DownloadPresetSelection(preset: preset)
        #expect(DownloadPresetSelection(name: "Custom", preset: preset).title != custom.title)
    }

    @Test func `a preferred codec above 4K still gives Ask a video default`() {
        let formats = [
            FormatInfo(formatID: "1", height: 4320, vcodec: "av01", acodec: "none"),
            FormatInfo(formatID: "2", height: 1080, vcodec: "avc1", acodec: "mp4a"),
            FormatInfo(formatID: "3", vcodec: "none", acodec: "mp4a"),
        ]
        let options = QualitySelection.options(from: formats, format: .compatible, codec: .av1)
        #expect(options.map(\.label) == ["Best", "Audio"])
        #expect(options.first?.choice == .video(maxHeight: nil))
    }

    @Test func `prefer MP4 ranks native streams and remuxes compatible MKV files`() throws {
        var preferences = preset
        preferences.container = .mp4
        preferences.codec = .automatic
        let args = preferences.arguments(for: .video(maxHeight: nil))
        #expect(args[1].hasPrefix("bv*[vcodec~="))
        #expect(args.suffix(4) == ["--merge-output-format", "mp4/mkv", "-S", "res,vext:mp4"])
        #expect(preferences.arguments(for: .video(maxHeight: 720)).suffix(2) == ["-S", "res:720,vext:mp4"])
        let json = #"{"id":"123","title":"Clip","ext":"mkv","vcodec":"avc1.64002A","acodec":"mp4a.40.2"}"#
        var metadata = try JSONDecoder().decode(VideoMetadata.self, from: Data(json.utf8))
        #expect(preferences.videoOutputArguments(for: metadata) == ["--remux-video", "mp4"])
        metadata.vcodec = "hevc"
        metadata.acodec = "aac"
        #expect(preferences.videoOutputArguments(for: metadata) == ["--remux-video", "mp4"])
        preferences.container = .automatic
        #expect(preferences.videoOutputArguments(for: metadata).isEmpty)
        preferences.container = .mkv
        #expect(preferences.videoOutputArguments(for: metadata).isEmpty)
    }

    @Test func `prefer MP4 leaves unknown and incompatible codecs alone and respects merge fallback`() {
        var preferences = preset
        preferences.container = .mp4
        var metadata = VideoMetadata(id: "123", title: "Clip", fileExtension: "webm")
        #expect(preferences.videoOutputArguments(for: metadata).isEmpty)
        metadata.vcodec = "vp9"
        metadata.acodec = "opus"
        #expect(preferences.videoOutputArguments(for: metadata).isEmpty)
        metadata.fileExtension = "mkv"
        metadata.vcodec = "h264"
        #expect(preferences.videoOutputArguments(for: metadata).isEmpty)
        metadata.acodec = "aac"
        metadata.fileExtension = "MP4"
        #expect(preferences.videoOutputArguments(for: metadata).isEmpty)
        metadata.fileExtension = "mkv"
        metadata.requestedFormats = [RequestedFormat(formatID: "video"), RequestedFormat(formatID: "audio")]
        #expect(preferences.videoOutputArguments(for: metadata).isEmpty)
    }

    /// One probe per attempt. The first download stays open until paused.
    private final class Engine: DownloadEngine {
        let probes = Mutex<[[String]]>([])
        let downloads = Mutex<[[String]]>([])

        @concurrent
        func probe(
            url _: URL,
            binaries _: YTDLPClient.Binaries,
            extraArguments: [String],
        ) async throws -> VideoMetadata {
            probes.withLock { $0.append(extraArguments) }
            return VideoMetadata(id: "clip", title: "Clip", fileExtension: "mkv", vcodec: "h264", acodec: "aac")
        }

        @concurrent
        func version(binaries _: YTDLPClient.Binaries) async -> String? { nil }

        func downloadStream(
            url _: URL, into _: URL, binaries _: YTDLPClient.Binaries, extraArguments: [String],
        ) -> AsyncThrowingStream<DownloadEvent, Error> {
            downloads.withLock { $0.append(extraArguments) }
            return AsyncThrowingStream { continuation in
                continuation.yield(.progress(downloaded: 1, total: 10, speedBytesPerSecond: 1))
            }
        }
    }

    @Test(arguments: [QualityPreference.upTo1080, .audioOnly])
    func `a one-off override survives pause and restore without changing defaults`(
        quality: QualityPreference,
    ) async throws {
        let settings = AppSettings(defaults: scratch.defaults())
        settings.downloadDirectory = scratch.folder()
        let original = settings.qualityPreset
        let engine = Engine()
        let manager = DownloadManager(
            settings: settings, client: engine,
            binaries: YTDLPClient.Binaries(ytdlp: URL(fileURLWithPath: "/bin/sh"), ffmpegDirectory: nil),
            persists: false, keepAwake: KeepAwakeTests.FakeKeepAwake(),
            network: NetworkTests.FakeNetworkPath(isMetered: false),
        )
        var override = preset
        override.quality = quality
        override.container = .mp4
        let url = try #require(URL(string: "https://example.com/clip"))
        #expect(manager.add(url: url, qualityOverride: override))
        let id = try #require(manager.items.first?.id)
        defer { manager.pause(id: id) }
        for _ in 0 ..< 200 where engine.downloads.withLock({ $0.isEmpty }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        manager.pause(id: id)
        let encoded = try JSONEncoder().encode(manager.items)
        let decoded = try JSONDecoder().decode([DownloadItem].self, from: encoded)
        let restored = try #require(DownloadManager.restored(decoded).first)
        #expect(restored.status == .paused)
        #expect(restored.qualityOverride == override)
        #expect(settings.qualityPreset == original)
        let choice = try #require(quality.choice)
        let format = override.arguments(for: choice)
        #expect(restored.run?.format == format)
        #expect(restored.run?.output.contains("192K") == (quality == .audioOnly))
        #expect(restored.run?.output.contains("--remux-video") == (quality == .upTo1080))

        settings.quality = .ask
        settings.videoCodec = .hevc
        manager.resume(id: id)
        for _ in 0 ..< 200 where engine.downloads.withLock({ $0.count < 2 }) {
            try await Task.sleep(for: .milliseconds(10))
        }
        let probes = engine.probes.withLock { $0 }
        let runs = engine.downloads.withLock { $0 }
        #expect(probes == [format, format])
        #expect(runs.count == 2)
        #expect(runs.first == runs.last)
        #expect(runs.first?.starts(with: format) == true)
    }
}
