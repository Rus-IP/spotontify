#import "Redesigned/Player/Morph/SGRMorphSpec.h"

const CGFloat kSGRMorphScrimMaxAlpha = 0.37;
const CGFloat kSGRMorphDragCornerRadius = 44.0;
const CGFloat kSGRMorphDragScrimMinAlpha = 0.25;
const CGFloat kSGRMorphPlumpExtraWidth = 6.0;
const CGFloat kSGRMorphPlumpScaleY = 1.012;
const CGFloat kSGRMorphPlumpRimAlpha = 0.18;
const CGFloat kSGRMorphScreenRadiusFallback = 54.0;

static inline CGFloat SGRMorphClamp(CGFloat x, CGFloat lo, CGFloat hi) {
    if (!isfinite(x)) return lo;
    return fmax(lo, fmin(hi, x));
}

static inline CGFloat SGRMorphLerp(CGFloat a, CGFloat b, CGFloat t) {
    return a + (b - a) * t;
}

static inline CGRect SGRMorphLerpRect(CGRect a, CGRect b, CGFloat t) {
    return CGRectMake(SGRMorphLerp(a.origin.x, b.origin.x, t),
                      SGRMorphLerp(a.origin.y, b.origin.y, t),
                      SGRMorphLerp(a.size.width, b.size.width, t),
                      SGRMorphLerp(a.size.height, b.size.height, t));
}

static inline CGFloat SGRMorphSmoothstep(CGFloat from, CGFloat to, CGFloat x) {
    if (to <= from) return (x >= to) ? 1.0 : 0.0;
    CGFloat u = SGRMorphClamp((x - from) / (to - from), 0.0, 1.0);
    return u * u * (3.0 - 2.0 * u);
}

#pragma mark - Phase Windows

SGRMorphWindow SGRMorphOpenBarWindow(void) {
    return (SGRMorphWindow){ 0.00, 0.22 };
}

SGRMorphWindow SGRMorphOpenBackdropWindow(void) {
    // Starts before barContent finishes fading (0.22) and finishes before playerContent starts (0.48),
    // preventing any transparent glass flash over bright content during expansion.
    return (SGRMorphWindow){ 0.08, 0.46 };
}

SGRMorphWindow SGRMorphOpenPlayerWindow(void) {
    return (SGRMorphWindow){ 0.48, 0.86 };
}

SGRMorphWindow SGRMorphOpenJamWindow(void) {
    return (SGRMorphWindow){ 0.00, 0.25 };
}

SGRMorphWindow SGRMorphOpenAnimatedCoverWindow(void) {
    // Dissolve the mini-player's static thumbnail right into SGRMorphOpenPlayerWindow (0.48..0.86),
    // so the square cover never overlaps the expanding animated cover and leaves no empty glass gap.
    return (SGRMorphWindow){ 0.15, 0.48 };
}

SGRMorphWindow SGRMorphOpenCoverShadowWindow(void) {
    return (SGRMorphWindow){ 0.45, 0.92 };
}

SGRMorphWindow SGRMorphCloseScrimWindowSec(void) {
    return (SGRMorphWindow){ 0.00, 0.16 };
}

SGRMorphWindow SGRMorphClosePlayerWindowSec(void) {
    return (SGRMorphWindow){ 0.00, 0.09 };
}

SGRMorphWindow SGRMorphCloseBackdropWindowSec(void) {
    return (SGRMorphWindow){ 0.08, 0.18 };
}

SGRMorphWindow SGRMorphCloseBarWindowSec(void) {
    return (SGRMorphWindow){ 0.10, 0.22 };
}

SGRMorphWindow SGRMorphCloseCoverShadowWindowSec(void) {
    return (SGRMorphWindow){ 0.00, 0.10 };
}

#pragma mark - Spring Builders & Solvers

SGRMorphSpringParams SGRMorphSpringMake(CGFloat response,
                                        CGFloat dampingFraction,
                                        CGFloat initialVelocity,
                                        CGFloat visualSettleDuration) {
    CGFloat r = (isfinite(response) && response > 1e-4) ? response : 1e-4;
    CGFloat z = (isfinite(dampingFraction) && dampingFraction >= 0.0) ? dampingFraction : 0.0;
    CGFloat v0 = isfinite(initialVelocity) ? initialVelocity : 0.0;
    CGFloat cutoff = (isfinite(visualSettleDuration) && visualSettleDuration >= 0.0) ? visualSettleDuration : 0.0;

    CGFloat omega = (2.0 * M_PI) / r;
    CGFloat stiffness = omega * omega;
    CGFloat damping = 2.0 * z * omega;

    return (SGRMorphSpringParams){
        .response = r,
        .dampingFraction = z,
        .stiffness = stiffness,
        .damping = damping,
        .initialVelocity = v0,
        .visualSettleDuration = cutoff,
    };
}

