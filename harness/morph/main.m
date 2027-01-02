// Morph harness: PlayerMorph.x run for real against mocks of Spotify's
// SPTBarOverlayPresentationTransition (9.1.78, driven by -setProgress:) and
// _TtC19MainUI_TabBarUIImpl24CompactOverlayTransition (9.1.90+, iOS 26 UIKit animator
// takeover selected via MORPH_MODE=compact).
// The page opens the player one second after launch, closes it two seconds later, and repeats.
// Stubbed: the bar's card and artwork (NowPlayingBar.x), the player's cover (PlayerArtwork.x),
// glass helpers, the artwork, the field and the log.
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>

static const CGFloat kW = 402, kH = 874;

#pragma mark - stubs for what PlayerMorph.x and SGRMorphStage.m read

static __weak UIView *sg_card, *sg_barArt, *sg_cover;
static UIImage *sg_art;

@interface SGLegacyGlassView : UIView
@property (nonatomic, strong, readonly) UIView *contentView;
@property (nonatomic) CGFloat cornerRadius;
@property (nonatomic) BOOL capsule;
@property (nonatomic) CGFloat blurRadius;
@property (nonatomic) CGFloat magnification;
@property (nonatomic) CGFloat lensScale;
@property (nonatomic) BOOL clear;
@property (nonatomic) BOOL sharp;
@property (nonatomic) BOOL rimless;
@end

@implementation SGLegacyGlassView
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _contentView = [[UIView alloc] initWithFrame:self.bounds];
        _contentView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self addSubview:_contentView];
    }
    return self;
}
@end

CGRect SGRNowPlayingCardFrameIn(UIView *host, CGFloat *radius) {
    if (!sg_card.window) return CGRectNull;
    if (radius) *radius = 24;
    return [host convertRect:sg_card.bounds fromView:sg_card];
}
CGRect SGRNowPlayingArtworkFrameIn(UIView *host) {
    return sg_barArt.window ? [host convertRect:sg_barArt.bounds fromView:sg_barArt] : CGRectNull;
}
CGFloat SGRNowPlayingArtworkCornerRadius(CGFloat width) { return 6.5; }
CGRect SGRPlayerCoverFrameIn(UIView *host) {
    return sg_cover.window ? [host convertRect:sg_cover.bounds fromView:sg_cover] : CGRectNull;
}
void SGRPlayerSetCoverHidden(BOOL hidden) { sg_cover.alpha = hidden ? 0 : 1; }
BOOL SGRPlayerLyricsOpen(void) { return NO; }
CGRect SGRPlayerLyricsThumbFrameIn(UIView *host) { return CGRectNull; }
void SGRPlayerSetLyricsThumbHidden(BOOL hidden) {}
BOOL SGRPlayerLyricsThumbShown(void) { return NO; }
void SGRPlayerLyricLineUpdate(void) {}
BOOL SGRPlayerSkinShowing(void) { return NO; }
// A playing cover at full size, and no animated artwork over it (PlayerMotion.x).
CGFloat SGRPlayerCoverScale(void) { return 1; }
CGFloat SGRPlayerCoverCornerRadius(void) { return 12; }
CGFloat SGRPlayerCoverRadius(void) { return SGRPlayerCoverCornerRadius(); }
void SGRPlayerCoverShadowValues(BOOL paused, CGFloat *opacity, CGFloat *radius, CGFloat *drop) {
    if (opacity) *opacity = paused ? 0.12 : 0.48;
    if (radius) *radius = paused ? 8.0 : 30.0;
    if (drop) *drop = paused ? 4.0 : 13.0;
}
BOOL SGRPlayerMotionShowing(void) { return NO; }
BOOL SGRPlayerCoverReplaced(void) { return NO; }
@class SPTPlayerState;
SPTPlayerState *SGPlayerState(void) { return nil; }
id SGRPlayerField(void) { return nil; }
UIImage *SGRNowPlayingArtwork(NSString **uri, NSString **identity) { return sg_art; }
const CGFloat SGRRadiusArtwork = 12;
const CGFloat SGRRadiusCover = 8;
BOOL SGRReduceMotion(void) { return NO; }
BOOL SGRedesignedUI(void) { return YES; }
BOOL SGRedesignAvailable(void) { return YES; }
BOOL SGHidden(NSString *key) { return NO; }
void SGRequireClasses(NSArray *names) {}
void SGLogRemember(NSString *line) {}
void SGPrefsWriteUnmemoized(void (^write)(void)) { if (write) write(); }
BOOL SGRSideways(UIView *view) { return NO; }
NSInteger SGRPlayerBackground(void) { return 0; }
void SGRPlayerFieldSetBackground(id field, NSInteger background) {}
UIColor *SGRNeutralField(void) { return [UIColor colorWithWhite:0x12 / 255.0 alpha:1]; }
UIImage *SGRNowPlayingBarCleanContentImage(void) { return nil; }
UIImage *SGRNowPlayingBarLiveContentImage(void) { return nil; }
void SGRSetPlayerMorphActive(BOOL active) {}

