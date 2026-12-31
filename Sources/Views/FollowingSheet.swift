import SwiftUI

struct FollowingSheet: View {
    let collections: [FollowedCollection]
    let state: FollowingState
    let onCheck: () -> Void
    let onUnfollow: (UUID) -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var removing: FollowedCollection?
    @State private var unfollowFailed = false
    @State private var requestedCheck = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Following")
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("When Danny opens, it downloads new videos using your current defaults.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if collections.isEmpty {
                ContentUnavailableView {
                    Label("No collections yet", systemImage: "rectangle.stack")
                } description: {
                    Text("Add a playlist or channel, click Choose Videos, then click Follow.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(collections, id: \.id) { collection in
                    row(collection)
                }
                .listStyle(.inset)
                .clipShape(.rect(cornerRadius: D.Radius.card))
            }
            HStack {
                Button("Check Now") {
                    requestedCheck = true
                    onCheck()
                }
                .disabled(collections.isEmpty || state.isChecking || state.waitingForNetwork)
                status
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .tint(.purple)
            }
        }
        .padding(18)
        .frame(width: 500, height: 420)
        .onExitCommand { dismiss() }
        .alert("Unfollow this collection?", isPresented: confirmsRemoval, presenting: removing) { collection in
            Button("Unfollow", role: .destructive) { unfollowFailed = !onUnfollow(collection.id) }
            Button("Cancel", role: .cancel) {}
        } message: { collection in
            Text("Danny will stop checking “\(collection.title)”. Your queue and downloaded files will stay the same.")
        }
        .alert("Couldn’t unfollow this collection", isPresented: $unfollowFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Try again in a moment.")
        }
    }

    private var confirmsRemoval: Binding<Bool> {
        Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
    }

    private var status: some View {
        Group {
            if state.isChecking {
                Text("Checking for new videos…")
            } else if state.waitingForNetwork {
                Text("Waiting for a network")
            } else if !state.failures.isEmpty {
                Text("Check failed")
            } else if requestedCheck, !collections.isEmpty {
                Text("Check complete")
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    private func row(_ collection: FollowedCollection) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(collection.title)
                    .lineLimit(2)
                    .help(collection.title)
                Text(collection.url.host ?? "")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let failure = state.failures[collection.id] {
                    Label(failure, systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer()
            Button("Unfollow…") { removing = collection }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel("Unfollow \(collection.title)")
        }
        .padding(.vertical, 5)
    }
}
