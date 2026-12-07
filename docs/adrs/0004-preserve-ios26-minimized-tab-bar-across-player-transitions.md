# 4. Preserve iOS 26 Minimized Tab Bar State Across Player Transitions

Date: 2026-12-01

## Status
Accepted

## Context
In `tweak/Sources/Redesigned/Navbar/TabBarMinimize.x`, the `SGPlayerTransitionNotification` observer resets the iOS 26 glass tab bar to expanded without animation (`SGRSetTabBarMinimized(NO, NO)`) whenever the full-screen player opens or closes. That reset was added when `PlayerMorph.x` could not reliably anchor to the minimized inline mini-player card and Spotify's snapshots assumed an expanded bar. On iOS 26, this causes an abrupt jump from the compact inline mini-player back to the expanded tab bar on player open, and prevents closing back into the compact slot (issue #168). Meanwhile, `TabBar.x` and `NowPlayingBar.x` already compute exact minimized inline slot coordinates via `SGRTabBarInlineSlot` and expose them through `SGRNowPlayingCardFrameIn(container, &radius)`.

## Decision
Stop calling `SGRSetTabBarMinimized(NO, NO)` on `SGPlayerTransitionNotification` for iOS 26 (`TabBarMinimize.x`), matching the behavior already used on `< iOS 26` Legacy Glass. Keep the iOS 26 minimized tab bar (`sg_minimized = YES`) stationary in its leading/trailing circular glass state while `SGRMorphStage` morphs directly from and back to the compact mini-player's inline slot rect (`SGRNowPlayingCardFrameIn`). When a player opened from the compact state is dismissed, it collapses straight back into that compact inline slot without expanding the tab bar.

## Consequences
Positive:
- Eliminates the jarring un-minimize snap when opening the player from a scrolled page (fixes #168) and matches Apple Music's iOS 26 behavior where the compact mini-player morphs in place.
- Unifies expanded and compact player transitions through the exact same `SGRNowPlayingCardFrameIn` source/target geometry in `SGRMorphStage`.

Negative (required, at least one):
- Because `NowPlayingBarContainerViewController.view` remains full screen width while its inner bar and `sg_cardGlass` are narrowed and shifted into the inline slot, `SGRMorphStage` must anchor strictly to `SGRNowPlayingCardFrameIn` (never `npbFrame` or `container.view.frame`) and crop/align `npbSnapshotView` to the inline card frame so no empty side margins or offset text leak during the morph.
- If the underlying scroll view state or tab selection changes programmatically while the player is open (e.g. a deep link switching tabs), `TabBar.x`'s tab-switch handler (`SGRSetTabBarMinimized(NO, YES)`) may expand the tab bar underneath the open player, so close transitions must re-read the live `SGRNowPlayingCardFrameIn` at dismiss time rather than caching the open-time rect.