@interface SGRArtworkField : UIView
@property (nonatomic) UIEdgeInsets bleed;
@property (nonatomic) BOOL solidBlack;
@property (nonatomic, strong) UIImage *photo;
@property (nonatomic) BOOL motionHeld;
@property (nonatomic) CGFloat backdropHeight;
@property (nonatomic, readonly) UIColor *fieldColor;
@property (nonatomic, readonly, getter=isArtworkRead) BOOL artworkRead;
- (void)copyVisualStateFrom:(SGRArtworkField *)source;
@end
@implementation SGRArtworkField
- (UIColor *)fieldColor { return nil; }
- (BOOL)isArtworkRead { return NO; }
- (void)copyVisualStateFrom:(SGRArtworkField *)source {}
@end

@interface SGRMovingCover : UIView
+ (instancetype)playing;
- (void)leaveOver:(NSTimeInterval)duration;
@end
@implementation SGRMovingCover
+ (instancetype)playing { return nil; }
- (void)leaveOver:(NSTimeInterval)duration {}
@end

BOOL SGUseLegacyGlass(void) { return NO; }
UIVisualEffect *SGGlassEffect(void) {
    Class glass = NSClassFromString(@"UIGlassEffect");
    if ([glass respondsToSelector:@selector(effectWithStyle:)]) return [glass effectWithStyle:0];
    return [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark];
}
void SGShapeGlass(UIView *glass, CGFloat radius, BOOL capsule) {
    static Class config, cornerRadiusCls;
    static BOOL capsules, uniform;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        config = NSClassFromString(@"UICornerConfiguration");
        cornerRadiusCls = NSClassFromString(@"UICornerRadius");
        capsules = [config respondsToSelector:@selector(capsuleConfiguration)];
        uniform = [config respondsToSelector:@selector(configurationWithUniformRadius:)] &&
                  [cornerRadiusCls respondsToSelector:@selector(fixedRadius:)];
    });
    id shape = nil;
    SEL setConfigSel = NSSelectorFromString(@"setCornerConfiguration:");
    if (config && [glass respondsToSelector:setConfigSel]) {
        if (capsule && capsules) {
            shape = ((id (*)(Class, SEL))objc_msgSend)(config, NSSelectorFromString(@"capsuleConfiguration"));
        } else if (uniform) {
            id fixed = ((id (*)(Class, SEL, CGFloat))objc_msgSend)(cornerRadiusCls, NSSelectorFromString(@"fixedRadius:"), radius);
            shape = ((id (*)(Class, SEL, id))objc_msgSend)(config, NSSelectorFromString(@"configurationWithUniformRadius:"), fixed);
        }
    }
    if (shape) {
        ((void (*)(id, SEL, id))objc_msgSend)(glass, setConfigSel, shape);
        glass.clipsToBounds = NO;
    } else {
        glass.layer.cornerRadius = capsule ? glass.bounds.size.height / 2 : radius;
        glass.layer.cornerCurve = kCACornerCurveContinuous;
        glass.clipsToBounds = YES;
    }
}
void SGRTabBarStandInDropped(UIView *standIn) {}
CGFloat SGRNowPlayingStripHeight(void) { return 0; }
CGRect SGRNowPlayingStripFrameIn(UIView *host) { return CGRectNull; }
UIView *SGRNowPlayingBarGlassPane(void) { return sg_card; }
CGFloat SGRNowPlayingBarInlineShift(void) { return 0; }
void SGRNowPlayingBarRestoreLegacyCard(void) {}
BOOL SGRLegacyTabBarMinimized(void) { return NO; }
void SGRNowPlayingBarPlumpReset(void) {}
void SGRNowPlayingBarResetMarquee(void) {}
BOOL SGRTabBarMinimized(void) { return NO; }
UIView *SGRDarkenGlass(UIView *pane, const void *key, CGFloat radius, CGFloat alpha) { return nil; }

