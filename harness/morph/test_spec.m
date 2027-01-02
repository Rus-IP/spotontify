#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <math.h>
#import <stdio.h>
#import <stdlib.h>

#import "Redesigned/Player/Morph/SGRMorphSpec.h"

static int gFailures = 0;

#define CHECK(cond, fmt, ...) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: " fmt "\n", __func__, __LINE__, ##__VA_ARGS__); \
        gFailures++; \
    } \
} while (0)

#define CHECK_NEAR(actual, expected, tol, fmt, ...) do { \
    CGFloat _a = (actual); \
    CGFloat _e = (expected); \
    if (!isfinite(_a) || fabs(_a - _e) > (tol)) { \
        fprintf(stderr, "FAIL [%s:%d]: " fmt " (actual=%.6f expected=%.6f tol=%.6f)\n", \
                __func__, __LINE__, ##__VA_ARGS__, (double)_a, (double)_e, (double)(tol)); \
        gFailures++; \
    } \
} while (0)

static SGRMorphEndpoints makeReferenceEndpoints(BOOL compact, BOOL animatedArtwork, BOOL hasJamStrip) {
    SGRMorphEndpoints ep;
    ep.containerBounds = CGRectMake(0, 0, 428, 926);
    if (compact) {
        ep.cardRect = CGRectMake(82, 838, 264, 48);
        ep.barArtworkRect = CGRectMake(92, 845, 34, 34);
    } else {
        ep.cardRect = CGRectMake(20, 776, 388, 52);
        ep.barArtworkRect = CGRectMake(28, 782, 40, 40);
    }
    ep.cardRadius = MIN(24.0, ep.cardRect.size.height * 0.5);
    ep.screenRadius = kSGRMorphScreenRadiusFallback;
    ep.barArtworkRadius = ep.barArtworkRect.size.width * 0.5;
    ep.safeAreaTop = 59.0;
    ep.coverScale = 1.0;
    ep.playerCoverRect = SGRMorphFallbackPlayerCoverRect(ep.containerBounds, ep.safeAreaTop, ep.coverScale);
    ep.playerCoverRadius = 12.0;
    ep.compact = compact;
    ep.animatedArtwork = animatedArtwork;
    ep.hasJamStrip = hasJamStrip;
    return ep;
}

