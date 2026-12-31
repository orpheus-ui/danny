import Foundation

/// A collection can finish individual entries before the process exits.
nonisolated struct DownloadReport {
    var errors: [String] = []
    var outputs: [String] = []
    var completedTracks: [String] = []
    private let alreadySaved: Set<String>
    var artwork = ArtworkAttempt()
    var sponsorBlock = SponsorBlockAttempt()
    private var writingSubtitles = false
    private var pendingError = false

    init(alreadySaved: Set<String> = []) {
        self.alreadySaved = alreadySaved
    }

    mutating func read(_ line: String, staged: Bool) -> DownloadEvent? {
        if line == "@SUBTITLES" || line == "@MEDIA" {
            writingSubtitles = line == "@SUBTITLES"
            return nil
        }
        artwork.observe(line)
        if sponsorBlock.consumeLookupError(line) { return nil }
        if line.hasPrefix("TRACK:") {
            let path = String(line.dropFirst(6))
            guard !path.isEmpty, !SubtitleTrack.isSidecar(path), !alreadySaved.contains(path) else { return nil }
            completedTracks.append(path)
            outputs.append(path)
            return nil
        }
        if line.hasPrefix("FILE:") {
            let path = String(line.dropFirst(5))
            if !path.isEmpty, !SubtitleTrack.isSidecar(path) { outputs.append(path) }
            return nil
        }
        if let event = YTDLPClient.parseEvent(line, staged: staged) { return event }
        // Pipe.lines splits the carriage return between "ERROR: " and
        // "[download] Got error" when yt-dlp exhausts its retries.
        if pendingError, line.hasPrefix("[download]") {
            errors[errors.count - 1] += " " + line
            pendingError = false
        } else if line.contains("ERROR") {
            let detail = line.replacingOccurrences(of: "\r", with: " ").trimmingCharacters(in: .whitespaces)
            pendingError = detail.hasSuffix("ERROR:")
            let message = detail == "ERROR:" ? "Download failed." : detail
            if writingSubtitles, !SubtitleTrack.failedToFetch(message) {
                errors.append("Unable to download video subtitles. " + message)
            } else {
                errors.append(message)
            }
        }
        return nil
    }

    /// A later entry can fail even though an earlier one completed after_move.
    /// Preserve those tracks once, even if artwork recovery repeats the page.
    func recoverTracks(in workspace: AudioWorkspace?) throws -> Set<String> {
        guard let workspace, !completedTracks.isEmpty else { return alreadySaved }
        _ = try workspace.publish(completedTracks, keepBoth: true)
        return alreadySaved.union(completedTracks)
    }

    func finalEvent(workspace: AudioWorkspace?, arguments: [String]) throws -> DownloadEvent? {
        if let workspace {
            return try workspace.publish(outputs, keepBoth: arguments.contains("--no-overwrites"))
        }
        return outputs.last.map(DownloadEvent.outputFile)
    }
}

// MARK: - Reading yt-dlp's output lines

nonisolated extension YTDLPClient {
    static func parseEvent(_ line: some StringProtocol, staged: Bool = false) -> DownloadEvent? {
        // Moving or remuxing a single file also runs postprocessors.
        if line == "@PP|Merger|started" { return .merging(true) }
        if line == "@PP|Merger|finished" { return .merging(false) }
        // A staged input belongs to a resumed run, never to the library.
        if !staged, let path = alreadyDownloadedPath(line) { return .alreadyDownloaded(path) }
        return parseProgressLine(line)
    }

    /// The path in yt-dlp's `[download] <path> has already been downloaded` line.
    static func alreadyDownloadedPath(_ line: some StringProtocol) -> String? {
        let prefix = "[download] ", suffix = " has already been downloaded"
        guard line.hasPrefix(prefix), line.hasSuffix(suffix) else { return nil }
        let path = line.dropFirst(prefix.count).dropLast(suffix.count)
        let file = String(path)
        return file.isEmpty || SubtitleTrack.isSidecar(file) ? nil : file
    }

    static func parseProgressLine(_ line: some StringProtocol) -> DownloadEvent? {
        guard line.hasPrefix("@P|") else { return nil }
        let fields = line.dropFirst(3).split(separator: "|", omittingEmptySubsequences: false)
        guard (3 ... 5).contains(fields.count) else { return nil }
        // A subtitle is usually the first file to finish. Counting its bytes as
        // video bytes would pin a single-file download to 99% from the start.
        if fields.count == 5, SubtitleTrack.fileExtensions.contains(fields[4].lowercased()) { return nil }
        let downloaded = Int64(fields[0]) ?? 0
        let total = Int64(fields[1]).flatMap { $0 > 0 ? $0 : nil }
        let speed = parseSpeed(String(fields[2]))
        let file = fields.count >= 4 && !fields[3].isEmpty && fields[3] != "NA" ? String(fields[3]) : nil
        return .progress(downloaded: downloaded, total: total, speedBytesPerSecond: speed, file: file)
    }

    static func parseSpeed(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard let value = leadingNumber(trimmed), value >= 0 else { return nil }
        let lower = trimmed.lowercased()
        if lower.contains("gib") { return value * 1_073_741_824 }
        if lower.contains("mib") { return value * 1_048_576 }
        if lower.contains("kib") { return value * 1024 }
        if lower.contains("gb") { return value * 1_000_000_000 }
        if lower.contains("mb") { return value * 1_000_000 }
        if lower.contains("kb") { return value * 1000 }
        return value
    }

    private static func leadingNumber(_ text: String) -> Double? {
        var end = text.startIndex
        while end < text.endIndex,
              let scalar = text[end].unicodeScalars.first,
              scalar == "." || CharacterSet.decimalDigits.contains(scalar)
        {
            end = text.index(after: end)
        }
        guard end > text.startIndex else { return nil }
        return Double(text[text.startIndex ..< end].replacingOccurrences(of: ",", with: "."))
    }
}
