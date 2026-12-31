import Foundation
import Observation

@MainActor
@Observable
final class FollowingState {
    var isChecking: Bool { current != nil }
    fileprivate(set) var waitingForNetwork = false
    fileprivate(set) var failures: [UUID: String] = [:]
    fileprivate var current: UUID?
    @ObservationIgnored fileprivate var checkedOnLaunch = false
    @ObservationIgnored fileprivate var pending: [UUID] = []
    @ObservationIgnored fileprivate var task: Task<Void, Never>?
}

extension DownloadManager {
    func checkFollowingOnLaunch() {
        guard !followingState.checkedOnLaunch else { return }
        followingState.checkedOnLaunch = true
        checkFollowing()
    }

    func checkFollowing() {
        let state = followingState
        guard !state.isChecking, !state.waitingForNetwork else { return }
        state.pending = following.reversed().map(\.id)
        resumeFollowingCheck()
    }

    func cancelRefresh(id: UUID) {
        let state = followingState
        state.failures[id] = nil
        state.pending.removeAll { $0 == id }
        if state.pending.isEmpty { state.waitingForNetwork = false }
        if state.current == id { state.task?.cancel() }
    }

    private var canCheckFollowing: Bool { network.isConnected && !waitsForWiFi }

    /// Check one collection at a time. The network observer resumes a deferred
    /// batch, and normal downloads still go through the queue's own limits.
    func resumeFollowingCheck() {
        let state = followingState
        guard !activity.installingUpdate, !state.isChecking, !state.pending.isEmpty else { return }
        state.waitingForNetwork = !canCheckFollowing
        guard !state.waitingForNetwork else { return }
        while let id = state.pending.popLast() {
            guard let source = following.first(where: { $0.id == id }) else { continue }
            state.current = id
            state.task = Task { [weak self] in
                guard let self else { return }
                await refresh(id: id, url: source.url)
                state.task = nil
                state.current = nil
                resumeFollowingCheck()
            }
            return
        }
    }

    private func refresh(id: UUID, url: URL) async {
        guard !Task.isCancelled else { return }
        let sessions = sessions
        let file = await sessions?.cookieFile(for: url)
        let result: Result<CollectionListing?, Error>
        do {
            result = try await .success(probeFollowing(url, signedIn: file?.arguments ?? []))
        } catch {
            result = .failure(error)
        }
        // Finish with the same cookie source, even after cancellation.
        if let sessions, let file { await sessions.finish(file, for: url) }
        guard !Task.isCancelled, following.contains(where: { $0.id == id && $0.url == url }) else { return }
        guard canCheckFollowing else {
            followingState.pending.append(id)
            return
        }

        // Engine diagnostics can contain private URLs or cookie paths.
        let message: String? = switch result {
        case let .success(listing?) where listing.allowsFollowing:
            await acceptRefresh(id: id, listing: listing) ? nil : "Couldn’t save changes. Try again."
        case .success:
            "No videos available. Check the link or sign in to the site."
        case let .failure(error) where DownloadItem.asksForSignIn(error.localizedDescription):
            "Sign in to the site, then try again."
        case .failure:
            "Couldn’t check for new videos. Try again."
        }
        if !Task.isCancelled, following.contains(where: { $0.id == id }) { followingState.failures[id] = message }
    }

    private func probeFollowing(_ url: URL, signedIn: [String]) async throws -> CollectionListing? {
        let first = Self.firstTryCookies(for: url, signedIn: signedIn)
        try Task.checkCancellation()
        guard canCheckFollowing else { return nil }
        do {
            return try await client.probe(url: url, binaries: binaries, extraArguments: first).collection
        } catch let error as YTDLPError where first != signedIn && DownloadItem.asksForSignIn(error.message) {
            try Task.checkCancellation()
            guard canCheckFollowing else { return nil }
            return try await client.probe(url: url, binaries: binaries, extraArguments: signedIn).collection
        }
    }
}
