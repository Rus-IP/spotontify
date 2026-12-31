#import "Redesigned/Player/Morph/SGRMorphStage.h"
#import <QuartzCore/QuartzCore.h>
#import <TargetConditionals.h>
#import <math.h>
#import "Core/SGGlass.h"
#if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
#import "Core/SGLog.h"
#import "Core/SGPrefs.h"
#endif
#import "Redesigned/Player/Player.h"
#import "Redesigned/Theme/PlayerSkin.h"
#import "Redesigned/NowPlayingBar/NowPlayingBar.h"
#import "Redesigned/Navbar/Navbar.h"
#import "Redesigned/Kit/SGRField.h"
#import "Redesigned/Kit/SGRBridges.h"
#import "Redesigned/Kit/SGRTokens.h"

static UIVisualEffect *SGRMorphBarGlassEffect(void) {
#if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    UIView *barPane = SGRNowPlayingBarGlassPane();
    if ([barPane isKindOfClass:UIVisualEffectView.class] && ((UIVisualEffectView *)barPane).effect) {
        return [((UIVisualEffectView *)barPane).effect copy];
    }
#endif
    return SGGlassEffect();
}

static CGFloat SGRMorphCenteredBarOriginX(UIView *sheet, CGFloat cardWidth) {
    CGFloat width = sheet.bounds.size.width;
    CGFloat x = (width - cardWidth) * 0.5;
#if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    if (sheet.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft) {
        return width - x - cardWidth;
    }
#endif
    return x;
}

#if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
static UIView *SGRMorphDiagFindById(UIView *root, NSString *ident, NSInteger depth) {
    if (!root || depth > 64) return nil;
    if ([root.accessibilityIdentifier isEqualToString:ident]) return root;
    for (UIView *sub in root.subviews) {
        UIView *hit = SGRMorphDiagFindById(sub, ident, depth + 1);
        if (hit) return hit;
    }
    return nil;
}

static UIView *SGRMorphDiagFindHeaderButton(UIView *overlay) {
    if (!overlay) return nil;
    return SGRMorphDiagFindById(overlay, @"now-playing-minimize-button", 0)
        ?: SGRMorphDiagFindById(overlay, @"mobile-nowplaying-close-button", 0)
        ?: SGRMorphDiagFindById(overlay, @"Context menu", 0);
}

static NSString *SGRMorphDiagShortClass(Class cls) {
    NSString *name = NSStringFromClass(cls) ?: @"?";
    if (name.length > 28) name = [name substringFromIndex:name.length - 28];
    return name;
}

static NSString *SGRMorphDiagHeaderChain(UIView *overlay, UIView *btn) {
    if (!overlay || !btn) return @"no-btn";
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    NSInteger hops = 0;
    for (UIView *v = btn; v && hops < 24; v = v.superview, hops++) {
        CGRect f = v.frame;
        BOOL hasT = !CGAffineTransformIsIdentity(v.transform);
        NSString *vcStr = @"";
        if ([v.nextResponder isKindOfClass:UIViewController.class]) {
            UIViewController *vc = (UIViewController *)v.nextResponder;
            vcStr = [NSString stringWithFormat:@"[VC:%@ addT=%.1f]",
                     SGRMorphDiagShortClass(vc.class), vc.additionalSafeAreaInsets.top];
        }
        [parts addObject:[NSString stringWithFormat:@"%@(y=%.1f,h=%.1f,sT=%.1f,c=%d,r=%.0f%@)%@",
                          SGRMorphDiagShortClass(v.class), f.origin.y, f.size.height,
                          v.safeAreaInsets.top, v.clipsToBounds, v.layer.cornerRadius,
                          hasT ? [NSString stringWithFormat:@",ty=%.1f", v.transform.ty] : @"",
                          vcStr]];
        if (v == overlay) break;
    }
    return [parts componentsJoinedByString:@" -> "];
}

static NSString *SGRMorphDiagSummary(UIView *overlay) {
    if (!overlay) return @"overlay=nil";
    UIView *btn = SGRMorphDiagFindHeaderButton(overlay);
    CGRect btnRect = btn ? [overlay convertRect:btn.bounds fromView:btn] : CGRectNull;
    NSString *glassInfo = @"none";
    for (UIView *sub in btn.subviews) {
        if ([sub isKindOfClass:UIVisualEffectView.class]) {
            UIVisualEffectView *vev = (UIVisualEffectView *)sub;
            glassInfo = [NSString stringWithFormat:@"eff=%d,a=%.2f,h=%d,sz=%.0fx%.0f",
                         vev.effect != nil, vev.alpha, vev.hidden,
                         vev.bounds.size.width, vev.bounds.size.height];
            break;
        }
    }
    UIView *scrollRaw = SGRMorphDiagFindById(overlay, @"scrolling_npv_collection_view_accessibility_identifier", 0);
    NSString *scrollInfo = @"none";
    if ([scrollRaw isKindOfClass:UIScrollView.class]) {
        UIScrollView *sv = (UIScrollView *)scrollRaw;
        scrollInfo = [NSString stringWithFormat:@"offY=%.1f,adjTop=%.1f,inTop=%.1f",
                      sv.contentOffset.y, sv.adjustedContentInset.top, sv.contentInset.top];
    }
    CGRect cover = SGRPlayerCoverFrameIn(overlay);
    return [NSString stringWithFormat:@"ov=%@ safeT=%.1f btnId=%@ btnY=%.1f(%@) cover=%@ scroll=(%@)",
            NSStringFromCGRect(overlay.frame), overlay.safeAreaInsets.top,
            btn.accessibilityIdentifier ?: @"nil",
            CGRectIsNull(btnRect) ? -1.0 : btnRect.origin.y, glassInfo,
            CGRectIsNull(cover) ? @"null" : NSStringFromCGRect(cover), scrollInfo];
}

void SGRMorphDiagLogPhase(NSString *phase, UIView * _Nullable overlay) {
    UIView *btn = SGRMorphDiagFindHeaderButton(overlay);
    SGLog(@"[diag:morph] %@ | %@ | chain: %@",
          phase, SGRMorphDiagSummary(overlay), SGRMorphDiagHeaderChain(overlay, btn));
}
#endif

static CGFloat SGRMorphScreenRadius(void) {
    static CGFloat radius;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        radius = kSGRMorphScreenRadiusFallback;
        @try {
            id value = [UIScreen.mainScreen valueForKey:@"_displayCornerRadius"];
            if ([value respondsToSelector:@selector(doubleValue)] && [value doubleValue] > 0.0) {
                radius = (CGFloat)[value doubleValue];
            }
        } @catch (__unused NSException *e) {}
    });
    return radius;
}

static UIColor *SGRMorphSampleDarkenedColor(UIImage *image) {
    if (!image || !image.CGImage) return nil;
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    if (!cs) return nil;

    uint8_t pixels[16 * 16 * 4];
    memset(pixels, 0, sizeof(pixels));
    CGContextRef ctx = CGBitmapContextCreate(pixels,
                                             16,
                                             16,
                                             8,
                                             16 * 4,
                                             cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!ctx) return nil;

    CGContextDrawImage(ctx, CGRectMake(0, 0, 16, 16), image.CGImage);
    CGContextRelease(ctx);

    double rSum = 0.0, gSum = 0.0, bSum = 0.0, weightSum = 0.0;
    for (int i = 0; i < 16 * 16; i++) {
        uint8_t a = pixels[i * 4 + 3];
        if (a == 0) continue;
        double w = (double)a / 255.0;
        rSum += (double)pixels[i * 4 + 0] / 255.0;
        gSum += (double)pixels[i * 4 + 1] / 255.0;
        bSum += (double)pixels[i * 4 + 2] / 255.0;
        weightSum += w;
    }
    if (weightSum <= 0.0) return nil;

    // Darken sampled artwork average so white player controls maintain strong contrast on cold open.
    static const CGFloat kDarkenFactor = 0.35;
    CGFloat r = fmin(1.0, fmax(0.0, (CGFloat)(rSum / weightSum) * kDarkenFactor));
    CGFloat g = fmin(1.0, fmax(0.0, (CGFloat)(gSum / weightSum) * kDarkenFactor));
    CGFloat b = fmin(1.0, fmax(0.0, (CGFloat)(bSum / weightSum) * kDarkenFactor));
    return [UIColor colorWithRed:r green:g blue:b alpha:1.0];
}

