import AppKit
import Observation
import SwiftUI

@main
struct DannyApp: App {
    @NSApplicationDelegateAdaptor(DannyLifecycle.self) private var lifecycle
    private var model: AppModel { lifecycle.model }

    var body: some Scene {
        WindowGroup("Danny") {
            MainWindow()
                .environment(model)
                .environment(model.settings)
                .environment(model.manager)
                .environment(model.sessions)
                .frame(minWidth: 620, minHeight: 430)
                .windowTranslucency()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 640, height: 500)
        .commands {
            DannyCommands(model: model)
        }

        Window("Danny Browser", id: "sniffer") {
            SnifferBrowserScreen()
                .environment(model)
                .environment(model.settings)
                .environment(model.manager)
        }
        .defaultSize(width: 980, height: 640)

        WindowGroup("Sign In", id: SignInView.windowID, for: SignInSite.self) { $site in
            if let site {
                SignInView(site: site)
                    .environment(model.sessions)
                    .environment(model.manager)
                    .frame(minWidth: 460, minHeight: 560)
                    .windowTranslucency()
            }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 520, height: 680)
        // A sign-in is a moment, not a place: it isn't reopened on the next launch.
        .restorationBehavior(.disabled)

        Settings {
            SettingsView()
                .environment(model.updater)
                .environment(model.settings)
                .environment(model.manager)
                .environment(model.sessions)
                .frame(width: 480, height: 560)
        }
    }
}

/// Quitting can commit a previously staged Sparkle update. Give the user a
/// chance to stay in Danny when the queue cannot be saved.
@MainActor
final class DannyLifecycle: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let manager = model.manager
        if manager.activity.quitting { return .terminateLater }
        let installing = manager.activity.installingUpdate
        let saved = manager.flushHistoryBeforeQuit()
        guard saved || confirmQuitWithoutSaving() else {
            if installing { model.updater.resetHandoff() }
            return .terminateCancel
        }

        if manager.beginQuit() {
            Task {
                await manager.waitForQuitDrain()
                sender.reply(toApplicationShouldTerminate: finishQuit(saved: saved, installing: installing))
            }
            return .terminateLater
        }
        return finishQuit(saved: saved, installing: installing) ? .terminateNow : .terminateCancel
    }

    private func finishQuit(saved: Bool, installing: Bool) -> Bool {
        if model.manager.flushHistoryBeforeQuit() || !saved || confirmQuitWithoutSaving() { return true }
        if installing { model.updater.resetHandoff() }
        model.manager.cancelQuit()
        return false
    }

    private func confirmQuitWithoutSaving() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Danny couldn’t save your queue."
        alert.informativeText = "Check available disk space. Quitting now may lose recent changes to your queue."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit Without Saving")
        return alert.runModal() == .alertSecondButtonReturn
    }
}

@MainActor
@Observable
final class AppModel {
    let settings: AppSettings
    let manager: DownloadManager
    let updater: AppUpdater
    let watcher: ClipboardWatcher
    let sessions = SiteSessions()
    let system: SystemStatus
    let menuBar = MenuBarState()
    private(set) var menuBarItem: MenuBarItem?
    /// Something the main window should do once it is in front; it clears it.
    var windowRequest: WindowRequest?

    enum WindowRequest: Equatable {
        case focus(UUID)
        case browserCapture
        case settings
    }

    var snifferStartURL: URL?

    init() {
        let settings = AppSettings()
        self.settings = settings
        manager = DownloadManager(settings: settings)
        updater = AppUpdater(manager: manager)
        watcher = ClipboardWatcher(settings: settings, manager: manager)
        manager.sessions = sessions
        let environment = ProcessInfo.processInfo.environment
        if environment["XCTestConfigurationFilePath"] == nil, environment["XCTestBundlePath"] == nil,
           environment["XCTestSessionIdentifier"] == nil
        {
            manager.checkFollowingOnLaunch()
            updater.start()
        }
        system = SystemStatus(manager: manager, menuBar: menuBar)
        Task { [manager] in await manager.checkEngine() }
        menuBarItem = MenuBarItem(
            settings: settings, manager: manager, state: menuBar,
            actions: MenuBarActions(
                openDanny: { [weak self] in self?.showMainWindow() },
                show: { [weak self] id in self?.showMainWindow(request: .focus(id)) },
                browserCapture: { [weak self] in self?.showMainWindow(request: .browserCapture) },
                openSettings: { [weak self] in self?.showMainWindow(request: .settings) },
            ),
        )
    }

    /// Brings the main window forward, opening it when it was closed. Opening the running
    /// app again is what clicking its Dock icon does.
    func showMainWindow(request: WindowRequest? = nil) {
        windowRequest = request
        NSApp.activate()
        NSApp.windows.first { $0.title == "Danny" }?.makeKeyAndOrderFront(nil)
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Adds the link on the clipboard; false when there isn't one.
    @discardableResult
    func pasteDownload() -> Bool {
        guard let url = LinkIntake.pasteboardLink() else { return false }
        manager.add(url: url)
        return true
    }
}

struct DannyCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @FocusedValue(\.pasteAudio) private var pasteAudio
    @FocusedValue(\.showFollowing) private var showFollowing

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { model.updater.checkForUpdates() }
                .disabled(!model.updater.canCheck)
        }

        CommandGroup(replacing: .newItem) {}
        SidebarCommands()

        CommandMenu("Download") {
            Button("Paste and Download") {
                model.pasteDownload()
            }
            .keyboardShortcut("v", modifiers: [.command, .shift])

            Button("Paste as Audio…") { pasteAudio?.wrappedValue.toggle() }
                .keyboardShortcut("v", modifiers: [.option, .command])
                .disabled(pasteAudio == nil)

            Button("Enter URL…") {
                model.manager.pendingManualAdd = true
            }
            .keyboardShortcut("n", modifiers: [.command])
            .disabled(model.manager.pendingFollowing)

            Button("Browser Capture…") {
                openWindow(id: "sniffer")
            }
            .keyboardShortcut("b", modifiers: [.command, .shift])

            Button("Following…") { showFollowing?.wrappedValue = true }
                .disabled(showFollowing == nil)

            Button(model.manager.canPauseAll || !model.manager.canResumeAll ? "Pause All" : "Resume All") {
                if model.manager.canPauseAll { model.manager.pauseAll() } else { model.manager.resumeAll() }
            }
            .keyboardShortcut("p", modifiers: [.command, .option])
            .disabled(!model.manager.canPauseAll && !model.manager.canResumeAll)
        }
    }
}