static void test_spring_parameters(void) {
    SGRMorphSpringParams open = SGRMorphOpenSpring();
    CHECK_NEAR(open.response, 0.32, 1e-6, "open response");
    CHECK_NEAR(open.dampingFraction, 0.88, 1e-6, "open dampingFraction");
    CHECK_NEAR(open.visualSettleDuration, 0.36, 1e-6, "open visualSettleDuration");
    CHECK_NEAR(open.stiffness, 385.53, 0.5, "open stiffness");
    CHECK_NEAR(open.damping, 34.55, 0.5, "open damping");
    CHECK_NEAR(open.initialVelocity, 0.0, 1e-6, "open initialVelocity");

    CHECK_NEAR(SGRMorphSpringValueAt(open, 0.0), 0.0, 1e-9, "p(0) == 0");

    // Monotonic on the rising leg up to first crossing of 1.0, and peakOvershoot < 0.005.
    CGFloat prev = 0.0;
    BOOL crossedOne = NO;
    for (int i = 1; i <= 360; i++) {
        CGFloat t = i * 0.001;
        CGFloat v = SGRMorphSpringValueAt(open, t);
        CHECK(isfinite(v), "spring value finite at t=%.3f", t);
        if (!crossedOne) {
            if (v >= 1.0) {
                crossedOne = YES;
            } else {
                CHECK(v >= prev - 1e-9, "spring monotonic before crossing 1.0 at t=%.3f", t);
            }
        }
        prev = v;
    }

    CGFloat peak = SGRMorphSpringPeakOvershoot(open);
    CHECK(peak >= 0.0 && peak < 0.005, "open peakOvershoot < 0.005 (got %.6f)", (double)peak);

    // Exact analytical progress checkpoints for (response=0.32, zeta=0.88):
    // t(0.75) ~= 0.1232 s, t(0.92) ~= 0.1786 s, p(0.138) ~= 0.8103, p(0.215) ~= 0.9693, p(0.36) > 0.99.
    CGFloat t75 = SGRMorphSpringTimeForProgress(open, 0.75);
    CGFloat t92 = SGRMorphSpringTimeForProgress(open, 0.92);
    CHECK_NEAR(t75, 0.1232, 0.005, "t(0.75)");
    CHECK_NEAR(t92, 0.1786, 0.005, "t(0.92)");
    CHECK_NEAR(SGRMorphSpringValueAt(open, t75), 0.75, 0.002, "p(t75)");
    CHECK_NEAR(SGRMorphSpringValueAt(open, t92), 0.92, 0.002, "p(t92)");
    CHECK_NEAR(SGRMorphSpringValueAt(open, 0.138), 0.8103, 0.01, "p(0.138)");
    CHECK_NEAR(SGRMorphSpringValueAt(open, 0.215), 0.9693, 0.01, "p(0.215)");
    CHECK(SGRMorphSpringValueAt(open, 0.36) > 0.99, "p(0.36) > 0.99");

    // Verify closed-form SGRMorphSpringPeakOvershoot matches dense numerical sampling within 1e-5
    // across underdamped, critically damped, and overdamped springs.
    struct { CGFloat r; CGFloat z; CGFloat v0; } peakCases[] = {
        { 0.31, 0.78, 0.0 },
        { 0.31, 0.78, 5.0 },
        { 0.31, 0.78, 30.0 },
        { 0.32, 0.88, 0.0 },
        { 0.32, 0.88, 30.0 },
        { 0.30, 1.00, 0.0 },
        { 0.30, 1.00, 30.0 },
        { 0.30, 1.25, 0.0 },
        { 0.30, 1.25, 40.0 },
        { 0.30, 1.25, 60.0 },
    };
    for (size_t c = 0; c < sizeof(peakCases) / sizeof(peakCases[0]); c++) {
        SGRMorphSpringParams sp = SGRMorphSpringMake(peakCases[c].r, peakCases[c].z, peakCases[c].v0, 0.5);
        CGFloat analyticPeak = SGRMorphSpringPeakOvershoot(sp);
        CGFloat numericPeak = 0.0;
        for (int i = 1; i <= 20000; i++) {
            CGFloat overVal = SGRMorphSpringValueAt(sp, i * 0.0001) - 1.0;
            if (overVal > numericPeak) numericPeak = overVal;
        }
        CHECK_NEAR(analyticPeak, numericPeak, 1e-5,
                   "closed-form peak overshoot (r=%.2f z=%.2f v0=%.1f)",
                   (double)peakCases[c].r, (double)peakCases[c].z, (double)peakCases[c].v0);
    }

    // Verify critically damped and overdamped branches also behave cleanly.
    SGRMorphSpringParams crit = SGRMorphSpringMake(0.30, 1.0, 0.0, 0.40);
    CHECK_NEAR(SGRMorphSpringValueAt(crit, 0.0), 0.0, 1e-9, "crit p(0)");
    CHECK(SGRMorphSpringPeakOvershoot(crit) < 1e-5, "crit zero overshoot");
    CHECK(SGRMorphSpringValueAt(crit, 0.40) > 0.98, "crit settles");

    SGRMorphSpringParams over = SGRMorphSpringMake(0.30, 1.25, 0.0, 0.50);
    CHECK_NEAR(SGRMorphSpringValueAt(over, 0.0), 0.0, 1e-9, "over p(0)");
    CHECK(SGRMorphSpringPeakOvershoot(over) < 1e-5, "over zero overshoot");
    CHECK(SGRMorphSpringValueAt(over, 0.50) > 0.95, "over settles");
}

