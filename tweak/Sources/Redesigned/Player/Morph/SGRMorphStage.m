#import "Redesigned/Player/Morph/SGRMorphStage.h"
#import <QuartzCore/QuartzCore.h>
#import <TargetConditionals.h>
#import <math.h>
#import "Core/SGGlass.h"
#import "Redesigned/Player/Player.h"
#import "Redesigned/NowPlayingBar/NowPlayingBar.h"
#import "Redesigned/Navbar/Navbar.h"
#import "Redesigned/Kit/SGRField.h"
#import "Redesigned/Kit/SGRBridges.h"
#import "Redesigned/Kit/SGRTokens.h"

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

static CGRect SGRMorphScaleRectAroundCenter(CGRect rect, CGFloat scale) {
    if (!isfinite(scale) || scale <= 0.0 || fabs(scale - 1.0) < 1e-6) return rect;
    CGFloat w = rect.size.width * scale;
    CGFloat h = rect.size.height * scale;
    return CGRectMake(CGRectGetMidX(rect) - w * 0.5,
                      CGRectGetMidY(rect) - h * 0.5,
                      w,
                      h);
}

static CGRect SGRMorphResolvePlayerCoverRect(UIView *overlay,
                                             CGRect containerBounds,
                                             CGFloat safeAreaTop,
                                             CGFloat coverScale) {
    static BOOL sHasCached = NO;
    static CGSize sCachedContainerSize;
    static CGRect sCachedUnscaledRect;

    CGRect measured = SGRPlayerCoverFrameIn(overlay);
    if (CGRectIsNull(measured) || CGRectIsEmpty(measured)) {
        [overlay setNeedsLayout];
        [overlay layoutIfNeeded];
        measured = SGRPlayerCoverFrameIn(overlay);
    }

    if (!CGRectIsNull(measured) && !CGRectIsEmpty(measured)) {
        CGRect normalized = CGRectOffset(measured,
                                         containerBounds.origin.x - overlay.bounds.origin.x,
                                         containerBounds.origin.y - overlay.bounds.origin.y);
        sHasCached = YES;
        sCachedContainerSize = containerBounds.size;
        sCachedUnscaledRect = SGRMorphScaleRectAroundCenter(normalized, 1.0 / coverScale);
        return normalized;
    }

    if (sHasCached &&
        fabs(sCachedContainerSize.width - containerBounds.size.width) < 1.0 &&
        fabs(sCachedContainerSize.height - containerBounds.size.height) < 1.0) {
        return SGRMorphScaleRectAroundCenter(sCachedUnscaledRect, coverScale);
    }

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

@implementation SGRMorphStage {
    __weak UIView *_containerView;
    __weak UIView *_originalSuperview;
    __weak UIView *_barSnapshot;
    __weak UIView *_barSource;
    UIVisualEffectView *_glassView;
    UIView *_rimView;
    CGColorRef _originalOverlayBgColor;
    UIViewAutoresizing _originalOverlayAutoresizingMask;
    BOOL _glassEnabled;
    BOOL _hasBarArtwork;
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
        CGFloat side = fmin(34.0, fmax(16.0, cardRect.size.height - 14.0));
        barArtworkRect = CGRectMake(cardRect.origin.x + 8.0,
                                    cardRect.origin.y + (cardRect.size.height - side) * 0.5,
                                    side,
                                    side);
    }

    CGFloat coverScale = SGRPlayerCoverScale();
    if (!isfinite(coverScale) || coverScale <= 0.0) coverScale = 1.0;

    // Position overlay at containerBounds (y = 0) before layoutIfNeeded so safeAreaInsets.top
    // is active during cold-open cover measurement.
    _originalOverlayBgColor = CGColorRetain(overlay.layer.backgroundColor);
    _originalOverlayAutoresizingMask = overlay.autoresizingMask;
    overlay.autoresizingMask = UIViewAutoresizingNone;
    overlay.frame = containerBounds;

    CGFloat safeTop = container.safeAreaInsets.top;
    CGRect playerCoverRect = SGRMorphResolvePlayerCoverRect(overlay, containerBounds, safeTop, coverScale);

    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    if (!SGRPlayerField()) {
        [overlay setNeedsLayout];
        [overlay layoutIfNeeded];
    }
    #endif

    CGFloat stripHeight = SGRNowPlayingStripHeight();
    CGRect stripRect = (stripHeight > 0.0) ? SGRMorphResolveStripFrameIn(container, barSource) : CGRectNull;
    BOOL hasJamStrip = (stripHeight > 0.0 && !CGRectIsNull(stripRect) && !CGRectIsEmpty(stripRect));

    _endpoints = (SGRMorphEndpoints){
        .containerBounds = containerBounds,
        .cardRect = cardRect,
        .cardRadius = cardRadius,
        .screenRadius = SGRMorphScreenRadius(),
        .barArtworkRect = barArtworkRect,
        .barArtworkRadius = barArtworkRect.size.width * 0.5,
        .playerCoverRect = playerCoverRect,
        .playerCoverRadius = SGRRadiusArtwork * coverScale,
        .safeAreaTop = safeTop,
        .coverScale = coverScale,
        .compact = SGRTabBarMinimized(),
        .animatedArtwork = SGRPlayerMotionShowing(),
        .hasJamStrip = hasJamStrip,
    };

    NSString *artworkIdentity = nil;
    UIImage *artwork = SGRNowPlayingArtwork(NULL, &artworkIdentity);
    SGRArtworkField *liveField = SGRPlayerField();
    UIColor *fillColor = liveField.fieldColor;
    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    if (fillColor && CGColorEqualToColor(fillColor.CGColor, SGRNeutralField().CGColor)) {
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
    _glassView = [[UIVisualEffectView alloc] initWithEffect:SGGlassEffect()];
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

    // 3b. Opaque backdrop bridge in front of glassView (clipped by _sheetView).
    _backdropFillView = [[UIView alloc] initWithFrame:_sheetView.bounds];
    _backdropFillView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    _backdropFillView.clipsToBounds = YES;
    _backdropFillView.userInteractionEnabled = NO;
    _backdropFillView.backgroundColor = fillColor;
    [_sheetView addSubview:_backdropFillView];

    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    UIView *backdropProxy = nil;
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
        }
    }
    if (!backdropProxy) {
        SGRArtworkField *proxyField = [[SGRArtworkField alloc] initWithFrame:CGRectMake(0.0,
                                                                                       0.0,
                                                                                       containerBounds.size.width,
                                                                                       containerBounds.size.height)];
        proxyField.autoresizingMask = UIViewAutoresizingNone;
        proxyField.userInteractionEnabled = NO;
        proxyField.bleed = UIEdgeInsetsZero;
        proxyField.motionHeld = YES;
        [_backdropFillView addSubview:proxyField];

        BOOL needsArtworkSetup = (liveField == nil);
        if (liveField) {
            [proxyField copyVisualStateFrom:liveField];
            BOOL neutral = (!liveField.fieldColor || CGColorEqualToColor(liveField.fieldColor.CGColor, SGRNeutralField().CGColor));
            needsArtworkSetup = (neutral && artwork != nil);
        }
        if (!container.window && proxyField.backdropHeight <= 0.0) {
            proxyField.backdropHeight = containerBounds.size.height;
        }
        if (needsArtworkSetup) {
            proxyField.showsBackdrop = YES;
            SGRPlayerBackgroundKind bg = SGRPlayerBackground();
            proxyField.flows = (bg == SGRPlayerBackgroundColours);
            proxyField.fluid = (bg >= SGRPlayerBackgroundFluid);
            [proxyField setProvisionalColor:fillColor];
            if (artwork) {
                [proxyField setArtwork:artwork identity:artworkIdentity animated:NO];
            }
        }
    }
    #endif

    // 3c. Full-screen player overlay temporarily reparented at unscaled 1.0x, top-anchored at {0, 0}.
    overlay.layer.backgroundColor = NULL;
    overlay.layer.sublayerTransform = CATransform3DIdentity;
    overlay.layer.mask = nil;
    overlay.frame = (CGRect){ CGPointZero, containerBounds.size };
    [_sheetView addSubview:overlay];

    // 3d. Top-pinned mini-player content container cropped strictly to cardRect and horizontally centered.
    CGFloat barOriginX = (_sheetView.bounds.size.width - cardRect.size.width) * 0.5;
    _barContentView = [[UIView alloc] initWithFrame:CGRectMake(barOriginX, 0.0, cardRect.size.width, cardRect.size.height)];
    _barContentView.clipsToBounds = YES;
    _barContentView.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
    _barContentView.userInteractionEnabled = NO;
    if (barSnapshot) {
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

    // 3e. Flown artwork image view and matching drop-shadow plate clipped inside sheetView above overlayView.
    CGSize endCoverSize = _endpoints.playerCoverRect.size;
    CGRect shadowBounds = CGRectMake(0.0, 0.0, fmax(1.0, endCoverSize.width), fmax(1.0, endCoverSize.height));
    _coverShadowView = [[UIView alloc] initWithFrame:shadowBounds];
    _coverShadowView.bounds = shadowBounds;
    _coverShadowView.backgroundColor = UIColor.clearColor;
    _coverShadowView.clipsToBounds = NO;
    _coverShadowView.userInteractionEnabled = NO;
    _coverShadowView.layer.shadowColor = UIColor.blackColor.CGColor;
    _coverShadowView.layer.shadowOpacity = 0.45f;
    _coverShadowView.layer.shadowRadius = 32.0 * coverScale;
    _coverShadowView.layer.shadowOffset = CGSizeMake(0.0, 12.0 * coverScale);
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
    } else {
        SGRPlayerSetCoverHidden(YES);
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

    return self;
}

