import Darwin
import Foundation
import Synchronization

/// A section download writes through FFmpeg. Stopping yt-dlp alone can leave
/// that helper writing to the same file the next run is about to open.
final nonisolated class DownloadProcessStopper: Sendable {
    private struct State {
        var finished = false
        var cleanup: Task<Void, Never>?
    }

    private let process: Process
    private let leader: pid_t
    private let ownsGroup: Bool
    private let state = Mutex(State())

    init(_ process: Process) {
        self.process = process
        let identifier = process.processIdentifier
        leader = identifier
        // Only trust a private group observed while the launched process is alive.
        ownsGroup = identifier > 1 && identifier != getpgrp() && getpgid(identifier) == identifier && process.isRunning
    }

    /// The watchdog and the cancellation handler may race. Start at most one
    /// cleanup task and only check for lingering helpers during that task.
    func stop(grace: Duration = .milliseconds(800)) {
        state.withLock { state in
            guard !state.finished, state.cleanup == nil, send(SIGTERM) else { return }
            state.cleanup = Task {
                if await stillRunning(after: grace), send(SIGKILL) {
                    _ = await stillRunning(after: .milliseconds(150))
                }
            }
        }
    }

    func waitForCleanup() async {
        let cleanup = state.withLock { state in
            state.finished = true
            return state.cleanup
        }
        await cleanup?.value
    }

    private func stillRunning(after grace: Duration) async -> Bool {
        let deadline = ContinuousClock.now + grace
        while send(0) {
            if ContinuousClock.now >= deadline { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    private func send(_ signal: Int32) -> Bool {
        // Never signal 0 (our group) or -1 (every process).
        guard leader > 1, leader != getpid() else { return false }
        let running = process.isRunning
        if ownsGroup, leader != getpgrp() {
            let current = getpgid(leader)
            // The group can outlive yt-dlp. If the PID has since been assigned
            // to another process, the new leader does not belong to this run.
            let orphaned = current == -1 && errno == ESRCH
            if orphaned || (running && current == leader) {
                return kill(-leader, signal) == 0
            }
        }
        return running && kill(leader, signal) == 0
    }
}
