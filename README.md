<div align="center">

<img src="Resources/Assets.xcassets/AppIcon.appiconset/icon_256x256.png" width="128" height="128" alt="Danny's icon, a purple character with a calm face">

# Danny

**The open-source video downloader for macOS.**<br>
Paste a link, watch it download, get a file. Native, light and private.

[![Release](https://img.shields.io/github/v/release/orpheus-ui/danny?include_prereleases&label=release&color=7c5cff)](https://github.com/orpheus-ui/danny/releases)
[![CI](https://img.shields.io/github/actions/workflow/status/orpheus-ui/danny/ci.yml?branch=development&label=CI)](https://github.com/orpheus-ui/danny/actions/workflows/ci.yml)
[![macOS 26+](https://img.shields.io/badge/macOS-26%2B-000000?logo=apple&logoColor=white)](#requirements)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)](https://www.swift.org)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
[![Stars](https://img.shields.io/github/stars/orpheus-ui/danny?style=flat&color=yellow)](https://github.com/orpheus-ui/danny/stargazers)

[**Download**](https://github.com/orpheus-ui/danny/releases) ·
[Features](#features) ·
[Install](#install) ·
[Build](#build) ·
[Roadmap](docs/roadmap.md) ·
[Contributing](CONTRIBUTING.md)

<img src="docs/screenshots/main.png" width="620" alt="Danny downloading two videos, with one queued and two finished">

</div>

> [!NOTE]
> Danny is in **0.x preview**. It works every day, but expect rough edges and changes
> between releases. Bug reports are very welcome.

## Why Danny

- **Downloads from almost anywhere.** [yt-dlp](https://github.com/yt-dlp/yt-dlp)'s 1000+
  sites (YouTube, X, Instagram, TikTok, Vimeo…), and **Browser Capture** for the rest:
  browse to the page, play the video, pick the stream.
- **Light.** Nothing runs while Danny is idle. The progress bar is a Metal shader that
  draws only while something changes.
- **At home on macOS.** SwiftUI and Liquid Glass, a menu-bar item, Quick Look, Dock
  progress, notifications and keyboard control.
- **Private.** No accounts, no telemetry. You can turn off GitHub checks for a newer
  yt-dlp. App update checks and SponsorBlock lookups are off by default.
- **Open source.** MIT licensed, built in the open.

## Features

<table>
<tr>
<td width="50%" valign="top">

### Download
- **Any link, any way in:** ⌘V in the window, drag and drop a link or `.webloc`, the
  `+` menu, or a copied link Danny offers when you switch back
- **Browser Capture:** a built-in browser that detects `<video>` elements, HLS (`m3u8`)
  and DASH (`mpd`) streams, with an ad and tracker blocker
- **Sign in to sites:** downloads that need an account work as you, signed in on the
  site's own page
- **Quality presets** remember resolution, codec, container and audio settings.
  Save a preset in [Settings → Quality](docs/screenshots/preset-quality.png).
  Choose **Ask** for an on-card picker or use **⌘N** for a one-time override.
- **Audio only** saves MP3, M4A or the original audio, including cover art and
  chapters when supported. **⌥⌘V** opens the [audio picker](docs/screenshots/preset-audio.png)
  for just the copied link. The bitrate applies only when converting audio.
- **Save a clip.** In [Download from URL](docs/screenshots/after93-clip.png), choose
  **Download a clip** and enter start and end times. Danny requests just that
  section from indexed MP4 or M4A streams with a known duration. Clips need
  Full Speed and cannot use a SOCKS proxy. Cuts may land on nearby keyframes.
  Resuming restarts the section. Clips omit captions and SponsorBlock.
- **Subtitles and chapters** are optional in [Settings → Downloads](docs/screenshots/subs-downloads.png).
  Pick subtitle languages on the [video card](docs/screenshots/subs-choose.png)
  or skip them. Danny labels auto-generated captions and saves subtitle files
  beside the video.
- **SponsorBlock** can skip sponsors on YouTube or mark them as chapters.
  [Turning it on](docs/screenshots/after92-downloads.png) sends SponsorBlock the
  first four characters of each video ID’s hash. When saving subtitles, Skip
  marks chapters instead so the captions stay in sync.

</td>
<td width="50%" valign="top">

### Stay in control
- **Playlists and channels** — add a collection link and click
  [Choose Videos](docs/screenshots/collection-picker.png) to pick individual
  videos or select all available entries. A video link with playlist context
  still downloads just that video. YouTube channels open on the Videos tab
  when available. Paste a Shorts or Live tab link to choose from it directly.
- **Follow a collection** — click [Follow](docs/screenshots/follow-picker.png)
  for new videos only or include the older ones you selected. Danny checks
  when it opens and uses your current defaults for new videos. Open
  [Download → Following](docs/screenshots/follow-list.png) to check now or
  unfollow. Your queue and downloaded files stay in place. If a channel
  combines several tabs, paste a single tab link to follow it. Posts with
  numbered clips support one-time downloads only.
- **Smart queue:** concurrent downloads, pause and resume (Pause All, ⌥⌘P), retry,
  cancel; a paused download survives a quit
- **Speed modes:** Full Speed, Balanced or Background, your own limits, or Wi-Fi only
- **Clear failures:** a short reason and the one action that can help
- **Already downloaded?** Replace it, keep both, or show the one you have

</td>
</tr>
<tr>
<td width="50%" valign="top">

### Organize
- **A folder per site** and filename templates, with a live preview
- **Grouped list:** active first, then Today and Earlier
- **Search** filters your downloads; paste a link into it to download
- **History** that survives relaunches, with Clear Cache for the web data

</td>
<td width="50%" valign="top">

### Everywhere on your Mac
- **Menu-bar item** with progress, paste to download and recent files
- **Dock progress** and a notification when a download finishes
- **Quick Look** with Space, double-click to open, hover for Reveal and Copy Link
- **Keyboard:** arrows select, ⌫ removes, ⌘R retries, Return opens

</td>
</tr>
</table>

<div align="center">
<img src="docs/screenshots/states.png" width="620" alt="Cards for each download state: downloading, paused, choosing a quality, already downloaded, fetching and merging">
</div>

## Install

1. Download the latest DMG from [**Releases**](https://github.com/orpheus-ui/danny/releases).
2. Open it and drag **Danny** to Applications.

**Danny → Check for Updates…** downloads and installs verified app updates
in Danny. Automatic checks and installation are separate opt-ins under
[Engine & Updates](docs/screenshots/after97-engine.png). Checks contact GitHub.
Automatic updates install when you quit. If you choose to restart for an update,
Danny waits for the queue to clear, including paused downloads.

The v0.1.0 preview needs a one-time manual upgrade. Danny keeps its bundled
yt-dlp engine current independently of app updates.

> [!IMPORTANT]
> 0.x builds aren't notarized yet, so macOS blocks the first launch. Open Danny once,
> then go to **System Settings → Privacy & Security → Open Anyway**
> ([details](docs/releasing.md#installing-an-unsigned-build)).

Homebrew is on the way: `brew install --cask orpheus-ui/tap/danny`.

## Requirements

| | |
|---|---|
| **macOS** | 26 Tahoe or newer (Danny is built on Liquid Glass) |
| **Bundled** | [yt-dlp](https://github.com/yt-dlp/yt-dlp), [ffmpeg](https://ffmpeg.org) (LGPL build), [QuickJS-ng](https://github.com/quickjs-ng/quickjs) |
| **To build** | Xcode 26 with its Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain`) |

## Usage

| Do | How |
|---|---|
| Download a link | **⌘V** in the window, drag it in, or **⌘⇧V** from anywhere in Danny |
| Download just the audio | **⌥⌘V** in the window or **Download → Paste as Audio…**. Choose a format and press Return. |
| Choose settings for one link | **⌘N** → [For this download](docs/screenshots/preset-add.png) → a saved preset or **Custom…** |
| Grab a stream yt-dlp can't | **Browser Capture**: the globe button or **⌘⇧B**, then play the video and pick it from the sidebar |
| Download as yourself | **Settings › Sources**: sign in to YouTube, Instagram, X, Facebook or any site you add |
| Open a finished video | Double-click, Return, or Space for Quick Look |
| Pause everything | **⌥⌘P** |
| Settings | **⌘,** (General, Downloads, Quality, Network, Sources, Engine & Updates) |

## Build

```bash
make bootstrap   # tools (Homebrew), git hooks, asset catalog, Xcode project
make run         # build and launch
```

`make help` lists every command, and `make check` runs lint and tests. Once the project
is generated, `open Danny.xcodeproj` works too. Run `make project` after
cleaning to restore the checksum-verified Sparkle framework.

<details>
<summary><b>Where Danny finds yt-dlp and ffmpeg</b></summary>

1. **Kept current** (yt-dlp only): each time Danny opens, it fetches yt-dlp's latest
   release, checks it against the published checksums and keeps it in
   `~/Library/Application Support/Danny/bin`. Turn it off in Settings › Engine & Updates.
2. **Bundled** in `Danny.app/Contents/Resources/bin`. Run `./scripts/fetch-dependencies.sh`
   before building to include them (the first run builds ffmpeg from source, which takes
   a few minutes).
3. **Homebrew**: `brew install yt-dlp ffmpeg` (`/opt/homebrew/bin`, `/usr/local/bin`)
4. Anything on your `PATH`

</details>

<details>
<summary><b>Licenses of bundled tools</b></summary>

[Sparkle](https://sparkle-project.org) is MIT licensed. Its license ships in
`Danny.app/Contents/Resources/Sparkle-LICENSE.txt`. `yt-dlp` is public domain (Unlicense). QuickJS-ng (`qjs`) is MIT licensed. `ffmpeg` and
`ffprobe` are an LGPL build made from source by `scripts/build-ffmpeg.sh`; their license
texts ship in `Danny.app/Contents/Resources/bin/licenses`, and each GitHub Release carries
the exact source archives. The title font, Space Grotesk, is bundled under the SIL Open
Font License; its license text ships in `Danny.app/Contents/Resources/Fonts`.

</details>

## Roadmap

| Release | Headline |
|---|---|
| **0.x preview** | Everything above |
| **1.0** | Send to Danny from other apps · Apple signing and notarization |
| **1.1** | Torrents you can watch while they download |
| **2.0** | Plugins: any site, any file type, written in any language |

The full plan is in [docs/roadmap.md](docs/roadmap.md).

## Contributing

Bug fixes and design polish are welcome, and plugins from 2.0. Start with
[CONTRIBUTING.md](CONTRIBUTING.md). Found a security issue? See [SECURITY.md](SECURITY.md).

## Legal

Danny is a download manager. It doesn't host, index or bypass DRM for any content. You
are responsible for respecting copyright and each site's terms of service. Danny isn't
affiliated with YouTube, X, Instagram or Downie, which inspired it.

## License

[MIT](LICENSE). Copyright © 2026 Danny contributors.