static void test_spatial_to_wallclock_conversion(void) {
    SGRMorphSpringParams open = SGRMorphOpenSpring();
    SGRMorphWindow backdropWin = SGRMorphOpenBackdropWindow();
    SGRMorphKeyframeRange range = SGRMorphWindowToRelativeTime(backdropWin, open, 0.85);

    // Must invert spatial p=0.08..0.46 into wall-clock relative time (NOT raw 0.08..0.46).
    CHECK(range.relativeStart >= 0.005 && range.relativeStart <= 0.05,
          "backdrop relativeStart in [0.005, 0.05] (got %.4f)", (double)range.relativeStart);
    CHECK(range.relativeDuration >= 0.04 && range.relativeDuration <= 0.12,
          "backdrop relativeDuration in [0.04, 0.12] (got %.4f)", (double)range.relativeDuration);
    CHECK(range.relativeStart + range.relativeDuration <= 1.0, "relative range <= 1.0");

    // Degenerate uikitSettleDuration <= 0 must clamp safely into [0, 1].
    SGRMorphKeyframeRange zeroDur = SGRMorphWindowToRelativeTime(backdropWin, open, 0.0);
    CHECK(isfinite(zeroDur.relativeStart) && isfinite(zeroDur.relativeDuration), "zero settle finite");
    CHECK(zeroDur.relativeStart >= 0.0 && zeroDur.relativeStart <= 1.0, "zero settle start in [0,1]");
    CHECK(zeroDur.relativeDuration >= 0.0 && zeroDur.relativeStart + zeroDur.relativeDuration <= 1.0, "zero settle bounds");

    SGRMorphKeyframeRange negDur = SGRMorphWindowToRelativeTime(backdropWin, open, -0.5);
    CHECK(negDur.relativeStart >= 0.0 && negDur.relativeDuration >= 0.0 && negDur.relativeStart + negDur.relativeDuration <= 1.0,
          "negative settle bounds");

    SGRMorphKeyframeRange wallZero = SGRMorphWallClockToRelativeTime(SGRMorphCloseBackdropWindowSec(), 0.0);
    CHECK(wallZero.relativeStart >= 0.0 && wallZero.relativeDuration >= 0.0 && wallZero.relativeStart + wallZero.relativeDuration <= 1.0,
          "wall clock zero settle bounds");

    SGRMorphKeyframeRange wallClose = SGRMorphWallClockToRelativeTime(SGRMorphCloseBarWindowSec(), 1.0);
    CHECK_NEAR(wallClose.relativeStart, 0.10, 1e-6, "close bar wall start");
    CHECK_NEAR(wallClose.relativeDuration, 0.12, 1e-6, "close bar wall dur");

    SGRMorphWindow closeScrim = SGRMorphCloseScrimWindowSec();
    CHECK_NEAR(closeScrim.start, 0.00, 1e-6, "close scrim start");
    CHECK_NEAR(closeScrim.end, 0.16, 1e-6, "close scrim end");
    SGRMorphKeyframeRange relCloseScrim = SGRMorphWallClockToRelativeTime(closeScrim, 0.80);
    CHECK_NEAR(relCloseScrim.relativeStart, 0.00, 1e-6, "close scrim rel start");
    CHECK_NEAR(relCloseScrim.relativeDuration, 0.20, 1e-6, "close scrim rel dur");

    SGRMorphWindow closePlayer = SGRMorphClosePlayerWindowSec();
    CHECK_NEAR(closePlayer.start, 0.00, 1e-6, "close player start");
    CHECK_NEAR(closePlayer.end, 0.09, 1e-6, "close player end");
    SGRMorphKeyframeRange relClosePlayer = SGRMorphWallClockToRelativeTime(closePlayer, 0.90);
    CHECK_NEAR(relClosePlayer.relativeStart, 0.00, 1e-6, "close player rel start");
    CHECK_NEAR(relClosePlayer.relativeDuration, 0.10, 1e-6, "close player rel dur");

    SGRMorphWindow openShadow = SGRMorphOpenCoverShadowWindow();
    CHECK_NEAR(openShadow.start, 0.45, 1e-6, "open cover shadow start");
    CHECK_NEAR(openShadow.end, 0.92, 1e-6, "open cover shadow end");

    SGRMorphWindow closeShadow = SGRMorphCloseCoverShadowWindowSec();
    CHECK_NEAR(closeShadow.start, 0.00, 1e-6, "close cover shadow start");
    CHECK_NEAR(closeShadow.end, 0.10, 1e-6, "close cover shadow end");

    // Mid-drag release at fromP = 0.85: barContent and backdrop (0.08..0.46) are already past.
    SGRMorphWindow remBar = SGRMorphRemainingOpenWindow(SGRMorphOpenBarWindow(), 0.85);
    CHECK_NEAR(remBar.start, 0.0, 1e-6, "remaining bar start");
    CHECK_NEAR(remBar.end, 0.0, 1e-6, "remaining bar end");
    SGRMorphKeyframeRange remBarTime = SGRMorphWindowToRelativeTime(remBar, open, 0.85);
    CHECK(remBarTime.relativeStart >= 0.0 && remBarTime.relativeDuration >= 0.0 && remBarTime.relativeStart + remBarTime.relativeDuration <= 1.0,
          "remaining bar relative time valid");

    SGRMorphWindow remBackdropDone = SGRMorphRemainingOpenWindow(backdropWin, 0.85);
    CHECK_NEAR(remBackdropDone.start, 0.0, 1e-6, "remaining backdrop done start");
    CHECK_NEAR(remBackdropDone.end, 0.0, 1e-6, "remaining backdrop done end");

    // Mid-drag release at fromP = 0.30: backdrop (0.08..0.46) is mid-window.
    SGRMorphWindow remBackdrop = SGRMorphRemainingOpenWindow(backdropWin, 0.30);
    CHECK_NEAR(remBackdrop.start, 0.0, 1e-6, "remaining backdrop start");
    CHECK_NEAR(remBackdrop.end, (0.46 - 0.30) / (1.0 - 0.30), 1e-5, "remaining backdrop end");
    SGRMorphKeyframeRange remBackdropTime = SGRMorphWindowToRelativeTime(remBackdrop, open, 0.85);
    CHECK_NEAR(remBackdropTime.relativeStart, 0.0, 1e-6, "remaining backdrop rel start");
    CHECK(remBackdropTime.relativeDuration > 0.0 && remBackdropTime.relativeStart + remBackdropTime.relativeDuration <= 1.0,
          "remaining backdrop rel dur");
}

