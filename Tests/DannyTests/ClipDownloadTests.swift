@testable import Danny
import Foundation
import Testing

@MainActor
struct ClipDownloadTests {
    private let scratch = TestScratch()
    private let folder: URL
    private let url: URL
    private let clip: ClipRange

    init() throws {
        folder = scratch.folder()
        url = try #require(URL(string: "https://www.youtube.com/watch?v=AAAAAAAAAAA"))
        clip = try #require(ClipRange(start: "1.5", end: "5"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    /// The fake records each phase. Audio writes into the run's workspace, just as
    /// the real extractor does before Danny moves the track to its final location.
    private func manager(
        metadata: String = """
        {"id":"AAAAAAAAAAA","title":"Example","duration":5,"url":"https://example.com/stream.mp4","filesize_approx":100000,
         "subtitles":{"en":[{"ext":"vtt"}]},"automatic_captions":{"fr":[{"ext":"vtt"}]}}
        """,
        metered: Bool = false,
        history: URL? = nil,
    ) throws -> DownloadManager {
        let script = folder.appendingPathComponent("yt-dlp")
        let executable = """
        #!/bin/sh
        here=$(dirname "$0")
        if [ "$1" = "-J" ]; then
            printf '%s\\n' "$@" > "$here/probe"
            cat "$here/metadata"
            exit 0
        fi
        printf '%s\\n' "$@" > "$here/download"
        ext=mp4
        while [ "$#" -gt 0 ]; do
            case "$1" in
                -o) shift; dest=$(dirname "$1") ;;
                -x) ext=mp3 ;;
            esac
            shift
        done
        file="$dest/Example [AAAAAAAAAAA clip-1500-5000].$ext"
        touch "$file"
        echo "FILE:$file"
        """
        try Data(metadata.utf8).write(to: folder.appendingPathComponent("metadata"))
        try Data(executable.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let settings = AppSettings(defaults: scratch.defaults())
        settings.downloadDirectory = folder
        settings.downloadsOnlyOnWiFi = true
        settings.quality = .upTo720
        settings.audioFormat = .mp3
        settings.sponsorBlockMode = .skip
        settings.askForSubtitles = true
        settings.embedVideoChapters = true
        let manager = DownloadManager(
            settings: settings, binaries: .init(ytdlp: script, ffmpegDirectory: folder),
            persists: history != nil, keepAwake: KeepAwakeTests.FakeKeepAwake(),
            network: NetworkTests.FakeNetworkPath(isMetered: metered), historyURL: history,
        )
        manager.checkClipIndex = { url in #expect(url.host() == "example.com") }
        return manager
    }

    private func read(_ name: String) throws -> String {
        try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
    }

    private func exists(_ name: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
    }

    private func settle(until done: () -> Bool) async throws {
        for _ in 0 ..< 300 where !done() {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(done())
    }

    @Test func `every selector fallback is restricted to direct HTTP media exactly once`() {
        let direct = "[protocol~='^https?$'][ext~='^(mp4|m4a)$']"
        #expect(clip.selection([]) == ["-f", "(bv*+ba/b/ba)" + direct])
        for selector in ["ba/b", "bv*[height<=720]+ba/b[height<=720]/bv*+ba/b"] {
            let arguments = ["-f", selector, "-S", "res:720"]
            let filtered = clip.selection(arguments)
            #expect(filtered == ["-f", "(\(selector))" + direct, "-S", "res:720"])
            #expect(clip.selection(filtered) == filtered)
        }
        #expect(clip.failureMessage("Requested format is not available") == ClipRange.unsupported)
        #expect(clip.failureMessage("FFmpeg exited with code 1") == ClipRange.unsupported)
        #expect(clip.failureMessage("Sign in") == "Sign in")
    }

    @Test func `a clip cannot bypass a SOCKS proxy or the download speed cap`() throws {
        let section = clip.arguments
        #expect(throws: YTDLPError.self) {
            try ClipRange.checkTransport(section + ["--proxy", "socks5://localhost:1234"])
        }
        #expect(throws: YTDLPError.self) {
            try ClipRange.checkTransport(section + ["--limit-rate", "500"])
        }
        try ClipRange.checkTransport(section)
        try ClipRange.checkTransport(["--limit-rate", "500"])
    }

    @Test func `a clip requires FFmpeg even when the video duration is valid`() {
        let metadata = VideoMetadata(id: "one", title: "Example", duration: 5)
        #expect(throws: YTDLPError.self) { try clip.validate(metadata, hasFFmpeg: false) }
    }

    @Test func `only identical ranges block a duplicate and a clip never replaces a collection download`() throws {
        let manager = try manager(metered: true)
        let short = try #require(URL(string: "https://youtu.be/AAAAAAAAAAA"))
        let same = try #require(ClipRange(start: "00:01.500", end: "00:05"))
        let other = try #require(ClipRange(start: "1.501", end: "5"))
        try #require(manager.add(url: url, clip: clip))
        let id = try #require(manager.items.first?.id)
        manager.updateItem(id) { $0.videoID = "AAAAAAAAAAA" }
        let entry = CollectionEntry(id: "AAAAAAAAAAA", title: "Example", url: url)
        #expect(manager.collectionItems([entry], preset: nil, skipFinished: true).count == 1)
        #expect(!manager.add(url: short, clip: same))
        #expect(manager.add(url: short, clip: other))
        #expect(manager.add(url: short))
        #expect(!manager.add(url: url))
        #expect(manager.items.count == 3)
    }

    @Test(arguments: FilenameTemplate.allCases)
    func `all file templates keep the range inside the ID before a copy number`(template: FilenameTemplate) {
        let output = YTDLPClient.outputArguments(in: folder, template: template, suffix: " (2)", clip: clip)
        #expect(output.last?.hasSuffix("[%(id)s clip-1500-5000] (2).%(ext)s") == true)
        #expect(YTDLPClient.outputArguments(in: folder, template: template).last?.hasSuffix("[%(id)s].%(ext)s") == true)
    }

    @Test func `cancelling removes only the selected clip’s partials`() async throws {
        let manager = try manager(metered: true)
        let full = "Example [AAAAAAAAAAA].mp4.part"
        let other = "Example [AAAAAAAAAAA clip-1501-5000].mp4.part"
        let part = "Example [AAAAAAAAAAA clip-1500-5000].mp4.part"
        let finished = "Example [AAAAAAAAAAA clip-1500-5000].mp4"
        let edit = "Example [AAAAAAAAAAA clip-1500-5000].edited.mp4"
        for name in [full, other, part, finished, edit] {
            try Data().write(to: folder.appendingPathComponent(name))
        }
        try #require(manager.add(url: url))
        try #require(manager.add(url: url, clip: clip))
        for item in manager.items {
            manager.updateItem(item.id) { $0.videoID = "AAAAAAAAAAA" }
        }
        let selected = try #require(manager.items.first { $0.clip == clip })
        let marker = try #require(selected.outputID)
        #expect(marker == "AAAAAAAAAAA clip-1500-5000")
        #expect(ExistingFiles.find(id: marker, audio: false, in: folder)?.lastPathComponent == finished)
        #expect(ExistingFiles.find(id: "AAAAAAAAAAA", audio: false, in: folder) == nil)
        manager.cancel(id: selected.id)
        try await settle { !exists(part) }
        #expect(exists(full))
        #expect(exists(other))
        #expect(exists(finished))
        #expect(exists(edit))
    }

    @Test(arguments: [false, true])
    func `video and audio clip only the download and never request full timeline extras`(audio: Bool) async throws {
        let manager = try manager()
        let ext = audio ? "mp3" : "mp4"
        let full = folder.appendingPathComponent("Example [AAAAAAAAAAA].\(ext)")
        try Data("original".utf8).write(to: full)
        if audio { manager.settings.quality = .audioOnly }
        try #require(manager.add(url: url, clip: clip))
        try await settle { manager.activeCount == 0 }
        let item = try #require(manager.items.first)
        #expect(item.status == .finished)
        #expect(item.totalBytes == nil)
        let name = "Example [AAAAAAAAAAA clip-1500-5000].\(ext)"
        let original = try read(full.lastPathComponent)
        #expect(original == "original")
        #expect(item.filePath == folder.appendingPathComponent(name).path)
        #expect(exists(name))
        let probe = try read("probe")
        let download = try read("download")
        for arguments in [probe, download] {
            #expect(arguments.contains("[protocol~='^https?$'][ext~='^(mp4|m4a)$']"))
            #expect(arguments.contains(audio ? "(ba/b)" : "[height<=720]"))
            for flag in ["--write-subs", "--write-auto-subs", "--sub-langs", "--sponsorblock-", "--embed-chapters"] {
                #expect(!arguments.contains(flag))
            }
        }
        #expect(!probe.contains("--download-sections"))
        #expect(!probe.contains("--downloader-args"))
        #expect(download.contains("--download-sections\n*1.5-5\n"))
        #expect(download.contains("--downloader-args\nffmpeg_i:-seekable 1\n"))
        #expect(download.contains("id = 'AAAAAAAAAAA'"))
        #expect(download.contains("-abort_on empty_output+empty_output_stream -map_chapters -1"))
        #expect(download.contains("[%(id)s clip-1500-5000].%(ext)s"))
    }

    @Test func `an empty section result never marks a clip finished`() async throws {
        let manager = try manager(metered: true)
        try #require(manager.add(url: url, clip: clip))
        let id = try #require(manager.items.first?.id)
        await manager.finish(itemID: id, path: nil)
        #expect(manager.items.first?.status == .failed)
        #expect(manager.items.first?.errorMessage == ClipRange.unsupported)
    }

    @Test(arguments: [
        (#"{"id":"one","title":"Short","duration":4.999}"#, "ends after"),
        (#"{"id":"one","title":"Unknown"}"#, "known duration"),
        (#"{"id":"one","title":"Live","duration":120,"is_live":true}"#, "Live"),
        (#"{"_type":"playlist","title":"Many","entries":[]}"#, "single video"),
    ])
    func `invalid sources stop after probing and never offer a collection`(
        metadata: String,
        reason: String,
    ) async throws {
        let manager = try manager(metadata: metadata)
        try #require(manager.add(url: url, clip: clip))
        try await settle { manager.activeCount == 0 }
        let item = try #require(manager.items.first)
        #expect(item.status == .failed)
        #expect(item.errorMessage?.contains(reason) == true)
        #expect(item.filePath == nil)
        #expect(manager.collections.isEmpty)
        #expect(exists("probe"))
        #expect(!exists("download"))
    }

    @Test func `clip choices omit manifests and full download sizes`() throws {
        var metadata = VideoMetadata(id: "one", title: "Example", formats: [
            FormatInfo(formatID: "one", transport: "https", fileExtension: "mp4", height: 720, filesize: 123),
            FormatInfo(formatID: "two", transport: "m3u8_native", height: 1080, filesize: 456),
            FormatInfo(formatID: "three", transport: "https", fileExtension: "webm", height: 1080),
        ])
        metadata.restrictToClipFormats()
        let choices = try #require(metadata.formats)
        #expect(choices.map(\.height) == [720])
        #expect(choices.first?.size == nil)
    }

    @Test func `a paused clip cannot be resumed against a different video`() async throws {
        let history = folder.appendingPathComponent("history.json")
        var item = DownloadItem(url: url)
        item.clip = clip
        item.status = .paused
        item.videoID = "BBBBBBBBBBB"
        try #require(PersistenceStore.save([item], to: history))
        let manager = try manager(history: history)
        manager.resume(id: item.id)
        try await settle { manager.activeCount == 0 }
        #expect(manager.items.first?.status == .failed)
        #expect(manager.items.first?.videoID == "BBBBBBBBBBB")
        #expect(!exists("download"))
    }

    @Test func `resume restores the range and checks it against the latest duration`() async throws {
        let history = folder.appendingPathComponent("history.json")
        var item = DownloadItem(url: url)
        item.clip = clip
        item.status = .paused
        item.videoID = "AAAAAAAAAAA"
        item.run = DownloadRun(
            directory: folder, format: clip.selection(["-f", "b"]),
            output: YTDLPClient.outputArguments(in: folder, clip: clip),
        )
        try #require(PersistenceStore.save([item], to: history))
        let manager = try manager(
            metadata: #"{"id":"AAAAAAAAAAA","title":"Shorter now","duration":4}"#, history: history,
        )
        #expect(manager.items.first?.clip == clip)
        #expect(manager.items.first?.status == .paused)
        manager.resume(id: item.id)
        try await settle { manager.activeCount == 0 }
        #expect(manager.items.first?.status == .failed)
        #expect(manager.items.first?.errorMessage?.contains("ends after") == true)
        let probe = try read("probe")
        #expect(probe.contains("-f\n(b)[protocol~='^https?$'][ext~='^(mp4|m4a)$']\n"))
        #expect(!exists("download"))
    }
}
