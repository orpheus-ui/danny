import Foundation

// MARK: - Quality pick

extension DownloadManager {
    /// The quality for this run: the card's pick, else the setting's. With "Ask each
    /// time", the card shows the options and nil comes back: the run ends, freeing
    /// its slot, and `choose` queues the item again.
    func qualityChoice(
        for itemID: UUID,
        metadata: VideoMetadata,
        preset: QualityPreset? = nil,
        wait: TimeInterval = choiceWait,
    ) -> QualityChoice? {
        guard let item = items.first(where: { $0.id == itemID }) else { return nil }
        if let picked = item.quality { return picked }
        let preset = preset ?? item.qualityOverride ?? settings.qualityPreset
        if let choice = preset.quality.choice { return choice }

        let options = QualitySelection.options(
            from: metadata.formats ?? [], format: preset.format, codec: preset.codec, container: preset.container,
        )
        guard options.count > 1, let first = options.first else {
            return options.first?.choice ?? .video(maxHeight: nil)
        }
        let deadline = Date.now.addingTimeInterval(wait)
        let wake = ContinuousClock.now.advanced(by: .seconds(wait))
        updateItem(itemID) {
            $0.status = .choosing
            $0.qualityOptions = options
            $0.choiceDeadline = deadline
        }
        saveSoon()
        // Unanswered, the first option (the best the format setting allows) starts.
        Task { [weak self] in
            try? await Task.sleep(until: wake, clock: .continuous)
            // Only this prompt's timer: a retried card asks again with a new deadline.
            guard let self, let item = items.first(where: { $0.id == itemID }),
                  item.status == .choosing, item.choiceDeadline == deadline else { return }
            choose(id: itemID, choice: first.choice)
        }
        return nil
    }

    static let choiceWait: TimeInterval = 10

    /// Starts a card that is waiting for its quality.
    func choose(id: UUID, choice: QualityChoice) {
        guard items.contains(where: { $0.id == id && $0.status == .choosing && $0.qualityOptions != nil })
        else { return }
        updateItem(id) {
            $0.quality = choice
            $0.qualityOptions = nil
            $0.choiceDeadline = nil
            $0.status = .queued
        }
        saveSoon()
        pump()
    }
}
