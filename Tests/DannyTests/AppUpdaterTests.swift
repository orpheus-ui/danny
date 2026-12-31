@testable import Danny
import Foundation
import Sparkle
import Testing

@MainActor
struct AppUpdaterTests {
    private let scratch = TestScratch()
    private let manager: DownloadManager
    private let updater: AppUpdater

    init() {
        let settings = AppSettings(defaults: scratch.defaults())
        settings.downloadsOnlyOnWiFi = true
        manager = DownloadManager(
            settings: settings, binaries: .missing, persists: false,
            keepAwake: KeepAwakeTests.FakeKeepAwake(), network: NetworkTests.FakeNetworkPath(isMetered: true),
        )
        updater = AppUpdater(manager: manager)
    }

    @Test func `the production bundle opts into signed feeds and out of automatic updates`() {
        let info = Bundle.main.infoDictionary ?? [:]
        #expect(info["SUEnableAutomaticChecks"] as? Bool == false)
        #expect(info["SUAutomaticallyUpdate"] as? Bool == false)
        #expect(info["SURequireSignedFeed"] as? Bool == true)
        #expect(info["SURequireFeedBundleIdentifier"] as? Bool == true)
        #expect(info["SUVerifyUpdateBeforeExtraction"] as? Bool == true)
        #expect(info["SUAllowsKeyRotationBeforeExtraction"] as? Bool == false)
        #expect(updater.responds(to: NSSelectorFromString("updater:shouldProceedWithUpdate:updateCheck:error:")))
        #expect(updater
            .responds(to: NSSelectorFromString("updater:shouldPostponeRelaunchForUpdate:untilInvokingBlock:")))
        #expect(updater.responds(to: NSSelectorFromString("updater:didAbortWithError:")))
    }

    @Test func `local unversioned builds cannot start the production updater`() throws {
        try #require(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String == "1")
        updater.start()
        #expect(!updater.isRunning)
        #expect(!updater.canCheck)
        #expect(updater.status != nil)
    }

    @Test func `automatic installs require separate consent again after disabling update checks`() {
        #expect(!updater.automaticallyChecks)
        #expect(!updater.automaticallyInstalls)
        updater.automaticallyInstalls = true
        #expect(!updater.automaticallyInstalls)
        updater.automaticallyChecks = true
        #expect(!updater.automaticallyInstalls)
        updater.automaticallyInstalls = true
        #expect(updater.automaticallyInstalls)
        updater.automaticallyChecks = false
        updater.automaticallyChecks = true
        #expect(!updater.automaticallyInstalls)
    }

    @Test func `only a signed direct archive for the matching Danny release can install`() {
        let valid = "https://github.com/orpheus-ui/danny/releases/download/v0.2.0/Danny-0.2.0.zip"
        #expect(AppUpdater.acceptsUpdate(signed: true, url: URL(string: valid)))
        #expect(!AppUpdater.acceptsUpdate(signed: false, url: URL(string: valid)))
        #expect(!AppUpdater.acceptsUpdate(signed: true, url: nil))
        for (source, replacement) in [
            ("https:", "http:"), ("github.com", "github.com.example.com"), ("v0.2.0", "v0.1.0"),
            ("danny", "other"), ("zip", "dmg"), ("zip", "zip?token=test"),
        ] {
            let link = URL(string: valid.replacingOccurrences(of: source, with: replacement))
            #expect(!AppUpdater.acceptsUpdate(signed: true, url: link))
        }
    }

    @Test func `a manual restart waits through a new job and hands off exactly once`() async throws {
        let first = try #require(URL(string: "https://example.com/one"))
        let second = try #require(URL(string: "https://example.com/two"))
        manager.add(url: first)
        var installs = 0
        let postponed = updater.postponeIfBusy { installs += 1 }
        #expect(postponed)
        let id = try #require(manager.items.first?.id)
        manager.cancel(id: id)
        manager.add(url: second)
        await Task.yield()
        #expect(installs == 0)
        let next = try #require(manager.items.first { $0.sourceURL == second })
        manager.cancel(id: next.id)
        for _ in 0 ..< 100 where installs == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(installs == 1)
        #expect(manager.activity.installingUpdate)
        #expect(!manager.add(url: first))
        updater.resetHandoff()
        #expect(manager.isSafeToUpdate)
    }

    @Test func `a second restart request cannot bypass a postponed installation`() throws {
        let delegate: any SPUUpdaterDelegate = updater
        let driver = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: delegate, userDriverDelegate: nil,
        )
        try manager.add(url: #require(URL(string: "https://example.com/video")))
        #expect(delegate.updaterShouldRelaunchApplication?(driver.updater) ?? true)
        let postponed = updater.postponeIfBusy { Issue.record("Unexpected install") }
        #expect(postponed)
        #expect(!(delegate.updaterShouldRelaunchApplication?(driver.updater) ?? true))
        #expect(!manager.activity.installingUpdate)
    }

    @Test func `an aborted update cannot restart later`() async throws {
        try manager.add(url: #require(URL(string: "https://example.com/video")))
        let id = try #require(manager.items.first?.id)
        let postponed = updater.postponeIfBusy { Issue.record("Unexpected install") }
        #expect(postponed)
        updater.resetHandoff()
        manager.cancel(id: id)
        await Task.yield()
        #expect(manager.isSafeToUpdate)
        let immediate = updater.postponeIfBusy { Issue.record("Already idle") }
        #expect(!immediate)
        #expect(manager.activity.installingUpdate)
    }
}
