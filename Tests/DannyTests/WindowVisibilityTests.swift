import AppKit
@testable import Danny
import Testing

@MainActor
struct WindowVisibilityTests {
    @Test(arguments: ItemStatus.allCases)
    func `only visible downloads animate their fill`(status: ItemStatus) {
        #expect(ProgressBarView.eases(status, visible: true, reduceMotion: false) == (status == .downloading))
        #expect(!ProgressBarView.eases(status, visible: false, reduceMotion: false))
        #expect(!ProgressBarView.eases(status, visible: true, reduceMotion: true))
    }

    @Test func `a window that starts offscreen does not start card animations`() {
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 100, height: 100),
            styleMask: .borderless, backing: .buffered, defer: false,
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let reader = WindowVisibilityReader.ReaderView()
        var visible: Bool?
        reader.onChange = { visible = $0 }
        window.contentView = reader
        #expect(visible == false)
    }

    @Test func `a covered picker schedules no ticks and skips elapsed seconds on return`() {
        let deadline = Date(timeIntervalSinceReferenceDate: 100)
        let start = deadline.addingTimeInterval(-10)
        #expect(QualityChips.ticks(until: deadline, from: start, visible: false).isEmpty)
        #expect(QualityChips.ticks(until: deadline, from: start, visible: true).count == 10)
        let resumed = deadline.addingTimeInterval(-1.5)
        #expect(QualityChips.ticks(until: deadline, from: resumed, visible: true) == [
            deadline.addingTimeInterval(-1), deadline,
        ])
        #expect(QualityChips.ticks(until: deadline, from: deadline, visible: true).isEmpty)
    }
}
