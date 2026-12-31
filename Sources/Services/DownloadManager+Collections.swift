import Foundation

extension DownloadManager {
    static func normalize(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.fragment = nil
        return components.url ?? url
    }

    /// Treat watch links, short links and a playlist's copy of the same
    /// video as one active download without changing the URL sent to the site.
    static func downloadKey(_ url: URL) -> String {
        if let id = YouTubeTokens.videoID(in: url) { return "youtube:" + id }
        return normalize(url).absoluteString
    }

    func hasActiveDownload(for url: URL) -> Bool {
        let key = Self.downloadKey(url)
        return items.contains { $0.status.isActive && Self.downloadKey($0.sourceURL) == key }
    }

    @discardableResult
    func add(url: URL, qualityOverride: QualityPreset? = nil) -> Bool {
        let normalized = Self.normalize(url)
        guard !hasActiveDownload(for: normalized) else { return false }
        var item = DownloadItem(url: normalized)
        item.qualityOverride = qualityOverride
        item.title = normalized.host ?? normalized.absoluteString
        enqueue([item])
        return true
    }

    /// The listing stays in memory. Relaunch probes the original URL again.
    /// It must never acquire a video ID, output path or partial-file cleanup.
    func offerCollection(_ listing: CollectionListing, for itemID: UUID) throws {
        guard let parent = items.first(where: { $0.id == itemID }),
              parent.collectionEntryID == nil, parent.run == nil
        else {
            throw YTDLPError(message: "This link now points to a collection. Add the collection separately.")
        }
        guard !listing.entries.isEmpty else {
            throw YTDLPError(message: "No videos found. Check the link or sign in to the site.")
        }
        collections[itemID] = listing
        updateItem(itemID) {
            $0.status = .choosing
            $0.title = listing.title.isEmpty ? $0.host : listing.title
            $0.videoID = nil
            $0.choiceDeadline = nil
            $0.qualityOptions = nil
            $0.subtitleOptions = nil
        }
        saveSoon()
    }

    /// Resolve IDs against the original listing, ignoring stale sheet actions,
    /// unavailable rows, duplicate links and links already in the queue.
    func chooseVideos(id: UUID, entries: [CollectionEntry]) {
        guard let parent = items.first(where: { $0.id == id && $0.status == .choosing }),
              let listing = collections[id] else { return }
        let ids = Set(entries.map(\.id))
        let selected = listing.entries.filter { ids.contains($0.id) && $0.url != nil }
        guard !selected.isEmpty else { return }
        enqueue(collectionItems(selected, preset: parent.qualityOverride), replacing: id)
    }

    func collectionItems(_ entries: [CollectionEntry], preset: QualityPreset?) -> [DownloadItem] {
        var active = Set(items.lazy.filter(\.status.isActive).map { Self.downloadKey($0.sourceURL) })
        return entries.compactMap { entry in
            guard let url = entry.url, active.insert(Self.downloadKey(url)).inserted else { return nil }
            var item = DownloadItem(url: Self.normalize(url))
            item.title = entry.title
            item.qualityOverride = preset
            item.collectionEntryID = entry.id
            return item
        }
    }
}
