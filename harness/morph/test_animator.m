#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <math.h>
#import <stdio.h>
#import <stdlib.h>
#import <unistd.h>

#import "Redesigned/Player/Morph/SGRMorphSpec.h"
#import "Redesigned/Player/Morph/SGRMorphStage.h"
#import "Redesigned/Player/Morph/SGRMorphAnimator.h"
#import "Redesigned/Kit/SGRField.h"

#pragma mark - Mock QuartzCore & UIKit Implementation

const CATransform3D CATransform3DIdentity = {
    1, 0, 0, 0,
    0, 1, 0, 0,
    0, 0, 1, 0,
    0, 0, 0, 1
};
CALayerCornerCurve const kCACornerCurveContinuous = @"continuous";
CALayerCornerCurve const kCACornerCurveCircular = @"circular";

static NSMutableArray<NSValue *> *gRecordedKeyframes = nil;
static NSMutableArray<UIViewPropertyAnimator *> *gCreatedAnimators = nil;
static NSMutableArray<UIView *> *gCenterMutatedViews = nil;

static void resizeSubviews(UIView *parent, CGSize oldSize, CGSize newSize);

@interface CALayer ()
@property (nonatomic, weak) UIView *owningView;
@end

@implementation CALayer {
    NSMutableArray<CALayer *> *_sublayersMutable;
    CGColorRef _bgColor;
    CGColorRef _bdColor;
    CGColorRef _shadowColor;
    CGPathRef _shadowPath;
}
- (instancetype)init {
    if ((self = [super init])) {
        _sublayersMutable = [NSMutableArray array];
        _sublayerTransform = CATransform3DIdentity;
        _opacity = 1.0f;
        _cornerCurve = kCACornerCurveCircular;
        _anchorPoint = CGPointMake(0.5, 0.5);
    }
    return self;
}
- (void)dealloc {
    CGColorRelease(_bgColor);
    CGColorRelease(_bdColor);
    CGColorRelease(_shadowColor);
    CGPathRelease(_shadowPath);
}
- (CGRect)frame {
    return CGRectMake(_position.x - _anchorPoint.x * _bounds.size.width,
                      _position.y - _anchorPoint.y * _bounds.size.height,
                      _bounds.size.width,
                      _bounds.size.height);
}
- (void)setFrame:(CGRect)frame {
    CGSize oldSize = _bounds.size;
    _bounds.size = frame.size;
    _position = CGPointMake(frame.origin.x + _anchorPoint.x * frame.size.width,
                            frame.origin.y + _anchorPoint.y * frame.size.height);
    if (_owningView) resizeSubviews(_owningView, oldSize, _bounds.size);
}
- (void)setBounds:(CGRect)bounds {
    CGSize oldSize = _bounds.size;
    _bounds = bounds;
    if (_owningView) resizeSubviews(_owningView, oldSize, _bounds.size);
}
- (void)setPosition:(CGPoint)position {
    if (_owningView && gCenterMutatedViews && ![gCenterMutatedViews containsObject:_owningView]) {
        [gCenterMutatedViews addObject:_owningView];
    }
    _position = position;
}
- (CGColorRef)backgroundColor { return _bgColor; }
- (void)setBackgroundColor:(CGColorRef)backgroundColor {
    if (_bgColor == backgroundColor) return;
    CGColorRelease(_bgColor);
    _bgColor = CGColorRetain(backgroundColor);
}
- (CGColorRef)borderColor { return _bdColor; }
- (void)setBorderColor:(CGColorRef)borderColor {
    if (_bdColor == borderColor) return;
    CGColorRelease(_bdColor);
    _bdColor = CGColorRetain(borderColor);
}
- (CGColorRef)shadowColor { return _shadowColor; }
- (void)setShadowColor:(CGColorRef)shadowColor {
    if (_shadowColor == shadowColor) return;
    CGColorRelease(_shadowColor);
    _shadowColor = CGColorRetain(shadowColor);
}
- (CGPathRef)shadowPath { return _shadowPath; }
- (void)setShadowPath:(CGPathRef)shadowPath {
    if (_shadowPath == shadowPath) return;
    CGPathRelease(_shadowPath);
    _shadowPath = CGPathRetain(shadowPath);
}
- (NSArray<CALayer *> *)sublayers { return [_sublayersMutable copy]; }
- (void)addSublayer:(CALayer *)layer {
    if (layer) [_sublayersMutable addObject:layer];
}
- (void)removeAllAnimations {}
@end

@implementation CATransaction
+ (void)begin {}
+ (void)commit {}
+ (void)setDisableActions:(__unused BOOL)flag {}
@end

@implementation UIColor {
    CGFloat _r, _g, _b, _a;
    CGColorRef _cgColor;
}
- (instancetype)initWithR:(CGFloat)r g:(CGFloat)g b:(CGFloat)b a:(CGFloat)a {
    if ((self = [super init])) {
        _r = r; _g = g; _b = b; _a = a;
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGFloat comps[4] = { r, g, b, a };
        _cgColor = CGColorCreate(cs, comps);
        CGColorSpaceRelease(cs);
    }
    return self;
}
- (void)dealloc {
    CGColorRelease(_cgColor);
}
- (CGColorRef)CGColor { return _cgColor; }
+ (instancetype)blackColor { return [[self alloc] initWithR:0 g:0 b:0 a:1]; }
+ (instancetype)whiteColor { return [[self alloc] initWithR:1 g:1 b:1 a:1]; }
+ (instancetype)clearColor { return [[self alloc] initWithR:0 g:0 b:0 a:0]; }
+ (instancetype)colorWithRed:(CGFloat)red green:(CGFloat)green blue:(CGFloat)blue alpha:(CGFloat)alpha {
    return [[self alloc] initWithR:red g:green b:blue a:alpha];
}
+ (instancetype)colorWithWhite:(CGFloat)white alpha:(CGFloat)alpha {
    return [[self alloc] initWithR:white g:white b:white a:alpha];
}
- (BOOL)getRed:(CGFloat *)red green:(CGFloat *)green blue:(CGFloat *)blue alpha:(CGFloat *)alpha {
    if (red) *red = _r;
    if (green) *green = _g;
    if (blue) *blue = _b;
    if (alpha) *alpha = _a;
    return YES;
}
@end

@implementation UIBezierPath {
    CGPathRef _cgPath;
}
+ (instancetype)bezierPathWithRoundedRect:(CGRect)rect cornerRadius:(CGFloat)cornerRadius {
    UIBezierPath *p = [[self alloc] init];
    CGFloat maxR = MIN(rect.size.width, rect.size.height) * 0.5;
    CGFloat r = MAX(0.0, MIN(cornerRadius, maxR));
    p->_cgPath = CGPathCreateWithRoundedRect(rect, r, r, NULL);
    return p;
}
- (void)dealloc {
    CGPathRelease(_cgPath);
}
- (CGPathRef)CGPath { return _cgPath; }
@end

@implementation UIImage {
    CGImageRef _cgImage;
}
+ (instancetype)imageWithCGImage:(CGImageRef)cgImage {
    return [[self alloc] initWithCGImage:cgImage];
}
- (instancetype)initWithCGImage:(CGImageRef)cgImage {
    if ((self = [super init])) {
        _cgImage = CGImageRetain(cgImage);
        _size = cgImage ? CGSizeMake(CGImageGetWidth(cgImage), CGImageGetHeight(cgImage)) : CGSizeZero;
    }
    return self;
}
- (void)dealloc {
    CGImageRelease(_cgImage);
}
- (CGImageRef)CGImage { return _cgImage; }
@end

@implementation UIVisualEffect
- (id)copyWithZone:(__unused NSZone *)zone { return self; }
@end

@implementation UIBlurEffect
+ (instancetype)effectWithStyle:(__unused UIBlurEffectStyle)style { return [[self alloc] init]; }
@end

@implementation UIGlassEffect
+ (instancetype)effectWithStyle:(__unused NSInteger)style { return [[self alloc] init]; }
@end

@implementation UIResponder
- (UIResponder *)nextResponder { return nil; }
@end

typedef struct {
    double start;
    double duration;
} MockKeyframeEntry;

static void resizeAxis(CGFloat oldParentLen, CGFloat delta,
                       CGFloat *origin, CGFloat *len,
                       BOOL flexMin, BOOL flexLen, BOOL flexMax) {
    if (!flexMin && !flexLen && !flexMax) return;
    CGFloat minMargin = *origin;
    CGFloat curLen = *len;
    CGFloat maxMargin = oldParentLen - (minMargin + curLen);
    CGFloat totalFlex = (flexMin ? minMargin : 0.0) +
                        (flexLen ? curLen : 0.0) +
                        (flexMax ? maxMargin : 0.0);
    if (totalFlex > 1e-6) {
        if (flexMin) *origin += delta * (minMargin / totalFlex);
        if (flexLen) *len += delta * (curLen / totalFlex);
    } else {
        int n = (flexMin ? 1 : 0) + (flexLen ? 1 : 0) + (flexMax ? 1 : 0);
        if (n > 0) {
            CGFloat share = delta / (CGFloat)n;
            if (flexMin) *origin += share;
            if (flexLen) *len += share;
        }
    }
}

static void resizeSubviews(UIView *parent, CGSize oldSize, CGSize newSize) {
    if (!parent.autoresizesSubviews) return;
    if (fabs(oldSize.width - newSize.width) < 1e-6 && fabs(oldSize.height - newSize.height) < 1e-6) return;
    CGFloat dw = newSize.width - oldSize.width;
    CGFloat dh = newSize.height - oldSize.height;
    for (UIView *sub in parent.subviews) {
        UIViewAutoresizing mask = sub.autoresizingMask;
        if (mask == UIViewAutoresizingNone) continue;
        CGRect f = sub.frame;
        resizeAxis(oldSize.width, dw, &f.origin.x, &f.size.width,
                   (mask & UIViewAutoresizingFlexibleLeftMargin) != 0,
                   (mask & UIViewAutoresizingFlexibleWidth) != 0,
                   (mask & UIViewAutoresizingFlexibleRightMargin) != 0);
        resizeAxis(oldSize.height, dh, &f.origin.y, &f.size.height,
                   (mask & UIViewAutoresizingFlexibleTopMargin) != 0,
                   (mask & UIViewAutoresizingFlexibleHeight) != 0,
                   (mask & UIViewAutoresizingFlexibleBottomMargin) != 0);
        sub.frame = f;
    }
}

