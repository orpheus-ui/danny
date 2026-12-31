import Foundation
import Observation

/// A cancelled run releases its queue slot before the worker has finished.
/// Keep counting it through process exit, cookie cleanup and partial-file removal.
@MainActor
@Observable
final class DownloadActivity {
    fileprivate var workers = 0
    fileprivate var reservedForUpdate = false
    fileprivate(set) var quitting = false
    var installingUpdate: Bool { reservedForUpdate || quitting }

    @ObservationIgnored fileprivate var interruptedRefresh = false
    @ObservationIgnored fileprivate var engineTask: Task<Void, Never>?
    @ObservationIgnored fileprivate var versionTasks: [UUID: Task<String?, Never>] = [:]

    func checkVersion(client: any DownloadEngine, binaries: YTDLPClient.Binaries) async -> String? {
        guard !installingUpdate else { return nil }
        let id = UUID()
        let task = Task { await client.version(binaries: binaries) }
        versionTasks[id] = task
        workers += 1
        defer {
            versionTasks[id] = nil
            workers -= 1
        }
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    func runEngineCheck(_ work: @escaping @MainActor () async -> Void) async {
        let task = Task { await work() }
        engineTask = task
        defer { engineTask = nil }
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    /// The stream can end before the writer. Finish stopping it before the
    /// enclosing run hands cookies back to WebKit or removes partial files.
    func reading(_ worker: Task<Void, Never>?, _ body: () async throws -> String?) async throws -> String? {
        do {
            return try await body()
        } catch {
            if Task.isCancelled {
                worker?.cancel()
                await worker?.value
            }
            throw error
        }
    }

    @discardableResult
    func track(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        workers += 1
        return Task {
            defer { workers -= 1 }
            await work()
        }
    }
}

extension DownloadManager {
    func saveSoon() {
        guard !isSampleQueue, let historyURL else { return }
        saveDebounce?.cancel()
        saveDebounce = Task { [weak self, items, following, automaticEpisodes] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            if PersistenceStore.save(items, following: following, automatic: automaticEpisodes, to: historyURL) {
                self?.saveDebounce = nil
            }
        }
    }

    private var hasWorkers: Bool {
        activity.workers > 0 || isCheckingEngine || followingState.isChecking
    }

    var isSafeToUpdate: Bool {
        !activity.installingUpdate && !hasWorkers && !items.contains { $0.status.isActive }
    }

    /// A deliberate quit stops running transfers but leaves the queue resumable.
    /// Unlike an interactive restart it never waits for cards needing user input.
    /// A true result requires asynchronous termination and waitForQuitDrain().
    func beginQuit() -> Bool {
        guard !activity.quitting else { return hasWorkers }
        activity.quitting = true
        activity.engineTask?.cancel()
        for task in activity.versionTasks.values {
            task.cancel()
        }
        if followingState.isChecking {
            activity.interruptedRefresh = true
            for source in following {
                cancelRefresh(id: source.id)
            }
        }
        var interrupted = false
        for item in items where item.status.canPause {
            guard let run = stopRun(item.id) else { continue }
            interrupted = true
            if item.clip != nil { removePartials(of: item, after: run) }
            updateItem(item.id) {
                $0.status = .queued
                $0.speedBytesPerSecond = nil
                if $0.clip != nil { $0.fractionCompleted = nil }
            }
        }
        if interrupted { saveSoon() }
        return hasWorkers
    }

    /// A retiring run can start more cleanup before it leaves. Recheck all
    /// workers on each change instead of awaiting only the initial snapshot.
    func waitForQuitDrain() async {
        while hasWorkers {
            await withCheckedContinuation { signal in
                _ = withObservationTracking { hasWorkers } onChange: { signal.resume() }
            }
        }
    }

    func cancelQuit() {
        guard activity.quitting else { return }
        activity.quitting = false
        pump()
        if activity.interruptedRefresh {
            activity.interruptedRefresh = false
            checkFollowing()
        } else {
            resumeFollowingCheck()
        }
    }

    /// Recheck and reserve the queue in one main-actor turn. A failed write
    /// leaves the regular save pending and the queue open.
    func prepareForUpdate() -> Bool {
        guard isSafeToUpdate, flushHistoryBeforeQuit() else { return false }
        activity.reservedForUpdate = true
        return true
    }

    @discardableResult
    func flushHistoryBeforeQuit() -> Bool {
        // No pending edit means even an unreadable history must stay untouched.
        guard saveDebounce?.isCancelled == false else { return true }
        if !isSampleQueue, let historyURL,
           !PersistenceStore.save(items, following: following, automatic: automaticEpisodes, to: historyURL)
        {
            return false
        }
        saveDebounce?.cancel()
        return true
    }

    /// Resume a deferred subscription check if the installer did not take over.
    func finishUpdateAttempt() {
        guard activity.reservedForUpdate else { return }
        activity.reservedForUpdate = false
        resumeFollowingCheck()
    }
}
