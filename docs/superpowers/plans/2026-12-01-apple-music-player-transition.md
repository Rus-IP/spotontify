# Apple Music Mini-Player ↔ Player Transitions Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (batched) to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Rebuild iOS 26 + Spotify 9.1.90/9.2.2 mini-player ↔ full-screen player transitions (expanded & compact) plus mini-player touch-down Liquid Glass plump to match Apple Music's empirical geometry, springs, Liquid Glass → opaque backdrop crossfade, stationary tab bar, and 37% dimming scrim.

**Architecture:** Clean Architecture split inside `tweak/Sources/Redesigned/`: a pure framework-free domain core (`SGRMorphSpec`) encapsulating empirical Apple Music math/springs/phase-to-time inversion, a UIKit stage (`SGRMorphStage`) owning the single unified glass-to-opaque clipping sheet, a `UIViewPropertyAnimator` subclass (`SGRMorphAnimator`) taking over `CompactOverlayTransition`'s `animator` ivar (with `stopAnimation:NO` → `finishAnimationAtPosition:` handoff to preserve Spotify's native cleanup), and thin Logos adapters (`PlayerMorph.x`, `TabBarMinimize.x`, `BarTouchFeedback.x`).

**Tech Stack:** Objective-C (ARC), Logos (Theos), UIKit (`UIViewPropertyAnimator`, `UISpringTimingParameters`, `UIGlassEffect`), CoreGraphics, host macOS `clang` unit tests (`-framework Foundation -framework CoreGraphics`).

