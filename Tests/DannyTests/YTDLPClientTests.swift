@testable import Danny
import Foundation
import Testing

struct YTDLPClientTests {
    private let scratch = TestScratch()

    /// A stand-in yt-dlp that runs `script`.
    private func fakeYTDLP(_ script: String) throws -> YTDLPClient.Binaries {
        let folder = scratch.folder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let binary = folder.appendingPathComponent("yt-dlp")
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        return .init(ytdlp: binary, ffmpegDirectory: nil)
    }

    @Test func `an unsupported original audio track suggests an explicit conversion`() async throws {
        let binary = try fakeYTDLP("echo 'ERROR: Postprocessing: audio conversion failed: Conversion failed!'\nexit 1")
        let stream = try YTDLPClient().downloadStream(
            url: #require(URL(string: "https://example.com/clip")), into: scratch.folder(), binaries: binary,
            extraArguments: AudioOutput(format: .original, bitrate: .automatic).outputArguments(sourceExtension: "mp4"),
        )
        do {
            for try await _ in stream {}
            Issue.record("Expected the original audio copy to fail")
        } catch let error as YTDLPError {
            #expect(error.message.contains("MP3 or M4A"))
        }
    }

    @Test func `parses progress line`() throws {
        let event = try #require(YTDLPClient.parseProgressLine("@P|1048576|4194304|2.00MiB/s"))
        guard case let .progress(downloaded, total, speed, _) = event else {
            Issue.record("expected a progress event, got \(event)")
            return
        }
        #expect(downloaded == 1_048_576)
        #expect(total == 4_194_304)
        #expect(speed == 2_097_152.0)
    }

    @Test func `unknown total is nil`() throws {
        let event = try #require(YTDLPClient.parseProgressLine("@P|500|NA|Unknown"))
        guard case let .progress(_, total, speed, _) = event else {
            Issue.record("expected a progress event, got \(event)")
            return
        }
        #expect(total == nil)
        #expect(speed == nil)
    }

    @Test func `progress names the file being fetched`() throws {
        let event = try #require(YTDLPClient.parseProgressLine("@P|10|20|1.00KiB/s|140"))
        guard case let .progress(_, _, _, file) = event else {
            Issue.record("expected a progress event, got \(event)")
            return
        }
        #expect(file == "140")
    }

    @Test func `the plan lists each requested file`() throws {
        let json = """
        {"id": "x", "title": "t", "requested_formats": [
            {"format_id": "616", "filesize_approx": 900},
            {"format_id": "140", "filesize": 100, "filesize_approx": 120}
        ]}
        """
        let metadata = try JSONDecoder().decode(VideoMetadata.self, from: Data(json.utf8))
        #expect(metadata.plannedFiles == ["616": 900, "140": 100])
    }

    @Test(arguments: ["[download] 5.0% of 10MiB", "@P|1|2", ""])
    func `ignores non progress lines`(line: String) {
        #expect(YTDLPClient.parseProgressLine(line) == nil)
    }

    @Test(arguments: [
        ("1.5KiB/s", 1536.0),
        ("3MiB/s", 3_145_728.0),
        ("2GiB/s", 2_147_483_648.0),
        ("800kB/s", 800_000.0),
        ("12B/s", 12.0),
    ])
    func `parses speed units`(raw: String, expected: Double) {
        #expect(YTDLPClient.parseSpeed(raw) == expected)
    }

    @Test func `rejects speed without number`() {
        #expect(YTDLPClient.parseSpeed("Unknown B/s") == nil)
    }

    @Test func `a failed merge never publishes an output path`() async throws {
        let binaries = try fakeYTDLP("""
        echo '@PP|Merger|started'
        echo 'FILE:unfinished.mp4'
        echo 'ERROR: merge failed' >&2
        exec 1>&- 2>&-
        sleep 0.1
        exit 1
        """)
        let stream = try YTDLPClient().downloadStream(
            url: #require(URL(string: "https://example.com/v")), into: scratch.folder(), binaries: binaries,
        )
        do {
            for try await event in stream {
                if case .outputFile = event { Issue.record("Published an unfinished file") }
            }
            Issue.record("Expected the merge to fail")
        } catch let error as YTDLPError {
            #expect(error.message == "merge failed")
        }
    }

    @Test func `downloads request the merger's start and finish events`() {
        let arguments = YTDLPClient.downloadArguments(in: scratch.folder(), progressTemplate: "download:@P")
        let templates = zip(arguments, arguments.dropFirst()).compactMap { flag, value in
            flag == "--progress-template" ? value : nil
        }
        #expect(templates == ["download:@P", "postprocess:@PP|%(progress.postprocessor)s|%(progress.status)s"])
    }

