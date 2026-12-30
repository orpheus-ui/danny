# Backlog

[Unscheduled issues](https://github.com/orpheus-ui/danny/milestone/7) are candidates for
future work. Release commitments belong in the [roadmap](roadmap.md). Each issue
holds the acceptance criteria. When scheduling an item, move its issue to the
target milestone and move the link to the roadmap.

## Known gaps

| Issue | What remains |
|---|---|
| [#113](https://github.com/orpheus-ui/danny/issues/113) Custom sign-ins | `SignInSite` misses applicable parent-domain cookies for a custom subdomain. Keep sibling and host-only cookies scoped correctly. |
| [#114](https://github.com/orpheus-ui/danny/issues/114) Menu-bar time left | `LiveProgress` needs to pass the byte count that `MenuBarList` uses for time estimates. |
| [#116](https://github.com/orpheus-ui/danny/issues/116) Quality fallback | Tell the user when the requested resolution is unavailable and show the actual result. |
| [#117](https://github.com/orpheus-ui/danny/issues/117) System proxy rules | `SystemProxy` supports fixed proxies. Honor automatic discovery, PAC scripts and bypass lists. |
| [#118](https://github.com/orpheus-ui/danny/issues/118) Authenticated proxies | Retrieve credentials from Keychain with permission and keep them out of command-line arguments. |
| [#119](https://github.com/orpheus-ui/danny/issues/119) Low disk space | Pause affected downloads, explain the cause and preserve resumable files. |
| [#120](https://github.com/orpheus-ui/danny/issues/120) Rate limits | Back off on temporary restrictions such as HTTP 429 without blocking other sites. |

## Debt

- [#115](https://github.com/orpheus-ui/danny/issues/115) Move remaining disk work off the main actor.
  Check `Favicons`, history, file scans, Trash and partial cleanup in
  `DownloadManager+Existing.swift`, and cookie files in `SiteSessions`.
  [#77](https://github.com/orpheus-ui/danny/pull/77) already moved the file ownership lookup off the main actor.
- [#121](https://github.com/orpheus-ui/danny/issues/121) Move user-facing Swift strings into a String Catalog before localization.
- [#122](https://github.com/orpheus-ui/danny/issues/122) Evaluate reducing the bundle size. Compare shared ffmpeg libraries with the two static tools and assess the impact of fetching yt-dlp on first use (ADR-012 and ADR-013).

Card snapshots, visibility, live merge status and resource measurements are
tracked in [M1](https://github.com/orpheus-ui/danny/milestone/1). The
`DownloadManager` split and asynchronous process waits are in
[M2](https://github.com/orpheus-ui/danny/milestone/5).

## Downloads and organization

- [#123](https://github.com/orpheus-ui/danny/issues/123) Select page assets by type and size in Browser Capture, including images, documents and archives.
- [#124](https://github.com/orpheus-ui/danny/issues/124) Extend per-site folders with file-type presets and optional actions such as unzip, open, reveal or run a Shortcut.
- [#125](https://github.com/orpheus-ui/danny/issues/125) Check file integrity against a checksum supplied by a page or plugin.
- [#126](https://github.com/orpheus-ui/danny/issues/126) Schedule queue start and pause times alongside existing Wi-Fi and pause controls.
- [#128](https://github.com/orpheus-ui/danny/issues/128) Embed video thumbnails, chapters and metadata by default where supported.
- [#129](https://github.com/orpheus-ui/danny/issues/129) Offer automatic history cleanup after a day, week or month, or never. Flag missing files.
- [#131](https://github.com/orpheus-ui/danny/issues/131) Choose dubbed tracks by preferred language with a per-download override.
- [#132](https://github.com/orpheus-ui/danny/issues/132) Record live streams from the start where supported.

## Network controls

- [#133](https://github.com/orpheus-ui/danny/issues/133) Let advanced users adjust yt-dlp's eight concurrent fragments from 1 to 16 for DASH and HLS.
- [#127](https://github.com/orpheus-ui/danny/issues/127) Once the native engine ships, allow automatic or manual connection counts with a per-download override. Revisit the separate fragment control then.
- [#134](https://github.com/orpheus-ui/danny/issues/134) Share one live speed cap across the queue. The activity pill already shows total speed and changes modes. Today those limits apply per process at launch.

## Interface and integrations

- [#130](https://github.com/orpheus-ui/danny/issues/130) Allow hiding the Dock icon while the menu-bar item is enabled.
- [#135](https://github.com/orpheus-ui/danny/issues/135) Offer original completion and failure sounds alongside system and silent options.
- [#136](https://github.com/orpheus-ui/danny/issues/136) Extend Sources with plugin versions, updates, permissions and a site support lookup. Keep site sign-ins, content blocking and Clear Cache available.
- [#137](https://github.com/orpheus-ui/danny/issues/137) Add optional site searches and custom URL templates while preserving local queue filtering.
- [#138](https://github.com/orpheus-ui/danny/issues/138) Allow a custom ffmpeg with a version check and bundled fallback.
- [#139](https://github.com/orpheus-ui/danny/issues/139) Evaluate Safari, Chromium and Firefox extensions after the macOS sharing integrations.
- [#140](https://github.com/orpheus-ui/danny/issues/140) Submit the official Homebrew cask after v1.0 once eligible. The project tap is part of M5.
- [#141](https://github.com/orpheus-ui/danny/issues/141) Decide what the title-bar chevron should switch before adding it.