static void test_close_overshoot_and_velocity_clamping(void) {
    SGRMorphSpringParams sizeSpring = SGRMorphCloseSizeSpring();
    CHECK_NEAR(sizeSpring.response, 0.35, 1e-6, "close size response");
    CHECK_NEAR(sizeSpring.dampingFraction, 0.90, 1e-6, "close size zeta");
    CHECK_NEAR(sizeSpring.visualSettleDuration, 0.48, 1e-6, "close size cutoff");

    SGRMorphSpringParams cancelSpring = SGRMorphCancelSpring();
    CHECK_NEAR(cancelSpring.response, 0.28, 1e-6, "cancel response");
    CHECK_NEAR(cancelSpring.dampingFraction, 0.90, 1e-6, "cancel zeta");
    CHECK_NEAR(cancelSpring.visualSettleDuration, 0.32, 1e-6, "cancel cutoff");

    // Tap dismiss (v = 0)
    SGRMorphSpringParams tap = SGRMorphClosePositionSpring(0.0, 350.0, NO);
    CHECK_NEAR(tap.response, 0.32, 1e-6, "tap response");
    CHECK_NEAR(tap.dampingFraction, 0.84, 1e-6, "tap zeta");
    CHECK_NEAR(tap.initialVelocity, 0.0, 1e-6, "tap v0");
    CGFloat tapOvershootPt = SGRMorphSpringPeakOvershoot(tap) * 350.0;
    CHECK(tapOvershootPt >= 0.0 && tapOvershootPt <= 6.0,
          "tap overshoot <= 6pt over 350pt (got %.3f)", (double)tapOvershootPt);

    // Swipe release expanded (v = 3200, dist = 550)
    SGRMorphSpringParams swipeExp = SGRMorphClosePositionSpring(3200.0, 550.0, NO);
    CHECK_NEAR(swipeExp.response, 0.31, 1e-6, "swipe expanded response");
    CHECK_NEAR(swipeExp.dampingFraction, 0.78, 1e-6, "swipe expanded zeta");
    CGFloat expOvershootPt = SGRMorphSpringPeakOvershoot(swipeExp) * 550.0;
    CHECK(expOvershootPt >= 8.0 && expOvershootPt <= 15.0,
          "expanded swipe overshoot in [8, 15]pt (got %.3f)", (double)expOvershootPt);

    // Swipe release compact (v = 3200, dist = 550)
    SGRMorphSpringParams swipeCmp = SGRMorphClosePositionSpring(3200.0, 550.0, YES);
    CHECK_NEAR(swipeCmp.response, 0.31, 1e-6, "swipe compact response");
    CHECK(swipeCmp.dampingFraction >= 0.78 && swipeCmp.dampingFraction < 1.0, "swipe compact valid zeta");
    CGFloat cmpOvershootPt = SGRMorphSpringPeakOvershoot(swipeCmp) * 550.0;
    CHECK(cmpOvershootPt >= 4.0 && cmpOvershootPt <= 8.0,
          "compact swipe overshoot in [4, 8]pt (got %.3f)", (double)cmpOvershootPt);

    // Extreme inputs: v = 50000, v = -4000, dist = 0, NaN
    SGRMorphSpringParams hugeExp = SGRMorphClosePositionSpring(50000.0, 550.0, NO);
    CHECK(isfinite(hugeExp.stiffness) && isfinite(hugeExp.damping) && isfinite(hugeExp.initialVelocity), "huge expanded finite");
    CHECK(SGRMorphSpringPeakOvershoot(hugeExp) * 550.0 <= 15.0 + 1e-3,
          "huge expanded overshoot <= 15pt (got %.3f)", (double)(SGRMorphSpringPeakOvershoot(hugeExp) * 550.0));

    SGRMorphSpringParams hugeCmp = SGRMorphClosePositionSpring(50000.0, 550.0, YES);
    CHECK(isfinite(hugeCmp.initialVelocity), "huge compact finite");
    CHECK(SGRMorphSpringPeakOvershoot(hugeCmp) * 550.0 <= 8.0 + 1e-3,
          "huge compact overshoot <= 8pt (got %.3f)", (double)(SGRMorphSpringPeakOvershoot(hugeCmp) * 550.0));

    SGRMorphSpringParams negVel = SGRMorphClosePositionSpring(-4000.0, 550.0, NO);
    CHECK(isfinite(negVel.initialVelocity) && negVel.initialVelocity >= 0.0, "negative velocity clamped");
    CHECK(SGRMorphSpringPeakOvershoot(negVel) * 550.0 <= 15.0 + 1e-3, "negative velocity overshoot <= 15pt");

    SGRMorphSpringParams zeroDist = SGRMorphClosePositionSpring(3200.0, 0.0, NO);
    CHECK(isfinite(zeroDist.stiffness) && isfinite(zeroDist.damping) && isfinite(zeroDist.initialVelocity), "zero dist finite");
    CHECK_NEAR(zeroDist.initialVelocity, 0.0, 1e-6, "zero dist initialVelocity 0");

    SGRMorphSpringParams nanInputs = SGRMorphClosePositionSpring(NAN, NAN, YES);
    CHECK(isfinite(nanInputs.stiffness) && isfinite(nanInputs.damping) && isfinite(nanInputs.initialVelocity), "NaN inputs finite");
}

