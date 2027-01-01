# Roadmap

**The v0.2.1 preview fixes the download engine status in Settings.**
The [M1 plan](plans/2026-10-14-m1-match-the-design.md) still tracks final
visual sign-off against the design.

The roadmap sets release scope and order. [GitHub milestones](https://github.com/orpheus-ui/danny/milestones)
track individual issues and their acceptance criteria. [Plans](plans/) describe
implementation across several PRs. The [backlog](backlog.md) holds unscheduled work.

## Releases

| Release | Milestones in order | Goal |
|---|---|---|
| [v0.1.0 preview](https://github.com/orpheus-ui/danny/releases/tag/v0.1.0) | Released 2026-10-25 | First public build, ad-hoc signed |
| [v0.2.0 preview](https://github.com/orpheus-ui/danny/releases/tag/v0.2.0) | M1, M4 and M5 | Smoother progress, audio presets, subscriptions, captions, SponsorBlock, clips and signed app updates |
| [v0.2.1 preview](https://github.com/orpheus-ui/danny/releases/tag/v0.2.1) | Patch | Show the installed yt-dlp version after an engine check |
| v1.0.0 | [M1](https://github.com/orpheus-ui/danny/milestone/1) → [M4](https://github.com/orpheus-ui/danny/milestone/2) → [M5](https://github.com/orpheus-ui/danny/milestone/3) | A signed, self-updating video downloader |
| v1.1.0 | [M3](https://github.com/orpheus-ui/danny/milestone/4) | Watch torrents while they download |
| v2.0.0 | [M2](https://github.com/orpheus-ui/danny/milestone/5) → [M4](https://github.com/orpheus-ui/danny/milestone/6) | Plugins for any file type and opt-in AI extraction |

## Shipped in v0.1.0

- **M0 — Foundation.** Native SwiftUI on macOS 26, XcodeGen, formatting, lint,
  tests, CI and protected development and release branches.
- **M1 — Design.** Design tokens, the title and bottom bars, search and link
  intake, full-bleed cards, the empty list and the Metal progress bar. The list
  is cached and progress updates redraw individual cards once a second with
  easing capped at 30 fps ([#60](https://github.com/orpheus-ui/danny/pull/60),
  [#63](https://github.com/orpheus-ui/danny/pull/63)).
- **[M1.5 — Everyday use](plans/2026-10-16-m1-5-everyday-use.md).** Paste,
  drag and drop, clipboard offers on activation, Quick Look, keyboard control,
  notifications, Dock and menu-bar progress, grouping, retry guidance and
  tabbed settings. Downloads support pause and resume across launches, per-site
  folders, filename templates, Wi-Fi only, per-download speed limits and
  [keeping the Mac awake](https://github.com/orpheus-ui/danny/pull/34).
- **Download engine.** Site sign-in, Browser Capture with ad and tracker
  blocking, cache clearing and signature-verified yt-dlp updates. Resolution
  caps, two format profiles and an on-card picker already work. Audio only
  extracts M4A or the best available audio, including from
  [combined streams](https://github.com/orpheus-ui/danny/pull/75).
- **Release tooling.** CI builds a universal app, packages a DMG and ZIP,
  produces checksums and drafts release notes. The bundle includes pinned
  yt-dlp, QuickJS-ng and the tested LGPL builds of ffmpeg and ffprobe.
  The preview was ad-hoc signed without notarization.

## M1 — Match the design

The [M1 plan](plans/2026-10-14-m1-match-the-design.md) covers the design
references and measurement conditions. Completed issues are listed in
[the M1 milestone](https://github.com/orpheus-ui/danny/milestone/1).

- [x] [#81](https://github.com/orpheus-ui/danny/issues/81) Compare rendered snapshots of every card state in CI.
- [x] [#82](https://github.com/orpheus-ui/danny/issues/82) Stop countdown and fill animations in hidden or covered windows.
- [x] [#83](https://github.com/orpheus-ui/danny/issues/83) Show Merging while yt-dlp combines separate streams.
- [x] [#84](https://github.com/orpheus-ui/danny/issues/84) Reduce idle wakeups with completed cards in the window.
- [x] [#85](https://github.com/orpheus-ui/danny/issues/85) Trace the temporary graphics allocation during downloads.
- [x] [#86](https://github.com/orpheus-ui/danny/issues/86) Profile progress easing and reduce active CPU use.

## M4 — Smarter downloads (v1.0)

The four headline features are **following channels**, **audio mode**,
**SponsorBlock and subtitles**, and **Send to Danny** from other apps.

- [x] [#87](https://github.com/orpheus-ui/danny/issues/87) Offer MP3, M4A and original audio with cover art and chapters.
- [x] [#88](https://github.com/orpheus-ui/danny/issues/88) Save quality presets and override one download, including Paste as Audio.
- [x] [#89](https://github.com/orpheus-ui/danny/issues/89) Select items from a playlist or channel.
- [x] [#90](https://github.com/orpheus-ui/danny/issues/90) Follow collections and fetch new episodes when Danny opens.
- [x] [#91](https://github.com/orpheus-ui/danny/issues/91) Save subtitles beside the video and preserve chapters.
- [x] [#92](https://github.com/orpheus-ui/danny/issues/92) Skip SponsorBlock segments or mark them as chapters.
- [x] [#93](https://github.com/orpheus-ui/danny/issues/93) Fetch a section by start and end time without downloading the whole video.
- [ ] [#94](https://github.com/orpheus-ui/danny/issues/94) Receive links through the Share menu and Services.
- [ ] [#95](https://github.com/orpheus-ui/danny/issues/95) Add a Shortcuts action and a `danny://` URL scheme.

## M5 — Release (v1.0)

The [release workflow](releasing.md) already supports conditional signing.
Stable releases require Developer ID signing and notarization (ADR-010).

- [ ] [#96](https://github.com/orpheus-ui/danny/issues/96) Configure and verify signing, notarization and stapling for stable builds.
- [x] [#97](https://github.com/orpheus-ui/danny/issues/97) Publish an EdDSA-signed Sparkle appcast and install app updates when idle or quitting safely.
- [ ] [#98](https://github.com/orpheus-ui/danny/issues/98) Publish and maintain the project Homebrew tap from released ZIPs.
- [ ] [#99](https://github.com/orpheus-ui/danny/issues/99) Check the final artifacts, publish v1.0.0 and verify the distribution channels.

The official Homebrew cask follows v1.0 once the project qualifies (ADR-011).

## M3 — Torrents and streaming (v1.1)

- [ ] [#100](https://github.com/orpheus-ui/danny/issues/100) Compare librqbit and anacrolix/torrent as helper processes (ADR-006).
- [ ] [#101](https://github.com/orpheus-ui/danny/issues/101) Handle magnets and `.torrent` files in the existing queue.
- [ ] [#102](https://github.com/orpheus-ui/danny/issues/102) Prioritize sequential pieces and serve a seekable local HTTP stream.
- [ ] [#103](https://github.com/orpheus-ui/danny/issues/103) Open the stream in the user's player ([ADR-017](decisions.md#adr-017--no-built-in-player-play-opens-the-users-player)).

## M2 — Clean core and plugins (v2.0)

- [ ] [#104](https://github.com/orpheus-ui/danny/issues/104) Extract the queue, engine and persistence into a SwiftUI-free `DannyCore` package.
- [ ] [#105](https://github.com/orpheus-ui/danny/issues/105) Verify asynchronous exit, cancellation and resume across concurrent yt-dlp processes.
- [ ] [#106](https://github.com/orpheus-ui/danny/issues/106) Specify out-of-process JSON messaging over standard input and output. Model files of any type in the protocol, queue and cards (ADR-004).
- [ ] [#107](https://github.com/orpheus-ui/danny/issues/107) Move yt-dlp and site-specific retries into the first plugin.
- [ ] [#108](https://github.com/orpheus-ui/danny/issues/108) Add discovery, installation and permissions for plugins.
- [ ] [#109](https://github.com/orpheus-ui/danny/issues/109) Download direct files and resolved URLs with a native HTTP engine. Retry and resume individual byte ranges, adapt connection count to throughput and throttling, and share a live speed limit.
- [ ] [#110](https://github.com/orpheus-ui/danny/issues/110) Show per-connection progress lanes that merge on completion.

## M4 — AI-assisted extraction (v2.0)

This opt-in fallback depends on the M2 plugin protocol.

- [ ] [#111](https://github.com/orpheus-ui/danny/issues/111) Offer local providers first (Ollama and LM Studio) and explicit cloud choices (OpenRouter and CheaperInference). Show what goes to which provider and ask before each new site. Never switch to a cloud provider automatically.
- [ ] [#112](https://github.com/orpheus-ui/danny/issues/112) Validate the proposed origin and media type, decline DRM-protected streams and reuse successful site recipes without further model calls.
