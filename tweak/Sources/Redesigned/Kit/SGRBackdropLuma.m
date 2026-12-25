#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "SGRBackdropLuma.h"

// -[_UILumaTrackingBackdropView] (UIKitCore, iOS 27.2). It starts paused, and calls its delegate with 1 for a light
// background and 2 for a dark one as the mean luminance leaves the two boundaries.
typedef struct { double minimum, maximum; } SGRLumaBounds;
@interface NSObject (SGRLumaTracker)
- (instancetype)initWithTransitionBoundaries:(SGRLumaBounds)bounds delegate:(id)delegate frame:(CGRect)frame;
- (void)setPaused:(BOOL)paused;
- (void)unpauseAfterSeedingWithLumaLevel:(NSUInteger)level;
@end

static const NSUInteger kLight = 1, kDark = 2;
// Of the mean over one tracker's area. Wider hysteresis keeps bright covers from chattering across gutters.
static const SGRLumaBounds kBounds = {0.05, 0.10};
// Asymmetric debounce: light turns on quickly so text stays legible, dark waits past black card gutters.
static const NSTimeInterval kBrightDebounce = 0.05, kDarkDebounce = 0.30;
// Text takes light from this far around it, as glass blurs what is behind. A tracker tells a mean, in which one cover under
// a long line would be lost, so a wide pane has a row of trackers, each about half a small cover wide (up to eight).
static const CGFloat kReach = 14, kTrackerWidth = 50, kBottomCoordMinWidth = 100;
static const NSUInteger kMostTrackers = 8;
static BOOL sg_lastBottomBright;
static NSHashTable<id> *sg_bottomWatches;

static BOOL isInBottomQuarter(UIView *target) {
    UIWindow *window = target.window;
    if (!window || window.bounds.size.height < 1) return NO;
    CGRect frame = [target convertRect:target.bounds toView:window];
    return CGRectGetMidY(frame) >= window.bounds.size.height * 0.75;
}

static BOOL canDriveBottomBright(UIView *target) {
    return target && !target.hidden && target.alpha >= 0.01 && target.bounds.size.width >= kBottomCoordMinWidth && isInBottomQuarter(target);
}

@interface SGRLumaWatch : UIView
@property (nonatomic, weak) UIView *target;
@property (nonatomic) CGRect part;   // in the target's coordinates, null for all of it
@property (nonatomic, copy) void (^changed)(UIView *view);
@property (nonatomic) BOOL bright;
@property (nonatomic) BOOL frozen;
- (void)seedBright:(BOOL)bright;
- (void)cancelPending;
- (void)applySyncedBright:(BOOL)bright;
@end

@implementation SGRLumaWatch {
    NSMutableArray<UIView *> *_trackers;
    NSHashTable<UIView *> *_lit;   // the trackers that have something bright behind them
    NSArray<NSLayoutConstraint *> *_edges;
    NSMutableArray<id> *_observers;
    NSUInteger _pendingEpoch;
    BOOL _hasPending;
    BOOL _pendingBright;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.userInteractionEnabled = NO;
    self.accessibilityElementsHidden = YES;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    _part = CGRectNull;
    _trackers = [NSMutableArray array];
    _lit = [NSHashTable weakObjectsHashTable];
    _observers = [NSMutableArray array];
    __weak SGRLumaWatch *weakSelf = self;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    for (NSNotificationName name in @[UIApplicationWillEnterForegroundNotification, UIApplicationDidBecomeActiveNotification]) {
        id token = [center addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
            (void)note;
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf resumeAndReevaluate];
            });
        }];
        [_observers addObject:token];
    }
    return self;
}

- (void)dealloc {
    for (id token in _observers) [NSNotificationCenter.defaultCenter removeObserver:token];
}

- (void)cancelPending {
    _pendingEpoch++;
    _hasPending = NO;
}

- (void)resumeAndReevaluate {
    if (!self.window || _frozen) return;
    UIView *target = _target;
    if (!target || target.hidden || target.alpha < 0.01) return;
    for (UIView *tracker in _trackers) [self start:tracker];
    [self report];
}

