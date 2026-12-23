// Player redesign: the player grows out of the now playing bar's card and the cover flies out of the
// card's artwork, the way the Music app opens its player, instead of Spotify's slide up and fade.
//
// Spotify 9.1.78 runs the open and the close through SPTBarOverlayPresentationTransition: it hides the
// real bar and tab bar, moves stand-ins, and sets -setProgress: (0 the bar, 1 the player, clamped) on
// every frame of its own display link, from a spring when tapped and from the finger when dragged
// (setProgress: at 0x109815464). There it sets the player's frame to the container's bounds moved down by
// the bar's bottom edge times (1 - progress), and the player's alpha, and moves and fades the bar's stand-in.
//
// The morph rides on that progress, after Spotify's own, so taps, drags and canceled drags follow:
//   the sheet   a rounded rect from the card's frame and radius to the screen's, filled with the
//               field's color, under the player, showing at once;
//   the player  masked to the sheet, its content scaled and moved so its top left is the sheet's
//               (sublayerTransform, and the frame's top moved to the sheet's; Spotify's gesture code
//               reads back only the frame's height), its own background color lifted off meanwhile
//               (a sublayerTransform does not move it), and faded in over the first part of the growth;
//   the bar     Spotify's stand-in riding the sheet's top edge, gone by a quarter of the way;
//   the tab bar Spotify's stand-in hidden, since the real one stays in view around the sheet
//               and the stand-in would be a second tab bar;
//   the cover   a copy flown from the card's artwork to the player's cover, moved within the sheet,
//               the player's own cover and shadow hidden meanwhile.
// All of it is taken down in -destroyTransitioningContext, which Spotify calls from -animationEnded:.
//
// Skipped on a regular width (Spotify's iPad branch), or while the bar has no
// card (hidden, not styled yet): Spotify's own transition then runs untouched.
// With Reduce Motion on the player dissolves in and out instead, at any width (dissolveTransition); on 9.1.78 Spotify's own runs.
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Redesigned/Kit/SGRMovingCover.h"
#import "Redesigned/NowPlayingBar/NowPlayingBar.h"
#import "Redesigned/Navbar/Navbar.h"
#import "Redesigned/Theme/PlayerSkin.h"
#import "Player.h"
#import "Core/SGLegacyGlass.h"
#import "Redesigned/Player/Morph/SGRMorphSpec.h"
#import "Redesigned/Player/Morph/SGRMorphStage.h"
#import "Redesigned/Player/Morph/SGRMorphAnimator.h"
#import <objc/runtime.h>

@interface SPTBarOverlayPresentationTransition : NSObject
- (id<UIViewControllerContextTransitioning>)transitioningContext;
- (UIView *)overlayView;
- (UIView *)barSnapshotView;
- (UIView *)tabBarSnapshotView;
- (CGRect)barFrame;
- (double)progress;
@end

static const CGFloat kScreenRadiusFallback = 55;
static char kMorphCardDimKey;

static CGFloat lerp(CGFloat a, CGFloat b, CGFloat t) {
    return a + (b - a) * t;
}

static CGRect lerpRect(CGRect a, CGRect b, CGFloat t) {
    return CGRectMake(lerp(a.origin.x, b.origin.x, t), lerp(a.origin.y, b.origin.y, t),
                      lerp(a.size.width, b.size.width, t), lerp(a.size.height, b.size.height, t));
}

// 0 until `from`, 1 from `to`, eased between.
static CGFloat ramp(CGFloat from, CGFloat to, CGFloat t) {
    CGFloat x = MIN(1, MAX(0, (t - from) / (to - from)));
    return x * x * (3 - 2 * x);
}

static CGFloat screenRadius(void) {
    static CGFloat radius;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        radius = kScreenRadiusFallback;
        @try {
            id value = [UIScreen.mainScreen valueForKey:@"_displayCornerRadius"];
            if ([value respondsToSelector:@selector(doubleValue)] && [value doubleValue] > 0) radius = [value doubleValue];
        } @catch (__unused NSException *e) {}
    });
    return radius;
}

@interface SGRPlayerMorph : NSObject
@property (nonatomic, readonly) CGFloat restY;
@property (nonatomic, readonly) CGRect card;
@property (nonatomic, readonly) BOOL masksStrip;
@end

// Where the cover lands in Spotify's player. A player style (Theme/PlayerSkin.h) prints, sinks or turns it, so none flies there.
static CGRect coverTarget(UIView *overlay) {
    return SGRPlayerSkinShowing() ? CGRectNull : SGRPlayerCoverFrameIn(overlay);
}

@implementation SGRPlayerMorph {
    __weak UIView *_container;
    __weak UIView *_overlay;
    __weak UIView *_bar;
    UIView *_sheet;
    // The minimized transition grows a live Legacy Glass surface that matches
    // the *real* NPV capsule, not a rendered image or a flat painted proxy.
    SGLegacyGlassView *_miniGlass;
    UIView *_fieldFill;
    UIView *_miniDim;
    BOOL _miniMorph;
    UIImageView *_cover;
    UIView *_coverClip;
    CALayer *_mask;
    // In a Jam (follow mode only): the mask on the stand-in or its picture, its strip part fading on the way open, and
    // a close's copy of the strip's glass, which fades by alpha.
    CALayer *_stripMask, *_stripPart;
    __weak UIView *_masked;
    __weak UIView *_stripPane;
    CGFloat _stripPaneAlpha;
    CGRect _card, _barArtwork, _barRest, _spotifyFrame;
    CGFloat _cardRadius, _spotifyAlpha;
    CGColorRef _overlayColor;
    BOOL _coverHidden;
    BOOL _lyricsThumbHidden;
    BOOL _tornDown;
    BOOL _follows;   // 9.1.90: Spotify animates the player's frame and alpha, which the morph then only reads
}

// Where the player's top edge rests when it has become the bar: 9.1.90's CompactOverlayTransition slides it down only
// that far (y 727 of 874), not off the screen.
- (CGFloat)restY {
    return CGRectGetMinY(_card);
}