static void test_evaluate_open_expanded_and_compact(void) {
    for (int compact = 0; compact <= 1; compact++) {
        SGRMorphEndpoints ep = makeReferenceEndpoints((BOOL)compact, NO, YES);

        CGRect expectedBarArtworkLocal = CGRectOffset(ep.barArtworkRect, -ep.cardRect.origin.x, -ep.cardRect.origin.y);
        CGRect expectedPlayerCoverLocal = CGRectOffset(ep.playerCoverRect, -ep.containerBounds.origin.x, -ep.containerBounds.origin.y);

        SGRMorphFrameState s0 = SGRMorphEvaluateOpen(ep, 0.0);
        CHECK(CGRectEqualToRect(s0.sheetRect, ep.cardRect), "p=0 sheetRect");
        CHECK_NEAR(s0.sheetCornerRadius, ep.cardRadius, 1e-6, "p=0 sheetCornerRadius");
        CHECK(CGRectEqualToRect(s0.coverRect, expectedBarArtworkLocal), "p=0 sheet-local coverRect");
        CHECK_NEAR(s0.coverCornerRadius, ep.barArtworkRadius, 1e-6, "p=0 coverRadius");
        CHECK_NEAR(s0.coverAlpha, 1.0, 1e-6, "p=0 coverAlpha");
        CHECK_NEAR(s0.coverShadowAlpha, 0.0, 1e-6, "p=0 coverShadowAlpha");
        CHECK_NEAR(s0.scrimAlpha, 0.0, 1e-6, "p=0 scrim");
        CHECK_NEAR(s0.barContentAlpha, 1.0, 1e-6, "p=0 barContent");
        CHECK_NEAR(s0.backdropAlpha, 0.0, 1e-6, "p=0 backdrop");
        CHECK_NEAR(s0.playerAlpha, 0.0, 1e-6, "p=0 player");
        CHECK_NEAR(s0.jamStripAlpha, 1.0, 1e-6, "p=0 jamStrip");
        CHECK(s0.glassActive == YES, "p=0 glassActive");

        SGRMorphFrameState s45 = SGRMorphEvaluateOpen(ep, 0.45);
        CHECK_NEAR(s45.coverShadowAlpha, 0.0, 1e-6, "p=0.45 coverShadowAlpha == 0");
        CHECK_NEAR(s45.playerAlpha, 0.0, 1e-6, "p=0.45 player == 0 before 0.48");
        CHECK_NEAR(s45.barContentAlpha, 0.0, 1e-6, "p=0.45 barContent already gone");
        CHECK(s45.backdropAlpha > 0.99 && s45.backdropAlpha <= 1.0, "p=0.45 backdrop nearly opaque");

        SGRMorphFrameState s5 = SGRMorphEvaluateOpen(ep, 0.5);
        CHECK_NEAR(s5.backdropAlpha, 1.0, 1e-6, "p=0.5 backdrop opaque before player reveal");
        CHECK(s5.playerAlpha > 0.0 && s5.playerAlpha < 0.05, "p=0.5 player starting Apple Music reveal");
        CHECK(s5.playerScale > 0.90 && s5.playerScale < 0.96, "p=0.5 playerScale mid-glide");
        CHECK(s5.playerOffsetY < 0.0, "p=0.5 playerOffsetY gliding up into sheet");
        CHECK_NEAR(s5.scrimAlpha, 0.185, 1e-4, "p=0.5 scrim");
        CHECK_NEAR(s5.jamStripAlpha, 0.0, 1e-6, "p=0.5 jamStrip gone");
        CHECK(s5.coverShadowAlpha > 0.0 && s5.coverShadowAlpha < 0.1, "p=0.5 coverShadowAlpha rising");
        CHECK(s5.glassActive == NO, "p=0.5 glassActive == NO once backdrop opaque");

        SGRMorphFrameState s80 = SGRMorphEvaluateOpen(ep, 0.80);
        CHECK_NEAR(s80.backdropAlpha, 1.0, 1e-6, "p=0.80 backdrop stays opaque");
        CHECK(s80.playerAlpha > 0.8 && s80.playerAlpha < 1.0, "p=0.80 player nearly opaque (Apple Music timing)");
        CHECK(s80.coverShadowAlpha > 0.7 && s80.coverShadowAlpha < 1.0, "p=0.80 coverShadowAlpha mid-rise");
        CHECK(s80.sheetRect.origin.y + s80.coverRect.origin.y > 108.0, "p=0.80 cover clears header in container space");
        CHECK(s80.coverRect.origin.y > 100.0 && s80.coverRect.origin.y < ep.playerCoverRect.origin.y,
              "p=0.80 sheet-local coverRect interpolates cleanly");
        CHECK_NEAR(s80.barContentAlpha, 0.0, 1e-6, "p=0.80 barContent gone");

        SGRMorphFrameState s92 = SGRMorphEvaluateOpen(ep, 0.92);
        CHECK_NEAR(s92.coverShadowAlpha, 1.0, 1e-6, "p=0.92 coverShadowAlpha == 1.0");

        SGRMorphFrameState s1 = SGRMorphEvaluateOpen(ep, 1.0);
        CHECK(CGRectEqualToRect(s1.sheetRect, ep.containerBounds), "p=1 sheetRect");
        CHECK_NEAR(s1.sheetCornerRadius, ep.screenRadius, 1e-6, "p=1 sheetCornerRadius");
        CHECK(CGRectEqualToRect(s1.coverRect, expectedPlayerCoverLocal), "p=1 sheet-local coverRect");
        CHECK_NEAR(s1.coverShadowAlpha, 1.0, 1e-6, "p=1 coverShadowAlpha == 1.0");
        CHECK_NEAR(s1.scrimAlpha, 0.37, 1e-6, "p=1 scrim");
        CHECK_NEAR(s1.barContentAlpha, 0.0, 1e-6, "p=1 barContent");
        CHECK_NEAR(s1.backdropAlpha, 1.0, 1e-6, "p=1 backdrop");
        CHECK_NEAR(s1.playerAlpha, 1.0, 1e-6, "p=1 player");
        CHECK(s1.glassActive == NO, "p=1 glassActive == NO");

        // Consistency: open p=1.0 coverRect matches dragDown fraction=0.0 coverRect.
        SGRMorphFrameState d0 = SGRMorphEvaluateDragDown(ep, 0.0);
        CHECK(CGRectEqualToRect(s1.coverRect, d0.coverRect), "open p=1 coverRect == dragDown 0 coverRect");
    }

    // Animated artwork fades coverAlpha 1 -> 0 across 0.15..0.48 (meeting player fade-in at 0.48),
    // leaving coverShadowAlpha == 0 throughout.
    SGRMorphEndpoints animEp = makeReferenceEndpoints(NO, YES, NO);
    CHECK_NEAR(SGRMorphEvaluateOpen(animEp, 0.00).coverAlpha, 1.0, 1e-6, "anim cover p=0.00");
    CHECK_NEAR(SGRMorphEvaluateOpen(animEp, 0.00).coverShadowAlpha, 0.0, 1e-6, "anim shadow p=0.00");
    CHECK_NEAR(SGRMorphEvaluateOpen(animEp, 0.15).coverAlpha, 1.0, 1e-6, "anim cover p=0.15");
    CGFloat midCover = SGRMorphEvaluateOpen(animEp, 0.315).coverAlpha;
    CHECK(midCover > 0.0 && midCover < 1.0, "anim cover p=0.315 mid-fade");
    CHECK_NEAR(SGRMorphEvaluateOpen(animEp, 0.46).coverShadowAlpha, 0.0, 1e-6, "anim shadow p=0.46");
    CHECK_NEAR(SGRMorphEvaluateOpen(animEp, 0.48).coverAlpha, 0.0, 1e-6, "anim cover gone at player fade-in");
    CHECK_NEAR(SGRMorphEvaluateOpen(animEp, 0.60).coverShadowAlpha, 0.0, 1e-6, "anim shadow p=0.60");
    CHECK_NEAR(SGRMorphEvaluateOpen(animEp, 1.00).coverAlpha, 0.0, 1e-6, "anim cover p=1.00");
    CHECK_NEAR(SGRMorphEvaluateOpen(animEp, 1.00).coverShadowAlpha, 0.0, 1e-6, "anim shadow p=1.00");
    CHECK_NEAR(SGRMorphEvaluateOpen(animEp, 0.00).jamStripAlpha, 0.0, 1e-6, "no jam strip -> alpha 0");

    // Jam strip fades 1 -> 0 across 0.00..0.25.
    SGRMorphEndpoints jamEp = makeReferenceEndpoints(NO, NO, YES);
    CHECK_NEAR(SGRMorphEvaluateOpen(jamEp, 0.00).jamStripAlpha, 1.0, 1e-6, "jam p=0.00");
    CGFloat midJam = SGRMorphEvaluateOpen(jamEp, 0.125).jamStripAlpha;
    CHECK_NEAR(midJam, 0.5, 1e-6, "jam p=0.125");
    CHECK_NEAR(SGRMorphEvaluateOpen(jamEp, 0.25).jamStripAlpha, 0.0, 1e-6, "jam p=0.25");
}

