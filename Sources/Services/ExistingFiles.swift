import AVFoundation
import Foundation

/// Files from earlier downloads of the same video. Downloads are named
/// `<title> [<id>].<ext>`, so a file carrying the id is the same video even after
/// a title change or with another container.
nonisolated enum ExistingFiles {
    static let videoExtensions: Set = ["mp4", "mkv", "webm", "mov", "m4v"]
    static let audioExtensions: Set = [
        "m4a", "mp3", "opus", "ogg", "aac", "flac", "wav", "aif", "aiff", "alac", "wma", "mka",
    ]

    /// A finished file of the same kind (video or audio) for this id, if any.
    static func find(id: String, audio: Bool, in directory: URL) -> URL? {
        let kinds = audio ? audioExtensions : videoExtensions
        return files(for: id, in: directory)
            .filter { kinds.contains($0.pathExtension.lowercased()) }
            .min { $0.lastPathComponent.count < $1.lastPathComponent.count }
    }

    /// Audio extraction can consume and delete a video or another audio format
    /// as its temporary input. Reserve a free stem across all extensions.
    /// Keep Both always starts at " (2)", even if the old file is in a different folder.
    @concurrent static func availableSuffix(
        id: String, in directory: URL, keepBoth: Bool, subtitleLanguages: [String] = [], retryTemplate: String? = nil,
    ) async -> String {
        let names = files(for: id, in: directory).map { $0.deletingPathExtension().lastPathComponent }
        var captions: [String] = []
        if !subtitleLanguages.isEmpty {
            let languages = Set(subtitleLanguages.map { $0.lowercased() })
            let pattern = marker(id) + #"(?: \(\d+\))?\.[^.]+\.[^.]+$"#
            for file in matching(pattern, in: directory) where SubtitleTrack.isSidecar(file.lastPathComponent) {
                let track = file.deletingPathExtension()
                if languages.contains(track.pathExtension.lowercased()) {
                    captions.append(track.deletingPathExtension().lastPathComponent)
                }
            }
        }
        let marker = "[\(filenameID(id))]"
        func reserved(_ suffix: String) -> Bool {
            if names.contains(where: { $0.hasSuffix(marker + suffix) }) { return true }
            if retryTemplate?.hasSuffix("[%(id)s]\(suffix).%(ext)s") == true { return false }
            return captions.contains { $0.hasSuffix(marker + suffix) }
        }
        if !keepBoth, !reserved("") { return "" }
        var number = 2
        while reserved(" (\(number))") {
            number += 1
        }
        return " (\(number))"
    }

    /// The video's size as "1920x1080", like the probe's label; nil for audio or
    /// a file AVFoundation can't read (WebM).
    static func resolution(of file: URL) async -> String? {
        guard let track = try? await AVURLAsset(url: file).loadTracks(withMediaType: .video).first,
              let size = try? await track.load(.naturalSize), size.width > 0, size.height > 0
        else { return nil }
        return "\(Int(size.width))x\(Int(size.height))"
    }

    /// The host of the newest card whose file is this one, comparing paths with symlinks
    /// resolved, off the main actor.
    @concurrent static func owner(of file: URL, newestFirst cards: [(path: String, host: String)]) async -> String? {
        let path = file.resolvingSymlinksInPath().path
        return cards.first { URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path == path }?.host
    }

    /// A second extension can also be a completed subtitle (`… [id].fr.vtt`).
    /// Delete only unfinished transfers, fragments and intermediate media files.
    static func partials(id: String, in directory: URL) -> [URL] {
        let candidates = matching(marker(id) + #"(?: \(\d+\))?\.[^.]+\.[^/]+$"#, in: directory)
        return candidates.filter { file in
            let suffix = file.pathExtension.lowercased()
            return suffix == "part" || suffix == "ytdl" || suffix.hasPrefix("part-frag")
                || videoExtensions.contains(suffix) || audioExtensions.contains(suffix)
        }
    }

    /// Match the exact Keep Both number, regardless of a title change.
    @concurrent static func sponsorFiles(
        id: String, suffix: String, in directory: URL,
    ) async -> (video: URL?, hasCaption: Bool) {
        let stem = marker(id) + NSRegularExpression.escapedPattern(for: suffix)
        let candidates = matching(stem + #"(?:\.[^.]+)?\.[^.]+$"#, in: directory)
        let video = candidates.first {
            videoExtensions.contains($0.pathExtension.lowercased())
                && $0.deletingPathExtension().lastPathComponent.hasSuffix("[\(filenameID(id))]" + suffix)
        }
        return (video, candidates.contains { SubtitleTrack.isSidecar($0.path) })
    }

    private static func files(for id: String, in directory: URL) -> [URL] {
        // The id ends the name, before any Keep Both number: a title that merely
        // contains "[id]" doesn't match, nor do merge parts (`… [id].f137.mp4`).
        matching(marker(id) + #"(?: \(\d+\))?\.[^.]+$"#, in: directory)
    }

    private static func marker(_ id: String) -> String {
        NSRegularExpression.escapedPattern(for: "[\(filenameID(id))]")
    }

    /// yt-dlp sanitizes the ID field before interpolating it in the output name.
    /// Colons in timestamps become underscores. Other reserved punctuation
    /// uses lookalikes, preserving the original case of the ID.
    static func filenameID(_ id: String) -> String {
        let substitutions: [Unicode.Scalar: Unicode.Scalar] = [
            "\"": "＂", "*": "＊", ":": "：", "<": "＜", ">": "＞", "?": "？", "|": "｜", "/": "⧸", "\\": "⧹",
        ]
        let timestamp = id.replacingOccurrences(of: #"(?<=[0-9]):(?=[0-9])"#, with: "_", options: .regularExpression)
        let scalars = timestamp.unicodeScalars.compactMap { scalar -> Unicode.Scalar? in
            guard scalar == "\n" || (scalar.value >= 32 && scalar.value != 127) else { return nil }
            return substitutions[scalar] ?? scalar
        }
        let name = String(String.UnicodeScalarView(scalars))
            .replacingOccurrences(of: #"^\n[\n _-]*|[\n _-]*\n$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\n+"#, with: " ", options: .regularExpression)
        return name.isEmpty && !id.isEmpty ? "_" : name.precomposedStringWithCanonicalMapping
    }

    private static func matching(_ pattern: String, in directory: URL) -> [URL] {
        let contents = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil))
            ?? []
        return contents.filter {
            let name = $0.lastPathComponent.precomposedStringWithCanonicalMapping
            return name.range(of: pattern, options: .regularExpression) != nil
        }
    }
}