#pragma mark - Spotify's transition, as 9.1.78 runs it

@interface SGHarnessContext : NSObject
@property (nonatomic, strong) UIView *containerView;
@end
@implementation SGHarnessContext
@end

@interface SPTBarOverlayPresentationTransition : NSObject
@property (nonatomic, strong) SGHarnessContext *transitioningContext;
@property (nonatomic, strong) UIView *overlayView, *barSnapshotView, *bottomBarView;
@property (nonatomic) CGRect barFrame;
@property (nonatomic) double progress;
@property (nonatomic) BOOL presenting;
@end

@implementation SPTBarOverlayPresentationTransition {
    CADisplayLink *_link;
    CFTimeInterval _start;
    void (^_done)(void);
}

- (void)setProgress:(double)progress {
    _progress = MIN(1, MAX(0, progress));
    UIView *container = self.transitioningContext.containerView;
    CGFloat maxY = CGRectGetMaxY(self.barFrame);
    self.overlayView.frame = CGRectOffset(container.bounds, 0, maxY - maxY * _progress);
    CGRect bar = self.barSnapshotView.frame;
    bar.origin.y = self.barFrame.origin.y - (self.barFrame.origin.y) * _progress * 0.2;
    self.barSnapshotView.frame = bar;
    self.barSnapshotView.alpha = 1 - MIN(_progress, 0.5) * 2;
    self.overlayView.alpha = MIN(1, _progress * 2);
}

- (void)runFrom:(UIView *)container done:(void (^)(void))done {
    self.transitioningContext = [SGHarnessContext new];
    self.transitioningContext.containerView = container;
    self.barFrame = [container convertRect:self.bottomBarView.bounds fromView:self.bottomBarView];
    [container addSubview:self.overlayView];
    if (self.presenting) {
        self.barSnapshotView = [self.bottomBarView snapshotViewAfterScreenUpdates:NO];
    } else {
        // Closing, the bar is hidden: Spotify shows it, renders it into an image and hides it again.
        self.bottomBarView.hidden = NO;
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithBounds:self.bottomBarView.bounds];
        UIView *bar = self.bottomBarView;
        self.barSnapshotView = [[UIImageView alloc] initWithImage:[renderer imageWithActions:^(UIGraphicsImageRendererContext *c) {
            [bar.layer renderInContext:c.CGContext];
        }]];
    }
    self.barSnapshotView.frame = self.barFrame;
    [container addSubview:self.barSnapshotView];
    self.bottomBarView.hidden = YES;
    [self setProgress:self.presenting ? 0 : 1];
    _done = done;
    _start = CACurrentMediaTime();
    _link = [CADisplayLink displayLinkWithTarget:self selector:@selector(update)];
    _link.preferredFrameRateRange = CAFrameRateRangeMake(60, 120, 120);
    [_link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
}

- (void)holdFrom:(UIView *)container at:(double)progress {
    self.transitioningContext = [SGHarnessContext new];
    self.transitioningContext.containerView = container;
    self.barFrame = [container convertRect:self.bottomBarView.bounds fromView:self.bottomBarView];
    [container addSubview:self.overlayView];
    self.barSnapshotView = [self.bottomBarView snapshotViewAfterScreenUpdates:NO];
    self.barSnapshotView.frame = self.barFrame;
    [container addSubview:self.barSnapshotView];
    self.bottomBarView.hidden = YES;
    [self setProgress:0];
    [self setProgress:progress];
}

- (void)update {
    double t = CACurrentMediaTime() - _start, w = 13;
    double x = 1 - (1 + w * t) * exp(-w * t);
    BOOL settled = x > 0.999;
    [self setProgress:self.presenting ? x : 1 - x];
    if (!settled) return;
    [_link invalidate];
    _link = nil;
    [self setProgress:self.presenting ? 1 : 0];
    [self destroyTransitioningContext];
    [self.barSnapshotView removeFromSuperview];
    if (!self.presenting) [self.overlayView removeFromSuperview];
    self.bottomBarView.hidden = self.presenting;
    if (_done) _done();
}

