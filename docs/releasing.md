# Releasing

How a version of Danny gets from `development` to users. The pipeline lives in
`scripts/release.sh` and `.github/workflows/release.yml`; the decisions behind
it are ADR-010…012 in [decisions.md](decisions.md).

## Versions

- **SemVer**, `vMAJOR.MINOR.PATCH`. `0.x` until the public 1.0 launch; 0.x releases
  are marked as pre-releases on GitHub.
- The version lives in one place: `MARKETING_VERSION` in `project.yml`
  (`make version V=0.2.0`). The build number is the commit count, set at build time.
- [CHANGELOG.md](../CHANGELOG.md) and release notes are generated from PR titles by
  git-cliff (`cliff.toml`) — which is why PR titles must be Conventional Commits.
  Only `feat`, `fix`, `perf`, `security` and `refactor` reach users' eyes.

## Cutting a release

1. **Prepare on a branch** from `development`:
   ```bash
   git switch -c chore/release-0.2.0
   make version V=0.2.0
   make changelog V=0.2.0
   ```
   PR titled `chore(release): v0.2.0` into `development`; squash-merge.
2. **Release PR** from `development` into `main`, titled `chore(release): v0.2.0`.
   It merges with a **merge commit** (the ruleset allows nothing else on `main`).
3. **The Release workflow** builds a universal app, signs, notarizes, packages a DMG
   and a zip, and opens a **draft** GitHub Release with notes and SHA-256 checksums.
