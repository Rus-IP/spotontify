# Morph harness

`PlayerMorph.x` (together with `SGRMorphSpec.m`, `SGRMorphStage.m`, and `SGRMorphAnimator.m`) run
for real against mocks of Spotify's transitions:

- **9.1.78 (`SPTBarOverlayPresentationTransition`, default):** sets the player's frame, its alpha,
  and the bar stand-in from `-setProgress:` the way 9.1.78 does (0x109815464), driven by a display
  link on a spring, and makes the bar's stand-in the way Spotify does (a snapshot view opening, a
  `renderInContext:` image closing).
- **9.1.90+ (`_TtC19MainUI_TabBarUIImpl24CompactOverlayTransition`, `MORPH_MODE=compact`):** tests
  the iOS 26 UIKit animator takeover (`SGRMorphStage` + `SGRMorphAnimator`) via `-animateTransition:`
  and `-startInteractiveTransition:` with matching Swift ivars (`animator`, `overlayView`, `npbView`,
  `npbSnapshotView`, `tabBarView`, `tabBarSnapshotView`, `blockingContentView`, `npbFrame`).

The bar, the player, and the cover are plain views standing in for Spotify's; the morph's inputs
from `NowPlayingBar.x`, `PlayerArtwork.x`, and `Core/SGGlass.m` are stubbed in `main.m`.

## Host unit & state-machine tests (macOS Command Line Tools)

Runs `test_spec.m` and `test_animator.m` against `harness/morph/mock_uikit/` with `-fobjc-arc -Wall -Werror`
and requires no Xcode or Theos installation:

    sh harness/morph/run-host-tests.sh
    # or:
    ./harness/morph/build.sh --host-tests

## iOS Simulator harness (Xcode + Theos)

    THEOS=$HOME/theos ./build.sh
    xcrun simctl install booted build/MorphHarness.app
    xcrun simctl launch booted com.vojta.morphharness          # 9.1.78 mode: opens, closes, repeats

Run the iOS 26 `CompactOverlayTransition` takeover path:

    SIMCTL_CHILD_MORPH_MODE=compact xcrun simctl launch --console-pty booted com.vojta.morphharness

Held at one progress, for a screenshot (the positions are logged as `MORPH` lines):

    SIMCTL_CHILD_MORPH_T=0.3 xcrun simctl launch --console-pty booted com.vojta.morphharness
    SIMCTL_CHILD_MORPH_MODE=compact SIMCTL_CHILD_MORPH_T=0.4 xcrun simctl launch --console-pty booted com.vojta.morphharness
    xcrun simctl io booted screenshot shot.png

A drag on Spotify 9.1.90's transition, down to the bar and held there; it logs how far the morph's sheet is from the
bar's card and ends with PASS or FAIL (`MORPH drag` lines):

    SIMCTL_CHILD_MORPH_DRAG=1 xcrun simctl launch --console-pty booted com.vojta.morphharness

A recording shows the move: `xcrun simctl io booted recordVideo -f run.mp4`, then
`ffmpeg -ss T -t 0.5 -i run.mp4 -vf "fps=24,scale=160:-1,tile=8x1" -frames:v 1 strip.png`.

What it does not cover: Spotify's real player and list, the tab bar's stand-in, the bar's glass on the
closing stand-in (`BarTransition.x`), a finger's own touches, and the field's color (the sheet is black here).
