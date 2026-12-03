# 2. Center PlaybackControls Between Duration and Glyph Row With 12pt Bottom Clamp

Date: 2026-11-30

## Status
Accepted

## Context
`SGRPlayerLowerRow` lowers `FooterElementsUnit` toward `target` and previously shifted `PlaybackControlsElementsUnit` down by a fixed `move * 0.3`. With the taller Agent-bar footer, the larger downward shift opens a disproportionately wide gap below `PlaybackControls` when Volume is off and can push the Agent bar off-screen on compact/home-button displays. Lifting the footer back to the 44pt safe-area line would leave an unwanted empty bottom band beneath the Agent bar on Face ID screens.

## Decision
Keep the Agent bar's tight bottom placement while clamping `move` with `floor((height - 12) - bottom)` so `FooterElementsUnit`'s drawn bottom stays at least 12pt above the screen bottom. When `SGRVolumeRow` is off or does not fit, center `PlaybackControlsElementsUnit` midway between the bottom of `DurationElementUnit` (matched regardless of alpha so lyrics auto-hide does not shift controls while fading) and `SGRPlayerGlyphRowY(row) - 14`, leaving AI DJ (`DJMHeadUnitViewController`) on the existing `kControlsShare` fallback.

## Consequences
Positive:
- Produces equal vertical gaps above and below `PlaybackControls` across standard 44pt and tall Agent-bar footers without adding an empty band at the bottom.
- Prevents bottom-edge clipping on compact/home-button screens and layout jumps during lyrics auto-hide.
- Preserves AI DJ footer spacing unchanged.

Negative (required, at least one):
- Spotify's internal gap between the glyph row and the Agent prompt bar remains whatever Spotify lays out rather than matching the gaps around `PlaybackControls`.
- Duration lookup relies on Spotify's unit class name continuing to contain `DurationElementUnit` (and controls containing `PlaybackControlsElementsUnit`).