@implementation UIView {
    NSMutableArray<UIView *> *_subviewsMutable;
    __weak UIView *_superviewWeak;
    CALayer *_layer;
    UIColor *_backgroundColor;
}
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super init])) {
        _subviewsMutable = [NSMutableArray array];
        _layer = [[CALayer alloc] init];
        _layer.owningView = self;
        _layer.frame = frame;
        _transform = CGAffineTransformIdentity;
        _alpha = 1.0;
        _autoresizesSubviews = YES;
        _userInteractionEnabled = YES;
    }
    return self;
}
- (CALayer *)layer { return _layer; }
- (UIView *)superview { return _superviewWeak; }
- (NSArray<UIView *> *)subviews { return [_subviewsMutable copy]; }
- (UIWindow *)window {
    if ([self isKindOfClass:UIWindow.class]) return (UIWindow *)self;
    return _superviewWeak.window;
}
- (CGRect)frame { return _layer.frame; }
- (void)setFrame:(CGRect)frame { _layer.frame = frame; }
- (CGRect)bounds { return _layer.bounds; }
- (void)setBounds:(CGRect)bounds { _layer.bounds = bounds; }
- (CGPoint)center { return _layer.position; }
- (void)setCenter:(CGPoint)center { _layer.position = center; }
- (BOOL)isDescendantOfView:(UIView *)view {
    for (UIView *v = self; v; v = v.superview) {
        if (v == view) return YES;
    }
    return NO;
}
- (UIColor *)backgroundColor { return _backgroundColor; }
- (void)setBackgroundColor:(UIColor *)backgroundColor {
    _backgroundColor = backgroundColor;
    _layer.backgroundColor = backgroundColor.CGColor;
}
- (void)addSubview:(UIView *)view {
    if (!view) return;
    [view removeFromSuperview];
    view->_superviewWeak = self;
    [_subviewsMutable addObject:view];
}
- (void)insertSubview:(UIView *)view belowSubview:(UIView *)siblingSubview {
    if (!view) return;
    [view removeFromSuperview];
    view->_superviewWeak = self;
    NSUInteger idx = [_subviewsMutable indexOfObject:siblingSubview];
    if (idx == NSNotFound) {
        [_subviewsMutable addObject:view];
    } else {
        [_subviewsMutable insertObject:view atIndex:idx];
    }
}
- (void)insertSubview:(UIView *)view atIndex:(NSInteger)index {
    if (!view) return;
    [view removeFromSuperview];
    view->_superviewWeak = self;
    NSUInteger clamped = (index < 0) ? 0 : MIN((NSUInteger)index, _subviewsMutable.count);
    [_subviewsMutable insertObject:view atIndex:clamped];
}
- (void)removeFromSuperview {
    UIView *sup = _superviewWeak;
    if (sup) {
        [sup->_subviewsMutable removeObject:self];
        _superviewWeak = nil;
    }
}
- (CGPoint)originInWindow {
    CGPoint p = CGPointZero;
    UIView *v = self;
    while (v) {
        p.x += v.frame.origin.x - v.bounds.origin.x;
        p.y += v.frame.origin.y - v.bounds.origin.y;
        v = v.superview;
    }
    return p;
}
- (CGRect)convertRect:(CGRect)rect fromView:(UIView *)view {
    if (!view) return rect;
    CGPoint selfWin = [self originInWindow];
    CGPoint otherWin = [view originInWindow];
    return CGRectOffset(rect, otherWin.x - selfWin.x, otherWin.y - selfWin.y);
}
- (void)setNeedsLayout {}
- (void)layoutIfNeeded { _layoutCount++; }
- (UIView *)snapshotViewAfterScreenUpdates:(__unused BOOL)afterUpdates {
    return [[UIView alloc] initWithFrame:self.bounds];
}
- (UIView *)resizableSnapshotViewFromRect:(CGRect)rect afterScreenUpdates:(__unused BOOL)afterUpdates withCapInsets:(__unused UIEdgeInsets)capInsets {
    UIView *snap = [[UIView alloc] initWithFrame:CGRectMake(0, 0, rect.size.width, rect.size.height)];
    return snap;
}
+ (void)animateKeyframesWithDuration:(__unused NSTimeInterval)duration delay:(__unused NSTimeInterval)delay options:(__unused UIViewKeyframeAnimationOptions)options animations:(void (^)(void))animations completion:(void (^)(BOOL))completion {
    if (animations) animations();
    if (completion) completion(YES);
}
+ (void)addKeyframeWithRelativeStartTime:(double)frameStartTime relativeDuration:(double)frameDuration animations:(void (^)(void))animations {
    if (gRecordedKeyframes) {
        MockKeyframeEntry entry = { frameStartTime, frameDuration };
        [gRecordedKeyframes addObject:[NSValue valueWithBytes:&entry objCType:@encode(MockKeyframeEntry)]];
    }
    if (animations) animations();
}
+ (void)performWithoutAnimation:(void (^)(void))actionsWithoutAnimation {
    if (actionsWithoutAnimation) actionsWithoutAnimation();
}
@end

@implementation UIWindow
@end

@implementation UIImageView
- (instancetype)initWithImage:(UIImage *)image {
    if ((self = [super initWithFrame:CGRectZero])) {
        _image = image;
    }
    return self;
}
@end

@implementation UIVisualEffectView
- (instancetype)initWithEffect:(UIVisualEffect *)effect {
    if ((self = [super initWithFrame:CGRectZero])) {
        _effect = effect;
        _contentView = [[UIView alloc] initWithFrame:CGRectZero];
        [self addSubview:_contentView];
    }
    return self;
}
- (void)setFrame:(CGRect)frame {
    [super setFrame:frame];
    _contentView.frame = CGRectMake(0, 0, frame.size.width, frame.size.height);
}
- (void)setBounds:(CGRect)bounds {
    [super setBounds:bounds];
    _contentView.frame = CGRectMake(0, 0, bounds.size.width, bounds.size.height);
}
@end

@implementation UISlider @end
@implementation UISwitch @end
@implementation UITabBar @end
@implementation UIPresentationController @end
@implementation UIViewController @end

@implementation UIScreen
+ (UIScreen *)mainScreen {
    static UIScreen *s = nil;
    if (!s) s = [[UIScreen alloc] init];
    return s;
}
- (id)valueForKey:(NSString *)key {
    if ([key isEqualToString:@"_displayCornerRadius"]) return @(54.0);
    return nil;
}
@end

@implementation UICubicTimingParameters
- (instancetype)initWithAnimationCurve:(UIViewAnimationCurve)curve {
    if ((self = [super init])) {
        _animationCurve = curve;
    }
    return self;
}
@end

@implementation UISpringTimingParameters
- (instancetype)initWithMass:(CGFloat)mass stiffness:(CGFloat)stiffness damping:(CGFloat)damping initialVelocity:(CGVector)velocity {
    if ((self = [super init])) {
        _mass = mass;
        _stiffness = stiffness;
        _damping = damping;
        _initialVelocity = velocity;
    }
    return self;
}
@end

@interface UIViewPropertyAnimator ()
@property (nonatomic) NSUInteger finishCount;
@property (nonatomic) UIViewAnimatingPosition lastFinishPosition;
@property (nonatomic) NSUInteger stopCount;
@property (nonatomic) NSTimeInterval mockStartDelay;
@property (nonatomic) BOOL mockDidStartAfterDelay;
@property (nonatomic, copy) NSArray<UIView *> *centerMutatedViews;
- (void)mockSimulateFinishAtPosition:(UIViewAnimatingPosition)pos;
@end

@implementation UIViewPropertyAnimator {
    NSMutableArray<void (^)(void)> *_animations;
    NSMutableArray<void (^)(UIViewAnimatingPosition)> *_completions;
    UIViewAnimatingState _state;
    BOOL _running;
    NSUInteger _delayGen;
}
- (instancetype)initWithDuration:(NSTimeInterval)duration timingParameters:(id<UITimingCurveProvider>)parameters {
    if ((self = [super init])) {
        _timingParameters = parameters;
        _animations = [NSMutableArray array];
        _completions = [NSMutableArray array];
        _state = UIViewAnimatingStateInactive;
        if ([parameters isKindOfClass:UISpringTimingParameters.class] && duration <= 0.0) {
            _duration = 0.85;
        } else {
            _duration = duration;
        }
        if (gCreatedAnimators && ![self isKindOfClass:SGRMorphAnimator.class]) {
            [gCreatedAnimators addObject:self];
        }
    }
    return self;
}
- (instancetype)initWithDuration:(NSTimeInterval)duration curve:(UIViewAnimationCurve)curve animations:(void (^)(void))animations {
    self = [self initWithDuration:duration timingParameters:[[UICubicTimingParameters alloc] initWithAnimationCurve:curve]];
    if (self && animations) {
        [_animations addObject:[animations copy]];
    }
    return self;
}
- (UIViewAnimatingState)state { return _state; }
- (BOOL)isRunning { return _running; }
- (void)addAnimations:(void (^)(void))animation {
    if (animation) [_animations addObject:[animation copy]];
}
- (void)addCompletion:(void (^)(UIViewAnimatingPosition))completion {
    if (completion) [_completions addObject:[completion copy]];
}
- (void)startAnimation {
    _state = UIViewAnimatingStateActive;
    _running = YES;
    NSArray *anims = [_animations copy];
    [_animations removeAllObjects];
    NSMutableArray<UIView *> *prev = gCenterMutatedViews;
    NSMutableArray<UIView *> *local = [NSMutableArray array];
    gCenterMutatedViews = local;
    for (void (^b)(void) in anims) b();
    gCenterMutatedViews = prev;
    if (prev) {
        for (UIView *v in local) {
            if (![prev containsObject:v]) [prev addObject:v];
        }
    }
    _centerMutatedViews = [local copy];
}
- (void)startAnimationAfterDelay:(NSTimeInterval)delay {
    _mockStartDelay = delay;
    _mockDidStartAfterDelay = YES;
    if (delay <= 0.0) {
        [self startAnimation];
        return;
    }
    _state = UIViewAnimatingStateActive;
    _running = YES;
    NSUInteger gen = ++_delayGen;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(self) s = weakSelf;
        if (!s || s->_delayGen != gen || !s->_running || s->_state != UIViewAnimatingStateActive) return;
        [s startAnimation];
    });
}
- (void)pauseAnimation {
    if (_state == UIViewAnimatingStateInactive) {
        NSArray *anims = [_animations copy];
        [_animations removeAllObjects];
        for (void (^b)(void) in anims) b();
    }
    _state = UIViewAnimatingStateActive;
    _running = NO;
}
- (void)continueAnimationWithTimingParameters:(__unused id<UITimingCurveProvider>)parameters durationFactor:(__unused CGFloat)durationFactor {
    _state = UIViewAnimatingStateActive;
    _running = YES;
}
- (void)stopAnimation:(BOOL)withoutFinishing {
    _delayGen++;
    _stopCount++;
    _running = NO;
    _state = withoutFinishing ? UIViewAnimatingStateInactive : UIViewAnimatingStateStopped;
}
- (void)finishAnimationAtPosition:(UIViewAnimatingPosition)finalPosition {
    _finishCount++;
    _lastFinishPosition = finalPosition;
    _running = NO;
    _state = UIViewAnimatingStateInactive;
    NSArray *comps = [_completions copy];
    [_completions removeAllObjects];
    for (void (^c)(UIViewAnimatingPosition) in comps) c(finalPosition);
}
- (void)mockSimulateFinishAtPosition:(UIViewAnimatingPosition)pos {
    _running = NO;
    _state = UIViewAnimatingStateInactive;
    NSArray *comps = [_completions copy];
    [_completions removeAllObjects];
    for (void (^c)(UIViewAnimatingPosition) in comps) c(pos);
}
@end

#pragma mark - Mock Transition Context & Vitrine Environment Stubs

@interface MockTransitionContext : NSObject <UIViewControllerContextTransitioning>
@property (nonatomic, strong) UIView *containerView;
@property (nonatomic) NSUInteger completeCount;
@property (nonatomic) NSUInteger finishInteractiveCount;
@property (nonatomic) BOOL lastCompleteResult;
@end

@implementation MockTransitionContext
- (void)completeTransition:(BOOL)didComplete {
    _completeCount++;
    _lastCompleteResult = didComplete;
}
- (void)updateInteractiveTransition:(__unused CGFloat)percentComplete {}
- (void)finishInteractiveTransition {
    _finishInteractiveCount++;
}
- (void)cancelInteractiveTransition {}
@end

static UIColor *gMockFieldColor = nil;

@implementation SGRArtworkField
- (UIColor *)fieldColor { return gMockFieldColor; }
- (BOOL)isArtworkRead { return gMockFieldColor != nil; }
- (void)setProvisionalColor:(__unused UIColor *)color {}
- (void)setArtwork:(__unused UIImage *)image identity:(__unused NSString *)identity animated:(__unused BOOL)animated {}
- (void)holdPage:(__unused UIView *)page {}
- (void)holdPage:(__unused UIView *)page list:(__unused UIScrollView *)list {}
- (void)attachHeldList:(__unused UIScrollView *)list {}
- (void)drawSkeletonFor:(__unused NSString *)key draw:(__unused void (^)(SGRSkeleton *skeleton))draw {}
- (void)showPage {}
- (void)copyVisualStateFrom:(__unused SGRArtworkField *)source {}
@end

const CGFloat SGRRadiusArtwork = 12.0;
const CGFloat SGRRadiusCover = 8.0;

static CGRect gMockCardRect;
static CGFloat gMockCardRadius = 24.0;
static CGRect gMockArtworkRect;
static CGFloat gMockBarArtworkCornerRadius = -1.0; // < 0 means circle (width * 0.5)
static CGRect gMockPlayerCoverRect;
static CGFloat gMockPlayerCoverRadius = 12.0;
static CGFloat gMockCoverScale = 1.0;
static BOOL gMockMotionShowing = NO;
static BOOL gMockSkinShowing = NO;
static BOOL gMockLyricsOpen = NO;
static CGRect gMockLyricsThumbRect;
static BOOL gMockLyricsThumbShown = YES;
static BOOL gMockLyricsThumbHidden = NO;
static BOOL gMockCompact = NO;
static CGFloat gMockStripHeight = 0.0;
static CGRect gMockStripRect;
static SGRArtworkField *gMockPlayerField = nil;
static UIImage *gMockArtworkImage = nil;
static BOOL gMockPlayerCoverHidden = NO;
static __weak UIView *gMockStripView = nil;
static CGFloat gLastCoverProbeOverlayOriginY = NAN;