#if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
// Synchronous 12x12 downsampled artwork image for cold opens: GPU bilinear upscaling turns it into
// a smooth atmospheric color-matched gradient on frame 0 without waiting for async SGRPalette.
static UIImage *SGRMorphMakeInstantBackdropImage(UIImage *image) {
    if (!image || !image.CGImage) return nil;
    static const size_t kSide = 12;
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    if (!cs) return nil;
    CGContextRef ctx = CGBitmapContextCreate(NULL,
                                             kSide,
                                             kSide,
                                             8,
                                             kSide * 4,
                                             cs,
                                             kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(cs);
    if (!ctx) return nil;
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    CGContextDrawImage(ctx, CGRectMake(0.0, 0.0, (CGFloat)kSide, (CGFloat)kSide), image.CGImage);
    CGImageRef cg = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (!cg) return nil;
    UIImage *result = [UIImage imageWithCGImage:cg];
    CGImageRelease(cg);
    return result;
}
#endif

static CGRect SGRMorphScaleRectAroundCenter(CGRect rect, CGFloat scale) {
    if (!isfinite(scale) || scale <= 0.0 || fabs(scale - 1.0) < 1e-6) return rect;
    CGFloat w = rect.size.width * scale;
    CGFloat h = rect.size.height * scale;
    return CGRectMake(CGRectGetMidX(rect) - w * 0.5,
                      CGRectGetMidY(rect) - h * 0.5,
                      w,
                      h);
}

// Where the cover lands is Spotify's own layout (CoverArtCellImpl in its card list, PlayerArtwork.x): the mod sets
// no number of it, so the only true value is one measured. On the first open after launch there is nothing to
// measure when the stage is built: Spotify adds the player's units (header, controls, the cover's cell) about 0.3 s
// into that open (mark 70: the cover's first layout at +0.29 s), and a forced layout cannot make them. So the last
// rect measured is kept per screen (size and safe top) at full size, in memory for this launch and in the defaults
// for the next, and a paused cover is shrunk around its center from it, as PlayerArtwork.x scales it.
// SGRMorphFallbackPlayerCoverRect is a guess left only for a screen never measured; the open moves the cover to
// the real rect once Spotify lays it out (the animator's checks, refreshLiveCoverRectIfNeeded).
typedef NS_ENUM(NSInteger, SGRMorphCoverSource) {
    SGRMorphCoverMeasured,   // the cover on screen, laid out now
    SGRMorphCoverCached,     // measured earlier in this launch
    SGRMorphCoverPersisted,  // measured in an earlier launch
    SGRMorphCoverFallback,   // never measured on this screen: a guess
};

static NSString *SGRMorphCoverSourceName(SGRMorphCoverSource source) {
    switch (source) {
        case SGRMorphCoverMeasured: return @"measured";
        case SGRMorphCoverCached: return @"cached";
        case SGRMorphCoverPersisted: return @"persisted";
        case SGRMorphCoverFallback: return @"fallback";
    }
    return @"?";
}

static NSString *SGRMorphCoverScreenKey(CGSize containerSize, CGFloat safeTop) {
    return [NSString stringWithFormat:@"%.0fx%.0f@%.0f", containerSize.width, containerSize.height, safeTop];
}

// This launch's: the screen it was measured on and the rect at full size, in container-local coordinates.
static NSString *sCachedCoverScreen;
static CGRect sCachedCoverUnscaledRect;
static BOOL sCoverWritePending;

static NSDictionary<NSString *, NSArray<NSNumber *> *> *SGRMorphPersistedCoverRects(void) {
    id stored = [NSUserDefaults.standardUserDefaults objectForKey:SGRKeyMorphCoverRects];
    return [stored isKindOfClass:NSDictionary.class] ? stored : nil;
}

static BOOL SGRMorphRectFromStored(id stored, CGRect *rect) {
    if (![stored isKindOfClass:NSArray.class] || [stored count] != 4) return NO;
    CGFloat v[4];
    for (NSUInteger i = 0; i < 4; i++) {
        id n = stored[i];
        if (![n isKindOfClass:NSNumber.class]) return NO;
        v[i] = (CGFloat)[n doubleValue];
        if (!isfinite(v[i])) return NO;
    }
    if (v[2] <= 0.0 || v[3] <= 0.0) return NO;
    *rect = CGRectMake(v[0], v[1], v[2], v[3]);
    return YES;
}

static BOOL SGRMorphRectsClose(CGRect a, CGRect b) {
    return fabs(a.origin.x - b.origin.x) <= 0.5 && fabs(a.origin.y - b.origin.y) <= 0.5 &&
           fabs(a.size.width - b.size.width) <= 0.5 && fabs(a.size.height - b.size.height) <= 0.5;
}

// Written a moment later, out of the animation: a defaults write posts its change notification on this thread.
static void SGRMorphPersistCachedCoverSoon(void) {
    if (sCoverWritePending) return;
    sCoverWritePending = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        sCoverWritePending = NO;
        NSString *screen = sCachedCoverScreen;
        if (!screen) return;
        CGRect r = sCachedCoverUnscaledRect;
        CGRect stored;
        NSDictionary *all = SGRMorphPersistedCoverRects();
        if (SGRMorphRectFromStored(all[screen], &stored) && SGRMorphRectsClose(stored, r)) return;
        // A few screens at most (a rotation, a zoomed display); more is something else, so start over.
        NSMutableDictionary *next = (all && all.count < 8) ? [all mutableCopy] : [NSMutableDictionary dictionary];
        next[screen] = @[ @(r.origin.x), @(r.origin.y), @(r.size.width), @(r.size.height) ];
        void (^write)(void) = ^{
            [NSUserDefaults.standardUserDefaults setObject:next forKey:SGRKeyMorphCoverRects];
        };
        #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
        SGPrefsWriteUnmemoized(write);
        SGLog(@"[diag:morph] cover rect remembered for %@: %@ (full size)", screen, NSStringFromCGRect(r));
        #else
        write();
        #endif
    });
}

// `rect` is the cover as drawn, in container coordinates, at `coverScale`. The lyrics' 72 pt thumbnail
// (PlayerLyrics.x) is not the cover a first open lands on, so a cover under half the screen's width is not kept.
static void SGRMorphRememberCoverRect(CGRect rect, CGRect containerBounds, CGFloat safeTop, CGFloat coverScale) {
    if (CGRectIsNull(rect) || CGRectIsEmpty(rect)) return;
    if (!isfinite(coverScale) || coverScale <= 0.0) coverScale = 1.0;
    CGRect local = CGRectOffset(rect, -containerBounds.origin.x, -containerBounds.origin.y);
    CGRect unscaled = SGRMorphScaleRectAroundCenter(local, 1.0 / coverScale);
    if (unscaled.size.width < containerBounds.size.width * 0.5) return;
    sCachedCoverScreen = SGRMorphCoverScreenKey(containerBounds.size, safeTop);
    sCachedCoverUnscaledRect = unscaled;
    SGRMorphPersistCachedCoverSoon();
}

// The remembered rect for this screen, at `coverScale`, in container coordinates; NO when there is none.
static BOOL SGRMorphRememberedCoverRect(CGRect containerBounds, CGFloat safeTop, CGFloat coverScale,
                                        CGRect *rect, SGRMorphCoverSource *source) {
    NSString *screen = SGRMorphCoverScreenKey(containerBounds.size, safeTop);
    CGRect unscaled;
    if ([sCachedCoverScreen isEqualToString:screen]) {
        unscaled = sCachedCoverUnscaledRect;
        *source = SGRMorphCoverCached;
    } else if (SGRMorphRectFromStored(SGRMorphPersistedCoverRects()[screen], &unscaled)) {
        sCachedCoverScreen = screen;
        sCachedCoverUnscaledRect = unscaled;
        *source = SGRMorphCoverPersisted;
    } else {
        return NO;
    }
    *rect = CGRectOffset(SGRMorphScaleRectAroundCenter(unscaled, coverScale),
                         containerBounds.origin.x, containerBounds.origin.y);
    return YES;
}

#if !TARGET_OS_IPHONE || defined(SGR_MORPH_HOST_TEST)
void SGRMorphForgetRememberedCover(BOOL persisted) {
    sCachedCoverScreen = nil;
    sCachedCoverUnscaledRect = CGRectNull;
    if (persisted) [NSUserDefaults.standardUserDefaults removeObjectForKey:SGRKeyMorphCoverRects];
}
#endif

static BOOL SGRMorphLyricsOpen(void) {
#if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    return SGHidden(SGRKeyLyricsKeepOnMinimize) && SGRPlayerLyricsOpen();
#else
    return SGRPlayerLyricsOpen();
#endif
}

static CGRect SGRMorphResolvePlayerCoverRect(UIView *overlay,
                                             CGRect containerBounds,
                                             CGFloat safeAreaTop,
                                             CGFloat coverScale,
                                             BOOL forceLayout,
                                             BOOL lyricsOpen,
                                             SGRMorphCoverSource *source) {
    if (forceLayout) {
        [overlay setNeedsLayout];
        [overlay layoutIfNeeded];
    }

    if (lyricsOpen) {
        CGRect thumb = SGRPlayerLyricsThumbFrameIn(overlay);
        if (!forceLayout && (CGRectIsNull(thumb) || CGRectIsEmpty(thumb))) {
            [overlay setNeedsLayout];
            [overlay layoutIfNeeded];
            thumb = SGRPlayerLyricsThumbFrameIn(overlay);
        }
        if (!CGRectIsNull(thumb) && !CGRectIsEmpty(thumb)) {
            CGRect normalized = CGRectOffset(thumb,
                                             containerBounds.origin.x - overlay.bounds.origin.x,
                                             containerBounds.origin.y - overlay.bounds.origin.y);
            *source = SGRMorphCoverMeasured;
            return normalized;
        }
    }

    CGRect measured = SGRPlayerCoverFrameIn(overlay);
    if (!forceLayout && (CGRectIsNull(measured) || CGRectIsEmpty(measured))) {
        [overlay setNeedsLayout];
        [overlay layoutIfNeeded];
        measured = SGRPlayerCoverFrameIn(overlay);
    }

    if (!CGRectIsNull(measured) && !CGRectIsEmpty(measured)) {
        CGRect normalized = CGRectOffset(measured,
                                         containerBounds.origin.x - overlay.bounds.origin.x,
                                         containerBounds.origin.y - overlay.bounds.origin.y);
        SGRMorphRememberCoverRect(normalized, containerBounds, safeAreaTop, coverScale);
        *source = SGRMorphCoverMeasured;
        return normalized;
    }

    CGRect remembered;
    if (SGRMorphRememberedCoverRect(containerBounds, safeAreaTop, coverScale, &remembered, source)) {
        return remembered;
    }

    *source = SGRMorphCoverFallback;
    return SGRMorphFallbackPlayerCoverRect(containerBounds, safeAreaTop, coverScale);
}

