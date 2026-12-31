@testable import Danny
import Testing

@MainActor
struct SponsorBlockSettingsTests {
    private let scratch = TestScratch()

    @Test func `new and unrecognized preferences leave external lookups off`() {
        let defaults = scratch.defaults()
        #expect(AppSettings(defaults: defaults).sponsorBlockMode == .off)
        defaults.set("unknown", forKey: "sponsorBlockMode")
        #expect(AppSettings(defaults: defaults).sponsorBlockMode == .off)
    }

    @Test(arguments: SponsorBlockMode.allCases)
    func `the selected mode persists independently of existing chapters`(mode: SponsorBlockMode) {
        let defaults = scratch.defaults()
        let settings = AppSettings(defaults: defaults)
        settings.embedVideoChapters = true
        settings.sponsorBlockMode = .skip
        settings.sponsorBlockMode = mode
        let restored = AppSettings(defaults: defaults)
        #expect(restored.sponsorBlockMode == mode)
        #expect(restored.embedVideoChapters)
    }
}
