import Foundation

/// A flat list of pages to probe individually. Never retain an entry's signed
/// stream, thumbnail, cookies or nested format metadata.
nonisolated struct CollectionEntry: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let title: String
    let url: URL?
    /// For parts of a single post that have no page of their own.
    var playlistIndex: Int?
}

nonisolated struct CollectionListing: Hashable, Codable, Sendable {
    let title: String
    var entries: [CollectionEntry]
    /// For a channel root, the specific tab that supplied these entries.
    /// An unresolved root can still be used for a one-time selection.
    var resolvedURL: URL?
    static let requestedURL = CodingUserInfoKey(rawValue: "requestedURL")

    var allowsFollowing: Bool {
        if let resolvedURL, Self.probeURL(for: resolvedURL) != resolvedURL { return false }
        var available = false
        for entry in entries where entry.url != nil {
            // A post's IDs can move to different videos when a part is added.
            guard entry.playlistIndex == nil else { return false }
            available = true
        }
        return available
    }

    /// The root of a YouTube channel can return a list of tabs, each itself
    /// a collection. Use its videos page unless the link names a specific tab.
    static func probeURL(for url: URL) -> URL {
        guard url.isYouTube, url.host?.lowercased() != "youtu.be" else { return url }
        let parts = url.pathComponents.filter { $0 != "/" }
        if (parts.count == 1 && parts[0].hasPrefix("@"))
            || (parts.count == 2 && ["channel", "c", "user"].contains(parts[0]))
        {
            return url.appendingPathComponent("videos", isDirectory: false)
        }
        return url
    }

    /// Follow only a tab named by the result for this channel. Never use a
    /// different host, channel or query supplied by a listing.
    private static func channelScope(_ root: URL, reported: URL?) -> URL {
        guard let reported, reported.isHTTP, reported.isYouTube,
              ["videos", "shorts", "streams"].contains(reported.lastPathComponent) else { return root }
        let tab = root.appendingPathComponent(reported.lastPathComponent, isDirectory: false)
        return tab.path == reported.path ? tab : root
    }

    /// A flat result may link to its own container. Probing those entries
    /// again would keep opening the same picker.
    mutating func excludeSources(_ urls: [URL]) {
        let sources = Set(urls.compactMap(\.pageURL))
        for index in entries.indices {
            let entry = entries[index]
            if entry.playlistIndex == nil, let url = entry.url, sources.contains(url) {
                entries[index] = CollectionEntry(id: entry.id, title: entry.title, url: nil)
            }
        }
    }
}

nonisolated extension CollectionListing {
    private enum Keys: String, CodingKey {
        case type = "_type"
        case entries, title, extractor
        case webpage = "webpage_url"
    }

    /// Even an empty or malformed collection must never be treated as a
    /// single downloadable video.
    init?(probe decoder: Decoder, includeTabs: Bool = true) throws {
        let root = try decoder.container(keyedBy: Keys.self)
        let kind = try root.decodeIfPresent(String.self, forKey: .type)
        guard root.contains(.entries) || kind == "playlist" || kind == "multi_video" else { return nil }
        let name = try root.decodeIfPresent(String.self, forKey: .title)?.trimmed
        title = name ?? "Playlist"
        entries = []
        guard root.contains(.entries), try !root.decodeNil(forKey: .entries) else { return }
        var list = try root.nestedUnkeyedContainer(forKey: .entries)
        let source = try root.decodeIfPresent(String.self, forKey: .webpage).flatMap(URL.init(string:))
        let original = Self.requestedURL.flatMap { decoder.userInfo[$0] as? URL }
        let parent = original?.pageURL ?? source?.pageURL
        let aliases = Set([source?.pageURL, parent].compactMap(\.self))
        let extractor = try root.decodeIfPresent(String.self, forKey: .extractor)
        let youtube = (source ?? original)?.isYouTube == true || extractor?.lowercased().hasPrefix("youtube") == true
        var ids = [String: Int]()
        var pages = Set<URL>()
        let channel = includeTabs && original.map { Self.probeURL(for: $0) != $0 } == true
        if channel, let original { resolvedURL = Self.channelScope(original, reported: source) }
        while !list.isAtEnd {
            try Task.checkCancellation()
            let row = try list.superDecoder()
            // Missing and malformed entries occupy a disabled row. A later
            // occurrence with a usable page replaces an unavailable one.
            let raw = try? FlatEntry(from: row)
            let nested = try? row.container(keyedBy: Keys.self).contains(.entries)
            // yt-dlp groups a channel with only Shorts and live streams by
            // tab. Flatten just this one level of already fetched results.
            if channel, let original, nested == true, raw?.type == "playlist",
               let tab = try? Self(probe: row, includeTabs: false)
            {
                let page = list.count == 1 ? raw?.webpage.flatMap(URL.init(string:)) : nil
                resolvedURL = Self.channelScope(original, reported: page)
                for entry in tab.entries {
                    try Task.checkCancellation()
                    appendUnique(entry, ids: &ids, pages: &pages)
                }
                continue
            }
            let available = nested != true && raw?.isAvailable == true
            let position = available && parent != nil ? raw?.postIndex(aliases: aliases) : nil
            let page = position != nil ? parent : (available ? raw?.page(youtube: youtube) : nil)
            let id = raw?.stableID ?? page?.absoluteString ?? "unavailable:\(list.currentIndex)"
            let label = raw?.title?.trimmed ?? (page == nil ? "Unavailable video" : "Video \(list.currentIndex)")
            let entry = CollectionEntry(id: id, title: label, url: page, playlistIndex: position)
            appendUnique(entry, ids: &ids, pages: &pages)
        }
        if let source { excludeSources([source]) }
    }

    private mutating func appendUnique(_ entry: CollectionEntry, ids: inout [String: Int], pages: inout Set<URL>) {
        if let index = ids[entry.id] {
            if entries[index].url == nil, let page = entry.url,
               entry.playlistIndex != nil || pages.insert(page).inserted
            {
                entries[index] = entry
            }
            return
        }
        if entry.playlistIndex == nil, let page = entry.url, !pages.insert(page).inserted { return }
        ids[entry.id] = entries.count
        entries.append(entry)
    }
}