static void resetMockEnvironment(BOOL compact, BOOL hasJamStrip) {
    gMockCompact = compact;
    gMockCoverScale = 1.0;
    gMockBarArtworkCornerRadius = -1.0;
    gMockPlayerCoverRadius = SGRRadiusArtwork;
    gMockMotionShowing = NO;
    gMockSkinShowing = NO;
    gMockLyricsOpen = NO;
    gMockLyricsThumbRect = CGRectNull;
    gMockLyricsThumbShown = YES;
    gMockLyricsThumbHidden = NO;
    gMockPlayerCoverHidden = NO;
    gMockStripView = nil;
    gLastCoverProbeOverlayOriginY = NAN;

    if (compact) {
        gMockCardRect = CGRectMake(82, 838, 264, 48);
        gMockCardRadius = 24.0;
        gMockArtworkRect = CGRectMake(92, 845, 34, 34);
    } else {
        gMockCardRect = CGRectMake(20, 776, 388, 52);
        gMockCardRadius = 24.0;
        gMockArtworkRect = CGRectMake(28, 782, 40, 40);
    }

    gMockPlayerCoverRect = SGRMorphFallbackPlayerCoverRect(CGRectMake(0, 0, 428, 926), 59.0, 1.0);
    if (hasJamStrip) {
        gMockStripHeight = 44.0;
        gMockStripRect = CGRectMake(20, gMockCardRect.origin.y - 44.0, gMockCardRect.size.width, 44.0);
    } else {
        gMockStripHeight = 0.0;
        gMockStripRect = CGRectNull;
    }

    if (!gMockPlayerField) gMockPlayerField = [[SGRArtworkField alloc] initWithFrame:CGRectZero];
    gMockFieldColor = [UIColor colorWithRed:0.12 green:0.16 blue:0.22 alpha:1.0];

    if (!gMockArtworkImage) {
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGContextRef ctx = CGBitmapContextCreate(NULL, 4, 4, 8, 16, cs, kCGImageAlphaPremultipliedLast);
        CGContextSetRGBFillColor(ctx, 0.4, 0.6, 0.8, 1.0);
        CGContextFillRect(ctx, CGRectMake(0, 0, 4, 4));
        CGImageRef img = CGBitmapContextCreateImage(ctx);
        gMockArtworkImage = [UIImage imageWithCGImage:img];
        CGImageRelease(img);
        CGContextRelease(ctx);
        CGColorSpaceRelease(cs);
    }
}

UIVisualEffect *SGGlassEffect(void) { return [UIGlassEffect effectWithStyle:0]; }
void SGShapeGlass(UIView *glass, CGFloat radius, __unused BOOL capsule) {
    glass.layer.cornerRadius = radius;
    glass.layer.cornerCurve = kCACornerCurveContinuous;
}
CGRect SGRNowPlayingCardFrameIn(__unused UIView *host, CGFloat *radius) {
    if (radius) *radius = gMockCardRadius;
    return gMockCardRect;
}
CGRect SGRNowPlayingArtworkFrameIn(__unused UIView *host) {
    return gMockArtworkRect;
}
CGFloat SGRNowPlayingArtworkCornerRadius(CGFloat width) {
    return gMockBarArtworkCornerRadius >= 0.0 ? gMockBarArtworkCornerRadius : (width * 0.5);
}
UIImage *SGRNowPlayingArtwork(__unused NSString **trackURI, __unused NSString **identity) {
    return gMockArtworkImage;
}
CGFloat SGRNowPlayingStripHeight(void) {
    return gMockStripHeight;
}
CGRect SGRNowPlayingStripFrameIn(UIView *host) {
    if (gMockStripHeight <= 0.0 || !host) return CGRectNull;
    if (gMockStripView) {
        if (![gMockStripView isDescendantOfView:host]) return CGRectNull;
        return [host convertRect:gMockStripView.bounds fromView:gMockStripView];
    }
    return gMockStripRect;
}
CGRect SGRPlayerCoverFrameIn(UIView *host) {
    gLastCoverProbeOverlayOriginY = host ? host.frame.origin.y : NAN;
    return gMockPlayerCoverRect;
}
void SGRPlayerSetCoverHidden(BOOL hidden) {
    gMockPlayerCoverHidden = hidden;
}
CGFloat SGRPlayerCoverScale(void) {
    return gMockCoverScale;
}
CGFloat SGRPlayerCoverCornerRadius(void) {
    return gMockPlayerCoverRadius;
}
CGFloat SGRPlayerCoverRadius(void) {
    return gMockPlayerCoverRadius;
}
void SGRPlayerCoverShadowValues(BOOL paused, CGFloat *opacity, CGFloat *radius, CGFloat *drop) {
    if (opacity) *opacity = paused ? 0.12 : 0.48;
    if (radius) *radius = paused ? 8.0 : 30.0;
    if (drop) *drop = paused ? 4.0 : 13.0;
}
BOOL SGRPlayerMotionShowing(void) {
    return gMockMotionShowing;
}
BOOL SGRPlayerSkinShowing(void) {
    return gMockSkinShowing;
}
BOOL SGRPlayerLyricsOpen(void) {
    return gMockLyricsOpen;
}
CGRect SGRPlayerLyricsThumbFrameIn(__unused UIView *host) {
    return gMockLyricsThumbRect;
}
void SGRPlayerSetLyricsThumbHidden(BOOL hidden) {
    gMockLyricsThumbHidden = hidden;
}
BOOL SGRPlayerLyricsThumbShown(void) {
    return gMockLyricsThumbShown;
}
SGRArtworkField *SGRPlayerField(void) {
    return gMockPlayerField;
}
BOOL SGRTabBarMinimized(void) {
    return gMockCompact;
}

#pragma mark - Test Helpers & Assertions

static int gFailures = 0;

#define CHECK(cond, fmt, ...) do { \
    if (!(cond)) { \
        fprintf(stderr, "FAIL [%s:%d]: " fmt "\n", __func__, __LINE__, ##__VA_ARGS__); \
        gFailures++; \
    } \
} while (0)

#define CHECK_NEAR(actual, expected, tol, fmt, ...) do { \
    CGFloat _a = (actual); \
    CGFloat _e = (expected); \
    if (!isfinite(_a) || fabs(_a - _e) > (tol)) { \
        fprintf(stderr, "FAIL [%s:%d]: " fmt " (actual=%.6f expected=%.6f tol=%.6f)\n", \
                __func__, __LINE__, ##__VA_ARGS__, (double)_a, (double)_e, (double)(tol)); \
        gFailures++; \
    } \
} while (0)

static void spinRunLoop(NSTimeInterval seconds) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([until timeIntervalSinceNow] > 0) {
        [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
}

static void spinUntil(NSTimeInterval maxSeconds, BOOL (^done)(void)) {
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:maxSeconds];
    while (!done() && [until timeIntervalSinceNow] > 0) {
        [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
}

static UIVisualEffectView *findGlassViewInStage(SGRMorphStage *stage) {
    for (UIView *sub in stage.sheetView.subviews) {
        if ([sub isKindOfClass:UIVisualEffectView.class]) return (UIVisualEffectView *)sub;
    }
    return nil;
}

static NSArray<UIViewPropertyAnimator *> *springAnimatorsIn(NSArray<UIViewPropertyAnimator *> *all) {
    NSMutableArray *res = [NSMutableArray array];
    for (UIViewPropertyAnimator *a in all) {
        if ([a.timingParameters isKindOfClass:UISpringTimingParameters.class]) [res addObject:a];
    }
    return res;
}

static NSArray<UIViewPropertyAnimator *> *linearAnimatorsIn(NSArray<UIViewPropertyAnimator *> *all) {
    NSMutableArray *res = [NSMutableArray array];
    for (UIViewPropertyAnimator *a in all) {
        if ([a.timingParameters isKindOfClass:UICubicTimingParameters.class] &&
            ((UICubicTimingParameters *)a.timingParameters).animationCurve == UIViewAnimationCurveLinear) {
            [res addObject:a];
        }
    }
    return res;
}

static void test_tap_open_single_spring_and_cutoff(void) {
    resetMockEnvironment(NO, NO);
    gCreatedAnimators = [NSMutableArray array];
    gRecordedKeyframes = [NSMutableArray array];

    UIWindow *container = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 428, 926)];
    container.safeAreaInsets = UIEdgeInsetsZero;
    UIView *overlay = [[UIView alloc] initWithFrame:container.bounds];
    overlay.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    UIColor *origBg = [UIColor colorWithRed:0.1 green:0.1 blue:0.1 alpha:1.0];
    overlay.backgroundColor = origBg;
    [container addSubview:overlay];
    UIView *barSnapshot = [[UIView alloc] initWithFrame:gMockCardRect];
    MockTransitionContext *ctx = [[MockTransitionContext alloc] init];
    ctx.containerView = container;

    UIViewPropertyAnimator *origAnimator = [[UIViewPropertyAnimator alloc] initWithDuration:0.3 curve:UIViewAnimationCurveEaseInOut animations:nil];
    [origAnimator startAnimation];
    [origAnimator stopAnimation:NO];

    SGRMorphStage *stage = [[SGRMorphStage alloc] initWithContainer:container overlay:overlay barSnapshot:barSnapshot barSource:nil presenting:YES];
    CHECK(stage != nil, "stage created");
    CHECK(stage.sheetView.superview == stage.sheetPositionHost, "sheetView hosted inside sheetPositionHost");
    CHECK(stage.sheetView.autoresizesSubviews == YES, "sheetView autoresizesSubviews remains YES");
    CHECK(overlay.superview == stage.sheetView, "overlay reparented into sheetView");
    CHECK(overlay.layer.backgroundColor == NULL, "overlay bg color lifted");
    CHECK(CATransform3DIsIdentity(overlay.layer.sublayerTransform), "overlay remains 1.0x unscaled");
    CHECK(gMockPlayerCoverHidden == YES, "player cover hidden during morph");
    CHECK(stage.scrimView.overrideUserInterfaceStyle == UIUserInterfaceStyleDark, "scrim dark style");
    CHECK(stage.sheetView.overrideUserInterfaceStyle == UIUserInterfaceStyleDark, "sheet dark style");

    // Verify _coverShadowView placement and shadow properties.
    CHECK(stage.coverShadowView != nil && stage.coverShadowView.superview == stage.sheetView, "coverShadowView hosted in sheetView");
    NSUInteger shadowIdx = [stage.sheetView.subviews indexOfObject:stage.coverShadowView];
    NSUInteger coverIdx = [stage.sheetView.subviews indexOfObject:stage.coverView];
    CHECK(shadowIdx != NSNotFound && coverIdx != NSNotFound && shadowIdx + 1 == coverIdx,
          "coverShadowView sits directly below coverView");
    CHECK(stage.coverShadowView.clipsToBounds == NO, "coverShadowView clipsToBounds == NO");
    CHECK_NEAR(stage.coverShadowView.layer.shadowOpacity, 0.48, 1e-5, "coverShadowView shadowOpacity == 0.48");
    CHECK_NEAR(stage.coverShadowView.layer.shadowRadius, 30.0, 1e-5, "coverShadowView shadowRadius == 30");
    CHECK_NEAR(stage.coverShadowView.layer.shadowOffset.width, 0.0, 1e-5, "coverShadowView shadowOffset.x == 0");
    CHECK_NEAR(stage.coverShadowView.layer.shadowOffset.height, 13.0, 1e-5, "coverShadowView shadowOffset.y == 13");
    CHECK(stage.coverShadowView.layer.shadowPath != NULL, "coverShadowView shadowPath set");

    UIVisualEffectView *glass = findGlassViewInStage(stage);
    CHECK(glass != nil && glass.effect != nil, "glassView starts with SGGlassEffect");
    CHECK(glass.overrideUserInterfaceStyle == UIUserInterfaceStyleDark, "glass dark style");

    gCreatedAnimators = [NSMutableArray array];
    SGRMorphAnimator *morph = [[SGRMorphAnimator alloc] initWithStage:stage presenting:YES originalAnimator:origAnimator transitionContext:ctx];
    CHECK(morph.state == UIViewAnimatingStateInactive, "initial state Inactive");

    [morph startAnimation];
    CHECK(morph.state == UIViewAnimatingStateActive && morph.isRunning, "active + running after startAnimation");
    NSArray<UIViewPropertyAnimator *> *springs = springAnimatorsIn(gCreatedAnimators);
    NSArray<UIViewPropertyAnimator *> *linears = linearAnimatorsIn(gCreatedAnimators);
    CHECK(springs.count == 1, "tap open launches exactly 1 spring animator (got %lu)", (unsigned long)springs.count);
    CHECK(linears.count == 5, "tap open launches 5 upfront linear fade animators (got %lu)", (unsigned long)linears.count);
    UIViewPropertyAnimator *openAnim = springs.firstObject;
    CHECK([openAnim.timingParameters isKindOfClass:UISpringTimingParameters.class], "open timing is spring");
    UISpringTimingParameters *tp = (UISpringTimingParameters *)openAnim.timingParameters;
    SGRMorphSpringParams expected = SGRMorphOpenSpring();
    CHECK_NEAR(tp.stiffness, expected.stiffness, 0.1, "open stiffness matches 0.32/0.88");
    CHECK_NEAR(tp.damping, expected.damping, 0.1, "open damping matches 0.32/0.88");
    CHECK_NEAR(glass.alpha, 1.0, 1e-6, "glass alpha never faded");
    CHECK(CGRectEqualToRect(glass.frame, container.bounds), "glassView resizes to containerBounds on open (got %.0fx%.0f)",
          (double)glass.frame.size.width, (double)glass.frame.size.height);
    CHECK(CGRectEqualToRect(stage.backdropFillView.frame, container.bounds), "backdropFillView resizes to containerBounds on open (got %.0fx%.0f)",
          (double)stage.backdropFillView.frame.size.width, (double)stage.backdropFillView.frame.size.height);
    CHECK_NEAR(glass.layer.cornerRadius, stage.endpoints.screenRadius, 1e-6, "glass cornerRadius synced on open");
    UIView *rimView = glass.contentView.subviews.firstObject;
    CHECK(rimView != nil && CGRectEqualToRect(rimView.frame, container.bounds), "rimView resizes to containerBounds on open");
    CHECK_NEAR(rimView.layer.cornerRadius, stage.endpoints.screenRadius, 1e-6, "rimView cornerRadius synced on open");
    CHECK_NEAR(stage.coverShadowView.center.x, stage.coverView.center.x, 1e-4, "coverShadowView center.x synced");
    CHECK_NEAR(stage.coverShadowView.center.y, stage.coverView.center.y, 1e-4, "coverShadowView center.y synced");
    CHECK_NEAR(stage.coverShadowView.transform.a, 1.0, 1e-4, "coverShadowView scaleX == 1 at open end");
    CHECK_NEAR(stage.coverShadowView.transform.d, 1.0, 1e-4, "coverShadowView scaleY == 1 at open end");

    // Wait past backdrop unveil (~0.25s) but BEFORE 0.36s visual settle cutoff:
    // glass is disabled once opaque backdrop reaches 1.0, overlay is at full alpha=1.0,
    // backdrop veil has faded to 0.0, and sheet rounded clipping is cleared before settle.
    spinRunLoop(0.26);
    CHECK(glass.effect == nil, "glass disabled once opaque backdrop covers it");
    CHECK_NEAR(glass.alpha, 1.0, 1e-6, "glass alpha still 1.0");
    CHECK_NEAR(overlay.alpha, 1.0, 1e-6, "overlayView at full alpha=1.0 before 0.36s visual settle");
    CHECK_NEAR(stage.backdropFillView.alpha, 1.0, 1e-6, "backdropFillView reaches alpha 1.0 below overlay");
    CHECK(stage.sheetView.clipsToBounds == NO, "sheet rounded clipping cleared at p=0.94");
    CHECK(glass.superview == nil, "glassView removed once sheet clipping cleared");
    CHECK_NEAR(stage.coverShadowView.alpha, 1.0, 1e-6, "coverShadowView reaches alpha 1.0");

    spinUntil(1.0, ^BOOL { return morph.finalized; });
    CHECK(morph.finalized == YES, "finalized by cutoff at 0.36s");
    CHECK(stage.tornDown == YES, "stage torn down at cutoff");
    CHECK(overlay.superview == container, "overlay restored to container");
    CHECK(overlay.layer.backgroundColor == origBg.CGColor, "overlay bg restored");
    CHECK(overlay.autoresizingMask == (UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight), "overlay autoresizingMask restored");
    CHECK(gMockPlayerCoverHidden == NO, "player cover restored");
    CHECK(origAnimator.finishCount == 1, "origAnimator finished once (got %lu)", (unsigned long)origAnimator.finishCount);
    CHECK(origAnimator.lastFinishPosition == UIViewAnimatingPositionEnd, "origAnimator finished at End");
    CHECK(ctx.completeCount == 0, "does not double-complete transitionContext when origAnimator handles it");

    // Fire underlying completion after cutoff — must NOT double-complete!
    [openAnim mockSimulateFinishAtPosition:UIViewAnimatingPositionEnd];
    CHECK(origAnimator.finishCount == 1, "completion after cutoff does not double-complete");

    gCreatedAnimators = nil;
    gRecordedKeyframes = nil;
}

