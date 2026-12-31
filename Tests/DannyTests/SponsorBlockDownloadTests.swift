@testable import Danny
import Foundation
import Testing

@MainActor
struct SponsorBlockDownloadTests {
    private let scratch = TestScratch()

    private func video(
        _ link: String = "https://www.youtube.com/watch?v=AAAAAAAAAAA", output: [String] = [],
    ) throws -> DownloadItem {
        var item = try DownloadItem(url: #require(URL(string: link)))
        item.videoID = "AAAAAAAAAAA"
        item.run = DownloadRun(directory: scratch.folder(), format: [], output: output)
        return item
    }

    @Test func `only a matching YouTube video can trigger a lookup`() throws {
        let item = try video()
        #expect(SponsorBlockMode.off.arguments(for: item).isEmpty)
        var audio = try video(output: ["-x"])
        audio.quality = .audio
        var missing = item
        missing.videoID = nil
        var changed = item
        changed.videoID = "BBBBBBBBBBB"
        let other = try video("https://www.youtube.com.example.com/watch?v=AAAAAAAAAAA")
        let cookieHost = try video("https://www.google.com/watch?v=AAAAAAAAAAA")
        let playlist = try video("https://www.youtube.com/playlist?list=example")
        for excluded in [audio, missing, changed, other, cookieHost, playlist] {
            #expect(SponsorBlockMode.skip.arguments(for: excluded).isEmpty)
            #expect(SponsorBlockMode.chapters.arguments(for: excluded).isEmpty)
        }
    }

    @Test func `only sponsor segments are requested and existing chapter flags stay unique`() throws {
        let item = try video("https://youtu.be/AAAAAAAAAAA")
        let skip = ["--sponsorblock-remove", "sponsor"]
        let mark = ["--sponsorblock-mark", "sponsor"]
        #expect(SponsorBlockMode.skip.arguments(for: item) == skip)
        #expect(SponsorBlockMode.chapters.arguments(for: item) == mark + ["--embed-chapters"])
        let chapters = try video(output: ["--embed-chapters"])
        #expect(SponsorBlockMode.skip.arguments(for: chapters) == skip)
        #expect(SponsorBlockMode.chapters.arguments(for: chapters) == mark)
    }

    @Test(arguments: [true, false])
    func `a subtitle sidecar keeps the full timeline in both enabled modes`(embed: Bool) throws {
        let chapters = embed ? ["--embed-chapters"] : []
        let item = try video(output: chapters + ["--write-subs", "--sub-langs", "en"])
        #expect(SponsorBlockMode.off.arguments(for: item).isEmpty)
        for mode in [SponsorBlockMode.skip, .chapters] {
            let arguments = chapters + mode.arguments(for: item)
            #expect(arguments.contains("--sponsorblock-mark"))
            #expect(!arguments.contains("--sponsorblock-remove"))
            #expect(arguments.count { $0 == "--embed-chapters" } == 1)
        }
    }

    @Test func `a sidecar saved before pause keeps its original timing even if the track disappears`() throws {
        var item = try video()
        item.subtitleSelection = [SubtitleTrack(language: "en", automatic: false)]
        #expect(SponsorBlockMode.skip.arguments(for: item).contains("--sponsorblock-mark"))
    }

    @Test func `a lookup cannot mask a later media failure or mistake a caption for video`() {
        var report = DownloadReport()
        _ = report.read("@PP|SponsorBlock|started", staged: false)
        _ = report.read(
            "ERROR: Preprocessing: Unable to communicate with SponsorBlock API: HTTP Error 503",
            staged: false,
        )
        _ = report.read("@P|121|121|10KiB/s|en|vtt", staged: false)
        _ = report.read("ERROR: HTTP Error 403: Forbidden", staged: false)
        #expect(!report.sponsorBlock.receivedMedia)
        #expect(report.errors == ["ERROR: HTTP Error 403: Forbidden"])
        #expect(report.sponsorBlock.retryArguments(for: ["--sponsorblock-remove", "sponsor"]) == nil)
    }

    @Test(arguments: [
        "ERROR: 'segments'", "ERROR: 'videoDuration'", "ERROR: 'actionType'",
        "ERROR: Expecting property name enclosed in double quotes: line 1 column 3 (char 2)",
        "ERROR: Expecting ',' delimiter: line 1 column 19 (char 18)",
        "ERROR: Unterminated string starting at: line 1 column 2 (char 1)",
    ])
    func `malformed responses fall back only during lookup and never hide media failures`(diagnostic: String) {
        let arguments = ["--sponsorblock-mark", "sponsor", "--embed-chapters"]
        var report = DownloadReport()
        _ = report.read("@PP|SponsorBlock|started", staged: false)
        _ = report.read(diagnostic, staged: false)
        #expect(report.errors.isEmpty)
        #expect(report.sponsorBlock.retryArguments(for: arguments) == ["--no-overwrites"])
        _ = report.read("ERROR: HTTP Error 403: Forbidden", staged: false)
        #expect(report.errors == ["ERROR: HTTP Error 403: Forbidden"])
        #expect(report.sponsorBlock.retryArguments(for: arguments) == nil)

        var finished = DownloadReport()
        _ = finished.read("@PP|SponsorBlock|started", staged: false)
        _ = finished.read("@PP|SponsorBlock|finished", staged: false)
        _ = finished.read(diagnostic, staged: false)
        #expect(finished.errors == [diagnostic])
        #expect(finished.sponsorBlock.retryArguments(for: arguments) == nil)
    }

    @Test func `protect a video or caption that appeared while paused, including Keep Both`() async throws {
        let directory = scratch.folder()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var item = try video()
        item.run = DownloadRun(
            directory: directory, format: [], output: YTDLPClient.outputArguments(in: directory, suffix: " (2)"),
        )
        try Data().write(to: directory.appendingPathComponent("Clip [AAAAAAAAAAA].mp4"))
        let cut = await item.sponsorPlan(.skip)
        #expect(cut.arguments.contains("--sponsorblock-remove"))
        #expect(cut.conflict == nil)
        let caption = directory.appendingPathComponent("Clip [AAAAAAAAAAA] (2).en.vtt")
        try Data().write(to: caption)
        let mark = await item.sponsorPlan(.skip)
        #expect(mark.arguments.contains("--sponsorblock-mark"))
        #expect(mark.conflict == nil)
        let movie = directory.appendingPathComponent("Clip [AAAAAAAAAAA] (2).mp4")
        try Data().write(to: movie)
        let conflict = await item.sponsorPlan(.skip)
        #expect(conflict.arguments.isEmpty)
        let found = try #require(conflict.conflict)
        #expect(found.resolvingSymlinksInPath() == movie.resolvingSymlinksInPath())
        #expect(item.existingFile == nil)
        let disabled = await item.sponsorPlan(.off)
        #expect(disabled.arguments.isEmpty)
        #expect(disabled.conflict == nil)
    }

    enum Response: CaseIterable, Sendable {
        case unavailable, malformed, caught, completed, unrelated, noSegments

        var diagnostic: String {
            switch self {
            case .unavailable:
                """
                ERROR: Preprocessing: Unable to communicate with SponsorBlock API: HTTP Error 503: Service Unavailable
                @P|100|100|1.00MiB/s|140
                """
            case .caught:
                "ERROR: Expecting value: line 1 column 1 (char 0)"
            case .completed:
                """
                ERROR: Preprocessing: Unable to communicate with SponsorBlock API: HTTP Error 503
                FILE:completed.mp4
                """
            case .malformed:
                """
                Traceback (most recent call last):
                  File "yt_dlp/postprocessor/sponsorblock.py", line 102, in _get_sponsor_segments
                KeyError: 'videoID'
                """
            case .unrelated:
                """
                @PP|SponsorBlock|finished
                ERROR: Unable to download video data: HTTP Error 503: Service Unavailable
                """
            case .noSegments:
                """
                [SponsorBlock] No matching segments were found in the SponsorBlock database
                @PP|SponsorBlock|finished
                """
            }
        }
    }

    /// Simulate a lookup and record each invocation. Any retry succeeds,
    /// so the assertion on invocation count catches overly broad retries.
    private func engine(in folder: URL, response: Response) throws -> YTDLPClient.Binaries {
        let script = folder.appendingPathComponent("yt-dlp")
        let executable = """
        #!/bin/sh
        here=$(dirname "$0")
        if [ "$1" = "-J" ]; then
            printf '%s\\n' "$@" > "$here/probe"
            echo '{"id":"AAAAAAAAAAA","title":"Clip"}'
            exit 0
        fi
        echo attempt >> "$here/attempts"
        if [ ! -f "$here/first" ]; then
            printf '%s\\n' "$@" > "$here/first"
            echo '@PP|SponsorBlock|started'
            cat >&2 <<'DIAGNOSTIC'
        \(response.diagnostic)
        DIAGNOSTIC
            \(response == .unavailable ? #"touch "$here/Clip [AAAAAAAAAAA].mp4""# : ":")
            \(response == .noSegments ? ":" : "exit 1")
        else
            printf '%s\\n' "$@" > "$here/retry"
            if [ -f "$here/Clip [AAAAAAAAAAA].mp4" ]; then
                echo "[download] $here/Clip [AAAAAAAAAAA].mp4 has already been downloaded"
            fi
        fi
        touch "$here/Clip [AAAAAAAAAAA].mp4"
        echo "FILE:$here/Clip [AAAAAAAAAAA].mp4"
        """
        try Data(executable.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return .init(ytdlp: script, ffmpegDirectory: folder)
    }

    @Test(arguments: Response.allCases)
    func `only a failed lookup retries once with the original media`(response: Response) async throws {
        let directory = scratch.folder()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let settings = AppSettings(defaults: scratch.defaults())
        settings.downloadDirectory = directory
        settings.sponsorBlockMode = .skip
        settings.embedVideoChapters = true
        let manager = try DownloadManager(
            settings: settings, binaries: engine(in: directory, response: response),
            persists: false, keepAwake: KeepAwakeTests.FakeKeepAwake(),
            network: NetworkTests.FakeNetworkPath(isMetered: false),
        )
        try manager.add(url: video().sourceURL)
        for _ in 0 ..< 300 where manager.activeCount > 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        let item = try #require(manager.items.first)
        func read(_ name: String) throws -> String {
            try String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8)
        }
        let probe = try read("probe")
        let first = try read("first")
        let attempts = try read("attempts").split(separator: "\n")
        #expect(!probe.contains("--sponsorblock-"))
        #expect(first.contains("--sponsorblock-remove\nsponsor\n"))
        let retried = response == .unavailable || response == .malformed || response == .caught
        #expect(attempts.count == (retried ? 2 : 1))
        if retried {
            let retry = try read("retry")
            #expect(!retry.contains("--sponsorblock-"))
            #expect(retry.contains("--embed-chapters"))
            #expect(retry.contains("--no-overwrites"))
        }
        if response == .unrelated {
            #expect(item.status == .failed)
            #expect(item.filePath == nil)
        } else if response == .completed {
            #expect(item.status == .finished)
            #expect(item.filePath == "completed.mp4")
        } else {
            #expect(item.status == .finished)
            #expect(item.filePath == directory.appendingPathComponent("Clip [AAAAAAAAAAA].mp4").path)
        }
    }
}