// 9.1.90's CompactOverlayTransition animates the player itself, so the morph follows where it is drawn. Spotify also
// crossfades its bar stand-in with the player at each end, on the render server, so the bar is in its place the moment
// the card lands even when the main thread stalls; the stand-in is left to Spotify.
- (void)followFrom:(UIView *)source {
    _follows = YES;
    // Next turn, once every hook on the transition's start has run: a close's glass copies (BarTransition.x) exist by
    // then whichever hook runs first. At either end the strip sits in the stand-in at Spotify's own alpha, so the turn
    // without the mask shows nothing new.
    __weak SGRPlayerMorph *weak = self;
    __weak UIView *weakSource = source;
    dispatch_async(dispatch_get_main_queue(), ^{ [weak maskStripFrom:weakSource]; });
}

- (void)maskStripFrom:(UIView *)source {
    if (_tornDown || !source) return;
    // In a Jam the stand-in is the whole bar, strip and card, and the sheet grows from the card alone: the strip fades
    // in the first quarter of an open, so it never stands beside the growing player. Its place comes from Spotify's bar
    // the stand-in copies, scaled to the stand-in, not from the card: Spotify has already set the stand-in's end frame.
    UIView *bar = _bar;
    CGRect strip = SGRNowPlayingStripFrameIn(source);
    if (CGRectIsNull(strip) || !bar) return;
    CGSize from = source.bounds.size, to = bar.bounds.size;
    CGFloat sx = from.width > 0 ? to.width / from.width : 1, sy = from.height > 0 ? to.height / from.height : 1;
    strip = CGRectIntersection(CGRectMake(strip.origin.x * sx, strip.origin.y * sy, strip.size.width * sx, strip.size.height * sy), bar.bounds);
    if (CGRectIsEmpty(strip)) return;
    // A close's stand-in is a picture over copies of the bar's glass (BarTransition.x), which a mask above them would
    // break: the mask goes on the picture alone, and the strip's copy of the glass fades by alpha.
    UIView *masked = bar;
    if ([bar isKindOfClass:UIImageView.class] && !((UIImageView *)bar).image && [bar.subviews.lastObject isKindOfClass:UIImageView.class]) {
        masked = bar.subviews.lastObject;
        for (UIView *pane in bar.subviews) {
            if (pane != masked && CGRectContainsPoint(strip, CGPointMake(CGRectGetMidX(pane.frame), CGRectGetMidY(pane.frame)))) _stripPane = pane;
        }
        _stripPaneAlpha = _stripPane.alpha;
    }
    if (masked.layer.mask) {
        _stripPane = nil;
        static dispatch_once_t once;
        dispatch_once(&once, ^{ SGLog(@"player morph: the bar's stand-in has a mask of its own, the Jam strip is not faded"); });
        return;
    }
    strip = [masked convertRect:strip fromView:bar];
    // Opaque but for the strip, above or below the card, which its own part covers at the fade's opacity.
    CAShapeLayer *mask = [CAShapeLayer layer];
    mask.frame = masked.bounds;
    UIBezierPath *path = [UIBezierPath bezierPathWithRect:masked.bounds];
    [path appendPath:[UIBezierPath bezierPathWithRect:strip]];
    mask.path = path.CGPath;
    mask.fillRule = kCAFillRuleEvenOdd;
    _stripPart = [CALayer layer];
    _stripPart.backgroundColor = UIColor.blackColor.CGColor;
    _stripPart.frame = strip;
    [mask addSublayer:_stripPart];
    _stripMask = mask;
    _masked = masked;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    masked.layer.mask = mask;
    [CATransaction commit];
}

- (BOOL)masksStrip {
    return _stripMask != nil;
}

- (instancetype)initWithContainer:(UIView *)container overlay:(UIView *)overlay bar:(UIView *)bar barRest:(CGRect)barRest {
    CGFloat radius = 0;
    CGRect card = SGRNowPlayingCardFrameIn(container, &radius);
    if (CGRectIsNull(card) || CGRectIsEmpty(card)) return nil;
    if (!(self = [super init])) return nil;
    _container = container;
    _overlay = overlay;
    _bar = bar;
    _barRest = barRest;
    _card = card;
    _cardRadius = radius;
    _barArtwork = SGRNowPlayingArtworkFrameIn(container);
    _spotifyAlpha = overlay.alpha;

    // followFrom: runs AFTER init, so do not gate creation on _follows.
    _miniMorph = SGUseLegacyGlass() && SGRLegacyTabBarMinimized();
    _sheet = [[UIView alloc] initWithFrame:card];
    _sheet.userInteractionEnabled = NO;
    _sheet.backgroundColor = _miniMorph ? UIColor.clearColor : (SGRPlayerField().fieldColor ?: UIColor.blackColor);
    _sheet.layer.cornerCurve = kCACornerCurveContinuous;
    _sheet.layer.cornerRadius = radius;
    _sheet.clipsToBounds = YES;
    if (_miniMorph) {
        // Preserve the SAME live glass material and darkening used by the
        // inline player. Only the presentation view is separate: reparenting
        // Spotify's real bar would break its own interactive transition.
        UIView *sourcePane = SGRNowPlayingBarGlassPane();
        SGLegacyGlassView *source = [sourcePane isKindOfClass:SGLegacyGlassView.class] ? (SGLegacyGlassView *)sourcePane : nil;
        _miniGlass = [[SGLegacyGlassView alloc] initWithFrame:_sheet.bounds];
        _miniGlass.userInteractionEnabled = NO;
        _miniGlass.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        _miniGlass.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _miniGlass.capsule = NO;
        _miniGlass.cornerRadius = radius;
        _miniGlass.clear = source ? source.clear : NO;
        _miniGlass.blurRadius = source ? source.blurRadius : 2;
        _miniGlass.magnification = source ? source.magnification : 1;
        _miniGlass.lensScale = source ? source.lensScale : 1;
        _miniGlass.sharp = source ? source.sharp : NO;
        _miniGlass.rimless = source ? source.rimless : NO;
        [_sheet addSubview:_miniGlass];
        _miniDim = SGRDarkenGlass(_miniGlass, &kMorphCardDimKey, radius, 0.63);
        // The player's colour takes over as the capsule becomes the NPV;
        // the live refracting glass is what is visible on the first frames.
        _fieldFill = [[UIView alloc] initWithFrame:_sheet.bounds];
        _fieldFill.backgroundColor = SGRPlayerField().fieldColor ?: UIColor.blackColor;
        _fieldFill.userInteractionEnabled = NO;
        _fieldFill.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _fieldFill.layer.cornerCurve = kCACornerCurveContinuous;
        _fieldFill.layer.cornerRadius = radius;
        _fieldFill.alpha = 0;
        [_sheet addSubview:_fieldFill];
    }
    [container insertSubview:_sheet belowSubview:overlay];

    // The player's own paint is not a sublayer, so the content's transform would leave it where Spotify
    // put the player, a band below the sheet's top edge; the sheet paints instead.
    _overlayColor = CGColorRetain(overlay.layer.backgroundColor);
    overlay.layer.backgroundColor = NULL;

    _mask = [CALayer layer];
    _mask.backgroundColor = UIColor.blackColor.CGColor;
    _mask.cornerCurve = kCACornerCurveContinuous;
    overlay.layer.mask = _mask;

    if (bar.superview == container) [container bringSubviewToFront:bar];

    UIImage *artwork = SGRNowPlayingArtwork(NULL, NULL);
    if (artwork && !CGRectIsNull(_barArtwork)) {
        _cover = [[UIImageView alloc] initWithImage:artwork];
        _cover.userInteractionEnabled = NO;
        _cover.contentMode = UIViewContentModeScaleAspectFill;
        _cover.clipsToBounds = YES;
        _cover.layer.cornerCurve = kCACornerCurveContinuous;
        if (_miniMorph) {
            // The moving artwork belongs to the SAME morphing capsule as the
            // material. Without this clip it can appear outside its glass.
            _coverClip = [[UIView alloc] initWithFrame:card];
            _coverClip.clipsToBounds = YES;
            _coverClip.layer.cornerCurve = kCACornerCurveContinuous;
            _coverClip.layer.cornerRadius = radius;
            _coverClip.userInteractionEnabled = NO;
            [container addSubview:_coverClip];
            [_coverClip addSubview:_cover];
        } else {
            [container addSubview:_cover];
        }
    }

    static NSUInteger logged;
    if (logged++ < 3) SGLog(@"player morph: card %@ r=%.0f, artwork %@, cover %@, screen r=%.0f", NSStringFromCGRect(card), radius,
                            NSStringFromCGRect(_barArtwork), _cover ? @"flown" : @"not flown", screenRadius());
    return self;
}