static void test_tap_close_dual_spring_gate(void) {
    resetMockEnvironment(NO, NO);
    gCreatedAnimators = [NSMutableArray array];
    gRecordedKeyframes = [NSMutableArray array];

    UIWindow *container = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 428, 926)];
    UIView *overlay = [[UIView alloc] initWithFrame:container.bounds];
    [container addSubview:overlay];
    UIView *barSnapshot = [[UIView alloc] initWithFrame:gMockCardRect];
    MockTransitionContext *ctx = [[MockTransitionContext alloc] init];
    ctx.containerView = container;

    UIViewPropertyAnimator *origAnimator = [[UIViewPropertyAnimator alloc] initWithDuration:0.3 curve:UIViewAnimationCurveEaseInOut animations:nil];
    [origAnimator startAnimation];
    [origAnimator stopAnimation:NO];

    SGRMorphStage *stage = [[SGRMorphStage alloc] initWithContainer:container overlay:overlay barSnapshot:barSnapshot barSource:nil presenting:NO];
    // Simulate tab bar switching to compact while player was open (ADR 0004 retarget check).
    gMockCompact = YES;
    gMockCardRect = CGRectMake(82, 838, 264, 48);
    gMockArtworkRect = CGRectMake(92, 845, 34, 34);

    gCreatedAnimators = [NSMutableArray array];
    gCenterMutatedViews = [NSMutableArray array];
    SGRMorphAnimator *morph = [[SGRMorphAnimator alloc] initWithStage:stage presenting:NO originalAnimator:origAnimator transitionContext:ctx];
    [morph startAnimation];
    NSArray<UIView *> *mutated = [gCenterMutatedViews copy];
    gCenterMutatedViews = nil;

    NSArray<UIViewPropertyAnimator *> *springs = springAnimatorsIn(gCreatedAnimators);
    NSArray<UIViewPropertyAnimator *> *linears = linearAnimatorsIn(gCreatedAnimators);
    CHECK(stage.endpoints.compact == YES, "retargetFromLiveBar updated compact flag");
    CHECK(CGRectEqualToRect(stage.endpoints.cardRect, gMockCardRect), "retargetFromLiveBar updated cardRect");
    CHECK(springs.count == 2, "tap close launches 2 concurrent spring animators (got %lu)", (unsigned long)springs.count);
    CHECK(linears.count == 5, "tap close launches 5 linear fade animators (got %lu)", (unsigned long)linears.count);
    CHECK_NEAR(linears[0].duration, 0.16, 1e-5, "close scrim fade duration 0.16s");
    CHECK_NEAR(linears[1].duration, 0.10, 1e-5, "close coverShadow fade duration 0.10s");
    CHECK_NEAR(linears[2].duration, 0.09, 1e-5, "close overlay fade duration 0.09s");
    CHECK_NEAR(linears[3].mockStartDelay, 0.08, 1e-5, "close backdrop fade delay 0.08s");
    CHECK_NEAR(linears[3].duration, 0.10, 1e-5, "close backdrop fade duration 0.10s");
    CHECK_NEAR(linears[4].mockStartDelay, 0.10, 1e-5, "close barContent fade delay 0.10s");
    CHECK_NEAR(linears[4].duration, 0.12, 1e-5, "close barContent fade duration 0.12s");

    CHECK([mutated containsObject:stage.sheetView], "sizeAnimator updates sheetView center.x");
    CHECK([mutated containsObject:stage.coverView], "sizeAnimator updates coverView center");
    CHECK([mutated containsObject:stage.coverShadowView], "sizeAnimator updates coverShadowView center");
    CHECK([mutated containsObject:stage.sheetPositionHost], "positionAnimator updates sheetPositionHost center.y");
    CGFloat expectedHostMidY = CGRectGetMidY(container.bounds) + (CGRectGetMinY(gMockCardRect) - CGRectGetMinY(container.bounds));
    CHECK_NEAR(stage.sheetPositionHost.center.y, expectedHostMidY, 1e-4, "sheetPositionHost lands at card top-edge vertical delta");
    CHECK_NEAR(stage.sheetView.layer.anchorPoint.y, 0.0, 1e-6, "sheetView top-anchored during close");
    CHECK_NEAR(stage.sheetView.layer.position.y, CGRectGetMinY(container.bounds), 1e-4, "sheetView position.y stays untouched by sizeAnimator (no CALayer.position collision)");
    CGRect worldClosedSheet = [container convertRect:stage.sheetView.bounds fromView:stage.sheetView];
    CHECK(CGRectEqualToRect(worldClosedSheet, gMockCardRect), "top-anchored close lands sheetView exactly on compact cardRect");

    UIViewPropertyAnimator *sizeAnim = springs[0];
    UIViewPropertyAnimator *posAnim = springs[1];
    CHECK([sizeAnim.centerMutatedViews containsObject:stage.sheetView] &&
          [sizeAnim.centerMutatedViews containsObject:stage.coverView] &&
          [sizeAnim.centerMutatedViews containsObject:stage.coverShadowView] &&
          ![sizeAnim.centerMutatedViews containsObject:stage.sheetPositionHost],
          "sizeAnimator only mutates sheetView, coverView, and coverShadowView centers");
    CHECK([posAnim.centerMutatedViews containsObject:stage.sheetPositionHost] &&
          ![posAnim.centerMutatedViews containsObject:stage.sheetView] &&
          ![posAnim.centerMutatedViews containsObject:stage.coverView] &&
          ![posAnim.centerMutatedViews containsObject:stage.coverShadowView],
          "positionAnimator only mutates sheetPositionHost center (zero cover/shadow/sheet collision)");
    UISpringTimingParameters *sizeTP = (UISpringTimingParameters *)sizeAnim.timingParameters;
    UISpringTimingParameters *posTP = (UISpringTimingParameters *)posAnim.timingParameters;
    CHECK_NEAR(sizeTP.stiffness, SGRMorphCloseSizeSpring().stiffness, 0.1, "close size stiffness 0.35/0.90");
    CHECK_NEAR(sizeTP.damping, SGRMorphCloseSizeSpring().damping, 0.1, "close size damping 0.35/0.90");
    SGRMorphSpringParams tapPos = SGRMorphClosePositionSpring(0.0, 350.0, YES);
    CHECK_NEAR(posTP.stiffness, tapPos.stiffness, 0.1, "tap close pos stiffness 0.32/0.84");
    CHECK_NEAR(posTP.damping, tapPos.damping, 0.1, "tap close pos damping 0.32/0.84");

    // Completing ONLY sizeAnim must NOT finalize yet.
    [sizeAnim mockSimulateFinishAtPosition:UIViewAnimatingPositionEnd];
    CHECK(morph.finalized == NO, "must wait for both size and position animators");
    CHECK(origAnimator.finishCount == 0, "origAnimator not finished until both settle");

    // Completing posAnim too MUST finalize once.
    [posAnim mockSimulateFinishAtPosition:UIViewAnimatingPositionEnd];
    CHECK(morph.finalized == YES, "finalized once both complete");
    CHECK(stage.tornDown == YES, "stage torn down");
    CHECK_NEAR(stage.coverShadowView.alpha, 0.0, 1e-6, "coverShadowView faded to 0.0 on close");
    CHECK(origAnimator.finishCount == 1, "origAnimator finished once");
    CHECK(origAnimator.lastFinishPosition == UIViewAnimatingPositionEnd, "finished at End");

    // Waiting past 0.48s cutoff must not double-finish.
    spinRunLoop(0.52);
    CHECK(origAnimator.finishCount == 1, "cutoff does not double-finish");

    gCreatedAnimators = nil;
    gRecordedKeyframes = nil;
}

