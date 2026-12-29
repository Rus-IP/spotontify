#import <UIKit/UIKit.h>

@class SGRMorphStage;

NS_ASSUME_NONNULL_BEGIN

// Coordinator subclass of UIViewPropertyAnimator that replaces Spotify's CompactOverlayTransition
// animator, driving Apple Music open/close/interactive/cancel springs natively on the render server.
@interface SGRMorphAnimator : UIViewPropertyAnimator

- (instancetype)initWithStage:(SGRMorphStage *)stage
                   presenting:(BOOL)presenting
             originalAnimator:(nullable UIViewPropertyAnimator *)originalAnimator
            transitionContext:(nullable id<UIViewControllerContextTransitioning>)context;

- (void)startAutoOpenInteractive;
- (void)invalidateForReuse;

@property (nonatomic, readonly) BOOL finalized;
@property (nonatomic, readonly, weak, nullable) id<UIViewControllerContextTransitioning> transitionContext;

@end

NS_ASSUME_NONNULL_END
