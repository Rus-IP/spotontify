# Apple Music-Style Mini-Player ↔ Player Transitions (iOS 26, Spotify 9.1.90+)

Date: 2026-12-01  
Related ADRs:
- [ADR 0003: Render-Server UIViewPropertyAnimator Takeover](file:///Users/rusip/Documents/Claude-projects/spotify-vitrine/docs/adrs/0003-render-server-property-animator-takeover-for-apple-music-player-morph.md)
- [ADR 0004: Preserve iOS 26 Minimized Tab Bar State Across Player Transitions](file:///Users/rusip/Documents/Claude-projects/spotify-vitrine/docs/adrs/0004-preserve-ios26-minimized-tab-bar-across-player-transitions.md)

---

## 1. Intent & Why

Vitrine's Redesigned UI aims to match Apple Music's iOS 26 Liquid Glass look and motion. Today, on Spotify 9.1.90 / 9.2.2, opening, dragging, and closing the full-screen player exhibits severe visual defects documented in upstream issues **#196** (Player Jitters), **#107** (Apple Music transitions), **#168** (Compact mini-player transition), and **#146** (Mini-player touch interaction feedback) — and confirmed frame-by-frame against a 61-frame capture (`music-frames/`, 49 Apple Music frames + 12 Spotify/Vitrine frames at 428 × 926 pt):

- A blank, shrunken opaque blue pill teleports upward (`−39 pt` wide, `−229 pt` Y) before violently jumping down `+254 pt`.
- Two mismatched blue container layers separate mid-flight, exposing sharp 90° outer corners protruding `27–67 pt` below the rounded inner card.
- During interactive drag, a flat semi-transparent blue sheet overlaps still-visible mini-player text/icons, the `v` dismiss chevron is buried behind the artwork, and lower player controls are clipped until a `265 pt` final jump and `~17 pt` teardown snap.
- There is no Liquid Glass → opaque backdrop morph, no background dimming scrim, no touch-down glass plump, and opening from a minimized (compact) mini-player abruptly snaps the tab bar back to expanded.

The goal is to rebuild the iOS 26 + Spotify 9.1.90/9.2.2 mini-player ↔ player transition so its geometry, spring dynamics, Liquid Glass → opaque material crossfade, tab bar stability, background dim, compact inline morph, and touch-down feedback match Apple Music as closely as possible.

---

## 2. Goals, Non-Goals, and Anti-Goals

### Goals
1. **Pixel- and physics-faithful Apple Music open transition** on iOS 26 (`CompactOverlayTransition`): single unified spring (`response ≈ 0.32 s, ζ ≈ 0.88`, zero overshoot), Liquid Glass → opaque player backdrop crossfade (`p = 0.75..0.92`), unscaled (`1.0x`) top-anchored player UI, matched-geometry artwork flight, stationary tab bar behind the sheet, and `37%` black background scrim over a flat (`scale = 1.0`) app view.
2. **Pixel- and physics-faithful Apple Music close transition**: decoupled render-server springs — monotonic size contraction (`response ≈ 0.35 s, ζ ≈ 0.90`) + velocity-inheriting vertical spring (`response ≈ 0.31 s, ζ ≈ 0.76`) producing the signature `+10–15 pt` elastic downward overshoot over the stationary tab bar as clear Liquid Glass before settling into the mini-player pill.
3. **Artifact-free interactive drag** (both upward open drag from mini-player and downward dismiss drag from full-screen player) synchronized directly to `CompactOverlayTransition`'s `UIViewPropertyAnimator.fractionComplete` with zero 1-frame lag, zero double-cards, and smooth spring handoff on release/cancel.
4. **Native compact (minimized) mini-player transitions (#168)**: stop snapping the iOS 26 tab bar back to expanded on player open; morph directly out of and back into the inline compact slot (`SGRNowPlayingCardFrameIn`).
5. **Mini-player touch-down Liquid Glass plump (#146)**: responsive outward expansion (`+6 pt` width / subtle specular rim brighten) on touch-down before tap fires, reverting cleanly on cancel or scroll.
6. **Clean Architecture & Verifiability**: pure domain math/spec core (`SGRMorphSpec`) testable in-memory on host macOS without UIKit/device, strict adherence to Vitrine's layer rule (`scripts/check-layers.sh`), and an updated `harness/morph/` simulator test covering `CompactOverlayTransition`.

### Non-Goals
- **Spotify 9.1.78 (`SPTBarOverlayPresentationTransition`)** and **`< iOS 26` Legacy Glass** remain on their existing paths untouched (regression-safe, no behavior change).
- **Album page pull-to-stretch (`SGRStretchHero`) and bottom empty space (`AlbumSections.x`)** are a separate, independent follow-up project (Project 2).
- **Tab bar Search split button behavior (#163)** is out of scope.
- **Home quick-pick pills blanking mid-transition** (observed in `s-open-3`, Defect 10): check during implementation whether our clean snapshot/container handling resolves it naturally, but do not hack `HomeCards.x` out of scope.

### Anti-Goals (Failure even if technically working)
- Any visible 1-frame separation between glass/sheet, artwork, and player content (no `presentationLayer` chasing).
- Scaling down the full-screen player UI via `sublayerTransform` (causes `v` chevron / artwork collisions and cramped typography).
- Fading a `UIVisualEffectView` or any ancestor of `UIGlassEffect` via `.alpha` (breaks Liquid Glass on iOS 26).
- Leaving a `layer.mask` or `sublayerTransform` attached to `overlayView` after completion (breaks `PlayerHeader.x` glass buttons).
- Breaking Spotify's interactive swipe-to-dismiss/open, cancel-drag reversal, Jam strip, paused `0.84` artwork shrink, animated artwork (`SGRPlayerMotionShowing()`), DJ request sheet bar (`inPresented`/`inSheet`), Reduce Motion, or iPad regular-width transitions.

---

## 3. Constraints & Verified Binary Facts

1. **Spotify `CompactOverlayTransition` (verified in 9.1.90 & 9.2.2 binaries)**:
   - Class: `_TtC19MainUI_TabBarUIImpl24CompactOverlayTransition` (conforms to `UIViewControllerAnimatedTransitioning` and `UIViewControllerInteractiveTransitioning`; ObjC methods: `-transitionDuration:`, `-animateTransition:`, `-startInteractiveTransition:`).
   - Ivars (must be read dynamically via `class_getInstanceVariable` / `ivar_getOffset` — NEVER hardcoded offsets, because `npbFrame` shifts from `+112` in 9.1.90 to `+128` in 9.2.2):
     `direction` (1B), `npbView`, `tabBarView`, `isNPBExpectedVisible`, `transitionDuration` (`double`, `0.3`), `animator` (`UIViewPropertyAnimator *`), `transitionContext`, `pendingTerminalIntent` (1B), `overlayView`, `npbSnapshotView`, `tabBarSnapshotView`, `blockingContentView`, `npbFrame` (`CGRect`).
   - **Instance reuse**: `_TtC19MainUI_TabBarUIImpl35CompactOverlayTransitioningDelegate` caches and reuses `activeTransition` across opens and closes. All associated state and stage objects MUST reset cleanly on every transition start and completion.
   - **Interactive gesture contract**: Spotify's Swift gesture updates `self->animator.fractionComplete` + `[transitionContext updateInteractiveTransition:]`, and on end/cancel sets `animator.reversed`, creates `UICubicTimingParameters`, calls `[animator continueAnimationWithTimingParameters:durationFactor:]`, and invokes `finishInteractiveTransition` / `cancelInteractiveTransition`.
2. **iOS 26 Liquid Glass (`Core/SGGlass.m`, `Redesigned/Kit/SGRGlass.m`)**:
   - Create glass via `SGGlassEffect()` (`+[UIGlassEffect effectWithStyle:0]`), never bare `-init`.
   - Always set `overrideUserInterfaceStyle = UIUserInterfaceStyleDark` on every mod view/glass pane placed in `containerView` (outside Spotify's nav stacks).
   - Never fade a `UIVisualEffectView` via `.alpha`. To morph from Liquid Glass to opaque player backdrop, fade an opaque backdrop view *in front of* the glass view (inside the clipping sheet), and clear `glass.effect = nil` only once the backdrop is fully opaque (and restore `glass.effect = SGGlassEffect()` before the backdrop fades back out on close).
3. **Vitrine Layer & Runtime Rules (`AGENTS.md`, `scripts/check-layers.sh`)**:
   - Imports run strictly one way: `Core <- Settings <- Shared <- Native | Redesigned <- App`.
   - Every `%ctor` in `Redesigned/` starts with `if (!SGRedesignedUI()) return;`.
   - Never observe cross-thread notifications on `mainQueue`; never set `.hidden` on views inside Spotify's `OverflowStackView` / Encore stacks; any `CADisplayLink` (if ever needed as a fallback) must set `CAFrameRateRangeMake(80, 120, 120)`.
   - All new `.h`/`.m`/`.x` files under `tweak/Sources/` are auto-discovered by `tweak/Makefile`.

---

## 4. Approaches Considered

| Approach | Summary | Tradeoffs | Verdict |
|---|---|---|---|
| **A. Render-server `UIViewPropertyAnimator` Takeover + Decoupled Dual-Spring Close** | Intercept `CompactOverlayTransition`'s `animator`. Drive tap-open with a single render-server spring `UIViewPropertyAnimator`, scrub interactive drags synchronously via `fractionComplete`, and drive close (tap or swipe release) with two concurrent render-server spring animators (size `ζ=0.90` + Y-position `ζ=0.76` with velocity inheritance), gating `completeTransition:` until both settle. | **Pros:** True 120 Hz render-server execution (immune to cold-open main-thread stalls), zero 1-frame `presentationLayer` lag, exact completion teardown.<br>**Cons:** Must carefully respect Spotify's Swift calls into `self->animator` (`fractionComplete`, `reversed`, `continueAnimationWithTimingParameters:`) and `activeTransition` reuse. | **Selected** (see ADR 0003) |
| **B. Analytical 120 Hz `CADisplayLink` Spring Engine** | Neutralize Spotify's visual views during transition, read `animator.fractionComplete` during drag, and run a custom damped-harmonic-oscillator spring solver on a 120 Hz `CADisplayLink` for open/close. | **Pros:** Unrestricted mathematical control over arbitrary curves; minimal touch on `UIViewPropertyAnimator`.<br>**Cons:** Runs on main thread — cold player layout stalls freeze the morph mid-flight; still must synchronize `completeTransition:` with Spotify's `0.3 s` animator. | Not selected |
| **C. Patch Existing `presentationLayer`-Chasing `PlayerMorph.x`** | Keep `SGRMorphFollower` reading `overlay.layer.presentationLayer`, remove `sublayerTransform`, add scrim & glass. | **Pros:** Smallest diff.<br>**Cons:** Structurally guaranteed 1+ frame lag behind render-server animations; cannot eliminate jitter or double-card separation. | Rejected |

---

## 5. Clean Architecture & Module Layout

All new code lives inside the `Redesigned` layer (complying with `scripts/check-layers.sh`) with strict inward dependencies:

```
tweak/Sources/Redesigned/
├── Player/
│   ├── Morph/
│   │   ├── SGRMorphSpec.h / .m          [DOMAIN — pure math & spec, ZERO UIKit/Logos/Spotify imports]
│   │   ├── SGRMorphStage.h / .m         [ADAPTER (UIKit) — visual hierarchy, glass/scrim/cover/player hosting]
│   │   └── SGRMorphAnimator.h / .m      [ADAPTER (UIKit/CA) — UIViewPropertyAnimator subclass + dual-spring close coordinator]
│   └── PlayerMorph.x                    [ADAPTER (Logos) — thin hooks on CompactOverlayTransition & legacy 9.1.78 path]
├── Navbar/
│   └── TabBarMinimize.x                 [ADAPTER (Logos) — stop resetting sg_minimized on iOS 26 player transition]
└── NowPlayingBar/
    ├── BarTouchFeedback.x               [ADAPTER (Logos) — iOS 26 touch-down Liquid Glass plump (#146)]
    └── BarTransition.x                  [ADAPTER (Logos) — verify stand-in handling doesn't fight SGRMorphStage]
```

### Dependency Rules
- **`SGRMorphSpec`** imports only `<CoreGraphics/CoreGraphics.h>` and `<Foundation/Foundation.h>` (no `UIKit`, no `QuartzCore`, no `Core/SGCore.h`, no Spotify classes). It defines pure value types (`SGRMorphEndpoints`, `SGRMorphFrameState`, `SGRMorphSpringParams`, `SGRMorphPhaseCurves`) and deterministic evaluation functions, allowing 100% in-memory host macOS unit tests (`harness/morph/test_spec.m`).
- **`SGRMorphStage`** depends inward on `SGRMorphSpec` + UIKit + `Core/SGGlass.h` + `Redesigned/Player/Player.h` + `Redesigned/NowPlayingBar/NowPlayingBar.h`. It knows nothing about Spotify's `CompactOverlayTransition` ivars or Logos hooks.
- **`SGRMorphAnimator`** depends inward on `SGRMorphSpec` and `SGRMorphStage`. It encapsulates the `UIViewPropertyAnimator` subclass/coordinator that accepts Spotify's `fractionComplete`, `reversed`, and `continueAnimationWithTimingParameters:durationFactor:` calls and translates them into Apple Music open/close/cancel spring physics.
- **`PlayerMorph.x`** is a thin Logos wiring layer: on iOS 26 + `CompactOverlayTransition` (compact horizontal size class, Reduce Motion off, valid card frame), it reads Spotify's ivars via `class_getInstanceVariable`, wires `SGRMorphStage` + `SGRMorphAnimator`, and delegates. On Spotify 9.1.78 (`SPTBarOverlayPresentationTransition`) or `< iOS 26` Legacy Glass, the existing implementation runs unchanged.

---

## 6. Empirical Behavioral Specification (Target Parity with Apple Music)

All values below are derived directly from the 49-frame Apple Music iOS 26 capture (`428 × 926 pt` reference, normalized so they scale proportionally to any iPhone screen size via live `SGRNowPlayingCardFrameIn` and `container.bounds`).

### 6.1 Rest & Touch-Down Plump (`BarTouchFeedback.x`, #146)
- **Trigger**: Touch begins inside `SGRNowPlayingCardFrameIn(window, NULL)` on iOS 26 (excluding interactive sub-controls such as the Play/Pause, Connect, or Add buttons — only touches on the card body that would open the player). Use the proven non-competing `UIWindow -sendEvent:` observation pattern (as in `LegacyNowPlayingTouch.x`) so Spotify's `tapGesturer`, `longPressGesturer`, and horizontal track-swipe pan are never blocked or delayed.
- **Visual**: On touch-down, animate the card's glass pane & bar container smoothly (`response ≈ 0.18 s, ζ ≈ 0.85`) to an outward horizontal plump of **`+6 pt` total width** (i.e. `scaleX ≈ (w + 6) / w`, `scaleY ≈ 1.012`, matching `388 → 394.3 pt` and `48 → 48.3 pt`) plus a subtle specular rim highlight boost (overlay hairline border alpha `0 → 0.18` inside `sg_cardGlass.contentView`).
- **Release / Cancel**: On touch-up, cancel, or drag leaving the card, spring smoothly back to identity (`scale = 1.0`, rim `0`) — or hand off cleanly into the open morph without a visible jump if the tap launches the player. Respect Reduce Motion (skip scale, keep subtle highlight only or skip entirely).

### 6.2 Unified Visual Stage (`SGRMorphStage`)
In `containerView` (all mod views set `overrideUserInterfaceStyle = UIUserInterfaceStyleDark` and `userInteractionEnabled = NO` during non-interactive flight):
1. **Tab Bar**: Drop `tabBarSnapshotView` (`hidden = YES`, `alpha = 0`, `SGRTabBarStandInDropped`). Leave the real iOS 26 `UITabBar` **100% stationary (`dy = 0`)** behind `containerView` (or behind the scrim/sheet).
2. **Background Dimming Scrim**: Full-container black `UIView` behind the morphing sheet, animating `alpha` monotonically **`0.00 ↔ 0.37`** (`gain: 1.00 ↔ 0.63`). Underlying app view stays completely flat (`scale = 1.00`, `dy = 0`, no corner rounding).
3. **Single Unified Morphing Sheet (`sheetView`)**:
   - Clips to bounds with `cornerCurve = kCACornerCurveContinuous`.
   - Frame interpolates from `cardRect` (live `SGRNowPlayingCardFrameIn`, whether expanded above tab bar OR compact inline between tab circles) to `container.bounds`.
   - Corner radius interpolates continuously from `cardRadius` (`MIN(24, cardRect.height / 2)`) to `screenRadius` (`_displayCornerRadius`, fallback `54 pt`), dropping to `0` on settled completion teardown.
   - **Material stack inside `sheetView`** (bottom to top):
     1. **`glassView`**: Live `UIVisualEffectView` with `SGGlassEffect()` (dark appearance), filling `sheetView.bounds`, shaped to match `sheetView`'s corners. **Never faded by `alpha`.** Remains active through the translucent phase (`p = 0 → 0.92`), with a subtle continuous inner specular border rim (`alpha` fading out as the opaque backdrop takes over), and switches `effect = nil` once opaque backdrop reaches `1.0`.
     2. **`backdropFillView`**: Opaque view filled with `SGRPlayerField().fieldColor`, falling back on a cold first open to a fast darkened average color sampled from `SGRNowPlayingArtwork` (or `UIColor.blackColor` if unavailable). Acts as the clean opaque bridge between Liquid Glass and `overlayView`'s `SGRArtworkField` (Fluid/Animated/Visualizer) without coupling `SGRMorphStage` to `PlayerField.x`.
     3. **`playerHost` (`overlayView`)**: Full-screen player at **unscaled `1.0x`** (NO `sublayerTransform`!), top-anchored to `sheetView`'s top edge (`y = 0` inside `sheetView`, aligned to `container.bounds` width so nothing squashes or collides). Its own `layer.backgroundColor` is lifted while inside the morph (restored on teardown).
     4. **`barContentView`**: Extracted/cropped from `npbSnapshotView` to the exact `cardRect` region (stripping empty side margins in compact mode and separating any Jam strip!), **pinned to the top row of `sheetView`** (riding smoothly with `sheetView.origin.y`). To avoid double-glass over `glassView`, render/mask or fade cleanly so the pill's text/controls glide cleanly on top of the single live `glassView` without a duplicate card border.
     5. **`coverView`**: Flown artwork `UIImageView` (`contentMode = ScaleAspectFill`, `clipsToBounds = YES`, `cornerCurve = kCACornerCurveContinuous`) **clipped inside `sheetView`**, sitting above `playerHost` (layer #5) so it renders cleanly over `overlayView`'s opaque `SGRArtworkField`. Because `playerHost` fades in only once `coverView` has cleared `HeaderElementsUnit` (`p ≥ 0.80`, `coverView.top > 111 pt`) on open, and fades out immediately at collapse start (`t = 0.00..0.09 s`) on close, `coverView` NEVER visually buries or collides with the `v` dismiss chevron — without needing to hoist or couple to `HeaderElementsUnit`.
        - Interpolates rect from `barArtworkRect` (in sheet coordinates) to `playerCoverRect` (read via `SGRPlayerCoverFrameIn(overlayView)` after a one-time cold-open `[overlayView layoutIfNeeded]` if null, falling back to `SGRMorphSpec`'s deterministic `container.bounds` artwork rect + last-measured cache so even the very first cold open flies cleanly; automatically incorporates paused `0.84` shrink).
        - Corner radius interpolates from `barArtworkRadius` (live artwork `layer.cornerRadius`, circular `w/2` for Vitrine's round mini artwork) to `SGRRadiusArtwork * SGRPlayerCoverScale()`.
        - Real player cover & shadow hidden via `SGRPlayerSetCoverHidden(YES)` from frame 0 until teardown.
        - When `SGRPlayerMotionShowing()` (animated artwork active), `coverView.alpha` fades `1 → 0` across `p = 0.60 → 1.00` on open (and reverses on close).
4. **Jam Strip**: If `SGRNowPlayingStripHeight() > 0`, the 44 pt Jam strip sits outside `cardRect` and fades out/in independently over spatial `p = 0.00 → 0.25` (never stretched into the player sheet).

### 6.3 Open Transition Dynamics (Tap Open) & Spatial-to-Time Mapping
- **Spring**: Single unified `UISpringTimingParameters` matching Apple Music's measured **`response = 0.32 s`, `dampingFraction = 0.88`** (zero overshoot; mass `1.0`, stiffness `≈ 385.5`, damping `≈ 34.55`).
- **Unified Scalar Progress `p`**: `sheetRect`, `cornerRadius`, `coverRect`, `coverRadius`, and `scrimAlpha` (`0 → 0.37`) all animate under this single spring.
- **Spatial `p` → Wall-Clock `t / T_settle` Conversion (Critical UIKit Constraint)**:
  - Because UIKit's `UIView.animateKeyframes` relative times operate on **wall-clock `t / T_settle`** (`T_settle ≈ 0.85 s` for this spring) rather than spatial displacement `p`, `SGRMorphSpec` analytically solves the damped harmonic oscillator `p(t)` to convert every spatial phase threshold into exact normalized `t / T_settle` keyframe windows:
    - `barContentView.alpha`: `1 → 0` over spatial `p = 0.06..0.75` (`t ≈ 0.025..0.138 s`)
    - `backdropFillView.alpha`: `0 → 1` over spatial `p = 0.75..0.92` (`t ≈ 0.138..0.215 s`)
    - `playerHost.alpha`: `0 → 1` over spatial `p = 0.80..0.98` (`t ≈ 0.155..0.285 s`, strictly after `backdropFillView` starts and after `coverView` clears `HeaderElementsUnit` at `y ≈ 108 pt`)
- **Visual-Settle Completion Cutoff**: UIKit's spring `addCompletion:` does not fire until epsilon tail (`~0.85 s`), which would block touches on player controls for ~500 ms after visual rest. `SGRMorphSpec` computes the exact `< 0.5 pt` visual-settle cutoff (**`~0.36 s`** for open). At the cutoff (or earlier if `addCompletion:` fires, or immediately if interrupted by a new transition), `SGRMorphAnimator` cleanly stops the animator, restores `overlayView` directly into `containerView` at `container.bounds` (`alpha = 1`, `backgroundColor` restored, no `layer.mask`, no `sublayerTransform`, `SGRPlayerSetCoverHidden(NO)`), removes `sheetView` and `scrimView`, and calls `[transitionContext completeTransition:YES]`.

### 6.4 Close Transition Dynamics (Tap Dismiss & Swipe-Down Release)
- **Phase 1 — Interactive Swipe-Down Drag** (matching `am-close 1..5`):
  - Driven by a **linear** `UIViewPropertyAnimator` scrubbed 1:1 by Spotify's `animator.fractionComplete`:
    - `sheetView` stays **full screen width**, translating straight down by `Δy = fractionComplete * cardRect.origin.y` (1:1 with Spotify's `npbFrame.minY` drag denominator, clamped at `cardRect.origin.y`).
    - Top corners ease from `screenRadius → 44 pt` over `fractionComplete = 0.00..0.30`.
    - `coverView` stays locked at full `playerCoverRect` riding down with `sheetView`; `playerHost` stays `1.0x`, `alpha = 1`.
    - `scrim.alpha` softens from `0.37 → 0.25` over `fractionComplete = 0.00..0.50`.
  - **Velocity tracking**: Because Spotify passes `UICubicTimingParameters` (no velocity) to `continueAnimationWithTimingParameters:`, `SGRMorphAnimator` tracks smoothed vertical drag velocity `v_pt_s = Δ(fractionComplete * cardRect.origin.y) / Δt` across consecutive `setFractionComplete:` updates.
  - **Cancelled Swipe-Down (`reversed == YES`)**: Does NOT launch dual-spring collapse. Runs a single critically-damped return spring (`response = 0.28 s, ζ = 0.90`, visual-settle cutoff `~0.32 s`) snapping `sheetView` back to `y = 0`, `screenRadius`, `scrim = 0.37`, then tears down cleanly and calls `[transitionContext completeTransition:NO]`.
- **Phase 2 — Tap Dismiss & Swipe-Down Release (Decoupled Dual Springs)**:
  - Re-read live `SGRNowPlayingCardFrameIn` at release/dismiss start (handles any tab-bar state change while player was open, per ADR 0004).
  - Run **two concurrent render-server `UIViewPropertyAnimator`s** (both tracked by `SGRMorphAnimator`):
    1. **Size / Shape / Material Animator**: `response = 0.35 s, dampingFraction = 0.90` (monotonic contraction, zero size bounce; stiffness `≈ 322.3`, damping `≈ 32.3`). Animates `sheetView.bounds.size`, `cornerRadius` (`current → cardRadius`), `coverView.bounds.size` & `coverRadius`, and canonical wall-clock phase windows (normalized to UIKit's `T_settle` by `SGRMorphSpec`):
       - `scrim.alpha`: `current → 0` over `t = 0.00..0.16 s` (clear before landing/overshoot)
       - `playerHost.alpha`: `1 → 0` over `t = 0.00..0.09 s` (clears immediately so header never collides with shrinking cover)
       - `glassView.effect = SGGlassEffect()` restored immediately at phase start; `backdropFillView.alpha`: `1 → 0` over `t = 0.08..0.18 s`
       - `barContentView.alpha`: `0 → 1` over `t = 0.10..0.22 s`
    2. **Vertical Position Animator** (`sheetView.center.y` and `coverView.center.y`):
       - **Swipe-down release (`v_pt_s > 0`)**: `response = 0.31 s, dampingFraction = 0.78` with normalized `initialVelocity` derived from tracked `v_pt_s` and clamped in `SGRMorphSpec` so peak downward overshoot of `sheetView.origin.y` is strictly bounded to **`+8..15 pt`** on an expanded bar and **`+4..8 pt`** on a compact inline bar (never clipping off the bottom screen bezel).
       - **Tap dismiss (`v_pt_s == 0`)**: `response = 0.32 s, dampingFraction = 0.84`, `initialVelocity = 0` — gives a subtle, natural `~3–5 pt` soft cushion without excessive bounce into the home indicator.
  - **Completion Gate & Visual-Settle Cutoff**: `SGRMorphAnimator` tracks completion of BOTH animators with an analytical `< 0.5 pt` visual-settle cutoff (**`~0.48 s`** post-release, matching Apple Music's `~400–480 ms` landing + rebound, never cut off at Spotify's `0.30 s` and never freezing touches for UIKit's `~1.05 s` tail). If interrupted by a rapid re-open, both animators stop immediately and tear down cleanly before the new transition begins.

### 6.5 Interactive Upward Drag (Open from Mini-Player)
- **Linear Scrub Phase**: While Spotify scrubs `animator.fractionComplete` upward from the mini-player, `SGRMorphAnimator` runs a **linear** `UIViewPropertyAnimator` so `fractionComplete == p` (1:1 finger tracking with zero spring jump!). All spatial curves (`sheetRect`, `cornerRadius`, `coverRect`, `scrim` `0 → 0.37`, `barContent` `0.06..0.75`, `backdropFill` `0.75..0.92`, `playerHost` `0.80..0.98`) scrub directly in `p` — NEVER semi-transparent blue over live mini-player text, NEVER buried `v` chevron.
- **Release Handoff**:
  - **Finish open (`!reversed`)**: hand off from current `p` onto the open spring (`response = 0.32 s, ζ = 0.88`, cutoff `~0.36 s`) with remaining phase windows remapped from current `p` to `1.0`.
  - **Cancel back to mini-player (`reversed`)**: hand off onto a crisp return spring (`response = 0.28 s, ζ = 0.90`, cutoff `~0.32 s`) back to `cardRect` and tear down cleanly, restoring the live mini-player with `[transitionContext completeTransition:NO]`.

### 6.6 Compact (Minimized) Mini-Player Integration (`TabBarMinimize.x`)
- Remove the `SGRSetTabBarMinimized(NO, NO)` call on iOS 26 inside `TabBarMinimize.x`'s `SGPlayerTransitionNotification` observer (ADR 0004).
- When `SGRTabBarMinimized()` is `YES`:
  - `SGRNowPlayingCardFrameIn(container, &radius)` returns the inline slot rect between the leading and trailing circular glass tab bars.
  - `SGRMorphStage` opens directly from that inline slot and closes straight back into it, sweeping over the stationary circular tab buttons in clear Liquid Glass.
  - Ensure `npbSnapshotView` is cropped to `cardRect` (since `NowPlayingBarContainerViewController.view` spans full screen width) so the mini-player content aligns 1-to-1 inside the compact sheet.

---

## 7. Verification Plan

1. **Host Unit Tests (`harness/morph/test_spec.m`)**: Compile and run directly on macOS against `SGRMorphSpec.m` verifying:
   - Open geometry endpoints (`p=0` matches expanded or compact `cardRect`; `p=1` matches `containerBounds`, `r=0` settled) and deterministic cold-open fallback `playerCoverRect`.
   - Phase monotonicity & exact thresholds (`glass → opaque` `p = 0.75..0.92`, `barContent` `p = 0.06..0.75`, `playerContent` `p = 0.80..0.98`, `scrim` `0..0.37`) plus analytical spatial `p → t / T_settle` conversion and visual-settle cutoffs (`~0.36 s` open / `~0.48 s` close).
   - Close decoupled spring parameter derivation (`stiffness`, `damping`, swipe velocity clamping, `+8..15 pt` expanded / `+4..8 pt` compact overshoot bounds, tap-dismiss `ζ = 0.84`, canonical close fade windows).
   - Jam strip exclusion, paused artwork `0.84` scaling, and animated artwork fade.
2. **Layer Boundary Check**: Run `scripts/check-layers.sh tweak/Sources` (and `arch_tools.py check-module-boundaries` if applicable) on every task.
3. **Interactive Simulator Harness (`harness/morph/`)**: Extend the mock harness to simulate `CompactOverlayTransition`'s `UIViewPropertyAnimator` (tap open, tap close, interactive scrub + cancel, swipe-down release with velocity, compact inline slot) so geometry and teardown invariants are verified before device build.
4. **CI Build & On-Device Verification**: Build unsigned IPA via GitHub Actions (`vitrine-ci-build`) for Spotify 9.1.90 / 9.2.2 and verify visually on the user's iPhone (iOS 26 Liquid Glass) across: tap open/close (expanded & compact), interactive drag open/close + mid-drag cancel, Jam bar, paused track, animated artwork, and mini-player touch-down plump.

---

## 8. What Is Left to the Builder

- **Exact `overlayView` hosting strategy**: Whether `overlayView` is temporarily reparented into `sheetView` (restored to `containerView` on teardown) OR remains a direct child of `containerView` clipped by a synchronized mask/container — choose whichever guarantees zero `CompactOverlayTransition` assertions and zero 1-frame clipping lag on iOS 26 (note: reparenting inside `sheetView` eliminates `CALayer.mask` completely so `clipsToBounds` + `cornerRadius` animates on the render server in one transaction, provided `overlayView` is cleanly returned to `containerView` before `completeTransition:`).
- **Exact `UIViewPropertyAnimator` interception mechanics**: Subclassing `UIViewPropertyAnimator` vs proxying/wrapping `self->animator` so Spotify's Swift calls to `fractionComplete`, `reversed`, `stopAnimation:`, `finishAnimationAtPosition:`, and `continueAnimationWithTimingParameters:durationFactor:` all work without crashing or double-completing `transitionContext`.
- **Exact `UIVisualEffectView` corner-radius animation on iOS 26**: Verify whether `cornerConfiguration` or `layer.cornerRadius` + `sheetView.clipsToBounds = YES` animates smoothly on iOS 26 `UIGlassEffect` inside a `UIViewPropertyAnimator` without corner clipping artifacts.
- **Exact `npbSnapshotView` glass-deduplication**: Whether to render the mini-player's content subviews (or clip/tint `npbSnapshotView` inside `sheetView`) so `barContentView` doesn't stack a second visible card border over `glassView`.
- **Investigating Defect 10** (Home quick-pick pills blanking on `s-open-3`): Check whether stopping `CompactOverlayTransition`'s `blockingContentView` / `snapshotViewAfterScreenUpdates` side-effects resolves it automatically.
