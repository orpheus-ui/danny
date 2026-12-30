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
        #expect(automatic.outputArguments(sourceExtension: nil, thumbnail: "https://example.com/cover.jpg") == [
            "-x",
            "--audio-format",
            format.rawValue,
            "--embed-thumbnail",
            "--embed-chapters",
        ])
        let output = AudioOutput(format: format, bitrate: .kbps192)
        #expect(output.outputArguments(sourceExtension: "wav", thumbnail: "https://example.com/cover.png") == [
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
        let arguments = output.outputArguments(sourceExtension: "webm", thumbnail: "https://example.com/cover.webp")
        #expect(arguments == [
            "-x", "--postprocessor-args", "ExtractAudio+ffmpeg_o:-c:a copy", "--embed-thumbnail", "--embed-chapters",
        ])
    }

    @Test func `original WAV skips unsupported tags and remains a recognized audio file`() throws {
        let data = Data(#"{"id":"test","title":"Sample","ext":"WAV"}"#.utf8)
        let metadata = try JSONDecoder().decode(VideoMetadata.self, from: data)
        let output = AudioOutput(format: .original, bitrate: .automatic)
        let arguments = output.outputArguments(
            sourceExtension: metadata.fileExtension, thumbnail: "https://example.com/cover.jpg",
        )
        #expect(arguments.contains("ExtractAudio+ffmpeg_o:-c:a copy"))
        #expect(!arguments.contains("--embed-thumbnail"))
        #expect(!arguments.contains("--embed-chapters"))
        #expect(ExistingFiles.audioExtensions.contains("wav"))
    }

    @Test(arguments: AudioFormat.allCases)
    func `missing and unsupported artwork preserve chapters and audio processing`(format: AudioFormat) {
        let output = AudioOutput(format: format, bitrate: .kbps128)
        let missing = output.outputArguments(sourceExtension: "mp4")
        #expect(!missing.contains("--embed-thumbnail"))
        #expect(missing.contains("--embed-chapters"))
        #expect(missing.contains("ExtractAudio+ffmpeg_o:-c:a copy") == (format == .original))
        #expect(missing.contains("128K") == (format != .original))
        for path in ["cover.gif", "cover.AVIF", "cover", "cover.gif?fallback=cover.jpg"] {
            let arguments = output.outputArguments(sourceExtension: "mp4", thumbnail: "https://example.com/\(path)")
            #expect(arguments == missing)
        }
        let jpeg = output.outputArguments(sourceExtension: "mp4", thumbnail: "https://example.com/art.JPEG?v=1")
        #expect(jpeg.contains("--embed-thumbnail"))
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
            echo '{"id":"abc","title":"Clip","thumbnail":"https://example.com/cover.gif"}'
        else
            printf '%s\\n' "$@" > "$here/download"
            while [ "$#" -gt 0 ]; do
                if [ "$1" = "-o" ]; then
                    shift
                    dest=$(dirname "$1")
                fi
                shift
            done
            touch "$dest/Clip [abc].mp3"
            echo "FILE:$dest/Clip [abc].mp3"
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
        #expect(!download.contains("--embed-thumbnail"))
        #expect(download.contains("--embed-chapters"))
        #expect(download.contains("--ffmpeg-location\n\(directory.path)\n"))
        #expect(download.contains("[%(id)s].%(ext)s"))
    }
}