static void test_evaluate_drag_down(void) {
    SGRMorphEndpoints ep = makeReferenceEndpoints(NO, NO, NO);

    SGRMorphFrameState d0 = SGRMorphEvaluateDragDown(ep, 0.0);
    CHECK_NEAR(d0.sheetRect.size.width, ep.containerBounds.size.width, 1e-6, "drag 0 width");
    CHECK_NEAR(d0.sheetRect.origin.y, 0.0, 1e-6, "drag 0 y");
    CHECK_NEAR(d0.sheetCornerRadius, ep.screenRadius, 1e-6, "drag 0 radius");
    CHECK_NEAR(d0.scrimAlpha, kSGRMorphScrimMaxAlpha, 1e-6, "drag 0 scrim");
    CHECK(CGRectEqualToRect(d0.coverRect, ep.playerCoverRect), "drag 0 cover locked");
    CHECK_NEAR(d0.playerAlpha, 1.0, 1e-6, "drag 0 playerAlpha");
    CHECK_NEAR(d0.backdropAlpha, 1.0, 1e-6, "drag 0 backdropAlpha");
    CHECK_NEAR(d0.coverShadowAlpha, 1.0, 1e-6, "drag 0 coverShadowAlpha");

    SGRMorphFrameState d30 = SGRMorphEvaluateDragDown(ep, 0.30);
    CHECK_NEAR(d30.sheetRect.size.width, ep.containerBounds.size.width, 1e-6, "drag 0.3 width");
    CHECK_NEAR(d30.sheetRect.origin.y, 0.30 * ep.cardRect.origin.y, 1e-4, "drag 0.3 y");
    CHECK_NEAR(d30.sheetCornerRadius, kSGRMorphDragCornerRadius, 1e-6, "drag 0.3 radius == 44");
    CHECK(d30.scrimAlpha < kSGRMorphScrimMaxAlpha && d30.scrimAlpha > kSGRMorphDragScrimMinAlpha, "drag 0.3 scrim mid");
    CHECK(CGRectEqualToRect(d30.coverRect, ep.playerCoverRect), "drag 0.3 cover locked");
    CHECK_NEAR(d30.coverShadowAlpha, 1.0, 1e-6, "drag 0.3 coverShadowAlpha");

    SGRMorphFrameState d50 = SGRMorphEvaluateDragDown(ep, 0.50);
    CHECK_NEAR(d50.scrimAlpha, kSGRMorphDragScrimMinAlpha, 1e-6, "drag 0.5 scrim == 0.25");
    CHECK_NEAR(d50.sheetCornerRadius, kSGRMorphDragCornerRadius, 1e-6, "drag 0.5 radius stays 44");

    SGRMorphFrameState d1 = SGRMorphEvaluateDragDown(ep, 1.5); // over-dragged fraction clamps at 1.0
    CHECK_NEAR(d1.sheetRect.size.width, ep.containerBounds.size.width, 1e-6, "drag 1.5 width");
    CHECK_NEAR(d1.sheetRect.origin.y, ep.cardRect.origin.y, 1e-6, "drag 1.5 y clamped");
    CHECK_NEAR(d1.scrimAlpha, kSGRMorphDragScrimMinAlpha, 1e-6, "drag 1.5 scrim clamped");
    CHECK_NEAR(d1.playerAlpha, 1.0, 1e-6, "drag 1.5 playerAlpha");
    CHECK_NEAR(d1.backdropAlpha, 1.0, 1e-6, "drag 1.5 backdropAlpha");
    CHECK_NEAR(d1.coverShadowAlpha, 1.0, 1e-6, "drag 1.5 coverShadowAlpha");

    SGRMorphEndpoints animEp = makeReferenceEndpoints(NO, YES, NO);
    CHECK_NEAR(SGRMorphEvaluateDragDown(animEp, 0.0).coverShadowAlpha, 0.0, 1e-6, "anim drag 0 coverShadowAlpha == 0");
    CHECK_NEAR(SGRMorphEvaluateDragDown(animEp, 0.5).coverShadowAlpha, 0.0, 1e-6, "anim drag 0.5 coverShadowAlpha == 0");
}