SGRMorphSpringParams SGRMorphOpenSpring(void) {
    return SGRMorphSpringMake(0.32, 0.88, 0.0, 0.36);
}

SGRMorphSpringParams SGRMorphCancelSpring(void) {
    return SGRMorphSpringMake(0.28, 0.90, 0.0, 0.32);
}

SGRMorphSpringParams SGRMorphCloseSizeSpring(void) {
    return SGRMorphSpringMake(0.35, 0.90, 0.0, 0.48);
}

SGRMorphSpringParams SGRMorphClosePositionSpring(CGFloat dragVelocityPtPerSec,
                                                 CGFloat remainingDistancePt,
                                                 BOOL compact) {
    CGFloat v = isfinite(dragVelocityPtPerSec) ? dragVelocityPtPerSec : 0.0;
    CGFloat d = isfinite(remainingDistancePt) ? remainingDistancePt : 0.0;

    // Tap dismiss (v == 0) or upward flick during close (v < 0): soft cushion without downward kick.
    if (v <= 0.0) {
        return SGRMorphSpringMake(0.32, 0.84, 0.0, 0.48);
    }

    // Negligible remaining distance: return finite zero-velocity swipe spring.
    if (d <= 1.0) {
        return SGRMorphSpringMake(0.31, 0.78, 0.0, 0.48);
    }

    CGFloat maxOvershootPt = compact ? 8.0 : 15.0;
    CGFloat maxFraction = maxOvershootPt / d;
    CGFloat zeta = 0.78;

    // If the base zero-velocity step response already exceeds the downward cap (e.g. compact bar
    // or tall screen), raise dampingFraction just enough to reserve velocity headroom under the cap.
    if (SGRMorphSpringPeakOvershoot(SGRMorphSpringMake(0.31, zeta, 0.0, 0.48)) > maxFraction) {
        CGFloat targetZero = 0.85 * maxFraction;
        CGFloat lo = zeta;
        CGFloat hi = 0.995;
        for (int i = 0; i < 32; i++) {
            CGFloat mid = 0.5 * (lo + hi);
            if (SGRMorphSpringPeakOvershoot(SGRMorphSpringMake(0.31, mid, 0.0, 0.48)) > targetZero) {
                lo = mid;
            } else {
                hi = mid;
            }
        }
        zeta = hi;
    }

    CGFloat rawV0 = fmin(v / d, 200.0);
    CGFloat v0 = rawV0;
    if (SGRMorphSpringPeakOvershoot(SGRMorphSpringMake(0.31, zeta, rawV0, 0.48)) > maxFraction) {
        CGFloat lo = 0.0;
        CGFloat hi = rawV0;
        for (int i = 0; i < 32; i++) {
            CGFloat mid = 0.5 * (lo + hi);
            if (SGRMorphSpringPeakOvershoot(SGRMorphSpringMake(0.31, zeta, mid, 0.48)) <= maxFraction) {
                lo = mid;
            } else {
                hi = mid;
            }
        }
        v0 = lo;
    }

    return SGRMorphSpringMake(0.31, zeta, v0, 0.48);
}

CGFloat SGRMorphSpringValueAt(SGRMorphSpringParams spring, CGFloat t) {
    if (!isfinite(t) || t <= 0.0) return 0.0;

    CGFloat r = (isfinite(spring.response) && spring.response > 1e-4) ? spring.response : 1e-4;
    CGFloat z = (isfinite(spring.dampingFraction) && spring.dampingFraction >= 0.0) ? spring.dampingFraction : 0.0;
    CGFloat v0 = isfinite(spring.initialVelocity) ? spring.initialVelocity : 0.0;
    CGFloat wn = (2.0 * M_PI) / r;

    if (z < 1.0 - 1e-6) {
        CGFloat wd = wn * sqrt(1.0 - z * z);
        CGFloat env = exp(-z * wn * t);
        CGFloat coeff = (z * wn - v0) / wd;
        return 1.0 - env * (cos(wd * t) + coeff * sin(wd * t));
    }
    if (fabs(z - 1.0) <= 1e-6) {
        CGFloat env = exp(-wn * t);
        return 1.0 - env * (1.0 + (wn - v0) * t);
    }

    CGFloat gamma = wn * sqrt(z * z - 1.0);
    CGFloat r1 = -z * wn + gamma;
    CGFloat r2 = -z * wn - gamma;
    CGFloat c1 = (z * wn + gamma - v0) / (2.0 * gamma);
    CGFloat c2 = 1.0 - c1;
    return 1.0 - (c1 * exp(r1 * t) + c2 * exp(r2 * t));
}

