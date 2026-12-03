// Host unit tests for Redesigned/Kit/SGRStretchHeroMath.h and SGRSectionCollapseState.m.
// Run via ./run.sh.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <math.h>
#import <stdio.h>

#import "Redesigned/Kit/SGRStretchHeroMath.h"
#import "Redesigned/Kit/SGRSectionCollapseState.h"

static int gPassed = 0;
static int gFailed = 0;

static BOOL near(CGFloat a, CGFloat b) {
    return fabs(a - b) < 1e-6;
}

static BOOL rectNear(CGRect a, CGRect b) {
    return near(a.origin.x, b.origin.x) &&
           near(a.origin.y, b.origin.y) &&
           near(a.size.width, b.size.width) &&
           near(a.size.height, b.size.height);
}

#define CHECK(cond, desc) do { \
    if (cond) { \
        gPassed++; \
    } else { \
        gFailed++; \
        fprintf(stderr, "FAIL line %d (%s): %s\n", __LINE__, (desc), #cond); \
    } \
} while (0)

static void testStretchHeroMath(void) {
    const CGFloat W = 428.0;

    // 1. Album at rest (hostTop=0, offset=0, overhang=0)
    {
        const CGFloat restH = 384.0;
        CGFloat pull = SGRStretchHeroPull(0, 0, 0);
        CGRect frame = SGRStretchHeroFrame(W, restH, 0, pull);
        CGFloat stretch = SGRStretchHeroStretch(restH, restH, 0);
        BOOL needsPlace = SGRStretchHeroNeedsPlace(pull, restH, restH, 0);

        CHECK(near(pull, 0), "album rest pull");
        CHECK(rectNear(frame, CGRectMake(0, 0, 428, 384)), "album rest frame");
        CHECK(near(stretch, 0), "album rest stretch");
        CHECK(!needsPlace, "album rest needsPlace");
    }

    // 2. Album pulled 24pt and 127pt (proving adjustedContentInset.top is never subtracted)
    {
        const CGFloat restH = 384.0;
        CGFloat pull24 = SGRStretchHeroPull(0, -24, 0);
        CGRect frame24 = SGRStretchHeroFrame(W, restH, 0, pull24);
        CGFloat stretch24 = SGRStretchHeroStretch(frame24.size.height, restH, 0);
        BOOL needsPlace24 = SGRStretchHeroNeedsPlace(pull24, frame24.size.height, restH, 0);

        CHECK(near(pull24, 24), "album pull 24");
        CHECK(rectNear(frame24, CGRectMake(0, -24, 428, 408)), "album frame 24");
        CHECK(near(stretch24, 24), "album stretch 24");
        CHECK(needsPlace24, "album needsPlace 24");

        CGFloat pull127 = SGRStretchHeroPull(0, -127, 0);
        CGRect frame127 = SGRStretchHeroFrame(W, restH, 0, pull127);
        CGFloat stretch127 = SGRStretchHeroStretch(frame127.size.height, restH, 0);
        BOOL needsPlace127 = SGRStretchHeroNeedsPlace(pull127, frame127.size.height, restH, 0);

        CHECK(near(pull127, 127), "album pull 127");
        CHECK(rectNear(frame127, CGRectMake(0, -127, 428, 511)), "album frame 127");
        CHECK(near(stretch127, 127), "album stretch 127");
        CHECK(needsPlace127, "album needsPlace 127");
    }

    // 3. Album scrolled up (offset=+200)
    {
        const CGFloat restH = 384.0;
        CGFloat pull = SGRStretchHeroPull(0, 200, 0);
        CHECK(near(pull, 0), "album scrolled up pull");
        CHECK(!SGRStretchHeroNeedsPlace(pull, restH, restH, 0), "album scrolled up needsPlace at restHeight");
        CHECK(!SGRStretchHeroNeedsPlace(pull, restH + 0.5, restH, 0), "album scrolled up within 0.5pt tolerance");
        CHECK(SGRStretchHeroNeedsPlace(pull, 511, restH, 0), "album scrolled up recovering from stretched boundsHeight");
    }

    // 4. Artist with overhang=36, hostTop=0 (restHeight=480 -> rest total height=516)
    {
        const CGFloat restH = 480.0;
        const CGFloat overhang = 36.0;

        // Rest
        CGFloat pullRest = SGRStretchHeroPull(0, 0, overhang);
        CGRect frameRest = SGRStretchHeroFrame(W, restH, overhang, pullRest);
        CGFloat stretchRest = SGRStretchHeroStretch(restH + overhang, restH, overhang);
        BOOL needsRest = SGRStretchHeroNeedsPlace(pullRest, restH + overhang, restH, overhang);
        CHECK(near(pullRest, 0), "artist rest pull");
        CHECK(rectNear(frameRest, CGRectMake(0, -36, 428, 516)), "artist rest frame");
        CHECK(near(stretchRest, 0), "artist rest stretch");
        CHECK(!needsRest, "artist rest needsPlace");

        // Small pull (offset=-20, no dead zone)
        CGFloat pullSmall = SGRStretchHeroPull(0, -20, overhang);
        CGRect frameSmall = SGRStretchHeroFrame(W, restH, overhang, pullSmall);
        CGFloat stretchSmall = SGRStretchHeroStretch(frameSmall.size.height, restH, overhang);
        BOOL needsSmall = SGRStretchHeroNeedsPlace(pullSmall, frameSmall.size.height, restH, overhang);
        CHECK(near(pullSmall, 20), "artist small pull");
        CHECK(rectNear(frameSmall, CGRectMake(0, -56, 428, 536)), "artist small frame");
        CHECK(near(stretchSmall, 20), "artist small stretch");
        CHECK(needsSmall, "artist small needsPlace");

        // Large pull (offset=-120)
        CGFloat pullLarge = SGRStretchHeroPull(0, -120, overhang);
        CGRect frameLarge = SGRStretchHeroFrame(W, restH, overhang, pullLarge);
        CGFloat stretchLarge = SGRStretchHeroStretch(frameLarge.size.height, restH, overhang);
        CHECK(near(pullLarge, 120), "artist large pull");
        CHECK(rectNear(frameLarge, CGRectMake(0, -156, 428, 636)), "artist large frame");
        CHECK(near(stretchLarge, 120), "artist large stretch");

        // Scroll up (offset=+100)
        CGFloat pullUp = SGRStretchHeroPull(0, 100, overhang);
        CHECK(near(pullUp, 0), "artist scroll up pull");
        CHECK(!SGRStretchHeroNeedsPlace(pullUp, restH + overhang, restH, overhang), "artist scroll up needsPlace at restHeight+36");
        CHECK(SGRStretchHeroNeedsPlace(pullUp, 536, restH, overhang), "artist scroll up needsPlace recovering");
    }

    // 5. Artist with overhang=36, hostTop=36 (rest gap == overhang)
    {
        const CGFloat restH = 480.0;
        const CGFloat overhang = 36.0;
        const CGFloat hostTop = 36.0;

        CGFloat pullRest = SGRStretchHeroPull(hostTop, 0, overhang);
        CGRect frameRest = SGRStretchHeroFrame(W, restH, overhang, pullRest);
        CHECK(near(pullRest, 0), "artist hostTop=36 rest pull");
        CHECK(rectNear(frameRest, CGRectMake(0, -36, 428, 516)), "artist hostTop=36 rest frame");

        CGFloat pull20 = SGRStretchHeroPull(hostTop, -20, overhang);
        CGRect frame20 = SGRStretchHeroFrame(W, restH, overhang, pull20);
        CHECK(near(pull20, 20), "artist hostTop=36 pull 20");
        CHECK(near(frame20.origin.y, -56), "artist hostTop=36 frame y=-56");
    }

    // 6. Artist with overhang=36, hostTop=59 (Dynamic Island > overhang)
    {
        const CGFloat restH = 480.0;
        const CGFloat overhang = 36.0;
        const CGFloat hostTop = 59.0;

        CGFloat pullRest = SGRStretchHeroPull(hostTop, 0, overhang);
        CGRect frameRest = SGRStretchHeroFrame(W, restH, overhang, pullRest);
        CHECK(near(pullRest, 23), "artist hostTop=59 rest pull=23");
        CHECK(near(frameRest.origin.y, -59), "artist hostTop=59 frame y=-59 covers 59pt");
        CHECK(SGRStretchHeroNeedsPlace(pullRest, restH + overhang, restH, overhang), "artist hostTop=59 needsPlace");
    }

    // 7. Edge cases: restHeight < 1 -> stretch=0
    {
        CHECK(near(SGRStretchHeroStretch(200, 0, 0), 0), "stretch restHeight=0");
        CHECK(near(SGRStretchHeroStretch(200, 0.5, 36), 0), "stretch restHeight=0.5");
        CHECK(near(SGRStretchHeroStretch(200, -10, 0), 0), "stretch restHeight=-10");
    }
}

