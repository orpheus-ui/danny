import SwiftUI

struct AddURLSheet: View {
    @Binding var url: String
    let onAdd: (URL, QualityPreset?) -> Void
    @State private var qualityOverride = DownloadPresetSelection()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Download from URL")
                .font(.system(size: 15, weight: .bold))
            TextField("https://…", text: $url)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12, design: .monospaced))
                .onSubmit(submit)
            DownloadPresetPicker(selection: $qualityOverride)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Add") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .tint(.purple)
            }
        }
        .padding(18)
        .frame(width: 420)
    }

    private func submit() {
        guard let trimmed = URL(string: url.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = trimmed.scheme?.lowercased(), ["http", "https"].contains(scheme),
              trimmed.host?.isEmpty == false
        else { return }
        onAdd(trimmed, qualityOverride.preset)
        dismiss()
    }
}