static CGFloat SGRMorphLerp(CGFloat a, CGFloat b, CGFloat t) {
    return a + (b - a) * t;
}

static CGRect SGRMorphResolveStripFrameIn(UIView *container, UIView * _Nullable barSource) {
    if (!container) return CGRectNull;
    if (barSource) {
        CGRect s = SGRNowPlayingStripFrameIn(barSource);
        if (!CGRectIsNull(s)) return [container convertRect:s fromView:barSource];
    }
    if (container.window) {
        CGRect s = SGRNowPlayingStripFrameIn(container.window);
        if (!CGRectIsNull(s)) return [container convertRect:s fromView:container.window];
    }
    return SGRNowPlayingStripFrameIn(container);
}

#if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
// A still copy of the player's field for the morph's backdrop, the size of the screen: what the player shows behind it
// as it lands, held still as the player's own field is while it opens or closes.
static SGRArtworkField *SGRMorphMakeFieldCopy(CGRect containerBounds) {
    SGRArtworkField *copy = [[SGRArtworkField alloc] initWithFrame:CGRectMake(0.0, 0.0,
                                                                             containerBounds.size.width,
                                                                             containerBounds.size.height)];
    copy.autoresizingMask = UIViewAutoresizingNone;
    copy.userInteractionEnabled = NO;
    copy.bleed = UIEdgeInsetsZero;
    copy.motionHeld = YES;
    return copy;
}

@interface SGRMorphHeaderProxy : NSObject
@property (nonatomic, weak) UIView *sourceButton;
@property (nonatomic) CGFloat savedButtonAlpha;
@property (nonatomic, strong) UIVisualEffectView *glassView;
@property (nonatomic, strong) UIImageView *glyphView;
@property (nonatomic) CGPoint endLocalCenter; // center in overlay bounds (0..W, 0..H)
@end

@implementation SGRMorphHeaderProxy
@end
#endif

@implementation SGRMorphStage {
    __weak UIView *_containerView;
    __weak UIView *_originalSuperview;
    __weak UIView *_barSnapshot;
    __weak UIView *_barSource;
    UIVisualEffectView *_glassView;
    UIView *_rimView;
    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    NSMutableArray<SGRMorphHeaderProxy *> *_headerProxies;
    BOOL _headerProxiesMaterialized;
    #endif
    CGColorRef _originalOverlayBgColor;
    UIViewAutoresizing _originalOverlayAutoresizingMask;
    BOOL _glassEnabled;
    BOOL _hasBarArtwork;
    BOOL _lyricsOpen;
    BOOL _hidRealCover;
    BOOL _hidRealLyricsThumb;
    BOOL _morphActive;
    CGRect _coverAtInit; // the end rect as the stage was built, before any retarget
    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    __weak SGRArtworkField *_adoptedField;
    __weak UIImageView *_gradView;
    __weak UIView *_dimView;
    #endif
}