static void testSectionCollapseState(void) {
    // 1. Untracked section -> SGRSectionCollapseNone
    {
        SGRSectionCollapseTracker *t = [[SGRSectionCollapseTracker alloc] init];
        CHECK([t actionForSection:0] == SGRSectionCollapseNone, "untracked section 0");
        CHECK([t actionForSection:42] == SGRSectionCollapseNone, "untracked section 42");
        CHECK([t actionForSection:-1] == SGRSectionCollapseNone, "untracked negative section");
    }

    // 2. Single-item section dropped (totalItems=1) -> Full + coalescing
    {
        SGRSectionCollapseTracker *t = [[SGRSectionCollapseTracker alloc] init];
        BOOL changed1 = [t setItem:0 inSection:0 dropped:YES totalItems:1];
        CHECK(changed1, "single-item drop returns YES");
        CHECK([t actionForSection:0] == SGRSectionCollapseFull, "single-item drop -> Full");

        BOOL changed2 = [t setItem:0 inSection:0 dropped:YES totalItems:1];
        CHECK(!changed2, "single-item repeat drop coalesces (NO)");
        CHECK([t actionForSection:0] == SGRSectionCollapseFull, "single-item repeat remains Full");
    }

    // 3. Multi-item section (totalItems=3): non-mixed and mixed
    {
        // Non-mixed
        SGRSectionCollapseTracker *nonMixed = [[SGRSectionCollapseTracker alloc] init];
        nonMixed.collapseMixedSpacing = NO;
        CHECK(![nonMixed setItem:0 inSection:0 dropped:YES totalItems:3], "non-mixed drop 0 -> no change");
        CHECK([nonMixed actionForSection:0] == SGRSectionCollapseNone, "non-mixed drop 0 -> None");
        CHECK(![nonMixed setItem:1 inSection:0 dropped:YES totalItems:3], "non-mixed drop 1 -> no change");
        CHECK([nonMixed actionForSection:0] == SGRSectionCollapseNone, "non-mixed drop 1 -> None");
        CHECK([nonMixed setItem:2 inSection:0 dropped:YES totalItems:3], "non-mixed drop 2 -> YES");
        CHECK([nonMixed actionForSection:0] == SGRSectionCollapseFull, "non-mixed drop 2 -> Full");

        // Mixed
        SGRSectionCollapseTracker *mixed = [[SGRSectionCollapseTracker alloc] init];
        mixed.collapseMixedSpacing = YES;
        CHECK([mixed setItem:0 inSection:0 dropped:YES totalItems:3], "mixed drop 0 -> YES");
        CHECK([mixed actionForSection:0] == SGRSectionCollapseMixed, "mixed drop 0 -> Mixed");
        CHECK(![mixed setItem:1 inSection:0 dropped:YES totalItems:3], "mixed drop 1 -> NO");
        CHECK([mixed actionForSection:0] == SGRSectionCollapseMixed, "mixed drop 1 -> Mixed");
        CHECK([mixed setItem:2 inSection:0 dropped:YES totalItems:3], "mixed drop 2 -> YES");
        CHECK([mixed actionForSection:0] == SGRSectionCollapseFull, "mixed drop 2 -> Full");
    }

    // 4. Mixed Album footer (collapseMixedSpacing=YES, totalItems=5)
    {
        SGRSectionCollapseTracker *t = [[SGRSectionCollapseTracker alloc] init];
        t.collapseMixedSpacing = YES;

        CHECK(![t setItem:0 inSection:2 dropped:NO totalItems:5], "album kept 0");
        CHECK(![t setItem:1 inSection:2 dropped:NO totalItems:5], "album kept 1");
        CHECK([t setItem:2 inSection:2 dropped:YES totalItems:5], "album drop 2 -> YES");
        CHECK([t actionForSection:2] == SGRSectionCollapseMixed, "album drop 2 -> Mixed");
        CHECK(![t setItem:3 inSection:2 dropped:YES totalItems:5], "album drop 3 -> NO");
        CHECK([t actionForSection:2] == SGRSectionCollapseMixed, "album drop 3 -> Mixed");
        CHECK([t setItem:4 inSection:2 dropped:YES totalItems:5], "album drop trailing 4 -> YES");
        CHECK([t actionForSection:2] == SGRSectionCollapseMixedTrailing, "album drop trailing 4 -> MixedTrailing");
        CHECK([t setItem:4 inSection:2 dropped:NO totalItems:5], "album restore trailing 4 -> YES");
        CHECK([t actionForSection:2] == SGRSectionCollapseMixed, "album restore trailing 4 -> Mixed");
    }

    // 5. Non-mixed Artist (collapseMixedSpacing=NO, totalItems=4)
    {
        SGRSectionCollapseTracker *t = [[SGRSectionCollapseTracker alloc] init];
        t.collapseMixedSpacing = NO;

        CHECK(![t setItem:0 inSection:1 dropped:NO totalItems:4], "artist kept 0");
        CHECK(![t setItem:1 inSection:1 dropped:NO totalItems:4], "artist kept 1");
        CHECK(![t setItem:2 inSection:1 dropped:YES totalItems:4], "artist drop 2 -> NO");
        CHECK([t actionForSection:1] == SGRSectionCollapseNone, "artist drop 2 -> None");
        CHECK([t setItem:3 inSection:1 dropped:YES totalItems:4], "artist drop trailing 3 -> YES");
        CHECK([t actionForSection:1] == SGRSectionCollapseTrailingOnly, "artist drop trailing 3 -> TrailingOnly");
        CHECK(![t setItem:2 inSection:1 dropped:NO totalItems:4], "artist keep 2 while 3 dropped -> NO");
        CHECK([t actionForSection:1] == SGRSectionCollapseTrailingOnly, "artist still TrailingOnly");
        CHECK([t setItem:3 inSection:1 dropped:NO totalItems:4], "artist keep 3 -> YES");
        CHECK([t actionForSection:1] == SGRSectionCollapseNone, "artist all kept -> None");
    }

    // 6. Unknown totalItems=0
    {
        SGRSectionCollapseTracker *mixed = [[SGRSectionCollapseTracker alloc] init];
        mixed.collapseMixedSpacing = YES;
        CHECK([mixed setItem:0 inSection:0 dropped:YES totalItems:0], "unknown total drop -> YES");
        CHECK([mixed actionForSection:0] == SGRSectionCollapseFull, "unknown total dropped only -> Full");
        CHECK([mixed setItem:1 inSection:0 dropped:NO totalItems:0], "unknown total add kept (mixed) -> YES");
        CHECK([mixed actionForSection:0] == SGRSectionCollapseMixed, "unknown total add kept (mixed) -> Mixed");

        SGRSectionCollapseTracker *nonMixed = [[SGRSectionCollapseTracker alloc] init];
        nonMixed.collapseMixedSpacing = NO;
        CHECK([nonMixed setItem:0 inSection:0 dropped:YES totalItems:0], "unknown total non-mixed drop -> YES");
        CHECK([nonMixed actionForSection:0] == SGRSectionCollapseFull, "unknown total non-mixed dropped only -> Full");
        CHECK([nonMixed setItem:1 inSection:0 dropped:NO totalItems:0], "unknown total add kept (non-mixed) -> YES");
        CHECK([nonMixed actionForSection:0] == SGRSectionCollapseNone, "unknown total add kept (non-mixed) -> None");
    }

    // 7. Negative indices -> safe no-op returning NO
    {
        SGRSectionCollapseTracker *t = [[SGRSectionCollapseTracker alloc] init];
        CHECK(![t setItem:-1 inSection:0 dropped:YES totalItems:1], "negative item");
        CHECK(![t setItem:0 inSection:-1 dropped:YES totalItems:1], "negative section");
        CHECK(![t setItem:-2 inSection:-3 dropped:YES totalItems:1], "negative both");
        CHECK([t actionForSection:0] == SGRSectionCollapseNone, "section 0 untouched after negative item");
        CHECK([t actionForSection:-1] == SGRSectionCollapseNone, "negative section remains None");
    }

    // 8. reset clears state back to None
    {
        SGRSectionCollapseTracker *t = [[SGRSectionCollapseTracker alloc] init];
        CHECK([t setItem:0 inSection:0 dropped:YES totalItems:1], "before reset drop -> YES");
        CHECK([t actionForSection:0] == SGRSectionCollapseFull, "before reset -> Full");
        [t reset];
        CHECK([t actionForSection:0] == SGRSectionCollapseNone, "after reset -> None");
        CHECK([t setItem:0 inSection:0 dropped:YES totalItems:1], "after reset re-drop -> YES");
        CHECK([t actionForSection:0] == SGRSectionCollapseFull, "after reset re-drop -> Full");
    }

    // 9. Shrinking totalItems prunes stale indices above new count
    {
        SGRSectionCollapseTracker *t = [[SGRSectionCollapseTracker alloc] init];
        t.collapseMixedSpacing = NO;
        [t setItem:0 inSection:0 dropped:YES totalItems:4];
        [t setItem:1 inSection:0 dropped:YES totalItems:4];
        [t setItem:2 inSection:0 dropped:YES totalItems:4];
        [t setItem:3 inSection:0 dropped:YES totalItems:4];
        CHECK([t actionForSection:0] == SGRSectionCollapseFull, "shrink setup -> Full");
        // Reload shrinks section to 2 items where item 0 is kept and item 1 is dropped;
        // stale dropped indices 2 and 3 must be pruned so droppedCount (1) doesn't masquerade as Full.
        CHECK([t setItem:0 inSection:0 dropped:NO totalItems:2], "shrink item 0 kept -> action changes");
        CHECK([t actionForSection:0] == SGRSectionCollapseTrailingOnly, "shrink kept 0 + dropped 1 -> TrailingOnly");
        CHECK([t setItem:1 inSection:0 dropped:NO totalItems:2], "shrink item 1 kept -> action changes to None");
        CHECK([t actionForSection:0] == SGRSectionCollapseNone, "shrink all kept -> None (no stale indices)");
    }
}

int main(void) {
    @autoreleasepool {
        testStretchHeroMath();
        testSectionCollapseState();
    }
    printf("entity-stretch-footer: %d passed, %d failed\n", gPassed, gFailed);
    return gFailed ? 1 : 0;
}
