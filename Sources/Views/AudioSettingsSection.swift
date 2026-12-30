import SwiftUI

struct AudioSettingsSection: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        @Bindable var settings = settings
        Section("Audio only") {
            Picker("Audio format", selection: $settings.audioFormat) {
                ForEach(AudioFormat.allCases) { Text($0.label).tag($0) }
            }
            if settings.audioFormat != .original {
                Picker("Bitrate when converting", selection: $settings.audioBitrate) {
                    ForEach(AudioBitrate.allCases) { Text($0.label).tag($0) }
                }
            }
            SettingsNote(
                "Applies to audio-only downloads and the Audio choice on a card. "
                    + "Danny includes cover art and chapters when available and supported.",
            )
        }
    }
}