- (void)destroyTransitioningContext {
    self.transitioningContext = nil;
}
@end

// A property animator slides the player between the top and the bar, and a drag sets how far it is (see PlayerMorph.x).
@interface SGHarnessCompactContext : NSObject <UIViewControllerContextTransitioning>
@property (nonatomic, strong) UIView *containerView;
@property (nonatomic, strong) UIViewController *from, *to;
@property (nonatomic, getter=isInteractive) BOOL interactive;
@property (nonatomic) BOOL transitionWasCancelled;
@end
@implementation SGHarnessCompactContext
- (BOOL)isAnimated { return YES; }
- (UIModalPresentationStyle)presentationStyle { return UIModalPresentationFullScreen; }
- (CGAffineTransform)targetTransform { return CGAffineTransformIdentity; }
- (UIViewController *)viewControllerForKey:(UITransitionContextViewControllerKey)key { return [key isEqual:UITransitionContextFromViewControllerKey] ? self.from : self.to; }
- (UIView *)viewForKey:(UITransitionContextViewKey)key { return [key isEqual:UITransitionContextFromViewKey] ? self.from.view : self.to.view; }
- (CGRect)initialFrameForViewController:(UIViewController *)vc { return self.containerView.bounds; }
- (CGRect)finalFrameForViewController:(UIViewController *)vc { return self.containerView.bounds; }
- (void)updateInteractiveTransition:(CGFloat)progress {}
- (void)finishInteractiveTransition { self.interactive = NO; }
- (void)cancelInteractiveTransition { self.interactive = NO; }
- (void)pauseInteractiveTransition {}
- (void)completeTransition:(BOOL)complete {}
@end

#pragma mark - Spotify's transition, as 9.1.90+ runs it (CompactOverlayTransition)

@interface SGCompactMockVC : UIViewController
@property (nonatomic) BOOL mockBeingPresented;
@end

@implementation SGCompactMockVC
- (BOOL)isBeingPresented {
    return self.mockBeingPresented;
}
@end

@interface SGCompactHarnessContext : NSObject <UIViewControllerContextTransitioning>
@property (nonatomic, strong) UIView *containerView;
@property (nonatomic, strong) UIViewController *fromVC;
@property (nonatomic, strong) UIViewController *toVC;
@property (nonatomic, strong) UIView *fromView;
@property (nonatomic, strong) UIView *toView;
@property (nonatomic, getter=isInteractive) BOOL interactive;
@property (nonatomic, copy) void (^completionHandler)(BOOL didComplete);
@end

@implementation SGCompactHarnessContext
- (BOOL)isAnimated { return YES; }
- (BOOL)transitionWasCancelled { return NO; }
- (UIModalPresentationStyle)presentationStyle { return UIModalPresentationOverFullScreen; }
- (CGAffineTransform)targetTransform { return CGAffineTransformIdentity; }
- (void)updateInteractiveTransition:(CGFloat)percentComplete {}
- (void)finishInteractiveTransition {}
- (void)cancelInteractiveTransition {}
- (void)pauseInteractiveTransition {}
- (void)completeTransition:(BOOL)didComplete {
    if (self.completionHandler) {
        void (^cb)(BOOL) = self.completionHandler;
        self.completionHandler = nil;
        cb(didComplete);
    }
}
- (nullable __kindof UIViewController *)viewControllerForKey:(UITransitionContextViewControllerKey)key {
    if ([key isEqualToString:UITransitionContextToViewControllerKey]) return self.toVC;
    if ([key isEqualToString:UITransitionContextFromViewControllerKey]) return self.fromVC;
    return nil;
}
- (nullable __kindof UIView *)viewForKey:(UITransitionContextViewKey)key {
    if ([key isEqualToString:UITransitionContextToViewKey]) return self.toView;
    if ([key isEqualToString:UITransitionContextFromViewKey]) return self.fromView;
    return nil;
}
- (CGRect)initialFrameForViewController:(UIViewController *)vc { return self.containerView.bounds; }
- (CGRect)finalFrameForViewController:(UIViewController *)vc { return self.containerView.bounds; }
@end

