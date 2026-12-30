@testable import Danny
import SwiftUI
import Testing

@MainActor
struct FillEaseTests {
    @Test func `the reveal stays pinned to the leading edge in either layout direction`() {
        let ease = FillEase()
        ease.move(to: 120, trackWidth: 600, layoutDirection: .rightToLeft)
        #expect(ease.mask.anchorPoint.x == 1)
        #expect(ease.mask.position.x == 120)
        ease.move(to: 180, trackWidth: 600, layoutDirection: .rightToLeft)
        #expect(ease.mask.position.x == 180)
        #expect(ease.mask.animation(forKey: "width") != nil)
        ease.move(to: 180, trackWidth: 600, layoutDirection: .leftToRight)
        #expect(ease.mask.anchorPoint.x == 0)
        #expect(ease.mask.position.x == 0)
        #expect(ease.mask.animationKeys() == nil)
    }

    @Test func `a resize places the fill immediately and cancels an ongoing reveal`() {
        let ease = FillEase()
        ease.move(to: 300, trackWidth: 600, at: 0)
        ease.move(to: 500, trackWidth: 1000, at: 1)
        #expect(ease.mask.bounds.width == 500)
        #expect(ease.mask.animationKeys() == nil)
        ease.move(to: 550, trackWidth: 1000, at: 2)
        #expect(ease.mask.animation(forKey: "width") != nil)
        ease.move(to: 550, trackWidth: 1100, at: 2.2)
        #expect(ease.mask.animationKeys() == nil)
        ease.move(to: 600, trackWidth: 1100, at: 3)
        #expect(ease.mask.animation(forKey: "width") != nil)
    }

    @Test func `a bar takes its first width and rests without an animation`() {
        let ease = FillEase()
        ease.move(to: 120, trackWidth: 600)
        #expect(ease.mask.bounds.width == 120)
        #expect(ease.mask.anchorPoint.x == 0)
        #expect(ease.mask.cornerRadius == D.Size.progressHeight / 2)
        #expect(ease.mask.animationKeys() == nil)
        ease.move(to: 120, trackWidth: 600)
        #expect(ease.mask.animationKeys() == nil)
    }

    @Test func `the reveal moves in even steps up to the next progress line`() throws {
        let ease = FillEase()
        ease.move(to: 100, trackWidth: 600, at: 0)
        ease.move(to: 200, trackWidth: 600, at: 1)
        let animation = try #require(ease.mask.animation(forKey: "width") as? CAKeyframeAnimation)
        let values = try #require(animation.values as? [NSNumber])
        let times = try #require(animation.keyTimes)
        #expect(animation.keyPath == "bounds.size.width")
        #expect(animation.calculationMode == .discrete)
        #expect(animation.isRemovedOnCompletion)
        #expect(animation.duration == LiveProgress.interval / .seconds(1))
        #expect(animation.preferredFrameRateRange.maximum == 30)
        #expect(Double(values.count) / animation.duration == 30)
        // A discrete step needs both its start and its end boundary.
        try #require(times.count == values.count + 1)
        let widths = values.map(\.doubleValue) + [Double(ease.mask.bounds.width)]
        for index in widths.indices {
            let fraction = Double(index) / Double(values.count)
            #expect(abs(times[index].doubleValue - fraction) < 1e-6)
            #expect(abs(widths[index] - (100 + 100 * fraction)) < 1e-6)
        }
        #expect(ease.mask.bounds.width == 200)
    }

    @Test func `the reveal follows slower updates but a stall cannot create a long animation`() throws {
        let ease = FillEase()
        ease.move(to: 100, trackWidth: 600, at: 0)
        ease.move(to: 100, trackWidth: 600, at: 0.8) // An identical update must not reset the clock.
        ease.move(to: 130, trackWidth: 600, at: 1.2)
        let slower = try #require(ease.mask.animation(forKey: "width") as? CAKeyframeAnimation)
        #expect(slower.duration == 1.2)
        #expect(slower.values?.count == 36)
        ease.move(to: 150, trackWidth: 600, at: 60)
        let resumed = try #require(ease.mask.animation(forKey: "width") as? CAKeyframeAnimation)
        #expect(resumed.duration == 1)
        let values = try #require(resumed.values as? [NSNumber])
        #expect(Double(values.count) / resumed.duration <= 30)
        #expect(values.allSatisfy { $0.doubleValue <= 150 })
        #expect(ease.mask.bounds.width == 150)
    }

    @Test func `a reset cancels the running animation immediately`() {
        let ease = FillEase()
        ease.move(to: 100, trackWidth: 600)
        ease.move(to: 200, trackWidth: 600)
        ease.move(to: 60, trackWidth: 600)
        #expect(ease.mask.bounds.width == 60)
        #expect(ease.mask.animationKeys() == nil)
    }

    @Test func `the fill follows reports arriving every two seconds`() throws {
        let ease = FillEase()
        ease.move(to: 100, trackWidth: 600, at: 0)
        ease.move(to: 160, trackWidth: 600, at: 2)
        let animation = try #require(ease.mask.animation(forKey: "width") as? CAKeyframeAnimation)
        #expect(animation.duration == 2)
        #expect(animation.values?.count == 60)
        #expect(ease.mask.bounds.width == 160)
    }

    @Test func `a remounted bar snaps to current progress`() {
        let ease = FillEase()
        ease.move(to: 0, trackWidth: 600)
        ease.move(to: 150, trackWidth: 600)
        #expect(ease.mask.animationKeys() == nil)
        ease.move(to: 300, trackWidth: 600)
        ease.stop()
        #expect(ease.mask.animationKeys() == nil)
        #expect(ease.mask.bounds.width == 300)
    }
}
