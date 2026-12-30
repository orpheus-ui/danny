import SwiftUI

extension FocusedValues {
    @Entry var pasteAudio: Binding<Bool>?
}

/// Capture the link and settings once. A later copy or a change in Settings
/// cannot change what the open sheet will download.
struct AudioPaste: Identifiable {
    let url: URL
    var id: URL { url }
    var preset: QualityPreset

    init?(url: URL?, defaults: QualityPreset) {
        guard let url, let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              url.host?.isEmpty == false
        else { return nil }
        self.url = url
        preset = defaults
        preset.quality = .audioOnly
    }
}

struct PasteAudioSheet: View {
    @State var request: AudioPaste
    @State private var alreadyQueued = false
    @Environment(DownloadManager.self) private var manager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Download Audio")
                    .font(.system(size: 15, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text(request.url.host ?? "")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
            }
            Form {
                AudioFormatPickers(audio: $request.preset.audio)
            }
            .formStyle(.columns)
            Text(request.preset.audio.format == .original
                ? "Danny keeps the source audio as is. This choice applies only to this download."
                : "The bitrate is a target when encoding. Matching audio is copied as is. Only this download changes.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Download Audio") {
                    if manager.add(url: request.url, qualityOverride: request.preset) {
                        dismiss()
                    } else {
                        alreadyQueued = true
                    }
                }
                .keyboardShortcut(.defaultAction)
                .tint(.purple)
            }
        }
        .padding(18)
        .frame(width: 420)
        .alert("This link is already in the queue", isPresented: $alreadyQueued) {
            Button("OK", role: .cancel) {}
        }
    }
}

struct AudioFormatPickers: View {
    @Binding var audio: AudioOutput

    var body: some View {
        Picker("Audio format", selection: $audio.format) {
            ForEach(AudioFormat.allCases) { Text($0.label).tag($0) }
        }
        if audio.format != .original {
            Picker("Bitrate when converting", selection: $audio.bitrate) {
                ForEach(AudioBitrate.allCases) { Text($0.label).tag($0) }
            }
        }
    }
}
