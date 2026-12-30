@testable import Danny
import Foundation
import Testing

struct ArtworkTests {
    private let scratch = TestScratch()
    private let error = "ERROR: Postprocessing: Conversion failed!"

    @Test func `retry removes only the optional cover and can run just once`() {
        let arguments = ["-x", "--audio-format", "mp3", "--embed-thumbnail", "--embed-chapters"]
        var attempt = ArtworkAttempt()
        for line in [
            "@PP|ExtractAudio|finished", "@PP|Metadata|started", "@PP|Metadata|finished",
            "@PP|EmbedThumbnail|started", "WARNING: unable to embed using mutagen", error,
        ] {
            attempt.observe(line)
        }
        let retry = ["-x", "--audio-format", "mp3", "--embed-chapters"]
        #expect(attempt.retryArguments(for: arguments, errors: [error]) == retry)
        #expect(attempt.retryArguments(for: retry, errors: [error]) == nil)
        #expect(attempt.retryArguments(for: ["--embed-thumbnail"], errors: [error]) == nil)
        #expect(attempt.retryArguments(for: arguments, errors: [error, "ERROR: unable to download"]) == nil)
    }

    @Test(arguments: [
        ["@PP|ExtractAudio|started"],
        ["@PP|EmbedThumbnail|started"],
        ["@PP|ExtractAudio|finished", "@PP|Metadata|started"],
        ["@PP|ExtractAudio|finished", "@PP|EmbedThumbnail|started", "@PP|Metadata|started"],
        ["@PP|ExtractAudio|finished", "@PP|EmbedThumbnail|started", "@PP|EmbedThumbnail|finished"],
    ])
    func `generic conversion errors outside artwork do not retry`(progress: [String]) {
        var attempt = ArtworkAttempt()
        for line in progress + [error] {
            attempt.observe(line)
        }
        #expect(attempt.retryArguments(for: ["-x", "--embed-thumbnail"], errors: [error]) == nil)
    }

    /// Mimic a JPEG URL serving HTML. The first pass leaves an extracted
    /// file and a partial tagged copy, neither of which the retry may reuse.
    private func fakeYTDLP(in folder: URL, staging: URL, succeeds: Bool) throws -> YTDLPClient.Binaries {
        let script = """
        #!/bin/sh
        cd '\(staging.path)' || exit 1
        echo run >> '\(folder.path)/runs'
        echo '@PP|ExtractAudio|started'
        for arg in "$@"; do
            if [ "$arg" = "--embed-thumbnail" ]; then
                echo stale > 'Clip [abc].mp3'
                echo partial > 'Clip [abc].temp.mp3'
                echo stale > 'Clip [abc].mp4.part'
                echo '<html>' > 'Clip [abc].jpg'
                echo '@PP|ExtractAudio|finished'
                echo '@PP|Metadata|finished'
                echo '@PP|EmbedThumbnail|started'
                echo '\(error)' >&2
                exit 1
            fi
        done
        [ -z "$(ls -A)" ] || exit 2
        echo "FILE:$PWD/Clip [abc].mp3"
        if [ '\(succeeds)' = 'false' ]; then
            echo partial > 'Clip [abc].mp3'
            echo 'ERROR: Postprocessing: audio conversion failed' >&2
            exit 1
        fi
        echo complete > 'Clip [abc].mp3'
        echo '@PP|ExtractAudio|finished'
        """
        let executable = folder.appendingPathComponent("yt-dlp")
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        return .init(ytdlp: executable, ffmpegDirectory: nil)
    }

    @Test(arguments: [true, false])
    func `corrupt artwork retries from scratch and a failed conversion never publishes`(succeeds: Bool) async throws {
        let folder = scratch.folder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = AudioWorkspace(in: folder, id: UUID()).folder
        let binaries = try fakeYTDLP(in: folder, staging: staging, succeeds: succeeds)
        let audio = AudioOutput(format: .mp3, bitrate: .kbps192)
        let arguments = YTDLPClient.outputArguments(in: staging)
            + audio.outputArguments(sourceExtension: "mp4", thumbnail: "https://example.com/cover.jpg")
        let stream = try YTDLPClient().downloadStream(
            url: #require(URL(string: "https://example.com/clip")), into: folder, binaries: binaries,
            extraArguments: arguments,
        )
        var events: [DownloadEvent] = []
        do {
            for try await event in stream {
                events.append(event)
            }
            #expect(succeeds)
        } catch let failure as YTDLPError {
            #expect(!succeeds)
            #expect(failure.message.contains("audio conversion failed"))
        }
        let final = folder.appendingPathComponent("Clip [abc].mp3")
        let runs = try String(contentsOf: folder.appendingPathComponent("runs"), encoding: .utf8)
        #expect(runs == "run\nrun\n")
        #expect(events == (succeeds ? [.outputFile(final.path)] : []))
        #expect(!FileManager.default.fileExists(atPath: staging.path))
        if succeeds {
            #expect(try String(contentsOf: final, encoding: .utf8) == "complete\n")
        } else {
            #expect(!FileManager.default.fileExists(atPath: final.path))
        }
    }
}
