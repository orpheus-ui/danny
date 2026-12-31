import Foundation

extension DownloadManager {
    func isFollowing(id: UUID) -> Bool {
        guard let parent = items.first(where: { $0.id == id }) else { return false }
        let key = FollowedCollection.key(for: parent.sourceURL)
        return following.contains { FollowedCollection.key(for: $0.url) == key }
    }

    /// An empty selection means "new videos only". The initial selection uses
    /// the card's one-time settings. Future uploads use the current defaults.
    @discardableResult
    func follow(id: UUID, including selection: [CollectionEntry]) -> Bool {
        guard let parent = items.first(where: { $0.id == id && $0.status == .choosing }),
              parent.sourceURL.user == nil, parent.sourceURL.password == nil,
              let listing = collections[id], !isFollowing(id: id) else { return false }
        let available = listing.entries.filter { $0.url != nil }
        guard !available.isEmpty else { return false }
        var subscription = FollowedCollection(
            id: UUID(), url: parent.sourceURL, title: parent.title, seen: [],
        )
        for entry in available {
            _ = subscription.remember(entry)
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
    func acceptRefresh(id: UUID, listing: CollectionListing) -> Bool {
        guard let index = following.firstIndex(where: { $0.id == id }) else { return false }
        var updated = following
        let available = listing.entries.filter { $0.url != nil }
        guard !available.isEmpty else { return false }
        let fresh = available.filter { updated[index].remember($0) }
        if !listing.title.isEmpty { updated[index].title = listing.title }
        guard updated[index].seen.count != following[index].seen.count
            || updated[index].pages.count != following[index].pages.count
            || updated[index].title != following[index].title else { return true }
        let episodes = collectionItems(fresh, preset: nil, skipFinished: true)
        return enqueue(episodes, following: updated)
    }
}
