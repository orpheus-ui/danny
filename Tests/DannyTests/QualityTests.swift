@testable import Danny
import Foundation
import Testing

struct QualityTests {
    private let scratch = TestScratch()

    private func video(_ id: String, _ height: Int, _ vcodec: String, size: Int64) -> FormatInfo {
        FormatInfo(formatID: id, height: height, vcodec: vcodec, acodec: "none", filesize: size)
    }

    private let audio = FormatInfo(formatID: "140", height: nil, vcodec: "none", acodec: "mp4a.40.2", filesize: 10)

    /// A typical YouTube list: 4K and 1440p only in VP9, H.264 up to 1080p.
    private var youtube: [FormatInfo] {
        [
            video("313", 2160, "vp9", size: 4000), video("271", 1440, "vp9", size: 2000),
            video("137", 1080, "avc1.640028", size: 900), video("248", 1080, "vp9", size: 800),
            video("136", 720, "avc1.4d401f", size: 400), audio,
        ]
    }

    @Test
    func `plays everywhere offers only heights that come in compatible codecs`() {
        let options = QualitySelection.options(from: youtube, format: .compatible)
        #expect(options.map(\.label) == ["1080p", "720p", "Audio"])
        #expect(options.first?.bytes == 910)
    }

    @Test
    func `highest quality offers every height`() {
        let options = QualitySelection.options(from: youtube, format: .highest)
        #expect(options.map(\.label) == ["4K", "1440p", "1080p", "720p", "Audio"])
        #expect(options.first?.bytes == 4010)
    }

    @Test
    func `a site with no compatible video still gets options`() {
        let formats = [video("1", 1080, "vp9", size: 100), audio]
        #expect(QualitySelection.options(from: formats, format: .compatible).map(\.label) == ["1080p", "Audio"])
    }

    @Test
    func `a combined stream can supply audio without a separate audio track`() {
        var combined = video("18", 360, "avc1", size: 500)
        combined.acodec = "mp4a.40.2"
        let options = QualitySelection.options(from: [combined], format: .compatible)
        #expect(options.map(\.label) == ["360p", "Audio"])
        #expect(options.last?.choice == .audio)
        #expect(options.last?.bytes == nil)
    }

    @Test(arguments: [nil, 4320] as [Int?])
    func `the picker keeps video first even without a standard height`(height: Int?) {
        let stream = FormatInfo(formatID: "combined", height: height, vcodec: "avc1", acodec: "mp4a")
        let options = QualitySelection.options(from: [stream], format: .compatible)
        #expect(options.map(\.choice) == [.video(maxHeight: nil), .audio])
    }

    @Test
    func `a direct MP4 with unknown codecs offers video and audio`() throws {
        let probe = #"{"format_id":"mp4","ext":"mp4","vcodec":null}"#
        let stream = try JSONDecoder().decode(FormatInfo.self, from: Data(probe.utf8))
        let options = QualitySelection.options(from: [stream], format: .compatible)
        #expect(options.map(\.choice) == [.video(maxHeight: nil), .audio])
        #expect(options.last?.bytes == nil)
    }

