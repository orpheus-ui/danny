@testable import Danny
import ImageIO
import SwiftUI
import Testing

struct CardSnapshotTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// AppKit rasterizes text at the window's scale, even when the bitmap is explicitly sized.
    private final class CardWindow: NSWindow {
        override var backingScaleFactor: CGFloat { 2 }
    }

    @Test(arguments: ItemStatus.allCases)
    func `download card matches its reference image`(status: ItemStatus) throws {
        let actual = try render(status)
        let name = "\(status.rawValue).png"
        let reference = Self.root.appendingPathComponent("Tests/Fixtures/Cards/\(name)")
        if let source = CGImageSourceCreateWithURL(reference as CFURL, nil),
           let expected = CGImageSourceCreateImageAtIndex(source, 0, nil)
        {
            if actual.width == expected.width, actual.height == expected.height {
                let difference = try CardImageDifference(actual, expected)
                guard !difference.matches else { return }
                Issue.record("\(name) changed. Mean pixel error \(difference.mean), worst tile \(difference.peak).")
            } else {
                let previous = "\(expected.width)×\(expected.height)"
                Issue.record("\(name) dimensions changed from \(previous) to \(actual.width)×\(actual.height).")
            }
            Attachment.record(expected, named: "\(status.rawValue)-expected.png", as: .png)
        } else {
            Issue.record("Missing or unreadable reference image at Tests/Fixtures/Cards/\(name).")
        }
        Attachment.record(actual, named: name, as: .png)
        let directory = Self.root.appendingPathComponent("build/CardSnapshots")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let png = try #require(NSBitmapImageRep(cgImage: actual).representation(using: .png, properties: [:]))
        try png.write(to: directory.appendingPathComponent(name), options: .atomic)
    }

    @Test
    func `a single changed countdown digit fails the comparison`() throws {
        let expected = try render(.choosing)
        let actual = try render(.choosing, countdown: 7)
        let difference = try CardImageDifference(actual, expected)
        #expect(!difference.matches)
    }

    private func render(_ status: ItemStatus, countdown: TimeInterval = 8) throws -> CGImage {
        var item = try #require(DownloadItem.samples.first { $0.status == status })
        let date = Date(timeIntervalSinceReferenceDate: 0)
        if status == .choosing { item.choiceDeadline = date.addingTimeInterval(countdown) }
        if status == .resolving { item.totalBytes = nil }
        var thumbnail: Image?
        if status == .queued {
            item.thumbnailURL = nil
        } else {
            let url = try #require(item.thumbnailURL)
            try #require(url.isFileURL)
            let image = try #require(NSImage(contentsOf: url))
            thumbnail = Image(nsImage: image)
        }
        let bounds = CGRect(x: 0, y: 0, width: 624, height: 105)
        // The horizontal quality picker and AppKit light need an actual view hierarchy.
        let window = CardWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.colorSpace = .sRGB
        defer { window.close() }
        let scale = window.backingScaleFactor
        let view = DownloadCardView(preview: item)
            .frame(width: bounds.width, height: bounds.height)
            .background(D.ink)
            .environment(\.cardSnapshot, CardSnapshot(date: date, thumbnail: thumbnail))
            .environment(\.windowIsVisible, false)
            .environment(\.colorScheme, .dark)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.layoutDirection, .leftToRight)
            .environment(\.displayScale, scale)
        let host = NSHostingView(rootView: view)
        window.contentView = host
        host.frame = bounds
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * scale), pixelsHigh: Int(bounds.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0,
        ))
        bitmap.size = bounds.size
        host.cacheDisplay(in: bounds, to: bitmap)
        return try #require(bitmap.cgImage)
    }
}