- (nullable instancetype)initWithContainer:(UIView *)container
                                   overlay:(UIView *)overlay
                               barSnapshot:(nullable UIView *)barSnapshot
                                 barSource:(nullable UIView *)barSource
                                presenting:(BOOL)presenting {
    if (!container || !overlay) return nil;

    CGFloat cardRadius = 0.0;
    CGRect cardRect = SGRNowPlayingCardFrameIn(container, &cardRadius);
    if (CGRectIsNull(cardRect) || CGRectIsEmpty(cardRect)) return nil;

    if (!(self = [super init])) return nil;

    _containerView = container;
    _overlayView = overlay;
    _barSnapshot = barSnapshot;
    _barSource = barSource;
    _originalSuperview = overlay.superview ?: container;

    CGRect containerBounds = container.bounds;
    CGRect barArtworkRect = SGRNowPlayingArtworkFrameIn(container);
    _hasBarArtwork = (!CGRectIsNull(barArtworkRect) && !CGRectIsEmpty(barArtworkRect));
    if (!_hasBarArtwork) {
        CGFloat side = fmin(32.0, fmax(16.0, cardRect.size.height - 16.0));
        CGFloat leading = (cardRect.size.height <= 50.0) ? 14.0 : 8.0;
        barArtworkRect = CGRectMake(cardRect.origin.x + leading,
                                    cardRect.origin.y + (cardRect.size.height - side) * 0.5,
                                    side,
                                    side);
    }

    CGFloat coverScale = SGRPlayerCoverScale();
    if (!isfinite(coverScale) || coverScale <= 0.0) coverScale = 1.0;

    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    SGRSetPlayerMorphActive(YES);
    _morphActive = YES;
    NSString *diagBefore = SGRMorphDiagSummary(overlay);
    UIView *closeOverlaySnapshot = (!presenting && overlay.window != nil)
        ? [overlay snapshotViewAfterScreenUpdates:NO]
        : nil;
    _usesOverlaySnapshot = (closeOverlaySnapshot != nil);
    #else
    UIView *closeOverlaySnapshot = nil;
    _usesOverlaySnapshot = NO;
    #endif

    if (!_usesOverlaySnapshot) {
        // Position overlay at containerBounds (y = 0) before layoutIfNeeded so safeAreaInsets.top
        // is active during cover measurement.
        _originalOverlayBgColor = CGColorRetain(overlay.layer.backgroundColor);
        _originalOverlayAutoresizingMask = overlay.autoresizingMask;
        overlay.autoresizingMask = UIViewAutoresizingNone;
        overlay.frame = containerBounds;
    }

    CGFloat safeTop = container.safeAreaInsets.top;
    BOOL lyricsOpen = SGRMorphLyricsOpen();
    _lyricsOpen = lyricsOpen;
    // On open, always force a layout pass while overlay is still in container at containerBounds
    // so warm opens never measure a stale pre-layout cover rect.
    SGRMorphCoverSource coverSource = SGRMorphCoverFallback;
    CGRect playerCoverRect = SGRMorphResolvePlayerCoverRect(overlay, containerBounds, safeTop, coverScale, presenting,
                                                            lyricsOpen, &coverSource);
    _coverSourceName = SGRMorphCoverSourceName(coverSource);
    _coverAtInit = playerCoverRect;
    CGRect liveCoverAfterLayout = lyricsOpen ? SGRPlayerLyricsThumbFrameIn(overlay) : SGRPlayerCoverFrameIn(overlay);
    _coldOpen = presenting && (CGRectIsNull(liveCoverAfterLayout) || CGRectIsEmpty(liveCoverAfterLayout));

    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    // Capture header button glass positions and glyphs BEFORE reparenting overlay into _sheetView
    // (whose initial frame sits at cardRect near the bottom where overlay.safeAreaInsets.top == 0).
    if (presenting && !_usesOverlaySnapshot) {
        [self _captureHeaderProxiesFromOverlay:overlay containerBounds:containerBounds];
    }
    if (!presenting && !SGRPlayerField() && !_usesOverlaySnapshot) {
        [overlay setNeedsLayout];
        [overlay layoutIfNeeded];
    }
    SGLog(@"[diag:morph] stage init pres=%d snap=%d cold=%d lyrics=%d safeT=%.1f scale=%.2f coverSrc=%@ resolvedCover=%@ | before: %@ | after: %@",
          presenting, _usesOverlaySnapshot, _coldOpen, lyricsOpen, safeTop, coverScale, _coverSourceName,
          NSStringFromCGRect(playerCoverRect),
          diagBefore, SGRMorphDiagSummary(overlay));
    #endif

    CGFloat stripHeight = SGRNowPlayingStripHeight();
    CGRect stripRect = (stripHeight > 0.0) ? SGRMorphResolveStripFrameIn(container, barSource) : CGRectNull;
    BOOL hasJamStrip = (stripHeight > 0.0 && !CGRectIsNull(stripRect) && !CGRectIsEmpty(stripRect));

    CGFloat targetCoverRadius = lyricsOpen ? SGRRadiusCover : (SGRPlayerCoverCornerRadius() * coverScale);
    BOOL hidesCoverAtTop = lyricsOpen ? !SGRPlayerLyricsThumbShown() : (SGRPlayerMotionShowing() || SGRPlayerSkinShowing());

    _endpoints = (SGRMorphEndpoints){
        .containerBounds = containerBounds,
        .cardRect = cardRect,
        .cardRadius = cardRadius,
        .screenRadius = SGRMorphScreenRadius(),
        .barArtworkRect = barArtworkRect,
        .barArtworkRadius = SGRNowPlayingArtworkCornerRadius(barArtworkRect.size.width),
        .playerCoverRect = playerCoverRect,
        .playerCoverRadius = targetCoverRadius,
        .safeAreaTop = safeTop,
        .coverScale = coverScale,
        .compact = SGRTabBarMinimized(),
        .animatedArtwork = hidesCoverAtTop,
        .hasJamStrip = hasJamStrip,
    };

    UIImage *artwork = SGRNowPlayingArtwork(NULL, NULL);
    SGRArtworkField *liveField = SGRPlayerField();
    UIColor *fillColor = liveField.fieldColor;
    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    SGRPlayerBackgroundKind playerBackground = SGRPlayerBackground();
    BOOL solidBackground = (playerBackground >= SGRPlayerBackgroundBlack);
    if (solidBackground) {
        fillColor = UIColor.blackColor;
    } else if (fillColor && CGColorEqualToColor(fillColor.CGColor, SGRNeutralField().CGColor)) {
        fillColor = nil;
    }
    #endif
    if (!fillColor) fillColor = SGRMorphSampleDarkenedColor(artwork);
    if (!fillColor) fillColor = UIColor.blackColor;

    // 1. Background dimming scrim behind sheetPositionHost.
    _scrimView = [[UIView alloc] initWithFrame:containerBounds];
    _scrimView.backgroundColor = UIColor.blackColor;
    _scrimView.alpha = 0.0;
    _scrimView.userInteractionEnabled = NO;
    _scrimView.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    [container addSubview:_scrimView];

    // 2. Non-clipping vertical position carrier so close position spring never collides with size spring on CALayer.position.
    _sheetPositionHost = [[UIView alloc] initWithFrame:containerBounds];
    _sheetPositionHost.backgroundColor = UIColor.clearColor;
    _sheetPositionHost.clipsToBounds = NO;
    _sheetPositionHost.autoresizesSubviews = NO;
    _sheetPositionHost.userInteractionEnabled = NO;
    _sheetPositionHost.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    [container addSubview:_sheetPositionHost];

    // 3. Unified clipping morph sheet inside sheetPositionHost.
    CGRect initialSheetFrame = CGRectOffset(presenting ? cardRect : containerBounds,
                                            -containerBounds.origin.x,
                                            -containerBounds.origin.y);
    _sheetView = [[UIView alloc] initWithFrame:initialSheetFrame];
    _sheetView.clipsToBounds = YES;
    _sheetView.autoresizesSubviews = YES;
    _sheetView.layer.cornerCurve = kCACornerCurveContinuous;
    _sheetView.layer.cornerRadius = presenting ? cardRadius : _endpoints.screenRadius;
    _sheetView.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    _sheetView.userInteractionEnabled = NO;
    _sheetView.backgroundColor = UIColor.clearColor;
    [_sheetPositionHost addSubview:_sheetView];

    // 3a. Live Liquid Glass layer inside sheetView (never animated by alpha).
    _glassEnabled = YES;
    _glassView = [[UIVisualEffectView alloc] initWithEffect:SGRMorphBarGlassEffect()];
    _glassView.frame = _sheetView.bounds;
    _glassView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _glassView.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    _glassView.userInteractionEnabled = NO;
    SGShapeGlass(_glassView, _sheetView.layer.cornerRadius, NO);
    [_sheetView addSubview:_glassView];

    _rimView = [[UIView alloc] initWithFrame:_glassView.contentView.bounds];
    _rimView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _rimView.userInteractionEnabled = NO;
    _rimView.backgroundColor = UIColor.clearColor;
    _rimView.layer.borderColor = [UIColor colorWithWhite:1.0 alpha:0.14].CGColor;
    _rimView.layer.borderWidth = 0.5;
    _rimView.layer.cornerCurve = kCACornerCurveContinuous;
    _rimView.layer.cornerRadius = _sheetView.layer.cornerRadius;
    [_glassView.contentView addSubview:_rimView];

    // 3b. Opaque backdrop bridge (clipped by _sheetView), sitting below overlay so player UI
    // fades in early over the expanding translucent Liquid Glass sheet (matching Apple Music).
    _backdropAboveOverlay = NO;
    _backdropFillView = [[UIView alloc] initWithFrame:_sheetView.bounds];
    _backdropFillView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _backdropFillView.clipsToBounds = YES;
    _backdropFillView.userInteractionEnabled = NO;
    _backdropFillView.backgroundColor = fillColor;

    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    UIView *backdropProxy = nil;
    SGRArtworkField *proxyField = nil;
    if (!presenting && liveField && liveField.window != nil && liveField.bounds.size.width > 1.0) {
        backdropProxy = [liveField snapshotViewAfterScreenUpdates:NO];
        if (backdropProxy) {
            CGRect fieldInContainer = [liveField convertRect:liveField.bounds toView:container];
            backdropProxy.frame = CGRectOffset(fieldInContainer,
                                               -containerBounds.origin.x,
                                               -containerBounds.origin.y);
            backdropProxy.autoresizingMask = UIViewAutoresizingNone;
            backdropProxy.userInteractionEnabled = NO;
            [_backdropFillView addSubview:backdropProxy];
            _backdropSourceName = @"snapshot";
        }
    }
    if (!backdropProxy) {
        BOOL liveFieldReady = (liveField != nil &&
                               liveField.fieldColor != nil &&
                               !CGColorEqualToColor(liveField.fieldColor.CGColor, SGRNeutralField().CGColor));
        if (liveFieldReady) {
            proxyField = SGRMorphMakeFieldCopy(containerBounds);
            [_backdropFillView addSubview:proxyField];
            [proxyField copyVisualStateFrom:liveField];
            _backdropSourceName = (liveField.solidBlack && playerBackground == SGRPlayerBackgroundPhoto && !liveField.photo)
                ? @"estimate"
                : @"field";
        } else if (solidBackground) {
            proxyField = SGRMorphMakeFieldCopy(containerBounds);
            [_backdropFillView addSubview:proxyField];
            SGRPlayerFieldSetBackground(proxyField, playerBackground);
            _backdropSourceName = (playerBackground == SGRPlayerBackgroundPhoto && !proxyField.photo)
                ? @"estimate"
                : @"field";
        } else {
            _backdropSourceName = @"estimate";
            // Cold open (or liveField still neutral while async SGRPalette runs): paint a smooth
            // synchronous artwork-colored backdrop immediately on frame 0 so the sheet never flashes black.
            // Bind gradView/dimView to _backdropFillView.bounds with FlexibleWidth|Height so they track
            // every expansion frame (including spring overshoot) without exposing raw backgroundColor.
            UIImage *instantImg = SGRMorphMakeInstantBackdropImage(artwork);
            if (instantImg) {
                UIImageView *gradView = [[UIImageView alloc] initWithImage:instantImg];
                gradView.frame = _backdropFillView.bounds;
                gradView.contentMode = UIViewContentModeScaleToFill;
                gradView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
                gradView.userInteractionEnabled = NO;
                [_backdropFillView addSubview:gradView];
                _gradView = gradView;

                UIView *dimView = [[UIView alloc] initWithFrame:_backdropFillView.bounds];
                dimView.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.55];
                dimView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
                dimView.userInteractionEnabled = NO;
                [_backdropFillView addSubview:dimView];
                _dimView = dimView;
            }
        }
    }
    if (_coldOpen) {
        SGLog(@"[DIAG:morph-cold] init src=%@ art=%d grad=%@ bdFrame=%@ glass=%d",
              _backdropSourceName ?: @"?", artwork != nil,
              _gradView ? NSStringFromCGRect(_gradView.frame) : @"none",
              NSStringFromCGRect(_backdropFillView.frame), _glassEnabled);
    }
    #endif

    // 3c. Player content inside _sheetView:
    // - On close with snapshot: host a snapshot (preserving live iOS 26 button glass) while leaving
    //   the real overlay untouched in container so interactive drag-down never shifts safeAreaInsets
    //   or reparents an active NPVScrollViewController pan gesture.
    // - On open (or fallback): reparent overlay at unscaled 1.0x, top-anchored at {0, 0}.
    if (_usesOverlaySnapshot && closeOverlaySnapshot) {
        [_sheetView addSubview:_backdropFillView];

        UIView *closeHolder = [[UIView alloc] initWithFrame:(CGRect){ CGPointZero, containerBounds.size }];
        closeHolder.backgroundColor = UIColor.clearColor;
        closeHolder.clipsToBounds = NO;
        closeHolder.autoresizingMask = UIViewAutoresizingNone;
        closeHolder.userInteractionEnabled = NO;

        closeOverlaySnapshot.frame = closeHolder.bounds;
        closeOverlaySnapshot.autoresizingMask = UIViewAutoresizingNone;
        closeOverlaySnapshot.userInteractionEnabled = NO;
        [closeHolder addSubview:closeOverlaySnapshot];

        #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
        // Patch the static cover region inside the close snapshot with the matching artwork field
        // slice (without putting a CALayer.mask on the snapshot, which would break its header glass)
        // so shrinking _coverView leaves no static ghost cover behind it.
        if (!_endpoints.animatedArtwork && artwork && _hasBarArtwork) {
            CGRect coverLocal = CGRectOffset(_endpoints.playerCoverRect,
                                             -containerBounds.origin.x,
                                             -containerBounds.origin.y);
            UIView *coverPatch = nil;
            if (liveField && liveField.window != nil && liveField.bounds.size.width > 1.0 &&
                [liveField respondsToSelector:@selector(resizableSnapshotViewFromRect:afterScreenUpdates:withCapInsets:)]) {
                CGRect holeInField = [liveField convertRect:_endpoints.playerCoverRect fromView:container];
                CGRect clamped = CGRectIntersection(holeInField, liveField.bounds);
                if (!CGRectIsEmpty(clamped)) {
                    coverPatch = [liveField resizableSnapshotViewFromRect:clamped
                                                      afterScreenUpdates:NO
                                                           withCapInsets:UIEdgeInsetsZero];
                }
            }
            if (!coverPatch) {
                coverPatch = [[UIView alloc] initWithFrame:coverLocal];
                coverPatch.backgroundColor = fillColor;
            }
            coverPatch.frame = coverLocal;
            coverPatch.clipsToBounds = YES;
            coverPatch.layer.cornerCurve = kCACornerCurveContinuous;
            coverPatch.layer.cornerRadius = _endpoints.playerCoverRadius;
            coverPatch.userInteractionEnabled = NO;
            [closeHolder addSubview:coverPatch];
        }
        #endif

        _playerContentView = closeHolder;
        [_sheetView addSubview:closeHolder];
        overlay.alpha = 0.0;
    } else {
        overlay.layer.backgroundColor = NULL;
        overlay.layer.sublayerTransform = CATransform3DIdentity;
        overlay.layer.mask = nil;
        overlay.frame = (CGRect){ CGPointZero, containerBounds.size };
        _playerContentView = overlay;
        if (_backdropAboveOverlay) {
            [_sheetView addSubview:overlay];
            [_sheetView addSubview:_backdropFillView];
        } else {
            [_sheetView addSubview:_backdropFillView];
            [_sheetView addSubview:overlay];
        }
    }
    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    if (proxyField) {
        if (!proxyField.window && proxyField.backdropHeight <= 0.0) {
            proxyField.backdropHeight = containerBounds.size.height;
        }
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        [proxyField setNeedsLayout];
        [proxyField layoutIfNeeded];
        [CATransaction commit];
    }
    #endif

    // 3d. Top-pinned mini-player content container cropped strictly to cardRect and horizontally centered.
    CGFloat barOriginX = SGRMorphCenteredBarOriginX(_sheetView, cardRect.size.width);
    _barContentView = [[UIView alloc] initWithFrame:CGRectMake(barOriginX, 0.0, cardRect.size.width, cardRect.size.height)];
    _barContentView.clipsToBounds = YES;
    _barContentView.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
    _barContentView.userInteractionEnabled = NO;
    UIImage *cleanBarImage = nil;
    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    // The close renders the bar afresh too: Spotify's barSnapshot was taken when the player opened, so after a
    // skip in the player it showed the old song until the real bar came back (issue #7).
    cleanBarImage = presenting ? SGRNowPlayingBarCleanContentImage() : SGRNowPlayingBarLiveContentImage();
    #endif
    if (cleanBarImage) {
        if (barSnapshot) {
            [barSnapshot removeFromSuperview];
        }
        UIImageView *cleanBarView = [[UIImageView alloc] initWithImage:cleanBarImage];
        cleanBarView.frame = _barContentView.bounds;
        cleanBarView.contentMode = UIViewContentModeScaleToFill;
        cleanBarView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        cleanBarView.userInteractionEnabled = NO;
        [_barContentView addSubview:cleanBarView];
    } else if (barSnapshot) {
        CGPoint cardOffset = [self _cardOffsetInSnapshot:barSnapshot
                                               barSource:barSource
                                               container:container
                                                cardRect:cardRect
                                             stripHeight:stripHeight];
        barSnapshot.frame = CGRectMake(-cardOffset.x,
                                       -cardOffset.y,
                                       barSnapshot.bounds.size.width,
                                       barSnapshot.bounds.size.height);
        [_barContentView addSubview:barSnapshot];
    }
    [_sheetView addSubview:_barContentView];

    // 3e. Flown artwork image view and matching drop-shadow plate clipped inside sheetView above playerContentView.
    CGSize endCoverSize = _endpoints.playerCoverRect.size;
    CGRect shadowBounds = CGRectMake(0.0, 0.0, fmax(1.0, endCoverSize.width), fmax(1.0, endCoverSize.height));
    _coverShadowView = [[UIView alloc] initWithFrame:shadowBounds];
    _coverShadowView.bounds = shadowBounds;
    _coverShadowView.backgroundColor = UIColor.clearColor;
    _coverShadowView.clipsToBounds = NO;
    _coverShadowView.userInteractionEnabled = NO;
    _coverShadowView.layer.shadowColor = UIColor.blackColor.CGColor;
    CGFloat shadowOpacity = 0.0, shadowRadius = 0.0, shadowDrop = 0.0;
    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    BOOL coverPaused = SGPlayerState().isPaused && !SGRReduceMotion();
    #else
    BOOL coverPaused = (coverScale < 0.99);
    #endif
    if (!_lyricsOpen) {
        SGRPlayerCoverShadowValues(coverPaused, &shadowOpacity, &shadowRadius, &shadowDrop);
    }
    _coverShadowView.layer.shadowOpacity = (float)shadowOpacity;
    _coverShadowView.layer.shadowRadius = shadowRadius;
    _coverShadowView.layer.shadowOffset = CGSizeMake(0.0, shadowDrop);
    _coverShadowView.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:shadowBounds
                                                                   cornerRadius:_endpoints.playerCoverRadius].CGPath;

    _coverView = [[UIImageView alloc] initWithImage:artwork];
    _coverView.contentMode = UIViewContentModeScaleAspectFill;
    _coverView.clipsToBounds = YES;
    _coverView.autoresizingMask = UIViewAutoresizingNone;
    _coverView.layer.cornerCurve = kCACornerCurveContinuous;
    _coverView.userInteractionEnabled = NO;
    if (!artwork || !_hasBarArtwork) {
        _coverView.hidden = YES;
        _coverShadowView.hidden = YES;
    } else if (_usesOverlaySnapshot) {
        // Close snapshot already carries the real cover's drop shadow around the patched cutout.
        _coverShadowView.hidden = YES;
    } else if (_lyricsOpen) {
        SGRPlayerSetLyricsThumbHidden(YES);
        _hidRealLyricsThumb = YES;
    } else {
        SGRPlayerSetCoverHidden(YES);
        _hidRealCover = YES;
    }
    [_sheetView addSubview:_coverView];
    [_sheetView insertSubview:_coverShadowView belowSubview:_coverView];

    // 4. Isolated Jam strip outside sheetPositionHost/sheetView so it never stretches with the card.
    if (hasJamStrip) {
        _jamStripView = [[UIView alloc] initWithFrame:stripRect];
        _jamStripView.clipsToBounds = YES;
        _jamStripView.userInteractionEnabled = NO;
        _jamStripView.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;

        UIView *stripSnap = nil;
        if (barSource) {
            CGRect stripInBar = [barSource convertRect:stripRect fromView:container];
            if ([barSource respondsToSelector:@selector(resizableSnapshotViewFromRect:afterScreenUpdates:withCapInsets:)]) {
                stripSnap = [barSource resizableSnapshotViewFromRect:stripInBar
                                                afterScreenUpdates:NO
                                                     withCapInsets:UIEdgeInsetsZero];
            }
            if (!stripSnap) {
                stripSnap = [barSource snapshotViewAfterScreenUpdates:NO];
                if (stripSnap) {
                    stripSnap.frame = CGRectMake(-stripInBar.origin.x,
                                                 -stripInBar.origin.y,
                                                 barSource.bounds.size.width,
                                                 barSource.bounds.size.height);
                }
            }
        }
        if (stripSnap) {
            [_jamStripView addSubview:stripSnap];
        }
        [container addSubview:_jamStripView];
    }

    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    if (presenting && !_usesOverlaySnapshot) {
        [self _attachHeaderProxiesToContainer:container];
    }
    #endif

    return self;
}

