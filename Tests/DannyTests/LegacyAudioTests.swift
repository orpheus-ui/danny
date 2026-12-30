@testable import Danny
import Foundation
import Testing

@MainActor
struct LegacyAudioTests {
    private let scratch = TestScratch()

    @Test(arguments: [
        (#"{"id":"abc","title":"Clip"}"#, "example.com"),
        (#"{"id":"abc","title":"Clip","webpage_url":"https://www.media.example.org/watch"}"#, "media.example.org"),
        (#"{"id":"abc","title":"Clip","webpage_url_domain":"cdn.example.org"}"#, "cdn.example.org"),
        (#"{"id":"abc","title":"Clip","webpage_url":"https://m.example.com/watch"}"#, "m.example.com"),
    ])
    func `the title and site template uses the rendered domain and keeps unrelated partials`(
        json: String, domain: String,
    ) async throws {
        let folder = scratch.folder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var item = try DownloadItem(url: #require(URL(string: "https://www.example.com/watch")))
        item.videoID = "abc"
        let prefix = String(repeating: "a", count: 98)
        item.title = prefix + ":🙂"
        let metadata = try JSONDecoder().decode(VideoMetadata.self, from: Data(json.utf8))
        var run = DownloadRun(
            directory: folder, format: ["-f", "ba/b", "-x"],
            output: YTDLPClient.outputArguments(in: folder, template: .titleAndSite, suffix: " (2)"),
        )
        let matched = "\(prefix)： - \(domain) [abc] (2).webm.part"
        let untouched = "\(prefix)： - www.example.com [abc] (2).webm.part"
        for name in [matched, untouched] {
            try Data([1]).write(to: folder.appendingPathComponent(name))
        }
        let source = LegacyAudioSource(item, metadata: metadata)
        try await run.stageLegacyAudio(for: source, shared: false)
        let workspace = AudioWorkspace(in: folder, id: item.id)
        #expect(try Data(contentsOf: workspace.folder.appendingPathComponent(matched)) == Data([1]))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent(matched).path))
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent(untouched).path))
    }

    @Test func `an exact 120 byte title keeps the last complete scalar and ignores near matches`() async throws {
        let folder = scratch.folder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var item = try DownloadItem(url: #require(URL(string: "https://example.com/watch")))
        item.videoID = "abc"
        let prefix = String(repeating: "é", count: 60)
        item.title = prefix + "suffix"
        let matched = "\(prefix) [abc].m4a.part"
        let others = ["\(prefix.dropLast()) [abc].m4a.part", "\(item.title) [abc].m4a.part"]
        for name in others + [matched] {
            try Data([1]).write(to: folder.appendingPathComponent(name))
        }
        var run = DownloadRun(directory: folder, format: ["-x"], output: YTDLPClient.outputArguments(in: folder))
        try await run.stageLegacyAudio(for: LegacyAudioSource(item), shared: false)
        let workspace = AudioWorkspace(in: folder, id: item.id)
        #expect(try Data(contentsOf: workspace.folder.appendingPathComponent(matched)) == Data([1]))
        #expect(others.allSatisfy { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) })
    }
}
