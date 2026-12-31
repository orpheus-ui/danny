import Foundation

/// One file of a merged download, as the probe lists it.
nonisolated struct RequestedFormat: Decodable {
    var formatID: String
    var mediaURL: String?
    var filesize: Int64?
    var filesizeApprox: Int64?

    enum CodingKeys: String, CodingKey {
        case formatID = "format_id"
        case mediaURL = "url"
        case filesize
        case filesizeApprox = "filesize_approx"
    }
}

nonisolated struct VideoMetadata: Decodable {
    var id: String
    var title: String
    var fileExtension: String?
    var vcodec: String?
    var acodec: String?
    var thumbnail: String?
    var webpageURL: String?
    var webpageURLDomain: String?
    var width: Int?
    var height: Int?
    var duration: Double?
    var isLive: Bool?
    var mediaURL: String?
    var filesizeApprox: Int64?
    var extractor: String?
    /// The files a merged download fetches, such as video then audio.
    var requestedFormats: [RequestedFormat]?

    /// Approximate size of each file the download will fetch, by format id.
    var plannedFiles: [String: Int64] {
        var planned: [String: Int64] = [:]
        for format in requestedFormats ?? [] {
            planned[format.formatID] = format.filesize ?? format.filesizeApprox
        }
        return planned
    }

    /// Every format the site offers, for the quality options.
    var formats: [FormatInfo]?
    var subtitles: SubtitleLanguages?
    var automaticCaptions: SubtitleLanguages?
    var collection: CollectionListing?

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case fileExtension = "ext"
        case vcodec, acodec
        case thumbnail
        case webpageURL = "webpage_url"
        case webpageURLDomain = "webpage_url_domain"
        case width
        case height
        case duration
        case isLive = "is_live"
        case mediaURL = "url"
        case filesizeApprox = "filesize_approx"
        case extractor
        case requestedFormats = "requested_formats"
        case formats, subtitles
        case automaticCaptions = "automatic_captions"
    }

    var resolutionLabel: String? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        return "\(width)x\(height)"
    }
}

nonisolated extension VideoMetadata {
    /// A collection may lack the id or title required on a video. Decode only
    /// its flat listing, leaving format selection for each requested child.
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        if let listing = try CollectionListing(probe: decoder) {
            let id = try fields.decodeIfPresent(String.self, forKey: .id)
            self.init(id: id ?? "", title: listing.title, collection: listing)
            return
        }
        try self.init(
            id: fields.decode(String.self, forKey: .id),
            title: fields.decode(String.self, forKey: .title),
            fileExtension: fields.decodeIfPresent(String.self, forKey: .fileExtension),
            vcodec: fields.decodeIfPresent(String.self, forKey: .vcodec),
            acodec: fields.decodeIfPresent(String.self, forKey: .acodec),
            thumbnail: fields.decodeIfPresent(String.self, forKey: .thumbnail),
            webpageURL: fields.decodeIfPresent(String.self, forKey: .webpageURL),
            webpageURLDomain: fields.decodeIfPresent(String.self, forKey: .webpageURLDomain),
            width: fields.decodeIfPresent(Int.self, forKey: .width),
            height: fields.decodeIfPresent(Int.self, forKey: .height),
            duration: fields.decodeIfPresent(Double.self, forKey: .duration),
            isLive: fields.decodeIfPresent(Bool.self, forKey: .isLive),
            mediaURL: fields.decodeIfPresent(String.self, forKey: .mediaURL),
            filesizeApprox: fields.decodeIfPresent(Int64.self, forKey: .filesizeApprox),
            extractor: fields.decodeIfPresent(String.self, forKey: .extractor),
            requestedFormats: fields.decodeIfPresent([RequestedFormat].self, forKey: .requestedFormats),
            formats: fields.decodeIfPresent([FormatInfo].self, forKey: .formats),
            subtitles: fields.decodeIfPresent(SubtitleLanguages.self, forKey: .subtitles),
            automaticCaptions: fields.decodeIfPresent(SubtitleLanguages.self, forKey: .automaticCaptions),
        )
    }
}