- (void)apply:(CGFloat)t {
    UIView *container = _container, *overlay = _overlay, *bar = _bar;
    if (!container || !overlay) return;
    t = MIN(1, MAX(0, t));
    _spotifyAlpha = overlay.alpha;
    _spotifyFrame = overlay.frame;

    if (_follows) {
        // Where Spotify's animation has the player now: its frame's model value is already the end. Not drawn yet (an
        // open's first frame), it is at the bar and transparent.
        CALayer *drawn = overlay.layer.presentationLayer;
        _spotifyFrame = drawn ? drawn.frame : (CGRect){{_spotifyFrame.origin.x, self.restY}, _spotifyFrame.size};
        _spotifyAlpha = drawn ? drawn.opacity : 0;
    }
    CGRect full = container.bounds;
    CGRect sheet = lerpRect(_card, full, t);
    CGFloat radius = lerp(_cardRadius, screenRadius(), t);
    CGFloat scale = full.size.width > 0 ? sheet.size.width / full.size.width : 1;
    // The player's top goes to the sheet's: a mask clips nothing above the layer's bounds, so content
    // raised above Spotify's frame would show square corners. Spotify reads back only the player's
    // height (0x109815b4c, 0x109815c28), which stays.
    CGPoint origin = _follows ? _spotifyFrame.origin : CGPointMake(_spotifyFrame.origin.x, sheet.origin.y);
    CGSize size = overlay.bounds.size;
    CGPoint middle = CGPointMake(size.width / 2, size.height / 2);
    CGPoint target = CGPointMake(sheet.origin.x - origin.x, sheet.origin.y - origin.y);
    // A point q of the player lands at middle + scale * (q - middle) + shift; the top left at target.
    CGPoint shift = CGPointMake(target.x - middle.x + scale * middle.x, target.y - middle.y + scale * middle.y);

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [UIView performWithoutAnimation:^{
        overlay.layer.sublayerTransform = CATransform3DIdentity;
        if (!self->_follows) overlay.frame = (CGRect){origin, self->_spotifyFrame.size};
        BOOL lyricsOpen = SGHidden(SGRKeyLyricsKeepOnMinimize) && SGRPlayerLyricsOpen();
        CGRect coverInPlayer = lyricsOpen ? SGRPlayerLyricsThumbFrameIn(overlay) : coverTarget(overlay);

        overlay.layer.sublayerTransform = CATransform3DScale(CATransform3DMakeTranslation(shift.x, shift.y, 0), scale, scale, 1);
        self->_mask.frame = CGRectMake(target.x, target.y, sheet.size.width, sheet.size.height);
        self->_mask.cornerRadius = radius;
        self->_mask.opacity = 1;
        if (!self->_follows) overlay.alpha = ramp(0.08, 0.55, t);

        self->_sheet.frame = sheet;
        self->_sheet.layer.cornerRadius = radius;
        if (self->_miniMorph) {
            // Do NOT fade the entire sheet: it now contains real glass. Keep
            // its corner radius and the overlay's clipping mask identical.
            self->_miniGlass.frame = self->_sheet.bounds;
            self->_miniGlass.cornerRadius = radius;
            self->_miniGlass.alpha = 1 - ramp(0.20, 0.65, t);
            self->_fieldFill.frame = self->_sheet.bounds;
            self->_fieldFill.layer.cornerRadius = radius;
            self->_fieldFill.alpha = ramp(0.12, 0.55, t);
            self->_sheet.alpha = 1;
            self->_coverClip.frame = sheet;
            self->_coverClip.layer.cornerRadius = radius;
            self->_miniDim.frame = self->_miniGlass.contentView.bounds;
            self->_miniDim.layer.cornerRadius = radius;
        } else {
            self->_sheet.alpha = self->_follows ? self->_spotifyAlpha : ramp(0, 0.15, t);
        }

        // The card's top edge is the sheet's.
        CGFloat rise = sheet.origin.y - self->_card.origin.y;
        if (bar && !self->_follows) {
            CGRect frame = bar.frame;
            frame.origin.y = self->_barRest.origin.y + rise;
            bar.frame = frame;
            bar.alpha = 1 - ramp(0, 0.25, t);
        } else if (self->_stripPart) {
            // Under Spotify's own crossfade of the stand-in, which stays its own.
            CGFloat strip = 1 - ramp(0, 0.25, t);
            self->_stripPart.opacity = strip;
            self->_stripPane.alpha = self->_stripPaneAlpha * strip;
        }

        if (self->_cover) {
            // Worked out relative to the sheet, so the cover stays on it the whole way rather than
            // heading for where the player's cover is while that is still below the screen.
            CGRect from = CGRectOffset(self->_barArtwork, -self->_card.origin.x, -self->_card.origin.y);
            // Hold whichever cover target is visible hidden while the stand-in flies.
            if (lyricsOpen) {
                if (self->_coverHidden) { SGRPlayerSetCoverHidden(NO); self->_coverHidden = NO; }
                if (!self->_lyricsThumbHidden) { SGRPlayerSetLyricsThumbHidden(YES); self->_lyricsThumbHidden = YES; }
            } else {
                if (self->_lyricsThumbHidden) { SGRPlayerSetLyricsThumbHidden(NO); self->_lyricsThumbHidden = NO; }
                if (!self->_coverHidden) { SGRPlayerSetCoverHidden(YES); self->_coverHidden = YES; }
            }
            if (CGRectIsNull(coverInPlayer)) {
                self->_cover.hidden = YES;
            } else {
                CGRect to = CGRectMake(middle.x + scale * (coverInPlayer.origin.x - middle.x) + shift.x + origin.x,
                                       middle.y + scale * (coverInPlayer.origin.y - middle.y) + shift.y + origin.y,
                                       coverInPlayer.size.width * scale, coverInPlayer.size.height * scale);
                self->_cover.hidden = NO;
                to = CGRectOffset(to, -sheet.origin.x, -sheet.origin.y);
                CGRect flying = CGRectOffset(lerpRect(from, to, t), sheet.origin.x, sheet.origin.y);
                self->_cover.frame = self->_coverClip
                    ? CGRectOffset(flying, -sheet.origin.x, -sheet.origin.y) : flying;
                // Interpolate from the bar artwork's shape to the active player target (8pt lyrics thumbnail vs the scaled cover).
                CGFloat barRadius = SGRNowPlayingArtworkCornerRadius(from.size.width);
                CGFloat targetRadius = (lyricsOpen ? SGRRadiusCover : SGRPlayerCoverRadius() * SGRPlayerCoverScale()) * scale;
                self->_cover.layer.cornerRadius = lerp(barRadius, targetRadius, t);
                // When lyrics are open, the 72pt thumbnail stays visible even over animated artwork unless controls auto-hid it.
                BOOL hidesAtTop = lyricsOpen ? !SGRPlayerLyricsThumbShown() : SGRPlayerMotionShowing();
                self->_cover.alpha = hidesAtTop ? 1 - ramp(0.15, 0.48, t) : 1;
            }
        }
    }];
    [CATransaction commit];
}


