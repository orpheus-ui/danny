/// Keep a picker independent of the queue until the user confirms. The order
/// in which checkboxes were clicked does not change the playlist order.
struct CollectionSelection {
    let entries: [CollectionEntry]
    private let available: Set<String>
    private var selected: Set<String> = []

    init(entries: [CollectionEntry]) {
        self.entries = entries
        available = Set(entries.compactMap { $0.url == nil ? nil : $0.id })
    }

    var count: Int { selected.count }
    var isEmpty: Bool { selected.isEmpty }
    var availableCount: Int { available.count }
    var unavailableCount: Int { entries.count - availableCount }
    var allSelected: Bool { !available.isEmpty && count == availableCount }
    var videos: [CollectionEntry] { entries.filter { isSelected($0) } }

    func isSelected(_ entry: CollectionEntry) -> Bool {
        entry.url != nil && selected.contains(entry.id)
    }

    mutating func setSelected(_ value: Bool, for entry: CollectionEntry) {
        guard entry.url != nil, available.contains(entry.id) else { return }
        if value { selected.insert(entry.id) } else { selected.remove(entry.id) }
    }

    mutating func toggleAll() {
        selected = allSelected ? [] : available
    }
}
