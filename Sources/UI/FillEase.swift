import SwiftUI

/// Reveal a fill already drawn at its destination width. Only the mask moves,
/// in the render server, so the window and Metal fill need no per-frame updates.
final class FillEase {
    private static let interval = LiveProgress.interval / .seconds(1)
    private static let rate = 30
    private var lastChange: TimeInterval?
    private var lastTrackWidth: CGFloat?
    let mask = CALayer()

    init() {
        mask.anchorPoint = .zero
        mask.backgroundColor = NSColor.black.cgColor
        mask.cornerRadius = D.Size.progressHeight / 2
    }

    func move(
        to width: CGFloat, trackWidth: CGFloat, layoutDirection: LayoutDirection = .leftToRight,
        at now: TimeInterval = CACurrentMediaTime(),
    ) {
        let previous = mask.bounds.width
        let leading: CGFloat = layoutDirection == .rightToLeft ? 1 : 0
        let layoutChanged = lastTrackWidth != trackWidth || mask.anchorPoint.x != leading
        guard layoutChanged || previous != width else { return }
        lastTrackWidth = trackWidth
        let elapsed = now - (lastChange ?? now)
        lastChange = now
        let shown = mask.presentation()?.bounds.width ?? previous
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mask.anchorPoint.x = leading
        mask.position.x = width * leading
        mask.bounds.size = CGSize(width: width, height: D.Size.progressHeight)
        CATransaction.commit()

        // A resize changes geometry, even if simultaneous progress leaves the same target.
        // Snap on first placement, resize and resets (e.g. when a total becomes known).
        guard !layoutChanged, previous > 0, width > previous, width > shown else {
            stop()
            return
        }

        // A report just inside the throttle window can leave two seconds between
        // updates. Follow that cadence. After a longer stall, start fresh.
        let cadence = elapsed < 3 * Self.interval ? elapsed : Self.interval
        let duration = min(max(cadence, Self.interval), 2 * Self.interval)
        let count = max(1, Int(duration * Double(Self.rate)))
        let animation = CAKeyframeAnimation(keyPath: "bounds.size.width")
        animation.duration = duration
        let rate = Float(Self.rate)
        animation.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: rate, preferred: rate)
        // Discrete values cap changes even on fast displays. Each has two boundaries,
        // and the model layer supplies the last step exactly at the reported width.
        animation.calculationMode = .discrete
        animation.keyTimes = (0 ... count).map { NSNumber(value: Double($0) / Double(count)) }
        animation.values = (0 ..< count).map { index in
            let fraction = CGFloat(index) / CGFloat(count)
            return NSNumber(value: shown + (width - shown) * fraction)
        }
        mask.add(animation, forKey: "width")
    }

    func stop() {
        mask.removeAnimation(forKey: "width")
    }
}
