import SwiftUI

/// The card's quality picker for "Ask each time": one chip per option, best first.
/// The first chip is the default and shows when it starts on its own; the manager
/// keeps that deadline, so it starts even while the card is scrolled away.
struct QualityChips: View {
    let options: [QualityOption]
    let deadline: Date?
    let onChoose: (QualityChoice) -> Void

    @Environment(\.windowIsVisible) private var windowIsVisible
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if DEBUG
        @Environment(\.cardSnapshot) private var snapshot
    #endif

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(options.enumerated()), id: \.element.id) { index, option in
                    chip(option, isDefault: index == 0)
                }
            }
        }
        .frame(height: 24)
    }

    /// Count back from the deadline so a picker uncovered mid-second still ticks on time.
    static func ticks(until deadline: Date, from now: Date, visible: Bool) -> [Date] {
        guard visible else { return [] }
        // Bound the schedule even if the wall clock moves backwards.
        return stride(from: deadline, to: now, by: -1).prefix(Int(DownloadManager.choiceWait)).reversed()
    }

    @ViewBuilder
    private func countdown(until deadline: Date) -> some View {
        #if DEBUG
            let now = snapshot?.date ?? Date.now
            let visible = windowIsVisible && snapshot == nil
        #else
            let now = Date.now
            let visible = windowIsVisible
        #endif
        let ticks = Self.ticks(until: deadline, from: now, visible: visible)
        if ticks.isEmpty {
            badge(until: deadline, at: now)
        } else {
            TimelineView(.explicit([now] + ticks)) { context in
                badge(until: deadline, at: context.date)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: context.date)
            }
        }
    }

    private func badge(until deadline: Date, at now: Date) -> some View {
        let seconds = max(0, Int(deadline.timeIntervalSince(now).rounded(.up)))
        return Text("\(seconds)s")
            .font(.system(size: 10, weight: .bold).monospacedDigit())
            .foregroundStyle(.white.opacity(0.75))
            .padding(.horizontal, 5)
            .frame(height: 16)
            .background(Capsule().fill(.black.opacity(0.25)))
            .contentTransition(.numericText(countsDown: true))
    }

    private func chip(_ option: QualityOption, isDefault: Bool) -> some View {
        Button { onChoose(option.choice) } label: {
            HStack(spacing: 5) {
                Text(option.label).font(.system(size: 12, weight: .bold))
                if let size = Format.size(option.bytes) {
                    Text(size)
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(isDefault ? 0.75 : 0.55))
                }
                if isDefault, let deadline {
                    countdown(until: deadline)
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(Capsule().fill(isDefault ? AnyShapeStyle(D.progressFill) : AnyShapeStyle(.black.opacity(0.45))))
            .overlay { Capsule().strokeBorder(.white.opacity(isDefault ? 0.25 : 0.12)) }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(isDefault ? "Starts on its own when the countdown ends" : "Download in \(option.label)")
    }
}
