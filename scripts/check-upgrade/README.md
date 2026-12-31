# Sparkle upgrade smoke test

Run on macOS 26 or later in a logged-in desktop session with Xcode installed.
From the repository root, run `python3 scripts/check-upgrade/smoke.py`.
If the pinned Sparkle ZIP is missing from `build/Sparkle`, run
`scripts/fetch-sparkle.sh` once before testing.

The offline test checks the cached ZIP against the pinned checksum and builds
two ad hoc signed copies of a disposable Cocoa app per case. It uses the release
feed template, a fresh test bundle ID, an ephemeral signing key passed through
pipes, and a server bound to `127.0.0.1`. No Danny installation or signing
identity is required.

| Case | Expected result |
| --- | --- |
| `bad-feed` | Modified XML is rejected before the ZIP request. |
| `wrong-app` | A signed feed for a different bundle ID is rejected before the ZIP request. |
| `bad-archive` | The signed feed is accepted and the ZIP signature fails before extraction. |
| `valid` | A manual check defers installation, verifies build 1 remains in place, then installs and relaunches build 2. |
| `automatic` | A background check downloads without a prompt and defers installation until the simulated work finishes. |

The test removes its temporary directory on exit. macOS may keep installer
caches under the random test identifiers. The fixture simulates a busy interval.
Danny’s queue, the deployed feed and Apple notarization need separate checks.
