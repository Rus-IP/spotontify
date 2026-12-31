#import "Core/SGCore.h"
#import "Settings/SGMotion.h"
#import "SGRField.h"
#import "SGRFlow.h"
#import "SGRFluid.h"
#import "SGRBridges.h"
#import "SGRPalette.h"
#import "SGRTokens.h"

static const CGFloat kFallbackHeight = 874;   // a window-less field sizes for an iPhone 17 Pro

// Where the color starts fading to black and where it is black, as shares of the window's height:
// the redesign is AMOLED throughout (SGRAmoled.x).
static const CGFloat kBlackFrom = 0.55, kBlackTo = 1;

// A page's fade instead (mainColor): it starts at the middle of the screen and stops at this much black, which takes a
// luminance of 0.08 to 0.05.
static const CGFloat kPageShadeFrom = 0.5, kPageShade = 0.21;

static CGFloat windowHeight(UIView *view) {
    CGFloat height = view.window.bounds.size.height;
    return height > 0 ? height : kFallbackHeight;
}

// The field paints on sublayers of its own rather than on the view's layer: a repaint hook only clears
// the paint of a view's own layer, so the neutral color cannot be taken for Spotify's base surface.
static NSDictionary *noActions(void) {
    static NSDictionary *none;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSNull *off = NSNull.null;
        none = @{@"bounds": off, @"position": off, @"frame": off, @"contents": off, @"backgroundColor": off, @"hidden": off, @"locations": off};
    });
    return none;
}

const NSTimeInterval SGRFieldHoldLimit = 1.0;
const NSTimeInterval SGRFieldListSettle = 0.25;
const NSTimeInterval SGRFieldListLimit = 2.0;
static const NSTimeInterval kListLook = 0.05;   // how often a held list is looked at
static const NSTimeInterval kRevisitSettle = 0.12;   // shorter settle for pages whose color or layout is cached

// The veil over a held page: black, the redesign's field before a color arrives (SGRAmoled.x), painted on a
// sublayer for the reason the field is, so the repaint hook does not take it for Spotify's base surface.
static char kHostVeilKey, kHostShownKey;
static const CFTimeInterval kTappedCoverAge = 0.45;
static NSCache<NSString *, UIColor *> *sg_pageColorCache;
static BOOL sg_pageColorCacheContrast;
static NSCache<NSString *, SGRSkeletonLayout *> *sg_layoutCache;
static UIContentSizeCategory sg_layoutCacheCategory;
static UIImage *sg_tappedCover;
static CFTimeInterval sg_tappedCoverAt;

@implementation SGRSkeletonLayout
@end

static NSString *cleanPageURI(NSString *uri) {
    if (!uri.length) return nil;
    NSRange cut = [uri rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"?#"]];
    return cut.location == NSNotFound ? uri : [uri substringToIndex:cut.location];
}

static BOOL isCoverlessPageURI(NSString *clean) {
    if (!clean.length) return YES;
    return [clean isEqualToString:@"spotify:collection:your-episodes"];
}

static NSCache<NSString *, UIColor *> *pageColorCache(void) {
    BOOL contrast = SGRIncreaseContrast();
    if (!sg_pageColorCache) {
        sg_pageColorCache = [NSCache new];
        sg_pageColorCache.countLimit = 256;
        sg_pageColorCacheContrast = contrast;
    } else if (sg_pageColorCacheContrast != contrast) {
        [sg_pageColorCache removeAllObjects];
        sg_pageColorCacheContrast = contrast;
    }
    return sg_pageColorCache;
}

void SGRFieldCachePageColor(NSString *uri, UIColor *color) {
    NSString *clean = cleanPageURI(uri);
    if (!clean.length || !color || isCoverlessPageURI(clean)) return;
    [pageColorCache() setObject:color forKey:clean];
}

static NSCache<NSString *, SGRSkeletonLayout *> *layoutCache(void) {
    UIContentSizeCategory category = UIApplication.sharedApplication.preferredContentSizeCategory;
    if (!sg_layoutCache) {
        sg_layoutCache = [NSCache new];
        sg_layoutCache.countLimit = 256;
        sg_layoutCacheCategory = category;
    } else if (sg_layoutCacheCategory != category && ![sg_layoutCacheCategory isEqualToString:category]) {
        [sg_layoutCache removeAllObjects];
        sg_layoutCacheCategory = category;
    }
    return sg_layoutCache;
}

void SGRFieldCachePageLayout(NSString *uri, SGRSkeletonLayout *layout) {
    NSString *clean = cleanPageURI(uri);
    if (!clean.length || !layout || isCoverlessPageURI(clean)) return;
    [layoutCache() setObject:layout forKey:clean];
}

SGRSkeletonLayout *SGRFieldCachedPageLayout(NSString *uri, CGFloat width) {
    NSString *clean = cleanPageURI(uri);
    if (!clean.length || isCoverlessPageURI(clean)) return nil;
    SGRSkeletonLayout *cached = [layoutCache() objectForKey:clean];
    if (!cached || fabs(cached.width - width) >= 1) return nil;
    return cached;
}

void SGRFieldRecordTappedCover(UIImage *image) {
    sg_tappedCover = image;
    sg_tappedCoverAt = image ? CACurrentMediaTime() : 0;
}

static NSString *diagSafeFieldURI(NSString *uri) {
    if (!uri.length) return @"(nil)";
    if ([uri hasPrefix:@"spotify:local:"]) return @"spotify:local:(redacted)";
    NSArray<NSString *> *parts = [uri componentsSeparatedByString:@":"];
    if (parts.count >= 3 && [parts[0] isEqualToString:@"spotify"] && [parts[1] isEqualToString:@"user"]) {
        NSMutableArray<NSString *> *masked = [parts mutableCopy];
        masked[2] = @"<user>";
        return [masked componentsJoinedByString:@":"];
    }
    return uri;
}

static NSString *diagColorString(UIColor *color) {
    if (!color) return @"nil";
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if ([color getRed:&r green:&g blue:&b alpha:&a]) {
        return [NSString stringWithFormat:@"rgba(%.3f,%.3f,%.3f,%.2f)", r, g, b, a];
    }
    CGFloat w = 0;
    if ([color getWhite:&w alpha:&a]) {
        return [NSString stringWithFormat:@"white(%.3f,%.2f)", w, a];
    }
    return @"non-rgb";
}

