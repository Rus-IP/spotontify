#import <UIKit/UIKit.h>
#import <TargetConditionals.h>
#import "Redesigned/Player/Morph/SGRMorphSpec.h"

NS_ASSUME_NONNULL_BEGIN

// The player's cover as last measured, per screen ("428x926@47": container size and safe top), at full size in
// container coordinates: where the first open after launch flies the cover before Spotify has laid it out.
// A dictionary of screen to @[x, y, width, height]; written by the stage, read by nothing else.
#define SGRKeyMorphCoverRects @"spotifyglass.redesign.player.morphCoverRects"

// UIKit presentation stage for the iOS 26 mini-player <-> full-screen player morph.
// Hosts the dimming scrim, vertical position host, unified clipping sheet, live Liquid Glass
// pane, opaque backdrop bridge, unscaled (1.0x) top-anchored player overlay, cropped
// mini-player content, flown artwork cover, and isolated Jam strip.
@interface SGRMorphStage : NSObject

// Where the cover's end rect came from: measured, cached (this launch), persisted (an earlier launch) or fallback.
@property (nonatomic, readonly, copy) NSString *coverSourceName;
// What the backdrop shows: field (a copy of the player's field), snapshot (close), estimate (from the bar's artwork,
// a cold open), adopted (an estimate the player's field later went over); nil off the phone.
@property (nonatomic, readonly, copy, nullable) NSString *backdropSourceName;

- (nullable instancetype)initWithContainer:(UIView *)container
                                   overlay:(UIView *)overlay
                               barSnapshot:(nullable UIView *)barSnapshot
                                 barSource:(nullable UIView *)barSource
                                presenting:(BOOL)presenting;

@property (nonatomic, readonly) SGRMorphEndpoints endpoints;
@property (nonatomic, readonly) UIView *sheetPositionHost;
@property (nonatomic, readonly) UIView *sheetView;
@property (nonatomic, readonly) UIView *scrimView;
@property (nonatomic, readonly) UIView *backdropFillView;
@property (nonatomic, readonly) UIView *barContentView;
@property (nonatomic, readonly, nullable) UIView *jamStripView;
@property (nonatomic, readonly) UIView *coverShadowView;
@property (nonatomic, readonly) UIImageView *coverView;
@property (nonatomic, readonly, weak, nullable) UIView *overlayView;
@property (nonatomic, readonly, nullable) UIView *playerContentView;
@property (nonatomic, readonly) BOOL backdropAboveOverlay;
@property (nonatomic, readonly) BOOL usesOverlaySnapshot;
@property (nonatomic, readonly) BOOL coldOpen;
@property (nonatomic, readonly) BOOL tornDown;

- (void)applyState:(SGRMorphFrameState)state;
- (void)applySheetFrame:(CGRect)frame cornerRadius:(CGFloat)radius;
- (void)applyCornerRadius:(CGFloat)radius;
- (void)setGlassEnabled:(BOOL)enabled;
- (void)disableSheetClipping;
- (void)applyHeaderProxiesToEnd;
- (void)setHeaderProxiesMaterialized:(BOOL)materialized;
// A cold open's estimate backdrop given a still copy of the player's field once that has read the artwork; the copy
// comes back at alpha 0 for the caller to fade in, or nil when there is nothing to do.
- (nullable UIView *)adoptLivePlayerFieldIfReady;
- (BOOL)isOverlayContentReady;
- (BOOL)refreshLiveCoverRectIfNeeded;
- (void)setRimAlpha:(CGFloat)alpha;
- (void)applySheetSize:(CGSize)size
          cornerRadius:(CGFloat)radius
             coverSize:(CGSize)coverSize
           coverRadius:(CGFloat)coverRadius;
- (void)applySheetHostCenterY:(CGFloat)hostMidY;
- (void)applySheetCenterY:(CGFloat)sheetMidY coverCenterY:(CGFloat)coverMidY;
- (void)syncCoverShadowToFrame:(CGRect)coverFrame;
- (void)prepareTopAnchoredClose;
- (void)retargetFromLiveBar;
- (void)tearDownCompleted:(BOOL)completed presenting:(BOOL)presenting;

@end

#if !TARGET_OS_IPHONE || defined(SGR_MORPH_HOST_TEST)
// Host tests: forgets the remembered cover, this launch's and, with `persisted`, the stored one.
FOUNDATION_EXPORT void SGRMorphForgetRememberedCover(BOOL persisted);
#endif

#if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
FOUNDATION_EXPORT void SGRMorphDiagLogPhase(NSString *phase, UIView * _Nullable overlay);
#endif

NS_ASSUME_NONNULL_END
