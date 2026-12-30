# M1 — Match the design

| Task | Status | PR or issue |
|---|---|---|
| Bring Figma colors, gradients, radii and type into `D` | done | [#8](https://github.com/orpheus-ui/danny/pull/8) |
| Draw the progress bar with Metal dots and a passing light | done | [#9](https://github.com/orpheus-ui/danny/pull/9) |
| Match the card thumbnail, scrim, title, metadata and actions to Figma | done | [#69](https://github.com/orpheus-ui/danny/pull/69) |
| Match the title bar and bottom bar to Figma | done | [#11](https://github.com/orpheus-ui/danny/pull/11), [#13](https://github.com/orpheus-ui/danny/pull/13) |
| Use one field for scoped search and adding links | done | [#12](https://github.com/orpheus-ui/danny/pull/12) |
| Render Queued, Fetching, Merging, Paused, Failed and the empty list | done | [#69](https://github.com/orpheus-ui/danny/pull/69) |
| Check the clipboard on activation instead of polling | done | [#36](https://github.com/orpheus-ui/danny/pull/36) |
| Cache the list and redraw only the card that changed | done | [#60](https://github.com/orpheus-ui/danny/pull/60) |
| Update progress once a second and cap easing at 30 fps | done | [#63](https://github.com/orpheus-ui/danny/pull/63) |
| Snapshot all nine card states | open | [#81](https://github.com/orpheus-ui/danny/issues/81) |
| Stop countdown and fill animations in hidden or covered windows | open | [#82](https://github.com/orpheus-ui/danny/issues/82) |
| Show Merging during real stream merges | open | [#83](https://github.com/orpheus-ui/danny/issues/83) |
| Reduce idle wakeups with finished cards | open | [#84](https://github.com/orpheus-ui/danny/issues/84) |
| Identify the source of temporary graphics memory use | open | [#85](https://github.com/orpheus-ui/danny/issues/85) |
| Reduce CPU use while easing progress | open | [#86](https://github.com/orpheus-ui/danny/issues/86) |

The Figma spec covers the main window `519:189` (640×487), cards under `519:190`,
title bar `519:290` and bottom bar `519:283`. Run a debug build with `-sample-queue`
to see one card per state. Each UI task compares the build with its
frame before the PR opens, and the PR shows before/after screenshots.

## Design

The tokens in `D` come from Figma variables and styles. Values without a Figma
variable take their name from their role, such as `D.cardScrim`. The bars use
the bundled Space Grotesk title font (SIL Open Font License) and gradient
backgrounds. The card states share the glass, purple accent, halftone and bold
white labels of the original design.

A `[[stitchable]]` Metal shader draws the fill and the halftone dots around the
capsule's curve. Core Animation moves a light across all bars on a shared
seven-second clock. The light stops when the window is hidden or Reduce Motion
is on. The fill eases toward each new progress value.

## Remaining work

- **Snapshots.** Render every `ItemStatus` at a fixed size and scale. Freeze
  progress and countdowns, and cover long titles, missing thumbnails and
  unknown sizes. Compare the reference images with Figma and run the image
  comparisons in CI. Record the choice of a test-only library or
  `ImageRenderer` with a small image comparer in an ADR.
- **Live downloads.** The card can render `.processing` in previews. The engine
  still needs to signal a real merge so the manager enters that state only
  when streams are combined. Test success, failure and cancellation.
- **Visibility.** Pause `QualityChips` and `EasedFill` while hidden or covered.
  Keep the automatic choice deadline in `DownloadManager` and show current
  values when the window returns.
- **Performance.** Measure a settled Release build both visible and hidden.
  Compare an empty queue with six finished cards at idle, then profile Danny
  separately from its child processes with one and three downloads. Trace the
  roughly 110 MB of temporary graphics memory and check that memory returns to
  baseline after each queue.

## Done when

- Every card state has a snapshot test, and each matches its Figma frame
  (including the frames added for states the design didn't have).
- Real merges show Merging and single-stream downloads skip it.
- Danny uses about 0% CPU and wakes less than once a second at idle, including
  with finished cards. Active downloads stay in the low single digits for CPU
  use ([engineering.md](../engineering.md), ADR-008).

## Open

- The [title-bar chevron](https://github.com/orpheus-ui/danny/issues/141) remains
  on hold until its function is defined.
