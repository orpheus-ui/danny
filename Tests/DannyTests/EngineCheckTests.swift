@testable import Danny
import Foundation
import Testing

/// Settings' Check Now fetches yt-dlp on demand; the launch check follows the setting.
@MainActor
struct EngineCheckTests {
    private let scratch = TestScratch()

    private func manager(
        keepsCurrent: Bool, client: any DownloadEngine = ExistingFileTests.FakeEngine(),
        binaries: YTDLPClient.Binaries = .init(ytdlp: URL(fileURLWithPath: "/bin/sh"), ffmpegDirectory: nil),
    ) -> DownloadManager {
        let settings = AppSettings(defaults: scratch.defaults())
        settings.keepsEngineCurrent = keepsCurrent
        return DownloadManager(settings: settings, client: client, binaries: binaries, persists: false)
    }

    /// A fake GitHub whose latest release is 2026.09.01, installing into a scratch folder.
    private func updater() -> YTDLPUpdater {
        let binary = Data("#!/bin/sh\necho 2026.09.01\n".utf8)
        var updater = YTDLPUpdater()
        updater.directory = scratch.folder()
        updater.fetch = { url in
            switch url.lastPathComponent {
            case "latest": return Data(#"{"tag_name": "2026.09.01"}"#.utf8)
            case "SHA2-256SUMS": return Data("\(YTDLPUpdater.sha256(binary))  yt-dlp_macos\n".utf8)
            case "SHA2-256SUMS.sig": return Data()
            case "yt-dlp_macos": return binary
            default: throw URLError(.fileDoesNotExist)
            }
        }
        updater.versionOf = { _ in "2026.09.01" }
        updater.isSigned = { _, _ in true }
        return updater
    }

    @Test func `check now runs even when automatic updates are off`() async {
        let manager = manager(keepsCurrent: false)
        await manager.checkEngine(with: updater(), manual: true)
        #expect(manager.engineCheck?.outcome == .updated("2026.09.01"))
        #expect(manager.engineCheck?.installedVersion == "2026.09.01")
        #expect(manager.isCheckingEngine == false)
    }

    @Test func `the launch check waits for the setting`() async {
        let manager = manager(keepsCurrent: false)
        await manager.checkEngine(with: updater())
        #expect(manager.engineCheck == nil)
    }

    private func engine(_ script: String) throws -> YTDLPClient.Binaries {
        let folder = scratch.folder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let binary = folder.appendingPathComponent("yt-dlp")
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        return YTDLPClient.Binaries(ytdlp: binary, ffmpegDirectory: folder)
    }

    @Test(arguments: [true, false])
    func `opening settings reuses the successful local version even when GitHub is offline`(online: Bool) async throws {
        let binaries = try engine("""
        echo probe >> "$0.runs"
        [ "$(wc -l < "$0.runs")" -eq 1 ] || exit 1
        echo 2026.09.01
        """)
        let manager = manager(keepsCurrent: true, client: YTDLPClient(), binaries: binaries)
        var check = updater()
        if !online { check.fetch = { _ in throw URLError(.notConnectedToInternet) } }
        await manager.checkEngine(with: check)
        if online { #expect(manager.engineCheck?.outcome == .current("2026.09.01")) }
        #expect(await manager.toolVersions() == "yt-dlp 2026.09.01 · ffmpeg found")
        let runs = binaries.ytdlp.appendingPathExtension("runs")
        #expect(try String(contentsOf: runs, encoding: .utf8) == "probe\n")
    }

    @Test func `a failed version read is different from an absent binary`() async {
        let installed = manager(keepsCurrent: false)
        #expect(await installed.toolVersions() == "yt-dlp unavailable · ffmpeg missing")
        let missing = manager(keepsCurrent: false, binaries: .missing)
        #expect(await missing.toolVersions() == "yt-dlp not found · ffmpeg missing")
        #expect(!YTDLPClient.Binaries.missing.hasYTDLP)
    }

    @Test func `an engine replaced at the same path invalidates the previous version`() async throws {
        let binaries = try engine("echo 2026.09.01")
        let manager = manager(keepsCurrent: true, client: YTDLPClient(), binaries: binaries)
        await manager.checkEngine(with: updater())
        let newer = try engine("echo 2026.10.01")
        try #require(rename(newer.ytdlp.path, binaries.ytdlp.path) == 0)
        #expect(await manager.toolVersions() == "yt-dlp 2026.10.01 · ffmpeg found")
    }

    @Test func `a settings task cancelled during a version probe cannot publish a status`() async throws {
        let binaries = try engine("""
        echo ready > "$0.started"
        exec sleep 10
        """)
        let manager = manager(keepsCurrent: false, client: YTDLPClient(), binaries: binaries)
        let started = binaries.ytdlp.appendingPathExtension("started")
        let status = Task { await manager.toolVersions() }
        defer { status.cancel() }
        for _ in 0 ..< 500 where !FileManager.default.fileExists(atPath: started.path) {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(FileManager.default.fileExists(atPath: started.path))
        status.cancel()
        #expect(await status.value == nil)
        #expect(manager.isSafeToUpdate)
    }

    @Test func `settings wait for an engine check in progress`() async {
        let manager = manager(keepsCurrent: true)
        let fetching = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()
        var check = updater()
        check.fetch = { _ in
            fetching.continuation.finish()
            for await _ in release.stream {}
            throw URLError(.notConnectedToInternet)
        }
        let launch = Task { await manager.checkEngine(with: check) }
        for await _ in fetching.stream {}
        #expect(await manager.toolVersions() == "Checking…")
        release.continuation.finish()
        await launch.value
        #expect(await manager.toolVersions() == "yt-dlp unavailable · ffmpeg missing")
    }
}