CGFloat SGRMorphSpringPeakOvershoot(SGRMorphSpringParams spring) {
    CGFloat r = (isfinite(spring.response) && spring.response > 1e-4) ? spring.response : 1e-4;
    CGFloat z = (isfinite(spring.dampingFraction) && spring.dampingFraction >= 0.0) ? spring.dampingFraction : 0.0;
    CGFloat v0 = isfinite(spring.initialVelocity) ? spring.initialVelocity : 0.0;
    CGFloat wn = (2.0 * M_PI) / r;

    CGFloat tPeak = 0.0;
    if (z < 1.0 - 1e-6) {
        CGFloat wd = wn * sqrt(1.0 - z * z);
        CGFloat k = (wn * wn - z * wn * v0) / wd;
        CGFloat theta = (v0 == 0.0) ? M_PI : (atan2(-v0, k) + M_PI);
        tPeak = theta / wd;
    } else if (fabs(z - 1.0) <= 1e-6) {
        if (v0 <= wn) return 0.0;
        tPeak = v0 / (wn * (v0 - wn));
    } else {
        CGFloat gamma = wn * sqrt(z * z - 1.0);
        CGFloat r1 = -z * wn + gamma;
        CGFloat r2 = -z * wn - gamma;
        CGFloat c1 = (z * wn + gamma - v0) / (2.0 * gamma);
        CGFloat c2 = 1.0 - c1;
        if (fabs(c1 * r1) <= 1e-12) return 0.0;
        CGFloat ratio = -(c2 * r2) / (c1 * r1);
        if (ratio <= 1.0) return 0.0;
        tPeak = log(ratio) / (2.0 * gamma);
    }

    if (!isfinite(tPeak) || tPeak <= 0.0) return 0.0;
    return fmax(0.0, SGRMorphSpringValueAt(spring, tPeak) - 1.0);
}

CGFloat SGRMorphSpringTimeForProgress(SGRMorphSpringParams spring, CGFloat targetP) {
    if (!isfinite(targetP) || targetP <= 0.0) return 0.0;

    static const int kSamples = 750;
    static const CGFloat kMaxT = 1.5;
    CGFloat dt = kMaxT / (CGFloat)kSamples;

    CGFloat lo = 0.0;
    for (int i = 1; i <= kSamples; i++) {
        CGFloat hi = i * dt;
        CGFloat val = SGRMorphSpringValueAt(spring, hi);
        if (val >= targetP) {
            for (int b = 0; b < 32; b++) {
                CGFloat mid = 0.5 * (lo + hi);
                if (SGRMorphSpringValueAt(spring, mid) < targetP) {
                    lo = mid;
                } else {
                    hi = mid;
                }
            }
            return 0.5 * (lo + hi);
        }
        lo = hi;
    }

    return kMaxT;
}

SGRMorphKeyframeRange SGRMorphWindowToRelativeTime(SGRMorphWindow spatialWindow,
                                                   SGRMorphSpringParams spring,
                                                   CGFloat uikitSettleDuration) {
    if (!isfinite(uikitSettleDuration) || uikitSettleDuration <= 0.0) {
        return (SGRMorphKeyframeRange){ 0.0, 0.0 };
    }

    CGFloat pStart = SGRMorphClamp(spatialWindow.start, 0.0, 1.0);
    CGFloat pEnd = SGRMorphClamp(spatialWindow.end, pStart, 1.0);
    if (pEnd <= pStart) {
        CGFloat t = SGRMorphSpringTimeForProgress(spring, pStart);
        CGFloat relStart = SGRMorphClamp(t / uikitSettleDuration, 0.0, 1.0);
        return (SGRMorphKeyframeRange){ relStart, 0.0 };
    }

    CGFloat tStart = SGRMorphSpringTimeForProgress(spring, pStart);
    CGFloat tEnd = SGRMorphSpringTimeForProgress(spring, pEnd);
    CGFloat relStart = SGRMorphClamp(tStart / uikitSettleDuration, 0.0, 1.0);
    CGFloat relEnd = SGRMorphClamp(tEnd / uikitSettleDuration, relStart, 1.0);
    CGFloat relDur = SGRMorphClamp(relEnd - relStart, 0.0, 1.0 - relStart);

    return (SGRMorphKeyframeRange){ relStart, relDur };
}