- (void)tearDown {
    _tornDown = YES;
    UIView *overlay = _overlay;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    overlay.layer.sublayerTransform = CATransform3DIdentity;
    if (overlay.layer.mask == _mask) overlay.layer.mask = nil;
    UIView *masked = _masked, *pane = _stripPane;
    if (_stripMask && masked.layer.mask == _stripMask) masked.layer.mask = nil;
    pane.alpha = _stripPaneAlpha;
    _stripMask = nil;
    _stripPart = nil;
    _stripPane = nil;
    if (!_follows) overlay.alpha = _spotifyAlpha;
    if (overlay && !_follows) overlay.frame = _spotifyFrame;
    if (!overlay.layer.backgroundColor) overlay.layer.backgroundColor = _overlayColor;
    CGColorRelease(_overlayColor);
    _overlayColor = NULL;
    [_sheet removeFromSuperview];
    [_coverClip removeFromSuperview];
    [_cover removeFromSuperview];
    [CATransaction commit];
    if (_coverHidden) SGRPlayerSetCoverHidden(NO);
    if (_lyricsThumbHidden) SGRPlayerSetLyricsThumbHidden(NO);
    _coverHidden = NO;
    _lyricsThumbHidden = NO;
    _cover = nil;
}

- (void)dealloc {
    CGColorRelease(_overlayColor);
    _overlayColor = NULL;
}

@end

static char kMorphKey;

