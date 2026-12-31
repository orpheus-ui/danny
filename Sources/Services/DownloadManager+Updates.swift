import Foundation
import Observation

/// A cancelled run releases its queue slot before the worker has finished.
/// Keep counting it through process exit, cookie cleanup and partial-file removal.
@MainActor
@Observable
final class DownloadActivity {
    fileprivate var workers = 0
    fileprivate(set) var installingUpdate = false

    func drainIfCancelled(_ worker: Task<Void, Never>?) {
        if Task.isCancelled, let worker { track { await worker.value } }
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

    var isSafeToUpdate: Bool {
        !activity.installingUpdate && activity.workers == 0 && !isCheckingEngine && !followingState.isChecking
            && !items.contains { $0.status.isActive }
    }

    /// Recheck and reserve the queue in one main-actor turn. A failed write
    /// leaves the regular save pending and the queue open.
    func prepareForUpdate() -> Bool {
        guard isSafeToUpdate, flushHistoryBeforeQuit() else { return false }
        activity.installingUpdate = true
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
        guard activity.installingUpdate else { return }
        activity.installingUpdate = false
        resumeFollowingCheck()
    }
}