static void test_interactive_drag_down_velocity_and_cancel(void) {
    resetMockEnvironment(NO, NO);

    // Subcase A: drag down 0.0 -> 0.25 over 80ms, release with !reversed -> dual close springs with clamped velocity.
    {
        UIWindow *container = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 428, 926)];
        UIView *overlay = [[UIView alloc] initWithFrame:container.bounds];
        [container addSubview:overlay];
        MockTransitionContext *ctx = [[MockTransitionContext alloc] init];
        ctx.containerView = container;

        UIViewPropertyAnimator *orig = [[UIViewPropertyAnimator alloc] initWithDuration:0.3 curve:UIViewAnimationCurveEaseInOut animations:nil];
        [orig startAnimation];
        [orig stopAnimation:NO];

        SGRMorphStage *stage = [[SGRMorphStage alloc] initWithContainer:container overlay:overlay barSnapshot:nil barSource:nil presenting:NO];
        gCreatedAnimators = [NSMutableArray array];
        SGRMorphAnimator *morph = [[SGRMorphAnimator alloc] initWithStage:stage presenting:NO originalAnimator:orig transitionContext:ctx];

        [morph pauseAnimation];
        CHECK(morph.state == UIViewAnimatingStateActive && !morph.isRunning, "paused active state");
        CHECK(gCreatedAnimators.count == 1, "creates 1 linear scrub animator");
        CHECK_NEAR(stage.coverShadowView.alpha, 1.0, 1e-6, "coverShadowView stays 1.0 during drag down");

        for (int i = 1; i <= 4; i++) {
            usleep(20000);
            [morph setFractionComplete:(0.25 * i / 4.0)];
        }
        CHECK_NEAR(morph.fractionComplete, 0.25, 1e-6, "fractionComplete tracks scrub");
        CHECK_NEAR(gCreatedAnimators[0].fractionComplete, 0.25, 1e-6, "scrubAnimator fractionComplete tracks");

        gCreatedAnimators = [NSMutableArray array];
        morph.reversed = NO;
        gCenterMutatedViews = [NSMutableArray array];
        [morph continueAnimationWithTimingParameters:[[UICubicTimingParameters alloc] initWithAnimationCurve:UIViewAnimationCurveEaseInOut] durationFactor:1.0];

        NSArray<UIViewPropertyAnimator *> *springs = springAnimatorsIn(gCreatedAnimators);
        NSArray<UIViewPropertyAnimator *> *linears = linearAnimatorsIn(gCreatedAnimators);
        CHECK(springs.count == 2, "drag release launches dual close springs");
        CHECK(linears.count == 5, "drag release launches 5 linear close fades");
        UIViewPropertyAnimator *posAnim = springs[1];
        CHECK(![posAnim.centerMutatedViews containsObject:stage.coverView] &&
              ![posAnim.centerMutatedViews containsObject:stage.coverShadowView] &&
              ![posAnim.centerMutatedViews containsObject:stage.sheetView] &&
              [posAnim.centerMutatedViews containsObject:stage.sheetPositionHost],
              "positionAnimator isolates vertical bounce to sheetPositionHost without touching coverView, coverShadowView, or sheetView");
        UISpringTimingParameters *posTP = (UISpringTimingParameters *)posAnim.timingParameters;
        CHECK(posTP.initialVelocity.dy > 0.0, "downward drag imparts positive initialVelocity (got %.4f)", (double)posTP.initialVelocity.dy);
        // Verify positionAnimator only touches sheetPositionHost (never coverView or sheetView!).
        // Check world coordinates after both springs apply: sheetView world Y == cardRect, coverView stays inside sheetView!
        CGRect worldSheet = [container convertRect:stage.sheetView.bounds fromView:stage.sheetView];
        CHECK_NEAR(worldSheet.origin.y, gMockCardRect.origin.y, 1e-4, "world sheetView origin.y lands at cardRect.origin.y");
        CHECK(CGRectContainsRect(stage.sheetView.bounds, stage.coverView.frame), "coverView lands cleanly inside sheetView bounds");
        gCenterMutatedViews = nil;

        spinUntil(1.0, ^BOOL { return morph.finalized; });
        CHECK(morph.finalized == YES, "cutoff finalizes close release");
        CHECK_NEAR(stage.coverShadowView.alpha, 0.0, 1e-6, "coverShadowView reaches 0.0 after close release");
        CHECK(orig.finishCount == 1 && orig.lastFinishPosition == UIViewAnimatingPositionEnd, "close release finishes at End");
    }

    // Subcase C: fast drag followed by >= 250ms pause decays stale velocity to 0.
    {
        UIWindow *container = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 428, 926)];
        UIView *overlay = [[UIView alloc] initWithFrame:container.bounds];
        [container addSubview:overlay];
        UIViewPropertyAnimator *orig = [[UIViewPropertyAnimator alloc] initWithDuration:0.3 curve:UIViewAnimationCurveEaseInOut animations:nil];
        [orig startAnimation];
        [orig stopAnimation:NO];

        SGRMorphStage *stage = [[SGRMorphStage alloc] initWithContainer:container overlay:overlay barSnapshot:nil barSource:nil presenting:NO];
        SGRMorphAnimator *morph = [[SGRMorphAnimator alloc] initWithStage:stage presenting:NO originalAnimator:orig transitionContext:nil];
        [morph pauseAnimation];
        for (int i = 1; i <= 3; i++) {
            usleep(20000);
            [morph setFractionComplete:(0.18 * i / 3.0)];
        }
        // Pause finger >= 250 ms before release.
        usleep(260000);
        gCreatedAnimators = [NSMutableArray array];
        morph.reversed = NO;
        [morph continueAnimationWithTimingParameters:nil durationFactor:1.0];
        NSArray<UIViewPropertyAnimator *> *springs = springAnimatorsIn(gCreatedAnimators);
        CHECK(springs.count == 2, "stale pause release still launches dual springs");
        UISpringTimingParameters *posTP = (UISpringTimingParameters *)springs[1].timingParameters;
        CHECK_NEAR(posTP.initialVelocity.dy, 0.0, 1e-6, "stale drag velocity decayed to 0 after pause");
        spinUntil(1.0, ^BOOL { return morph.finalized; });
    }

    // Subcase B: drag down 0.0 -> 0.20, release with reversed == YES -> single cancel spring 0.28/0.90 -> Start.
    {
        UIWindow *container = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 428, 926)];
        UIView *overlay = [[UIView alloc] initWithFrame:container.bounds];
        [container addSubview:overlay];
        UIViewPropertyAnimator *orig = [[UIViewPropertyAnimator alloc] initWithDuration:0.3 curve:UIViewAnimationCurveEaseInOut animations:nil];
        [orig startAnimation];
        [orig stopAnimation:NO];

        SGRMorphStage *stage = [[SGRMorphStage alloc] initWithContainer:container overlay:overlay barSnapshot:nil barSource:nil presenting:NO];
        gCreatedAnimators = [NSMutableArray array];
        SGRMorphAnimator *morph = [[SGRMorphAnimator alloc] initWithStage:stage presenting:NO originalAnimator:orig transitionContext:nil];

        [morph pauseAnimation];
        [morph setFractionComplete:0.20];
        morph.reversed = YES;
        CHECK(morph.isReversed == YES, "reversed setter/getter");

        gCreatedAnimators = [NSMutableArray array];
        [morph continueAnimationWithTimingParameters:[[UICubicTimingParameters alloc] initWithAnimationCurve:UIViewAnimationCurveEaseInOut] durationFactor:1.0];
        NSArray<UIViewPropertyAnimator *> *springs = springAnimatorsIn(gCreatedAnimators);
        CHECK(springs.count == 1, "cancelled drag down launches 1 cancel spring");
        UISpringTimingParameters *tp = (UISpringTimingParameters *)springs[0].timingParameters;
        CHECK_NEAR(tp.stiffness, SGRMorphCancelSpring().stiffness, 0.1, "cancel spring stiffness 0.28/0.90");
        CHECK_NEAR(tp.damping, SGRMorphCancelSpring().damping, 0.1, "cancel spring damping 0.28/0.90");
        CHECK_NEAR(stage.coverShadowView.alpha, 1.0, 1e-6, "cancelled close restores coverShadowView alpha == 1.0");

        spinUntil(1.0, ^BOOL { return morph.finalized; });
        CHECK(morph.finalized == YES, "cancel spring finalizes by 0.32s cutoff");
        CHECK(orig.finishCount == 1 && orig.lastFinishPosition == UIViewAnimatingPositionStart, "cancel finishes at Start");
        CHECK(overlay.superview == container && overlay.alpha == 1.0, "cancelled close restores overlay visible in container");
    }

    gCreatedAnimators = nil;
}

static void test_interactive_drag_up_linear_and_handoff(void) {
    resetMockEnvironment(NO, NO);

    // Subcase A: drag up 0.0 -> 0.55 -> 0.95, finish open (!reversed).
    {
        UIWindow *container = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 428, 926)];
        UIView *overlay = [[UIView alloc] initWithFrame:container.bounds];
        [container addSubview:overlay];
        UIViewPropertyAnimator *orig = [[UIViewPropertyAnimator alloc] initWithDuration:0.3 curve:UIViewAnimationCurveEaseInOut animations:nil];
        [orig startAnimation];
        [orig stopAnimation:NO];

        SGRMorphStage *stage = [[SGRMorphStage alloc] initWithContainer:container overlay:overlay barSnapshot:nil barSource:nil presenting:YES];
        UIVisualEffectView *glass = findGlassViewInStage(stage);
        gCreatedAnimators = [NSMutableArray array];
        SGRMorphAnimator *morph = [[SGRMorphAnimator alloc] initWithStage:stage presenting:YES originalAnimator:orig transitionContext:nil];

        [morph pauseAnimation];
        CHECK(gCreatedAnimators.count == 1, "creates linear scrub animator");
        CHECK([gCreatedAnimators[0].timingParameters isKindOfClass:UICubicTimingParameters.class], "scrub animator is cubic/linear");
        UICubicTimingParameters *cubic = (UICubicTimingParameters *)gCreatedAnimators[0].timingParameters;
        CHECK(cubic.animationCurve == UIViewAnimationCurveLinear, "scrub animator uses Linear curve");

        [morph setFractionComplete:0.95];
        CHECK(glass.effect != nil, "glass stays enabled even when scrubbing past f=0.92");
        [morph setFractionComplete:0.55];
        CHECK_NEAR(morph.fractionComplete, 0.55, 1e-6, "fractionComplete == 0.55");
        CHECK_NEAR(gCreatedAnimators[0].fractionComplete, 0.55, 1e-6, "scrubAnimator 1:1 linear progress");

        gCreatedAnimators = [NSMutableArray array];
        morph.reversed = NO;
        [morph continueAnimationWithTimingParameters:nil durationFactor:1.0];
        NSArray<UIViewPropertyAnimator *> *springs = springAnimatorsIn(gCreatedAnimators);
        CHECK(springs.count == 1, "handoff launches remaining open spring");
        UISpringTimingParameters *tp = (UISpringTimingParameters *)springs[0].timingParameters;
        CHECK_NEAR(tp.stiffness, SGRMorphOpenSpring().stiffness, 0.1, "handoff uses open spring");
        CHECK(glass.effect == nil, "glass disabled on open handoff past backdrop end (p=0.46)");

        spinUntil(1.0, ^BOOL { return morph.finalized; });
        CHECK(morph.finalized == YES, "open handoff finalizes");
        CHECK_NEAR(stage.coverShadowView.alpha, 1.0, 1e-6, "open handoff finishes coverShadowView at 1.0");
        CHECK(orig.finishCount == 1 && orig.lastFinishPosition == UIViewAnimatingPositionEnd, "open handoff finishes at End");
    }

    // Subcase B: drag up 0.0 -> 0.30, cancel (reversed == YES).
    {
        UIWindow *container = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 428, 926)];
        UIView *overlay = [[UIView alloc] initWithFrame:container.bounds];
        [container addSubview:overlay];
        UIViewPropertyAnimator *orig = [[UIViewPropertyAnimator alloc] initWithDuration:0.3 curve:UIViewAnimationCurveEaseInOut animations:nil];
        [orig startAnimation];
        [orig stopAnimation:NO];

        SGRMorphStage *stage = [[SGRMorphStage alloc] initWithContainer:container overlay:overlay barSnapshot:nil barSource:nil presenting:YES];
        gCreatedAnimators = [NSMutableArray array];
        SGRMorphAnimator *morph = [[SGRMorphAnimator alloc] initWithStage:stage presenting:YES originalAnimator:orig transitionContext:nil];

        [morph pauseAnimation];
        [morph setFractionComplete:0.30];
        morph.reversed = YES;

        gCreatedAnimators = [NSMutableArray array];
        [morph continueAnimationWithTimingParameters:nil durationFactor:1.0];
        NSArray<UIViewPropertyAnimator *> *springs = springAnimatorsIn(gCreatedAnimators);
        CHECK(springs.count == 1, "cancel open launches return spring");
        UISpringTimingParameters *tp = (UISpringTimingParameters *)springs[0].timingParameters;
        CHECK_NEAR(tp.stiffness, SGRMorphCancelSpring().stiffness, 0.1, "cancel spring 0.28/0.90");
        CHECK_NEAR(stage.coverShadowView.alpha, 0.0, 1e-6, "cancel open restores coverShadowView alpha == 0.0");

        spinUntil(1.0, ^BOOL { return morph.finalized; });
        CHECK(morph.finalized == YES, "cancel open finalizes");
        CHECK(orig.finishCount == 1 && orig.lastFinishPosition == UIViewAnimatingPositionStart, "cancel open finishes at Start");
        CHECK_NEAR(overlay.alpha, 0.0, 1e-6, "cancelled open hides overlay");
    }

    gCreatedAnimators = nil;
}