static SGRPlayerMorph *morphFor(SPTBarOverlayPresentationTransition *transition, BOOL create) {
    SGRPlayerMorph *morph = objc_getAssociatedObject(transition, &kMorphKey);
    if (morph || !create || SGRReduceMotion()) return morph;
    id<UIViewControllerContextTransitioning> context = [transition transitioningContext];
    UIView *container = context.containerView, *overlay = [transition overlayView];
    if (!container || !overlay || overlay.superview != container) return nil;
    if (container.traitCollection.horizontalSizeClass == UIUserInterfaceSizeClassRegular) return nil;
    morph = [[SGRPlayerMorph alloc] initWithContainer:container overlay:overlay bar:[transition barSnapshotView] barRest:[transition barFrame]];
    if (morph) objc_setAssociatedObject(transition, &kMorphKey, morph, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return morph;
}

%hook SPTBarOverlayPresentationTransition
- (void)setProgress:(double)progress {
    %orig;
    SGRPlayerMorph *morph = morphFor(self, YES);
    [morph apply:[self progress]];
    // The real tab bar stays where it is, as on iOS 26, and Spotify's stand-in, which slides down with the player,
    // is dropped: below iOS 26 with legacy glass too, where BarTransition.x gives the real bar back.
    if (morph) {
        UIView *standIn = [self tabBarSnapshotView];
        standIn.alpha = 0;
        standIn.hidden = YES;   // its alpha is Spotify's to animate as well
        SGRTabBarStandInDropped(standIn);
    }
}

- (void)destroyTransitioningContext {
    SGRPlayerMorph *morph = morphFor(self, NO);
    if (morph) {
        [morph tearDown];
        objc_setAssociatedObject(self, &kMorphKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    %orig;
}
%end

#pragma mark - 9.1.90

// 9.1.90 presents the player with MainUI_TabBarUIImpl.CompactOverlayTransition, a UIKit animator that moves the
// player up from below the screen (animateTransition:, and startInteractiveTransition: for a drag) with its own
// stand-ins (npbSnapshotView, tabBarSnapshotView; BarTransition.x). A display link reads how far up Spotify's animation
// has the player and morphs to match, so Spotify's frame, alpha and completion stay its own. It is let go once the
// transition is no longer interactive and the player has no animation left and holds still a few frames.
static const CFTimeInterval kGiveUp = 0.9;   // ticking with no move this long; UIKit's whole presentation runs about 0.5 s
static const float kCloseSpeed = 1.5;         // how much faster than Spotify's a close it runs on its own plays

@interface SGRMorphFollower : NSObject
@property (nonatomic, strong) SGRPlayerMorph *morph;
@property (nonatomic, weak) UIView *container, *overlay;
@property (nonatomic, weak) id<UIViewControllerContextTransitioning> context;
@property (nonatomic, strong) CADisplayLink *link;
@property (nonatomic) NSInteger still;
@property (nonatomic) CGFloat lastY, lastT;
@property (nonatomic) CGRect npbFrame;   // Spotify's bar frame, for the Jam close log
@property (nonatomic) CFTimeInterval settledSince;   // when it last moved or was driven by a finger, or began
@property (nonatomic) CFTimeInterval lastTick;
@property (nonatomic) BOOL sped;                     // the container's layer runs at kCloseSpeed until let go
@property (nonatomic) BOOL closing, wasInteractive;
@property (nonatomic) BOOL departed;                 // the player has been seen away from the bar
@end


// The container's clock runs at `speed` from now on, continuing from where its animations are.
static void runAtSpeed(CALayer *layer, float speed) {
    CFTimeInterval now = CACurrentMediaTime(), local = [layer convertTime:now fromLayer:nil];
    layer.speed = speed;
    layer.beginTime = layer.superlayer ? [layer.superlayer convertTime:now fromLayer:nil] : now;
    layer.timeOffset = local;
}

@implementation SGRMorphFollower
- (void)tick:(CADisplayLink *)link {
    UIView *container = self.container, *overlay = self.overlay;
    if (!container || !overlay || !overlay.window) {
        [self finish];
        return;
    }
    CALayer *drawn = overlay.layer.presentationLayer;
    CGFloat rest = self.morph.restY > 0 ? self.morph.restY : container.bounds.size.height;
    // Spotify 9.1.90 still parks its CompactOverlayTransition at the *expanded*
    // now-playing bar when a gesture is reversed. The legacy minimized card,
    // however, has been moved down into the tab row by InlineShift. Without
    // removing this shift from the progress denominator the lowest Spotify
    // presentation y (727 on the captured device) is read as progress 0.084,
    // so our sheet/avatar hover 67pt above the real compact card (y=794).
    // Use the real live inline shift, never a fixed 67pt correction.
    if (SGRLegacyTabBarMinimized()) {
        CGFloat inlineShift = SGRNowPlayingBarInlineShift();
        if (inlineShift > 0 && inlineShift < rest * 0.25)
            rest -= inlineShift;
    }
    // An open's first frame has no presentation layer yet and its model already holds the end; Spotify starts it at the bar.
    CGFloat y = drawn ? drawn.frame.origin.y : rest;
    self.lastT = rest > 0 ? MIN(1, MAX(0, 1 - y / rest)) : 1;
    [self.morph apply:self.lastT];
    BOOL interactive = self.context.isInteractive;
    // A close dragged by a finger runs faster from the moment it is let go.
    if (self.closing && self.wasInteractive && !interactive && !self.sped) {
        runAtSpeed(container.layer, kCloseSpeed);
        self.sped = YES;
    }
    self.wasInteractive = interactive;
    BOOL moved = fabs(y - self.lastY) > 0.5;
    // A cancelled interactive open can leave a completed UIKit animation key
    // attached even though its presentation has already reached the bar.
    // Never wait for that stale key to disappear before restoring our masks.
    // Only once the player has left the bar: an open's first frames sit at the bar too, still easing out.
    if (self.lastT > 0.05) self.departed = YES;
    BOOL atRest = self.departed && !interactive && self.lastT < 0.003 && fabs(y - rest) < 1.5;
    BOOL moving = moved || interactive || (!atRest && overlay.layer.animationKeys.count > 0);
    self.lastY = y;
    self.still = moving ? 0 : self.still + 1;
    // Let go once still, or kGiveUp after it last moved whatever the layer holds: a mask and a transform left on the player
    // would keep its glass buttons from drawing. Counted from the last move and over ticks only, so a stall of the main
    // thread before the slide (a cold open's first layout) does not use it up.
    CFTimeInterval now = CACurrentMediaTime();
    if (interactive || moved || !self.settledSince || now - self.lastTick > kGiveUp / 4) self.settledSince = now;
    self.lastTick = now;
    if (self.still >= 3 || now - self.settledSince > kGiveUp) [self finish];
}
- (void)finish {
    if (!self.link) return;
    static NSUInteger logged;
    if (logged++ < 3) SGLog(@"player morph: let go after %.2f s still, %@", CACurrentMediaTime() - self.settledSince, self.still >= 3 ? @"settled" : @"given up");
    [self.link invalidate];
    self.link = nil;
    // Back to 1 from where its animations are, so a close Spotify has not finished does not jump back.
    if (self.sped) runAtSpeed(self.container.layer, 1);
    SGRPlayerLyricLineUpdate();
    // Whether a close in a Jam ends at t 0: Spotify parks the player at its bar frame's top, the strip's, and restY is the card's.
    if (self.closing && self.morph.masksStrip) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            SGLog(@"player morph: Jam close ended, npbFrame %@, card %@, restY %.1f, last t %.3f", NSStringFromCGRect(self.npbFrame),
                  NSStringFromCGRect(self.morph.card), self.morph.restY, self.lastT);
        });
    }
    BOOL cancelledIntoMini = SGUseLegacyGlass() && SGRLegacyTabBarMinimized() &&
        self.lastT < 0.025 && self.morph != nil;
    [self.morph tearDown];
    self.morph = nil;
    if (cancelledIntoMini) SGRNowPlayingBarRestoreLegacyCard();
}
@end

static id ivarOf(id object, const char *name) {
    Ivar ivar = class_getInstanceVariable(object_getClass(object), name);
    return ivar ? object_getIvar(object, ivar) : nil;
}

