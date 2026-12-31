import Foundation

extension AppSettings {
    /// The ordinary controls remain the default for every intake path. Loading
    /// a named preset copies those values, so later edits leave the preset intact.
    var qualityPreset: QualityPreset {
        get {
            QualityPreset(
                quality: quality, format: format, codec: videoCodec, container: videoContainer, audio: audioOutput,
            )
        }
        set {
            quality = newValue.quality
            format = newValue.format
            videoCodec = newValue.codec
            videoContainer = newValue.container
            audioFormat = newValue.audio.format
            audioBitrate = newValue.audio.bitrate
        }
    }

    var presetNames: [String] {
        qualityPresets.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func canSavePreset(named name: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && !qualityPresets.keys.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    func savePreset(named name: String) {
        guard canSavePreset(named: name) else { return }
        qualityPresets[name.trimmingCharacters(in: .whitespacesAndNewlines)] = qualityPreset
    }
}
