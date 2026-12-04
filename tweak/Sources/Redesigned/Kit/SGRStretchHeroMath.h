// Pure geometry helpers for SGRStretchHero's pull, frame, and stretch math.
// Kept free of UIKit so macOS host tests can compile and verify it directly.
#import <CoreGraphics/CoreGraphics.h>
#import <objc/objc.h>

// Pull distance past the hero's resting top position.
//
// `adjustedContentInset.top` is intentionally NOT added: PCFFTabLayoutViewController parks
// `containerScrollView` at `contentOffset.y == 0` at rest even when `adjustedContentInset.top > 0`,
// so adding `adjustedContentInset.top` would report a negative pull at rest or miss pulls near 0.
// Instead, `overscroll` measures negative `contentOffset.y` directly, and `gap` measures how far
// below `baseOverhang` the host's top sits in the list's visible viewport (`hostTopInList - contentOffset.y`).
static inline CGFloat SGRStretchHeroPull(CGFloat hostTopInList, CGFloat contentOffsetY, CGFloat baseOverhang) {
    CGFloat overscroll = contentOffsetY < 0 ? -contentOffsetY : 0;
    CGFloat topInViewport = hostTopInList - contentOffsetY;
    CGFloat gap = topInViewport - baseOverhang;
    if (gap < 0) gap = 0;
    return overscroll > gap ? overscroll : gap;
}

static inline CGRect SGRStretchHeroFrame(CGFloat width, CGFloat restHeight, CGFloat baseOverhang, CGFloat pull) {
    CGFloat extra = baseOverhang + pull;
    return CGRectMake(0, -extra, width, restHeight + extra);
}

static inline CGFloat SGRStretchHeroStretch(CGFloat boundsHeight, CGFloat restHeight, CGFloat baseOverhang) {
    if (restHeight < 1) return 0;
    CGFloat delta = boundsHeight - (restHeight + baseOverhang);
    return delta > 0 ? delta : 0;
}

static inline BOOL SGRStretchHeroNeedsPlace(CGFloat pull, CGFloat boundsHeight, CGFloat restHeight, CGFloat baseOverhang) {
    return pull > 0 || boundsHeight > (restHeight + baseOverhang) + 0.5;
}