static BOOL hasObjectIvarOf(id object, const char *name) {
    if (!object || !name) return NO;
    Class cls = object_getClass(object);
    Ivar ivar = class_getInstanceVariable(cls, name);
    if (!ivar) return NO;
    ptrdiff_t offset = ivar_getOffset(ivar);
    if (offset < 0 || (size_t)offset + sizeof(id) > class_getInstanceSize(cls)) return NO;
    const char *type = ivar_getTypeEncoding(ivar);
    return !type || !*type || type[0] == '@';
}

static BOOL setStrongIvarOf(id object, const char *name, id value) {
    if (!object || !name) return NO;
    Class cls = object_getClass(object);
    Ivar ivar = class_getInstanceVariable(cls, name);
    if (!ivar) return NO;
    ptrdiff_t offset = ivar_getOffset(ivar);
    if (offset < 0 || (size_t)offset + sizeof(id) > class_getInstanceSize(cls)) return NO;
    const char *type = ivar_getTypeEncoding(ivar);
    if (type && *type && type[0] != '@') return NO;
    __strong id *slot = (__strong id *)(void *)((char *)(__bridge void *)object + offset);
    *slot = value;
    return YES;
}

static char kFollowerKey;
static char kMorphAnimatorKey;

// A CGRect a Swift object keeps, read at its ivar's offset; CGRectNull without that ivar, or when it cannot be a CGRect
// (an Objective-C type other than one, or too little room in the object), and the class's ivars are then logged once.
static CGRect rectIvarOf(id object, const char *name) {
    Class cls = object_getClass(object);
    Ivar ivar = class_getInstanceVariable(cls, name);
    const char *type = ivar ? ivar_getTypeEncoding(ivar) : NULL;
    BOOL fits = ivar && ivar_getOffset(ivar) >= 0 && (size_t)ivar_getOffset(ivar) + sizeof(CGRect) <= class_getInstanceSize(cls);
    if (fits && (!type || !*type || strncmp(type, "{CGRect", 7) == 0)) return *(CGRect *)((char *)(__bridge void *)object + ivar_getOffset(ivar));
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        unsigned int count = 0;
        Ivar *ivars = class_copyIvarList(cls, &count);
        NSMutableString *names = [NSMutableString string];
        for (unsigned int i = 0; i < count; i++) [names appendFormat:@" %s", ivar_getName(ivars[i])];
        free(ivars);
        SGLog(@"player morph: %@ has no CGRect %s, its ivars:%@", cls, name, names);
    });
    return CGRectNull;
}