// Ivar layout mirrors MainUI_TabBarUIImpl.CompactOverlayTransition without leading underscores
// so PlayerMorph.x's ivarOf/hasObjectIvarOf/setStrongIvarOf/rectIvarOf resolve directly.
@interface _TtC19MainUI_TabBarUIImpl24CompactOverlayTransition : NSObject <UIViewControllerAnimatedTransitioning, UIViewControllerInteractiveTransitioning> {
@public
    UIViewPropertyAnimator *animator;
    UIView *overlayView;
    UIView *npbView;
    UIView *npbSnapshotView;
    UIView *tabBarView;
    UIView *tabBarSnapshotView;
    UIView *blockingContentView;
    CGRect npbFrame;
}
@end

@implementation _TtC19MainUI_TabBarUIImpl24CompactOverlayTransition

- (NSTimeInterval)transitionDuration:(id<UIViewControllerContextTransitioning>)transitionContext {
    return 0.5;
}

- (void)_prepareTransitionWithContext:(id<UIViewControllerContextTransitioning>)context interactive:(BOOL)interactive {
    UIView *container = context.containerView;
    BOOL presenting = [context viewControllerForKey:UITransitionContextToViewControllerKey].isBeingPresented;
    if (!container || !overlayView) return;

    npbFrame = [container convertRect:npbView.bounds fromView:npbView];
    if (overlayView.superview != container) {
        [container addSubview:overlayView];
    }

    blockingContentView = [[UIView alloc] initWithFrame:container.bounds];
    blockingContentView.backgroundColor = [UIColor colorWithWhite:0 alpha:0.3];
    [container insertSubview:blockingContentView belowSubview:overlayView];

    if (presenting) {
        npbSnapshotView = [npbView snapshotViewAfterScreenUpdates:NO];
    } else {
        npbView.hidden = NO;
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithBounds:npbView.bounds];
        UIView *bar = npbView;
        npbSnapshotView = [[UIImageView alloc] initWithImage:[renderer imageWithActions:^(UIGraphicsImageRendererContext *c) {
            [bar.layer renderInContext:c.CGContext];
        }]];
    }
    npbSnapshotView.frame = npbFrame;
    [container addSubview:npbSnapshotView];
    npbView.hidden = YES;

    if (tabBarView) {
        tabBarSnapshotView = [tabBarView snapshotViewAfterScreenUpdates:NO];
        tabBarSnapshotView.frame = [container convertRect:tabBarView.bounds fromView:tabBarView];
        [container addSubview:tabBarSnapshotView];
    }

    overlayView.frame = presenting ? CGRectOffset(container.bounds, 0, npbFrame.origin.y) : container.bounds;
    overlayView.alpha = presenting ? 0.0 : 1.0;

    CGRect endFrame = presenting ? container.bounds : CGRectOffset(container.bounds, 0, npbFrame.origin.y);
    CGFloat endAlpha = presenting ? 1.0 : 0.0;
    UIView *ov = overlayView;
    animator = [[UIViewPropertyAnimator alloc] initWithDuration:0.5 dampingRatio:1.0 animations:^{
        ov.frame = endFrame;
        ov.alpha = endAlpha;
    }];

    __weak typeof(self) weakSelf = self;
    [animator addCompletion:^(UIViewAnimatingPosition finalPosition) {
        __strong typeof(self) s = weakSelf;
        if (!s) return;
        BOOL completed = (finalPosition == UIViewAnimatingPositionEnd);
        BOOL keepVisible = (presenting && completed) || (!presenting && !completed);
        [s->npbSnapshotView removeFromSuperview];
        [s->tabBarSnapshotView removeFromSuperview];
        [s->blockingContentView removeFromSuperview];
        if (!keepVisible) [s->overlayView removeFromSuperview];
        s->npbView.hidden = keepVisible;
        [context completeTransition:completed];
    }];

    if (interactive) {
        [animator pauseAnimation];
    } else {
        [animator startAnimation];
    }
}

- (void)animateTransition:(id<UIViewControllerContextTransitioning>)transitionContext {
    [self _prepareTransitionWithContext:transitionContext interactive:NO];
}

- (void)startInteractiveTransition:(id<UIViewControllerContextTransitioning>)transitionContext {
    [self _prepareTransitionWithContext:transitionContext interactive:YES];
}

@end

#pragma mark - the page

