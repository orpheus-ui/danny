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
    @concurrent static func availableSuffix(id: String, in directory: URL, keepBoth: Bool) async -> String {
        let names = files(for: id, in: directory).map(\.lastPathComponent)
        if !keepBoth, !names.contains(where: { $0.contains("[\(id)].") }) { return "" }
        var number = 2
        while names.contains(where: { $0.contains("[\(id)] (\(number)).") }) {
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

    /// An unfinished download's files: more than one extension after the id, as in
    /// `… [id].mp4.part`, `… [id].f137.mp4` or `… [id].mp4.ytdl`.
    static func partials(id: String, in directory: URL) -> [URL] {
        matching(marker(id) + #"(?: \(\d+\))?\.[^.]+\.[^/]+$"#, in: directory)
    }

    private static func files(for id: String, in directory: URL) -> [URL] {
        // The id ends the name, before any Keep Both number: a title that merely
        // contains "[id]" doesn't match, nor do merge parts (`… [id].f137.mp4`).
        matching(marker(id) + #"(?: \(\d+\))?\.[^.]+$"#, in: directory)
    }

    private static func marker(_ id: String) -> String {
        NSRegularExpression.escapedPattern(for: "[\(id)]")
    }

    private static func matching(_ pattern: String, in directory: URL) -> [URL] {
        let contents = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil))
            ?? []
        return contents.filter { $0.lastPathComponent.range(of: pattern, options: .regularExpression) != nil }
    }
}