static void test_rapid_reopen_and_reuse_idempotency(void) {
    resetMockEnvironment(NO, NO);
    gCreatedAnimators = [NSMutableArray array];

    UIWindow *container = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 428, 926)];
    UIView *overlay = [[UIView alloc] initWithFrame:container.bounds];
    [container addSubview:overlay];
    UIViewPropertyAnimator *orig = [[UIViewPropertyAnimator alloc] initWithDuration:0.3 curve:UIViewAnimationCurveEaseInOut animations:nil];
    [orig startAnimation];
    [orig stopAnimation:NO];

    SGRMorphStage *stage = [[SGRMorphStage alloc] initWithContainer:container overlay:overlay barSnapshot:nil barSource:nil presenting:YES];
    SGRMorphAnimator *morph = [[SGRMorphAnimator alloc] initWithStage:stage presenting:YES originalAnimator:orig transitionContext:nil];

    __block NSUInteger extraCompletionCalls = 0;
    [morph addCompletion:^(__unused UIViewAnimatingPosition pos) {
        extraCompletionCalls++;
    }];

    gCreatedAnimators = [NSMutableArray array];
    [morph startAnimation];
    NSArray<UIViewPropertyAnimator *> *fadeAnims = linearAnimatorsIn(gCreatedAnimators);
    CHECK(fadeAnims.count == 5, "created 5 upfront linear fade animators before reuse");
    [morph invalidateForReuse];
    [morph invalidateForReuse]; // second call must be no-op

    CHECK(morph.finalized == YES, "finalized on invalidateForReuse");
    CHECK(stage.tornDown == YES, "stage torn down cleanly");
    CHECK(orig.finishCount == 1, "origAnimator completed at most once (got %lu)", (unsigned long)orig.finishCount);
    CHECK(extraCompletionCalls == 1, "addCompletion block invoked once");
    for (UIViewPropertyAnimator *fade in fadeAnims) {
        CHECK(fade.stopCount >= 1 && fade.state == UIViewAnimatingStateInactive,
              "linear fade animator stopped cleanly on invalidateForReuse");
    }

    // Wait past cutoff to verify invalidated generation timer and cancelled delayed fades do nothing.
    spinRunLoop(0.40);
    CHECK(orig.finishCount == 1, "stale timer does not double-complete");
    CHECK(extraCompletionCalls == 1, "stale timer does not re-invoke completion");
    CHECK_NEAR(overlay.alpha, 0.0, 1e-6, "cancelled delayed overlay fade did not fire after teardown");

    // Verify stopAnimation:YES tears down stage and finalizes BEFORE cleaning up a Stopped originalAnimator into Inactive.
    UIViewPropertyAnimator *origStop = [[UIViewPropertyAnimator alloc] initWithDuration:0.3 curve:UIViewAnimationCurveEaseInOut animations:nil];
    [origStop startAnimation];
    [origStop stopAnimation:NO];
    CHECK(origStop.state == UIViewAnimatingStateStopped, "origStop starts Stopped");
    SGRMorphStage *stageStop = [[SGRMorphStage alloc] initWithContainer:container overlay:overlay barSnapshot:nil barSource:nil presenting:YES];
    SGRMorphAnimator *morphStop = [[SGRMorphAnimator alloc] initWithStage:stageStop presenting:YES originalAnimator:origStop transitionContext:nil];
    __block BOOL origStopCompCalled = NO;
    __block BOOL stageTornDownBeforeOrigComp = NO;
    __block BOOL overlayRestoredBeforeOrigComp = NO;
    __block BOOL finalizedBeforeOrigComp = NO;
    [origStop addCompletion:^(__unused UIViewAnimatingPosition pos) {
        origStopCompCalled = YES;
        stageTornDownBeforeOrigComp = stageStop.tornDown;
        overlayRestoredBeforeOrigComp = (overlay.superview == container);
        finalizedBeforeOrigComp = morphStop.finalized;
    }];
    gCreatedAnimators = [NSMutableArray array];
    [morphStop startAnimation];
    NSArray<UIViewPropertyAnimator *> *stopFadeAnims = linearAnimatorsIn(gCreatedAnimators);
    [morphStop stopAnimation:YES];
    CHECK(origStopCompCalled == YES, "origStop completion fired");
    CHECK(stageTornDownBeforeOrigComp == YES, "stage torn down BEFORE origStop completion");
    CHECK(overlayRestoredBeforeOrigComp == YES, "overlay restored BEFORE origStop completion");
    CHECK(finalizedBeforeOrigComp == YES, "morphStop finalized BEFORE origStop completion");
    CHECK(morphStop.finalized == YES, "stopAnimation:YES marks finalized");
    CHECK(stageStop.tornDown == YES, "stopAnimation:YES tears down stage");
    CHECK(origStop.state == UIViewAnimatingStateInactive, "stopAnimation:YES returns Stopped originalAnimator to Inactive");
    for (UIViewPropertyAnimator *fade in stopFadeAnims) {
        CHECK(fade.stopCount >= 1 && fade.state == UIViewAnimatingStateInactive,
              "linear fade animator stopped cleanly on stopAnimation:YES");
    }

    gCreatedAnimators = nil;
}

static void test_swipe_down_past_halfway_top_anchored_overshoot(void) {
    // Release past p = 0.44 (at p = 0.60) in BOTH expanded and compact modes:
    // top-anchored deltaY must remain strictly positive, velocity downward, and top-edge overshoot bounded.
    for (int compact = 0; compact <= 1; compact++) {
        resetMockEnvironment((BOOL)compact, NO);
        UIWindow *container = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 428, 926)];
        UIView *overlay = [[UIView alloc] initWithFrame:container.bounds];
        [container addSubview:overlay];

        UIViewPropertyAnimator *orig = [[UIViewPropertyAnimator alloc] initWithDuration:0.3 curve:UIViewAnimationCurveEaseInOut animations:nil];
        [orig startAnimation];
        [orig stopAnimation:NO];

        SGRMorphStage *stage = [[SGRMorphStage alloc] initWithContainer:container overlay:overlay barSnapshot:nil barSource:nil presenting:NO];
        SGRMorphAnimator *morph = [[SGRMorphAnimator alloc] initWithStage:stage presenting:NO originalAnimator:orig transitionContext:nil];

        [morph pauseAnimation];
        for (int i = 1; i <= 4; i++) {
            usleep(20000);
            [morph setFractionComplete:(0.60 * i / 4.0)];
        }
        CHECK_NEAR(morph.fractionComplete, 0.60, 1e-6, "p = 0.60 scrubbed");

        gCreatedAnimators = [NSMutableArray array];
        morph.reversed = NO;
        [morph continueAnimationWithTimingParameters:nil durationFactor:1.0];
        NSArray<UIViewPropertyAnimator *> *springs = springAnimatorsIn(gCreatedAnimators);
        CHECK(springs.count == 2, "p = 0.60 close launches dual springs");

        CGFloat deltaY = stage.sheetPositionHost.center.y - CGRectGetMidY(container.bounds);
        CGFloat expectedDeltaY = gMockCardRect.origin.y * (1.0 - 0.60);
        CHECK(deltaY > 0.0, "top-anchored deltaY > 0 at p = 0.60 (got %.2f, compact=%d)", (double)deltaY, compact);
        CHECK_NEAR(deltaY, expectedDeltaY, 1e-3, "deltaY equals remaining top-edge travel");

        UISpringTimingParameters *posTP = (UISpringTimingParameters *)springs[1].timingParameters;
        CHECK(posTP.initialVelocity.dy > 0.0, "posSpring initialVelocity.dy > 0 at p = 0.60 (got %.4f, compact=%d)",
              (double)posTP.initialVelocity.dy, compact);

        CGFloat zeta = posTP.damping / (2.0 * sqrt(posTP.stiffness));
        CGFloat response = (2.0 * M_PI) / sqrt(posTP.stiffness);
        SGRMorphSpringParams posSpring = SGRMorphSpringMake(response, zeta, posTP.initialVelocity.dy, 0.48);
        CGFloat maxTopOvershootPt = SGRMorphSpringPeakOvershoot(posSpring) * deltaY;
        CGFloat cap = compact ? 8.0 : 15.0;
        CHECK(maxTopOvershootPt <= cap + 1e-3,
              "top-edge downward overshoot <= %.1f pt (got %.3f pt, compact=%d)",
              (double)cap, (double)maxTopOvershootPt, compact);

        CGRect worldSheet = [container convertRect:stage.sheetView.bounds fromView:stage.sheetView];
        CHECK_NEAR(worldSheet.origin.y, gMockCardRect.origin.y, 1e-4, "world sheetView origin.y lands on cardRect");
        CHECK(CGRectEqualToRect(worldSheet, gMockCardRect), "world sheetView frame lands exactly on cardRect");

        spinUntil(1.0, ^BOOL { return morph.finalized; });
        CHECK(morph.finalized == YES, "p = 0.60 close finalizes cleanly");
        CHECK(orig.finishCount == 1 && orig.lastFinishPosition == UIViewAnimatingPositionEnd, "p = 0.60 finishes at End");
    }
    gCreatedAnimators = nil;
}

