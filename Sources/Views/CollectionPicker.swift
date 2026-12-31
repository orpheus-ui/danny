import SwiftUI

struct CollectionPicker: View {
    private let title: String
    private let onDownload: ([CollectionEntry]) -> Void
    private let onCancel: () -> Void
    @State private var selection: CollectionSelection

    init(
        listing: CollectionListing,
        onDownload: @escaping ([CollectionEntry]) -> Void,
        onCancel: @escaping () -> Void,
    ) {
        title = listing.title
        self.onDownload = onDownload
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
    }

    private func binding(for entry: CollectionEntry) -> Binding<Bool> {
        Binding(
            get: { selection.isSelected(entry) },
            set: { selection.setSelected($0, for: entry) },
        )
    }
}