- (void)dealloc {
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
    _backdropFillView.alpha = state.backdropAlpha;

    _overlayView.alpha = state.playerAlpha;
    _overlayView.frame = (CGRect){ CGPointZero, _endpoints.containerBounds.size };

    _barContentView.alpha = state.barContentAlpha;
    _coverView.frame = state.coverRect;
    _coverView.layer.cornerRadius = state.coverCornerRadius;
    _coverView.alpha = state.coverAlpha;
    [self syncCoverShadowToFrame:state.coverRect];
    _coverShadowView.alpha = state.coverShadowAlpha;

    _scrimView.alpha = state.scrimAlpha;
    _jamStripView.alpha = state.jamStripAlpha;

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
    _glassView.effect = enabled ? SGGlassEffect() : nil;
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
        CGFloat barOriginX = (_sheetView.bounds.size.width - cardRect.size.width) * 0.5;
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
        _endpoints.barArtworkRadius = barArtworkRect.size.width * 0.5;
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

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (overlay) {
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
    CGColorRelease(_originalOverlayBgColor);
    _originalOverlayBgColor = NULL;

    [_barSnapshot removeFromSuperview];
    [_sheetView removeFromSuperview];
    [_sheetPositionHost removeFromSuperview];
    [_scrimView removeFromSuperview];
    [_jamStripView removeFromSuperview];
    [CATransaction commit];

    SGRPlayerSetCoverHidden(NO);
}

@end
