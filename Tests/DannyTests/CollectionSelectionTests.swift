@testable import Danny
import Foundation
import Testing

@MainActor
struct CollectionSelectionTests {
    private let first = CollectionEntry(id: "first", title: "One", url: URL(string: "https://example.com/one"))
    private let missing = CollectionEntry(id: "missing", title: "Private video", url: nil)
    private let second = CollectionEntry(id: "second", title: "Two", url: URL(string: "https://example.com/two"))

    @Test func `selection starts empty and submits available videos in playlist order`() {
        var selection = CollectionSelection(entries: [first, missing, second])
        #expect(selection.videos.isEmpty)
        #expect(selection.availableCount == 2)
        #expect(selection.unavailableCount == 1)
        selection.setSelected(true, for: second)
        selection.setSelected(true, for: second)
        selection.setSelected(true, for: missing)
        #expect(selection.count == 1)
        #expect(selection.videos == [second])
        #expect(!selection.isSelected(missing))
        selection.setSelected(true, for: first)
        #expect(selection.videos == [first, second])
        #expect(selection.allSelected)
        selection.setSelected(false, for: second)
        #expect(selection.videos == [first])
    }

    @Test func `select all completes a partial selection and deselect all clears it`() {
        var selection = CollectionSelection(entries: [first, missing, second])
        selection.setSelected(true, for: first)
        selection.toggleAll()
        #expect(selection.allSelected)
        #expect(selection.videos == [first, second])
        selection.toggleAll()
        #expect(!selection.allSelected)
        #expect(selection.videos.isEmpty)
    }

    @Test func `empty and unavailable collections cannot enable a download`() {
        for entries in [[], [missing]] {
            var selection = CollectionSelection(entries: entries)
            selection.toggleAll()
            selection.setSelected(true, for: first)
            #expect(selection.availableCount == 0)
            #expect(selection.isEmpty)
            #expect(!selection.allSelected)
            #expect(selection.videos.isEmpty)
        }
    }
}
