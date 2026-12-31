import Foundation

enum ItemStatus: String, CaseIterable, Codable, Comparable {
    case queued
    case resolving
    /// Waiting for a quality, subtitle or collection choice.
    case choosing
    /// Waiting for the user: a file of this video is already in the folder.
    case existing
    case downloading
    case processing
    /// Stopped by the user with its partial files kept; Resume continues them.
    case paused
    case finished
    case failed

    var isActive: Bool {
        switch self {
        case .queued, .resolving, .choosing, .existing, .downloading, .processing, .paused: true
        case .finished, .failed: false
        }
    }

    /// Running or waiting for a slot; a card waiting on the user's answer isn't.
    var canPause: Bool {
        [.queued, .resolving, .downloading, .processing].contains(self)
    }

    private var rank: Int {
        switch self {
        case .downloading: 0
        case .processing: 1
        case .choosing, .existing: 2
        case .resolving: 3
        case .queued: 4
        case .paused: 5
        case .failed: 6
        case .finished: 7
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }
}

struct DownloadItem: Identifiable, Codable, Hashable {
    let id: UUID
    var sourceURL: URL
    var title: String
    var host: String
    var resolution: String?
    var totalBytes: Int64?
    var thumbnailURL: URL?
    var status: ItemStatus
    var fractionCompleted: Double?
    var downloadedBytes: Int64?
    var speedBytesPerSecond: Double?
    var filePath: String?
    var errorMessage: String?
    var addedAt: Date
    /// The site's id for the video, from the probe; names its files `… [id].ext`.
    var videoID: String?
    /// A chosen entry must resolve to one video, never another collection.
    var collectionEntryID: String?
    /// Some multi-video posts expose only the parent's stable URL.
    var playlistIndex: Int?
    var playlistArguments: [String] {
        playlistIndex.map { ["--playlist-items", String($0)] } ?? []
    }

    /// The post may change while this process waits for a sibling to finish.
    /// Quote the ID as a literal and escape yt-dlp's filter separator.
    var playlistDownloadArguments: [String] {
        let expected = clip == nil ? (playlistIndex == nil ? nil : collectionEntryID) : videoID
        guard let expected else { return [] }
        let literal = expected.replacingOccurrences(of: "&", with: "\\&")
            .replacingOccurrences(of: "'", with: "\\'")
        return playlistArguments + ["--match-filters", "id = '\(literal)'"]
    }

    /// A one-off selection in Enter URL. Older items and ordinary paste or drop follow the default.
    var qualityOverride: QualityPreset?
    var clip: ClipRange?
    /// The choice made on an Ask each time card.
    var quality: QualityChoice?
    /// While choosing: the options on the card, and when the default starts.
    var qualityOptions: [QualityOption]?
    var choiceDeadline: Date?
    /// Only while the card is asking which captions to save.
    var subtitleOptions: [SubtitleTrack]?
    /// Nil until answered. An empty list means the user chose to skip subtitles.
    var subtitleSelection: [SubtitleTrack]?
    /// Retry can reuse completed captions under this run's exact output template.
    var subtitleRetryTemplate: String?
    /// What to do when the file is already there; nil follows the setting.
    var existingFilePolicy: ExistingFilePolicy?
    /// While `.existing`: the file found and its resolution, when known.
    var existingFile: ExistingFile?
    /// Where the download started, kept so a resume continues the same files.
    var run: DownloadRun?

    init(url: URL) {
        id = UUID()
        sourceURL = url
        title = url.absoluteString
        host = url.host ?? url.absoluteString
        resolution = nil
        totalBytes = nil
        thumbnailURL = nil
        status = .queued
        fractionCompleted = nil
        downloadedBytes = nil
        speedBytesPerSecond = nil
        filePath = nil
        errorMessage = nil
        addedAt = Date()
    }

    /// The downloaded file once the item is finished: what Open, Quick Look and the
    /// hover actions use. Nil while downloading or failed.
    var fileURL: URL? {
        guard status == .finished, let filePath else { return nil }
        return URL(fileURLWithPath: filePath)
    }
}

extension [DownloadItem] {
    /// The card an arrow key selects: `step` cards on in display order, stopping at either end.
    /// With no listed selection, ↓ starts at the top and ↑ at the bottom.
    func selection(movingFrom current: UUID?, by step: Int) -> UUID? {
        guard !isEmpty else { return nil }
        guard let index = firstIndex(where: { $0.id == current }) else {
            return step < 0 ? last?.id : first?.id
        }
        return self[Swift.min(Swift.max(index + step, 0), count - 1)].id
    }

    /// The card selected once `id` is removed: the one below it, or above it at the end.
    func selection(afterRemoving id: UUID) -> UUID? {
        guard let index = firstIndex(where: { $0.id == id }) else { return nil }
        if index + 1 < count { return self[index + 1].id }
        return index > 0 ? self[index - 1].id : nil
    }
}

/// What a download does when a file of the same video is already in the folder.
enum ExistingFilePolicy: String, CaseIterable, Identifiable, Codable {
    case ask, replace, keepBoth

    var id: String { rawValue }

    var label: String {
        switch self {
        case .ask: "Ask"
        case .replace: "Always Replace"
        case .keepBoth: "Always Keep Both"
        }
    }
}

/// What happens to a link copied in another app.
enum ClipboardPolicy: String, CaseIterable, Identifiable {
    case ask, addAtOnce, off

    var id: String { rawValue }

    var label: String {
        switch self {
        case .ask: "Ask"
        case .addAtOnce: "Add at Once"
        case .off: "Off"
        }
    }
}

/// The destination and format a download started with. Resume reuses them whatever the
/// settings say by then, so yt-dlp continues its `.part` files instead of starting over.
nonisolated struct DownloadRun: Codable, Hashable, Sendable {
    var directory: URL
    /// Stream selection reused by the probe and the download.
    var format: [String]
    /// Naming, destination and any download-only postprocessing.
    var output: [String]
}

struct ExistingFile: Codable, Hashable {
    var path: String
    var resolution: String?
}