static void test_compact_inline_crop_and_jam_isolation(void) {
    resetMockEnvironment(YES, YES);

    UIWindow *hostWindow = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 428, 926)];
    UIView *container = [[UIView alloc] initWithFrame:hostWindow.bounds];
    [hostWindow addSubview:container];
    UIView *overlay = [[UIView alloc] initWithFrame:container.bounds];
    [container addSubview:overlay];

    // Full-width bar source (428pt wide) as a sibling of container inside hostWindow, holding both Jam strip above
    // (y=794..838) and compact inline card (x=82, y=838, w=264, h=48).
    UIView *barSource = [[UIView alloc] initWithFrame:CGRectMake(0, 794, 428, 92)];
    [hostWindow addSubview:barSource];
    UIView *stripView = [[UIView alloc] initWithFrame:CGRectMake(20, 0, gMockCardRect.size.width, 44)];
    [barSource addSubview:stripView];
    gMockStripView = stripView;

    CHECK(CGRectIsNull(SGRNowPlayingStripFrameIn(container)), "SGRNowPlayingStripFrameIn(container) returns CGRectNull when strip lives in barSource");
    CHECK(!CGRectIsNull(SGRNowPlayingStripFrameIn(barSource)), "SGRNowPlayingStripFrameIn(barSource) returns strip rect");

    UIView *barSnapshot = [[UIView alloc] initWithFrame:CGRectMake(0, 794, 428, 92)];
    [container addSubview:barSnapshot];

    SGRMorphStage *stage = [[SGRMorphStage alloc] initWithContainer:container overlay:overlay barSnapshot:barSnapshot barSource:barSource presenting:YES];
    CHECK(stage != nil, "compact + jam stage created");
    CHECK(stage.endpoints.compact == YES, "compact flag set");
    CHECK(stage.endpoints.hasJamStrip == YES, "hasJamStrip flag set");

    // barContentView is top-pinned inside sheetView with exact cardRect.size (264 x 48), horizontally centered, and clipsToBounds = YES.
    CHECK(stage.barContentView.superview == stage.sheetView, "barContentView inside sheetView");
    CHECK(stage.barContentView.clipsToBounds == YES, "barContentView clipsToBounds");
    CHECK(CGRectEqualToRect(stage.barContentView.frame, CGRectMake(0, 0, 264, 48)), "barContentView sized to compact card");
    CHECK_NEAR(stage.barContentView.center.x, stage.sheetView.bounds.size.width * 0.5, 1e-4, "barContentView centered at p=0");
    CHECK(barSnapshot.superview == stage.barContentView, "barSnapshot hosted inside barContentView");
    CHECK(CGRectEqualToRect(barSnapshot.frame, CGRectMake(-82, -44, 428, 92)),
          "barSnapshot offset by (-cardInBar.x, -cardInBar.y) (got %.1f, %.1f)",
          (double)barSnapshot.frame.origin.x, (double)barSnapshot.frame.origin.y);

    // Jam strip is isolated outside sheetView in container.
    CHECK(stage.jamStripView != nil, "jamStripView created");
    CHECK(stage.jamStripView.superview == container, "jamStripView lives in container outside sheetView");
    CHECK(stage.jamStripView.clipsToBounds == YES, "jamStripView clipsToBounds");
    CHECK(CGRectEqualToRect(stage.jamStripView.frame, gMockStripRect), "jamStripView positioned at strip frame");
    CHECK(stage.jamStripView.overrideUserInterfaceStyle == UIUserInterfaceStyleDark, "jamStripView dark style");

    [stage applyState:SGRMorphEvaluateOpen(stage.endpoints, 0.0)];
    CHECK_NEAR(stage.jamStripView.alpha, 1.0, 1e-6, "jam strip visible at p=0");
    CHECK_NEAR(stage.barContentView.center.x, stage.sheetView.bounds.size.width * 0.5, 1e-4, "barContentView centered in sheet at p=0");
    [stage applyState:SGRMorphEvaluateOpen(stage.endpoints, 0.25)];
    CHECK_NEAR(stage.jamStripView.alpha, 0.0, 1e-6, "jam strip faded by p=0.25");
    CHECK_NEAR(stage.barContentView.center.x, stage.sheetView.bounds.size.width * 0.5, 1e-4, "barContentView remains centered mid-open (p=0.25)");
    [stage applyState:SGRMorphEvaluateOpen(stage.endpoints, 1.0)];
    CHECK_NEAR(stage.barContentView.center.x, stage.sheetView.bounds.size.width * 0.5, 1e-4, "barContentView remains centered at full width (428pt)");
    [stage retargetFromLiveBar];
    CHECK(stage.endpoints.hasJamStrip == YES, "retargetFromLiveBar keeps hasJamStrip when strip lives in barSource");
    CHECK(CGRectEqualToRect(stage.jamStripView.frame, gMockStripRect), "retargetFromLiveBar preserves jamStripView frame");
    CHECK_NEAR(stage.barContentView.center.x, stage.sheetView.bounds.size.width * 0.5, 1e-4, "retargetFromLiveBar keeps barContentView centered");

    [stage tearDownCompleted:YES presenting:YES];
    CHECK(stage.jamStripView.superview == nil, "jamStripView removed on teardown");
    CHECK(stage.sheetPositionHost.superview == nil, "sheetPositionHost removed on teardown");

    // Verify barContentView stays horizontally centered during compact close (428pt -> 264pt).
    {
        UIView *closeSnap = [[UIView alloc] initWithFrame:CGRectMake(0, 794, 428, 92)];
        [container addSubview:closeSnap];
        SGRMorphStage *closeStage = [[SGRMorphStage alloc] initWithContainer:container overlay:overlay barSnapshot:closeSnap barSource:barSource presenting:NO];
        CHECK(closeStage != nil, "compact close stage created");
        CHECK_NEAR(closeStage.barContentView.center.x, closeStage.sheetView.bounds.size.width * 0.5, 1e-4,
                   "compact close starts with barContentView centered in 428pt sheet");
        [closeStage prepareTopAnchoredClose];
        SGRMorphFrameState target = SGRMorphEvaluateOpen(closeStage.endpoints, 0.0);
        [closeStage applySheetSize:target.sheetRect.size cornerRadius:target.sheetCornerRadius coverSize:target.coverRect.size coverRadius:target.coverCornerRadius];
        CHECK_NEAR(closeStage.barContentView.center.x, closeStage.sheetView.bounds.size.width * 0.5, 1e-4,
                   "compact close ends with barContentView centered in 264pt sheet");
        [closeStage tearDownCompleted:YES presenting:NO];
    }

    // Detached barSnapshot (superview == nil, frame == {0, 0, 428, 52}) must NOT subtract cardRect.origin.y (-776pt),
    // and repeated retargetFromLiveBar calls with barSource == nil must keep it aligned (never -776 / -1358).
    resetMockEnvironment(NO, NO);
    UIView *detachedSnapshot = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 428, 52)];
    SGRMorphStage *detachedStage = [[SGRMorphStage alloc] initWithContainer:container overlay:overlay barSnapshot:detachedSnapshot barSource:nil presenting:YES];
    CHECK(detachedStage != nil, "detached snapshot stage created");
    CHECK(CGRectEqualToRect(detachedSnapshot.frame, CGRectMake(-20, 0, 428, 52)),
          "detached snapshot uses centered fallback offset (got %.1f, %.1f)",
          (double)detachedSnapshot.frame.origin.x, (double)detachedSnapshot.frame.origin.y);
    [detachedStage retargetFromLiveBar];
    CHECK(CGRectEqualToRect(detachedSnapshot.frame, CGRectMake(-20, 0, 428, 52)),
          "detached snapshot remains aligned after 1st retargetFromLiveBar (got %.1f, %.1f)",
          (double)detachedSnapshot.frame.origin.x, (double)detachedSnapshot.frame.origin.y);
    [detachedStage retargetFromLiveBar];
    CHECK(CGRectEqualToRect(detachedSnapshot.frame, CGRectMake(-20, 0, 428, 52)),
          "detached snapshot remains aligned after 2nd retargetFromLiveBar (got %.1f, %.1f)",
          (double)detachedSnapshot.frame.origin.x, (double)detachedSnapshot.frame.origin.y);
    [detachedStage tearDownCompleted:YES presenting:YES];
}

static void test_cold_open_fallback_and_context_only_completion(void) {
    resetMockEnvironment(NO, NO);
    gMockPlayerCoverRect = CGRectNull;
    gMockFieldColor = nil;

    // Distinct container size (393x852) misses the 428x926 cache and genuinely exercises SGRMorphFallbackPlayerCoverRect.
    UIWindow *container = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 393, 852)];
    container.safeAreaInsets = (UIEdgeInsets){ 59.0, 0.0, 34.0, 0.0 };
    // Simulate Spotify parking overlay at y = 776 before morph stage takes over.
    UIView *overlay = [[UIView alloc] initWithFrame:CGRectOffset(container.bounds, 0, 776.0)];
    [container addSubview:overlay];
    MockTransitionContext *ctx = [[MockTransitionContext alloc] init];
    ctx.containerView = container;

    SGRMorphStage *stage = [[SGRMorphStage alloc] initWithContainer:container overlay:overlay barSnapshot:nil barSource:nil presenting:YES];
    CHECK(stage != nil, "cold open stage created");
    CHECK_NEAR(gLastCoverProbeOverlayOriginY, 0.0, 1e-6, "overlay positioned at origin.y == 0 before SGRPlayerCoverFrameIn / layoutIfNeeded");
    CHECK(overlay.layoutCount == 1, "triggers one-time layoutIfNeeded when cover frame is null");
    CGRect expectedFallback = SGRMorphFallbackPlayerCoverRect(container.bounds, 59.0, 1.0);
    CHECK(CGRectEqualToRect(stage.endpoints.playerCoverRect, expectedFallback), "uses deterministic fallback playerCoverRect");
    CHECK([stage.coverSourceName isEqualToString:@"fallback"], "cover source is fallback (got %s)", stage.coverSourceName.UTF8String);
    CGFloat r = 1.0, g = 1.0, b = 1.0, a = 0.0;
    [stage.backdropFillView.backgroundColor getRed:&r green:&g blue:&b alpha:&a];
    CHECK(a > 0.99 && r < 0.3 && g < 0.3 && b < 0.35, "samples darkened color from artwork when fieldColor is nil");

    SGRMorphAnimator *morph = [[SGRMorphAnimator alloc] initWithStage:stage presenting:YES originalAnimator:nil transitionContext:ctx];
    [morph startAnimation];
    spinUntil(1.0, ^BOOL { return morph.finalized; });
    CHECK(morph.finalized == YES, "finalized with nil originalAnimator");
    CHECK(ctx.completeCount == 1 && ctx.lastCompleteResult == YES, "falls back to transitionContext completeTransition:YES");
}

// Mark 70: the first open after launch has no cover to measure, so it flies to the rect measured in an earlier
// launch on the same screen (428x926, safe top 47): {24, 168, 380, 380} playing, shrunk around its center paused.
static void test_cold_open_flies_to_remembered_cover(void) {
    resetMockEnvironment(NO, NO);
    SGRMorphForgetRememberedCover(YES);
    const CGRect real = CGRectMake(24, 168, 380, 380);

    UIWindow *container = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 428, 926)];
    container.safeAreaInsets = (UIEdgeInsets){ 47.0, 0.0, 34.0, 0.0 };
    UIView *overlay = [[UIView alloc] initWithFrame:CGRectOffset(container.bounds, 0, 779.0)];
    [container addSubview:overlay];

    // A warm open, paused: the cover is measured at its shrink and kept at full size.
    gMockCoverScale = 0.84;
    gMockPlayerCoverRect = CGRectMake(54.4, 198.4, 319.2, 319.2);
    SGRMorphStage *warm = [[SGRMorphStage alloc] initWithContainer:container overlay:overlay barSnapshot:nil barSource:nil presenting:YES];
    CHECK(warm != nil && !warm.coldOpen, "warm stage created");
    CHECK([warm.coverSourceName isEqualToString:@"measured"], "warm cover source is measured (got %s)", warm.coverSourceName.UTF8String);
    CHECK(CGRectEqualToRect(warm.endpoints.playerCoverRect, gMockPlayerCoverRect), "warm open flies to the measured cover");
    [warm tearDownCompleted:YES presenting:YES];
    spinRunLoop(1.2); // the defaults write lands a second later

    // Relaunch: this launch's memory is gone, the defaults are not. Spotify has laid out nothing yet.
    SGRMorphForgetRememberedCover(NO);
    gMockPlayerCoverRect = CGRectNull;
    gMockCoverScale = 1.0;
    overlay.frame = CGRectOffset(container.bounds, 0, 779.0);
    SGRMorphStage *coldPlaying = [[SGRMorphStage alloc] initWithContainer:container overlay:overlay barSnapshot:nil barSource:nil presenting:YES];
    CHECK(coldPlaying.coldOpen, "cold open detected");
    CHECK([coldPlaying.coverSourceName isEqualToString:@"persisted"], "cold cover source is persisted (got %s)", coldPlaying.coverSourceName.UTF8String);
    CGRect p = coldPlaying.endpoints.playerCoverRect;
    CHECK(fabs(p.origin.x - real.origin.x) < 1.0 && fabs(p.origin.y - real.origin.y) < 1.0 &&
          fabs(p.size.width - real.size.width) < 1.0, "playing cold open lands at {24, 168, 380} (got %.1f, %.1f, %.1f)",
          (double)p.origin.x, (double)p.origin.y, (double)p.size.width);
    [coldPlaying tearDownCompleted:NO presenting:YES];

    // Paused, again cold: now from this launch's memory, shrunk around the center to {54.4, 198.4, 319.2}.
    gMockCoverScale = 0.84;
    overlay.frame = CGRectOffset(container.bounds, 0, 779.0);
    SGRMorphStage *coldPaused = [[SGRMorphStage alloc] initWithContainer:container overlay:overlay barSnapshot:nil barSource:nil presenting:YES];
    CHECK([coldPaused.coverSourceName isEqualToString:@"cached"], "second cold cover source is cached (got %s)", coldPaused.coverSourceName.UTF8String);
    p = coldPaused.endpoints.playerCoverRect;
    CHECK_NEAR(p.origin.x, 54.4, 1e-3, "paused cold open x");
    CHECK_NEAR(p.origin.y, 198.4, 1e-3, "paused cold open y");
    CHECK_NEAR(p.size.width, 319.2, 1e-3, "paused cold open side");
    [coldPaused tearDownCompleted:NO presenting:YES];

    // Another screen (a safe top that differs) is not given this one's rect.
    container.safeAreaInsets = (UIEdgeInsets){ 59.0, 0.0, 34.0, 0.0 };
    overlay.frame = CGRectOffset(container.bounds, 0, 779.0);
    SGRMorphStage *other = [[SGRMorphStage alloc] initWithContainer:container overlay:overlay barSnapshot:nil barSource:nil presenting:YES];
    CHECK([other.coverSourceName isEqualToString:@"fallback"], "other screen falls back (got %s)", other.coverSourceName.UTF8String);
    [other tearDownCompleted:NO presenting:YES];

    // The lyrics' thumbnail is not kept as the cover.
    gMockCoverScale = 1.0;
    gMockPlayerCoverRect = CGRectMake(24, 120, 72, 72);
    overlay.frame = CGRectOffset(container.bounds, 0, 779.0);
    SGRMorphStage *thumb = [[SGRMorphStage alloc] initWithContainer:container overlay:overlay barSnapshot:nil barSource:nil presenting:YES];
    [thumb tearDownCompleted:YES presenting:YES];
    SGRMorphForgetRememberedCover(NO);
    gMockPlayerCoverRect = CGRectNull;
    overlay.frame = CGRectOffset(container.bounds, 0, 779.0);
    SGRMorphStage *afterThumb = [[SGRMorphStage alloc] initWithContainer:container overlay:overlay barSnapshot:nil barSource:nil presenting:YES];
    CHECK([afterThumb.coverSourceName isEqualToString:@"fallback"], "thumbnail not remembered (got %s)", afterThumb.coverSourceName.UTF8String);
    [afterThumb tearDownCompleted:NO presenting:YES];

    SGRMorphForgetRememberedCover(YES);
}