#if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
static UIImage *SGRMorphRenderButtonGlyph(UIView *button, UIView *glassSubview) {
    CGSize sz = button.bounds.size;
    if (sz.width < 1.0 || sz.height < 1.0) return nil;
    CGFloat prevGlassAlpha = glassSubview.alpha;
    glassSubview.alpha = 0.0;
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
    fmt.opaque = NO;
    fmt.scale = 0.0;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:sz format:fmt];
    UIImage *img = [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        [button.layer renderInContext:ctx.CGContext];
    }];
    glassSubview.alpha = prevGlassAlpha;
    return img;
}

- (CGPoint)_headerProxyCenterForLocalCenter:(CGPoint)localCenter
                                  sheetRect:(CGRect)sheetRect
                                playerScale:(CGFloat)playerScale
                              playerOffsetY:(CGFloat)playerOffsetY {
    CGFloat midX = _endpoints.containerBounds.size.width * 0.5;
    CGFloat midY = _endpoints.containerBounds.size.height * 0.5;
    CGFloat s = (isfinite(playerScale) && playerScale > 0.0) ? playerScale : 1.0;
    CGFloat offY = isfinite(playerOffsetY) ? playerOffsetY : 0.0;
    CGFloat xInSheet = midX + (localCenter.x - midX) * s;
    CGFloat yInSheet = midY + (localCenter.y - midY) * s + offY;
    return CGPointMake(sheetRect.origin.x + xInSheet, sheetRect.origin.y + yInSheet);
}

static BOOL SGRMorphViewVisibleInOverlay(UIView *view, UIView *overlay) {
    for (UIView *v = view; v && v != overlay; v = v.superview) {
        if (v.hidden || v.alpha < 0.05) return NO;
    }
    return view != nil;
}

