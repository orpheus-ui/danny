import SwiftUI

extension FocusedValues {
    @Entry var showFollowing: Binding<Bool>?
}

struct CollectionPrompt: Identifiable {
    let id: UUID
    let listing: CollectionListing
    let source: URL
}

struct CollectionSheets: ViewModifier {
    @Binding var prompt: CollectionPrompt?
    let canPresent: Bool
    @Environment(DownloadManager.self) private var manager

    func body(content: Content) -> some View {
        @Bindable var manager = manager
        content
            .focusedSceneValue(\.showFollowing, canPresent ? $manager.pendingFollowing : nil)
            .sheet(isPresented: $manager.pendingFollowing) { ManagedFollowingSheet() }
            .sheet(item: $prompt) { collection in
                CollectionPicker(
                    listing: collection.listing,
                    alreadyFollowing: collection.listing.allowsFollowing && manager.isFollowing(id: collection.id),
                    canFollowSource: collection.source.user == nil && collection.source.password == nil,
                ) { entries in
                    manager.chooseVideos(id: collection.id, entries: entries)
                    prompt = nil
                } onFollow: { entries in
                    guard manager.follow(id: collection.id, including: entries) else { return false }
                    prompt = nil
                    return true
                } onCancel: {
                    if manager.collections[collection.id] != nil { manager.remove(id: collection.id) }
                    prompt = nil
                }
                .id(collection.id)
            }
    }
}

/// Read the queue from inside the presented view so changes to subscriptions
/// and check results update the open sheet.
private struct ManagedFollowingSheet: View {
    @Environment(DownloadManager.self) private var manager

    var body: some View {
        FollowingSheet(
            collections: manager.following,
            state: manager.followingState,
            onCheck: { manager.checkFollowing() },
            onUnfollow: { manager.unfollow(id: $0) },
        )
    }
}
