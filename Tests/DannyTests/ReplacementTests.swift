@testable import Danny
import Foundation
import Testing

@MainActor
struct ReplacementTests {
    private let scratch = TestScratch()
    private let folder: URL
    private let engine = ExistingFileTests.FakeEngine()
    private let manager: DownloadManager
    private let id: UUID

    init() throws {
        folder = scratch.folder()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let settings = AppSettings(defaults: scratch.defaults())
        settings.downloadDirectory = folder
        settings.downloadsOnlyOnWiFi = true
        let manager = DownloadManager(
            settings: settings, client: engine,
            binaries: .init(ytdlp: URL(fileURLWithPath: "/bin/sh"), ffmpegDirectory: nil),
            persists: false, keepAwake: KeepAwakeTests.FakeKeepAwake(),
            network: NetworkTests.FakeNetworkPath(isMetered: true),
        )
        self.manager = manager
        manager.moveToTrash = { try FileManager.default.removeItem(at: $0) }
        try manager.add(url: #require(URL(string: "https://example.com/clip")))
        id = try #require(manager.items.first?.id)
        manager.updateItem(id) { $0.videoID = "abc" }
    }

    private func file(_ name: String) throws -> URL {
        let file = folder.appendingPathComponent(name)
        try Data("existing".utf8).write(to: file)
        return file
    }

    private func confirm(_ file: URL) async {
        await manager.askAboutExisting(id, file: file)
        manager.resolveExisting(id: id, with: .replace)
    }

    private func start() async throws -> DownloadItem {
        manager.settings.downloadsOnlyOnWiFi = false
        manager.pump()
        for _ in 0 ..< 200 where manager.items.first?.status.isActive == true {
            try await Task.sleep(for: .milliseconds(10))
        }
        return try #require(manager.items.first)
    }

    @Test func `replacing a Keep Both collision preserves the original and the confirmed number`() async throws {
        let original = try file("Clip [abc].mp4")
        let conflict = try file("Clip [abc] (2).mp4")
        manager.updateItem(id) {
            $0.existingFilePolicy = .keepBoth
            $0.run = DownloadRun(
                directory: folder, format: [], output: YTDLPClient.outputArguments(in: folder, suffix: " (2)"),
            )
        }
        await confirm(conflict)
        let done = try await start()
        #expect(done.status == .finished)
        #expect(engine.calledSuffixes == [" (2)"])
        #expect(FileManager.default.fileExists(atPath: original.path))
        #expect(!FileManager.default.fileExists(atPath: conflict.path))
        #expect(done.existingFile == nil)
        #expect(done.existingFilePolicy == nil)
    }

    @Test func `a vanished selection cannot authorize replacing a different file`() async throws {
        let original = try file("Clip [abc].mp4")
        let conflict = try file("Clip [abc] (2).mp4")
        await confirm(conflict)
        try FileManager.default.removeItem(at: conflict)
        let done = try await start()
        #expect(done.status == .failed)
        #expect(done.existingFilePolicy == nil)
        #expect(FileManager.default.fileExists(atPath: original.path))
        #expect(engine.calledSuffixes.isEmpty)
    }

    @Test(arguments: ["Other [xyz] (2).mp4", "Clip [abc] (2).mp3", "Clip [abc].f137.mp4", "Clip [abc] (2).mp4"])
    func `replace validates the selected location file type and current ID`(name: String) async throws {
        let original = try file("Clip [abc].mp4")
        let selected: URL
        if name == "Clip [abc] (2).mp4" {
            let other = scratch.folder()
            try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
            selected = other.appendingPathComponent(name)
            try Data().write(to: selected)
        } else {
            selected = try file(name)
        }
        await confirm(selected)
        let done = try await start()
        #expect(done.status == .failed)
        #expect(FileManager.default.fileExists(atPath: original.path))
        #expect(FileManager.default.fileExists(atPath: selected.path))
        #expect(engine.calledSuffixes.isEmpty)
    }

    @Test func `a symlink that appears after confirmation is left untouched`() async throws {
        let original = try file("Clip [abc].mp4")
        let conflict = try file("Clip [abc] (2).mp4")
        await confirm(conflict)
        try FileManager.default.removeItem(at: conflict)
        try FileManager.default.createSymbolicLink(at: conflict, withDestinationURL: original)
        let done = try await start()
        #expect(done.status == .failed)
        #expect(FileManager.default.fileExists(atPath: original.path))
        #expect(FileManager.default.fileExists(atPath: conflict.path))
    }

    @Test func `a numbered clip keeps its range and copy number on replacement`() async throws {
        let clip = try #require(ClipRange(start: "1.5", end: "5"))
        manager.updateItem(id) { $0.clip = clip }
        let full = try file("Clip [abc].mp4")
        let original = try file("Clip [abc clip-1500-5000].mp4")
        let conflict = try file("Clip [abc clip-1500-5000] (3).mp4")
        await confirm(conflict)
        let output = try await manager.existingFileCheck(
            for: id, videoID: "abc clip-1500-5000", choice: .video(maxHeight: nil), in: folder,
        )
        #expect(output?.contains(where: { $0.hasSuffix("[%(id)s clip-1500-5000] (3).%(ext)s") }) == true)
        #expect(FileManager.default.fileExists(atPath: full.path))
        #expect(FileManager.default.fileExists(atPath: original.path))
        #expect(!FileManager.default.fileExists(atPath: conflict.path))
    }
}