- (void)start:(UIView *)tracker {
    [(id)tracker setPaused:NO];
    [(id)tracker unpauseAfterSeedingWithLumaLevel:[_lit containsObject:tracker] ? kLight : kDark];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (self.window) for (UIView *tracker in _trackers) [self start:tracker];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize size = self.bounds.size;
    // Wide bars segment into multiple trackers even when _part is CGRectNull so a bright cover under
    // any section of the bar isn't averaged away into black.
    NSUInteger count = size.width > kTrackerWidth ? MIN(kMostTrackers, MAX(1, (NSUInteger)ceil(size.width / kTrackerWidth))) : 1;
    BOOL lost = NO;
    while (_trackers.count > count) {
        lost = lost || [_lit containsObject:_trackers.lastObject];
        [_lit removeObject:_trackers.lastObject];
        [_trackers.lastObject removeFromSuperview];
        [_trackers removeLastObject];
    }
    while (_trackers.count < count) {
        UIView *tracker = (UIView *)[[NSClassFromString(@"_UILumaTrackingBackdropView") alloc] initWithTransitionBoundaries:kBounds delegate:self frame:CGRectZero];
        tracker.userInteractionEnabled = NO;
        [_trackers addObject:tracker];
        if (_bright) [_lit addObject:tracker];
        [self addSubview:tracker];
        if (self.window) [self start:tracker];
    }
    for (NSUInteger i = 0; i < count; i++) {
        CGRect frame = CGRectMake(size.width * i / count, 0, size.width / count, size.height);
        if (!CGRectEqualToRect(_trackers[i].frame, frame)) _trackers[i].frame = frame;
    }
    // What it saw is another tracker's to see now: that one starts from bright, or the glass would blink until it has looked.
    if (lost && ![_lit containsObject:_trackers.lastObject]) {
        [_lit addObject:_trackers.lastObject];
        [(id)_trackers.lastObject setPaused:YES];
        if (self.window) [self start:_trackers.lastObject];
    }
    [self report];
}

- (void)seedBright:(BOOL)bright {
    [self cancelPending];
    _bright = bright;
    for (UIView *tracker in _trackers) {
        if (bright) [_lit addObject:tracker];
        else [_lit removeObject:tracker];
        if (self.window) [self start:tracker];
    }
    UIView *target = _target;
    if (canDriveBottomBright(target)) {
        sg_lastBottomBright = bright;
    }
}

- (void)applySyncedBright:(BOOL)bright {
    if (_frozen || bright == _bright) return;
    // Never force a narrow sibling dark while its own trackers still see bright content.
    if (!bright && _lit.anyObject != nil) return;
    UIView *target = _target;
    if (!target || target.hidden || target.alpha < 0.01) return;
    [self cancelPending];
    _bright = bright;
    for (UIView *tracker in _trackers) {
        if (bright) [_lit addObject:tracker];
        else [_lit removeObject:tracker];
        if (self.window) [self start:tracker];
    }
    if (_changed) _changed(target);
}

- (void)commitBright:(BOOL)bright {
    _hasPending = NO;
    UIView *target = _target;
    if (!target || _frozen || target.hidden || target.alpha < 0.01) return;
    BOOL drivesBottom = canDriveBottomBright(target);
    if (drivesBottom) sg_lastBottomBright = bright;
    if (bright == _bright) return;
    _bright = bright;
    SGLog(@"bar glass: %@ behind %@", bright ? @"bright" : @"dark", target.superview.class);
    if (_changed) _changed(target);
    if (drivesBottom && sg_bottomWatches) {
        UIWindow *window = target.window;
        for (SGRLumaWatch *other in sg_bottomWatches.allObjects) {
            if (other == self || other.frozen || other.target.window != window) continue;
            // Sync collapsed/narrow bottom-row siblings with the wide bar's committed brightness.
            if (other.target && other.target.bounds.size.width < kBottomCoordMinWidth && isInBottomQuarter(other.target)) {
                [other applySyncedBright:bright];
            }
        }
    }
}

- (void)backgroundLumaView:(id)view didTransitionToLevel:(NSUInteger)level {
    UIView *target = _target;
    if (!target || target.hidden || target.alpha < 0.01) return;
    if (level == kLight) [_lit addObject:view];
    else [_lit removeObject:view];
    [self report];
}

- (void)report {
    UIView *target = _target;
    if (!target || _frozen || target.hidden || target.alpha < 0.01) return;
    BOOL rawBright = _lit.anyObject != nil;
    if (rawBright == _bright) {
        [self cancelPending];
        if (canDriveBottomBright(target)) sg_lastBottomBright = rawBright;
        return;
    }
    if (_hasPending && _pendingBright == rawBright) return;
    NSUInteger epoch = ++_pendingEpoch;
    _hasPending = YES;
    _pendingBright = rawBright;
    NSTimeInterval delay = rawBright ? kBrightDebounce : kDarkDebounce;
    __weak SGRLumaWatch *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        SGRLumaWatch *strong = weakSelf;
        if (!strong || strong->_pendingEpoch != epoch) return;
        [strong commitBright:rawBright];
    });
}