private nonisolated struct FlatEntry: Decodable {
    var id: String?
    var title: String?
    var type: String?
    var extractor: String?
    var availability: String?
    var liveStatus: String?
    var url: String?
    var webpage: String?
    var playlistIndex: Int?
    var formats: Formats?

    /// Check the array without allocating all of its media formats.
    struct Formats: Decodable {
        let hasMedia: Bool
        init(from decoder: Decoder) throws {
            hasMedia = try !decoder.unkeyedContainer().isAtEnd
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, title, availability, url, formats
        case playlistIndex = "playlist_index"
        case type = "_type"
        case extractor = "ie_key"
        case liveStatus = "live_status"
        case webpage = "webpage_url"
    }

    var stableID: String? {
        guard let id = id?.trimmed, !id.contains("://"), !id.contains("?"),
              id.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return id
    }

    var isAvailable: Bool {
        type != "playlist" && type != "multi_video" && extractor?.lowercased() != "youtubetab"
            && liveStatus != "is_upcoming"
            && !["private", "needs_auth", "unavailable", "deleted"].contains(availability?.lowercased() ?? "")
            && !["[private video]", "[deleted video]", "[unavailable video]"].contains(title?.lowercased() ?? "")
    }

    /// Resolved videos in a post can share its page. Keep the index and ID,
    /// never the temporary media address. A plain link back to the post
    /// lacks this evidence and remains unavailable.
    func postIndex(aliases: Set<URL>) -> Int? {
        guard type == nil || type == "video", let playlistIndex, playlistIndex > 0, stableID != nil else { return nil }
        if let webpage {
            guard let page = URL(string: webpage)?.pageURL, aliases.contains(page) else { return nil }
        }
        if formats?.hasMedia == true { return playlistIndex }
        guard let link = url.flatMap(URL.init(string:)), link.isHTTP, !link.isYouTube,
              !aliases.contains(link) else { return nil }
        return playlistIndex
    }

    func page(youtube: Bool) -> URL? {
        // An absent _type defaults to video. Its "url" can be a signed
        // stream. Trust only flat references or a canonical YouTube page.
        if let link = webpage ?? url,
           let parsed = URL(string: link, encodingInvalidCharacters: false), parsed.scheme != nil,
           webpage != nil || type == "url" || type == "url_transparent" || parsed.isYouTube
        {
            return parsed.pageURL
        }
        guard youtube || extractor?.lowercased() == "youtube",
              let id, id.wholeMatch(of: /[A-Za-z0-9_-]{11}/) != nil else { return nil }
        return URL(string: "https://www.youtube.com/watch?v=\(id)")
    }
}

private nonisolated extension String {
    var trimmed: String? {
        let value = trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

private nonisolated extension URL {
    var isHTTP: Bool {
        ["http", "https"].contains(scheme?.lowercased() ?? "") && host?.isEmpty == false
            && user == nil && password == nil
    }

    var isYouTube: Bool {
        let name = host?.lowercased() ?? ""
        return name == "youtu.be" || name == "youtube.com" || name.hasSuffix(".youtube.com")
    }

    var pageURL: URL? {
        guard isHTTP, let scheme = scheme?.lowercased(), let host = host?.lowercased(),
              var parts = URLComponents(url: self, resolvingAgainstBaseURL: false),
              !["m3u8", "mpd", "m4s"].contains(pathExtension.lowercased()) else { return nil }
        if isYouTube {
            let path = pathComponents.filter { $0 != "/" }
            let key: String?
            if host == "youtu.be" {
                key = path.first
            } else if path.first == "watch" {
                key = parts.queryItems?.first { $0.name == "v" }?.value
            } else if path.count == 2, ["shorts", "live", "embed"].contains(path[0]) {
                key = path[1]
            } else {
                return nil
            }
            guard let key, key.wholeMatch(of: /[A-Za-z0-9_-]{11}/) != nil else { return nil }
            return URL(string: "https://www.youtube.com/watch?v=\(key)")
        }
        if parts.query != nil {
            // Enclosures may use opaque, provider-specific signing fields.
            let ext = pathExtension.lowercased()
            let signed = [
                "signature",
                "sig",
                "token",
                "access_token",
                "x-amz-signature",
                "x-goog-signature",
                "hdnea",
                "hdnts",
                "hmac",
                "policy",
                "key-pair-id",
            ]
            guard !ExistingFiles.videoExtensions.contains(ext), !ExistingFiles.audioExtensions.contains(ext),
                  !["ts", "avi", "flv", "mpeg", "mpg", "3gp", "oga"].contains(ext),
                  parts.queryItems?.contains(where: { signed.contains($0.name.lowercased()) }) != true
            else { return nil }
        }
        parts.scheme = scheme
        parts.host = host
        parts.fragment = nil
        return parts.url
    }
}