    @Test
    func `a file extension cannot override an explicitly missing codec`() throws {
        let probe = #"""
        [
            {"format_id":"silent","ext":"mp4","vcodec":"h264","acodec":"none"},
            {"format_id":"audio","ext":"mp4","vcodec":"none","acodec":"aac"},
            {"format_id":"images","ext":"mhtml"}
        ]
        """#
        let streams = try JSONDecoder().decode([FormatInfo].self, from: Data(probe.utf8))
        #expect(streams.map(\.hasVideo) == [true, false, false])
        #expect(streams.map(\.hasAudio) == [false, true, false])
    }

    @Test
    func `an audio-only stream with an unspecified codec can supply the preferred video`() throws {
        let json = #"""
        [
            {"format_id":"high","height":2160,"vcodec":"vp9","acodec":"none"},
            {"format_id":"low","height":1080,"vcodec":"avc1","acodec":"mp4a"},
            {"format_id":"audio","vcodec":"none","filesize":20},
            {"format_id":"images","vcodec":"none","acodec":"none","filesize":100}
        ]
        """#
        let streams = try JSONDecoder().decode([FormatInfo].self, from: Data(json.utf8))
        let options = QualitySelection.options(from: streams, format: .highest, codec: .vp9)
        #expect(options.map(\.label) == ["4K", "Audio"])
        #expect(options.last?.bytes == 20)
    }

    @Test
    func `video arguments cap the height and prefer compatible codecs`() {
        let arguments = QualitySelection.arguments(for: .video(maxHeight: 1080), format: .compatible)
        let selector = arguments[1]
        #expect(arguments[0] == "-f")
        let video = "[vcodec~='(?i)^(avc1|h264|hvc1|hev1|h265)'][height<=1080]"
        #expect(selector.hasPrefix("bv*\(video)[acodec~='^(none$|mp4a)']+ba[acodec^=mp4a]/"
                + "b\(video)[acodec^=mp4a]/"))
        #expect(selector.hasSuffix("/bv*+ba/b"))
        #expect(arguments.dropFirst(2).prefix(2) == ["--merge-output-format", "mp4/mkv"])
        #expect(arguments.contains("--remux-video"))
    }

    /// With nothing under the cap, the closest height above it wins, not the largest.
    @Test
    func `a height cap sorts the fallback by closeness to the cap`() {
        let arguments = QualitySelection.arguments(for: .video(maxHeight: 480), format: .highest)
        #expect(arguments.suffix(2) == ["-S", "res:480"])
    }

    @Test
    func `best has no height cap and no repeated fallback`() {
        let arguments = QualitySelection.arguments(for: .video(maxHeight: nil), format: .highest)
        #expect(arguments == ["-f", "bv*+ba/b", "--merge-output-format", "mp4/mkv"])
    }

    @Test
    func `the audio probe prefers AAC for compatible downloads and never converts`() {
        #expect(QualitySelection.arguments(for: .audio, format: .compatible)
            == ["-f", "ba[acodec^=mp4a]/ba/b"])
        #expect(QualitySelection.arguments(for: .audio, format: .highest) == ["-f", "ba/b"])
    }

    /// A page with only combined audio and video (a direct MP4 link) still gives audio:
    /// the selector falls back to the combined stream and `-x` extracts its audio.
    @Test
    func `audio falls back to a combined stream`() {
        for format in [FormatPreference.compatible, .highest] {
            let arguments = QualitySelection.arguments(for: .audio, format: format)
            #expect(arguments[1].hasSuffix("/b"))
        }
    }

    @Test
    func `every preference but ask makes a choice`() {
        #expect(QualityPreference.allCases.filter { $0.choice == nil } == [.ask])
        #expect(QualityPreference.upTo720.choice == .video(maxHeight: 720))
    }

    @Test
    func `the best quality starts at the deadline without a visible picker`() async throws {
        let settings = AppSettings(defaults: scratch.defaults())
        settings.downloadDirectory = scratch.folder()
        settings.quality = .ask
        settings.format = .compatible
        // Park the card until the probe's options are supplied. No view drives the deadline.
        settings.downloadsOnlyOnWiFi = true
        let engine = NetworkTests.RecordingEngine()
        let manager = DownloadManager(
            settings: settings, client: engine,
            binaries: YTDLPClient.Binaries(ytdlp: URL(fileURLWithPath: "/bin/sh"), ffmpegDirectory: nil),
            persists: false, keepAwake: KeepAwakeTests.FakeKeepAwake(),
            network: NetworkTests.FakeNetworkPath(isMetered: true),
        )
        try manager.add(url: #require(URL(string: "https://example.com/watch?v=abc")))
        let id = try #require(manager.items.first?.id)
        let metadata = VideoMetadata(id: "abc", title: "Clip", formats: youtube)
        #expect(manager.qualityChoice(for: id, metadata: metadata, wait: 0.05) == nil)
        #expect(manager.items.first?.status == .choosing)
        let deadline = try #require(manager.items.first?.choiceDeadline)
        settings.downloadsOnlyOnWiFi = false
        for _ in 0 ..< 200 where manager.items.first?.status != .finished {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(Date.now >= deadline)
        #expect(manager.items.first?.status == .finished)
        #expect(manager.items.first?.quality == .video(maxHeight: 1080))
        #expect(manager.items.first?.choiceDeadline == nil)
        #expect(engine.arguments.withLock { $0.count } == 1)
    }
}
