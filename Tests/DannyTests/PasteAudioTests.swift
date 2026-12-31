@testable import Danny
import Foundation
import Testing

@MainActor
struct PasteAudioTests {
    private let scratch = TestScratch()

    @Test func `audio paste refuses an empty clipboard, unsupported schemes and missing hosts`() {
        let defaults = AppSettings(defaults: scratch.defaults()).qualityPreset
        for url in [nil, URL(string: "ftp://example.com/clip"), URL(string: "https:///clip")] {
            #expect(AudioPaste(url: url, defaults: defaults) == nil)
        }
    }

    @Test(arguments: AudioFormat.allCases)
    func `audio paste starts from the saved format and changes only the new card`(format: AudioFormat) throws {
        let defaults = scratch.defaults()
        let settings = AppSettings(defaults: defaults)
        settings.downloadsOnlyOnWiFi = true
        settings.quality = .upTo720
        settings.audioFormat = format
        settings.audioBitrate = .kbps256
        settings.savePreset(named: "Desk")
        let saved = settings.qualityPreset
        let manager = DownloadManager(
            settings: settings, client: NetworkTests.RecordingEngine(),
            binaries: YTDLPClient.Binaries(ytdlp: URL(fileURLWithPath: "/bin/sh"), ffmpegDirectory: nil),
            persists: false, keepAwake: KeepAwakeTests.FakeKeepAwake(),
            network: NetworkTests.FakeNetworkPath(isMetered: true),
        )
        let link = LinkIntake.link(from: "Watch https://example.com/clip")
        var request = try #require(AudioPaste(url: link, defaults: settings.qualityPreset))
        #expect(request.url == link)
        #expect(request.preset.quality == .audioOnly)
        #expect(request.preset.audio == saved.audio)
        request.preset.audio.format = format == .mp3 ? .m4a : .mp3
        request.preset.audio.bitrate = .kbps128
        #expect(manager.items.isEmpty)
        #expect(manager.add(url: request.url, qualityOverride: request.preset))
        #expect(manager.items.first?.qualityOverride == request.preset)
        #expect(!manager.add(url: request.url, qualityOverride: saved))
        let next = try #require(URL(string: "https://example.com/video"))
        #expect(manager.add(url: next))
        #expect(manager.items.first?.qualityOverride == nil)
        #expect(settings.qualityPreset == saved)
        let restored = AppSettings(defaults: defaults)
        #expect(restored.qualityPreset == saved)
        #expect(restored.qualityPresets["Desk"] == saved)
    }
}
