import SwiftUI

/// Like the existing-file question, a subtitle pick waits for an explicit answer.
struct SubtitleChoices: View {
    let tracks: [SubtitleTrack]
    let onChoose: (Set<SubtitleTrack>) -> Void

    @State private var showingLanguages = false

    var body: some View {
        HStack(spacing: 6) {
            CardChoiceChip(title: "Choose Subtitles…", isPrimary: true, help: "Choose subtitle languages") {
                showingLanguages = true
            }
            .popover(isPresented: $showingLanguages, arrowEdge: .bottom) {
                SubtitlePicker(tracks: tracks, onChoose: onChoose)
            }
            CardChoiceChip(title: "Skip Subtitles", help: "Download the video without subtitles") { onChoose([]) }
        }
        .frame(height: 24)
    }
}

private struct SubtitlePicker: View {
    let tracks: [SubtitleTrack]
    let onChoose: (Set<SubtitleTrack>) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<SubtitleTrack> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Save subtitles alongside the video")
                .font(.headline)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(tracks) { track in
                        Toggle(isOn: binding(for: track)) {
                            HStack {
                                Text(track.label)
                                Spacer()
                                if track.automatic {
                                    Text("Auto-generated").foregroundStyle(.secondary)
                                }
                                Text(track.language).foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            }
            .frame(maxHeight: 240)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Download") {
                    dismiss()
                    onChoose(selected)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selected.isEmpty)
            }
        }
        .padding()
        .frame(width: 370)
    }

    private func binding(for track: SubtitleTrack) -> Binding<Bool> {
        Binding(
            get: { selected.contains(track) },
            set: { isOn in
                if isOn { selected.insert(track) } else { selected.remove(track) }
            },
        )
    }
}