SGRMorphKeyframeRange SGRMorphWallClockToRelativeTime(SGRMorphWindow secWindow,
                                                      CGFloat uikitSettleDuration) {
    if (!isfinite(uikitSettleDuration) || uikitSettleDuration <= 0.0) {
        return (SGRMorphKeyframeRange){ 0.0, 0.0 };
    }

    CGFloat s = isfinite(secWindow.start) ? fmax(0.0, secWindow.start) : 0.0;
    CGFloat e = isfinite(secWindow.end) ? fmax(s, secWindow.end) : s;
    CGFloat relStart = SGRMorphClamp(s / uikitSettleDuration, 0.0, 1.0);
    CGFloat relEnd = SGRMorphClamp(e / uikitSettleDuration, relStart, 1.0);
    CGFloat relDur = SGRMorphClamp(relEnd - relStart, 0.0, 1.0 - relStart);

    return (SGRMorphKeyframeRange){ relStart, relDur };
}

SGRMorphWindow SGRMorphRemainingOpenWindow(SGRMorphWindow spatialWindow, CGFloat fromP) {
    CGFloat p = SGRMorphClamp(fromP, 0.0, 1.0);
    CGFloat remaining = 1.0 - p;
    if (remaining <= 1e-6) {
        return (SGRMorphWindow){ 0.0, 0.0 };
    }

    CGFloat start = SGRMorphClamp((spatialWindow.start - p) / remaining, 0.0, 1.0);
    CGFloat end = SGRMorphClamp((spatialWindow.end - p) / remaining, start, 1.0);
    return (SGRMorphWindow){ start, end };
}

#pragma mark - Geometry & Evaluation

CGRect SGRMorphFallbackPlayerCoverRect(CGRect containerBounds,
                                       CGFloat safeAreaTop,
                                       CGFloat coverScale) {
    CGFloat safeTop = isfinite(safeAreaTop) ? fmax(0.0, safeAreaTop) : 0.0;
    CGFloat side = fmax(0.0, containerBounds.size.width - 48.0);
    CGFloat availableHeight = fmax(0.0, containerBounds.size.height - safeTop - 68.0);
    if (availableHeight < side) {
        side = availableHeight;
    }

    CGFloat baseX = containerBounds.origin.x + (containerBounds.size.width - side) * 0.5;
    CGFloat baseY = containerBounds.origin.y + safeTop + 68.0;
    CGRect baseRect = CGRectMake(baseX, baseY, side, side);

    CGFloat scale = (isfinite(coverScale) && coverScale > 0.0) ? coverScale : 1.0;
    CGFloat scaledSide = side * scale;
    return CGRectMake(CGRectGetMidX(baseRect) - scaledSide * 0.5,
                      CGRectGetMidY(baseRect) - scaledSide * 0.5,
                      scaledSide,
                      scaledSide);
}

static inline CGRect SGRMorphBarArtworkLocalRect(SGRMorphEndpoints ep) {
    return CGRectOffset(ep.barArtworkRect, -ep.cardRect.origin.x, -ep.cardRect.origin.y);
}

static inline CGRect SGRMorphPlayerCoverLocalRect(SGRMorphEndpoints ep) {
    return CGRectOffset(ep.playerCoverRect, -ep.containerBounds.origin.x, -ep.containerBounds.origin.y);
}