- (void)_captureHeaderProxiesFromOverlay:(UIView *)overlay containerBounds:(CGRect)containerBounds {
    if (!overlay) return;
    NSArray<NSArray<NSString *> *> *buttonGroups = @[
        @[@"now-playing-minimize-button", @"mobile-nowplaying-close-button"],
        @[@"Context menu"],
    ];
    NSMutableArray<SGRMorphHeaderProxy *> *proxies = [NSMutableArray array];
    for (NSArray<NSString *> *ids in buttonGroups) {
        UIView *btn = nil;
        for (NSString *ident in ids) {
            btn = SGRMorphDiagFindById(overlay, ident, 0);
            if (btn) break;
        }
        // Upstream #555 fades Spotify's top-left/top-right header buttons (or their single-child
        // wrapper view) to alpha 0 behind the grabber bar; skip any hidden/transparent button or
        // ancestor so ghost glass circles never materialize at the top corners during morph.
        if (!SGRMorphViewVisibleInOverlay(btn, overlay)) continue;
        if (btn.bounds.size.width < 1.0 || btn.bounds.size.height < 1.0) continue;

        UIVisualEffectView *glassSub = nil;
        for (UIView *sub in btn.subviews) {
            if ([sub isKindOfClass:UIVisualEffectView.class] &&
                !sub.hidden &&
                sub.alpha >= 0.05 &&
                sub.bounds.size.width > 1.0 &&
                sub.bounds.size.height > 1.0) {
                glassSub = (UIVisualEffectView *)sub;
                break;
            }
        }
        if (!glassSub || !glassSub.effect) continue;

        CGRect glassInOverlay = [overlay convertRect:glassSub.bounds fromView:glassSub];
        if (CGRectIsNull(glassInOverlay) || CGRectIsEmpty(glassInOverlay)) continue;

        UIImage *glyphImg = SGRMorphRenderButtonGlyph(btn, glassSub);
        if (!glyphImg) continue;

        CGSize glassSize = glassInOverlay.size;
        CGPoint endLocalCenter = CGPointMake(CGRectGetMidX(glassInOverlay) - overlay.bounds.origin.x,
                                             CGRectGetMidY(glassInOverlay) - overlay.bounds.origin.y);

        UIVisualEffectView *proxyGlass = [[UIVisualEffectView alloc] initWithEffect:nil];
        proxyGlass.bounds = CGRectMake(0.0, 0.0, glassSize.width, glassSize.height);
        proxyGlass.center = CGPointMake(containerBounds.origin.x + endLocalCenter.x,
                                        containerBounds.origin.y + endLocalCenter.y);
        proxyGlass.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        proxyGlass.userInteractionEnabled = NO;
        proxyGlass.contentView.clipsToBounds = NO;
        SGShapeGlass(proxyGlass, MIN(glassSize.width, glassSize.height) * 0.5, YES);

        UIImageView *glyphView = [[UIImageView alloc] initWithImage:glyphImg];
        glyphView.frame = CGRectMake((glassSize.width - btn.bounds.size.width) * 0.5,
                                     (glassSize.height - btn.bounds.size.height) * 0.5,
                                     btn.bounds.size.width,
                                     btn.bounds.size.height);
        glyphView.contentMode = UIViewContentModeCenter;
        glyphView.userInteractionEnabled = NO;
        glyphView.alpha = 0.0;
        [proxyGlass.contentView addSubview:glyphView];

        SGRMorphHeaderProxy *proxy = [SGRMorphHeaderProxy new];
        proxy.sourceButton = btn;
        proxy.savedButtonAlpha = btn.alpha;
        proxy.glassView = proxyGlass;
        proxy.glyphView = glyphView;
        proxy.endLocalCenter = endLocalCenter;
        btn.alpha = 0.0;
        [proxies addObject:proxy];
    }
    if (proxies.count > 0) {
        _headerProxies = proxies;
        _headerProxiesMaterialized = NO;
        SGLog(@"[diag:morph] headerProxies=%lu firstEnd=%@ sz=%.0fx%.0f",
              (unsigned long)proxies.count,
              NSStringFromCGPoint(proxies.firstObject.endLocalCenter),
              proxies.firstObject.glassView.bounds.size.width,
              proxies.firstObject.glassView.bounds.size.height);
    }
}

- (void)_attachHeaderProxiesToContainer:(UIView *)container {
    if (!container) return;
    for (SGRMorphHeaderProxy *proxy in _headerProxies) {
        [container addSubview:proxy.glassView];
    }
}
#endif

- (void)dealloc {
    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    if (_morphActive) {
        _morphActive = NO;
        SGRSetPlayerMorphActive(NO);
    }
    #endif
    CGColorRelease(_originalOverlayBgColor);
    _originalOverlayBgColor = NULL;
}

- (CGPoint)_cardOffsetInSnapshot:(UIView *)barSnapshot
                       barSource:(nullable UIView *)barSource
                       container:(UIView *)container
                        cardRect:(CGRect)cardRect
                     stripHeight:(CGFloat)stripHeight {
    CGRect barFrameInContainer = CGRectNull;
    if (barSource && barSource.window && container.window) {
        barFrameInContainer = [container convertRect:barSource.bounds fromView:barSource];
    } else if (barSnapshot.superview == container) {
        barFrameInContainer = barSnapshot.frame;
    } else if (barSnapshot.superview && barSnapshot.superview != _barContentView &&
               barSnapshot.superview.window && container.window) {
        barFrameInContainer = [container convertRect:barSnapshot.frame fromView:barSnapshot.superview];
    }

    if (!CGRectIsNull(barFrameInContainer) && !CGRectIsEmpty(barFrameInContainer)) {
        return CGPointMake(cardRect.origin.x - barFrameInContainer.origin.x,
                           cardRect.origin.y - barFrameInContainer.origin.y);
    }

    return CGPointMake(fmax(0.0, (barSnapshot.bounds.size.width - cardRect.size.width) * 0.5),
                       fmax(0.0, stripHeight));
}

- (void)applyState:(SGRMorphFrameState)state {
    if (_tornDown) return;

    if (!CGPointEqualToPoint(_sheetView.layer.anchorPoint, CGPointMake(0.5, 0.5))) {
        _sheetView.layer.anchorPoint = CGPointMake(0.5, 0.5);
    }
    _sheetPositionHost.frame = _endpoints.containerBounds;
    CGRect localSheetRect = CGRectOffset(state.sheetRect,
                                         -_endpoints.containerBounds.origin.x,
                                         -_endpoints.containerBounds.origin.y);
    [self applySheetFrame:localSheetRect cornerRadius:state.sheetCornerRadius];

    _rimView.alpha = fmax(0.0, 1.0 - state.backdropAlpha);
    if (_backdropAboveOverlay) {
        if (state.backdropAlpha < 0.999) {
            _backdropFillView.alpha = state.backdropAlpha;
            _playerContentView.alpha = 0.0;
        } else {
            _backdropFillView.alpha = fmax(0.0, 1.0 - state.playerAlpha);
            _playerContentView.alpha = 1.0;
        }
    } else {
        _backdropFillView.alpha = state.backdropAlpha;
        _playerContentView.alpha = state.playerAlpha;
    }
    _playerContentView.transform = CGAffineTransformIdentity;
    _playerContentView.frame = (CGRect){ CGPointZero, _endpoints.containerBounds.size };
    CGFloat pScale = (isfinite(state.playerScale) && state.playerScale > 0.0) ? state.playerScale : 1.0;
    CGFloat pOffY = isfinite(state.playerOffsetY) ? state.playerOffsetY : 0.0;
    if (fabs(pScale - 1.0) > 1e-4 || fabs(pOffY) > 1e-3) {
        _playerContentView.transform = CGAffineTransformConcat(
            CGAffineTransformMakeScale(pScale, pScale),
            CGAffineTransformMakeTranslation(0.0, pOffY));
    }

    _barContentView.alpha = state.barContentAlpha;
    _coverView.frame = state.coverRect;
    _coverView.layer.cornerRadius = state.coverCornerRadius;
    _coverView.alpha = state.coverAlpha;
    [self syncCoverShadowToFrame:state.coverRect];
    _coverShadowView.alpha = _usesOverlaySnapshot ? 0.0 : state.coverShadowAlpha;

    _scrimView.alpha = state.scrimAlpha;
    _jamStripView.alpha = state.jamStripAlpha;

    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    for (SGRMorphHeaderProxy *proxy in _headerProxies) {
        proxy.glassView.center = [self _headerProxyCenterForLocalCenter:proxy.endLocalCenter
                                                              sheetRect:state.sheetRect
                                                            playerScale:pScale
                                                          playerOffsetY:pOffY];
    }
    [self setHeaderProxiesMaterialized:(state.playerAlpha > 0.25)];
    #endif

    [self setGlassEnabled:state.glassActive];
}

- (void)applySheetFrame:(CGRect)frame cornerRadius:(CGFloat)radius {
    if (_tornDown) return;
    _sheetView.frame = frame;
    [self applyCornerRadius:radius];
}

- (void)applyCornerRadius:(CGFloat)radius {
    if (_tornDown) return;
    _sheetView.layer.cornerRadius = radius;
    SGShapeGlass(_glassView, radius, NO);
    _rimView.layer.cornerRadius = radius;
}

- (void)setGlassEnabled:(BOOL)enabled {
    if (_tornDown || _glassEnabled == enabled) return;
    _glassEnabled = enabled;
    _glassView.effect = enabled ? SGRMorphBarGlassEffect() : nil;
}

