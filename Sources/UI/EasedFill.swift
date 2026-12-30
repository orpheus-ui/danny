import SwiftUI

/// Host the texture and its passing light together, clipped by one rounded mask.
struct EasedFill<Content: View>: NSViewRepresentable {
    let width: CGFloat
    let trackWidth: CGFloat
    let content: Content

    func makeCoordinator() -> FillEase { FillEase() }

    func makeNSView(context: Context) -> NSHostingView<Content> {
        let view = NSHostingView(rootView: content)
        view.sizingOptions = []
        view.wantsLayer = true
        view.layer?.mask = context.coordinator.mask
        return view
    }

    func updateNSView(_ view: NSHostingView<Content>, context: Context) {
        view.rootView = content
        context.coordinator.move(
            to: width,
            trackWidth: trackWidth,
            layoutDirection: context.environment.layoutDirection,
        )
    }

    static func dismantleNSView(_ view: NSHostingView<Content>, coordinator: FillEase) {
        coordinator.stop()
        view.layer?.mask = nil
    }
}
