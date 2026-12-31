@testable import Danny
import Darwin
import Foundation
import Testing

struct DownloadProcessTests {
    private let scratch = TestScratch()

    /// The parent exits on TERM even when the helper ignores it. A resumed
    /// download checks for the old writer before touching the same output.
    private func engine(in folder: URL, stubborn: Bool) throws -> YTDLPClient.Binaries {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        func script(_ name: String, _ body: String) throws {
            let url = folder.appendingPathComponent(name)
            try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        try script("ffmpeg", """
        trap '' HUP
        \(stubborn ? "trap '' TERM" : ":")
        echo "$$" > helper.pid
        exec /bin/sleep 12
        """)
        try script("yt-dlp", """
        cd "${0%/*}" || exit 1
        if [ -f helper.pid ]; then
            if kill -0 "$(cat helper.pid)" 2>/dev/null; then
                echo 'ERROR: FFmpeg is still writing'
                exit 1
            fi
            echo 'FILE:resumed.mp4'
            exit 0
        fi
        trap 'exit 0' TERM
        ./ffmpeg &
        wait "$!"
        """)
        return .init(ytdlp: folder.appendingPathComponent("yt-dlp"), ffmpegDirectory: folder)
    }

    @Test(arguments: [false, true])
    func `cancellation stops only the current download's helpers before resume`(stubborn: Bool) async throws {
        let folder = scratch.folder()
        let binaries = try engine(in: folder, stubborn: stubborn)
        let unrelated = Process()
        unrelated.executableURL = URL(fileURLWithPath: "/bin/sleep")
        unrelated.arguments = ["15"]
        try unrelated.run()
        defer { if unrelated.isRunning { unrelated.terminate() } }

        let client = YTDLPClient()
        let url = try #require(URL(string: "https://example.com/clip"))
        let first = Task {
            for try await _ in client.downloadStream(
                url: url, into: folder, binaries: binaries, extraArguments: ["--download-sections", "*1-3"],
            ) {}
        }
        defer { first.cancel() }
        let marker = folder.appendingPathComponent("helper.pid")
        func helperID() -> pid_t? {
            let text = try? String(contentsOf: marker, encoding: .utf8)
            return text.flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        for _ in 0 ..< 500 where helperID() == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        let helper = try #require(helperID())
        try #require(helper > 1 && kill(helper, 0) == 0)

        let start = ContinuousClock.now
        first.cancel()
        var events: [DownloadEvent] = []
        for try await event in client.downloadStream(
            url: url, into: folder, binaries: binaries, extraArguments: ["--download-sections", "*1-3"],
        ) {
            events.append(event)
        }
        #expect(ContinuousClock.now - start < .seconds(5))
        #expect(events == [.outputFile("resumed.mp4")])
        #expect(kill(helper, 0) == -1)
        #expect(unrelated.isRunning)
    }
}
