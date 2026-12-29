// Pure domain math, empirical Apple Music spring physics, and spatial-to-wall-clock conversion
// for the iOS 26 mini-player <-> full-screen player morph. Zero UIKit/QuartzCore/Spotify imports
// so the entire spec compiles and tests directly on host macOS.
#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <math.h>

typedef struct {
    CGFloat response;
    CGFloat dampingFraction;
    CGFloat stiffness;
    CGFloat damping;
    CGFloat initialVelocity;
    CGFloat visualSettleDuration;
} SGRMorphSpringParams;

typedef struct {
    CGFloat start;
    CGFloat end;
} SGRMorphWindow;

typedef struct {
    CGFloat relativeStart;
    CGFloat relativeDuration;
} SGRMorphKeyframeRange;

// Geometry endpoints, all expressed in container coordinates (`playerCoverRect` matches
// container coordinates when `sheetRect == containerBounds`).
typedef struct {
    CGRect containerBounds;
    CGRect cardRect;
    CGFloat cardRadius;
    CGFloat screenRadius;
    CGRect barArtworkRect;
    CGFloat barArtworkRadius;
    CGRect playerCoverRect;
    CGFloat playerCoverRadius;
    CGFloat safeAreaTop;
    CGFloat coverScale;
    BOOL compact;
    BOOL animatedArtwork;
    BOOL hasJamStrip;
} SGRMorphEndpoints;

// Evaluated per-frame visual state:
// - `sheetRect` is in container coordinates (`sheetView.frame`).
// - `coverRect` is in sheet-local coordinates (`coverView.frame` inside `sheetView`).
typedef struct {
    CGRect sheetRect;
    CGFloat sheetCornerRadius;
    CGRect coverRect;
    CGFloat coverCornerRadius;
    CGFloat coverAlpha;
    CGFloat coverShadowAlpha;
    CGFloat scrimAlpha;
    CGFloat barContentAlpha;
    CGFloat backdropAlpha;
    CGFloat playerAlpha;
    CGFloat playerScale;
    CGFloat playerOffsetY;
    CGFloat jamStripAlpha;
    BOOL glassActive;
} SGRMorphFrameState;

extern const CGFloat kSGRMorphScrimMaxAlpha;
extern const CGFloat kSGRMorphDragCornerRadius;
extern const CGFloat kSGRMorphDragScrimMinAlpha;
extern const CGFloat kSGRMorphPlumpExtraWidth;
extern const CGFloat kSGRMorphPlumpScaleY;
extern const CGFloat kSGRMorphPlumpRimAlpha;
extern const CGFloat kSGRMorphScreenRadiusFallback;

// Open spatial progress windows (in normalized spatial progress p in [0, 1]).
SGRMorphWindow SGRMorphOpenBarWindow(void);
SGRMorphWindow SGRMorphOpenBackdropWindow(void);
SGRMorphWindow SGRMorphOpenPlayerWindow(void);
SGRMorphWindow SGRMorphOpenJamWindow(void);
SGRMorphWindow SGRMorphOpenAnimatedCoverWindow(void);
SGRMorphWindow SGRMorphOpenCoverShadowWindow(void);

// Close wall-clock fade windows (in seconds from collapse release).
SGRMorphWindow SGRMorphCloseScrimWindowSec(void);
SGRMorphWindow SGRMorphClosePlayerWindowSec(void);
SGRMorphWindow SGRMorphCloseBackdropWindowSec(void);
SGRMorphWindow SGRMorphCloseBarWindowSec(void);
SGRMorphWindow SGRMorphCloseCoverShadowWindowSec(void);

// Spring builders & damped harmonic oscillator solvers (mass = 1.0).
SGRMorphSpringParams SGRMorphSpringMake(CGFloat response,
                                        CGFloat dampingFraction,
                                        CGFloat initialVelocity,
                                        CGFloat visualSettleDuration);
SGRMorphSpringParams SGRMorphOpenSpring(void);
SGRMorphSpringParams SGRMorphCancelSpring(void);
SGRMorphSpringParams SGRMorphCloseSizeSpring(void);
SGRMorphSpringParams SGRMorphClosePositionSpring(CGFloat dragVelocityPtPerSec,
                                                 CGFloat remainingDistancePt,
                                                 BOOL compact);

CGFloat SGRMorphSpringValueAt(SGRMorphSpringParams spring, CGFloat t);
CGFloat SGRMorphSpringPeakOvershoot(SGRMorphSpringParams spring);
CGFloat SGRMorphSpringTimeForProgress(SGRMorphSpringParams spring, CGFloat targetP);

SGRMorphKeyframeRange SGRMorphWindowToRelativeTime(SGRMorphWindow spatialWindow,
                                                   SGRMorphSpringParams spring,
                                                   CGFloat uikitSettleDuration);
SGRMorphKeyframeRange SGRMorphWallClockToRelativeTime(SGRMorphWindow secWindow,
                                                      CGFloat uikitSettleDuration);
SGRMorphWindow SGRMorphRemainingOpenWindow(SGRMorphWindow spatialWindow, CGFloat fromP);

// Deterministic geometry & frame evaluators.
CGRect SGRMorphFallbackPlayerCoverRect(CGRect containerBounds,
                                       CGFloat safeAreaTop,
                                       CGFloat coverScale);
SGRMorphFrameState SGRMorphEvaluateOpen(SGRMorphEndpoints ep, CGFloat p);
SGRMorphFrameState SGRMorphEvaluateDragDown(SGRMorphEndpoints ep, CGFloat fraction);
CGFloat SGRMorphPlumpScaleX(CGFloat cardWidth);