    @Test(arguments: [true, false])
    func `only the merger signals processing and the output is reported once`(merged: Bool) async throws {
        let merge = merged ? "echo '@PP|Merger|started'\necho '@PP|Merger|finished'" : ""
        let binaries = try fakeYTDLP("""
        \(merge)
        echo '@PP|VideoRemuxer|started'
        echo '@PP|VideoRemuxer|finished'
        echo '@PP|MoveFiles|started'
        echo '@PP|MoveFiles|finished'
        echo 'FILE:clip.mp4'
        echo 'FILE:clip.mp4'
        """)
        let stream = try YTDLPClient().downloadStream(
            url: #require(URL(string: "https://example.com/v")), into: scratch.folder(), binaries: binaries,
        )
        var events: [DownloadEvent] = []
        for try await event in stream {
            events.append(event)
        }
        let phases: [DownloadEvent] = merged ? [.merging(true), .merging(false)] : []
        #expect(events == phases + [.outputFile("clip.mp4")])
    }

    /// A quick Pause and Resume: the second yt-dlp starts only once the first, which
    /// takes a moment to stop, has exited, so the two never write the same files.
    @Test(.timeLimit(.minutes(1)))
    func `a restarted download waits for the stopped yt-dlp to exit`() async throws {
        let folder = scratch.folder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let log = folder.appendingPathComponent("runs.log")
        // The stop handler is set before `start` is written, so `start` means ready.
        let slowToStop = try fakeYTDLP("""
        trap 'sleep 0.5; echo end >> "\(log.path)"; exit 0' TERM
        echo start >> '\(log.path)'
        while :; do sleep 0.1; done
        """)
        let resumed = try fakeYTDLP("""
        echo start >> '\(log.path)'
        echo 'FILE:resumed.mp4'
        """)
        let client = YTDLPClient()
        let url = try #require(URL(string: "https://example.com/watch?v=abc"))
        func lines() -> [String] {
            ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        let first = Task {
            for try await _ in client.downloadStream(url: url, into: folder, binaries: slowToStop) {}
        }
        defer { first.cancel() }
        for _ in 0 ..< 500 where lines().isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(lines() == ["start"])
        first.cancel()
        var events: [DownloadEvent] = []
        for try await event in client.downloadStream(url: url, into: folder, binaries: resumed) {
            events.append(event)
        }
        #expect(lines() == ["start", "end", "start"])
        #expect(events == [.outputFile("resumed.mp4")])
    }

    @Test func `a stalled version check is stopped and its process killed`() async throws {
        let stalled = try fakeYTDLP("exec sleep 10")
        var client = YTDLPClient()
        client.versionTimeout = .milliseconds(300)
        let start = ContinuousClock.now
        #expect(await client.version(binaries: stalled) == nil)
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    /// A yt-dlp that ignores the stop request is killed after the grace period.
    @Test func `a version check that ignores the stop is killed`() async throws {
        let stubborn = try fakeYTDLP("trap '' TERM; while :; do sleep 0.1; done")
        var client = YTDLPClient()
        client.versionTimeout = .milliseconds(300)
        let start = ContinuousClock.now
        #expect(await client.version(binaries: stubborn) == nil)
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    /// Each yt-dlp's output is read on its own: a quiet one (a cold start, a slow
    /// page) used to hold back every other one's, downloads' progress included.
    @Test func `a quiet yt-dlp doesn't hold back another one's output`() async throws {
        let quiet = try fakeYTDLP("exec sleep 10")
        // One line in two writes, ended the Windows way: lines are joined across reads.
        let answering = try fakeYTDLP(#"printf 2026.; sleep 0.1; printf '10.21\r\n'"#)
        let client = YTDLPClient()
        let waiting = Task { await client.version(binaries: quiet) }
        defer { waiting.cancel() }
        try await Task.sleep(for: .milliseconds(300))
        let start = ContinuousClock.now
        #expect(await client.version(binaries: answering) == "2026.10.21")
        #expect(ContinuousClock.now - start < .seconds(5))
    }
}

extension YTDLPClientTests {
    @Test(arguments: [true, false])
    func `audio stages its input and artwork and publishes only the completed file`(succeeds: Bool) async throws {
        let folder = scratch.folder()
        let staging = folder.appendingPathComponent(".danny-audio-\(UUID())")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let video = folder.appendingPathComponent("Clip [a：b].mp4")
        let cover = folder.appendingPathComponent("Clip [a：b].webp")
        try Data([1]).write(to: video)
        try Data([2]).write(to: cover)
        let binary = try fakeYTDLP("""
        cd '\(staging.path)' || exit 1
        touch 'Clip [a：b].webp'
        \(succeeds ? "true" : "exit 1")
        touch 'Clip [a：b].mp3'
        echo "FILE:$PWD/Clip [a：b].mp3"
        """)
        let stream = try YTDLPClient().downloadStream(
            url: #require(URL(string: "https://example.com/clip")), into: folder, binaries: binary,
            extraArguments: YTDLPClient.outputArguments(in: staging) + ["-x"],
        )
        let final = folder.appendingPathComponent("Clip [a：b].mp3")
        var events: [DownloadEvent] = []
        do {
            for try await event in stream {
                events.append(event)
            }
            #expect(succeeds)
        } catch is YTDLPError {
            #expect(!succeeds)
        }
        #expect(events == (succeeds ? [.outputFile(final.path)] : []))
        #expect(FileManager.default.fileExists(atPath: final.path) == succeeds)
        #expect(!FileManager.default.fileExists(atPath: staging.path))
        #expect(try Data(contentsOf: video) == Data([1]))
        #expect(try Data(contentsOf: cover) == Data([2]))
    }

    @Test func `audio keeps all tracks from one page when the engine repeats a path`() async throws {
        let folder = scratch.folder()
        let staging = AudioWorkspace(in: folder, id: UUID()).folder
        let binary = try fakeYTDLP("""
        cd '\(staging.path)' || exit 1
        for name in 'Track 1 [a]' 'Track 2 [b]'; do
            touch "$name.mp3"
            echo "FILE:$PWD/$name.mp3"
            echo "FILE:$PWD/$name.mp3"
        done
        """)
        let stream = try YTDLPClient().downloadStream(
            url: #require(URL(string: "https://example.com/tracks")), into: folder, binaries: binary,
            extraArguments: YTDLPClient.outputArguments(in: staging) + ["-x"],
        )
        var events: [DownloadEvent] = []
        for try await event in stream {
            events.append(event)
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(files == ["Track 1 [a].mp3", "Track 2 [b].mp3"])
        #expect(events == [.outputFile(folder.appendingPathComponent("Track 2 [b].mp3").path)])
    }

    @Test(arguments: [true, false])
    func `a late audio collision respects Keep Both or asks about the new file`(keepBoth: Bool) async throws {
        let folder = scratch.folder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = AudioWorkspace(in: folder, id: UUID()).folder
        let existing = folder.appendingPathComponent("Track [a] (2).mp3")
        try Data([1]).write(to: existing)
        try Data([2]).write(to: folder.appendingPathComponent("Track [a].mp3"))
        let binary = try fakeYTDLP("""
        cd '\(staging.path)' || exit 1
        touch 'Track [a] (2).mp3'
        echo "FILE:$PWD/Track [a] (2).mp3"
        """)
        let stream = try YTDLPClient().downloadStream(
            url: #require(URL(string: "https://example.com/track")), into: folder, binaries: binary,
            extraArguments: YTDLPClient.outputArguments(in: staging) + ["-x"] + (keepBoth ? ["--no-overwrites"] : []),
        )
        var events: [DownloadEvent] = []
        for try await event in stream {
            events.append(event)
        }
        let next = folder.appendingPathComponent("Track [a] (3).mp3")
        #expect(events == [keepBoth ? .outputFile(next.path) : .alreadyDownloaded(existing.path)])
        #expect(FileManager.default.fileExists(atPath: next.path) == keepBoth)
        #expect(try Data(contentsOf: existing) == Data([1]))
    }

    @Test(arguments: [true, false])
    func `a later failure keeps earlier completed tracks exactly once`(retryCover: Bool) async throws {
        let folder = scratch.folder()
        let staging = AudioWorkspace(in: folder, id: UUID()).folder
        let binary = try fakeYTDLP("""
        cd '\(staging.path)' || exit 1
        touch 'Track 1 [a].mp3'
        echo "TRACK:$PWD/Track 1 [a].mp3"
        for arg in "$@"; do
            if [ "$arg" = "--embed-thumbnail" ]; then
                echo '@PP|ExtractAudio|finished'
                echo '@PP|EmbedThumbnail|started'
                echo 'ERROR: Postprocessing: Conversion failed!'
                exit 1
            fi
        done
        touch 'Track 2 [b].mp3'
        if [ '\(retryCover)' = 'true' ]; then
            echo "TRACK:$PWD/Track 2 [b].mp3"
        else
            echo 'ERROR: Audio conversion failed'
            exit 1
        fi
        """)
        let args = YTDLPClient.outputArguments(in: staging) + ["-x"] + (retryCover ? ["--embed-thumbnail"] : [])
        let stream = try YTDLPClient().downloadStream(
            url: #require(URL(string: "https://example.com/tracks")), into: folder, binaries: binary,
            extraArguments: args,
        )
        var events: [DownloadEvent] = []
        do {
            for try await event in stream {
                events.append(event)
            }
            #expect(retryCover)
        } catch is YTDLPError {
            #expect(!retryCover)
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        #expect(files == (retryCover ? ["Track 1 [a].mp3", "Track 2 [b].mp3"] : ["Track 1 [a].mp3"]))
        #expect(events.count == (retryCover ? 1 : 0))
    }
}