static void followTransition(id transition, id<UIViewControllerContextTransitioning> context) {
    if (SGRReduceMotion() || !context) return;
    UIView *container = context.containerView;
    if (container.traitCollection.horizontalSizeClass == UIUserInterfaceSizeClassRegular) return;
    UIViewController *to = [context viewControllerForKey:UITransitionContextToViewControllerKey];
    UIView *overlay = to.isBeingPresented ? [context viewForKey:UITransitionContextToViewKey] : [context viewForKey:UITransitionContextFromViewKey];
    if (!overlay || overlay.superview != container) return;
    [[SGRMovingCover playing] leaveOver:0];
    SGRMorphFollower *old = objc_getAssociatedObject(transition, &kFollowerKey);
    [old finish];
    SGRPlayerMorph *morph = [[SGRPlayerMorph alloc] initWithContainer:container overlay:overlay bar:ivarOf(transition, "npbSnapshotView") barRest:CGRectZero];
    if (!morph) return;
    [morph followFrom:ivarOf(transition, "npbView")];
    UIView *tabStandIn = ivarOf(transition, "tabBarSnapshotView");
    tabStandIn.alpha = 0;
    tabStandIn.hidden = YES;   // its alpha is Spotify's to animate as well
    SGRTabBarStandInDropped(tabStandIn);
    SGRMorphFollower *follower = [SGRMorphFollower new];
    follower.morph = morph;
    follower.container = container;
    follower.overlay = overlay;
    follower.context = context;
    follower.lastY = CGFLOAT_MAX;
    if (SGRNowPlayingStripHeight() > 0) follower.npbFrame = rectIvarOf(transition, "npbFrame");
    // A close plays faster: its slide, its stand-ins and so the morph that follows them. One Spotify runs on its own
    // from the start, one dragged by a finger from when it is let go (tick:).
    follower.closing = !to.isBeingPresented;
    follower.wasInteractive = context.isInteractive;
    if (follower.closing && !context.isInteractive) {
        runAtSpeed(container.layer, kCloseSpeed);
        follower.sped = YES;
    }
    follower.link = [CADisplayLink displayLinkWithTarget:follower selector:@selector(tick:)];
    follower.link.preferredFrameRateRange = CAFrameRateRangeMake(80, 120, 120);
    [follower.link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
    objc_setAssociatedObject(transition, &kFollowerKey, follower, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [follower tick:follower.link];
    static NSUInteger logged;
    if (logged++ < 3) SGLog(@"player morph: follows CompactOverlayTransition (%@)", to.isBeingPresented ? @"open" : @"close");
}

static void prepareForCompactReuse(id transition, id<UIViewControllerContextTransitioning> context) {
    SGRMorphAnimator *prev = objc_getAssociatedObject(transition, &kMorphAnimatorKey);
    if (prev && !prev.finalized && prev.transitionContext != context) {
        [prev invalidateForReuse];
        objc_setAssociatedObject(transition, &kMorphAnimatorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

static void restoreAbortTakeover(UIView *blocking, UIViewPropertyAnimator *origAnimator) {
    if (blocking) {
        blocking.hidden = NO;
        blocking.alpha = 1.0;
    }
    if (origAnimator.state == UIViewAnimatingStateStopped) {
        [origAnimator finishAnimationAtPosition:UIViewAnimatingPositionEnd];
    }
}

static void takeOverCompactTransition(id transition, id<UIViewControllerContextTransitioning> context, BOOL interactive) {
    if (SGRReduceMotion() || !context) return;
    UIView *container = context.containerView;
    if (!container || container.traitCollection.horizontalSizeClass == UIUserInterfaceSizeClassRegular || SGRSideways(container.window)) return;
    if (!hasObjectIvarOf(transition, "animator") || !hasObjectIvarOf(transition, "overlayView")) return;

    id rawOrig = ivarOf(transition, "animator");
    SGRMorphAnimator *prev = objc_getAssociatedObject(transition, &kMorphAnimatorKey);
    if (prev && !prev.finalized && rawOrig == prev) return;

    SGRNowPlayingBarPlumpReset();
    [[SGRMovingCover playing] leaveOver:0];
    CGRect card = SGRNowPlayingCardFrameIn(container, NULL);
    if (CGRectIsNull(card) || CGRectIsEmpty(card)) return;

    if (prev) {
        [prev invalidateForReuse];
        objc_setAssociatedObject(transition, &kMorphAnimatorKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }

    UIViewController *to = [context viewControllerForKey:UITransitionContextToViewControllerKey];
    BOOL presenting = to.isBeingPresented;
    UIView *overlay = ivarOf(transition, "overlayView")
        ?: (presenting ? [context viewForKey:UITransitionContextToViewKey]
                       : [context viewForKey:UITransitionContextFromViewKey]);
    if (!overlay || overlay.superview != container) return;

    UIView *barSnapshot = ivarOf(transition, "npbSnapshotView");
    UIView *barSource = ivarOf(transition, "npbView");
    UIView *tabStandIn = ivarOf(transition, "tabBarSnapshotView");
    UIView *blocking = ivarOf(transition, "blockingContentView");

    UIViewPropertyAnimator *origAnimator = ([rawOrig isKindOfClass:UIViewPropertyAnimator.class] &&
                                            ![rawOrig isKindOfClass:SGRMorphAnimator.class])
        ? (UIViewPropertyAnimator *)rawOrig
        : nil;
    // Capture Spotify's animator and context state BEFORE stopping origAnimator: on a fast flick whose gesture
    // ended before startInteractiveTransition: ran, Spotify's %orig consumes pendingTerminalIntent and leaves
    // origAnimator already running (or context non-interactive/cancelled). Pausing morphAnimator unconditionally
    // then leaves the close stage frozen over the whole app with nothing left to call continueAnimation.
    BOOL origRunning = origAnimator && origAnimator.isRunning;
    BOOL origStopped = origAnimator && origAnimator.state == UIViewAnimatingStateStopped;
    BOOL origReversed = origAnimator && origAnimator.isReversed;
    CGFloat origFraction = origAnimator ? origAnimator.fractionComplete : 0.0;
    BOOL ctxInteractive = [context respondsToSelector:@selector(isInteractive)] ? context.isInteractive : interactive;
    BOOL ctxCancelled = [context respondsToSelector:@selector(transitionWasCancelled)] ? context.transitionWasCancelled : NO;
    if (origAnimator.state == UIViewAnimatingStateActive) {
        [origAnimator stopAnimation:NO];
    }

    [overlay.layer removeAllAnimations];
    [barSnapshot.layer removeAllAnimations];
    [tabStandIn.layer removeAllAnimations];
    [blocking.layer removeAllAnimations];

    overlay.transform = CGAffineTransformIdentity;
    if (barSnapshot) {
        barSnapshot.alpha = 1.0;
        barSnapshot.hidden = NO;
        barSnapshot.transform = CGAffineTransformIdentity;
    }
    if (tabStandIn) {
        tabStandIn.alpha = 0.0;
        tabStandIn.hidden = YES;
        SGRTabBarStandInDropped(tabStandIn);
    }
    if (blocking) {
        blocking.alpha = 0.0;
        blocking.hidden = YES;
    }

    SGRMorphStage *stage = [[SGRMorphStage alloc] initWithContainer:container
                                                            overlay:overlay
                                                        barSnapshot:barSnapshot
                                                          barSource:barSource
                                                         presenting:presenting];
    if (!stage) {
        restoreAbortTakeover(blocking, origAnimator);
        return;
    }

    SGRMorphAnimator *morphAnimator = [[SGRMorphAnimator alloc] initWithStage:stage
                                                                   presenting:presenting
                                                             originalAnimator:origAnimator
                                                            transitionContext:context];
    if (!setStrongIvarOf(transition, "animator", morphAnimator)) {
        [stage tearDownCompleted:NO presenting:presenting];
        restoreAbortTakeover(blocking, origAnimator);
        return;
    }
    objc_setAssociatedObject(transition, &kMorphAnimatorKey, morphAnimator, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    if (interactive) {
        if (presenting) {
            [morphAnimator startAutoOpenInteractive];
        } else if (origRunning || origStopped || !ctxInteractive || ctxCancelled) {
            BOOL rev = origReversed || ctxCancelled;
            SGLog(@"[diag:c5-morph] interactive close already terminal after orig (origRun=%d origStop=%d origRev=%d origF=%.2f ctxInter=%d ctxCancel=%d) -> continuing rev=%d",
                  origRunning, origStopped, origReversed, origFraction, ctxInteractive, ctxCancelled, rev);
            [morphAnimator pauseAnimation];
            if (isfinite(origFraction) && origFraction > 0.0 && origFraction < 1.0) {
                morphAnimator.fractionComplete = origFraction;
            }
            morphAnimator.reversed = rev;
            [morphAnimator continueAnimationWithTimingParameters:nil durationFactor:1.0];
        } else {
            [morphAnimator pauseAnimation];
        }
    } else {
        [morphAnimator startAnimation];
    }

    SGLog(@"[diag:morph] takeover pres=%d inter=%d autoOpen=%d origRun=%d ctxInter=%d ovFrame=%@ ovAlpha=%.2f",
          presenting, interactive, (presenting && interactive), origRunning, ctxInteractive, NSStringFromCGRect(overlay.frame), overlay.alpha);

    static NSUInteger logged;
    if (logged++ < 3) {
        SGLog(@"player morph: took over CompactOverlayTransition (%@, %@)",
              presenting ? @"open" : @"close",
              interactive ? @"interactive" : @"tap");
    }
}

static void diagDumpCompactTransitionOnce(id transition) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class cls = object_getClass(transition);
        unsigned int ivarCount = 0;
        Ivar *ivars = class_copyIvarList(cls, &ivarCount);
        NSMutableArray<NSString *> *ivarNames = [NSMutableArray array];
        for (unsigned int i = 0; i < ivarCount; i++) {
            [ivarNames addObject:[NSString stringWithFormat:@"%s(%s)", ivar_getName(ivars[i]), ivar_getTypeEncoding(ivars[i]) ?: "?"]];
        }
        free(ivars);
        unsigned int methCount = 0;
        Method *meths = class_copyMethodList(cls, &methCount);
        NSMutableArray<NSString *> *methNames = [NSMutableArray array];
        for (unsigned int i = 0; i < methCount; i++) {
            [methNames addObject:NSStringFromSelector(method_getName(meths[i]))];
        }
        free(meths);
        SGLog(@"[diag:morph] CompactOverlayTransition ivars=[%@] methods=[%@]",
              [ivarNames componentsJoinedByString:@", "], [methNames componentsJoinedByString:@", "]);
    });
}

static UIView *diagOverlayFromContext(id transition, id<UIViewControllerContextTransitioning> context, BOOL *outPresenting) {
    UIViewController *to = [context viewControllerForKey:UITransitionContextToViewControllerKey];
    BOOL presenting = to.isBeingPresented;
    if (outPresenting) *outPresenting = presenting;
    return ivarOf(transition, "overlayView")
        ?: (presenting ? [context viewForKey:UITransitionContextToViewKey]
                       : [context viewForKey:UITransitionContextFromViewKey]);
}

#pragma mark - Reduce Motion

// Nothing travels: a picture of the window from before goes over it, Spotify's slide under the picture is over at once,
// and the picture fades. Spotify's animations, its stand-ins and its completion stay its own.
static const CFTimeInterval kDissolve = 0.2;
static const float kAtOnce = 100;   // Spotify's half second in 5 ms

static UIView *pictureOf(UIWindow *window) {
    UIView *picture = [window snapshotViewAfterScreenUpdates:NO];
    picture.userInteractionEnabled = NO;
    return picture;
}

static void dissolve(UIView *container, UIWindow *window, UIView *picture) {
    static NSUInteger latest;
    NSUInteger mine = ++latest;
    runAtSpeed(container.layer, kAtOnce);
    [window addSubview:picture];
    // The first open after a launch lays the player out for some 0.4 s in this turn, which the fade would lose.
    dispatch_async(dispatch_get_main_queue(), ^{
        [UIView animateWithDuration:kDissolve delay:0 options:UIViewAnimationOptionCurveEaseInOut animations:^{
            picture.alpha = 0;
        } completion:^(BOOL finished) {
            [picture removeFromSuperview];
            // The container is shared: a close during the open's fade still needs its speed.
            if (mine != latest) return;
            CALayer *layer = container.layer;
            layer.speed = 1;
            layer.beginTime = layer.timeOffset = 0;
            SGRPlayerLyricLineUpdate();   // its clock was laid against the fast one
        }];
    });
}

// A drag moves the player with the finger, and what is left of the way when it is let go dissolves.
@interface SGRDragWatch : NSObject
@property (nonatomic, weak) id<UIViewControllerContextTransitioning> context;
@end

@implementation SGRDragWatch
- (void)tick:(CADisplayLink *)link {
    id<UIViewControllerContextTransitioning> context = self.context;
    if (context.isInteractive) return;
    [link invalidate];
    UIView *container = context.containerView;
    UIWindow *window = container.window;
    if (window) dissolve(container, window, pictureOf(window));
}
@end

static void dissolveTransition(id<UIViewControllerContextTransitioning> context, void (^spotify)(void)) {
    UIView *container = context.containerView;
    UIWindow *window = container.window;
    if (context.isInteractive || !window) {
        spotify();
        SGRDragWatch *watch = [SGRDragWatch new];
        watch.context = context;
        [[CADisplayLink displayLinkWithTarget:watch selector:@selector(tick:)] addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        return;
    }
    UIView *picture = pictureOf(window);
    spotify();
    dissolve(container, window, picture);
    static dispatch_once_t once;
    dispatch_once(&once, ^{ SGLog(@"player morph: Reduce Motion, the player dissolves"); });
}

%hook _TtC19MainUI_TabBarUIImpl24CompactOverlayTransition
- (void)animateTransition:(id<UIViewControllerContextTransitioning>)context {
    BOOL diagPres = NO;
    UIView *diagOv = nil;
    if (!SGBelowiOS26()) {
        prepareForCompactReuse(self, context);
        SGRNowPlayingBarPlumpReset();
    }
    if (SGRReduceMotion()) {
        dissolveTransition(context, ^{ %orig; });
        return;
    }
    if (!SGBelowiOS26()) {
        diagDumpCompactTransitionOnce(self);
        diagOv = diagOverlayFromContext(self, context, &diagPres);
        SGRMorphDiagLogPhase([NSString stringWithFormat:@"animate PRE-orig pres=%d", diagPres], diagOv);
    }
    %orig;
    if (!SGBelowiOS26()) {
        SGRMorphDiagLogPhase([NSString stringWithFormat:@"animate POST-orig pres=%d", diagPres],
                             diagOverlayFromContext(self, context, NULL) ?: diagOv);
        takeOverCompactTransition(self, context, NO);
    } else {
        followTransition(self, context);
    }
}
- (void)startInteractiveTransition:(id<UIViewControllerContextTransitioning>)context {
    BOOL diagPres = NO;
    UIView *diagOv = nil;
    if (!SGBelowiOS26()) {
        prepareForCompactReuse(self, context);
        SGRNowPlayingBarPlumpReset();
    }
    if (SGRReduceMotion()) {
        dissolveTransition(context, ^{ %orig; });
        return;
    }
    if (!SGBelowiOS26()) {
        diagDumpCompactTransitionOnce(self);
        diagOv = diagOverlayFromContext(self, context, &diagPres);
        SGRMorphDiagLogPhase([NSString stringWithFormat:@"startInter PRE-orig pres=%d", diagPres], diagOv);
    }
    %orig;
    if (!SGBelowiOS26()) {
        SGRMorphDiagLogPhase([NSString stringWithFormat:@"startInter POST-orig pres=%d", diagPres],
                             diagOverlayFromContext(self, context, NULL) ?: diagOv);
        takeOverCompactTransition(self, context, YES);
    } else {
        followTransition(self, context);
    }
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    SGRequireClasses(@[@"SPTBarOverlayPresentationTransition"]);
}
