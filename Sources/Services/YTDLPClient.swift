import Foundation
import OSLog
import Synchronization

nonisolated enum DownloadEvent: Equatable, Sendable {
    /// `file` is the format id being fetched; merged downloads fetch one file per format.
    case progress(downloaded: Int64, total: Int64?, speedBytesPerSecond: Double?, file: String? = nil)
    /// True while yt-dlp's Merger is joining separate streams.
    case merging(Bool)
    case outputFile(String)
    /// yt-dlp found the file already there and skipped the download.
    case alreadyDownloaded(String)
}

struct YTDLPError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

nonisolated struct YTDLPClient: Sendable {
    private static let log = Logger(subsystem: "app.danny.desktop", category: "yt-dlp")
    /// The latest yt-dlp run per folder and link, for the next run of it to wait on.
    /// shortcut: entries stay after their run ends (one small task per download), fine
    /// until a session runs many thousands of downloads.
    private static let lastRuns = Mutex<[String: Task<Void, Never>]>([:])
    /// How long `--version` may take before yt-dlp is killed. The macOS build unpacks
    /// itself on every run, which can take 20 s on a busy Mac.
    var versionTimeout: Duration = .seconds(60)
    var probeTimeout: Duration = .seconds(120)

    struct Binaries: Sendable {
        let ytdlp: URL
        let ffmpegDirectory: URL?
        /// The bundled QuickJS-ng, which yt-dlp needs to read YouTube's player (ADR-016).
        var jsRuntime: URL?

        static let missing = Binaries(ytdlp: URL(fileURLWithPath: "/usr/bin/false"), ffmpegDirectory: nil)

        /// Pins yt-dlp to the bundled runtime, so a run never depends on what else is
        /// installed. Without one, yt-dlp keeps its own default.
        var runtimeArguments: [String] {
            guard let jsRuntime else { return [] }
            return ["--no-js-runtimes", "--js-runtimes", "quickjs:\(jsRuntime.path)"]
        }
    }

    static func childProcessEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let brewPaths = "/opt/homebrew/bin:/usr/local/bin"
        env["PATH"] = brewPaths + ":" + (env["PATH"] ?? "/usr/bin:/bin")
        return env
    }

    static func locateBinaries() -> Binaries {
        // yt-dlp only: the progress template, format sorting and remux rules don't
        // exist in youtube-dl.
        // The copy Danny keeps current comes first (YTDLPUpdater), unless a newer
        // Danny brought a newer one.
        let managed = YTDLPUpdater.managed(YTDLPUpdater.managedBinary, unlessOlderThan: bundled("yt-dlp"))
        guard let ytdlp = managed ?? locate("yt-dlp") else { return .missing }
        return Binaries(
            ytdlp: ytdlp, ffmpegDirectory: locate("ffmpeg")?.deletingLastPathComponent(), jsRuntime: bundled("qjs"),
        )
    }

    private static func bundled(_ name: String) -> URL? {
        guard let url = Bundle.main.url(forResource: name, withExtension: nil, subdirectory: "bin"),
              FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
        return url
    }

    private static func locate(_ name: String) -> URL? {
        if let bundled = bundled(name) { return bundled }
        let candidates = [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "/usr/bin/\(name)",
        ]
        for candidate in candidates where FileManager.default.isExecutableFile(atPath: candidate) {
            return URL(fileURLWithPath: candidate)
        }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for dir in path.split(separator: ":") {
            let url = URL(fileURLWithPath: String(dir)).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        return nil
    }

    @concurrent
    func probe(url: URL, binaries: Binaries, extraArguments: [String] = []) async throws -> VideoMetadata {
        let indexed = try Self.hasIndex(extraArguments)
        let page = indexed ? url : CollectionListing.probeURL(for: url)
        let arguments = (indexed ? ["-j"] : ["-J", "--flat-playlist"])
            + ["--ignore-config", "--no-playlist", "--skip-download"]
            + binaries.runtimeArguments + SystemProxy.current() + extraArguments
        do {
            let item = try await probePage(page, source: url, binary: binaries.ytdlp, arguments: arguments)
            if page == url || item.collection?.entries.isEmpty != true { return item }
        } catch let error as YTDLPError
            where page != url && error.message.localizedCaseInsensitiveContains("videos tab")
        {
            // A channel with only Shorts or live streams can lack a Videos tab.
        }
        try Task.checkCancellation()
        return try await probePage(url, source: url, binary: binaries.ytdlp, arguments: arguments)
    }

    /// An indexed post must select exactly one positive position.
    private static func hasIndex(_ arguments: [String]) throws -> Bool {
        guard let flag = arguments.firstIndex(of: "--playlist-items") else { return false }
        guard flag == arguments.lastIndex(of: "--playlist-items"), flag + 1 < arguments.count,
              let index = Int(arguments[flag + 1]), index > 0
        else {
            throw YTDLPError(message: "Choose one video from this post.")
        }
        return true
    }

    private func probePage(_ page: URL, source: URL, binary: URL, arguments: [String]) async throws -> VideoMetadata {
        let output = try await runProcess(
            binary, arguments + [page.absoluteString], timeout: probeTimeout,
        )
        let decoder = JSONDecoder()
        if let key = CollectionListing.requestedURL { decoder.userInfo[key] = source }
        guard let data = output.data(using: .utf8),
              var metadata = try? decoder.decode(VideoMetadata.self, from: data)
        else {
            try Task.checkCancellation()
            throw YTDLPError(message: "Danny couldn't find a downloadable video at this link.")
        }
        metadata.collection?.excludeSources([source, page])
        if page != source { metadata.collection?.resolvedURL = page }
        try Task.checkCancellation()
        return metadata
    }

    private func runKey(_ url: URL, in directory: URL, extraArguments: [String]) -> String {
        let section = extraArguments.lastIndex(of: "--download-sections")
            .flatMap { extraArguments.dropFirst($0 + 1).first }
        return directory.path + "\n" + url.absoluteString + (section.map { "\n" + $0 } ?? "")
    }

    func downloadWorker(for url: URL, in directory: URL, extraArguments: [String]) -> Task<Void, Never>? {
        Self.lastRuns.withLock { $0[runKey(url, in: directory, extraArguments: extraArguments)] }
    }

    func downloadStream(
        url: URL, into directory: URL, binaries: Binaries, extraArguments: [String] = [],
    ) -> AsyncThrowingStream<DownloadEvent, Error> {
        let key = runKey(url, in: directory, extraArguments: extraArguments)
        return AsyncThrowingStream { continuation in
            let task = Self.lastRuns.withLock { runs in
                let previous = runs[key]
                let task = Task {
                    // A stopped run's yt-dlp may still be exiting: two must never write
                    // the same `.part` files (a quick Pause and Resume).
                    await previous?.value
                    do {
                        try await runDownload(
                            url: url, into: directory, binaries: binaries,
                            extraArguments: extraArguments,
                        ) { event in
                            continuation.yield(event)
                        }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                runs[key] = task
                return task
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    /// Split when yt-dlp moves behind the plugin protocol (M2; docs/backlog.md).
    @concurrent
    private func runDownload(
        url: URL, into directory: URL, binaries: Binaries, extraArguments: [String],
        alreadySaved: Set<String> = [], reusingMedia: Bool = false,
        onEvent: @escaping @Sendable (DownloadEvent) -> Void,
    ) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let progressTemplate =
            // The exact size when yt-dlp has it, else its estimate (fragmented streams).
            "download:\u{40}P|%(progress.downloaded_bytes)s|%(progress.total_bytes,progress.total_bytes_estimate)s"
                + "|%(progress._speed_str)s|%(info.format_id)s|%(info.ext)s"

        _ = try Self.hasIndex(extraArguments)
        let ffmpeg = binaries.ffmpegDirectory.map { ["--ffmpeg-location", $0.path] } ?? []
        var arguments = Self.downloadArguments(
            in: directory, progressTemplate: progressTemplate,
            extraArguments: ffmpeg + binaries.runtimeArguments + SystemProxy.current() + extraArguments,
        )
        try ClipRange.checkTransport(arguments)
        let workspace = try AudioWorkspace.prepare(in: directory, arguments: &arguments)
        defer { workspace?.clean(keepingPartials: Task.isCancelled) }
        arguments.append(url.absoluteString)

        let process = Process()
        process.executableURL = binaries.ytdlp
        process.arguments = arguments
        process.environment = Self.childProcessEnvironment()

        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = stdout
        process.standardInput = FileHandle.nullDevice

        var report = DownloadReport(alreadySaved: alreadySaved)

        try await Self.running(process) {
            for await line in stdout.lines {
                if let event = report.read(line, staged: workspace != nil || reusingMedia) {
                    onEvent(event)
                } else if line.hasPrefix("WARNING") {
                    // Kept in the system log: they explain thin format lists (`log show
                    // --predicate 'subsystem == "app.danny.desktop"'`).
                    Self.log.warning("\(line, privacy: .private)")
                }
            }
        }

        try Task.checkCancellation()
        guard process.terminationStatus == 0 else {
            if let retry = report.sponsorBlock.retryArguments(for: extraArguments) {
                if let path = report.outputs.last {
                    onEvent(.outputFile(path))
                    return
                }
                try await runDownload(
                    url: url, into: directory, binaries: binaries, extraArguments: retry,
                    reusingMedia: report.sponsorBlock.receivedMedia, onEvent: onEvent,
                )
                return
            }
            let completed = try report.recoverTracks(in: workspace)
            if let workspace, let retry = report.artwork.retryArguments(for: extraArguments, errors: report.errors) {
                try workspace.clearForArtworkRetry()
                try await runDownload(
                    url: url, into: directory, binaries: binaries, extraArguments: retry,
                    alreadySaved: completed, onEvent: onEvent,
                )
                return
            }
            throw YTDLPError(message: Self.meaningfulError(report.errors, arguments: arguments)
                ?? "yt-dlp exited with code \(process.terminationStatus).")
        }
        if let event = try report.finalEvent(workspace: workspace, arguments: extraArguments) { onEvent(event) }
    }

    static func downloadArguments(
        in directory: URL, progressTemplate: String, extraArguments: [String] = [],
    ) -> [String] {
        let limit = extraArguments.contains("--playlist-items") ? [] : ["--playlist-items", "1"]
        return [
            // One item only, even if the page becomes a collection after its probe.
            "--ignore-config", "--newline", "--no-playlist", "--progress",
            "--print", "after_move:%(playlist_index&TRACK|FILE)s:%(filepath)s",
            "--progress-template", progressTemplate,
            "--progress-template", "postprocess:@PP|%(progress.postprocessor)s|%(progress.status)s",
            // Only speeds up fragmented streams (DASH, HLS); more than ~8 invites rate limits.
            "--concurrent-fragments", "8",
        ] + limit + outputArguments(in: directory) + extraArguments
    }

    /// The speed limit setting as yt-dlp arguments: bytes per second, 0 for none.
    static func limitRateArguments(_ bytesPerSecond: Int) -> [String] {
        bytesPerSecond > 0 ? ["--limit-rate", String(bytesPerSecond)] : []
    }

    /// Where a download goes: `<name by template> [<id>]<suffix>.<ext>`. Extra arguments
    /// repeat it with the chosen template or a suffix, as in " (2)": yt-dlp takes the last `-o`.
    static func outputArguments(
        in directory: URL,
        template: FilenameTemplate = .title,
        suffix: String = "",
        clip: ClipRange? = nil,
    )
        -> [String]
    {
        let stem = template.ytdlp.replacingOccurrences(of: "%(id)s]", with: "%(id)s" + (clip?.fileSuffix ?? "") + "]")
        return ["-o", directory.appendingPathComponent("\(stem)\(suffix).%(ext)s", isDirectory: false).path]
    }

    /// Launches `process` and runs `body` while it lives. Cancelling terminates it at
    /// once, not at its next line: yt-dlp can stay quiet for half a minute while it
    /// reads a page, and a removed card's download would otherwise finish anyway.
    private static func running<T>(
        _ process: Process, timeout: Duration? = nil, _ body: () async throws -> T,
    ) async throws -> T {
        try Task.checkCancellation()
        // EOF can arrive before exit. Install the handler before launch so even an
        // immediately exiting child signals us, without blocking a cooperative thread.
        let (exits, signal) = AsyncStream<Void>.makeStream()
        process.terminationHandler = { _ in signal.finish() }
        try process.run()
        let stopper = DownloadProcessStopper(process)
        let watchdog = timeout.map { timeout in
            Task {
                try await Task.sleep(for: timeout)
                stopper.stop(grace: .seconds(2))
            }
        }
        // Cancellation of the reader must not end this wait. A resumed download
        // may reuse the same partial file as soon as this run returns.
        let exited = Task { for await _ in exits {} }
        let outcome: Result<T, Error>
        do {
            let value = try await withTaskCancellationHandler {
                let value = try await body()
                await exited.value
                return value
            } onCancel: {
                stopper.stop()
            }
            outcome = .success(value)
        } catch {
            stopper.stop()
            await exited.value
            outcome = .failure(error)
        }
        watchdog?.cancel()
        _ = await watchdog?.result
        await stopper.waitForCleanup()
        return try outcome.get()
    }

    private static func meaningfulError(_ lines: [String], arguments: [String] = []) -> String? {
        if arguments.contains(AudioOutput.copyOriginal),
           lines.contains(where: { $0.localizedCaseInsensitiveContains("audio conversion failed") })
        {
            return "Danny couldn’t copy the original audio. Try MP3 or M4A."
        }
        return lines.first?
            .replacingOccurrences(of: "ERROR: ", with: "")
            .trimmingCharacters(in: .whitespaces)
    }

    @concurrent
    private func runProcess(_ executable: URL, _ arguments: [String], timeout: Duration? = nil) async throws -> String {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = Self.childProcessEnvironment()
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        let errors = Pipe()
        process.standardOutput = pipe
        process.standardError = errors

        // Read stderr alongside stdout, so neither pipe fills and stalls yt-dlp.
        var output = ""
        let errorText = try await Self.running(process, timeout: timeout) {
            async let errorText = errors.text()
            for await line in pipe.lines {
                output += line + "\n"
            }
            return await errorText
        }
        let errorLines = errorText.split(separator: "\n").map(String.init)
        for line in errorLines where line.hasPrefix("WARNING") {
            Self.log.warning("\(line, privacy: .private)")
        }

        guard process.terminationStatus == 0 else {
            throw YTDLPError(message: Self.meaningfulError(errorLines.filter { $0.contains("ERROR") })
                ?? "yt-dlp exited with code \(process.terminationStatus).")
        }
        return output
    }
}

nonisolated extension YTDLPClient.Binaries {
    /// The placeholder itself is executable, but it isn't yt-dlp.
    var hasYTDLP: Bool {
        ytdlp != Self.missing.ytdlp && FileManager.default.isExecutableFile(atPath: ytdlp.path)
    }
}

nonisolated extension YTDLPClient {
    @concurrent
    func version(binaries: Binaries) async -> String? {
        guard binaries.hasYTDLP,
              let output = try? await runProcess(binaries.ytdlp, ["--version"], timeout: versionTimeout)
        else { return nil }
        let version = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return version.isEmpty ? nil : version
    }
}