SGRMorphFrameState SGRMorphEvaluateOpen(SGRMorphEndpoints ep, CGFloat p) {
    CGFloat t = SGRMorphClamp(p, 0.0, 1.0);

    SGRMorphWindow barWin = SGRMorphOpenBarWindow();
    SGRMorphWindow backdropWin = SGRMorphOpenBackdropWindow();
    SGRMorphWindow playerWin = SGRMorphOpenPlayerWindow();
    SGRMorphWindow jamWin = SGRMorphOpenJamWindow();
    SGRMorphWindow animWin = SGRMorphOpenAnimatedCoverWindow();
    SGRMorphWindow shadowWin = SGRMorphOpenCoverShadowWindow();

    CGFloat barAlpha = 1.0 - SGRMorphSmoothstep(barWin.start, barWin.end, t);
    CGFloat backdropAlpha = SGRMorphSmoothstep(backdropWin.start, backdropWin.end, t);
    CGFloat playerAlpha = SGRMorphSmoothstep(playerWin.start, playerWin.end, t);
    CGFloat jamAlpha = ep.hasJamStrip ? (1.0 - SGRMorphSmoothstep(jamWin.start, jamWin.end, t)) : 0.0;
    CGFloat coverAlpha = ep.animatedArtwork ? (1.0 - SGRMorphSmoothstep(animWin.start, animWin.end, t)) : 1.0;
    CGFloat coverShadowAlpha = ep.animatedArtwork ? 0.0 : SGRMorphSmoothstep(shadowWin.start, shadowWin.end, t);

    CGRect coverStartLocal = SGRMorphBarArtworkLocalRect(ep);
    CGRect coverEndLocal = SGRMorphPlayerCoverLocalRect(ep);

    CGFloat playerScale = SGRMorphLerp(0.86, 1.0, t);
    CGFloat playerOffsetY = SGRMorphLerp(-0.17 * ep.containerBounds.size.height, 0.0, t);

    return (SGRMorphFrameState){
        .sheetRect = SGRMorphLerpRect(ep.cardRect, ep.containerBounds, t),
        .sheetCornerRadius = SGRMorphLerp(ep.cardRadius, ep.screenRadius, t),
        .coverRect = SGRMorphLerpRect(coverStartLocal, coverEndLocal, t),
        .coverCornerRadius = SGRMorphLerp(ep.barArtworkRadius, ep.playerCoverRadius, t),
        .coverAlpha = coverAlpha,
        .coverShadowAlpha = coverShadowAlpha,
        .scrimAlpha = kSGRMorphScrimMaxAlpha * t,
        .barContentAlpha = barAlpha,
        .backdropAlpha = backdropAlpha,
        .playerAlpha = playerAlpha,
        .playerScale = playerScale,
        .playerOffsetY = playerOffsetY,
        .jamStripAlpha = jamAlpha,
        .glassActive = (backdropAlpha < 0.999),
    };
}

SGRMorphFrameState SGRMorphEvaluateDragDown(SGRMorphEndpoints ep, CGFloat fraction) {
    CGFloat f = SGRMorphClamp(fraction, 0.0, 1.0);
    CGFloat maxDragY = fmax(0.0, ep.cardRect.origin.y);
    CGFloat dy = SGRMorphClamp(f * ep.cardRect.origin.y, 0.0, maxDragY);

    CGRect sheetRect = CGRectMake(ep.containerBounds.origin.x,
                                  ep.containerBounds.origin.y + dy,
                                  ep.containerBounds.size.width,
                                  ep.containerBounds.size.height);

    CGFloat radius = SGRMorphLerp(ep.screenRadius, kSGRMorphDragCornerRadius, SGRMorphSmoothstep(0.0, 0.30, f));
    CGFloat scrim = SGRMorphLerp(kSGRMorphScrimMaxAlpha, kSGRMorphDragScrimMinAlpha, SGRMorphSmoothstep(0.0, 0.50, f));

    return (SGRMorphFrameState){
        .sheetRect = sheetRect,
        .sheetCornerRadius = radius,
        .coverRect = SGRMorphPlayerCoverLocalRect(ep),
        .coverCornerRadius = ep.playerCoverRadius,
        .coverAlpha = ep.animatedArtwork ? 0.0 : 1.0,
        .coverShadowAlpha = ep.animatedArtwork ? 0.0 : 1.0,
        .scrimAlpha = scrim,
        .barContentAlpha = 0.0,
        .backdropAlpha = 1.0,
        .playerAlpha = 1.0,
        .playerScale = 1.0,
        .playerOffsetY = 0.0,
        .jamStripAlpha = 0.0,
        .glassActive = NO,
    };
}

CGFloat SGRMorphPlumpScaleX(CGFloat cardWidth) {
    if (!isfinite(cardWidth) || cardWidth <= 0.0) return 1.0;
    return (cardWidth + kSGRMorphPlumpExtraWidth) / cardWidth;
}
