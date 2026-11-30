# 1. Anchor Footer Glyph Row Y via SGRPlayerGlyphRowY

Date: 2026-11-30

## Status
Accepted

## Context
With Spotify's `Labs > Agent button` enabled, `FooterElementsUnit` grows from 44pt to ~104pt to host the AI prompt bar beneath the glyph row, without exposing a stable identifier or fixed height for the bar. Measuring from `CGRectGetMidY(host.bounds)` drops the redesigned Lyrics glyph onto the prompt bar and lets `SGRPlayerPlaceVolume` overlap the footer glyphs; shifting the inner glyph row upward inside `FooterElementsUnit` would push controls into `y < 0` outside `host.bounds` and break UIKit hit-testing.

## Decision
Resolve the glyph row's vertical midpoint (`rowY`) in `FooterElementsUnit` from Spotify's own visible, non-zero-height descendant controls in priority order (`QueueButtonNowPlaying` → Connect glyph → Connect holder, falling back to `middleY`), laying out any outer `UIStackView` before the inner horizontal `UIStackView`. Store only anchor-derived values on `host` via an associated `NSNumber` (clearing it to `nil` on fallback) and expose it through `SGRPlayerGlyphRowY(UIView *row)` in `Player.h`, defaulting to `CGRectGetMidY(row.bounds)` for callers such as `DJPlayer.x`.

## Consequences
Positive:
- Decoupled from Spotify's private Agent prompt bar classes and heights.
- Works during off-window pre-layout and when `QueueButtonNowPlaying` is hidden or absent.
- Gives `SGRPlayerPlaceVolume` accurate clearance above the glyphs without regressing 44pt footers or AI DJ.

Negative (required, at least one):
- Assumes `SGRPlayerTranslateArranged` translates glyph holders horizontally only; any future vertical transform on `queue` or Connect would feed back into `rowY`.
- Introduces an associated-object state handoff between `FooterElementsUnit` and `SGRPlayerLowerRow` / `SGRPlayerPlaceVolume`.
