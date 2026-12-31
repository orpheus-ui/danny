import Foundation

/// yt-dlp reports "Conversion failed" for both a broken cover and a failed
/// audio conversion. Its postprocessor events identify which step failed.
nonisolated struct ArtworkAttempt {
    private enum Phase { case extracting, extracted, embedding }

    private var phase = Phase.extracting
    private var artworkErrors = 0

    mutating func observe(_ line: String) {
        if line.hasPrefix("@PP|") {
            switch line {
            case "@PP|ExtractAudio|finished":
                phase = .extracted
            case "@PP|Metadata|started", "@PP|Metadata|finished":
                if phase != .extracted { phase = .extracting }
            case "@PP|EmbedThumbnail|started" where phase == .extracted:
                phase = .embedding
            default:
                phase = .extracting
            }
        } else if phase == .embedding, line.hasPrefix("ERROR: Postprocessing:") {
            artworkErrors += 1
            phase = .extracting
        }
    }

    /// Every error must belong to a cover, even on a page with multiple tracks.
    func retryArguments(for arguments: [String], errors: [String]) -> [String]? {
        guard artworkErrors > 0, artworkErrors == errors.count,
              arguments.contains("-x"), arguments.contains("--embed-thumbnail")
        else { return nil }
        return arguments.filter { $0 != "--embed-thumbnail" }
    }
}

nonisolated extension AudioWorkspace {
    /// A failed cover can leave both a converted track and a partial tagged copy.
    /// Fail closed if they cannot be removed before yt-dlp checks for existing files.
    func clearForArtworkRetry() throws {
        try FileManager.default.removeItem(at: folder)
    }
}