static NSString *diagCGColorString(CGColorRef cg) {
    if (!cg) return @"nil";
    return diagColorString([UIColor colorWithCGColor:cg]);
}

static UIColor *resolveVeilColor(NSString *uri, UIColor *fallbackColor, NSString **outDiag) {
    NSString *clean = cleanPageURI(uri);
    UIImage *cover = sg_tappedCover;
    CFTimeInterval age = CACurrentMediaTime() - sg_tappedCoverAt;
    sg_tappedCover = nil;
    sg_tappedCoverAt = 0;
    BOOL coverless = isCoverlessPageURI(clean);
    UIColor *cached = coverless ? nil : [pageColorCache() objectForKey:clean];
    BOOL tapValid = (!coverless && !cached && cover && age >= 0 && age <= kTappedCoverAge);
    UIColor *resolved = nil;
    NSString *source = @"none";
    if (coverless) {
        source = @"coverless";
    } else if (cached) {
        resolved = cached;
        source = @"cache";
    } else if (tapValid) {
        resolved = SGRPageColorForImage(cover);
        source = resolved ? @"tappedCover" : @"tappedCover-nil";
    } else if (fallbackColor) {
        resolved = fallbackColor;
        source = @"fallback";
    }
    if (outDiag) {
        *outDiag = [NSString stringWithFormat:@"src=%@ resolved=%@ cached=%@ tap=%d(%.0fx%.0f age=%.3fs) fallback=%@",
                    source, diagColorString(resolved), diagColorString(cached),
                    cover != nil, cover ? cover.size.width : 0, cover ? cover.size.height : 0,
                    cover ? age : -1, diagColorString(fallbackColor)];
    }
    return resolved;
}

static const NSTimeInterval kSpinnerDelay = 0.10;

@interface SGRFieldVeil : UIView
@property (nonatomic, strong) SGRSkeleton *skeleton;
@property (nonatomic, copy) NSString *skeletonKey;
@property (nonatomic, copy) NSString *pageURI;
@property (nonatomic, copy) void (^onLayout)(SGRFieldVeil *veil);
@property (nonatomic) CFTimeInterval createdAt;
@property (nonatomic) BOOL adopted;
@property (nonatomic) BOOL seenInWindow;
@property (nonatomic) BOOL hostOwned;
@property (nonatomic, readonly) BOOL colored;
- (CGColorRef)paintCGColor;
- (void)applyBackdropColor:(UIColor *)color;
- (void)scheduleSpinnerAfter:(NSTimeInterval)delay;
- (void)stopSpinner;
@end

@implementation SGRFieldVeil {
    CALayer *_paint;
    CAGradientLayer *_shade;
    UIActivityIndicatorView *_spinner;
    NSUInteger _spinnerEpoch;
    BOOL _colored;
}

- (BOOL)colored {
    return _colored;
}

- (CGColorRef)paintCGColor {
    return _paint.backgroundColor;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.userInteractionEnabled = NO;
    self.accessibilityElementsHidden = YES;
    _paint = [CALayer layer];
    _paint.actions = noActions();
    _paint.backgroundColor = UIColor.blackColor.CGColor;
    [self.layer addSublayer:_paint];
    return self;
}

- (void)scheduleSpinnerAfter:(NSTimeInterval)delay {
    if (_skeleton.drawn) return;
    NSUInteger epoch = ++_spinnerEpoch;
    __weak SGRFieldVeil *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        SGRFieldVeil *v = weakSelf;
        if (!v || v->_spinnerEpoch != epoch || v->_skeleton.drawn || !v.superview) return;
        if (!v->_spinner) {
            UIActivityIndicatorView *indicator = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
            indicator.color = [UIColor colorWithWhite:1 alpha:0.65];
            indicator.alpha = 0;
            indicator.userInteractionEnabled = NO;
            indicator.hidesWhenStopped = YES;
            v->_spinner = indicator;
            [v addSubview:indicator];
            indicator.center = CGPointMake(CGRectGetMidX(v.bounds), CGRectGetMidY(v.bounds));
        }
        [v->_spinner startAnimating];
        [UIView animateWithDuration:0.15 delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseOut animations:^{
            v->_spinner.alpha = 1;
        } completion:nil];
    });
}

- (void)stopSpinner {
    _spinnerEpoch++;
    [_spinner stopAnimating];
}

