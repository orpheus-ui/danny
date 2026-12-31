# Architecture

How the pieces fit today, and where they are heading. Why they're shaped this
way: [decisions.md](decisions.md).

## Today

One SwiftUI app target, generated from `project.yml` by XcodeGen.

```
Sources/
  DannyApp.swift        app entry, windows (main, Browser Capture, Settings), menu commands
  Models/               DownloadItem, its Status and SortOrder
  Services/
    DownloadManager     the queue: add/pause/resume/cancel/retry/remove, concurrency, runs downloads
    YTDLPClient         runs yt-dlp as a child process, parses its progress output
    DownloadEngine      what the manager asks of yt-dlp; tests pass a fake
    ExistingFiles       finds an earlier download of the same video in the folder
    SystemProxy         the macOS proxy as `--proxy`, read when a yt-dlp run starts
    NetworkPath         whether the path is metered (NWPathMonitor, observed), for Wi-Fi only
    AppUpdater          Sparkle checks and verified app installation, independent of the download engine
    YTDLPUpdater        at launch, installs the latest verified yt-dlp in Application Support
    PersistenceStore    history.json in ~/Library/Application Support/Danny
    AppSettings         UserDefaults-backed settings
    ClipboardWatcher    offers a copied link when Danny becomes active
    LinkIntake          finds the link in pasted or dropped text, URLs and .webloc files
    SystemStatus        Dock and menu-bar progress (≤1 update/s) and a notification per finished download
  Sniffer/              Browser Capture — a WKWebView that reports media URLs it sees
  Views/                main window, card, progress bar, title/bottom bars, settings
  UI/                   design tokens (`D`), glass effects, pill buttons, formatters
Tests/DannyTests/       Swift Testing unit tests
```

### A download, end to end

1. A URL arrives — `+` menu, ⌘⇧V, the clipboard watcher, or Browser Capture.
2. `DownloadManager.add` queues a `DownloadItem` and `pump()` starts it when a slot is free.
   Enter URL can attach a copy of a named or custom `QualityPreset`. Paste as Audio
   starts with the current audio settings and asks for the format and conversion
   bitrate. These choices travel with the card across restarts. Editing or deleting
   a saved preset leaves the queued copy and other downloads alone.
3. `YTDLPClient.probe` runs `yt-dlp -J` for title, size, resolution and thumbnail.
   Flat playlist and channel results wait on a Choose Videos card without
   occupying a download slot. Only the original link persists while waiting.
   Danny replaces the card with the selected available pages in source order,
   skipping active duplicates. Each new card inherits any one-time preset and
   goes through the usual probe and destination checks. A link to an individual
   video keeps its single-video behavior even in a playlist. For videos that
   share a single post URL, Danny stores the selected index and verifies its
   video ID on the next probe. Probes and downloads ignore external yt-dlp
   configuration to keep playlist limits under Danny's control.
   When subtitle selection is on, a simulated video probe also lists the
   supplied and generated languages. A card with tracks releases its queue
   slot while it waits for a selection or Skip. The card stores language
   codes and their sources, without saving subtitle URLs.
   A clip also stores the requested start and end in milliseconds. Every probe
   checks the source identity and duration and limits format choices to direct
   MP4 or M4A streams over HTTP(S). A bounded range check verifies a seek
   index on each selected input, reading at most 64 KiB per stream. This uses
   ephemeral requests without cookies or saved credentials. Clip transfers
   cannot enforce speed caps or SOCKS proxies and stop if either is active.
   Each range has its own queue identity and filename marker,
   so a clip cannot replace the full download or suppress a followed episode.
   yt-dlp passes the section to FFmpeg with seeking required. There is no
   fallback to downloading the whole video. Stream copying can align cuts
   to nearby keyframes. Clips omit subtitle files and full-length chapters.
4. Before downloading, `ExistingFiles` looks for a file of the same video and kind
   (video or audio) by its `[id]`. Depending on the card's answer or the setting, the
   old file goes to the Trash, the new one is named `… [id] (2).ext`, or the card
   ends on the file already there. yt-dlp's "has already been downloaded" line
   leads to the same question when the check misses a file.
   Audio extraction stages the input and artwork in a private folder for
   each card. Only the finished audio moves into the destination, so the
   converter cannot consume a previously downloaded video or cover.
   `DownloadRun` keeps the stream selection separate from output naming and
   postprocessing. A resumed probe repeats the selection. Conversion, artwork
   and chapter options apply only to the download.
   Subtitles use the video's filename and Keep Both suffix. Completed subtitle
   files survive retry and cleanup. Subtitle progress stays out of the video total.
   For matching YouTube videos, the current SponsorBlock preference applies at
   download time, including on resume. yt-dlp looks up sponsor segments using
   the first four hex digits of the video ID hash. Skip marks chapters instead
   of cutting when a caption file needs the original timeline. A failed lookup
   retries once without SponsorBlock, preserving any media already downloaded.
5. `YTDLPClient.downloadStream` sends progress and postprocessor events to the manager.
   The card shows Merging only between yt-dlp's `Merger` start and finish events.
   Moving or remuxing a single file leaves the card in Downloading. A successful
   exit publishes the final output path once.