4. **Review the draft** and [sign the update](#in-app-updates). Confirm the
   notes and checksums, test the DMG and ZIP and attach the signed appcast.
5. **Publish** the release to create its tag. Verify the public ZIP, then
   publish the signed feed as described below.
6. **Homebrew**: bump the cask once the tap exists.

`make package` runs the build locally in `build/release/`. Pull requests that
touch the pipeline and manual runs are ad-hoc dry runs. Only a push to `main`
can use Apple signing credentials.

## Signing and notarization

Danny ships outside the Mac App Store, signed with a **Developer ID** and
**notarized** by Apple (ADR-010), using a Developer ID certificate and an App Store
Connect API key from the [Apple Developer Program](https://developer.apple.com/programs/).
Without them the pipeline still runs: releases are **ad-hoc signed and not
notarized**, and the release notes say so.

To turn signing on, add these repository secrets (*Settings → Secrets and variables →
Actions*). The workflow picks them up automatically; nothing else changes.

| Secret | What |
|---|---|
| `DEVELOPER_ID_P12_BASE64` | "Developer ID Application" certificate + private key, exported from Keychain Access as .p12, then `base64 -i cert.p12` |
| `DEVELOPER_ID_P12_PASSWORD` | the password chosen when exporting the .p12 |
| `NOTARY_KEY_P8_BASE64` | App Store Connect API key (*Users and Access → Integrations*, role Developer), `base64 -i AuthKey_XXXX.p8` |
| `NOTARY_KEY_ID` | that key's ID |
| `NOTARY_ISSUER_ID` | the issuer ID shown above the keys list |

The download tools use the hardened runtime in both configurations.
`scripts/helper.entitlements` lets yt-dlp load its bundled Python libraries.
The app and Sparkle components are signed inside out. Developer ID builds
also enable the hardened runtime for these components. With the notary key,
the app and DMG are notarized and stapled so they can open offline.

## Bundled tools

`scripts/fetch-dependencies.sh` fills `Resources/bin`, which ships as
`Danny.app/Contents/Resources/bin`:

- **yt-dlp** — the pinned universal release, verified against yt-dlp's published checksums.
- **ffmpeg and ffprobe** — built from the pinned source by `scripts/build-ffmpeg.sh`:
  universal, LGPL only, and only the parts yt-dlp uses (ADR-013). A build takes a
  couple of minutes; CI caches it by the script's hash. Every build, cached or not,
  must pass `scripts/check-ffmpeg.sh`, which runs yt-dlp's ffmpeg commands on
  `Tests/Fixtures/media`. Their license texts and source pointer go in `bin/licenses`, and the release
  workflow attaches the exact source archives to each GitHub Release (LGPL).

Bumping a version is its own PR: change the version and checksum, then `make package`.
When yt-dlp starts asking ffmpeg for something new, add it to `build-ffmpeg.sh` and a
case to `check-ffmpeg.sh` in the same PR.

## Installing an unsigned build

Linked from the notes of every unsigned release.

1. Open the DMG and drag Danny to Applications.
2. Open Danny. macOS says it can't verify the developer — click **Done**.
3. Open **System Settings → Privacy & Security**, scroll to *Security*, and click
   **Open Anyway** next to the Danny message. Confirm with your password or Touch ID.

Only needed once per installed version. (Right-click → Open no longer skips the check
on current macOS.) Terminal alternative:
`xattr -dr com.apple.quarantine /Applications/Danny.app`.

Checksums for the DMG and ZIP are in `SHA256SUMS.txt` on the release:
`shasum -a 256 -c SHA256SUMS.txt`.

## Homebrew

**Phase 1 — our own tap** (can start at the first release):

- A public repo `orpheus-ui/homebrew-tap` with `Casks/danny.rb`; users run
  `brew install --cask orpheus-ui/tap/danny`.
- The cask points at the release zip, pins its SHA-256, and declares
  `depends_on macos: ">= :tahoe"`, `auto_updates true`, and a
  `zap` stanza for `~/Library/Application Support/Danny` and the preferences file.
- After each published release, the Release workflow bumps the cask (version + hash)
  with a token scoped to the tap repo — added once the tap exists.
- Unsigned builds still meet Gatekeeper after a Homebrew install; Homebrew has
  dropped its old `--no-quarantine` escape hatch.

**Phase 2 — the official `homebrew/cask`** (`brew install --cask danny`): needs a
notarized app (Homebrew's official casks must pass Gatekeeper) and a project notable
enough to meet their acceptance criteria (stars/forks/watchers). Once accepted,
Homebrew's autobump updates it and the tap cask is retired.

## In-app updates

The app uses [Sparkle](https://sparkle-project.org/documentation/) and requires
a signed feed and ZIP. The public key is `SUPublicEDKey` in `project.yml`.
Keep the matching private key in the login Keychain under the Sparkle account
`app.danny.desktop.sparkle`. Keep an encrypted backup offline. Losing the
key can require a manual reinstall. The build workflow needs no update key.

For a new distribution, `scripts/fetch-sparkle.sh` installs the pinned tools.
`build/Sparkle/bin/generate_keys --account app.danny.desktop.sparkle` looks
up the public key or creates a pair. Confirm the existing public key with
`-p` before signing. Never replace a deployed key casually.

1. Use the reviewed release commit, a clean working tree and the exact draft
   artifacts. Confirm the workflow ran for that commit. Download the ZIP, DMG
   and `SHA256SUMS.txt` to a new folder. Verify `shasum -a 256 -c SHA256SUMS.txt`
   in that folder. Check the bundle identity, versions, nested signatures and
   provenance of the files. A matching checksum alone cannot establish origin.
2. From the project root, give the script the path to the final ZIP and the
   commit count of the release commit. Use the downloaded draft in a fresh
   directory, and compare the hashes against the main workflow log. For
   example, with the release commit checked out and `DRAFT` set to that directory:
   ```bash
   build=$(git rev-list --count HEAD)
   scripts/sign-update.py sign "$DRAFT/Danny-0.2.0.zip" "$build"
   scripts/sign-update.py verify "$DRAFT/Danny-0.2.0.zip" "$build"
   ```
   Signing verifies the app, signs the exact ZIP, creates `appcast.xml` beside
   it and signs that file. Both commands check the signatures using the public
   key. Verification also checks the download URL, bundle identifier, size and
   version. The build must be higher than the previous feed's build.
3. Attach `appcast.xml` to the draft and publish the release. Check the public
   download URL and verify the downloaded ZIP and appcast again. Only then
   commit the same XML bytes as `appcast.xml` on the dedicated `appcast` branch.
   Its raw URL is `SUFeedURL`. Never edit the XML after signing.
4. Fetch the public feed and verify it again. Try Check for Updates on a prior
   updater-enabled build. The v0.1.0 preview needs a manual upgrade.