static UIImage *artworkImage(void) {
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(300, 300)];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *c) {
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        NSArray *colors = @[(id)UIColor.systemOrangeColor.CGColor, (id)UIColor.systemPurpleColor.CGColor];
        CGGradientRef g = CGGradientCreateWithColors(space, (__bridge CFArrayRef)colors, NULL);
        CGContextDrawLinearGradient(c.CGContext, g, CGPointZero, CGPointMake(300, 300), 0);
        CGGradientRelease(g);
        CGColorSpaceRelease(space);
        [@"♫" drawAtPoint:CGPointMake(110, 90) withAttributes:@{NSFontAttributeName: [UIFont systemFontOfSize:100], NSForegroundColorAttributeName: UIColor.whiteColor}];
    }];
}

static UILabel *label(NSString *text, CGRect frame, CGFloat size, UIColor *color) {
    UILabel *l = [[UILabel alloc] initWithFrame:frame];
    l.text = text;
    l.font = [UIFont systemFontOfSize:size weight:UIFontWeightSemibold];
    l.textColor = color;
    return l;
}

@interface VC : UIViewController
@end

@implementation VC {
    UIView *_bar, *_player, *_container, *_tabs;
    BOOL _compactMode;
}

- (UIView *)makeBar {
    UIView *bar = [[UIView alloc] initWithFrame:CGRectMake(0, kH - 83 - 64, kW, 56)];
    UIVisualEffectView *glass = [[UIVisualEffectView alloc] initWithEffect:[NSClassFromString(@"UIGlassEffect") effectWithStyle:0]];
    glass.frame = CGRectMake(8, 0, 386, 56);
    glass.layer.cornerRadius = 24;
    glass.clipsToBounds = YES;
    [bar addSubview:glass];
    sg_card = glass;
    UIImageView *art = [[UIImageView alloc] initWithImage:sg_art];
    art.frame = CGRectMake(16, 8, 40, 40);
    art.layer.cornerRadius = 20;
    art.clipsToBounds = YES;
    [bar addSubview:art];
    sg_barArt = art;
    [bar addSubview:label(@"Song Title", CGRectMake(66, 9, 200, 18), 15, UIColor.whiteColor)];
    [bar addSubview:label(@"Artist", CGRectMake(66, 28, 200, 16), 13, [UIColor colorWithWhite:1 alpha:0.6])];
    [bar addSubview:label(@"▶︎", CGRectMake(340, 14, 30, 28), 22, UIColor.whiteColor)];
    return bar;
}

- (UIView *)makePlayer {
    UIView *player = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kW, kH)];
    // Spotify paints the player in a plane inside its list (PlayerField.x); a black base of its own.
    player.backgroundColor = UIColor.blackColor;
    UIView *field = [[UIView alloc] initWithFrame:player.bounds];
    field.backgroundColor = [UIColor colorWithRed:0.35 green:0.16 blue:0.3 alpha:1];
    [player addSubview:field];
    [player addSubview:label(@"⌄", CGRectMake(24, 60, 40, 30), 28, UIColor.whiteColor)];
    UIImageView *cover = [[UIImageView alloc] initWithImage:sg_art];
    cover.frame = CGRectMake(24, 118, 354, 354);
    cover.layer.cornerRadius = 12;
    cover.clipsToBounds = YES;
    [player addSubview:cover];
    sg_cover = cover;
    [player addSubview:label(@"Song Title", CGRectMake(24, 520, 300, 28), 24, UIColor.whiteColor)];
    [player addSubview:label(@"Artist", CGRectMake(24, 552, 300, 22), 18, [UIColor colorWithWhite:1 alpha:0.6])];
    UIView *slider = [[UIView alloc] initWithFrame:CGRectMake(24, 600, 354, 4)];
    slider.backgroundColor = [UIColor colorWithWhite:1 alpha:0.4];
    [player addSubview:slider];
    [player addSubview:label(@"⏮     ⏸     ⏭", CGRectMake(90, 650, 260, 50), 40, UIColor.whiteColor)];
    return player;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    sg_art = artworkImage();
    self.view.backgroundColor = UIColor.blackColor;
    for (int i = 0; i < 8; i++) {
        UIView *row = [[UIView alloc] initWithFrame:CGRectMake(16, 70 + i * 90, kW - 32, 80)];
        row.backgroundColor = [UIColor colorWithHue:i / 8.0 saturation:0.5 brightness:0.5 alpha:1];
        row.layer.cornerRadius = 12;
        [self.view addSubview:row];
    }
    UIVisualEffectView *tabs = [[UIVisualEffectView alloc] initWithEffect:[NSClassFromString(@"UIGlassEffect") effectWithStyle:0]];
    tabs.frame = CGRectMake(21, kH - 83, 280, 62);
    tabs.layer.cornerRadius = 31;
    tabs.clipsToBounds = YES;
    [self.view addSubview:tabs];
    _tabs = tabs;
    _bar = [self makeBar];
    [self.view addSubview:_bar];
    _player = [self makePlayer];
    _container = [[UIView alloc] initWithFrame:CGRectMake(0, 0, kW, kH)];
    _container.userInteractionEnabled = NO;
    [self.view addSubview:_container];
    // SIMCTL_CHILD_MORPH_DRAG=1 drags the player down to the bar, 9.1.90's way, and holds it there.
    if (NSProcessInfo.processInfo.environment[@"MORPH_DRAG"]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [self drag]; });
        return;
    }

    NSString *mode = NSProcessInfo.processInfo.environment[@"MORPH_MODE"];
    _compactMode = [mode isEqualToString:@"compact"];
    // SIMCTL_CHILD_MORPH_T=0.4 holds the open at that progress, for a screenshot.
    NSString *hold = NSProcessInfo.processInfo.environment[@"MORPH_T"];
    if (hold) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{
            if (self->_compactMode) {
                [self holdCompactAt:hold.doubleValue];
            } else {
                [self holdAt:hold.doubleValue];
            }
        });
        return;
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [self cycle]; });
}

