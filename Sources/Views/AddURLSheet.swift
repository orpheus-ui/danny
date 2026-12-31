import SwiftUI

struct AddURLSheet: View {
    @Binding var url: String
    let onAdd: (URL, QualityPreset?, ClipRange?) -> Void
    @State private var qualityOverride = DownloadPresetSelection()
    @State private var downloadClip: Bool
    @State private var start: String
    @State private var end: String
    @Environment(\.dismiss) private var dismiss

    init(
        url: Binding<String>, clip: ClipRange? = nil,
        onAdd: @escaping (URL, QualityPreset?, ClipRange?) -> Void,
    ) {
        _url = url
        _downloadClip = State(initialValue: clip != nil)
        _start = State(initialValue: clip?.startLabel ?? "00:00")
        _end = State(initialValue: clip?.endLabel ?? "")
        self.onAdd = onAdd
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Download from URL")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            TextField("Video URL", text: $url, prompt: Text("https://…"))
                .textFieldStyle(.roundedBorder)
                .font(.callout.monospaced())
                .onSubmit(submit)
            DownloadPresetPicker(selection: $qualityOverride)
            Toggle("Download a clip", isOn: $downloadClip)
                .toggleStyle(.checkbox)
            if downloadClip { rangeFields }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(source == nil || (downloadClip && clip == nil))
                    .tint(.purple)
            }
        }
        .padding(18)
        .frame(width: 420)
    }

    private var rangeFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                timeField("Start", text: $start, prompt: "00:00")
                timeField("End", text: $end, prompt: "01:30")
            }
            if let rangeError {
                Label(rangeError, systemImage: "exclamationmark.triangle")
                    .font(.callout)
            } else {
                SettingsNote("Enter seconds, M:SS or H:MM:SS, optionally with milliseconds.")
            }
            SettingsNote("""
            Clips need a seekable MP4 or M4A and Full Speed. Cuts can shift to nearby \
            keyframes. Resume restarts the clip. Subtitles and SponsorBlock are off.
            """)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func timeField(_ label: String, text: Binding<String>, prompt: String) -> some View {
        HStack {
            Text(label)
                .accessibilityHidden(true)
            TextField(label, text: text, prompt: Text(prompt))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .font(.body.monospacedDigit())
                .onSubmit(submit)
        }
    }

    private var rangeError: String? {
        if ClipRange.milliseconds(start) == nil || (!end.isEmpty && ClipRange.milliseconds(end) == nil) {
            return "Use seconds, M:SS or H:MM:SS, like 90.5 or 1:30.500."
        }
        if !end.isEmpty, clip == nil { return "End must be later than Start." }
        return nil
    }

    private var clip: ClipRange? {
        downloadClip ? ClipRange(start: start, end: end) : nil
    }

    private var source: URL? {
        guard let trimmed = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = trimmed.scheme?.lowercased(), ["http", "https"].contains(scheme),
              trimmed.host?.isEmpty == false
        else { return nil }
        return trimmed
    }

    private func submit() {
        guard let source, !downloadClip || clip != nil else { return }
        onAdd(source, qualityOverride.preset, clip)
        dismiss()
    }
}