- (void)applyBackdropColor:(UIColor *)color {
    _colored = (color != nil);
    if (_colored) {
        _paint.backgroundColor = color.CGColor;
        if (!_shade) {
            _shade = [CAGradientLayer layer];
            _shade.actions = noActions();
            _shade.colors = @[(id)[UIColor colorWithWhite:0 alpha:0].CGColor, (id)[UIColor colorWithWhite:0 alpha:kPageShade].CGColor];
            [self.layer insertSublayer:_shade above:_paint];
        }
        _shade.hidden = NO;
        _skeleton.shapeColor = [UIColor colorWithWhite:1 alpha:0.15];
        [self setNeedsLayout];
    } else {
        _paint.backgroundColor = UIColor.blackColor.CGColor;
        _shade.hidden = YES;
        _skeleton.shapeColor = nil;
    }
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) {
        _seenInWindow = YES;
        UIView *host = self.superview;
        if (_hostOwned && host && host.bounds.size.width >= 1 && host.bounds.size.height >= 1) {
            if (!CGRectEqualToRect(self.frame, host.bounds)) self.frame = host.bounds;
            self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        }
    } else if (_seenInWindow && _hostOwned && !_adopted) {
        UIView *host = self.superview;
        if (host && objc_getAssociatedObject(host, &kHostVeilKey) == self) {
            objc_setAssociatedObject(host, &kHostVeilKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        [self stopSpinner];
        _onLayout = nil;
        [self removeFromSuperview];
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (_hostOwned && self.superview && self.superview.bounds.size.width >= 1 && self.superview.bounds.size.height >= 1) {
        if (!CGRectEqualToRect(self.frame, self.superview.bounds)) {
            self.frame = self.superview.bounds;
            self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        }
    }
    _paint.frame = self.bounds;
    if (_shade && !_shade.hidden) {
        CGFloat height = windowHeight(self), total = MAX(1, self.bounds.size.height);
        CGFloat from = height * kPageShadeFrom;
        CGFloat to = MAX(from + 1, height * kBlackTo);
        _shade.frame = self.bounds;
        _shade.locations = @[@(MIN(1, from / total)), @(MIN(1, to / total))];
    }
    if (_skeleton && !CGRectEqualToRect(_skeleton.frame, self.bounds)) _skeleton.frame = self.bounds;
    if (_spinner) _spinner.center = CGPointMake(CGRectGetMidX(self.bounds), CGRectGetMidY(self.bounds));
    if (_onLayout && !_adopted && self.bounds.size.width >= 1 && self.bounds.size.height >= 1) _onLayout(self);
}

@end

static void diagLogVeilCreated(SGRFieldVeil *veil, NSString *detail) {
    if (!veil) return;
    SGLog(@"[DIAG:liked-veil] veilCreate host=%d uri=%@ %@ colored=%d paint=%@ alpha=%.2f sz=%.0fx%.0f",
          veil.hostOwned, diagSafeFieldURI(veil.pageURI), detail ?: @"",
          veil.colored, diagCGColorString([veil paintCGColor]), veil.alpha,
          veil.bounds.size.width, veil.bounds.size.height);
}

static void diagLogApplyColor(NSString *uri, UIColor *color, BOOL mainColor, BOOL solidBlack,
                              BOOL wasColored, BOOL applied, CGColorRef paintCG,
                              CFTimeInterval heldSince, NSString *skip) {
    BOOL skippedColored = [skip isEqualToString:@"alreadyColored"];
    SGLog(@"[DIAG:liked-veil] applyColor uri=%@ color=%@ main=%d solidBlack=%d wasColored=%d skipped=%d applied=%d skip=%@ paint=%@ dt=%.0fms",
          diagSafeFieldURI(uri), diagColorString(color), mainColor, solidBlack,
          wasColored, skippedColored, applied, skip, diagCGColorString(paintCG),
          heldSince > 0 ? (CACurrentMediaTime() - heldSince) * 1000 : -1);
}

static NSMutableArray<SGRPushSkeletonHandler> *sg_pushSkeletonHandlers;

void SGRRegisterPushSkeleton(SGRPushSkeletonHandler handler) {
    if (!handler) return;
    if (!sg_pushSkeletonHandlers) sg_pushSkeletonHandlers = [NSMutableArray array];
    [sg_pushSkeletonHandlers addObject:[handler copy]];
}

BOOL SGRFieldRunPushSkeleton(UIViewController *page, NSString *uri, NSString *navigatedURI, CGRect fallbackBounds) {
    if (!page || !uri.length || !sg_pushSkeletonHandlers.count) return NO;
    UIView *loaded = page.viewIfLoaded;
    if (loaded && (objc_getAssociatedObject(loaded, &kHostVeilKey) || objc_getAssociatedObject(loaded, &kHostShownKey))) {
        return NO;
    }
    for (SGRPushSkeletonHandler handler in sg_pushSkeletonHandlers) {
        if (handler(page, uri, navigatedURI, fallbackBounds)) return YES;
    }
    return NO;
}

static void mountHostVeilInternal(UIView *hostView,
                                  NSString *uri,
                                  CGRect fallbackBounds,
                                  UIColor *fallbackColor,
                                  NSString *(^keyForBounds)(UIView *host, CGSize size),
                                  void (^draw)(SGRSkeleton *skeleton, UIView *host)) {
    if (!hostView) return;
    if (objc_getAssociatedObject(hostView, &kHostVeilKey) || objc_getAssociatedObject(hostView, &kHostShownKey)) return;
    BOOL hostSized = hostView.bounds.size.width >= 1 && hostView.bounds.size.height >= 1;
    CGRect frame = hostSized ? hostView.bounds
                             : (fallbackBounds.size.width >= 1 && fallbackBounds.size.height >= 1
                                ? CGRectMake(0, 0, fallbackBounds.size.width, fallbackBounds.size.height)
                                : UIScreen.mainScreen.bounds);
    SGRFieldVeil *veil = [[SGRFieldVeil alloc] initWithFrame:frame];
    if (hostSized) veil.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    veil.layer.zPosition = 10;
    veil.hostOwned = YES;
    veil.pageURI = cleanPageURI(uri);
    veil.createdAt = CACurrentMediaTime();
    if (hostView.window) veil.seenInWindow = YES;

    NSString *resolveDiag = nil;
    if (keyForBounds && draw) {
        SGRSkeleton *skeleton = [[SGRSkeleton alloc] initWithFrame:veil.bounds];
        skeleton.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [veil addSubview:skeleton];
        veil.skeleton = skeleton;
        [veil applyBackdropColor:resolveVeilColor(veil.pageURI, fallbackColor, &resolveDiag)];

        NSString *initialKey = keyForBounds(hostView, frame.size);
        veil.skeletonKey = initialKey;
        draw(skeleton, hostView);

        __weak UIView *weakHost = hostView;
        NSString *(^keyCopy)(UIView *, CGSize) = [keyForBounds copy];
        void (^drawCopy)(SGRSkeleton *, UIView *) = [draw copy];
        veil.onLayout = ^(SGRFieldVeil *v) {
            UIView *h = weakHost;
            if (!h || v.adopted || !v.skeleton) return;
            NSString *nextKey = keyCopy(h, v.bounds.size);
            if (v.skeleton.drawn && [nextKey isEqualToString:v.skeletonKey]) return;
            v.skeleton.frame = v.bounds;
            [v.skeleton clear];
            v.skeletonKey = nextKey;
            drawCopy(v.skeleton, h);
        };
    } else {
        [veil applyBackdropColor:resolveVeilColor(veil.pageURI, fallbackColor, &resolveDiag)];
        [veil scheduleSpinnerAfter:kSpinnerDelay];
    }
    diagLogVeilCreated(veil, resolveDiag);

    [hostView addSubview:veil];
    objc_setAssociatedObject(hostView, &kHostVeilKey, veil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    __weak UIView *weakHost = hostView;
    __weak SGRFieldVeil *weakVeil = veil;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(SGRFieldListLimit * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        SGRFieldVeil *v = weakVeil;
        if (!v || v.adopted) return;
        UIView *h = weakHost;
        if (h && objc_getAssociatedObject(h, &kHostVeilKey) == v) {
            objc_setAssociatedObject(h, &kHostVeilKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        [v stopSpinner];
        v.onLayout = nil;
        [v removeFromSuperview];
    });
}

void SGRFieldMountHostVeil(UIView *hostView,
                           NSString *uri,
                           CGRect fallbackBounds,
                           UIColor *fallbackColor) {
    mountHostVeilInternal(hostView, uri, fallbackBounds, fallbackColor, nil, nil);
}

void SGRFieldMountHostSkeleton(UIView *hostView,
                               NSString *uri,
                               CGRect fallbackBounds,
                               NSString *(^keyForBounds)(UIView *host, CGSize size),
                               void (^draw)(SGRSkeleton *skeleton, UIView *host)) {
    if (!keyForBounds || !draw) return;
    mountHostVeilInternal(hostView, uri, fallbackBounds, nil, keyForBounds, draw);
}

static SGRFieldVeil *hostVeilAbove(UIView *view) {
    NSInteger depth = 0;
    for (UIView *v = view; v && depth < 6; v = v.superview, depth++) {
        if ([v isKindOfClass:UIWindow.class]) break;
        SGRFieldVeil *veil = objc_getAssociatedObject(v, &kHostVeilKey);
        if (veil && !veil.adopted && veil.superview == v) return veil;
        if ([NSStringFromClass(v.class) containsString:@"NavigationTransitionView"]) break;
    }
    return nil;
}

BOOL SGRFieldHasPendingHostSkeleton(UIView *view) {
    return hostVeilAbove(view) != nil;
}

BOOL SGRFieldExistsInSubtree(UIView *view) {
    if (!view) return NO;
    __block BOOL found = NO;
    SGForEachView(view, ^(UIView *v) {
        if (!found && [v isKindOfClass:SGRArtworkField.class]) found = YES;
    });
    return found;
}

static BOOL ancestorFading(UIView *page, UIView *host) {
    for (UIView *v = page; v && v != host; v = v.superview) {
        if (v.hidden || v.alpha < 0.99) return YES;
        CALayer *pres = v.layer.presentationLayer;
        if (pres && pres.opacity < 0.99) return YES;
        if ([v.layer animationForKey:@"opacity"]) return YES;
    }
    return NO;
}

@implementation SGRArtworkField {
    SGRFieldVeil *_veil;
    CFTimeInterval _heldSince;
    BOOL _shown;   // the page has been shown once, and is never held again
    BOOL _waitsForList;   // held with -holdPage:list:
    BOOL _artless;   // the page said it has no artwork (-showPage)
    BOOL _seenInWindow;   // once YES, leaving the window while held stops ticking immediately
    __weak UIView *_heldPage;
    __weak UIScrollView *_heldList;
    NSString *_listPrint;   // what the list held at the last look, and since when
    CFTimeInterval _listSince;
    SGRSkeleton *_skeleton;
    NSString *_skeletonKey;
    BOOL _revisit;
    CALayer *_solid;
    CAGradientLayer *_black;
    CALayer *_backdrop;
    SGRFlowLayer *_flow;
    SGRFluidLayer *_fluidLayer;
    BOOL _watching;
    UIColor *_color;
    UIImage *_image;
    NSString *_identity;
    NSUInteger _generation;
    BOOL _read;
    BOOL _solidBlack;
    CALayer *_photoLayer;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.userInteractionEnabled = NO;
    self.clipsToBounds = NO;
    self.accessibilityElementsHidden = YES;
    _color = SGRNeutralField();

    _solid = [CALayer layer];
    _solid.actions = noActions();
    _solid.backgroundColor = _color.CGColor;
    [self.layer addSublayer:_solid];

    _black = [CAGradientLayer layer];
    _black.actions = noActions();
    _black.colors = @[(id)[UIColor colorWithWhite:0 alpha:0].CGColor, (id)UIColor.blackColor.CGColor];
    [self.layer addSublayer:_black];

    _backdrop = [CALayer layer];
    _backdrop.actions = noActions();
    _backdrop.contentsGravity = kCAGravityResize;
    _backdrop.hidden = YES;
    [self.layer addSublayer:_backdrop];
    return self;
}

- (void)setMainColor:(BOOL)mainColor {
    if (mainColor == _mainColor) return;
    _mainColor = mainColor;
    if (mainColor) _color = SGRPageColorFor(nil);
    _solid.backgroundColor = _color.CGColor;
    _black.colors = @[(id)[UIColor colorWithWhite:0 alpha:0].CGColor, (id)[UIColor colorWithWhite:0 alpha:mainColor ? kPageShade : 1].CGColor];
    [self setNeedsLayout];
}

- (UIColor *)fieldColor {
    return _solidBlack ? UIColor.blackColor : _color;
}

- (CGFloat)backdropHeightNow {
    return _backdropHeight > 0 ? _backdropHeight : windowHeight(self);
}

- (void)setBleed:(UIEdgeInsets)bleed {
    _bleed = bleed;
    [self setNeedsLayout];
}

- (void)setBackdropHeight:(CGFloat)height {
    _backdropHeight = height;
    [self setNeedsLayout];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    UIEdgeInsets bleed = _bleed;
    CGRect painted = CGRectMake(-bleed.left, -bleed.top, bounds.size.width + bleed.left + bleed.right, bounds.size.height + bleed.top + bleed.bottom);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _solid.frame = painted;
    CGFloat height = windowHeight(self), total = MAX(1, painted.size.height);
    CGFloat from = height * (_mainColor ? kPageShadeFrom : kBlackFrom) + bleed.top;
    CGFloat to = MAX(from + 1, height * kBlackTo + bleed.top);
    _black.frame = painted;
    _black.locations = @[@(MIN(1, from / total)), @(MIN(1, to / total))];
    _backdrop.frame = CGRectMake(0, 0, bounds.size.width, [self backdropHeightNow]);
    _flow.frame = CGRectMake(0, 0, bounds.size.width, [self backdropHeightNow]);
    _fluidLayer.frame = painted;
    // The screen's part of it, so the copies turn about it and the shade ends at the screen's foot.
    _fluidLayer.visibleRect = CGRectMake(bleed.left, bleed.top, bounds.size.width, height);
    // The photo fills the screen's part only, the same rectangle, so neither the bleed nor a plane that grows as
    // the list scrolls enlarges it; the black field shows past it.
    _photoLayer.frame = CGRectMake(0, 0, bounds.size.width, height);
    _photoLayer.sublayers.firstObject.frame = _photoLayer.bounds;
    [CATransaction commit];
}

#pragma mark - the moving field

- (void)reloadArtworkIfNeeded {
    if (_solidBlack || !_image) return;
    UIImage *image = _image;
    NSString *identity = _identity;
    _image = nil;
    _identity = nil;
    [self setArtwork:image identity:identity animated:NO];
}

- (void)setFluid:(BOOL)fluid {
    if (fluid == _fluid) return;
    _fluid = fluid;
    _generation++;
    if (fluid) self.flows = NO;
    if (fluid && !_fluidLayer) {
        _fluidLayer = [SGRFluidLayer layer];
        [self.layer insertSublayer:_fluidLayer above:_solid];
    }
    // The fluid field is the whole picture, as the moving one is.
    _fluidLayer.hidden = !fluid || _covered;
    _black.hidden = _solidBlack || fluid || _flows;
    if (fluid) {
        _backdrop.hidden = YES;
        if (_image) [_fluidLayer setArtwork:_image animated:NO];
    } else if (!_solidBlack && !_flows) {
        [self reloadArtworkIfNeeded];
    }
    [self watch];
    [self updateMotion];
    [self setNeedsLayout];
}

- (void)setFlows:(BOOL)flows {
    if (flows == _flows) return;
    _flows = flows;
    _generation++;
    if (flows) self.fluid = NO;
    if (flows && !_flow) {
        _flow = [SGRFlowLayer layer];
        _flow.hidden = YES;
        [self.layer insertSublayer:_flow above:_solid];
    }
    // The moving field is the whole picture: no still backdrop over it, no fade to black under it.
    _black.hidden = _solidBlack || flows || _fluid;
    if (flows) {
        _backdrop.hidden = YES;
        if (!_solidBlack) [self reloadArtworkIfNeeded];
    } else {
        _flow.hidden = YES;
        if (!_solidBlack && !_fluid) [self reloadArtworkIfNeeded];
    }
    [self watch];
    [self updateMotion];
    [self setNeedsLayout];
}

- (void)setSolidBlack:(BOOL)black {
    if (black == _solidBlack) return;
    _solidBlack = black;
    if (black) {
        self.flows = NO;
        self.fluid = NO;
    }
    // A palette still being read lands on a field that no longer wants it.
    _generation++;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    // A color still fading in would show over the black.
    if (black) [_solid removeAnimationForKey:@"backgroundColor"];
    _solid.backgroundColor = black ? UIColor.blackColor.CGColor : _color.CGColor;
    _black.hidden = black || _fluid || _flows;
    if (black) _backdrop.hidden = YES;
    if (_photoLayer) _photoLayer.hidden = !black || !_photo;
    [CATransaction commit];
    [NSNotificationCenter.defaultCenter postNotificationName:SGRFieldColorChangedNotification object:self];
    if (!black) [self reloadArtworkIfNeeded];
}

- (void)setPhoto:(UIImage *)photo {
    if (photo == _photo) return;
    _photo = photo;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    if (photo && !_photoLayer) {
        _photoLayer = [CALayer layer];
        _photoLayer.actions = noActions();
        _photoLayer.contentsGravity = kCAGravityResizeAspectFill;
        _photoLayer.masksToBounds = YES;
        // 50 % black: white text over a pure white picture then has 4:1, above the 3:1 of large and bold text.
        CALayer *veil = [CALayer layer];
        veil.actions = noActions();
        veil.backgroundColor = [UIColor colorWithWhite:0 alpha:0.5].CGColor;
        [_photoLayer addSublayer:veil];
        [self.layer insertSublayer:_photoLayer above:_solid];
    }
    _photoLayer.contents = (__bridge id)photo.CGImage;
    _photoLayer.hidden = !photo;
    [CATransaction commit];
    [self setNeedsLayout];
}

- (void)setMotionHeld:(BOOL)held {
    if (held == _motionHeld) return;
    _motionHeld = held;
    [self updateMotion];
}

- (void)setCovered:(BOOL)covered {
    if (covered == _covered) return;
    _covered = covered;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _fluidLayer.hidden = !_fluid || covered;
    [CATransaction commit];
    [self updateMotion];   // a hidden layer's endless turn is still run by the render server
}

- (void)watch {
    if (_watching || (!_flows && !_fluid)) return;
    _watching = YES;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    for (NSNotificationName name in @[UIApplicationDidBecomeActiveNotification, UIApplicationWillResignActiveNotification,
                                      NSProcessInfoPowerStateDidChangeNotification, UIAccessibilityReduceMotionStatusDidChangeNotification,
                                      SGRCoveringWindowDidChangeNotification]) {
        [center addObserver:self selector:@selector(updateMotionSoon) name:name object:nil];
    }
    [center addObserver:self selector:@selector(frameRateChanged) name:SGMotionChangedNotification object:nil];
    SGRObservePlayerTransition(self, ^(id owner) { [owner updateMotion]; }, ^(id owner) { [owner updateMotion]; });
}

- (void)dealloc {
    _onHoldTick = nil;
    _onBeforeReveal = nil;
    _heldPage = nil;
    _heldList = nil;
    if (_veil.hostOwned && _veil.superview && objc_getAssociatedObject(_veil.superview, &kHostVeilKey) == _veil) {
        objc_setAssociatedObject(_veil.superview, &kHostVeilKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [_veil stopSpinner];
    _veil.onLayout = nil;
    [_veil removeFromSuperview];
    _veil = nil;
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

// The power state is reported off the main thread.
- (void)updateMotionSoon {
    dispatch_async(dispatch_get_main_queue(), ^{ [self updateMotion]; });
}

// The discs go on from where they are at the new rate (SGRKeyFlowSmooth).
- (void)frameRateChanged {
    _flow.moving = NO;
    [self updateMotion];
}

- (void)updateMotion {
    if (!_flow && !_fluidLayer) return;
    // A locked phone keeps the player in its window, so being in front counts as much as being in one.
    BOOL front = UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
    BOOL may = self.window && front && !SGRPlayerIsTransitioning() && !SGRReduceMotion()
            && !NSProcessInfo.processInfo.lowPowerModeEnabled && !_motionHeld && !_covered && !SGRCoveredByWindow(self);
    _fluidLayer.moving = may && _fluid;
    BOOL moving = may && _flows && !_flow.hidden;
    if (!_flow || moving == _flow.moving) return;
    _flow.moving = moving;
    static NSUInteger logged;
    if (logged++ < 6) SGLog(@"redesign kit: moving field %@", moving ? @"moves" : @"holds still");
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) {
        _seenInWindow = YES;
        [self setNeedsLayout];
    } else if (_seenInWindow && _veil) {
        [self sgr_showPage:@"the page left the screen"];
    }
    [self updateMotion];
}

- (void)applyColor:(UIColor *)color animated:(BOOL)animated {
    BOOL sameColor = (color && CGColorEqualToColor(color.CGColor, _color.CGColor));
    if (!color || _solidBlack || sameColor) {
        if (_veil) {
            diagLogApplyColor(_pageURI, color, _mainColor, _solidBlack, _veil.colored, NO,
                              [_veil paintCGColor], _heldSince,
                              !color ? @"nil" : (_solidBlack ? @"solidBlack" : @"sameColor"));
        }
        return;
    }
    CALayer *shown = _solid.presentationLayer ?: _solid;
    id from = (__bridge id)shown.backgroundColor;
    _color = color;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _solid.backgroundColor = color.CGColor;
    // A color set at once lands at once: a fade still running from an earlier color (the provisional one, faded in
    // as the player was made) would otherwise go on showing its own end for up to SGRCrossfade.
    if (!animated) [_solid removeAnimationForKey:@"backgroundColor"];
    [CATransaction commit];
    if (animated && from) {
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"backgroundColor"];
        fade.fromValue = from;
        // Read back rather than the color asked for: SGRAmoled.x may have swapped it for black.
        fade.toValue = (__bridge id)_solid.backgroundColor;
        fade.duration = SGRCrossfade;
        fade.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        [_solid addAnimation:fade forKey:@"backgroundColor"];
    }
    BOOL hadVeil = (_veil != nil);
    BOOL veilWasColored = hadVeil ? _veil.colored : NO;
    BOOL appliedToVeil = NO;
    if (_veil && _mainColor && !_solidBlack && !_veil.colored) {
        [_veil applyBackdropColor:color];
        appliedToVeil = YES;
    }
    if (hadVeil) {
        NSString *skip = appliedToVeil ? @"none" : (!_mainColor ? @"notMain" : (_solidBlack ? @"solidBlack" : @"alreadyColored"));
        diagLogApplyColor(_pageURI, color, _mainColor, _solidBlack, veilWasColored, appliedToVeil,
                          [_veil paintCGColor], _heldSince, skip);
    }
    [NSNotificationCenter.defaultCenter postNotificationName:SGRFieldColorChangedNotification object:self];
}

- (BOOL)isArtworkRead {
    return _read;
}

- (void)setProvisionalColor:(UIColor *)color {
    if (_read || !color) return;
    [self applyColor:_mainColor ? SGRPageColorFor(color) : SGRFieldColorFor(color) animated:self.window != nil];
}

- (void)setArtwork:(UIImage *)image identity:(NSString *)identity animated:(BOOL)animated {
    if (!image || image == _image || (identity && [identity isEqualToString:_identity])) return;
    _image = image;
    _identity = [identity copy];
    if (_solidBlack) return;
    if (_fluid) [_fluidLayer setArtwork:image animated:animated && self.window != nil];
    NSUInteger generation = ++_generation;
    SGRPaletteRequest request = {CGSizeZero, NO, YES, _flows, _mainColor, _mainColor};
    if (_showsBackdrop && !_flows && !_fluid) {
        request.backdropSize = CGSizeMake(self.bounds.size.width > 0 ? self.bounds.size.width : 402, [self backdropHeightNow]);
    } else {
        // Clear any earlier track's blurred backdrop so switching back to Still never exposes stale artwork.
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _backdrop.contents = nil;
        _backdrop.hidden = YES;
        [CATransaction commit];
    }
    __weak SGRArtworkField *weakSelf = self;
    [SGRPalette paletteForImage:image request:request completion:^(SGRPalette *palette) {
        SGRArtworkField *field = weakSelf;
        if (!field || !palette || generation != field->_generation) return;
        [field applyPalette:palette animated:animated && field.window != nil];
    }];
}

#pragma mark - holding a page

// What a held list holds now: its content height and, for a collection view or table view, its sections and items.
// Returns YES only once the list actually carries content (non-zero items or content height).
static BOOL listState(UIScrollView *list, NSString **outPrint) {
    if (!list) {
        if (outPrint) *outPrint = @"none";
        return NO;
    }
    NSInteger totalItems = 0;
    NSMutableString *print = [NSMutableString stringWithFormat:@"%.0f", list.contentSize.height];
    if ([list isKindOfClass:UICollectionView.class]) {
        UICollectionView *cv = (UICollectionView *)list;
        NSInteger sections = cv.numberOfSections;
        [print appendFormat:@" c%ld", (long)sections];
        for (NSInteger i = 0; i < sections; i++) {
            NSInteger count = [cv numberOfItemsInSection:i];
            totalItems += count;
            [print appendFormat:@" %ld", (long)count];
        }
    } else if ([list isKindOfClass:UITableView.class]) {
        UITableView *tv = (UITableView *)list;
        NSInteger sections = tv.numberOfSections;
        [print appendFormat:@" t%ld", (long)sections];
        for (NSInteger i = 0; i < sections; i++) {
            NSInteger count = [tv numberOfRowsInSection:i];
            totalItems += count;
            [print appendFormat:@" %ld", (long)count];
        }
    }
    if (outPrint) *outPrint = print;
    BOOL structured = [list isKindOfClass:UICollectionView.class] || [list isKindOfClass:UITableView.class];
    return structured ? (totalItems > 0) : (list.contentSize.height > 1);
}

- (void)holdPage:(UIView *)page {
    [self sgr_holdPage:page list:nil waits:NO];
}

- (void)holdPage:(UIView *)page list:(UIScrollView *)list {
    [self sgr_holdPage:page list:list waits:YES];
}

- (void)attachHeldList:(UIScrollView *)list {
    if (_shown || !list || list == _heldList) return;
    if (_heldList && listState(_heldList, NULL)) return;
    _heldList = list;
    _listPrint = nil;
    _listSince = CACurrentMediaTime();
}

- (void)sgr_holdPage:(UIView *)page list:(UIScrollView *)list waits:(BOOL)waits {
    // A page waiting for its list may still be held even if its artwork was already read before the hold began;
    // one that does not wait for a list is never held once read.
    if (_shown || !page || (!waits && _read && !_veil)) return;
    _heldPage = page;
    if (self.window || page.window) _seenInWindow = YES;
    if (list) [self attachHeldList:list];
    if (!_veil) {
        SGRFieldVeil *hostVeil = hostVeilAbove(page);
        if (hostVeil) {
            hostVeil.adopted = YES;
            hostVeil.onLayout = nil;
            if (hostVeil.superview && objc_getAssociatedObject(hostVeil.superview, &kHostVeilKey) == hostVeil) {
                objc_setAssociatedObject(hostVeil.superview, &kHostVeilKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            _veil = hostVeil;
            _skeleton = hostVeil.skeleton;
            _skeletonKey = [hostVeil.skeletonKey copy];
            if (hostVeil.pageURI.length) _pageURI = [hostVeil.pageURI copy];
            NSString *clean = cleanPageURI(_pageURI);
            _revisit = clean.length && ([pageColorCache() objectForKey:clean] != nil || [layoutCache() objectForKey:clean] != nil);
            _heldSince = hostVeil.createdAt > 0 ? hostVeil.createdAt : CACurrentMediaTime();
            _listSince = CACurrentMediaTime();
            _waitsForList = waits;
            CFTimeInterval elapsed = MAX(0, CACurrentMediaTime() - _heldSince);
            NSTimeInterval totalLimit = waits ? (SGRFieldListLimit + 0.5) : SGRFieldHoldLimit;
            NSTimeInterval remaining = MAX(1.0, totalLimit - elapsed);
            __weak SGRArtworkField *weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(remaining * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [weakSelf sgr_showPage:[weakSelf sgr_heldFor]];
            });
            if (waits) [self sgr_lookAtList];
        } else {
            _veil = [[SGRFieldVeil alloc] initWithFrame:page.bounds];
            if (_mainColor && !_solidBlack && !CGColorEqualToColor(_color.CGColor, SGRPageColorFor(nil).CGColor)) {
                [_veil applyBackdropColor:_color];
            }
            diagLogVeilCreated(_veil, [NSString stringWithFormat:@"src=hold field=%@ main=%d solidBlack=%d",
                                       diagColorString(_color), _mainColor, _solidBlack]);
            if (waits) [_veil scheduleSpinnerAfter:kSpinnerDelay];
            NSString *clean = cleanPageURI(_pageURI);
            _revisit = clean.length && ([pageColorCache() objectForKey:clean] != nil || [layoutCache() objectForKey:clean] != nil);
            _heldSince = CACurrentMediaTime();
            _listSince = _heldSince;
            _waitsForList = waits;
            NSTimeInterval limit = waits ? SGRFieldListLimit : SGRFieldHoldLimit;
            __weak SGRArtworkField *weakSelf = self;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(limit * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                [weakSelf sgr_showPage:[weakSelf sgr_heldFor]];
            });
            if (waits) [self sgr_lookAtList];
        }
    }
    if (_veil.hostOwned) {
        UIView *host = _veil.superview;
        if (host && host.bounds.size.width >= 1 && host.bounds.size.height >= 1 && !CGRectEqualToRect(_veil.frame, host.bounds)) {
            _veil.frame = host.bounds;
            _veil.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        }
        return;
    }
    if (!CGRectEqualToRect(_veil.frame, page.bounds)) _veil.frame = page.bounds;
    // On top of everything the page holds except its pinned Back and ⋯ buttons (SGRMirrorButton), which stay
    // visible above the skeleton during push. Moved only when out of place: a move lays the page out again.
    static Class pinned;
    if (!pinned) pinned = NSClassFromString(@"SGRMirrorButton");
    NSArray<UIView *> *subviews = page.subviews;
    UIView *below = nil;
    if (pinned) {
        for (NSInteger i = (NSInteger)subviews.count - 1; i >= 0; i--) {
            UIView *sub = subviews[(NSUInteger)i];
            if (sub == _veil) continue;
            if ([sub isKindOfClass:pinned]) below = sub;
            else break;
        }
    }
    if (below) {
        NSUInteger belowIndex = [subviews indexOfObjectIdenticalTo:below];
        if (belowIndex == 0 || subviews[belowIndex - 1] != _veil) [page insertSubview:_veil belowSubview:below];
    } else if (subviews.lastObject != _veil) {
        [page addSubview:_veil];
    }
}

- (void)showPage {
    // A page with no artwork has nothing to read; one held with its list still waits for the list.
    _artless = YES;
    // The look started with the hold goes on and shows it.
    if (_waitsForList && _veil) return;
    [self sgr_showPage:@"it has no artwork"];
}

- (NSString *)sgr_heldFor {
    if (!_read && !_artless) return @"the artwork took too long";
    if (!_heldList) return @"no list found";
    if (!listState(_heldList, NULL)) return @"the list stayed empty";
    return @"the list did not settle";
}

// Looked at every kListLook while held: the page is shown once the artwork is read (or artless) and the list
// carries content that has not changed for SGRFieldListSettle. Driven by the list, not a clock; the hold's
// limit is the clock.
- (void)sgr_lookAtList {
    if (_shown || !_veil) return;
    if (self.window) _seenInWindow = YES;
    else if (_seenInWindow) {
        [self sgr_showPage:@"the page left the screen"];
        return;
    }
    void (^tick)(void) = _onHoldTick;
    if (tick) tick();
    if (_shown || !_veil) return;
    CFTimeInterval now = CACurrentMediaTime();
    NSString *print = nil;
    BOOL hasContent = listState(_heldList, &print);
    if (!hasContent) {
        _listPrint = nil;
        _listSince = now;
    } else if (![print isEqualToString:_listPrint]) {
        _listPrint = print;
        _listSince = now;
    }
    NSTimeInterval settle = _revisit ? kRevisitSettle : SGRFieldListSettle;
    if ((_read || _artless) && hasContent && now - _listSince >= settle) {
        // Wait for LoadableTemplateViewController's child crossfade to finish before removing a host-level veil,
        // so the 1-frame reveal always lands on a fully opaque page.
        if (!(_veil.hostOwned && _heldPage && ancestorFading(_heldPage, _veil.superview))) {
            [self sgr_showPage:[NSString stringWithFormat:@"its artwork was read and its list settled (%@)", print]];
            return;
        }
    }
    __weak SGRArtworkField *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kListLook * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [weakSelf sgr_lookAtList];
    });
}

- (BOOL)holding {
    return _veil != nil;
}

- (BOOL)sgr_hasSkeleton {
    return _skeleton.drawn;
}

- (void)drawSkeletonFor:(NSString *)key draw:(void (^)(SGRSkeleton *skeleton))draw {
    if (!draw || !_veil || (_skeleton.drawn && [key isEqualToString:_skeletonKey])) return;
    if (!_skeleton) {
        _skeleton = [[SGRSkeleton alloc] initWithFrame:_veil.bounds];
        _skeleton.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [_veil addSubview:_skeleton];
    }
    if (_veil.bounds.size.width < 1 || _veil.bounds.size.height < 1) return;
    _skeleton.frame = _veil.bounds;
    [_skeleton clear];
    _skeletonKey = [key copy];
    draw(_skeleton);
}

- (void)sgr_showPage:(NSString *)why {
    if (_shown) return;
    _shown = YES;
    UIView *heldPage = _heldPage;
    UIScrollView *heldList = _heldList;
    NSString *pageURI = _pageURI;
    void (^beforeReveal)(UIView *, NSString *) = _onBeforeReveal;
    _onHoldTick = nil;
    _onBeforeReveal = nil;
    _heldPage = nil;
    _heldList = nil;
    if (beforeReveal && heldPage && pageURI.length && self.window && heldPage.window && heldList && listState(heldList, NULL)) {
        beforeReveal(heldPage, pageURI);
    }
    SGRFieldVeil *veil = _veil;
    _veil = nil;
    BOOL skeleton = _skeleton.drawn;
    _skeleton = nil;
    if (!veil) return;
    if (veil.hostOwned && veil.superview) {
        if (objc_getAssociatedObject(veil.superview, &kHostVeilKey) == veil) {
            objc_setAssociatedObject(veil.superview, &kHostVeilKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        objc_setAssociatedObject(veil.superview, &kHostShownKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    veil.onLayout = nil;
    veil.skeleton = nil;
    [veil stopSpinner];
    static NSUInteger logged;
    if (logged++ < 8) SGLog(@"redesign kit: page shown whole after %.0f ms%@, %@", (CACurrentMediaTime() - _heldSince) * 1000,
                            skeleton ? @" from its skeleton" : @"", why);
    SGLog(@"[DIAG:liked-veil] reveal uri=%@ host=%d colored=%d paint=%@ alpha=%.2f field=%@ dt=%.0fms why=%@",
          diagSafeFieldURI(pageURI), veil.hostOwned, veil.colored,
          diagCGColorString([veil paintCGColor]), veil.alpha,
          diagColorString(_color), (CACurrentMediaTime() - _heldSince) * 1000, why);
    // Smooth short crossfade so the loaded page settles seamlessly over the ambient veil.
    [UIView animateWithDuration:0.18 delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseOut animations:^{
        veil.alpha = 0;
    } completion:^(BOOL finished) {
        [veil removeFromSuperview];
    }];
}

- (void)applyPalette:(SGRPalette *)palette animated:(BOOL)animated {
    _read = YES;
    // Under the veil the color goes in at once, and the page fades in with it.
    if (_veil) animated = NO;
    if (_flows && palette.flowColors) {
        [_flow setColors:palette.flowColors animated:animated && !_flow.hidden];
        _flow.hidden = NO;
        [self updateMotion];
        // Past the moving field's edges (the pull that dismisses the player) the color under it goes on.
        [self applyColor:_flow.baseColor animated:animated];
        return;
    }
    if (_showsBackdrop && !_flows && !_fluid && palette.backdrop) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        if (animated) {
            CATransition *fade = [CATransition animation];
            fade.type = kCATransitionFade;
            fade.duration = SGRCrossfade;
            [_backdrop addAnimation:fade forKey:@"contents"];
        }
        _backdrop.contents = (__bridge id)palette.backdrop.CGImage;
        _backdrop.hidden = NO;
        [CATransaction commit];
    }
    [self applyColor:palette.fieldColor animated:animated];
    if (_mainColor && !_solidBlack && _pageURI.length && palette.fieldColor) {
        SGRFieldCachePageColor(_pageURI, palette.fieldColor);
    }
    // A page held with its list waits for it too (-sgr_lookAtList shows it).
    if (!_waitsForList) [self sgr_showPage:@"its artwork was read"];
}

- (void)copyVisualStateFrom:(SGRArtworkField *)source {
    if (!source) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    // Clear cached image before applying mode flags so setFluid:/setSolidBlack: never kick off async work.
    _image = nil;
    _identity = nil;
    self.motionHeld = YES;
    self.showsBackdrop = source.showsBackdrop;
    self.backdropHeight = source.backdropHeight;
    self.mainColor = source.mainColor;
    self.flows = source.flows;
    self.fluid = source.fluid;
    self.photo = source.photo;
    self.solidBlack = source.solidBlack;
    self.covered = source.covered;

    _color = source->_color;
    _image = source->_image;
    _identity = [source->_identity copy];
    _read = source->_read;

    CALayer *srcSolid = source->_solid.presentationLayer ?: source->_solid;
    _solid.backgroundColor = srcSolid.backgroundColor ?: source->_solid.backgroundColor;
    _black.hidden = source->_black.hidden;
    CALayer *srcBackdrop = source->_backdrop.presentationLayer ?: source->_backdrop;
    _backdrop.contents = srcBackdrop.contents ?: source->_backdrop.contents;
    _backdrop.hidden = source->_backdrop.hidden;
    if (_photoLayer && source->_photoLayer) {
        _photoLayer.hidden = source->_photoLayer.hidden;
    }

    if (_flow && source->_flow) {
        _flow.hidden = source->_flow.hidden;
        [_flow copyVisualStateFrom:source->_flow];
    }
    if (_fluidLayer && source->_fluidLayer) {
        _fluidLayer.hidden = source->_fluidLayer.hidden;
        [_fluidLayer copyVisualStateFrom:source->_fluidLayer];
    }
    [CATransaction commit];

    [self setNeedsLayout];
    [self layoutIfNeeded];
}

@end

BOOL SGRFieldHasSkeleton(SGRArtworkField *field) {
    return field && [field sgr_hasSkeleton];
}