6. Pausing stops yt-dlp and its FFmpeg helpers. Resume continues ordinary
   partial downloads. A clip uses FFmpeg stream copy, which cannot resume
   in place. Pausing discards that partial and Restart Clip fetches just the
   selected section again. Cancelling or removing an unfinished card deletes its
   partial files (`.part`, merge parts) once yt-dlp has stopped; finished files are
   never touched.
7. The item becomes `.finished` or `.failed`; history is saved (debounced) to `history.json`.
   At launch, paused cards stay paused and cards that were running are queued again.

### Following a collection

Following records the available videos at that moment. The selection controls
which of them to download immediately. Private and upcoming entries stay
eligible when they become available. A channel follow uses the tab that
supplied the initial list. Combined tabs and posts with only positional clip
identities support one-time selection. Danny checks each collection once on
launch, one at a time, and on request from Download → Following. The network
observer defers checks while offline or waiting for Wi-Fi. There is no timer.

The refresh compares site-specific IDs and page digests off the main actor.
Overlapping follows share a record of automatic downloads until the last
follow is removed. Clearing a card cannot queue the episode again, and manual
downloads stay available. New videos enter the regular queue using current
defaults. Before downloading, Danny saves the queue and seen entries in
one atomic replacement of `history.json`. Failed checks preserve the previous baseline.
Partial results can add to it without dropping older entries. Failed downloads
remain on their cards for Retry. Unfollowing stops checks and retains the queue.
The history reader also accepts the original array of cards.

Browser Capture injects a script into the page that reports every media URL it
sees (`<video>` sources, network requests matching media patterns) through a
`WKScriptMessageHandler`; `SnifferStore` classifies them as HLS, DASH or file and
leaves out media from known ad hosts. Unless switched off, a `WKContentRuleList` built
from the same hosts blocks ads and trackers in WebKit's network process (ADR-019); the
sign-in window loads without it.

### State

`DownloadManager` is `@Observable` and `@MainActor`; views read it through the
environment. yt-dlp runs off the main actor (`@concurrent`) and reports back
through an `AsyncThrowingStream`.

Each card reads its own `LiveProgress` line. A visible download reveals the
latest reported width with a Core Animation mask at up to 30 fps. Resizing
places the mask immediately. Merging preserves the known fraction. Static
cards, covered windows and Reduce Motion skip the reveal. The quality picker
draws only the countdown ticks still due while visible. Its automatic choice
uses a separate continuous clock deadline in `DownloadManager`.

Every yt-dlp run is pinned to the bundled QuickJS-ng (`Binaries.runtimeArguments`,
ADR-016), which yt-dlp needs to read YouTube's player. When the first try is refused,
the retry asks for other YouTube clients: iOS when signed out, `tv` and `mweb` when
signed in, because yt-dlp drops clients that can't send cookies.

YouTube links go signed out first (`SignInSite.signsInOnlyWhenAsked`): YouTube serves
some signed-in accounts only SABR streams, which yt-dlp can't read, so those
accounts would get 360p. The session's cookies are used when the probe says the
link needs a sign-in (age-restricted, members-only, private).

### Download engine updates

Danny ships with yt-dlp. By default it checks for a newer version at launch
and stores verified updates in Application Support. Settings reuses the version
reported by that check, even if the network request fails. It runs a local
version check of its own when no update check has run or the executable has
changed. Cancelling a version check leaves the displayed result alone.

### Application updates

Sparkle stores both opt-ins and verifies the feed signature, app identity and
download signature before extraction. Danny also checks the release URL against
the project and rejects items with failed signature validation. The manual
command uses the standard in-app installer. Automatic downloads can install on
quit. An interactive relaunch waits for active cards, download processes and
background checks. Observation wakes the installer when that state changes.
The manager flushes history and blocks new work during handoff. A cancelled
handoff releases the queue. Quitting stops active transfers, waits for the
processes and cookie cleanup, then saves the queue again. Local builds with
build number 1 leave the production updater disabled. See [Releasing](releasing.md#in-app-updates).

## Where it's heading

The [roadmap](roadmap.md) groups milestones by release.

| Release | Changes in order |
|---|---|
| v1.0 | Finish card tests and UI performance work (M1), extend the download options and macOS integrations (M4), then ship signed builds and app updates (M5). |
| v1.1 | A torrent helper serves the file over local HTTP with byte ranges while it downloads. Danny opens the stream in the user's player (M3, ADR-017). |
| v2.0 | Move the queue, engines and persistence into `DannyCore`. Introduce out-of-process plugins for yt-dlp and native HTTP downloads (M2), then add opt-in AI extraction (M4). |

Target shape after M2:

```
Danny (app)       SwiftUI views only — reads DannyCore, never runs processes itself
DannyCore         queue, download engine, persistence, plugin host
Plugins           separate executables speaking JSON over stdin/stdout (docs/plugins.md, M2)
```

Rule for the split: **views don't start processes or touch the file system; the
core doesn't import SwiftUI.**
