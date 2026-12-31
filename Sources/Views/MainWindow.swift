import QuickLook
import SwiftUI

struct MainWindow: View {
    @Environment(AppModel.self) private var model
    @Environment(DownloadManager.self) private var manager
    @Environment(AppSettings.self) private var settings
    @Environment(SiteSessions.self) private var sessions
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings

    @State private var showConsentAlert = false
    @State private var pendingSnifferURL: URL?
    @State private var manualURL = ""
    @State private var audioPasteRequested = false
    @State private var audioPaste: AudioPaste?
    @State private var collectionPrompt: CollectionPrompt?
    @State private var invalidAudioLink = false
    @State private var isSearching = false
    @State private var isDropTargeted = false
    /// The card the keys act on: clicked, or moved to with the arrow keys. Shown by its stroke.
    @State private var selection: DownloadItem.ID?
    @State private var previewURL: URL?
    @FocusState private var listFocused: Bool

    var body: some View {
        @Bindable var manager = manager
        return ZStack {
            WindowBackground()
            listArea
        }
        .ignoresSafeArea()
        .trackingWindowVisibility()
        .focusedSceneValue(\.pasteAudio, audioShortcut)
        .onChange(of: audioPasteRequested) { pasteAsAudio() }
        .sheet(item: $audioPaste) { PasteAudioSheet(request: $0) }
        .sheet(item: $collectionPrompt) { prompt in
            CollectionPicker(listing: prompt.listing) { entries in
                manager.chooseVideos(id: prompt.id, entries: entries)
                collectionPrompt = nil
            } onCancel: {
                if manager.collections[prompt.id] != nil { manager.remove(id: prompt.id) }
                collectionPrompt = nil
            }
            .id(prompt.id)
        }
        .alert("No web link on the clipboard", isPresented: $invalidAudioLink) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Copy an HTTP or HTTPS link, then choose Paste as Audio again.")
        }
        .alert("Open the capture browser?", isPresented: $showConsentAlert) {
            Button("Open Browser") {
                settings.browserConsentGiven = true
                if let url = pendingSnifferURL {
                    model.snifferStartURL = url
                    pendingSnifferURL = nil
                }
                openWindow(id: "sniffer")
            }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text("""
            Danny will open a built-in browser window. While you browse, it lists every video \
            file and HLS stream it detects, so you can pick one to download. Only use this with \
            content you have permission to download.
            """)
        }
        .sheet(isPresented: $manager.pendingManualAdd) {
            AddURLSheet(url: $manualURL) { url, preset in
                _ = manager.add(url: url, qualityOverride: preset)
                manualURL = ""
            }
        }
        .task {
            model.watcher.start()
            #if DEBUG
                // `-sample-search <text>` (debug builds): open the search with this text.
                if let text = UserDefaults.standard.string(forKey: "sample-search") {
                    manager.filter.text = text
                    isSearching = true
                }
                // `-sample-clipboard <link>` (debug builds): offer this link in the toast.
                if let link = UserDefaults.standard.string(forKey: "sample-clipboard") {
                    model.watcher.offer = URL(string: link)
                }
                // `-sample-drop` (debug builds): show the drop highlight.
                if ProcessInfo.processInfo.arguments.contains("-sample-drop") {
                    isDropTargeted = true
                }
                // `-sample-sign-in <site id>` (debug builds): open that site's sign-in window.
                if let id = UserDefaults.standard.string(forKey: "sample-sign-in"),
                   let site = sessions.sites.first(where: { $0.id == id })
                {
                    openWindow(id: SignInView.windowID, value: site)
                }
            #endif
        }
    }

    private var topBars: some View {
        @Bindable var manager = manager
        return VStack(spacing: 0) {
            TitleBarView(
                filter: $manager.filter,
                isSearching: $isSearching,
                matchCount: manager.visibleItems.count,
                totalCount: manager.items.count,
                onDownload: { manager.add(url: $0) },
            )
            if isSearching {
                SearchScopeBar(
                    filter: $manager.filter,
                    counts: manager.filter.counts(in: manager.items),
                    sites: DownloadFilter.sites(in: manager.items, keeping: manager.filter.site),
                )
                .padding(.bottom, 6)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
    }

    private var listArea: some View {
        @Bindable var manager = manager
        return ZStack(alignment: .bottom) {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: D.Spacing.list) {
                        ForEach(manager.visibleGroups) { group in
                            VStack(spacing: D.Spacing.sectionHeader) {
                                SectionHeader(title: group.section.title)
                                LazyVStack(spacing: D.Spacing.list) {
                                    ForEach(group.items) { item in
                                        card(for: item)
                                    }
                                }
                            }
                        }
                        if manager.visibleItems.isEmpty {
                            EmptyListView(filter: manager.filter, items: manager.items)
                        }
                    }
                    .padding(.horizontal, D.Spacing.listInset)
                    .padding(.top, D.Spacing.listTop)
                    // The last card scrolls clear of the floating bar, a list gap above it.
                    .padding(.bottom, D.Size.bottomBar + D.Spacing.list)
                }
                .overlay {
                    if isDropTargeted {
                        DropHighlight()
                            .padding([.horizontal, .bottom], D.Spacing.listInset)
                            .padding(.bottom, 52) // clear of the bottom bar
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.15), value: isDropTargeted)
                .animation(.easeOut(duration: 0.2), value: model.watcher.offer)
                // ⌘V with no text field focused adds the clipboard's link.
                .focusable()
                .focusEffectDisabled()
                .focused($listFocused)
                .onKeyPress(.downArrow) { moveSelection(by: 1, proxy: proxy) }
                .onKeyPress(.upArrow) { moveSelection(by: -1, proxy: proxy) }
                .onKeyPress(.delete) { removeSelected() }
                .onKeyPress(.return) { openSelected() }
                .onKeyPress(keys: ["r"], phases: .down) { $0.modifiers == .command ? retrySelected() : .ignored }
                .onKeyPress(.space) { spaceOnSelected() }
                .quickLookPreview($previewURL)
                // Midnight, a clock change or waking up: Today becomes Earlier without a timer.
                .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
                    manager.today = .now
                }
                .onAppear { manager.today = .now } // the window was closed when the day changed
                .onPasteCommand(of: [.url, .plainText]) { _ in pasteFromClipboard() }
                .dropDestination(for: DroppedLink.self) { links, _ in
                    for link in links {
                        manager.add(url: link.url)
                    }
                    return !links.isEmpty
                } isTargeted: { isDropTargeted = $0 }
                // The bars float over the list; cards scroll under them through the
                // system's soft edge, a blurred fade drawn by the compositor.
                .safeAreaBar(edge: .top, spacing: 0) { topBars }
                .scrollEdgeEffectStyle(.soft, for: .top)
                .defaultScrollAnchor(.top)
                .onChange(of: model.windowRequest, initial: true) { _, request in
                    guard let request else { return }
                    model.windowRequest = nil
                    switch request {
                    case let .focus(id):
                        // A search or scope that hides the card is cleared so it can be shown.
                        if !manager.visibleItems.contains(where: { $0.id == id }) { manager.filter = DownloadFilter() }
                        selection = id
                        withAnimation { proxy.scrollTo(id, anchor: .center) }
                    case .browserCapture:
                        requestBrowser(url: nil)
                    case .settings:
                        openSettings()
                    }
                }
            }

            if let offer = model.watcher.offer {
                ClipboardToast(
                    url: offer,
                    onAccept: model.watcher.acceptOffer,
                    onDismiss: model.watcher.dismissOffer,
                )
                .padding(.horizontal, D.Spacing.listInset)
                .padding(.bottom, 60) // above the bottom bar
                .transition(.opacity)
            }

            BottomBarView(
                sortOrder: $manager.sortOrder,
                onBrowser: { requestBrowser(url: nil) },
                onPaste: pasteFromClipboard,
                onPasteAudio: pasteAsAudio,
                onEnterURL: { manager.pendingManualAdd = true },
                activity: { QueueActivity.of(manager.itemsWithProgress) },
                canPauseAll: manager.canPauseAll,
                canResumeAll: manager.canResumeAll,
                onPauseAll: { manager.pauseAll() },
                onResumeAll: { manager.resumeAll() },
            )
        }
    }

    private func card(for item: DownloadItem) -> some View {
        DownloadCardView(
            item: item,
            onRemove: { manager.remove(id: item.id) },
            onCancel: { manager.cancel(id: item.id) },
            onRetry: { manager.retry(id: item.id) },
            onReveal: { manager.revealInFinder(id: item.id) },
            onBrowserCapture: { requestBrowser(url: item.sourceURL) },
            onOpen: { manager.open(id: item.id) },
            onQuickLook: {
                selection = item.id
                previewURL = item.fileURL
            },
            onCopyLink: { model.watcher.copy(item.sourceURL) },
            onOpenPage: { manager.openOriginalPage(id: item.id) },
            isSelected: selection == item.id,
            onSignIn: signInAction(for: item),
            onChoose: { manager.choose(id: item.id, choice: $0) },
            onChooseSubtitles: { manager.chooseSubtitles(id: item.id, tracks: $0) },
            onChooseVideos: collectionAction(for: item),
            onResolveExisting: { manager.resolveExisting(id: item.id, with: $0) },
            onKeepExisting: {
                manager.keepExisting(id: item.id)
                manager.revealInFinder(id: item.id)
            },
            onPause: { manager.pause(id: item.id) },
            onResume: { manager.resume(id: item.id) },
        )
        .onTapGesture(count: 2) { manager.open(id: item.id) }
        .simultaneousGesture(TapGesture().onEnded {
            selection = item.id
            listFocused = true
        })
    }

    /// Opens the sign-in window for the item's site; nil when the site is unknown.
    private func signInAction(for item: DownloadItem) -> (() -> Void)? {
        guard let site = sessions.site(for: item.sourceURL) else { return nil }
        return { openWindow(id: SignInView.windowID, value: site) }
    }

    private func requestBrowser(url: URL?) {
        if settings.browserConsentGiven {
            model.snifferStartURL = url
            openWindow(id: "sniffer")
        } else {
            pendingSnifferURL = url
            showConsentAlert = true
        }
    }

    private func pasteFromClipboard() {
        guard let url = LinkIntake.pasteboardLink() else { return }
        manager.add(url: url)
    }

    /// Only the front download window owns the shortcut. Leave it to the
    /// text editor while typing, and keep it out of sheets and Quick Look.
    private var audioShortcut: Binding<Bool>? {
        guard canPasteAudio, !isSearching || listFocused else { return nil }
        return $audioPasteRequested
    }

    private var canPasteAudio: Bool {
        collectionPrompt == nil && audioPaste == nil && !invalidAudioLink && !manager.pendingManualAdd
            && !showConsentAlert && previewURL == nil
    }

    private func pasteAsAudio() {
        guard canPasteAudio else { return }
        guard let request = AudioPaste(url: LinkIntake.pasteboardLink(), defaults: settings.qualityPreset) else {
            invalidAudioLink = true
            return
        }
        audioPaste = request
    }
}

