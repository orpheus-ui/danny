import Foundation

extension DownloadManager {
    static func normalize(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.fragment = nil
        return components.url ?? url
    }

    /// Treat watch links, short links and a playlist's copy of the same
    /// video as one active download without changing the URL sent to the site.
    static func downloadKey(_ url: URL, indexedID: String? = nil) -> String {
        let page = normalize(url)
        guard var parts = URLComponents(url: page, resolvingAgainstBaseURL: false) else { return page.absoluteString }
        parts.scheme = parts.scheme?.lowercased()
        parts.host = parts.host?.lowercased()
        let canonical = parts.url ?? page
        if let indexedID { return canonical.absoluteString + "#" + indexedID }
        if let id = YouTubeTokens.videoID(in: canonical) { return "youtube:" + id }
        return canonical.absoluteString
    }

    static func downloadKey(for item: DownloadItem) -> String {
        downloadKey(item.sourceURL, indexedID: item.playlistIndex == nil ? nil : item.collectionEntryID)
            + (item.clip.map { "\n" + $0.section } ?? "")
    }

    func hasActiveDownload(matching key: String) -> Bool {
        items.contains { $0.status.isActive && Self.downloadKey(for: $0) == key }
    }

    @discardableResult
    func add(url: URL, qualityOverride: QualityPreset? = nil, clip: ClipRange? = nil) -> Bool {
        let normalized = Self.normalize(url)
        var item = DownloadItem(url: normalized)
        item.clip = clip
        guard !hasActiveDownload(matching: Self.downloadKey(for: item)) else { return false }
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
            throw YTDLPError(message: "No videos found in this collection. Check the link or try again later.")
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

    func collectionItems(
        _ entries: [CollectionEntry], preset: QualityPreset?, skipFinished: Bool = false,
    ) -> [DownloadItem] {
        var active = Set<String>()
        var videos = Set<String>()
        for item in items where item.status.isActive || (skipFinished && item.status == .finished) {
            active.insert(Self.downloadKey(for: item))
            guard item.clip == nil, item.playlistIndex == nil else { continue }
            // A flat entry's ID can be its page URL until the probe resolves the site's video ID.
            let site = item.host.lowercased() + "/"
            if let id = item.collectionEntryID { videos.insert(site + id) }
            if let id = item.videoID { videos.insert(site + id) }
        }
        return entries.compactMap { entry in
            let indexedID = entry.playlistIndex == nil ? nil : entry.id
            guard let url = entry.url, active.insert(Self.downloadKey(url, indexedID: indexedID)).inserted,
                  indexedID != nil || videos.insert((url.host?.lowercased() ?? "") + "/" + entry.id).inserted
            else { return nil }
            var item = DownloadItem(url: Self.normalize(url))
            item.title = entry.title
            item.qualityOverride = preset
            item.collectionEntryID = entry.id
            item.playlistIndex = entry.playlistIndex
            return item
        }
    }
}
