#ifndef MOCK_UIKIT_H
#define MOCK_UIKIT_H

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <QuartzCore/QuartzCore.h>

NS_ASSUME_NONNULL_BEGIN

typedef struct UIEdgeInsets {
    CGFloat top, left, bottom, right;
} UIEdgeInsets;

static const UIEdgeInsets UIEdgeInsetsZero = {0, 0, 0, 0};
static const CGVector CGVectorZero = {0, 0};

typedef struct UIOffset {
    CGFloat horizontal, vertical;
} UIOffset;

typedef NS_OPTIONS(NSUInteger, UIViewAutoresizing) {
    UIViewAutoresizingNone                 = 0,
    UIViewAutoresizingFlexibleLeftMargin   = 1 << 0,
    UIViewAutoresizingFlexibleWidth        = 1 << 1,
    UIViewAutoresizingFlexibleRightMargin  = 1 << 2,
    UIViewAutoresizingFlexibleTopMargin    = 1 << 3,
    UIViewAutoresizingFlexibleHeight       = 1 << 4,
    UIViewAutoresizingFlexibleBottomMargin = 1 << 5
};

typedef NS_ENUM(NSInteger, UIViewContentMode) {
    UIViewContentModeScaleToFill = 0,
    UIViewContentModeScaleAspectFit,
    UIViewContentModeScaleAspectFill
};

typedef NS_ENUM(NSInteger, UIUserInterfaceStyle) {
    UIUserInterfaceStyleUnspecified = 0,
    UIUserInterfaceStyleLight = 1,
    UIUserInterfaceStyleDark = 2
};

typedef NS_ENUM(NSInteger, UIViewAnimationCurve) {
    UIViewAnimationCurveEaseInOut = 0,
    UIViewAnimationCurveEaseIn,
    UIViewAnimationCurveEaseOut,
    UIViewAnimationCurveLinear
};

typedef NS_OPTIONS(NSUInteger, UIViewAnimationOptions) {
    UIViewAnimationOptionLayoutSubviews = 1 << 0,
};

typedef NS_OPTIONS(NSUInteger, UIViewKeyframeAnimationOptions) {
    UIViewKeyframeAnimationOptionCalculationModeLinear = 0,
};

typedef NS_ENUM(NSInteger, UIViewAnimatingState) {
    UIViewAnimatingStateInactive = 0,
    UIViewAnimatingStateActive = 1,
    UIViewAnimatingStateStopped = 2
};

typedef NS_ENUM(NSInteger, UIViewAnimatingPosition) {
    UIViewAnimatingPositionEnd = 0,
    UIViewAnimatingPositionStart = 1,
    UIViewAnimatingPositionCurrent = 2
};

typedef NS_ENUM(NSInteger, UIBlurEffectStyle) {
    UIBlurEffectStyleDark = 2,
    UIBlurEffectStyleSystemChromeMaterialDark = 19
};

typedef NSString *UIFontTextStyle;
typedef CGFloat UIFontWeight;
typedef NSString *UIContentSizeCategory;

@interface UIFont : NSObject
@end

@interface UIColor : NSObject
@property (nonatomic, readonly) CGColorRef CGColor;
+ (instancetype)blackColor;
+ (instancetype)whiteColor;
+ (instancetype)clearColor;
+ (instancetype)colorWithRed:(CGFloat)red green:(CGFloat)green blue:(CGFloat)blue alpha:(CGFloat)alpha;
+ (instancetype)colorWithWhite:(CGFloat)white alpha:(CGFloat)alpha;
- (BOOL)getRed:(nullable CGFloat *)red green:(nullable CGFloat *)green blue:(nullable CGFloat *)blue alpha:(nullable CGFloat *)alpha;
@end

@interface UIBezierPath : NSObject
+ (instancetype)bezierPathWithRoundedRect:(CGRect)rect cornerRadius:(CGFloat)cornerRadius;
@property (nonatomic, readonly) CGPathRef CGPath;
@end

@interface UIImage : NSObject
@property (nonatomic, readonly, nullable) CGImageRef CGImage;
@property (nonatomic, readonly) CGSize size;
+ (instancetype)imageWithCGImage:(CGImageRef)cgImage;
- (instancetype)initWithCGImage:(CGImageRef)cgImage;
@end

@interface UIVisualEffect : NSObject <NSCopying>
@end

@interface UIBlurEffect : UIVisualEffect
+ (instancetype)effectWithStyle:(UIBlurEffectStyle)style;
@end

@interface UIGlassEffect : UIVisualEffect
+ (instancetype)effectWithStyle:(NSInteger)style;
@end

@interface UIResponder : NSObject
@property (nonatomic, readonly, nullable) UIResponder *nextResponder;
@end

@class UIWindow;

