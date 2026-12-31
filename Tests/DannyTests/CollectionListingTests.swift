@testable import Danny
import Foundation
import Testing

struct CollectionListingTests {
    private let scratch = TestScratch()

    private func listing(_ json: String) throws -> CollectionListing {
        let metadata = try JSONDecoder().decode(VideoMetadata.self, from: Data(json.utf8))
        return try #require(metadata.collection)
    }

    private func engine(_ script: String) throws -> YTDLPClient.Binaries {
        let folder = scratch.folder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let binary = folder.appendingPathComponent("yt-dlp")
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        return .init(ytdlp: binary, ffmpegDirectory: nil)
    }

    @Test(arguments: [
        #"{"_type":"playlist"}"#,
        #"{"_type":"multi_video","entries":null}"#,
        #"{"id":"empty","title":"No videos","entries":[]}"#,
    ])
    func `empty collections never turn into individual downloads`(json: String) throws {
        let result = try listing(json)
        #expect(result.entries.isEmpty)
    }

    @Test func `flat entries keep their order and collapse repeated IDs or links`() throws {
        let result = try listing("""
        {"title":"Clips", "entries":[
          {"_type":"url", "id":"one", "title":"[Private video]", "url":"https://example.com/1"},
          {"_type":"url", "id":"two", "title":"Second", "url":"https://example.com/2"},
          {"_type":"url", "id":"one", "title":"First", "url":"https://example.com/1"},
          {"_type":"url", "id":"two", "url":"https://example.com/duplicate"},
          {"_type":"url", "id":"alias", "url":"https://EXAMPLE.com/1#start"},
          {"_type":"url_transparent", "url":"https://example.com/3"}
        ]}
        """)
        #expect(result.title == "Clips")
        #expect(result.entries.map(\.id) == ["one", "two", "https://example.com/3"])
        #expect(result.entries.prefix(2).map(\.title) == ["First", "Second"])
        #expect(result.entries.compactMap(\.url).map(\.path) == ["/1", "/2", "/3"])
    }

