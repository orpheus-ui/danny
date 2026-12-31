import Foundation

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
            filesizeApprox: fields.decodeIfPresent(Int64.self, forKey: .filesizeApprox),
            extractor: fields.decodeIfPresent(String.self, forKey: .extractor),
            requestedFormats: fields.decodeIfPresent([RequestedFormat].self, forKey: .requestedFormats),
            formats: fields.decodeIfPresent([FormatInfo].self, forKey: .formats),
            subtitles: fields.decodeIfPresent(SubtitleLanguages.self, forKey: .subtitles),
            automaticCaptions: fields.decodeIfPresent(SubtitleLanguages.self, forKey: .automaticCaptions),
        )
    }
}
