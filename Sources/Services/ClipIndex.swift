import Foundation

/// FFmpeg can scan every fragment even when the server supports byte ranges.
/// Check the MP4 index first, reading at most eight 8 KiB windows per stream.
nonisolated enum ClipIndex {
    static let window = 8192

    @concurrent
    static func validate(_ url: URL) async throws {
        let unavailable = YTDLPError(message: ClipRange.unsupported)
        guard ["https", "http"].contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false,
              url.user == nil, url.password == nil else { throw unavailable }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 10
        let session = URLSession(configuration: configuration, delegate: DirectRequest(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        var length: Int?
        var offset = 0
        var bytes: [Int: UInt8] = [:]
        do {
            for _ in 0 ..< 8 {
                try Task.checkCancellation()
                var request = URLRequest(url: url)
                request.setValue("bytes=\(offset)-\(offset + window - 1)", forHTTPHeaderField: "Range")
                request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                let (stream, response) = try await session.bytes(for: request)
                defer { stream.task.cancel() }
                guard let http = response as? HTTPURLResponse, let size = resourceSize(http, offset: offset),
                      length == nil || length == size else { break }
                length = size
                let end = min(size, offset + window)
                for try await byte in stream {
                    bytes[offset] = byte
                    offset += 1
                    if offset == end { break }
                }
                guard offset == end else { break }
                switch inspect(bytes, size: size) {
                case .indexed: return
                case .unsupported: throw unavailable
                case let .read(next): offset = next
                }
            }
        } catch {
            // A transport error may contain the signed media URL.
        }
        try Task.checkCancellation()
        throw unavailable
    }

    static func resourceSize(_ response: HTTPURLResponse, offset: Int) -> Int? {
        let encoding = response.value(forHTTPHeaderField: "Content-Encoding") ?? "identity"
        guard response.statusCode == 206, encoding.lowercased() == "identity",
              let header = response.value(forHTTPHeaderField: "Content-Range"),
              let match = header.wholeMatch(of: /bytes ([0-9]+)-([0-9]+)\/([0-9]+)/),
              let size = Int(match.3), size <= Int.max / 2, offset >= 0, offset < size,
              Int(match.1) == offset, Int(match.2) == min(size, offset + window) - 1 else { return nil }
        if let count = response.value(forHTTPHeaderField: "Content-Length"),
           Int(count) != min(window, size - offset) { return nil }
        return size
    }

    enum Result: Equatable {
        case indexed, unsupported, read(Int)
    }

    /// Sparse reads jump over media data and large sample tables using box sizes.
    static func inspect(_ bytes: [Int: UInt8], size: Int) -> Result {
        guard size > 0, size <= Int.max / 2 else { return .unsupported }
        do {
            return try Movie(bytes: bytes, size: size).indexed() ? .indexed : .unsupported
        } catch let Problem.missing(offset) {
            return .read(offset)
        } catch {
            return .unsupported
        }
    }

    private enum Problem: Error {
        case malformed, missing(Int)
    }

    private struct Box {
        let type: String
        let payload: Int
        let end: Int
    }

    private struct Movie {
        let bytes: [Int: UInt8]
        let size: Int

        func indexed() throws -> Bool {
            var offset = 0
            var movie = false
            var media = false
            var fragmented = false
            var indexStart: Int?
            while offset < size {
                let atom = try box(offset, limit: size)
                switch atom.type {
                case "moov":
                    guard !movie else { return false }
                    fragmented = try isFragmented(atom)
                    movie = true
                case "sidx":
                    indexStart = try globalIndex(atom)
                case "moof":
                    return movie && fragmented && indexStart == offset
                case "mdat":
                    guard atom.end > atom.payload else { return false }
                    media = true
                default: break
                }
                if movie, media { return !fragmented }
                offset = atom.end
            }
            return false
        }

        func isFragmented(_ movie: Box) throws -> Bool {
            var child = movie.payload
            var types: Set<String> = []
            while child < movie.end {
                let entry = try box(child, limit: movie.end)
                types.insert(entry.type)
                child = entry.end
            }
            guard types.contains("trak") else { throw Problem.malformed }
            return types.contains("mvex")
        }

        /// A per-fragment sidx only describes the next segment. Require a flat
        /// index spanning the media so that FFmpeg can jump to a later segment.
        func globalIndex(_ atom: Box) throws -> Int? {
            let version = try number(atom.payload, count: 1)
            guard version <= 1 else { return nil }
            let width = version == 0 ? 4 : 8
            let table = atom.payload + 16 + 2 * width
            guard table <= atom.end, try number(atom.payload + 8) > 0 else { return nil }
            let count = try number(table - 2, count: 2)
            guard count >= 2, table + count * 12 == atom.end else { return nil }
            let skip = try number(table - 4 - width, count: width)
            guard skip <= size - atom.end else { return nil }
            let start = atom.end + skip
            var end = start
            for position in stride(from: table, to: atom.end, by: 12) {
                let length = try number(position)
                guard length > 0, length <= Int32.max, length <= size - end,
                      try number(position + 4) > 0 else { return nil }
                end += length
            }
            guard end == size else { return nil }
            return start
        }

        func box(_ offset: Int, limit: Int) throws -> Box {
            guard offset + 8 <= limit else { throw Problem.malformed }
            let short = try number(offset)
            let payload = offset + (short == 1 ? 16 : 8)
            let length = short == 1 ? try number(offset + 8, count: 8) : short
            guard length <= limit - offset else { throw Problem.malformed }
            let end = short == 0 ? limit : offset + length
            guard payload <= end else { throw Problem.malformed }
            let type = try (offset + 4 ..< offset + 8).map { try byte($0) }
            guard let name = String(bytes: type, encoding: .ascii) else { throw Problem.malformed }
            return Box(type: name, payload: payload, end: end)
        }

        func byte(_ offset: Int) throws -> UInt8 {
            guard offset < size else { throw Problem.malformed }
            guard let byte = bytes[offset] else { throw Problem.missing(offset) }
            return byte
        }

        func number(_ offset: Int, count: Int = 4) throws -> Int {
            var value: UInt64 = 0
            for position in offset ..< offset + count {
                value = try value << 8 | UInt64(byte(position))
            }
            guard let result = Int(exactly: value) else { throw Problem.malformed }
            return result
        }
    }
}

private final nonisolated class DirectRequest: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _: URLSession, task _: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse,
        newRequest _: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void,
    ) {
        completionHandler(nil)
    }

    func urlSession(
        _: URLSession, task _: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void,
    ) {
        let trust = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
        completionHandler(trust ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}