    @Test func `a YouTube entry uses one video even with playlist context or only an ID`() throws {
        let result = try listing("""
        {"extractor":"youtube:tab", "entries":[
          {"id":"a", "url":"https://www.youtube.com/watch?v=AAAAAAAAAAA&list=test"},
          {"url":"https://youtu.be/AAAAAAAAAAA?list=test"},
          {"id":"BBBBBBBBBBB"},
          {"url":"https://www.youtube.com/shorts/CCCCCCCCCCC"},
          {"url":"https://www.youtube.com/playlist?list=test"},
          {"id":"DDDDDDDDDDD","availability":"private"}
        ]}
        """)
        #expect(result.entries.count == 5)
        #expect(result.entries.compactMap(\.url).map(\.absoluteString) == [
            "https://www.youtube.com/watch?v=AAAAAAAAAAA",
            "https://www.youtube.com/watch?v=BBBBBBBBBBB",
            "https://www.youtube.com/watch?v=CCCCCCCCCCC",
        ])
    }

    @Test func `unusable entries stay visible without exposing media URLs`() throws {
        let result = try listing("""
        {"webpage_url":"https://example.com/list", "entries":[
          null, {"url":5}, {"_type":"url","url":"file:///video"},
          {"_type":"url","url":"https://example.com/list#again"},
          {"_type":"url","availability":"private","url":"https://example.com/1"},
          {"_type":"url","title":"[Deleted video]","url":"https://example.com/2"},
          {"_type":"url","live_status":"is_upcoming","url":"https://example.com/3"},
          {"_type":"playlist","url":"https://example.com/4"},
          {"entries":[],"webpage_url":"https://example.com/nested"},
          {"_type":"video","url":"https://example.com/stream"},
          {"_type":"url","url":"https://example.com/playlist.m3u8"},
          {"_type":"url","url":"https://example.com/movie.mp4?signature=sample"},
          {"_type":"url_transparent","url":"https://example.com/movie.mp4?hdnea=sample"},
          {"_type":"url","url":"https://example.com/track.m4a?opaque=sample"},
          {"_type":"url","url":"https://example.com/stream?expires=123&hmac=sample"},
          {"_type":"url","url":"https://example.com/stream?X-Amz-Signature=sample"},
          {"_type":"url","url":"https://example.com/media?token=sample"},
          {"url":"https://example.com/media.mp4?token=test"},
          {"_type":"video","url":"https://example.com/stream","webpage_url":"https://example.com/page"}
        ]}
        """)
        #expect(result.entries.count == 19)
        #expect(result.entries.compactMap(\.url).map(\.path) == ["/page"])
    }

    @Test func `cancellation also stops a listing already being decoded`() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            let json = #"{"entries":[{"id":"a"}]}"#
            return try JSONDecoder().decode(VideoMetadata.self, from: Data(json.utf8))
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func `a channel root uses videos and an explicit tab is respected`() throws {
        let root = try #require(URL(string: "https://www.youtube.com/@channel"))
        let streams = root.appendingPathComponent("streams")
        #expect(CollectionListing.probeURL(for: root).path == "/@channel/videos")
        #expect(CollectionListing.probeURL(for: streams) == streams)
    }

    @Test func `a resolved Videos tab stays empty instead of switching to other uploads`() async throws {
        let root = try #require(URL(string: "https://www.youtube.com/@workshop"))
        let first = try engine("echo '{\"entries\":[{\"id\":\"AAAAAAAAAAA\"}]}'")
        let item = try await YTDLPClient().probe(url: root, binaries: first)
        let listing = try #require(item.collection)
        let pinned = try #require(listing.resolvedURL)
        #expect(pinned == root.appendingPathComponent("videos"))
        #expect(listing.allowsFollowing)

        let later = try engine("""
        for last; do :; done
        if [ "$last" = 'https://www.youtube.com/@workshop/videos' ]; then
          echo '{"entries":[]}'
        else
          echo '{"entries":[{"id":"BBBBBBBBBBB"}]}'
        fi
        """)
        let refreshed = try await YTDLPClient().probe(url: pinned, binaries: later)
        #expect(refreshed.collection?.entries.isEmpty == true)
        #expect(refreshed.collection?.allowsFollowing == false)
    }

    @Test(arguments: ["shorts", "streams"])
    func `a single fallback tab can be followed at its own address`(tab: String) async throws {
        let root = try #require(URL(string: "https://www.youtube.com/@workshop"))
        let binaries = try engine("""
        for last; do :; done
        if [ "$last" = 'https://www.youtube.com/@workshop/videos' ]; then
          echo '{"entries":[]}'
        else
          echo '{"webpage_url":"https://www.youtube.com/@workshop/\(tab)","entries":[{"id":"AAAAAAAAAAA"}]}'
        fi
        """)
        let item = try await YTDLPClient().probe(url: root, binaries: binaries)
        #expect(item.collection?.resolvedURL == root.appendingPathComponent(tab))
        #expect(item.collection?.allowsFollowing == true)
    }

    @Test func `a channel without a videos tab retries its root but an explicit tab never falls back`() async throws {
        let binaries = try engine("""
        for last; do :; done
        if [ "$last" = 'https://www.youtube.com/@channel/videos' ]; then
          echo 'ERROR: This channel does not have a videos tab' >&2
          exit 1
        fi
        echo '{"entries":[{"id":"AAAAAAAAAAA"}]}'
        """)
        let root = try #require(URL(string: "https://www.youtube.com/@channel"))
        let item = try await YTDLPClient().probe(url: root, binaries: binaries)
        #expect(item.collection?.entries.first?.url?.query == "v=AAAAAAAAAAA")
        #expect(item.collection?.allowsFollowing == false)
        await #expect(throws: YTDLPError.self) {
            try await YTDLPClient().probe(url: root.appendingPathComponent("videos"), binaries: binaries)
        }
    }

    @Test func `a channel without regular videos combines the Shorts and Streams tab results`() async throws {
        let binaries = try engine("""
        for last; do :; done
        if [ "$last" = 'https://www.youtube.com/@workshop/videos' ]; then
          echo '{"entries":[]}'
          exit 0
        fi
        echo '{"_type":"playlist","entries":[
          {"_type":"playlist","webpage_url":"https://www.youtube.com/@workshop/shorts",
           "entries":[{"id":"AAAAAAAAAAA"}]},
          {"_type":"playlist","webpage_url":"https://www.youtube.com/@workshop/streams",
           "entries":[{"id":"BBBBBBBBBBB"},{"id":"AAAAAAAAAAA"}]}
        ]}'
        """)
        let root = try #require(URL(string: "https://www.youtube.com/@workshop"))
        let item = try await YTDLPClient().probe(url: root, binaries: binaries)
        #expect(item.collection?.entries.compactMap(\.url).map(\.query) == ["v=AAAAAAAAAAA", "v=BBBBBBBBBBB"])
        #expect(item.collection?.allowsFollowing == false)
    }

    @Test func `a positional video disables following even next to a stable page`() throws {
        let page = try #require(URL(string: "https://example.com/post"))
        let stable = CollectionEntry(id: "one", title: "First", url: page)
        let indexed = CollectionEntry(id: "post-2", title: "Second", url: page, playlistIndex: 2)
        var result = CollectionListing(title: "Clips", entries: [stable])
        #expect(result.allowsFollowing)
        result.entries.append(indexed)
        #expect(!result.allowsFollowing)
    }

    @Test(arguments: ["multi_video", "playlist"])
    func `resolved post videos keep their own index and never retain a stream URL`(kind: String) async throws {
        let binaries = try engine("""
        echo '{"_type":"\(kind)", "webpage_url":"https://example.com/post", "entries":[
          {"id":"a","url":"https://example.com/media/a.mp4?token=sample","webpage_url":"https://example.com/post",
           "playlist_index":1},
          {"id":"b","formats":[{"url":"https://example.com/media/b.mp4"}],"playlist_index":3},
          {"id":"c","webpage_url":"https://example.com/post","playlist_index":4},
          {"id":"d","url":"https://example.com/media/d.mp4","availability":"private","playlist_index":5},
          {"id":"https://example.com/media?token=sample","url":"https://example.com/file.mp4","playlist_index":6}
        ]}'
        """)
        let post = try #require(URL(string: "https://example.com/post?item=12"))
        let item = try await YTDLPClient().probe(url: post, binaries: binaries)
        let result = try #require(item.collection)
        #expect(result.entries.compactMap(\.url) == [post, post])
        #expect(result.entries.compactMap(\.playlistIndex) == [1, 3])
        #expect(!result.allowsFollowing)
        #expect(result.entries.compactMap { $0.url == nil ? nil : $0.id } == ["a", "b"])
        let encoded = try #require(String(data: JSONEncoder().encode(result), encoding: .utf8))
        #expect(!encoded.contains("token"))
    }

    @Test func `the selected index resolves one video and overrides the default download limit`() async throws {
        let binaries = try engine("""
        case "$*" in
          *-j*"--playlist-items 3"*) echo '{"id":"b","title":"Second","playlist_index":3}' ;;
          *) exit 1 ;;
        esac
        """)
        let post = try #require(URL(string: "https://example.com/post"))
        let selection = ["--playlist-items", "3"]
        let item = try await YTDLPClient().probe(url: post, binaries: binaries, extraArguments: selection)
        #expect(item.collection == nil)
        #expect(item.id == "b")
        let arguments = YTDLPClient.downloadArguments(
            in: scratch.folder(), progressTemplate: "download:@P", extraArguments: selection,
        )
        #expect(arguments.filter { $0 == "--playlist-items" }.count == 1)
        #expect(zip(arguments, arguments.dropFirst()).contains { $0 == "--playlist-items" && $1 == "3" })
    }

    @Test func `probe lists collections without expanding a video with playlist context`() async throws {
        let folder = scratch.folder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let log = folder.appendingPathComponent("arguments")
        let script = folder.appendingPathComponent("yt-dlp")
        let body = """
        #!/bin/sh
        printf '%s\\n' "$@" > '\(log.path)'
        echo '{"id":"a","title":"Video","playlist_id":"list","playlist_index":2,"formats":[]}'
        """
        try Data(body.utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let url = try #require(URL(string: "https://www.youtube.com/watch?v=AAAAAAAAAAA&list=test"))
        let item = try await YTDLPClient().probe(url: url, binaries: .init(ytdlp: script, ffmpegDirectory: nil))
        let arguments = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(arguments.last == url.absoluteString)
        #expect(Set(["--flat-playlist", "-J", "--skip-download", "--no-playlist"]).isSubset(of: arguments))
        #expect(arguments.contains("--ignore-config"))
        #expect(!arguments.contains("--playlist-items"))
        #expect(item.collection == nil)
        #expect(item.title == "Video")
    }

    @Test func `a page that becomes a playlist between probe and download cannot fetch every entry`() {
        let arguments = YTDLPClient.downloadArguments(in: scratch.folder(), progressTemplate: "download:@P")
        #expect(arguments.contains("--no-playlist"))
        #expect(arguments.contains("--ignore-config"))
        #expect(zip(arguments, arguments.dropFirst()).contains { $0 == "--playlist-items" && $1 == "1" })
    }

    @Test func `a stalled collection probe times out`() async throws {
        let folder = scratch.folder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = folder.appendingPathComponent("yt-dlp")
        try Data("#!/bin/sh\nexec sleep 5\n".utf8).write(to: script)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let client = YTDLPClient(probeTimeout: .milliseconds(200))
        let url = try #require(URL(string: "https://example.com/playlist"))
        let started = ContinuousClock.now
        await #expect(throws: YTDLPError.self) {
            try await client.probe(url: url, binaries: .init(ytdlp: script, ffmpegDirectory: nil))
        }
        #expect(started.duration(to: .now) < .seconds(4))
    }
}