@interface UIView : UIResponder
- (instancetype)initWithFrame:(CGRect)frame;
@property (nonatomic) CGRect frame;
@property (nonatomic) CGRect bounds;
@property (nonatomic) CGPoint center;
@property (nonatomic) CGAffineTransform transform;
@property (nonatomic) CGFloat alpha;
@property (nonatomic, getter=isHidden) BOOL hidden;
@property (nonatomic) BOOL clipsToBounds;
@property (nonatomic) BOOL autoresizesSubviews;
@property (nonatomic, getter=isUserInteractionEnabled) BOOL userInteractionEnabled;
@property (nonatomic) UIViewAutoresizing autoresizingMask;
@property (nonatomic) UIViewContentMode contentMode;
@property (nonatomic) UIUserInterfaceStyle overrideUserInterfaceStyle;
@property (nonatomic) UIEdgeInsets safeAreaInsets;
@property (nonatomic, strong, nullable) UIColor *backgroundColor;
@property (nonatomic, readonly, strong) CALayer *layer;
@property (nonatomic, readonly, weak, nullable) UIView *superview;
@property (nonatomic, readonly, copy) NSArray<UIView *> *subviews;
@property (nonatomic, readonly, nullable) UIWindow *window;
@property (nonatomic) NSUInteger layoutCount;
- (void)addSubview:(UIView *)view;
- (void)insertSubview:(UIView *)view belowSubview:(UIView *)siblingSubview;
- (void)insertSubview:(UIView *)view atIndex:(NSInteger)index;
- (void)removeFromSuperview;
- (BOOL)isDescendantOfView:(UIView *)view;
- (CGRect)convertRect:(CGRect)rect fromView:(nullable UIView *)view;
- (void)setNeedsLayout;
- (void)layoutIfNeeded;
- (nullable UIView *)snapshotViewAfterScreenUpdates:(BOOL)afterUpdates;
- (nullable UIView *)resizableSnapshotViewFromRect:(CGRect)rect afterScreenUpdates:(BOOL)afterUpdates withCapInsets:(UIEdgeInsets)capInsets;
+ (void)animateKeyframesWithDuration:(NSTimeInterval)duration delay:(NSTimeInterval)delay options:(UIViewKeyframeAnimationOptions)options animations:(void (^)(void))animations completion:(void (^ _Nullable)(BOOL finished))completion;
+ (void)addKeyframeWithRelativeStartTime:(double)frameStartTime relativeDuration:(double)frameDuration animations:(void (^)(void))animations;
+ (void)performWithoutAnimation:(void (^)(void))actionsWithoutAnimation;
@end

@interface UIWindow : UIView
@end

@interface UIImageView : UIView
- (instancetype)initWithImage:(nullable UIImage *)image;
@property (nonatomic, strong, nullable) UIImage *image;
@end

@interface UIVisualEffectView : UIView
- (instancetype)initWithEffect:(nullable UIVisualEffect *)effect;
@property (nonatomic, copy, nullable) UIVisualEffect *effect;
@property (nonatomic, readonly, strong) UIView *contentView;
@end

@interface UIControl : UIView
@end

@interface UIStackView : UIView
@end

@interface UIAction : NSObject
@end

@interface UIScrollView : UIView
@end

@interface UISlider : UIView
@end

@interface UISwitch : UIView
@end

@interface UITabBar : UIView
@end

@interface UIPresentationController : NSObject
@end

@interface UIViewController : UIResponder
@property (nonatomic, strong) UIView *view;
@property (nonatomic, readonly, nullable) UIPresentationController *presentationController;
@end

@interface UIScreen : NSObject
+ (UIScreen *)mainScreen;
@end

@protocol UITimingCurveProvider <NSObject>
@end

@interface UICubicTimingParameters : NSObject <UITimingCurveProvider>
- (instancetype)initWithAnimationCurve:(UIViewAnimationCurve)curve;
@property (nonatomic, readonly) UIViewAnimationCurve animationCurve;
@end

@interface UISpringTimingParameters : NSObject <UITimingCurveProvider>
- (instancetype)initWithMass:(CGFloat)mass stiffness:(CGFloat)stiffness damping:(CGFloat)damping initialVelocity:(CGVector)velocity;
@property (nonatomic, readonly) CGFloat mass;
@property (nonatomic, readonly) CGFloat stiffness;
@property (nonatomic, readonly) CGFloat damping;
@property (nonatomic, readonly) CGVector initialVelocity;
@end

@interface UIViewPropertyAnimator : NSObject
- (instancetype)initWithDuration:(NSTimeInterval)duration timingParameters:(id<UITimingCurveProvider>)parameters;
- (instancetype)initWithDuration:(NSTimeInterval)duration curve:(UIViewAnimationCurve)curve animations:(void (^ _Nullable)(void))animations;
@property (nonatomic, readonly) NSTimeInterval duration;
@property (nonatomic, readonly) UIViewAnimatingState state;
@property (nonatomic, readonly, getter=isRunning) BOOL running;
@property (nonatomic, getter=isReversed) BOOL reversed;
@property (nonatomic) CGFloat fractionComplete;
@property (nonatomic, readonly, nullable) id<UITimingCurveProvider> timingParameters;
- (void)addAnimations:(void (^)(void))animation;
- (void)addCompletion:(void (^)(UIViewAnimatingPosition finalPosition))completion;
- (void)startAnimation;
- (void)startAnimationAfterDelay:(NSTimeInterval)delay;
- (void)pauseAnimation;
- (void)continueAnimationWithTimingParameters:(nullable id<UITimingCurveProvider>)parameters durationFactor:(CGFloat)durationFactor;
- (void)stopAnimation:(BOOL)withoutFinishing;
- (void)finishAnimationAtPosition:(UIViewAnimatingPosition)finalPosition;
@end

@protocol UIViewControllerContextTransitioning <NSObject>
@property (nonatomic, readonly) UIView *containerView;
- (void)completeTransition:(BOOL)didComplete;
- (void)updateInteractiveTransition:(CGFloat)percentComplete;
- (void)finishInteractiveTransition;
- (void)cancelInteractiveTransition;
@end

static inline BOOL UIAccessibilityIsVoiceOverRunning(void) { return NO; }
static inline BOOL UIAccessibilityIsSwitchControlRunning(void) { return NO; }

NS_ASSUME_NONNULL_END

#endif
