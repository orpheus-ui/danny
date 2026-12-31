import SwiftUI

struct QualityPresets: View {
    @Environment(AppSettings.self) private var settings
    @State private var saving = false
    @State private var name = ""

    var body: some View {
        HStack {
            if settings.qualityPresets.isEmpty {
                Text("Presets")
            } else {
                Menu("Use Preset") {
                    ForEach(settings.presetNames, id: \.self) { name in
                        Button(name) {
                            if let preset = settings.qualityPresets[name] { settings.qualityPreset = preset }
                        }
                    }
                    Divider()
                    Menu("Delete Preset") {
                        ForEach(settings.presetNames, id: \.self) { name in
                            Button(name, role: .destructive) { settings.qualityPresets[name] = nil }
                        }
                    }
                }
                .fixedSize()
            }
            Spacer()
            Button("Save Current as Preset…") {
                name = ""
                saving = true
            }
        }
        .alert("Save Quality Preset", isPresented: $saving) {
            TextField("Preset name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") { settings.savePreset(named: name) }
                .disabled(!settings.canSavePreset(named: name))
        } message: {
            Text("Choose a unique name for these video and audio settings.")
        }
    }
}

struct VideoPreferences: View {
    @Binding var codec: VideoCodec
    @Binding var container: VideoContainer

    var body: some View {
        Picker("Preferred codec", selection: $codec) {
            ForEach(VideoCodec.allCases) { Text($0.label).tag($0) }
        }
        Picker("Container", selection: $container) {
            ForEach(VideoContainer.allCases) { Text($0.label).tag($0) }
        }
    }
}

/// The sheet retains the selected name separately from the snapshot. Two
/// saved presets can have the same options.
struct DownloadPresetSelection {
    var name: String?
    var preset: QualityPreset?

    var title: String {
        guard preset != nil else { return "Use Defaults" }
        return name.map { "Preset · \($0)" } ?? "Custom"
    }
}

struct DownloadPresetPicker: View {
    @Binding var selection: DownloadPresetSelection
    @Environment(AppSettings.self) private var settings

    var body: some View {
        LabeledContent("For this download") {
            Menu(selection.title) {
                Button("Use Defaults") { selection = DownloadPresetSelection() }
                if !settings.qualityPresets.isEmpty {
                    Section("Saved presets") {
                        ForEach(settings.presetNames, id: \.self) { name in
                            Button(name) {
                                selection = DownloadPresetSelection(name: name, preset: settings.qualityPresets[name])
                            }
                        }
                    }
                }
                Divider()
                Button("Custom…") {
                    selection = DownloadPresetSelection(preset: selection.preset ?? settings.qualityPreset)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: 200)
        }
        if selection.name == nil, let preset = Binding($selection.preset) {
            CustomQuality(preset: preset)
        }
    }
}

private struct CustomQuality: View {
    @Binding var preset: QualityPreset

    var body: some View {
        Form {
            Picker("Quality", selection: $preset.quality) {
                ForEach(QualityPreference.allCases) { Text($0.label).tag($0) }
            }
            if preset.quality != .audioOnly {
                Picker("Format", selection: $preset.format) {
                    ForEach(FormatPreference.allCases) { Text($0.label).tag($0) }
                }
                VideoPreferences(codec: $preset.codec, container: $preset.container)
            }
            if preset.quality == .audioOnly || preset.quality == .ask {
                AudioFormatPickers(audio: $preset.audio)
            }
        }
        .formStyle(.columns)
    }
}
