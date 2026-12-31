import CryptoKit
import Foundation

/// A site ID may be absent from one snapshot and present in the next.
/// Keep a digest of the stable page as a second identity without storing
/// links to every older episode in the collection.
nonisolated struct EpisodeIdentity {
    let page: String
    let siteID: String?

    init?(_ entry: CollectionEntry) {
        guard let url = entry.url, let host = url.host?.lowercased(), entry.playlistIndex == nil else { return nil }
        let digest = Data(SHA256.hash(data: Data(url.absoluteString.utf8)))
        page = "page:" + digest.base64EncodedString()
        siteID = entry.id == url.absoluteString ? nil : host + "/" + entry.id
    }

    @discardableResult
    func insert(into keys: inout Set<String>) -> Bool {
        let newPage = keys.insert(page).inserted
        guard let siteID else { return newPage }
        return keys.insert(siteID).inserted && newPage
    }
}

nonisolated struct FollowedCollection: Codable, Identifiable, Sendable {
    let id: UUID
    let url: URL
    var title: String
    var seen: Set<String>

    struct Changes: Sendable {
        var seen: Set<String>
        var automatic: Set<String>
        var episodes: [CollectionEntry] = []
    }

    /// Hashing and comparing a whole channel can be expensive even when no
    /// videos are new. Only the final queue mutation belongs on the main actor.
    @concurrent
    func changes(in listing: CollectionListing, automatic: Set<String>) async -> Changes? {
        var changes = Changes(seen: seen, automatic: automatic)
        for entry in listing.entries {
            if Task.isCancelled { return nil }
            guard let key = EpisodeIdentity(entry), key.insert(into: &changes.seen),
                  key.insert(into: &changes.automatic) else { continue }
            changes.episodes.append(entry)
        }
        return changes
    }

    /// The channel root and its videos tab resolve to the same collection.
    /// Playlist sharing parameters may change between pastes.
    @MainActor
    static func key(for url: URL) -> String {
        let page = CollectionListing.probeURL(for: url)
        let host = page.host?.lowercased() ?? ""
        guard host == "youtube.com" || host.hasSuffix(".youtube.com"),
              let components = URLComponents(url: page, resolvingAgainstBaseURL: false)
        else {
            return DownloadManager.downloadKey(page)
        }
        if page.path == "/playlist", let list = components.queryItems?.first(where: { $0.name == "list" })?.value {
            return "playlist:" + list
        }
        if ["/@", "/channel/", "/user/", "/c/"].contains(where: page.path.hasPrefix) {
            return "channel:" + page.path
        }
        return DownloadManager.downloadKey(page)
    }
}