static void test_cover_shadow_paused_scale_and_linear_fade_lifecycle(void) {
    resetMockEnvironment(NO, NO);
    gMockCoverScale = 0.84;
    gMockPlayerCoverRect = SGRMorphFallbackPlayerCoverRect(CGRectMake(0, 0, 428, 926), 59.0, 0.84);

    UIWindow *container = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 428, 926)];
    UIView *overlay = [[UIView alloc] initWithFrame:container.bounds];
    [container addSubview:overlay];

    SGRMorphStage *stage = [[SGRMorphStage alloc] initWithContainer:container overlay:overlay barSnapshot:nil barSource:nil presenting:YES];
    CHECK(stage != nil, "paused cover stage created");
    CHECK_NEAR(stage.coverShadowView.bounds.size.width, gMockPlayerCoverRect.size.width, 1e-4, "paused shadow bounds width matches playerCoverRect");
    CHECK_NEAR(stage.coverShadowView.bounds.size.height, gMockPlayerCoverRect.size.height, 1e-4, "paused shadow bounds height matches playerCoverRect");
    CHECK_NEAR(stage.coverShadowView.layer.shadowOpacity, 0.12, 1e-4, "paused shadowOpacity matches PlayerArtwork (0.12)");
    CHECK_NEAR(stage.coverShadowView.layer.shadowRadius, 8.0, 1e-4, "paused shadowRadius matches PlayerArtwork (8.0)");
    CHECK_NEAR(stage.coverShadowView.layer.shadowOffset.height, 4.0, 1e-4, "paused shadowOffset.y matches PlayerArtwork (4.0)");

    SGRMorphFrameState s0 = SGRMorphEvaluateOpen(stage.endpoints, 0.0);
    [stage applyState:s0];
    CHECK_NEAR(stage.coverShadowView.alpha, 0.0, 1e-6, "paused shadow starts alpha 0");
    CGFloat expectedSx0 = gMockArtworkRect.size.width / gMockPlayerCoverRect.size.width;
    CHECK_NEAR(stage.coverShadowView.transform.a, expectedSx0, 1e-4, "paused shadow scales down to barArtwork at p=0");

    SGRMorphFrameState s1 = SGRMorphEvaluateOpen(stage.endpoints, 1.0);
    [stage applyState:s1];
    CHECK_NEAR(stage.coverShadowView.alpha, 1.0, 1e-6, "paused shadow ends alpha 1");
    CHECK_NEAR(stage.coverShadowView.transform.a, 1.0, 1e-4, "paused shadow transform == 1.0 at p=1");

    [stage prepareTopAnchoredClose];
    [stage applySheetSize:s0.sheetRect.size
             cornerRadius:s0.sheetCornerRadius
                coverSize:s0.coverRect.size
              coverRadius:s0.coverCornerRadius];
    CHECK_NEAR(stage.coverShadowView.transform.a, expectedSx0, 1e-4, "paused shadow scales back down to barArtwork on close");
    [stage tearDownCompleted:YES presenting:NO];
}

static void test_auto_open_from_interactive_upward_pull(void) {
    resetMockEnvironment(NO, NO);

    UIWindow *container = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 428, 926)];
    UIView *overlay = [[UIView alloc] initWithFrame:container.bounds];
    [container addSubview:overlay];
    MockTransitionContext *ctx = [MockTransitionContext new];
    ctx.containerView = container;

    UIViewPropertyAnimator *orig = [[UIViewPropertyAnimator alloc] initWithDuration:0.3 curve:UIViewAnimationCurveEaseInOut animations:nil];
    [orig pauseAnimation];
    [orig stopAnimation:NO];

    SGRMorphStage *stage = [[SGRMorphStage alloc] initWithContainer:container overlay:overlay barSnapshot:nil barSource:nil presenting:YES];
    CHECK(stage != nil, "auto-open stage created");
    SGRMorphAnimator *morph = [[SGRMorphAnimator alloc] initWithStage:stage presenting:YES originalAnimator:orig transitionContext:ctx];

    [morph startAutoOpenInteractive];
    CHECK(ctx.finishInteractiveCount == 1, "auto-open calls finishInteractiveTransition immediately");
    CHECK(morph.isRunning == YES && morph.state == UIViewAnimatingStateActive, "auto-open spring running immediately");

    // Subsequent upward scrub/cancel calls from Spotify's pan recognizer must be ignored.
    [morph setFractionComplete:0.12];
    [morph setReversed:YES];
    [morph continueAnimationWithTimingParameters:nil durationFactor:1.0];
    [morph stopAnimation:NO];
    CHECK(morph.isReversed == NO, "auto-open ignores setReversed:YES");
    CHECK(morph.finalized == NO, "auto-open ignores stopAnimation:NO");

    spinUntil(1.0, ^BOOL { return morph.finalized; });
    CHECK(morph.finalized == YES, "auto-open finalizes via visual settle");
    CHECK(stage.tornDown == YES, "auto-open tears down stage");
    CHECK(overlay.superview == container && overlay.alpha > 0.99, "auto-open leaves overlay visible in container");
    CHECK(orig.state == UIViewAnimatingStateInactive, "original animator finished at end");
}

static void test_compact_square_cover_and_lyrics_thumbnail_endpoints(void) {
    // 1. Compact 48pt card with rounded-square bar artwork (#581) and custom player cover radius (#578).
    resetMockEnvironment(YES, NO);
    gMockCardRect = CGRectMake(20, 780, 388, 48);
    gMockArtworkRect = CGRectNull; // exercise compact 48pt fallback geometry
    gMockBarArtworkCornerRadius = 6.5;
    gMockPlayerCoverRadius = 2.0; // square player cover option
    gMockCoverScale = 0.85;

    UIWindow *container = [[UIWindow alloc] initWithFrame:CGRectMake(0, 0, 428, 926)];
    UIView *overlay = [[UIView alloc] initWithFrame:container.bounds];
    [container addSubview:overlay];
    SGRMorphStage *stage = [[SGRMorphStage alloc] initWithContainer:container overlay:overlay barSnapshot:nil barSource:nil presenting:YES];
    CHECK(stage != nil, "compact square cover stage created");
    CHECK_NEAR(stage.endpoints.barArtworkRect.size.width, 32.0, 1e-4, "48pt fallback artwork side is 32pt");
    CHECK_NEAR(stage.endpoints.barArtworkRect.origin.x, gMockCardRect.origin.x + 14.0, 1e-4, "48pt fallback artwork leading is 14pt");
    CHECK_NEAR(stage.endpoints.barArtworkRadius, 6.5, 1e-4, "barArtworkRadius reads SGRNowPlayingArtworkCornerRadius");
    CHECK_NEAR(stage.endpoints.playerCoverRadius, 2.0 * 0.85, 1e-4, "playerCoverRadius uses SGRPlayerCoverRadius * coverScale");

    // Retarget from live bar picks up updated bar artwork shape too.
    gMockArtworkRect = CGRectMake(34, 788, 32, 32);
    gMockBarArtworkCornerRadius = -1.0; // switch to circle
    [stage retargetFromLiveBar];
    CHECK_NEAR(stage.endpoints.barArtworkRadius, 16.0, 1e-4, "retargetFromLiveBar reads updated SGRNowPlayingArtworkCornerRadius");
    [stage tearDownCompleted:YES presenting:YES];

    // 2. Lyrics-open morph targets lyrics thumbnail, hides thumb instead of cover, and respects thumb visibility.
    resetMockEnvironment(NO, NO);
    gMockBarArtworkCornerRadius = 6.5;
    gMockLyricsOpen = YES;
    gMockLyricsThumbRect = CGRectMake(24, 68, 72, 72);
    gMockLyricsThumbShown = YES;
    gMockMotionShowing = YES; // animated artwork behind lyrics must not hide visible lyrics thumbnail

    UIView *overlay2 = [[UIView alloc] initWithFrame:container.bounds];
    [container addSubview:overlay2];
    SGRMorphStage *lyricsStage = [[SGRMorphStage alloc] initWithContainer:container overlay:overlay2 barSnapshot:nil barSource:nil presenting:YES];
    CHECK(lyricsStage != nil, "lyrics-open stage created");
    CHECK_NEAR(lyricsStage.endpoints.playerCoverRect.size.width, 72.0, 1e-4, "lyrics-open flies to 72pt thumbnail");
    CHECK_NEAR(lyricsStage.endpoints.playerCoverRect.origin.y, 68.0, 1e-4, "lyrics-open thumbnail Y matches");
    CHECK_NEAR(lyricsStage.endpoints.playerCoverRadius, SGRRadiusCover, 1e-4, "lyrics-open cover radius is SGRRadiusCover");
    CHECK(lyricsStage.endpoints.animatedArtwork == NO, "visible lyrics thumbnail stays opaque even over animated artwork");
    CHECK(gMockLyricsThumbHidden == YES && gMockPlayerCoverHidden == NO, "lyrics-open hides lyrics thumb, not main cover");
    [lyricsStage tearDownCompleted:YES presenting:YES];
    CHECK(gMockLyricsThumbHidden == NO, "lyrics-open teardown restores lyrics thumb");

    // 3. Active player skin suppresses flown cover (animatedArtwork == YES) when lyrics are closed.
    resetMockEnvironment(NO, NO);
    gMockSkinShowing = YES;
    UIView *overlay3 = [[UIView alloc] initWithFrame:container.bounds];
    [container addSubview:overlay3];
    SGRMorphStage *skinStage = [[SGRMorphStage alloc] initWithContainer:container overlay:overlay3 barSnapshot:nil barSource:nil presenting:YES];
    CHECK(skinStage != nil && skinStage.endpoints.animatedArtwork == YES, "active player skin sets animatedArtwork == YES");
    [skinStage tearDownCompleted:YES presenting:YES];
}

int main(void) {
    @autoreleasepool {
        SGRMorphForgetRememberedCover(YES);
        test_tap_open_single_spring_and_cutoff();
        test_tap_close_dual_spring_gate();
        test_interactive_drag_down_velocity_and_cancel();
        test_interactive_drag_up_linear_and_handoff();
        test_rapid_reopen_and_reuse_idempotency();
        test_swipe_down_past_halfway_top_anchored_overshoot();
        test_compact_inline_crop_and_jam_isolation();
        test_cold_open_fallback_and_context_only_completion();
        test_cold_open_flies_to_remembered_cover();
        test_cover_shadow_paused_scale_and_linear_fade_lifecycle();
        test_auto_open_from_interactive_upward_pull();
        test_compact_square_cover_and_lyrics_thumbnail_endpoints();
        SGRMorphForgetRememberedCover(YES);
    }
    if (gFailures > 0) {
        fprintf(stderr, "ANIMATOR & STAGE TESTS FAILED: %d failure(s)\n", gFailures);
        return 1;
    }
    printf("ALL ANIMATOR & STAGE TESTS PASSED\n");
    return 0;
}