/// The list's keys: they act on the selected card.
private extension MainWindow {
    struct CollectionPrompt: Identifiable {
        let id: UUID
        let listing: CollectionListing
    }

    func collectionAction(for item: DownloadItem) -> (() -> Void)? {
        guard item.status == .choosing, let listing = manager.collections[item.id] else { return nil }
        return { collectionPrompt = CollectionPrompt(id: item.id, listing: listing) }
    }

    var selectedItem: DownloadItem? {
        manager.visibleItems.first { $0.id == selection }
    }

    func moveSelection(by step: Int, proxy: ScrollViewProxy) -> KeyPress.Result {
        let items = manager.visibleItems
        guard let next = items.selection(movingFrom: selection, by: step),
              let item = items.first(where: { $0.id == next })
        else { return .ignored }
        selection = next
        proxy.scrollTo(next)
        // VoiceOver's cursor doesn't follow the keyboard selection, so say where it went.
        AccessibilityNotification.Announcement(item.title).post()
        return .handled
    }

    func removeSelected() -> KeyPress.Result {
        guard let id = selectedItem?.id else { return .ignored }
        let next = manager.visibleItems.selection(afterRemoving: id)
        manager.remove(id: id)
        selection = next
        return .handled
    }

    func openSelected() -> KeyPress.Result {
        if let item = selectedItem, let choose = collectionAction(for: item) {
            choose()
            return .handled
        }
        guard let item = selectedItem, item.fileURL != nil else { return .ignored }
        manager.open(id: item.id)
        return .handled
    }

    func retrySelected() -> KeyPress.Result {
        guard let item = selectedItem, item.status == .failed else { return .ignored }
        manager.retry(id: item.id)
        return .handled
    }

    /// Space pauses or resumes an active card and previews a finished one; again, it closes the preview.
    func spaceOnSelected() -> KeyPress.Result {
        if previewURL != nil {
            previewURL = nil
            return .handled
        }
        guard let item = selectedItem else { return .ignored }
        if item.status.canPause {
            manager.pause(id: item.id)
        } else if item.status == .paused {
            manager.resume(id: item.id)
        } else if let url = item.fileURL {
            previewURL = url
        } else {
            return .ignored
        }
        return .handled
    }
}

/// Names a section of the list: small, quiet, above its first card.
private struct SectionHeader: View {
    let title: String

    var body: some View {
        Text(title)
            .font(D.Font.sectionHeader)
            .foregroundStyle(D.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, D.Spacing.sectionHeaderInset)
            .accessibilityAddTraits(.isHeader)
    }
}
