import Foundation
import OSLog
import Synchronization

/// One file of a merged download, as the probe lists it.
nonisolated struct RequestedFormat: Decodable {
    var formatID: String
    var filesize: Int64?
    var filesizeApprox: Int64?

    enum CodingKeys: String, CodingKey {
        case formatID = "format_id"
        case filesize
        case filesizeApprox = "filesize_approx"
    }
}

nonisolated struct VideoMetadata: Decodable {
    var id: String
    var title: String
    var fileExtension: String?
    var vcodec: String?
    var acodec: String?
    var thumbnail: String?
    var webpageURL: String?
    var webpageURLDomain: String?
    var width: Int?
    var height: Int?
    var duration: Double?
    var filesizeApprox: Int64?
    var extractor: String?
    /// The files a merged download fetches, such as video then audio.
    var requestedFormats: [RequestedFormat]?

    /// Approximate size of each file the download will fetch, by format id.
    var plannedFiles: [String: Int64] {
        var planned: [String: Int64] = [:]
        for format in requestedFormats ?? [] {
            planned[format.formatID] = format.filesize ?? format.filesizeApprox
        }
        return planned
    }

    /// Every format the site offers, for the quality options.
    var formats: [FormatInfo]?
    var subtitles: SubtitleLanguages?
    var automaticCaptions: SubtitleLanguages?
    var collection: CollectionListing?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case fileExtension = "ext"
        case vcodec, acodec
        case thumbnail
        case webpageURL = "webpage_url"
        case webpageURLDomain = "webpage_url_domain"
        case width
        case height
        case duration
        case filesizeApprox = "filesize_approx"
        case extractor
        case requestedFormats = "requested_formats"
        case formats, subtitles
        case automaticCaptions = "automatic_captions"
    }

    var resolutionLabel: String? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return "\(width)x\(height)"
    }
}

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
        let page = CollectionListing.probeURL(for: url)
        let output = try await runProcess(
            binaries.ytdlp,
            ["-J", "--ignore-config", "--no-playlist", "--skip-download", "--flat-playlist"]
                + binaries.runtimeArguments + SystemProxy.current() + extraArguments + [page.absoluteString],
            timeout: probeTimeout,
        )
        guard let data = output.data(using: .utf8),
              var metadata = try? JSONDecoder().decode(VideoMetadata.self, from: data)
        else {
            try Task.checkCancellation()
            throw YTDLPError(message: "Danny couldn't find a downloadable video at this link.")
        }
        metadata.collection?.excludeSources([url, page])
        try Task.checkCancellation()
        return metadata
    }

    @concurrent
    func version(binaries: Binaries) async -> String? {
        guard let output = try? await runProcess(binaries.ytdlp, ["--version"], timeout: versionTimeout)
        else { return nil }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func downloadStream(
        url: URL, into directory: URL, binaries: Binaries, extraArguments: [String] = [],
    ) -> AsyncThrowingStream<DownloadEvent, Error> {
        let key = directory.path + "\n" + url.absoluteString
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
        alreadySaved: Set<String> = [],
        onEvent: @escaping @Sendable (DownloadEvent) -> Void,
    ) async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let progressTemplate =
            // The exact size when yt-dlp has it, else its estimate (fragmented streams).
            "download:\u{40}P|%(progress.downloaded_bytes)s|%(progress.total_bytes,progress.total_bytes_estimate)s"
                + "|%(progress._speed_str)s|%(info.format_id)s|%(info.ext)s"

        var arguments = Self.downloadArguments(in: directory, progressTemplate: progressTemplate)
        if let ffmpeg = binaries.ffmpegDirectory {
            arguments += ["--ffmpeg-location", ffmpeg.path]
        }
        arguments += binaries.runtimeArguments + SystemProxy.current() + extraArguments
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

        defer {
            if process.isRunning { process.terminate() }
        }

        var report = DownloadReport(alreadySaved: alreadySaved)

        try await Self.running(process) {
            for await line in stdout.lines {
                if let event = report.read(line, staged: workspace != nil) {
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

    static func downloadArguments(in directory: URL, progressTemplate: String) -> [String] {
        [
            // One item only, even if the page becomes a collection after its probe.
            "--ignore-config", "--newline", "--no-playlist", "--playlist-items", "1", "--progress",
            "--print", "after_move:%(playlist_index&TRACK|FILE)s:%(filepath)s",
            "--progress-template", progressTemplate,
            "--progress-template", "postprocess:@PP|%(progress.postprocessor)s|%(progress.status)s",
            // Only speeds up fragmented streams (DASH, HLS); more than ~8 invites rate limits.
            "--concurrent-fragments", "8",
        ] + outputArguments(in: directory)
    }

    /// The speed limit setting as yt-dlp arguments: bytes per second, 0 for none.
    static func limitRateArguments(_ bytesPerSecond: Int) -> [String] {
        bytesPerSecond > 0 ? ["--limit-rate", String(bytesPerSecond)] : []
    }

    /// Where a download goes: `<name by template> [<id>]<suffix>.<ext>`. Extra arguments
    /// repeat it with the chosen template or a suffix, as in " (2)": yt-dlp takes the last `-o`.
    static func outputArguments(in directory: URL, template: FilenameTemplate = .title, suffix: String = "")
        -> [String]
    {
        ["-o", directory.appendingPathComponent("\(template.ytdlp)\(suffix).%(ext)s", isDirectory: false).path]
    }

    /// Launches `process` and runs `body` while it lives. Cancelling terminates it at
    /// once, not at its next line: yt-dlp can stay quiet for half a minute while it
    /// reads a page, and a removed card's download would otherwise finish anyway.
    private static func running<T>(_ process: Process, _ body: () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        // EOF can arrive before exit. Install the handler before launch so even an
        // immediately exiting child signals us, without blocking a cooperative thread.
        let (exits, signal) = AsyncStream<Void>.makeStream()
        process.terminationHandler = { _ in signal.finish() }
        try process.run()
        // Cancellation of the reader must not end this wait. A resumed download
        // may reuse the same partial file as soon as this run returns.
        let exited = Task { for await _ in exits {} }
        do {
            return try await withTaskCancellationHandler {
                let value = try await body()
                await exited.value
                return value
            } onCancel: {
                if process.isRunning { process.terminate() }
            }
        } catch {
            if process.isRunning { process.terminate() }
            await exited.value
            throw error
        }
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

        // A run past `timeout` is stopped, and killed if it ignores that, so a stalled
        // yt-dlp neither holds its caller nor outlives it.
        let watchdog = timeout.map { timeout in
            Task {
                try await Task.sleep(for: timeout)
                if process.isRunning { process.terminate() }
                try await Task.sleep(for: .seconds(2))
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
        defer { watchdog?.cancel() }

        // Read stderr alongside stdout, so neither pipe fills and stalls yt-dlp.
        var output = ""
        let errorText = try await Self.running(process) {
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

extension URL {
    var fileExistsAsExecutable: Bool {
        FileManager.default.isExecutableFile(atPath: path)
    }
}