static void test_fallback_cover_and_plump(void) {
    CGRect full = SGRMorphFallbackPlayerCoverRect(CGRectMake(0, 0, 428, 926), 59.0, 1.0);
    CHECK_NEAR(full.origin.x, 24.0, 1e-6, "full x");
    CHECK_NEAR(full.origin.y, 127.0, 1e-6, "full y");
    CHECK_NEAR(full.size.width, 380.0, 1e-6, "full width");
    CHECK_NEAR(full.size.height, 380.0, 1e-6, "full height");

    CGRect paused = SGRMorphFallbackPlayerCoverRect(CGRectMake(0, 0, 428, 926), 59.0, 0.84);
    CHECK_NEAR(paused.size.width, 319.2, 1e-4, "paused width");
    CHECK_NEAR(paused.size.height, 319.2, 1e-4, "paused height");
    CHECK_NEAR(CGRectGetMidX(paused), CGRectGetMidX(full), 1e-4, "paused centered X");
    CHECK_NEAR(CGRectGetMidY(paused), CGRectGetMidY(full), 1e-4, "paused centered Y");

    CHECK_NEAR(SGRMorphPlumpScaleX(388.0), 394.0 / 388.0, 1e-6, "plump scaleX(388)");
    CHECK_NEAR(SGRMorphPlumpScaleX(0.0), 1.0, 1e-6, "plump scaleX(0)");
    CHECK_NEAR(SGRMorphPlumpScaleX(-10.0), 1.0, 1e-6, "plump scaleX(-10)");
    CHECK_NEAR(SGRMorphPlumpScaleX(NAN), 1.0, 1e-6, "plump scaleX(NAN)");
}

int main(void) {
    @autoreleasepool {
        test_spring_parameters();
        test_spatial_to_wallclock_conversion();
        test_close_overshoot_and_velocity_clamping();
        test_evaluate_open_expanded_and_compact();
        test_evaluate_drag_down();
        test_fallback_cover_and_plump();
    }
    if (gFailures > 0) {
        fprintf(stderr, "SPEC TESTS FAILED: %d failure(s)\n", gFailures);
        return 1;
    }
    printf("ALL SPEC TESTS PASSED\n");
    return 0;
}