- (void)disableSheetClipping {
    if (_tornDown) return;
    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    for (NSString *key in [_sheetView.layer.animationKeys copy]) {
        if ([key hasPrefix:@"cornerRadius"]) {
            [_sheetView.layer removeAnimationForKey:key];
        }
    }
    #endif
    _glassEnabled = NO;
    _glassView.effect = nil;
    [_glassView removeFromSuperview];
    _sheetView.clipsToBounds = NO;
    _sheetView.layer.cornerRadius = 0.0;
}

- (void)applyHeaderProxiesToEnd {
    if (_tornDown) return;
    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    for (SGRMorphHeaderProxy *proxy in _headerProxies) {
        proxy.glassView.center = CGPointMake(_endpoints.containerBounds.origin.x + proxy.endLocalCenter.x,
                                             _endpoints.containerBounds.origin.y + proxy.endLocalCenter.y);
    }
    #endif
}

- (void)setHeaderProxiesMaterialized:(BOOL)materialized {
    if (_tornDown) return;
    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    if (_headerProxies.count == 0 || _headerProxiesMaterialized == materialized) return;
    _headerProxiesMaterialized = materialized;
    for (SGRMorphHeaderProxy *proxy in _headerProxies) {
        proxy.glassView.effect = materialized ? SGGlassEffect() : nil;
        proxy.glyphView.alpha = materialized ? 1.0 : 0.0;
    }
    #else
    (void)materialized;
    #endif
}

// On a cold open the player's field does not exist when the stage is built (Spotify makes its background plane about
// 0.1 s into the open), so the backdrop starts as an estimate from the bar's artwork: darker, and blurred from 12 px.
// The player's own field sits inside the overlay, which a cold open keeps hidden until Spotify has laid the player out,
// so without this the estimate stayed until the teardown and was then swapped for the field at once (mark 70, frame 29).
// Once that field has read the artwork, a still copy of it goes over the estimate, so the backdrop the morph lands on
// is the field the player shows. The copy comes back at alpha 0 for the caller to fade in; nil when there is nothing
// to do (not an estimate, already done, or the field not read yet).
- (nullable UIView *)adoptLivePlayerFieldIfReady {
    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    if (_tornDown || _adoptedField || ![_backdropSourceName isEqualToString:@"estimate"]) return nil;
    SGRArtworkField *liveField = SGRPlayerField();
    if (!liveField) return nil;
    BOOL ready = liveField.solidBlack
        ? (SGRPlayerBackground() != SGRPlayerBackgroundPhoto || liveField.photo != nil)
        : liveField.artworkRead;
    if (!ready) return nil;
    if (!liveField.solidBlack && liveField.fluid) {
        // In Fluid mode, artworkRead flips when SGRPalette finishes, before SGRFluidLayer's
        // async CIGaussianBlur populates its copy layers; adopting early shows solid black.
        Class fluidCls = NSClassFromString(@"SGRFluidLayer");
        if (fluidCls) {
            BOOL fluidReady = NO;
            for (CALayer *sub in liveField.layer.sublayers) {
                if ([sub isKindOfClass:fluidCls]) {
                    fluidReady = (sub.sublayers.firstObject.contents != nil);
                    break;
                }
            }
            if (!fluidReady) return nil;
        }
    }
    CGRect containerBounds = _endpoints.containerBounds;
    SGRArtworkField *copy = SGRMorphMakeFieldCopy(_backdropFillView.bounds);
    copy.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    copy.alpha = 0.0;
    [_backdropFillView addSubview:copy];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [copy copyVisualStateFrom:liveField];
    UIView *container = _containerView;
    if (!container.window && copy.backdropHeight <= 0.0) copy.backdropHeight = containerBounds.size.height;
    [copy setNeedsLayout];
    [copy layoutIfNeeded];
    [CATransaction commit];
    _adoptedField = copy;
    _backdropSourceName = @"adopted";
    return copy;
    #else
    return nil;
    #endif
}

#if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
// What the backdrop shows against what the player's field shows, for the teardown's line.
- (NSString *)_backdropDiag {
    SGRArtworkField *live = SGRPlayerField();
    UIColor *liveColor = live.fieldColor;
    UIColor *shown = _adoptedField ? _adoptedField.fieldColor : _backdropFillView.backgroundColor;
    BOOL same = liveColor && shown && CGColorEqualToColor(liveColor.CGColor, shown.CGColor);
    return [NSString stringWithFormat:@"backdrop=%@ alpha=%.2f color=%@ live=%@ read=%d same=%d",
            _backdropSourceName ?: @"?", _adoptedField ? (_adoptedField.layer.presentationLayer ?: _adoptedField.layer).opacity : 1.0f,
            shown, liveColor, live.artworkRead, same];
}
#endif

- (BOOL)isOverlayContentReady {
    if (_tornDown || !_overlayView) return NO;
    CGRect measured = _lyricsOpen ? SGRPlayerLyricsThumbFrameIn(_overlayView) : SGRPlayerCoverFrameIn(_overlayView);
    return !CGRectIsNull(measured) && !CGRectIsEmpty(measured);
}

- (BOOL)refreshLiveCoverRectIfNeeded {
    if (_tornDown || !_overlayView) return NO;
    CGRect measured = _lyricsOpen ? SGRPlayerLyricsThumbFrameIn(_overlayView) : SGRPlayerCoverFrameIn(_overlayView);
    if (CGRectIsNull(measured) || CGRectIsEmpty(measured)) return NO;
    CGRect containerBounds = _endpoints.containerBounds;
    CGRect normalized = CGRectOffset(measured,
                                     containerBounds.origin.x - _overlayView.bounds.origin.x,
                                     containerBounds.origin.y - _overlayView.bounds.origin.y);
    CGRect prev = _endpoints.playerCoverRect;
    if (SGRMorphRectsClose(normalized, prev)) return NO;
    _endpoints.playerCoverRect = normalized;
    if (!_lyricsOpen) {
        SGRMorphRememberCoverRect(normalized, containerBounds, _endpoints.safeAreaTop, _endpoints.coverScale);
    }
    CGRect shadowBounds = CGRectMake(0.0, 0.0, fmax(1.0, normalized.size.width), fmax(1.0, normalized.size.height));
    _coverShadowView.bounds = shadowBounds;
    _coverShadowView.layer.shadowPath = [UIBezierPath bezierPathWithRoundedRect:shadowBounds
                                                                   cornerRadius:_endpoints.playerCoverRadius].CGPath;
    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    SGLog(@"[diag:morph] retargeted live cover %@ -> %@ (dy=%.1f, planned from %@)",
          NSStringFromCGRect(prev), NSStringFromCGRect(normalized),
          normalized.origin.y - prev.origin.y, _coverSourceName);
    #endif
    return YES;
}

- (void)setRimAlpha:(CGFloat)alpha {
    if (_tornDown) return;
    _rimView.alpha = alpha;
}

- (void)applySheetSize:(CGSize)size
          cornerRadius:(CGFloat)radius
             coverSize:(CGSize)coverSize
           coverRadius:(CGFloat)coverRadius {
    if (_tornDown) return;

    CGFloat fullW = _endpoints.containerBounds.size.width;
    CGFloat cardW = _endpoints.cardRect.size.width;
    CGFloat targetSheetMidX = CGRectGetMidX(_endpoints.cardRect) - _endpoints.containerBounds.origin.x;
    CGFloat startSheetMidX = CGRectGetMidX(_endpoints.containerBounds) - _endpoints.containerBounds.origin.x;
    CGFloat sheetMidX = targetSheetMidX;
    if (fabs(fullW - cardW) > 0.5) {
        CGFloat frac = fmax(0.0, fmin(1.0, (fullW - size.width) / (fullW - cardW)));
        sheetMidX = SGRMorphLerp(startSheetMidX, targetSheetMidX, frac);
    }

    CGRect sb = _sheetView.bounds;
    sb.size = size;
    _sheetView.bounds = sb;
    _sheetView.center = CGPointMake(sheetMidX, _sheetView.center.y);
    [self applyCornerRadius:radius];

    CGRect startCoverLocal = CGRectOffset(_endpoints.playerCoverRect,
                                          -_endpoints.containerBounds.origin.x,
                                          -_endpoints.containerBounds.origin.y);
    CGRect endCoverLocal = CGRectOffset(_endpoints.barArtworkRect,
                                        -_endpoints.cardRect.origin.x,
                                        -_endpoints.cardRect.origin.y);
    CGFloat coverMidX = CGRectGetMidX(endCoverLocal);
    CGFloat coverMidY = CGRectGetMidY(endCoverLocal);
    if (fabs(startCoverLocal.size.width - endCoverLocal.size.width) > 0.5) {
        CGFloat cFrac = fmax(0.0, fmin(1.0, (startCoverLocal.size.width - coverSize.width) /
                                             (startCoverLocal.size.width - endCoverLocal.size.width)));
        coverMidX = SGRMorphLerp(CGRectGetMidX(startCoverLocal), CGRectGetMidX(endCoverLocal), cFrac);
        coverMidY = SGRMorphLerp(CGRectGetMidY(startCoverLocal), CGRectGetMidY(endCoverLocal), cFrac);
    }

    CGRect cb = _coverView.bounds;
    cb.size = coverSize;
    _coverView.bounds = cb;
    _coverView.center = CGPointMake(coverMidX, coverMidY);
    _coverView.layer.cornerRadius = coverRadius;
    [self _syncCoverShadowToCenter:CGPointMake(coverMidX, coverMidY) size:coverSize];
}

