# 3. Render-Server UIViewPropertyAnimator Takeover for Apple Music Player Morph

Date: 2026-12-01

## Status
Accepted

## Context
On Spotify 9.1.90 and 9.2.2, full-screen player transitions run through `_TtC19MainUI_TabBarUIImpl24CompactOverlayTransition`, which creates a `0.3 s` ease-in-out `UIViewPropertyAnimator` in ivar `animator` and animates `overlayView`, `npbSnapshotView`, `tabBarSnapshotView`, and `blockingContentView` on the render server. Vitrine's current `PlayerMorph.x` does not drive that animation; it runs a main-thread `CADisplayLink` reading `overlay.layer.presentationLayer`, applies `overlay.layer.sublayerTransform` scaling, speeds `container.layer` by `1.5x` on close, and tears down heuristically after 3 still frames or `0.9 s`.

Because `presentationLayer` reflects the previous committed frame, the morph trails Spotify's render-server views by 1+ frame (8–16 ms), producing double nested cards with sharp 90° protruding edges (`27–67 pt` separation), shrunken blank pills teleporting upward, chevron-behind-artwork collisions, zero Liquid Glass morphing, and visible jitter/snaps (issues #196, #107). Native `UIViewControllerTransition.zoom` cannot be used because UIKit ignores `preferredTransition` when `modalPresentationStyle == UIModalPresentationCustom` with a `transitioningDelegate`.

## Decision
Replace passive `presentationLayer` chasing on iOS 26 + `CompactOverlayTransition` with direct `UIViewPropertyAnimator` takeover structured along Clean Architecture boundaries:
1. **Pure Domain/Spec (`SGRMorphSpec`)**: Framework-free geometry, spatial-to-wall-clock keyframe conversion (`p → t / T_settle`), visual-settle cutoff calculation, and Apple Music spring constants (open single spring `response = 0.32 s, ζ = 0.88`; close decoupled size spring `response = 0.35 s, ζ = 0.90` + Y-position spring `response = 0.31 s, ζ = 0.78` on swipe release / `response = 0.32 s, ζ = 0.84` on tap dismiss, with clamped velocity inheritance for `+8–15 pt` expanded / `+4–8 pt` compact overshoot).
2. **UIKit Stage (`SGRMorphStage`)**: One unified clipping card hosting live `UIGlassEffect` → opaque player backdrop crossfade (`p = 0.75..0.92`), unscaled (`1.0x`) top-anchored player content, top-pinned mini-player content fade, flown artwork, and a `37%` background dimming scrim over a flat (`scale = 1.0`) app view and stationary tab bar.
3. **Hook Adapter (`PlayerMorph.x`)**: Intercept `CompactOverlayTransition`'s `animator` (reading ivars strictly via `class_getInstanceVariable` / `ivar_getOffset` to handle 9.1.90 vs 9.2.2 drift and `activeTransition` reuse). Drive tap-open via a single render-server spring `UIViewPropertyAnimator`, scrub interactive drags synchronously via `animator.fractionComplete`, and run close (tap or swipe-release) via two concurrent render-server spring animators (size + Y-position) gating `completeTransition:` until both settle. Keep Spotify 9.1.78 (`SPTBarOverlayPresentationTransition`) and `< iOS 26` Legacy Glass on their existing code paths untouched.

## Consequences
Positive:
- Eliminates 1-frame `presentationLayer` lag, double-card tearing, `sublayerTransform` layout distortion, `kCloseSpeed` clock distortion, and heuristic teardown pops.
- Runs open, interactive scrub, and decoupled elastic close natively at 120 Hz on Core Animation's render server, surviving main-thread stalls on cold opens.
- Separates empirical Apple Music math (`SGRMorphSpec`) from UIKit/Logos so all geometry and phase invariants run as fast in-memory host tests.

Negative (required, at least one):
- Coupling directly to `CompactOverlayTransition`'s private `animator` and `transitionContext` lifecycle increases sensitivity to future Spotify internal refactors of `CompactOverlayTransition` (mitigated by dynamic ivar lookup and automatic fallback to Spotify's default transition if expected ivars are absent).
- Managing two concurrent render-server spring animators on close and intercepting `continueAnimationWithTimingParameters:durationFactor:` on interactive release is more complex than a single-curve animation or a main-thread `CADisplayLink` integrator.