- (void)transition:(BOOL)presenting done:(void (^)(void))done {
    if (_compactMode) {
        [self compactTransition:presenting done:done];
        return;
    }
    SPTBarOverlayPresentationTransition *t = [SPTBarOverlayPresentationTransition new];
    t.presenting = presenting;
    t.overlayView = _player;
    t.bottomBarView = _bar;
    static SPTBarOverlayPresentationTransition *running;
    running = t;
    [t runFrom:_container done:done];
}

- (SGCompactHarnessContext *)makeCompactContextPresenting:(BOOL)presenting interactive:(BOOL)interactive done:(void (^)(void))done {
    SGCompactMockVC *fromVC = [SGCompactMockVC new];
    SGCompactMockVC *toVC = [SGCompactMockVC new];
    toVC.mockBeingPresented = presenting;

    SGCompactHarnessContext *ctx = [SGCompactHarnessContext new];
    ctx.containerView = _container;
    ctx.fromVC = fromVC;
    ctx.toVC = toVC;
    ctx.fromView = presenting ? nil : _player;
    ctx.toView = presenting ? _player : nil;
    ctx.interactive = interactive;
    if (done) {
        ctx.completionHandler = ^(__unused BOOL didComplete) {
            done();
        };
    }
    return ctx;
}

- (void)compactTransition:(BOOL)presenting done:(void (^)(void))done {
    _TtC19MainUI_TabBarUIImpl24CompactOverlayTransition *t = [_TtC19MainUI_TabBarUIImpl24CompactOverlayTransition new];
    t->overlayView = _player;
    t->npbView = _bar;
    t->tabBarView = _tabs;
    static _TtC19MainUI_TabBarUIImpl24CompactOverlayTransition *running;
    running = t;
    SGCompactHarnessContext *ctx = [self makeCompactContextPresenting:presenting interactive:NO done:done];
    [t animateTransition:ctx];
}

- (void)holdCompactAt:(double)progress {
    static _TtC19MainUI_TabBarUIImpl24CompactOverlayTransition *held;
    static SGCompactHarnessContext *heldCtx;
    held = [_TtC19MainUI_TabBarUIImpl24CompactOverlayTransition new];
    held->overlayView = _player;
    held->npbView = _bar;
    held->tabBarView = _tabs;
    heldCtx = [self makeCompactContextPresenting:YES interactive:YES done:nil];
    [held startInteractiveTransition:heldCtx];
    held->animator.fractionComplete = progress;

    UIView *player = _player, *container = _container, *cover = sg_cover;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{
        NSLog(@"MORPH compact mode hold t=%.2f animator=%@", progress, held->animator);
        NSLog(@"MORPH overlay frame %@ alpha %.2f", NSStringFromCGRect(player.frame), player.alpha);
        CALayer *shown = container.layer.presentationLayer ?: container.layer;
        NSLog(@"MORPH cover model %@ presented top-left %@", NSStringFromCGRect([container convertRect:cover.bounds fromView:cover]),
              NSStringFromCGPoint([cover.layer.presentationLayer convertPoint:CGPointZero toLayer:shown]));
        for (UIView *v in container.subviews) NSLog(@"MORPH sub %@ %@", v.class, NSStringFromCGRect(v.frame));
    });
}

