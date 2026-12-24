#import "Core/SGCore.h"
#import "SGRStretchHero.h"
#import "SGRStretchHeroMath.h"
#import "SGRSideways.h"
#import "SGRTokens.h"

const CGFloat SGRStretchHeroDissolve = 0.46, SGRStretchHeroScrim = 140, SGRStretchHeroScrimAlpha = 0.28;

// A pull this far is a pull and not a bounce at the end of a scroll: where the clip check runs.
static const CGFloat kClipCheckPull = 24;

static void *kListContext = &kListContext;

static void setFrame(UIView *view, CGRect frame) {
    if (view && !CGRectIsEmpty(frame) && !CGRectEqualToRect(view.frame, frame)) view.frame = frame;
}

@implementation SGRStretchHero {
    CALayer *_mask;              // content's mask while it dissolves: _opaque over _fade
    CALayer *_opaque;            // from the top down to the dissolve, grown by the pull
    CAGradientLayer *_fade;      // the dissolve, a fixed height on the bottom with fixed stops
    __weak UIScrollView *_list;  // the page's list, watched for the pull at its top while the hero is in a window
    BOOL _clipChecked;           // this hero has been through the clip log's check
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.userInteractionEnabled = NO;
    self.accessibilityElementsHidden = YES;
    self.clipsToBounds = YES;

    _content = [[UIView alloc] initWithFrame:self.bounds];
    _content.userInteractionEnabled = NO;
    [self addSubview:_content];

    // Above the content whatever else is added to the view later.
    _scrim = [CAGradientLayer layer];
    _scrim.zPosition = 1;
    _scrim.colors = @[(id)[UIColor colorWithWhite:0 alpha:SGRStretchHeroScrimAlpha].CGColor, (id)UIColor.clearColor.CGColor];
    [self.layer addSublayer:_scrim];

    _mask = [CALayer layer];
    _opaque = [CALayer layer];
    _opaque.backgroundColor = UIColor.blackColor.CGColor;
    [_mask addSublayer:_opaque];
    _fade = [CAGradientLayer layer];
    _fade.colors = @[(id)UIColor.blackColor.CGColor, (id)[UIColor colorWithWhite:0 alpha:0.28].CGColor,
                     (id)UIColor.clearColor.CGColor];
    _fade.locations = @[@0, @0.62, @1];
    [_mask addSublayer:_fade];
    _dissolves = YES;
    _content.layer.mask = _mask;
    _logName = @"hero";
    return self;
}

- (void)dealloc {
    [_list removeObserver:self forKeyPath:@"contentOffset" context:kListContext];
}

- (void)setDissolves:(BOOL)dissolves {
    if (_dissolves == dissolves) return;
    _dissolves = dissolves;
    [self sgr_applyMask];
}

- (BOOL)sideways {
    return !CGRectIsEmpty(_sidewaysFrame);
}

- (void)sgr_applyMask {
    _content.layer.mask = _dissolves && !self.sideways ? _mask : nil;
}

- (void)setSidewaysFrame:(CGRect)frame {
    if (CGRectEqualToRect(_sidewaysFrame, frame)) return;
    _sidewaysFrame = frame;
    BOOL sideways = self.sideways;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.layer.cornerRadius = sideways ? SGRRadiusCover : 0;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    // Its hidden is a subclass's.
    _scrim.opacity = sideways ? 0 : 1;
    [self sgr_applyMask];
    [CATransaction commit];
    [self setNeedsLayout];
    [self sgr_place];
}

- (CGFloat)baseOverhang {
    return 0;
}

- (CGFloat)pull {
    UIScrollView *list = _list;
    UIView *host = self.superview;
    if (!list || !host) return 0;
    CGFloat hostTopInList = [host convertPoint:CGPointZero toView:list].y;
    return SGRStretchHeroPull(hostTopInList, list.contentOffset.y, self.baseOverhang);
}

- (CGFloat)stretch {
    return self.sideways ? 0 : SGRStretchHeroStretch(self.bounds.size.height, _restHeight, self.baseOverhang);
}

// A pull is a change of the hero's height, so the frame write in -sgr_place is what lays this out again.
- (void)layoutSubviews {
    [super layoutSubviews];
    CGRect bounds = self.bounds;
    if (bounds.size.height < 1) return;
    // Never past the top: the bounds are restHeight and the pull.
    CGFloat fade = round(_restHeight * SGRStretchHeroDissolve);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _content.frame = bounds;
    _scrim.frame = CGRectMake(0, 0, bounds.size.width, MIN(SGRStretchHeroScrim, bounds.size.height));
    _mask.frame = bounds;
    _opaque.frame = CGRectMake(0, 0, bounds.size.width, bounds.size.height - fade);
    _fade.frame = CGRectMake(0, bounds.size.height - fade, bounds.size.width, fade);
    [CATransaction commit];
}