- (void)_syncCoverShadowToCenter:(CGPoint)center size:(CGSize)size {
    if (_tornDown) return;
    CGFloat endW = fmax(1.0, _coverShadowView.bounds.size.width);
    CGFloat endH = fmax(1.0, _coverShadowView.bounds.size.height);
    CGFloat sx = size.width / endW;
    CGFloat sy = size.height / endH;
    _coverShadowView.center = center;
    _coverShadowView.transform = CGAffineTransformMakeScale(sx, sy);
}

- (void)syncCoverShadowToFrame:(CGRect)coverFrame {
    [self _syncCoverShadowToCenter:CGPointMake(CGRectGetMidX(coverFrame), CGRectGetMidY(coverFrame))
                              size:coverFrame.size];
}

- (void)applySheetHostCenterY:(CGFloat)hostMidY {
    if (_tornDown) return;
    _sheetPositionHost.center = CGPointMake(_sheetPositionHost.center.x, hostMidY);
}

- (void)applySheetCenterY:(CGFloat)sheetMidY coverCenterY:(CGFloat)coverMidY {
    if (_tornDown) return;
    _sheetView.center = CGPointMake(_sheetView.center.x, sheetMidY);
    _coverView.center = CGPointMake(_coverView.center.x, coverMidY);
    _coverShadowView.center = CGPointMake(_coverShadowView.center.x, coverMidY);
}

- (void)prepareTopAnchoredClose {
    if (_tornDown) return;
    CGRect f = _sheetView.frame;
    _sheetView.layer.anchorPoint = CGPointMake(0.5, 0.0);
    _sheetView.layer.position = CGPointMake(CGRectGetMidX(f), CGRectGetMinY(f));
}

- (void)retargetFromLiveBar {
    if (_tornDown) return;
    UIView *container = _containerView;
    if (!container) return;

    CGFloat cardRadius = 0.0;
    CGRect cardRect = SGRNowPlayingCardFrameIn(container, &cardRadius);
    CGFloat stripHeight = SGRNowPlayingStripHeight();
    if (!CGRectIsNull(cardRect) && !CGRectIsEmpty(cardRect)) {
        _endpoints.cardRect = cardRect;
        _endpoints.cardRadius = cardRadius;
        CGFloat barOriginX = SGRMorphCenteredBarOriginX(_sheetView, cardRect.size.width);
        _barContentView.frame = CGRectMake(barOriginX, 0.0, cardRect.size.width, cardRect.size.height);
        UIView *snap = _barSnapshot;
        if (snap && snap.superview == _barContentView) {
            CGPoint cardOffset = [self _cardOffsetInSnapshot:snap
                                                   barSource:_barSource
                                                   container:container
                                                    cardRect:cardRect
                                                 stripHeight:stripHeight];
            snap.frame = CGRectMake(-cardOffset.x,
                                    -cardOffset.y,
                                    snap.bounds.size.width,
                                    snap.bounds.size.height);
        }
    }

    CGRect barArtworkRect = SGRNowPlayingArtworkFrameIn(container);
    if (!CGRectIsNull(barArtworkRect) && !CGRectIsEmpty(barArtworkRect)) {
        _endpoints.barArtworkRect = barArtworkRect;
        _endpoints.barArtworkRadius = SGRNowPlayingArtworkCornerRadius(barArtworkRect.size.width);
        _hasBarArtwork = YES;
    }

    if (_jamStripView) {
        CGRect stripRect = (stripHeight > 0.0) ? SGRMorphResolveStripFrameIn(container, _barSource) : CGRectNull;
        if (stripHeight > 0.0 && !CGRectIsNull(stripRect) && !CGRectIsEmpty(stripRect)) {
            _jamStripView.frame = stripRect;
            _endpoints.hasJamStrip = YES;
        } else {
            _jamStripView.alpha = 0.0;
            _endpoints.hasJamStrip = NO;
        }
    }

    _endpoints.compact = SGRTabBarMinimized();
}

- (void)tearDownCompleted:(BOOL)completed presenting:(BOOL)presenting {
    if (_tornDown) return;
    _tornDown = YES;

    UIView *overlay = _overlayView;
    UIView *origSuper = _originalSuperview ?: _containerView;
    BOOL keepVisible = (presenting && completed) || (!presenting && !completed);
    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    // As the last frame of the morph showed them: the teardown then puts the overlay up at full alpha over nothing.
    NSString *backdropDiag = [self _backdropDiag];
    CGFloat overlayAlphaBefore = overlay ? ((CALayer *)overlay.layer.presentationLayer ?: overlay.layer).opacity : -1.0;
    #endif

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (overlay) {
        if (_usesOverlaySnapshot) {
            if (keepVisible && !CGRectEqualToRect(overlay.frame, _endpoints.containerBounds)) {
                overlay.frame = _endpoints.containerBounds;
            }
            overlay.alpha = keepVisible ? 1.0 : 0.0;
        } else {
            overlay.transform = CGAffineTransformIdentity;
            overlay.layer.sublayerTransform = CATransform3DIdentity;
            overlay.layer.mask = nil;
            overlay.layer.backgroundColor = _originalOverlayBgColor;
            overlay.autoresizingMask = _originalOverlayAutoresizingMask;
            if (origSuper && overlay.superview != origSuper) {
                [origSuper addSubview:overlay];
            }
            overlay.frame = _endpoints.containerBounds;
            overlay.alpha = keepVisible ? 1.0 : 0.0;
        }
    }
    CGColorRelease(_originalOverlayBgColor);
    _originalOverlayBgColor = NULL;

    [_barSnapshot removeFromSuperview];
    [_sheetView removeFromSuperview];
    [_sheetPositionHost removeFromSuperview];
    [_scrimView removeFromSuperview];
    [_jamStripView removeFromSuperview];
    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    if (!keepVisible) {
        // The morph's bar snapshot was rendered at the marquee's leading rest (tx = 0); reset the live bar's
        // marquee in the same transaction so revealing the real mini-player (on close or cancelled open) never jumps.
        SGRNowPlayingBarResetMarquee();
    }
    for (SGRMorphHeaderProxy *proxy in _headerProxies) {
        UIView *btn = proxy.sourceButton;
        if (btn) {
            btn.alpha = proxy.savedButtonAlpha;
        }
        [proxy.glassView removeFromSuperview];
    }
    [_headerProxies removeAllObjects];
    #endif
    [CATransaction commit];

    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    if (_morphActive) {
        _morphActive = NO;
        SGRSetPlayerMorphActive(NO);
    }
    #endif

    if (_hidRealCover) {
        SGRPlayerSetCoverHidden(NO);
        _hidRealCover = NO;
    }
    if (_hidRealLyricsThumb) {
        SGRPlayerSetLyricsThumbHidden(NO);
        _hidRealLyricsThumb = NO;
    }

    // The player is up at full screen: what the cover is now is what the next first open after launch flies to.
    CGRect landedCover = CGRectNull;
    if (presenting && completed && overlay && !_lyricsOpen) {
        CGRect measured = SGRPlayerCoverFrameIn(overlay);
        if (!CGRectIsNull(measured) && !CGRectIsEmpty(measured)) {
            CGRect containerBounds = _endpoints.containerBounds;
            landedCover = CGRectOffset(measured,
                                       containerBounds.origin.x - overlay.bounds.origin.x,
                                       containerBounds.origin.y - overlay.bounds.origin.y);
            SGRMorphRememberCoverRect(landedCover, containerBounds, _endpoints.safeAreaTop, SGRPlayerCoverScale());
        }
    }

    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    NSString *coverSource = _coverSourceName;
    CGRect plannedCover = _endpoints.playerCoverRect;
    CGRect initCover = _coverAtInit;
    SGLog(@"[diag:morph] teardown comp=%d pres=%d snap=%d cold=%d %@ overlayAlpha=%.2f coverSrc=%@ plannedCover=%@ landed dy=%@ | now: %@",
          completed, presenting, _usesOverlaySnapshot, _coldOpen, backdropDiag, overlayAlphaBefore,
          coverSource, NSStringFromCGRect(plannedCover),
          CGRectIsNull(landedCover) ? @"n/a"
                                    : [NSString stringWithFormat:@"%.1f", CGRectGetMinY(landedCover) - CGRectGetMinY(plannedCover)],
          SGRMorphDiagSummary(overlay));
    if (keepVisible && overlay) {
        __weak UIView *weakOverlay = overlay;
        CGRect containerBounds = _endpoints.containerBounds;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            UIView *ov = weakOverlay;
            if (!ov) return;
            CGRect now = SGRPlayerCoverFrameIn(ov);
            NSString *dy = @"n/a", *initDy = @"n/a";
            if (!CGRectIsNull(now) && !CGRectIsEmpty(now)) {
                CGRect real = CGRectOffset(now, containerBounds.origin.x - ov.bounds.origin.x,
                                           containerBounds.origin.y - ov.bounds.origin.y);
                dy = [NSString stringWithFormat:@"%.1f", CGRectGetMinY(real) - CGRectGetMinY(plannedCover)];
                initDy = [NSString stringWithFormat:@"%.1f", CGRectGetMinY(real) - CGRectGetMinY(initCover)];
            }
            SGLog(@"[diag:morph] post-teardown(+0.15s) pres=%d coverSrc=%@ plannedCover=%@ real-planned dy=%@ real-init dy=%@ | now: %@",
                  presenting, coverSource, NSStringFromCGRect(plannedCover), dy, initDy, SGRMorphDiagSummary(ov));
        });
    }
    #endif
}

@end
