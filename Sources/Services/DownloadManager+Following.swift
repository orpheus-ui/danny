import Foundation

extension DownloadManager {
    func isFollowing(id: UUID) -> Bool {
        guard let parent = items.first(where: { $0.id == id }) else { return false }
        let key = FollowedCollection.key(for: collections[id]?.resolvedURL ?? parent.sourceURL)
        return following.contains { FollowedCollection.key(for: $0.url) == key }
    }

    /// An empty selection means "new videos only". The initial selection uses
    /// the card's one-time settings. Future uploads use the current defaults.
    @discardableResult
    func follow(id: UUID, including selection: [CollectionEntry]) -> Bool {
        guard let parent = items.first(where: { $0.id == id && $0.status == .choosing }),
              parent.sourceURL.user == nil, parent.sourceURL.password == nil,
              let listing = collections[id], listing.allowsFollowing, !isFollowing(id: id) else { return false }
        let available = listing.entries.filter { $0.url != nil }
        let source = listing.resolvedURL ?? parent.sourceURL
        var subscription = FollowedCollection(
            id: UUID(), url: source, title: parent.title, seen: [],
        )
        for entry in available {
            EpisodeIdentity(entry)?.insert(into: &subscription.seen)
        }
        let selected = Set(selection.map(\.id))
        let older = collectionItems(available.filter { selected.contains($0.id) }, preset: parent.qualityOverride)
        return enqueue(older, replacing: id, following: following + [subscription])
    }

    @discardableResult
    func unfollow(id: UUID) -> Bool {
        let remaining = following.filter { $0.id != id }
        guard remaining.count < following.count, enqueue([], following: remaining) else { return false }
        cancelRefresh(id: id)
        return true
    }

    /// A successful probe can be partial. Never forget entries absent from it,
    /// or claim to have seen entries that could not be queued.
    @discardableResult
    func acceptRefresh(id: UUID, listing: CollectionListing) async -> Bool {
        let automatic = automaticEpisodes
        guard let feed = following.first(where: { $0.id == id }),
              listing.resolvedURL == nil || listing.resolvedURL == feed.url,
              listing.allowsFollowing,
              let changes = await feed.changes(in: listing, automatic: automatic),
              !Task.isCancelled, automaticEpisodes == automatic,
              let index = following.firstIndex(where: { $0.id == id && $0.seen == feed.seen }) else { return false }
        var updated = following
        updated[index].seen = changes.seen
        if !listing.title.isEmpty { updated[index].title = listing.title }
        guard changes.seen.count != feed.seen.count || updated[index].title != feed.title else { return true }
        let episodes = collectionItems(changes.episodes, preset: nil, skipFinished: true)
        return enqueue(episodes, following: updated, automatic: changes.automatic)
    }
}
