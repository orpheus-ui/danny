@testable import Danny
import QuartzCore
import Testing

/// The light's passes end with its bar, so a card that finished or went leaves nothing
/// waking behind it.
@MainActor
struct ProgressLightTests {
    @Test func `a remounted light joins a pass already in progress`() throws {
        let light = ProgressLight.LightView()
        light.update(trackWidth: 200, isRunning: false)
        let band = try #require(light.layer?.sublayers?.first)
        let before = band.convertTime(CACurrentMediaTime(), from: nil)
        light.pass(at: ProgressSweep.period + 1.5)
        let after = band.convertTime(CACurrentMediaTime(), from: nil)
        let move = try #require(band.animation(forKey: "pass"))
        #expect(move.beginTime >= before - 1.501)
        #expect(move.beginTime <= after - 1.499)
        light.stop()
        light.pass(at: ProgressSweep.duration + 0.1)
        #expect(band.animation(forKey: "pass") == nil)
    }

    @Test func `a bar that leaves the list stops its light and is released`() async throws {
        var view: ProgressLight.LightView? = ProgressLight.LightView()
        weak var light = view
        view?.update(trackWidth: 200, isRunning: true)
        try await Task.sleep(for: .milliseconds(50)) // the passes are under way

        if let view { ProgressLight.dismantleNSView(view, coordinator: ()) }
        view = nil
        for _ in 0 ..< 100 where light != nil {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(light == nil)
    }
}
