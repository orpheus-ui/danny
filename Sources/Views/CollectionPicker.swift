import SwiftUI

struct CollectionPicker: View {
    private let title: String
    private let allowsFollowing: Bool
    private let alreadyFollowing: Bool
    private let canFollowSource: Bool
    private let onDownload: ([CollectionEntry]) -> Void
    private let onFollow: ([CollectionEntry]) -> Bool
    private let onCancel: () -> Void
    @State private var selection: CollectionSelection
    @State private var confirmingFollow = false
    @State private var followFailed = false

    init(
        listing: CollectionListing,
        alreadyFollowing: Bool,
        canFollowSource: Bool = true,
        onDownload: @escaping ([CollectionEntry]) -> Void,
        onFollow: @escaping ([CollectionEntry]) -> Bool,
        onCancel: @escaping () -> Void,
    ) {
        title = listing.title
        allowsFollowing = listing.allowsFollowing
        self.alreadyFollowing = alreadyFollowing
        self.canFollowSource = canFollowSource
        self.onDownload = onDownload
        self.onFollow = onFollow
        self.onCancel = onCancel
        _selection = State(initialValue: CollectionSelection(entries: listing.entries))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Choose Videos")
                    .font(.title3.bold())
                    .accessibilityAddTraits(.isHeader)
                Text(title)
                    .lineLimit(2)
                    .foregroundStyle(.secondary)
                    .help(title)
            }
            if selection.entries.isEmpty {
                ContentUnavailableView("No videos found", systemImage: "rectangle.stack")
            } else {
                HStack {
                    Text("\(selection.count) of \(selection.availableCount) selected")
                        .monospacedDigit()
                    if selection.unavailableCount > 0 {
                        Text("\(selection.unavailableCount) unavailable")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(selection.allSelected ? "Deselect All" : "Select All") {
                        selection.toggleAll()
                    }
                    .disabled(selection.availableCount == 0)
                }
                List(selection.entries) { entry in
                    Toggle(isOn: binding(for: entry)) {
                        HStack {
                            Text(entry.title)
                                .lineLimit(2)
                                .help(entry.title)
                            Spacer()
                            if entry.url == nil {
                                Text("Unavailable")
                                    .font(.callout)
                            }
                        }
                    }
                    .toggleStyle(.checkbox)
                    .disabled(entry.url == nil)
                    .padding(.vertical, 4)
                }
                .listStyle(.inset)
                .clipShape(.rect(cornerRadius: D.Radius.card))
            }
            HStack {
                if allowsFollowing { followButton }
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(selection.isEmpty ? "Download" : "Download \(selection.count)") {
                    onDownload(selection.videos)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selection.isEmpty)
                .tint(.purple)
            }
        }
        .padding(18)
        .frame(width: 500, height: 420)
        .alert("Couldn’t follow this collection", isPresented: $followFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Your selection is still here. Try again or download the selected videos now.")
        }
    }

    private var followButton: some View {
        Button(alreadyFollowing ? "Following" : "Follow…") { confirmingFollow = true }
            .disabled(alreadyFollowing || !canFollowSource || selection.availableCount == 0)
            .help(followHelp)
            .confirmationDialog("Follow this collection?", isPresented: $confirmingFollow, titleVisibility: .visible) {
                Button("New videos only") { followFailed = !onFollow([]) }
                if !selection.isEmpty {
                    Button("New videos and \(selection.count) selected") { followFailed = !onFollow(selection.videos) }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Each time Danny opens, it downloads new videos using your current defaults.")
            }
    }

    private var followHelp: String {
        if alreadyFollowing { return "Manage this collection in Download › Following." }
        if !canFollowSource { return "Use a link without an embedded username or password to follow." }
        if selection.availableCount == 0 { return "No videos are available to follow." }
        return "Download new videos when Danny opens. Select any existing videos you want to include."
    }

    private func binding(for entry: CollectionEntry) -> Binding<Bool> {
        Binding(
            get: { selection.isSelected(entry) },
            set: { selection.setSelected($0, for: entry) },
        )
    }
}