// By constraints, so it moves with the target inside an animation of the target's.
- (void)place {
    UIView *target = _target;
    CGRect part = CGRectIsNull(_part) ? target.bounds : CGRectInset(_part, -kReach, -kReach);
    // A tab bar's platter by its frame: UIKit and the minimized bar (TabBar.x) both place it in each pass of the bar, a
    // constraint on it asks the bar for another pass each time, and the app hangs. Those passes come back here.
    if (SGClassNamed(target.class, @"PlatterView")) {
        self.translatesAutoresizingMaskIntoConstraints = YES;
        CGRect frame = [target convertRect:part toView:self.superview];
        if (!CGRectEqualToRect(self.frame, frame)) self.frame = frame;
        return;
    }
    CGSize size = target.bounds.size;
    CGFloat edges[] = {CGRectGetMinX(part), CGRectGetMaxX(part) - size.width, CGRectGetMinY(part), CGRectGetMaxY(part) - size.height};
    if (CGRectIsNull(_part)) edges[0] = edges[1] = edges[2] = edges[3] = 0;
    if (!_edges.firstObject.active) {
        _edges = @[[self.leftAnchor constraintEqualToAnchor:target.leftAnchor], [self.rightAnchor constraintEqualToAnchor:target.rightAnchor],
                   [self.topAnchor constraintEqualToAnchor:target.topAnchor], [self.bottomAnchor constraintEqualToAnchor:target.bottomAnchor]];
        [NSLayoutConstraint activateConstraints:_edges];
    }
    for (NSUInteger i = 0; i < 4; i++) if (_edges[i].constant != edges[i]) _edges[i].constant = edges[i];
}
@end

static BOOL trackerAvailable(void) {
    static BOOL available;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class tracker = NSClassFromString(@"_UILumaTrackingBackdropView");
        available = [tracker instancesRespondToSelector:@selector(initWithTransitionBoundaries:delegate:frame:)]
            && [tracker instancesRespondToSelector:@selector(setPaused:)]
            && [tracker instancesRespondToSelector:@selector(unpauseAfterSeedingWithLumaLevel:)];
        if (!available) SGLog(@"bar glass: no luminance tracker, the bars stay dimmed");
    });
    return available;
}

static char kWatchKey;

static SGRLumaWatch *watchOf(UIView *view) {
    SGRLumaWatch *watch = objc_getAssociatedObject(view, &kWatchKey);
    if (!watch) {
        watch = [SGRLumaWatch new];
        watch.target = view;
        objc_setAssociatedObject(view, &kWatchKey, watch, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return watch;
}

BOOL SGRBrightBehind(UIView *view, void (^changed)(UIView *view)) {
    if (!trackerAvailable()) return YES;
    BOOL isNew = (objc_getAssociatedObject(view, &kWatchKey) == nil);
    SGRLumaWatch *watch = watchOf(view);
    watch.changed = changed;
    if (view.window && isInBottomQuarter(view)) {
        if (!sg_bottomWatches) sg_bottomWatches = [NSHashTable weakObjectsHashTable];
        [sg_bottomWatches addObject:watch];
        if (isNew && sg_lastBottomBright) [watch seedBright:YES];
    }
    // Outside any effect view around the pane: a visual effect view takes no subviews of its own, and its glass would be
    // what is measured.
    UIView *under = view;
    while ([under.superview isKindOfClass:UIVisualEffectView.class] || [under.superview.superview isKindOfClass:UIVisualEffectView.class]) under = under.superview;
    UIView *host = under.superview;
    if (!host) return watch.bright;
    if (watch.superview != host) {
        // The watch of a pane that UIKit has replaced here would go on measuring for nobody.
        for (UIView *old in host.subviews) {
            if ([old isKindOfClass:SGRLumaWatch.class] && ![((SGRLumaWatch *)old).target isDescendantOfView:host]) [old removeFromSuperview];
        }
        [host insertSubview:watch belowSubview:under];
    }
    // Under the pane by depth too, as a pane has a depth of its own (SGGlass.m) and goes in anew at index 0. Over it, the
    // watch measures the glass, whose own dark turns the answer around five times a second over a gray (iOS 27.0).
    CGFloat depth = under.layer.zPosition - 1;
    if (watch.layer.zPosition != depth) watch.layer.zPosition = depth;
    [watch place];
    return watch.bright;
}

void SGRMeasureBehind(UIView *view, CGRect part) {
    if (!trackerAvailable()) return;
    SGRLumaWatch *watch = watchOf(view);
    if (CGRectEqualToRect(watch.part, part)) return;
    watch.part = part;
    if (watch.superview) [watch place];
    [watch setNeedsLayout];
}

void SGRStopBehind(UIView *view) {
    SGRLumaWatch *watch = objc_getAssociatedObject(view, &kWatchKey);
    // A report on its way would ask for the brightness again, and put the watch back.
    [watch cancelPending];
    watch.changed = nil;
    [watch removeFromSuperview];
}

void SGRSeedBehind(UIView *view, BOOL bright) {
    if (!trackerAvailable() || !view) return;
    SGRLumaWatch *watch = watchOf(view);
    [watch seedBright:bright];
}

BOOL SGRLastBottomBright(void) {
    return sg_lastBottomBright;
}

void SGRFreezeBehind(UIView *view, BOOL frozen) {
    if (!view) return;
    SGRLumaWatch *watch = objc_getAssociatedObject(view, &kWatchKey);
    if (!watch) return;
    watch.frozen = frozen;
    if (frozen) [watch cancelPending];
    else [watch resumeAndReevaluate];
}