- (void)holdAt:(double)progress {
    static SPTBarOverlayPresentationTransition *held;
    held = [SPTBarOverlayPresentationTransition new];
    held.presenting = YES;
    held.overlayView = _player;
    held.bottomBarView = _bar;
    [held holdFrom:_container at:progress];
    UIView *player = _player, *container = _container, *cover = sg_cover;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{
        NSLog(@"MORPH overlay frame %@ alpha %.2f", NSStringFromCGRect(player.frame), player.alpha);
        NSLog(@"MORPH mask %@ sublayer %@", NSStringFromCGRect(player.layer.mask.frame), [NSValue valueWithCATransform3D:player.layer.sublayerTransform]);
        CALayer *shown = container.layer.presentationLayer ?: container.layer;
        NSLog(@"MORPH cover model %@ presented top-left %@", NSStringFromCGRect([container convertRect:cover.bounds fromView:cover]),
              NSStringFromCGPoint([cover.layer.presentationLayer convertPoint:CGPointZero toLayer:shown]));
        for (UIView *v in container.subviews) NSLog(@"MORPH sub %@ %@", v.class, NSStringFromCGRect(v.frame));
    });
}

// How far the morph's sheet, as drawn, is from the bar's card with the finger held at each of these places.
- (void)drag {
    static _TtC19MainUI_TabBarUIImpl24CompactOverlayTransition *transition;
    static SGHarnessCompactContext *context;
    [_container addSubview:_player];
    context = [SGHarnessCompactContext new];
    context.containerView = _container;
    context.from = [UIViewController new];
    context.from.view = _player;
    context.to = [UIViewController new];
    context.interactive = YES;
    CGRect card = [_container convertRect:sg_card.bounds fromView:sg_card];
    transition = [_TtC19MainUI_TabBarUIImpl24CompactOverlayTransition new];
    transition->npbFrame = card;
    transition->npbView = _bar;
    [transition startInteractiveTransition:context];
    UIView *player = _player, *container = _container;
    NSArray<NSNumber *> *places = @[@0.5, @0.9, @0.99, @0.999, @1];
    __block CGFloat last = 0;
    [places enumerateObjectsUsingBlock:^(NSNumber *place, NSUInteger i, BOOL *stop) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(i * 0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ transition->animator.fractionComplete = place.doubleValue; });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((i * 0.6 + 0.4) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            CALayer *shown = container.layer.presentationLayer, *sheet = player.layer.mask.presentationLayer;
            CGFloat y = player.layer.presentationLayer.frame.origin.y;
            // The mask is the sheet in the player's own space, under its sublayer transform.
            CGPoint corner = [player.layer.presentationLayer convertPoint:CGPointZero toLayer:shown];
            CATransform3D moved = player.layer.sublayerTransform;
            CGSize size = player.bounds.size;
            CGFloat top = corner.y + moved.m42 + size.height / 2 * (1 - moved.m22);
            CGFloat width = sheet.bounds.size.width * moved.m11;
            last = top - card.origin.y;
            NSLog(@"MORPH drag at %@: player y %.3f, sheet top %.3f width %.3f, card top %.3f width %.3f, off by %.3f", place, y, top, width, card.origin.y, card.size.width, last);
            if (i + 1 == places.count) NSLog(@"MORPH drag -- %@", fabs(last) < 0.34 ? @"PASS" : @"FAIL");
        });
    }];
}

- (void)cycle {
    [self transition:YES done:^{
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            [self transition:NO done:^{
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [self cycle]; });
            }];
        });
    }];
}
@end

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@property (nonatomic, strong) UIWindow *window;
@end
@implementation AppDelegate
- (BOOL)application:(UIApplication *)app didFinishLaunchingWithOptions:(NSDictionary *)options {
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    self.window.rootViewController = [VC new];
    [self.window makeKeyAndVisible];
    return YES;
}
@end

int main(int argc, char **argv) {
    @autoreleasepool { return UIApplicationMain(argc, argv, nil, NSStringFromClass(AppDelegate.class)); }
}
