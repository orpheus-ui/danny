@testable import Danny
import Foundation
import Testing

struct AudioOutputTests {
    private let scratch = TestScratch()

    @Test(arguments: [(FormatPreference.compatible, AudioFormat.m4a), (.highest, .original)])
    func `legacy audio preferences migrate once`(video: FormatPreference, audio: AudioFormat) {
        let defaults = scratch.defaults()
        defaults.set("audioOnly", forKey: "quality")
        defaults.set(video.rawValue, forKey: "format")
        let settings = AppSettings(defaults: defaults)
        #expect(settings.quality == .audioOnly)
        #expect(settings.audioOutput == AudioOutput(format: audio, bitrate: .automatic))
        settings.format = video == .compatible ? .highest : .compatible
        #expect(AppSettings(defaults: defaults).audioFormat == audio)
        settings.audioFormat = .mp3
        settings.audioBitrate = .kbps256
        #expect(AppSettings(defaults: defaults).audioOutput == AudioOutput(format: .mp3, bitrate: .kbps256))
    }

    @Test(arguments: [AudioFormat.mp3, .m4a])
    func `only an explicit conversion bitrate requests an encoder setting`(format: AudioFormat) {
        let automatic = AudioOutput(format: format, bitrate: .automatic)
        #expect(automatic.outputArguments(sourceExtension: nil) == [
            "-x",
            "--audio-format",
            format.rawValue,
            "--embed-thumbnail",
            "--embed-chapters",
        ])
        let output = AudioOutput(format: format, bitrate: .kbps192)
        #expect(output.outputArguments(sourceExtension: "wav") == [
            "-x",
            "--audio-format",
            format.rawValue,
            "--audio-quality",
            "192K",
            "--embed-thumbnail",
            "--embed-chapters",
        ])
    }

    @Test func `original audio ignores a saved conversion bitrate`() {
        let output = AudioOutput(format: .original, bitrate: .kbps320)
        #expect(output.selection == ["-f", "ba/b"])
        #expect(output.outputArguments(sourceExtension: "webm") == ["-x", "--embed-thumbnail", "--embed-chapters"])
    }

    @Test func `original WAV skips unsupported tags and remains a recognized audio file`() throws {
        let data = Data(#"{"id":"test","title":"Sample","ext":"WAV"}"#.utf8)
        let metadata = try JSONDecoder().decode(VideoMetadata.self, from: data)
        let output = AudioOutput(format: .original, bitrate: .automatic)
        #expect(output.outputArguments(sourceExtension: metadata.fileExtension) == ["-x"])
        #expect(ExistingFiles.audioExtensions.contains("wav"))
    }

    /// The executable stands in for yt-dlp. It records each phase's actual
    /// arguments and prints the final path after extracting a combined file.
    @Test func `extraction runs only on download and the card takes the converted filename`() async throws {
        let directory = scratch.folder()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let script = directory.appendingPathComponent("yt-dlp")
        let executable = """
        #!/bin/sh
        here=$(dirname "$0")
        if [ "$1" = "-J" ]; then
            printf '%s\\n' "$@" > "$here/probe"
            echo '{"id":"abc","title":"Clip","formats":[{"format_id":"18","vcodec":"avc1","acodec":"mp4a"}]}'
        else
            printf '%s\\n' "$@" > "$here/download"
            echo "FILE:$here/Clip [abc].mp3"
        fi
        """
        try Data(executable.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let settings = AppSettings(defaults: scratch.defaults())
        settings.downloadDirectory = directory
        settings.quality = .audioOnly
        settings.audioFormat = .mp3
        settings.audioBitrate = .kbps192
        let manager = DownloadManager(
            settings: settings, binaries: .init(ytdlp: script, ffmpegDirectory: directory),
            persists: false, keepAwake: KeepAwakeTests.FakeKeepAwake(),
            network: NetworkTests.FakeNetworkPath(isMetered: false),
        )
        try manager.add(url: #require(URL(string: "https://example.com/movie")))
        for _ in 0 ..< 200 where manager.items.first?.status.isActive == true {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(manager.items.first?.status == .finished)
        #expect(manager.items.first?.filePath == directory.appendingPathComponent("Clip [abc].mp3").path)
        let probe = try String(contentsOf: directory.appendingPathComponent("probe"), encoding: .utf8)
        let download = try String(contentsOf: directory.appendingPathComponent("download"), encoding: .utf8)
        #expect(probe.contains("-f\nba/b\n"))
        #expect(!probe.contains("-x\n"))
        #expect(!probe.contains("--embed-"))
        #expect(download.contains("-f\nba/b\n"))
        #expect(download.contains("-x\n--audio-format\nmp3\n--audio-quality\n192K\n"))
        #expect(download.contains("--ffmpeg-location\n\(directory.path)\n"))
        #expect(download.contains("[%(id)s].%(ext)s"))
    }
}