**Spec:** [2026-12-01-apple-music-player-transition-design.md](file:///Users/rusip/Documents/Claude-projects/spotify-vitrine/docs/superpowers/specs/2026-12-01-apple-music-player-transition-design.md)  
**ADRs:** [ADR 0003](file:///Users/rusip/Documents/Claude-projects/spotify-vitrine/docs/adrs/0003-render-server-property-animator-takeover-for-apple-music-player-morph.md), [ADR 0004](file:///Users/rusip/Documents/Claude-projects/spotify-vitrine/docs/adrs/0004-preserve-ios26-minimized-tab-bar-across-player-transitions.md)

## Global Constraints

- Layer imports strictly one-way (`Core <- Settings <- Shared <- Native | Redesigned <- App`); `./scripts/check-layers.sh tweak/Sources` must pass after every task.
- `SGRMorphSpec.h/.m` must have ZERO imports of `UIKit`, `QuartzCore`, `Core/SGCore.h`, or Spotify classes (only `<Foundation/Foundation.h>`, `<CoreGraphics/CoreGraphics.h>`, `<math.h>`).
- Spotify 9.1.78 (`SPTBarOverlayPresentationTransition`) and `< iOS 26` Legacy Glass (`SGUseLegacyGlass()` / `SGBelowiOS26()`) must remain untouched and regression-safe.
- Every `%ctor` in `Redesigned/` starts with `if (!SGRedesignedUI()) return;` (and `BarTouchFeedback.x` additionally gates `if (SGBelowiOS26()) return;`).
- Every mod view / glass pane added to `containerView` sets `overrideUserInterfaceStyle = UIUserInterfaceStyleDark`.
- Never fade a `UIVisualEffectView` (`UIGlassEffect`) or its ancestor via `.alpha`; fade `backdropFillView` over `glassView` and toggle `glassView.effect` (`SGGlassEffect()` vs `nil`).
- Never hardcode Spotify Swift ivar offsets; always resolve via `class_getInstanceVariable` + `ivar_getOffset` with bounds check against `class_getInstanceSize`.
- Use ARC-safe strong pointer store (`__strong id *slot = ...; *slot = newValue;`) when swapping `CompactOverlayTransition`'s `animator` ivar (`objc_retain`/`objc_release` verified in 9.2.2 binary).
- Empirical Apple Music parameters (verbatim from spec):
  - Open spring: `response = 0.32`, `dampingFraction = 0.88`, `visualSettleCutoff = 0.36 s`
  - Cancel spring: `response = 0.28`, `dampingFraction = 0.90`, `visualSettleCutoff = 0.32 s`
  - Close size spring: `response = 0.35`, `dampingFraction = 0.90`, `visualSettleCutoff = 0.48 s`
  - Close Y-position spring (swipe release): `response = 0.31`, `dampingFraction = 0.78`, overshoot strictly bounded to `+8..15 pt` expanded / `+4..8 pt` compact
  - Close Y-position spring (tap dismiss, `v0 = 0`): `response = 0.32`, `dampingFraction = 0.84`
  - Open spatial `p` windows: `barContent 0.06..0.75`, `backdropFill 0.75..0.92`, `playerHost 0.80..0.98`, `jamStrip 0.00..0.25`, `animatedArtworkCover 0.60..1.00`, `scrim 0.00..0.37`
  - Close wall-clock windows: `scrim 0.00..0.16 s`, `playerHost 0.00..0.09 s`, `backdropFill 0.08..0.18 s`, `barContent 0.10..0.22 s`
  - Touch-down plump: `+6 pt` horizontal expansion (`scaleX = (w + 6) / w`, `scaleY = 1.012`), specular rim alpha `0 → 0.18`, spring `response = 0.18, ζ = 0.85`
- Never leave `layer.mask` or `sublayerTransform` on `overlayView` after teardown; always call `SGRPlayerSetCoverHidden(NO)` and restore `overlayView` to `containerView` before triggering Spotify's completion block.
- Never observe cross-thread notifications on `NSOperationQueue.mainQueue` (`queue:nil` + `dispatch_async` to main).

## Review Focus

1. **Zero/degenerate geometry or extreme drag velocities**: `cardRect.size.width == 0`, `remainingDistancePt <= 1`, or `dragVelocityPtPerSec = 50000` (or negative velocity on upward flick during close) must never produce `NaN`/`Inf` stiffness, `initialVelocity`, or overshoot past `+15 pt` (expanded) / `+8 pt` (compact). Pinned in Task 1 `test_spec.m`.
2. **Spatial-to-wall-clock inversion at extreme `uikitSettleDuration` and mid-drag release**: `SGRMorphWindowToRelativeTime` and `SGRMorphRemainingOpenWindow` when `fromP = 0.85` (past `barContent` end and mid-`backdropFill`) or `uikitSettleDuration <= 0` must always emit valid `[start, duration]` clamped inside `[0, 1]` with `start + duration <= 1`. Pinned in Task 1 `test_spec.m`.
3. **Double-completion & `activeTransition` reuse**: Calling `stopAnimation:`, cutoff timer firing after `addCompletion:`, or starting a rapid re-open on the reused `CompactOverlayTransition` instance must tear down `SGRMorphStage` and invoke Spotify's original animator completion (`finishAnimationAtPosition:`) **at most once**. Pinned in Task 2 `test_animator.m`.
4. **Compact inline crop & Jam strip isolation**: When `NowPlayingBarContainerViewController.view` spans full screen width while `cardRect` is narrowed to the compact inline slot (or accompanied by a 44 pt Jam strip), `SGRMorphStage` must align `barContentView` to `cardRect` without empty side margins and never stretch the Jam strip. Pinned in Task 2 `test_animator.m` & Task 3.
5. **Touch plump button exclusion & transition handoff**: Tapping Play/Pause, Connect, or Add inside the mini-player must NOT trigger card plump, and starting a player open transition must reset plump cleanly without fighting `SGRNowPlayingCardFrameIn` (so `cardRect` is measured at un-plumped rest or consistently restored). Pinned in Task 3.

---

### Task 1: Pure Domain & Physics Core (`SGRMorphSpec`) + Host TDD Suite

**Files:**
- Create: `tweak/Sources/Redesigned/Player/Morph/SGRMorphSpec.h`
- Create: `tweak/Sources/Redesigned/Player/Morph/SGRMorphSpec.m`
- Create: `harness/morph/test_spec.m`

**Interfaces:**
- Consumes: `<Foundation/Foundation.h>`, `<CoreGraphics/CoreGraphics.h>`, `<math.h>` only (zero UIKit/QuartzCore/Spotify imports).
- Produces (declared in `tweak/Sources/Redesigned/Player/Morph/SGRMorphSpec.h`):
  - `typedef struct { CGFloat response; CGFloat dampingFraction; CGFloat stiffness; CGFloat damping; CGFloat initialVelocity; CGFloat visualSettleDuration; } SGRMorphSpringParams;`
  - `typedef struct { CGFloat start; CGFloat end; } SGRMorphWindow;`
  - `typedef struct { CGFloat relativeStart; CGFloat relativeDuration; } SGRMorphKeyframeRange;`
  - `typedef struct { CGRect containerBounds; CGRect cardRect; CGFloat cardRadius; CGFloat screenRadius; CGRect barArtworkRect; CGFloat barArtworkRadius; CGRect playerCoverRect; CGFloat playerCoverRadius; CGFloat safeAreaTop; CGFloat coverScale; BOOL compact; BOOL animatedArtwork; BOOL hasJamStrip; } SGRMorphEndpoints;`
  - `typedef struct { CGRect sheetRect; CGFloat sheetCornerRadius; CGRect coverRect; CGFloat coverCornerRadius; CGFloat coverAlpha; CGFloat scrimAlpha; CGFloat barContentAlpha; CGFloat backdropAlpha; CGFloat playerAlpha; CGFloat jamStripAlpha; BOOL glassActive; } SGRMorphFrameState;`
  - Constants: `kSGRMorphScrimMaxAlpha` (`0.37`), `kSGRMorphDragCornerRadius` (`44.0`), `kSGRMorphDragScrimMinAlpha` (`0.25`), `kSGRMorphPlumpExtraWidth` (`6.0`), `kSGRMorphPlumpScaleY` (`1.012`), `kSGRMorphPlumpRimAlpha` (`0.18`), `kSGRMorphScreenRadiusFallback` (`54.0`).
  - Open spatial window getters: `SGRMorphOpenBarWindow(void)` (`0.06..0.75`), `SGRMorphOpenBackdropWindow(void)` (`0.75..0.92`), `SGRMorphOpenPlayerWindow(void)` (`0.80..0.98`), `SGRMorphOpenJamWindow(void)` (`0.00..0.25`), `SGRMorphOpenAnimatedCoverWindow(void)` (`0.60..1.00`).
  - Close wall-clock window getters (in seconds): `SGRMorphCloseScrimWindowSec(void)` (`0.00..0.16`), `SGRMorphClosePlayerWindowSec(void)` (`0.00..0.09`), `SGRMorphCloseBackdropWindowSec(void)` (`0.08..0.18`), `SGRMorphCloseBarWindowSec(void)` (`0.10..0.22`).
  - Spring builders & solvers:
    - `SGRMorphSpringParams SGRMorphSpringMake(CGFloat response, CGFloat dampingFraction, CGFloat initialVelocity, CGFloat visualSettleDuration);`
    - `SGRMorphSpringParams SGRMorphOpenSpring(void);`
    - `SGRMorphSpringParams SGRMorphCancelSpring(void);`
    - `SGRMorphSpringParams SGRMorphCloseSizeSpring(void);`
    - `SGRMorphSpringParams SGRMorphClosePositionSpring(CGFloat dragVelocityPtPerSec, CGFloat remainingDistancePt, BOOL compact);`
    - `CGFloat SGRMorphSpringValueAt(SGRMorphSpringParams spring, CGFloat t);`
    - `CGFloat SGRMorphSpringPeakOvershoot(SGRMorphSpringParams spring);`
    - `CGFloat SGRMorphSpringTimeForProgress(SGRMorphSpringParams spring, CGFloat targetP);`
    - `SGRMorphKeyframeRange SGRMorphWindowToRelativeTime(SGRMorphWindow spatialWindow, SGRMorphSpringParams spring, CGFloat uikitSettleDuration);`
    - `SGRMorphKeyframeRange SGRMorphWallClockToRelativeTime(SGRMorphWindow secWindow, CGFloat uikitSettleDuration);`
    - `SGRMorphWindow SGRMorphRemainingOpenWindow(SGRMorphWindow spatialWindow, CGFloat fromP);`
  - Geometry & evaluation:
    - `CGRect SGRMorphFallbackPlayerCoverRect(CGRect containerBounds, CGFloat safeAreaTop, CGFloat coverScale);`
    - `SGRMorphFrameState SGRMorphEvaluateOpen(SGRMorphEndpoints ep, CGFloat p);`
    - `SGRMorphFrameState SGRMorphEvaluateDragDown(SGRMorphEndpoints ep, CGFloat fraction);`
    - `CGFloat SGRMorphPlumpScaleX(CGFloat cardWidth);`

- [ ] **Step 1: Write the failing host unit test `harness/morph/test_spec.m`**

Write `harness/morph/test_spec.m` testing all spec invariants and Review Focus items 1 & 2:
- `test_spring_parameters`: asserts `SGRMorphOpenSpring()` has `response=0.32, ζ=0.88, cutoff=0.36`, stiffness `≈ 385.53 ± 0.5`, damping `≈ 34.55 ± 0.5`, and `SGRMorphSpringValueAt(open, 0) == 0`, monotonic with `peakOvershoot < 0.005`, `p(0.138) ≈ 0.75 ± 0.03`, `p(0.215) ≈ 0.92 ± 0.03`, `p(0.36) > 0.99`.
- `test_spatial_to_wallclock_conversion`: asserts `SGRMorphWindowToRelativeTime(SGRMorphOpenBackdropWindow(), open, 0.85)` maps `p = 0.75..0.92` into `relativeStart ≈ 0.14..0.19` and `relativeDuration ≈ 0.07..0.12` (NOT raw `0.75..0.92`), and verifies `uikitSettleDuration <= 0` and mid-drag `SGRMorphRemainingOpenWindow(window, 0.85)` always clamp cleanly into `[0, 1]` with `relativeStart + relativeDuration <= 1.0`.
- `test_close_overshoot_and_velocity_clamping`: asserts tap dismiss (`v = 0`) uses `response=0.32, ζ=0.84` with modest overshoot `<= 6 pt` over `350 pt`; swipe release (`v = 3200 pt/s`, `dist = 550 pt`) uses `response=0.31, ζ=0.78` with peak downward overshoot strictly in `[8.0, 15.0] pt` (expanded) and `[4.0, 8.0] pt` (compact); extreme inputs (`v = 50000`, `v = -4000`, `dist = 0`) produce finite non-NaN velocity and overshoot never exceeding `15.0 pt` (expanded) / `8.0 pt` (compact).
- `test_evaluate_open_expanded_and_compact`: asserts `p = 0` matches `cardRect`, `cardRadius`, `barArtworkRect`, `scrim = 0`, `barContent = 1`, `backdrop = 0`, `player = 0`, `glassActive = YES`; `p = 0.5` has `backdrop = 0, player = 0, scrim ≈ 0.185, glassActive = YES`; `p = 0.80` has `backdrop > 0, player == 0` (`backdrop` leads `player`!) and `coverRect.origin.y > 108` on `428×926` reference; `p = 1.0` matches `containerBounds`, `scrim = 0.37`, `backdrop = 1`, `player = 1`, `glassActive = NO`; animated artwork fades `coverAlpha` `1 → 0` across `0.60..1.00`; Jam strip fades `1 → 0` across `0.00..0.25`.
- `test_evaluate_drag_down`: asserts `fraction = 0..1` keeps `sheetRect.size.width == containerBounds.size.width`, `sheetRect.origin.y = clamp(fraction * cardRect.origin.y, 0, cardRect.origin.y)`, `sheetCornerRadius` eases `screenRadius → 44` over `0..0.30`, `scrimAlpha` eases `0.37 → 0.25` over `0..0.50`, `coverRect` stays locked at `playerCoverRect`, `playerAlpha == 1`, `backdropAlpha == 1`.
- `test_fallback_cover_and_plump`: asserts `SGRMorphFallbackPlayerCoverRect((0,0,428,926), 59, 1.0)` returns `(24, 127, 380, 380)` and with `coverScale = 0.84` centers a `319.2 × 319.2` rect inside it; `SGRMorphPlumpScaleX(388)` ≈ `394/388` and `SGRMorphPlumpScaleX(0) == 1.0`.

- [ ] **Step 2: Run test to verify it fails**

Run: `clang -fobjc-arc -Wall -Werror -Itweak/Sources harness/morph/test_spec.m tweak/Sources/Redesigned/Player/Morph/SGRMorphSpec.m -framework Foundation -framework CoreGraphics -o /tmp/test_spec`
Expected: FAIL (files do not exist yet).

- [ ] **Step 3: Implement `SGRMorphSpec.h` and `SGRMorphSpec.m`**

Implement the exact types and functions declared in **Interfaces**:
- Analytical damped harmonic oscillator for `SGRMorphSpringValueAt(s, t)` (exact closed-form for `ζ < 1`, `ζ == 1`, `ζ > 1`, starting at displacement `0` toward `1` with normalized initial velocity `initialVelocity` in units of `1/s` relative to remaining distance).
- Exact analytical/sampled `SGRMorphSpringPeakOvershoot` (finding peak above `1.0` for `t ∈ [0, 1.5]`) used by `SGRMorphClosePositionSpring` to compute the maximum safe normalized `initialVelocity` via bisection so peak downward overshoot in points (`peakOvershoot * remainingDistancePt`) never exceeds `15.0 pt` (expanded) or `8.0 pt` (compact), and for brisk swipes lands in `[8, 15] pt` / `[4, 8] pt`.
- Monotonic bisection on `p(t)` over `[0, 1.5]` for `SGRMorphSpringTimeForProgress` (handles underdamped springs by searching up to the first crossing `t_cross` of `1.0`).
- Smoothstep `ramp(from, to, x)` for all phase alphas; `glassActive = (backdropAlpha < 0.999)`.
- Zero UIKit/QuartzCore/Spotify imports.

- [ ] **Step 4: Run tests & layer check to verify pass**

Run:
```bash
clang -fobjc-arc -Wall -Werror -Itweak/Sources harness/morph/test_spec.m tweak/Sources/Redesigned/Player/Morph/SGRMorphSpec.m -framework Foundation -framework CoreGraphics -o /tmp/test_spec && /tmp/test_spec
./scripts/check-layers.sh tweak/Sources
```
Expected: `ALL SPEC TESTS PASSED` and exit 0 from `check-layers.sh`.

- [ ] **Step 5: Commit**

```bash
git add docs/adrs/0003-render-server-property-animator-takeover-for-apple-music-player-morph.md docs/adrs/0004-preserve-ios26-minimized-tab-bar-across-player-transitions.md docs/superpowers/specs/2026-12-01-apple-music-player-transition-design.md docs/superpowers/plans/2026-12-01-apple-music-player-transition.md tweak/Sources/Redesigned/Player/Morph/SGRMorphSpec.h tweak/Sources/Redesigned/Player/Morph/SGRMorphSpec.m harness/morph/test_spec.m
git commit -m "feat(morph): add pure Apple Music morph spec, springs, and host tests"
```

---

### Task 2: UIKit Presentation Stage (`SGRMorphStage`) & Property Animator Coordinator (`SGRMorphAnimator`) + Host State-Machine Tests

**Files:**
- Create: `tweak/Sources/Redesigned/Player/Morph/SGRMorphStage.h`
- Create: `tweak/Sources/Redesigned/Player/Morph/SGRMorphStage.m`
- Create: `tweak/Sources/Redesigned/Player/Morph/SGRMorphAnimator.h`
- Create: `tweak/Sources/Redesigned/Player/Morph/SGRMorphAnimator.m`
- Create: `harness/morph/test_animator.m`

**Interfaces:**
- Consumes: `SGRMorphSpec.h`, `Core/SGGlass.h` (`SGGlassEffect`, `SGShapeGlass`), `Redesigned/Player/Player.h` (`SGRPlayerCoverFrameIn`, `SGRPlayerSetCoverHidden`, `SGRPlayerCoverScale`, `SGRPlayerMotionShowing`, `SGRPlayerField`, `SGRRadiusArtwork`), `Redesigned/NowPlayingBar/NowPlayingBar.h` (`SGRNowPlayingCardFrameIn`, `SGRNowPlayingArtworkFrameIn`, `SGRNowPlayingArtwork`, `SGRNowPlayingStripHeight`, `SGRNowPlayingStripFrameIn`).
- Produces:
  - `SGRMorphStage`:
    - `- (nullable instancetype)initWithContainer:(UIView *)container overlay:(UIView *)overlay barSnapshot:(nullable UIView *)barSnapshot barSource:(nullable UIView *)barSource presenting:(BOOL)presenting;`
    - `@property (nonatomic, readonly) SGRMorphEndpoints endpoints;`
    - `@property (nonatomic, readonly) UIView *sheetView;`
    - `@property (nonatomic, readonly) UIView *scrimView;`
    - `@property (nonatomic, readonly) UIView *backdropFillView;`
    - `@property (nonatomic, readonly) UIView *barContentView;`
    - `@property (nonatomic, readonly) UIView *jamStripView;`
    - `@property (nonatomic, readonly) UIImageView *coverView;`
    - `@property (nonatomic, readonly, weak) UIView *overlayView;`
    - `@property (nonatomic, readonly) BOOL tornDown;`
    - `- (void)applyState:(SGRMorphFrameState)state;`
    - `- (void)setGlassEnabled:(BOOL)enabled;`
    - `- (void)applySheetSize:(CGSize)size cornerRadius:(CGFloat)radius coverSize:(CGSize)coverSize coverRadius:(CGFloat)coverRadius;`
    - `- (void)applySheetCenterY:(CGFloat)sheetMidY coverCenterY:(CGFloat)coverMidY;`
    - `- (void)retargetFromLiveBar;` (re-reads `SGRNowPlayingCardFrameIn`, `SGRNowPlayingArtworkFrameIn`, compact state before close collapse, per ADR 0004)
    - `- (void)tearDownCompleted:(BOOL)completed presenting:(BOOL)presenting;`
  - `SGRMorphAnimator : UIViewPropertyAnimator`:
    - `- (instancetype)initWithStage:(SGRMorphStage *)stage presenting:(BOOL)presenting originalAnimator:(nullable UIViewPropertyAnimator *)originalAnimator transitionContext:(nullable id<UIViewControllerContextTransitioning>)context;`
    - `- (void)invalidateForReuse;`
    - `@property (nonatomic, readonly) BOOL finalized;`
    - Overrides: `-startAnimation`, `-pauseAnimation`, `-setFractionComplete:`, `-fractionComplete`, `-setReversed:`, `-isReversed`, `-continueAnimationWithTimingParameters:durationFactor:`, `-stopAnimation:`, `-finishAnimationAtPosition:`, `-addCompletion:`.
  - Pure testable coordinator core (embedded or factored cleanly as `SGRMorphVelocityTracker` / state transitions inside `SGRMorphAnimator.h/.m` guarded cleanly so `harness/morph/test_animator.m` compiles and tests the real state machine on macOS via lightweight mock UIKit headers if needed, or tests the exact `SGRMorphAnimator` lifecycle with mock `UIViewPropertyAnimator`!).

- [ ] **Step 1: Write failing host test `harness/morph/test_animator.m`**

Write `harness/morph/test_animator.m` (with a compact macOS-only mock `UIKit` header shim in `harness/morph/mock_uikit/` or `#if !TARGET_OS_IPHONE` mock classes ONLY in the harness test, never polluting production headers!) that compiles `SGRMorphAnimator.m` (and exercises `SGRMorphStage` geometry/reparenting/teardown logic) and tests:
- `test_tap_open_single_spring_and_cutoff`: verifies `startAnimation` launches 1 open spring animator (`response=0.32, ζ=0.88`), sets `glassEnabled = NO` once opaque, tears down `SGRMorphStage` before calling `[origAnimator finishAnimationAtPosition:UIViewAnimatingPositionEnd]`, and does NOT double-complete when both cutoff timer and completion fire.
- `test_tap_close_dual_spring_gate`: verifies `startAnimation` when `presenting == NO` calls `retargetFromLiveBar`, launches 2 concurrent animators (size `0.35/0.90` + Y-position `0.32/0.84`), and calls `finishAnimationAtPosition:UIViewAnimatingPositionEnd` ONLY once both settle (or at cutoff `0.48 s`).
- `test_interactive_drag_down_velocity_and_cancel`: scrubs `setFractionComplete:` from `0.0 → 0.25` over `80 ms`, verifies smoothed `v_pt_s > 0`, tests `continueAnimationWithTimingParameters:` with `reversed == NO` (launches decoupled close springs with clamped velocity) AND with `reversed == YES` (launches single cancel spring `0.28/0.90` and calls `finishAnimationAtPosition:UIViewAnimatingPositionStart`).
- `test_interactive_drag_up_linear_and_handoff`: scrubs `setFractionComplete:` from `0.0 → 0.55`, verifies linear 1:1 progress without spring jump, tests release finish (`!reversed` -> remaining open spring) and cancel (`reversed` -> return spring to `Start`).
- `test_rapid_reopen_and_reuse_idempotency`: calls `invalidateForReuse` mid-flight, asserts `SGRMorphStage` tears down cleanly once and `origAnimator` completes cleanly at most once (Review Focus #3).
- `test_compact_inline_crop_and_jam_isolation`: verifies `SGRMorphStage` aligns `barContentView` to narrowed compact `cardRect` inside a full-width `barSnapshot` and isolates Jam strip outside `sheetView` (Review Focus #4).

- [ ] **Step 2: Run test to verify it fails**

Run: `clang -fobjc-arc -Wall -Werror -Itweak/Sources -Iharness/morph/mock_uikit harness/morph/test_animator.m tweak/Sources/Redesigned/Player/Morph/SGRMorphSpec.m tweak/Sources/Redesigned/Player/Morph/SGRMorphStage.m tweak/Sources/Redesigned/Player/Morph/SGRMorphAnimator.m -framework Foundation -framework CoreGraphics -o /tmp/test_animator`
Expected: FAIL (`SGRMorphStage.m` / `SGRMorphAnimator.m` do not exist yet).

- [ ] **Step 3: Implement `SGRMorphStage.h/.m`**

Key implementation requirements (all pinned by spec):
- Resolves `cardRect` & `cardRadius` from `SGRNowPlayingCardFrameIn(container, &cardRadius)` (returns `nil` if null/empty).
- Resolves `barArtworkRect` from `SGRNowPlayingArtworkFrameIn(container)`, `playerCoverRect` from `SGRPlayerCoverFrameIn(overlay)` (if null on cold open, triggers one-time `[overlay setNeedsLayout]; [overlay layoutIfNeeded];` then retries `SGRPlayerCoverFrameIn(overlay)`, else uses `SGRMorphFallbackPlayerCoverRect` and caches last real measured `playerCoverRect` per container size).
- Resolves `backdropFillView.backgroundColor`: `SGRPlayerField().fieldColor`, else fast 16×16 darkened average color sampled from `SGRNowPlayingArtwork(NULL, NULL)` via `CGBitmapContextCreate`, else `UIColor.blackColor`.
- Builds views in `container`:
  - `scrimView`: full `container.bounds`, black, `overrideUserInterfaceStyle = UIUserInterfaceStyleDark`, inserted below `sheetView`.
  - `sheetView`: `clipsToBounds = YES`, `cornerCurve = kCACornerCurveContinuous`, `overrideUserInterfaceStyle = UIUserInterfaceStyleDark`, `userInteractionEnabled = NO`.
  - Inside `sheetView` (bottom to top):
    1. `glassView`: `[[UIVisualEffectView alloc] initWithEffect:SGGlassEffect()]`, dark appearance, `autoresizingMask = FlexibleWidth|FlexibleHeight`, shaped via `SGShapeGlass` / `cornerRadius`, with a subtle inner specular rim border layer (`1 px` / `0.5 pt` white `alpha 0.14` fading out as `backdropFillView` reaches `1`). NEVER animate `glassView.alpha`.
    2. `backdropFillView`: `autoresizingMask = FlexibleWidth|FlexibleHeight`, `cornerCurve = kCACornerCurveContinuous`, `clipsToBounds = YES`.
    3. `overlayView`: temporarily reparented into `sheetView` (saving `_originalSuperview` & `_originalOverlayBgColor`), `overlayView.layer.backgroundColor = NULL`, `overlayView.layer.sublayerTransform = CATransform3DIdentity`, `overlayView.layer.mask = nil`, `overlayView.frame = (CGRect){CGPointZero, container.bounds.size}` (unscaled `1.0x`, top-anchored!).
    4. `barContentView`: clipping container pinned to top of `sheetView` (`origin = {0, 0}`, `size = cardRect.size`) holding `barSnapshot` offset by `(-cardInBar.origin.x, -cardInBar.origin.y)` so only the exact `cardRect` (excluding full-width empty side margins in compact mode and excluding any Jam strip!) appears cleanly inside `sheetView`.
    5. `coverView`: `UIImageView` with `SGRNowPlayingArtwork(NULL, NULL)`, `contentMode = UIViewContentModeScaleAspectFill`, `clipsToBounds = YES`, `cornerCurve = kCACornerCurveContinuous`. Calls `SGRPlayerSetCoverHidden(YES)` immediately.
  - `jamStripView` (if `SGRNowPlayingStripHeight() > 0`): separate clipping container in `container` positioned at `SGRNowPlayingStripFrameIn(container)` holding a cropped snapshot of the Jam strip so it fades independently over `p = 0..0.25`.
- `-retargetFromLiveBar`: re-reads `SGRNowPlayingCardFrameIn` and `SGRNowPlayingArtworkFrameIn` when starting close collapse (ADR 0004) and updates `endpoints`.
- `-tearDownCompleted:presenting:` (idempotent, guarded by `_tornDown`):
  - Restores `overlayView` directly into `_originalSuperview` (`container`) at `container.bounds` (if `presenting && completed` or `!presenting && !completed`), restoring `_originalOverlayBgColor`, `alpha = 1`, `layer.mask = nil`, `layer.sublayerTransform = CATransform3DIdentity`.
  - Calls `SGRPlayerSetCoverHidden(NO)`.
  - Removes `sheetView`, `scrimView`, `jamStripView` from superview.

- [ ] **Step 4: Implement `SGRMorphAnimator.h/.m`**

Key implementation requirements (all pinned by spec):
- Subclasses `UIViewPropertyAnimator` (`initWithDuration:timingParameters:` calling `super` with a harmless linear timing parameter).
- Holds strong references to `stage`, `originalAnimator` (already paused/stopped via `[originalAnimator stopAnimation:NO]` by the hook adapter), `transitionContext`, internal child animators (`_openAnimator`, `_sizeAnimator`, `_positionAnimator`, `_scrubAnimator`), `BOOL _presenting`, `BOOL _interactive`, `BOOL _reversed`, `BOOL _finalized`, `NSUInteger _generation`, extra `addCompletion:` blocks, and exponentially smoothed velocity state (`_lastFraction`, `_lastTimestamp`, `_smoothedVelocityPtPerSec`).
- **Tap Open (`startAnimation`, `presenting == YES`)**:
  - Applies initial state (`p = 0`, `glassEnabled = YES`).
  - Creates render-server `UIViewPropertyAnimator` with `UISpringTimingParameters(mass: 1.0, stiffness: open.stiffness, damping: open.damping, initialVelocity: CGVectorZero)` (reading its UIKit `duration` as `uikitSettleDuration`).
  - Animates `sheetView.frame → containerBounds`, `sheetView.layer.cornerRadius → screenRadius`, `coverView.frame → playerCoverRect`, `coverView.layer.cornerRadius → playerCoverRadius`, `scrimView.alpha → 0.37`, plus `UIView animateKeyframesWithDuration:0 delay:0 options:0` using `SGRMorphWindowToRelativeTime` for `barContentView.alpha (1→0)`, `backdropFillView.alpha (0→1)`, `playerHost/overlayView.alpha (0→1)`, `jamStripView.alpha (1→0)`, and `coverView.alpha (1→0 if animatedArtwork)`.
  - Schedules visual-settle cutoff (`open.visualSettleDuration = 0.36 s`) guarded by `_generation`; on cutoff or animator completion, runs `_finalizeWithCompleted:YES` once.
- **Tap Close (`startAnimation`, `presenting == NO`)**:
  - Calls `[stage retargetFromLiveBar]`, applies start state (`p = 1`, `glassEnabled = YES`, `backdropAlpha = 1`, `playerAlpha = 1`, `scrimAlpha = 0.37`).
  - Launches dual concurrent render-server animators (`_launchCloseDualSpringsWithVelocity:0`):
    - `_sizeAnimator` (`SGRMorphCloseSizeSpring()`, `0.35 / 0.90`): animates `sheetView.bounds.size`, `sheetView.center.x`, `sheetView.layer.cornerRadius`, `coverView.bounds.size`, `coverView.center.x`, `coverView.layer.cornerRadius`, plus canonical wall-clock keyframes via `SGRMorphWallClockToRelativeTime` (`scrim 0..0.16 s`, `playerHost 0..0.09 s`, `backdrop 0.08..0.18 s`, `barContent 0.10..0.22 s`).
    - `_positionAnimator` (`SGRMorphClosePositionSpring(0, remainingDist, compact)`, `0.32 / 0.84`): animates `sheetView.center.y` and `coverView.center.y` (or sheet vertical target + cover vertical target).
  - Schedules visual-settle cutoff (`0.48 s`) and gates `_finalizeWithCompleted:YES` on both completing or cutoff.
- **Interactive Start (`pauseAnimation`)**:
  - Marks `_interactive = YES`, sets up a **linear** `_scrubAnimator` (`UIViewAnimationCurveLinear`, duration `1.0`) paused at `fractionComplete = 0`:
    - If `presenting == YES`: animates linear `p: 0 → 1` with keyframes directly at spatial `p` (`barContent 0.06..0.75`, `backdrop 0.75..0.92`, `player 0.80..0.98`, `jam 0..0.25`).
    - If `presenting == NO`: animates Phase-1 vertical drag down (`sheetView.center.y += cardRect.origin.y`, corners `screenRadius → 44` over `0..0.30`, `scrim 0.37 → 0.25` over `0..0.50`, `coverView` locked, `player = 1`, `backdrop = 1`).
- **Interactive Scrub (`setFractionComplete:`)**:
  - Computes smoothed vertical drag velocity (`Δfraction * dragDistance / Δt`), updates `_scrubAnimator.fractionComplete = f`.
- **Interactive Release (`continueAnimationWithTimingParameters:durationFactor:`)**:
  - Reads current `p = _scrubAnimator.fractionComplete`, stops `_scrubAnimator` (`stopAnimation:YES`) while preserving current visual values via `applyState:` / presentation snap.
  - Branches cleanly:
    - `presenting == NO && !_reversed`: calls `[stage retargetFromLiveBar]` and launches `_launchCloseDualSpringsWithVelocity:_smoothedVelocityPtPerSec`!
    - `presenting == NO && _reversed`: launches single cancel spring (`SGRMorphCancelSpring()`, `0.28 / 0.90`, cutoff `0.32 s`) back to full screen (`y = 0, screenRadius, scrim = 0.37`), finalizing with `completed = NO`!
    - `presenting == YES && !_reversed`: launches open spring from current `p` to `1.0` with `SGRMorphRemainingOpenWindow` remapped phase keyframes, finalizing with `completed = YES`!
    - `presenting == YES && _reversed`: launches cancel spring (`0.28 / 0.90`, cutoff `0.32 s`) back to `cardRect`, finalizing with `completed = NO`!
- **`_finalizeWithCompleted:(BOOL)completed`** (strictly idempotent via `_finalized` flag + `_generation++`):
  - Stops all internal animators cleanly (`stopAnimation:YES`).
  - Calls `[stage tearDownCompleted:completed presenting:_presenting]` FIRST (restoring `overlayView` to `containerView`!).
  - Invokes any extra completion blocks added via `addCompletion:`.
  - Calls `[origAnimator finishAnimationAtPosition:(completed ? UIViewAnimatingPositionEnd : UIViewAnimatingPositionStart)]` (if `origAnimator.state == UIViewAnimatingStateStopped`, else falls back to `[transitionContext completeTransition:completed]`).

- [ ] **Step 5: Run host tests & layer check to verify pass**

Run:
```bash
clang -fobjc-arc -Wall -Werror -Itweak/Sources -Iharness/morph/mock_uikit harness/morph/test_animator.m tweak/Sources/Redesigned/Player/Morph/SGRMorphSpec.m tweak/Sources/Redesigned/Player/Morph/SGRMorphStage.m tweak/Sources/Redesigned/Player/Morph/SGRMorphAnimator.m -framework Foundation -framework CoreGraphics -o /tmp/test_animator && /tmp/test_animator
./scripts/check-layers.sh tweak/Sources
```
Expected: `ALL ANIMATOR & STAGE TESTS PASSED` and exit 0 from `check-layers.sh`.

- [ ] **Step 6: Commit**

```bash
git add tweak/Sources/Redesigned/Player/Morph/SGRMorphStage.h tweak/Sources/Redesigned/Player/Morph/SGRMorphStage.m tweak/Sources/Redesigned/Player/Morph/SGRMorphAnimator.h tweak/Sources/Redesigned/Player/Morph/SGRMorphAnimator.m harness/morph/mock_uikit harness/morph/test_animator.m
git commit -m "feat(morph): add SGRMorphStage and dual-spring SGRMorphAnimator with host tests"
```

---

### Task 3: Thin Hook Adapters — `PlayerMorph.x`, `TabBarMinimize.x`, `BarTouchFeedback.x`, and `BarTransition.x` (Batched!)

**Files:**
- Modify: `tweak/Sources/Redesigned/Player/PlayerMorph.x`
- Modify: `tweak/Sources/Redesigned/Navbar/TabBarMinimize.x`
- Create: `tweak/Sources/Redesigned/NowPlayingBar/BarTouchFeedback.x`
- Modify: `tweak/Sources/Redesigned/NowPlayingBar/NowPlayingBar.h` (declare `SGRNowPlayingBarPlumpReset(void)`)
- Verify/Modify (only if needed): `tweak/Sources/Redesigned/NowPlayingBar/BarTransition.x`

**Interfaces:**
- Consumes: `SGRMorphSpec.h`, `SGRMorphStage.h`, `SGRMorphAnimator.h`, `NowPlayingBar.h` (`SGRNowPlayingCardFrameIn`, `SGRNowPlayingBarGlassPane`).
- Produces:
  - `void SGRNowPlayingBarPlumpReset(void);` in `NowPlayingBar.h` (implemented in `BarTouchFeedback.x`, called at transition start in `PlayerMorph.x`).

- [ ] **Step 1: Wire iOS 26 `CompactOverlayTransition` takeover in `PlayerMorph.x`**

In `tweak/Sources/Redesigned/Player/PlayerMorph.x`:
- Keep `SPTBarOverlayPresentationTransition` (Spotify 9.1.78) and `< iOS 26` Legacy Glass (`SGRMorphFollower` when `SGUseLegacyGlass()` is true) completely intact!
- Add ARC-safe strong ivar helper `setStrongIvarOf(id object, const char *name, id value)` using `class_getInstanceVariable`, `ivar_getOffset`, bounds check against `class_getInstanceSize`, and `__strong id *slot = ...; *slot = value;`.
- Add `takeOverCompactTransition(id transition, id<UIViewControllerContextTransitioning> context, BOOL interactive)`:
  - Guards: return (falling back to Spotify's `%orig`) if `SGRReduceMotion()`, `!context`, regular horizontal size class (iPad), missing `animator` / `overlayView` ivars, or `CGRectIsNull(SGRNowPlayingCardFrameIn(container, NULL))`.
  - Calls `SGRNowPlayingBarPlumpReset()` before measuring `cardRect` so `cardRect` is exact un-plumped rest geometry.
  - Invalidates any previous `SGRMorphAnimator` stored via associated object `kMorphAnimatorKey` on this reused `transition` instance (`[prev invalidateForReuse]`).
  - Drops `tabBarSnapshotView` (`alpha = 0; hidden = YES; SGRTabBarStandInDropped(tabStandIn);`).
  - Hides Spotify's `blockingContentView` (`alpha = 0; hidden = YES;`).
  - Captures `origAnimator = ivarOf(transition, "animator")`. Calls `[origAnimator stopAnimation:NO]` if `origAnimator.state == UIViewAnimatingStateActive`, and clears Core Animation animations on `overlayView`, `npbSnapshotView`, `tabBarSnapshotView`, `blockingContentView`.
  - Builds `SGRMorphStage` (`initWithContainer:overlay:barSnapshot:barSource:presenting:`) and `SGRMorphAnimator` (`initWithStage:presenting:originalAnimator:transitionContext:`).
  - Stores `morphAnimator` into `transition->animator` via `setStrongIvarOf(transition, "animator", morphAnimator)` and caches it weakly/strongly under `kMorphAnimatorKey` for reuse cleanup.
  - Calls `[morphAnimator startAnimation]` if `!interactive`, else `[morphAnimator pauseAnimation]`.
- Inside `%hook _TtC19MainUI_TabBarUIImpl24CompactOverlayTransition`:
  - `-animateTransition:`: calls `%orig`, then if `!SGUseLegacyGlass()` calls `takeOverCompactTransition(self, context, NO)`, else calls legacy `followTransition(self, context)`.
  - `-startInteractiveTransition:`: calls `%orig`, then if `!SGUseLegacyGlass()` calls `takeOverCompactTransition(self, context, YES)`, else calls legacy `followTransition(self, context)`.

- [ ] **Step 2: Preserve minimized tab bar on iOS 26 in `TabBarMinimize.x` (ADR 0004)**

In `tweak/Sources/Redesigned/Navbar/TabBarMinimize.x:83-90`:
- Remove the `SGRSetTabBarMinimized(NO, NO)` reset on `SGPlayerTransitionNotification` (neither Legacy Glass nor iOS 26 should snap the minimized tab bar back to expanded when opening/closing the player; keep the observer removed cleanly with an explanatory comment referencing ADR 0004, and remove the now-unused `Shared/Player/PlayerEvents.h` import if unused).

- [ ] **Step 3: Implement iOS 26 touch-down Liquid Glass plump in `BarTouchFeedback.x` (#146)**

Create `tweak/Sources/Redesigned/NowPlayingBar/BarTouchFeedback.x` (gated `if (!SGRedesignedUI() || SGBelowiOS26()) return;`):
- Uses `UIWindow -sendEvent:` (matching `LegacyNowPlayingTouch.x`, never adding competing gesture recognizers!).
- Tracks active card touches (`NSHashTable<UITouch *>`).
- On `UITouchPhaseBegan`: verifies touch point is inside `SGRNowPlayingCardFrameIn(window, NULL)`, `!SGRReduceMotion()`, and `hitTest:` view is NOT a `UIControl` (walking ancestors up to the bar container so tapping Play/Pause, Connect, or Add buttons never plumps the card — Review Focus #5!).
- Animates the card container (`SGRNowPlayingBarGlassPane().superview`) with a spring (`UISpringTimingParameters` / `UIView animateWithDuration:delay:usingSpringWithDamping:0.85 initialSpringVelocity:0`, `duration ≈ 0.22`) applying `CGAffineTransformConcat(baseTransform, CGAffineTransformMakeScale(SGRMorphPlumpScaleX(card.size.width), kSGRMorphPlumpScaleY))` — preserving any inline `ty` translation transform when minimized! — and fades an inner specular rim highlight subview (`alpha: 0 → kSGRMorphPlumpRimAlpha`, `borderWidth = 1.0 / scale`, white) inside `sg_cardGlass.contentView`.
- On `UITouchPhaseMoved` leaving `CGRectInset(card, -16, -16)`, `UITouchPhaseEnded`, `UITouchPhaseCancelled`, or `UIApplicationWillResignActiveNotification` (observed with `queue:nil` + `dispatch_async` to main): springs back cleanly to `baseTransform` and `rim.alpha = 0`.
- `SGRNowPlayingBarPlumpReset(void)`: immediately clears active touches and resets plump transform/rim without animation (preserving any inline `ty` translation!) so `SGRNowPlayingCardFrameIn` reads un-plumped rest geometry at player-open start.

- [ ] **Step 4: Verify `BarTransition.x` compatibility**

Inspect `tweak/Sources/Redesigned/NowPlayingBar/BarTransition.x`:
- On iOS 26 (`legacy == NO`), `backCompactSnapshots` skips non-`UIImageView` snapshots (`line 315`), and `SGRTabBarStandInDropped` skips dropped `tabBarSnapshotView`.
- If Spotify ever hands a `UIImageView` `npbSnapshotView` on iOS 26 close, ensure `BarTransition.x` does NOT wrap it in extra `copyGlass` panes when `SGRMorphStage` owns the iOS 26 `CompactOverlayTransition` (guard `backCompactSnapshots` with `if (!SGUseLegacyGlass()) return;` so iOS 26 `CompactOverlayTransition` never double-stacks glass copies onto `npbSnapshotView`!).

- [ ] **Step 5: Run host tests, syntax/import checks, and layer checks**

Run:
```bash
./scripts/check-layers.sh tweak/Sources
/tmp/test_spec && /tmp/test_animator
```
Also verify no forbidden patterns (`mainQueue` notification observer, hardcoded ivar offsets, `glassView.alpha` animation, missing `%ctor` gates) via `grep`.
Expected: PASS, 0 violations.

- [ ] **Step 6: Commit**

```bash
git add tweak/Sources/Redesigned/Player/PlayerMorph.x tweak/Sources/Redesigned/Navbar/TabBarMinimize.x tweak/Sources/Redesigned/NowPlayingBar/NowPlayingBar.h tweak/Sources/Redesigned/NowPlayingBar/BarTouchFeedback.x tweak/Sources/Redesigned/NowPlayingBar/BarTransition.x
git commit -m "feat(morph): wire CompactOverlayTransition takeover, compact slot preservation, and bar touch plump"
```

---

### Task 4: Update `harness/morph/` + Full Local Verification Suite

**Files:**
- Modify: `harness/morph/build.sh`
- Modify: `harness/morph/main.m`
- Modify: `harness/morph/README.md`

**Interfaces:**
- Consumes: `SGRMorphSpec.h/.m`, `SGRMorphStage.h/.m`, `SGRMorphAnimator.h/.m`, `PlayerMorph.x`.
- Produces: Updated simulator harness supporting both 9.1.78 (`SPTBarOverlayPresentationTransition`) and 9.1.90+ (`_TtC19MainUI_TabBarUIImpl24CompactOverlayTransition`) mocks, plus documented host test runner commands in `harness/morph/README.md`.

- [ ] **Step 1: Update `harness/morph/build.sh`**

Include `SGRMorphSpec.m`, `SGRMorphStage.m`, `SGRMorphAnimator.m` alongside `PlayerMorph.m` in the clang command, and add a `--host-tests` flag (or separate `harness/morph/run-host-tests.sh`) that compiles and runs both `test_spec.m` and `test_animator.m` on macOS Command Line Tools without requiring Xcode/Theos.

- [ ] **Step 2: Extend `harness/morph/main.m` & `harness/morph/README.md`**

- Add missing stub symbols needed by `PlayerMorph.x` + `SGRMorphStage.m` (`SGUseLegacyGlass`, `SGGlassEffect`, `SGShapeGlass`, `SGRTabBarStandInDropped`, `SGRNowPlayingStripHeight`, `SGRNowPlayingStripFrameIn`, `SGRNowPlayingBarGlassPane`, `SGRNowPlayingBarInlineShift`, `SGRNowPlayingBarRestoreLegacyCard`, `SGRLegacyTabBarMinimized`, `SGRNowPlayingBarPlumpReset`, `SGRTabBarMinimized`).
- Add a mock `_TtC19MainUI_TabBarUIImpl24CompactOverlayTransition` class (with matching ivars `animator`, `overlayView`, `npbView`, `npbSnapshotView`, `tabBarView`, `tabBarSnapshotView`, `blockingContentView`, `npbFrame`) selectable via `MORPH_MODE=compact` env var so iOS Simulator runs can test the iOS 26 path directly.
- Document `run-host-tests.sh` and `MORPH_MODE=compact` in `harness/morph/README.md`.

- [ ] **Step 3: Run full local verification suite**

Run:
```bash
sh harness/morph/run-host-tests.sh
./scripts/check-layers.sh tweak/Sources
```
Expected: All unit & state-machine tests PASS with `-Wall -Werror`, and `check-layers.sh` exits 0.

- [ ] **Step 4: Commit**

```bash
git add harness/morph/build.sh harness/morph/run-host-tests.sh harness/morph/main.m harness/morph/README.md
git commit -m "test(morph): add host test runner and CompactOverlayTransition mock harness"
```
