import CryptoKit
import Foundation

/// Only usable entries join the baseline. A private or scheduled entry can
/// become available on a later check, even after dropping out of the listing.
struct FollowedCollection: Codable, Identifiable {
    let id: UUID
    let url: URL
    var title: String
    var seen: Set<String>
    private(set) var pages: Set<Data> = []

    /// Some listings omit the extractor ID intermittently. Remember either
    /// identity without copying every episode URL into the saved history.
    mutating func remember(_ entry: CollectionEntry) -> Bool {
        guard let url = entry.url else { return false }
        if entry.playlistIndex != nil { return seen.insert(entry.id).inserted }
        if let videoID = YouTubeTokens.videoID(in: url) { return seen.insert(videoID).inserted }
        let page = Data(SHA256.hash(data: Data(DownloadManager.downloadKey(url).utf8)))
        let newPage = pages.insert(page).inserted
        if entry.id == url.absoluteString { return newPage }
        return seen.insert(entry.id).inserted && newPage
    }

    /// The channel root and its videos tab resolve to the same collection.
    /// Playlist sharing parameters may change between pastes.
    static func key(for url: URL) -> String {
        let page = CollectionListing.probeURL(for: url)
        let host = page.host?.lowercased() ?? ""
        guard host == "youtube.com" || host.hasSuffix(".youtube.com"),
              let components = URLComponents(url: page, resolvingAgainstBaseURL: false)
        else {
            return DownloadManager.normalize(page).absoluteString
        }
        if page.path == "/playlist", let list = components.queryItems?.first(where: { $0.name == "list" })?.value {
            return "playlist:" + list
        }
        if ["/@", "/channel/", "/user/", "/c/"].contains(where: page.path.hasPrefix) {
            return "channel:" + page.path
        }
        return DownloadManager.normalize(page).absoluteString
    }
}
