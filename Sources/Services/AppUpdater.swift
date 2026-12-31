import AppKit
import Observation
import Sparkle

/// Sparkle owns update preferences, signature verification and the installer.
/// Danny owns when it is safe to hand off an interactive relaunch.
@MainActor
@Observable
final class AppUpdater: NSObject, SPUUpdaterDelegate {
    private let manager: DownloadManager
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var pending: (() -> Void)?
    private(set) var isRunning = false
    private(set) var canCheck = false
    private(set) var status: String?

    private var checks = false
    private var installs = false

    var automaticallyChecks: Bool {
        get { checks }
        set {
            if !newValue { automaticallyInstalls = false }
            checks = newValue
            controller?.updater.automaticallyChecksForUpdates = newValue
        }
    }

    var automaticallyInstalls: Bool {
        get { installs }
        set {
            installs = checks && newValue
            controller?.updater.automaticallyDownloadsUpdates = installs
        }
    }

    init(manager: DownloadManager) {
        self.manager = manager
    }

    func start() {
        guard controller == nil else { return }
        // Local builds share the app's defaults but have no release sequence.
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        guard let build, let number = Int(build), number > 1 else {
            status = "App updates are available in release builds of Danny."
            return
        }
        let driver = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil,
        )
        controller = driver
        let updater = driver.updater
        do {
            try updater.start()
            isRunning = true
        } catch {
            status = "Danny couldn’t start the updater. Check the installed copy of the app."
            return
        }
        observations = [
            \SPUUpdater.canCheckForUpdates,
            \.automaticallyChecksForUpdates,
            \.automaticallyDownloadsUpdates,
        ]
        .map { key in
            updater.observe(key, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor in self?.refreshPreferences() }
            }
        }
    }

    func checkForUpdates() {
        guard canCheck, let updater = controller?.updater, updater.canCheckForUpdates else { return }
        status = nil
        updater.checkForUpdates()
    }

    private func refreshPreferences() {
        guard let updater = controller?.updater else { return }
        canCheck = updater.canCheckForUpdates
        checks = updater.automaticallyChecksForUpdates
        installs = checks && updater.automaticallyDownloadsUpdates
    }

    /// Reject Sparkle's reduced-metadata fallback for an invalid feed, and
    /// accept only direct release archives belonging to this project.
    func updater(
        _: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem, updateCheck _: SPUUpdateCheck,
    ) throws {
        guard Self.acceptsUpdate(signed: item.signingValidationStatus == .succeeded, url: item.fileURL)
        else {
            throw NSError(domain: "app.danny.desktop.updates", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Danny couldn’t verify this update. The installed version is unchanged.",
            ])
        }
    }

    static func acceptsUpdate(signed: Bool, url: URL?) -> Bool {
        guard signed, let url, url.scheme == "https", url.host() == "github.com",
              url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil
        else { return false }
        let parts = url.pathComponents
        guard parts.count == 7, parts.prefix(5) == ["/", "orpheus-ui", "danny", "releases", "download"],
              parts[5].wholeMatch(of: /v[0-9]+\.[0-9]+\.[0-9]+/) != nil else { return false }
        return parts[6] == "Danny-\(parts[5].dropFirst()).zip"
    }

    /// Sparkle asks this on every attempt but only offers to postpone once.
    /// A retry while the first handler is waiting would skip the queue check.
    func updaterShouldRelaunchApplication(_: SPUUpdater) -> Bool {
        guard pending != nil else { return true }
        resetHandoff()
        status = "Danny is still busy. Check for updates again when the queue is clear."
        return false
    }

    func updater(
        _: SPUUpdater, shouldPostponeRelaunchForUpdate _: SUAppcastItem,
        untilInvokingBlock installHandler: @escaping () -> Void,
    ) -> Bool {
        postponeIfBusy(installHandler)
    }

    func updater(_: SPUUpdater, didAbortWithError _: any Error) {
        resetHandoff()
    }

    func postponeIfBusy(_ install: @escaping () -> Void) -> Bool {
        if manager.activity.installingUpdate { return false }
        if pending != nil { return true }
        if manager.prepareForUpdate() { return false }
        pending = install
        waitForQueue()
        return true
    }

    func resetHandoff() {
        pending = nil
        status = nil
        manager.finishUpdateAttempt()
    }

    private func waitForQueue() {
        guard let install = pending else { return }
        let ready = withObservationTracking {
            // A successful deferred retry clears this task even when no card changes.
            _ = manager.saveDebounce
            return manager.isSafeToUpdate
        } onChange: { [weak self] in
            Task { @MainActor in self?.waitForQueue() }
        }
        guard ready else {
            status = "Danny will restart to install the update when the queue is clear, including paused downloads."
            return
        }
        guard manager.prepareForUpdate() else {
            status = "Danny couldn’t save your queue. Check available disk space and quit when ready."
            return
        }
        pending = nil
        status = nil
        install()
    }
}