- (void)revealDissolveOver:(CFTimeInterval)duration curve:(CAMediaTimingFunction *)curve {
    id opaque = (id)UIColor.blackColor.CGColor;
    CABasicAnimation *reveal = [CABasicAnimation animationWithKeyPath:@"colors"];
    reveal.fromValue = @[opaque, opaque, opaque];
    reveal.duration = duration;
    reveal.timingFunction = curve;
    [_fade addAnimation:reveal forKey:@"reveal"];
}

- (void)sgr_place {
    [self sgr_placeForPull:self.pull];
}

- (void)sgr_placeForPull:(CGFloat)pull {
    if (self.sideways) {
        setFrame(self, _sidewaysFrame);
        SGRFadeUnderPlayer(self, nil);
        return;
    }
    UIView *host = self.superview;
    if (!host || _restHeight < 1 || host.bounds.size.width < 1) return;
    // A square is placed in the whole width, by its own page.
    CGRect across = _dissolves ? SGRCoverAcross(host) : host.bounds;
    CGRect placed = SGRStretchHeroFrame(across.size.width, _restHeight, self.baseOverhang, pull);
    placed.origin.x = CGRectGetMinX(across);
    setFrame(self, placed);
    if (_dissolves) SGRFadeUnderPlayer(self, host);
    if (pull > kClipCheckPull && !_clipChecked) [self sgr_checkClip:pull];
}

// Once per hero instance: unclip any ancestor strictly between the host and the list that would cut the
// stretch off, and log once per page kind whether anything clipped.
- (void)sgr_checkClip:(CGFloat)pull {
    _clipChecked = YES;
    UIScrollView *list = _list;
    UIView *host = self.superview;
    UIView *hostClips = (host && host != list && host.clipsToBounds) ? host : nil;
    NSMutableArray<NSString *> *unclipped = nil;
    for (UIView *v = host.superview; v && v != list; v = v.superview) {
        if (!v.clipsToBounds) continue;
        v.clipsToBounds = NO;
        if (!unclipped) unclipped = [NSMutableArray array];
        [unclipped addObject:NSStringFromClass(v.class)];
    }
    static NSMutableSet<NSString *> *logged;
    if (!logged) logged = [NSMutableSet set];
    if ([logged containsObject:_logName]) return;
    [logged addObject:_logName];
    if (unclipped.count || hostClips) {
        NSMutableArray<NSString *> *parts = [NSMutableArray array];
        if (unclipped.count) [parts addObject:[NSString stringWithFormat:@"unclipped %@", [unclipped componentsJoinedByString:@", "]]];
        if (hostClips) [parts addObject:[NSString stringWithFormat:@"cut off by host %@", NSStringFromClass(hostClips.class)]];
        SGLog(@"redesign %@: hero stretched %.0fpt over the pull, %@", _logName, pull, [parts componentsJoinedByString:@"; "]);
    } else {
        SGLog(@"redesign %@: hero stretched %.0fpt over the pull, nothing clips it", _logName, pull);
    }
}

- (void)listDidScroll {
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context != kListContext) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }
    // Most steps are the list scrolling, the hero neither pulled nor coming back from a pull: nothing to place.
    CGFloat pull = self.pull;
    if (SGRStretchHeroNeedsPlace(pull, self.bounds.size.height, _restHeight, self.baseOverhang)) {
        [self sgr_placeForPull:pull];
    }
    [self listDidScroll];
}

- (void)sgr_watchList {
    UIScrollView *list = nil;
    for (UIView *v = self.window ? self.superview : nil; v && !list; v = v.superview) {
        if ([v isKindOfClass:UIScrollView.class]) list = (UIScrollView *)v;
    }
    if (list == _list) return;
    [_list removeObserver:self forKeyPath:@"contentOffset" context:kListContext];
    _list = list;
    [list addObserver:self forKeyPath:@"contentOffset" options:0 context:kListContext];
    [self sgr_place];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self sgr_watchList];
}

- (void)didMoveToSuperview {
    [super didMoveToSuperview];
    [self sgr_watchList];
}

- (void)safeAreaInsetsDidChange {
    [super safeAreaInsetsDidChange];
    [self sgr_place];
}

@end
