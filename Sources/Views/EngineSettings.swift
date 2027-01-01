import SwiftUI

struct EngineSettings: View {
    @Environment(AppSettings.self) private var settings
    @Environment(DownloadManager.self) private var manager
    @Environment(AppUpdater.self) private var updater
    @State private var confirmingInstall = false
    @State private var engineStatus = "Checking…"

    var body: some View {
        @Bindable var settings = settings
        @Bindable var updater = updater
        return Form {
            Section("Danny") {
                LabeledContent("Version \(version)") {
                    Button("Check for Updates…") { updater.checkForUpdates() }
                        .disabled(!updater.canCheck)
                }
                if let status = updater.status {
                    SettingsNote(status).fixedSize(horizontal: false, vertical: true)
                }
                Toggle("Automatically check for updates", isOn: $updater.automaticallyChecks)
                Toggle("Automatically download and install updates", isOn: installConsent)
                    .disabled(!updater.automaticallyChecks)
                SettingsNote("""
                Danny checks GitHub for updates. Automatic updates install when you quit Danny. \
                If you choose to restart for an update, Danny waits for your downloads to finish.
                """)
                .fixedSize(horizontal: false, vertical: true)
            }
            .disabled(!updater.isRunning)

            Section {
                LabeledContent("Download engine") {
                    HStack {
                        Text(engineStatus)
                        if manager.isCheckingEngine { ProgressView().controlSize(.small) }
                        Button("Check Now") { Task { await manager.checkEngine(manual: true) } }
                            .disabled(manager.isCheckingEngine)
                    }
                }
                if let lastCheck { SettingsNote(lastCheck) }
                Toggle("Keep yt-dlp up to date", isOn: $settings.keepsEngineCurrent)
                SettingsNote(engineNote)
            }
        }
        .formStyle(.grouped)
        .alert("Allow automatic updates?", isPresented: $confirmingInstall) {
            Button("Allow Automatic Updates") {
                if updater.automaticallyChecks { updater.automaticallyInstalls = true }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("""
            Danny will download new versions from GitHub and install them when you quit, \
            without asking again. Turning this off later affects future downloads. \
            An update already prepared will still install when you quit.
            """)
        }
        .task(id: manager.engineStatusID) {
            guard let status = await manager.toolVersions(), !Task.isCancelled else { return }
            engineStatus = status
        }
    }

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown"
    }

    private var installConsent: Binding<Bool> {
        Binding(
            get: { updater.automaticallyInstalls },
            set: { enabled in
                if enabled { confirmingInstall = true } else { updater.automaticallyInstalls = false }
            },
        )
    }

    /// What the last check found. A clock time rather than "2 min ago", which would
    /// need a timer to stay true while Settings is open.
    private var lastCheck: String? {
        guard let check = manager.engineCheck else { return nil }
        let time = check.date.formatted(date: .omitted, time: .shortened)
        return switch check.outcome {
        case let .current(version): "\(version) is the latest · checked at \(time)"
        case let .updated(version): "Updated to \(version) at \(time); used from the next download"
        case let .failed(reason): "The check at \(time) didn't finish: \(reason)"
        }
    }

    private var engineNote: String {
        settings.keepsEngineCurrent
            ? "Sites change often and yt-dlp follows them. Danny fetches its latest release each time it opens, "
            + "and installs it only when it matches yt-dlp's published checksum."
            : "Danny keeps the yt-dlp it has now. Check Now fetches a newer one when you ask."
    }
}
