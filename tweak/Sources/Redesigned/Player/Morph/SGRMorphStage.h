#import <UIKit/UIKit.h>
#import <TargetConditionals.h>
#import "Redesigned/Player/Morph/SGRMorphSpec.h"

NS_ASSUME_NONNULL_BEGIN

// UIKit presentation stage for the iOS 26 mini-player <-> full-screen player morph.
// Hosts the dimming scrim, vertical position host, unified clipping sheet, live Liquid Glass
// pane, opaque backdrop bridge, unscaled (1.0x) top-anchored player overlay, cropped
// mini-player content, flown artwork cover, and isolated Jam strip.
@interface SGRMorphStage : NSObject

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

#if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
FOUNDATION_EXPORT void SGRMorphDiagLogPhase(NSString *phase, UIView * _Nullable overlay);
#endif

NS_ASSUME_NONNULL_END
