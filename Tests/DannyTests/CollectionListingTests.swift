@testable import Danny
import Foundation
import Testing

struct CollectionListingTests {
    private let scratch = TestScratch()

    private func listing(_ json: String) throws -> CollectionListing {
        let metadata = try JSONDecoder().decode(VideoMetadata.self, from: Data(json.utf8))
        return try #require(metadata.collection)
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
          {"url":"https://example.com/media.mp4?token=test"},
          {"_type":"video","url":"https://example.com/stream","webpage_url":"https://example.com/page"}
        ]}
        """)
        #expect(result.entries.count == 13)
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
