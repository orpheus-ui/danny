import Foundation

struct QueueHistory: Codable {
    var items: [DownloadItem] = []
    var following: [FollowedCollection] = []
    var automatic: Set<String> = []
}

enum PersistenceStore {
    static func historyURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        let dir = base.appendingPathComponent("Danny", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("history.json")
    }

    static func history(from url: URL) -> QueueHistory {
        guard let data = try? Data(contentsOf: url) else { return QueueHistory() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        // Older versions saved just the queue.
        if let items = try? decoder.decode([DownloadItem].self, from: data) {
            return QueueHistory(items: items)
        }
        return (try? decoder.decode(QueueHistory.self, from: data)) ?? QueueHistory()
    }

    static func load(from url: URL = historyURL()) -> [DownloadItem] {
        history(from: url).items
    }

    /// One atomic replacement keeps newly queued cards and their seen IDs together.
    /// Keep writing the original format for queues without follows.
    @discardableResult
    static func save(
        _ items: [DownloadItem], following: [FollowedCollection] = [], automatic: Set<String> = [],
        to url: URL = historyURL(),
    ) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        do {
            let data = try following.isEmpty
                ? encoder.encode(items)
                : encoder.encode(QueueHistory(items: items, following: following, automatic: automatic))
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
