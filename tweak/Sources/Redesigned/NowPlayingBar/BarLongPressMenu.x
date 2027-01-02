// Long-press on the redesigned mini player opens the full player ⋯ menu (PlayerMenu.m).
// Gated behind SGRKeyBarLongPressMenu (off until enabled), applies live without restart.
// Rejects touches inside UIControl subviews (Play, Next, Connect, Like) and outside the
// track card (e.g. Jam strip or margins), so Spotify's buttons and tap-to-open stay intact.
#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "Shared/Haptics/Haptics.h"
#import "Shared/Player/PlayerEvents.h"
#import "Shared/Player/PlayerState.h"
#import "Redesigned/Kit/SGRBridges.h"
#import "Redesigned/NowPlayingBar/NowPlayingBar.h"
#import "Redesigned/Player/Player.h"

static char kHoldKey, kBarMenuAnchorKey;

BOOL SGRBarLongPressMenuEnabled(void) {
    return SGFlag(SGRKeyBarLongPressMenu, NO);
}

static BOOL isControlTouch(UIView *view, UIView *stop) {
    for (UIView *v = view; v && v != stop; v = v.superview) {
        if ([v isKindOfClass:UIControl.class]) return YES;
    }
    return NO;
}

@interface SGRBarLongPressTarget : NSObject <UIGestureRecognizerDelegate>
- (void)held:(UILongPressGestureRecognizer *)hold;
@end

@implementation SGRBarLongPressTarget

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    if (!SGRBarLongPressMenuEnabled()) return NO;
    if (SGPlayerIsOpen() || SGRPlayerIsTransitioning()) return NO;
    if (!SGURIString(SGPlayerState().track.URI).length) return NO;
    UIView *barView = gestureRecognizer.view;
    if (!barView || !touch.window) return NO;
    if (isControlTouch(touch.view, barView)) return NO;
    CGRect card = SGRNowPlayingCardFrameIn(touch.window, NULL);
    if (CGRectIsNull(card) || CGRectIsEmpty(card)) return NO;
    return CGRectContainsPoint(card, [touch locationInView:touch.window]);
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer
    shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)otherGestureRecognizer {
    return NO;
}

- (void)held:(UILongPressGestureRecognizer *)hold {
    if (hold.state != UIGestureRecognizerStateBegan) return;
    if (!SGRBarLongPressMenuEnabled() || SGPlayerIsOpen()) return;
    UIView *barView = hold.view;
    if (!barView.window) return;
    UIView *pane = SGRNowPlayingBarGlassPane();
    UIView *host = pane.superview ?: barView;
    CGRect card = pane ? pane.frame : barView.bounds;
    if (CGRectIsEmpty(card)) return;

    CGPoint pt = [hold locationInView:host];
    CGFloat inset = MIN(24.0, card.size.width / 2.0);
    CGFloat cx = MAX(CGRectGetMinX(card) + inset, MIN(CGRectGetMaxX(card) - inset, pt.x));
    CGFloat cy = CGRectGetMidY(card);

    UIView *anchor = objc_getAssociatedObject(host, &kBarMenuAnchorKey);
    if (!anchor) {
        anchor = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 44.0, 44.0)];
        anchor.userInteractionEnabled = NO;
        anchor.backgroundColor = UIColor.clearColor;
        anchor.isAccessibilityElement = NO;
        anchor.accessibilityElementsHidden = YES;
        objc_setAssociatedObject(host, &kBarMenuAnchorKey, anchor, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (anchor.superview != host) [host addSubview:anchor];
    anchor.bounds = CGRectMake(0, 0, 44.0, 44.0);
    anchor.center = CGPointMake(cx, cy);

    if (!SGBelowiOS26()) SGRNowPlayingBarPlumpReset();
    SGPlayFeedback(SGFeedbackGrab);
    SGRPlayerMenuOpenFromBar(anchor);
}

@end

static SGRBarLongPressTarget *barHoldTarget(void) {
    static SGRBarLongPressTarget *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [SGRBarLongPressTarget new]; });
    return shared;
}

%hook _TtC18NowPlaying_BarImpl27NowPlayingBarViewController
- (void)viewDidLayoutSubviews {
    %orig;
    UIView *view = ((UIViewController *)self).viewIfLoaded;
    if (!view || objc_getAssociatedObject(view, &kHoldKey)) return;
    UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc] initWithTarget:barHoldTarget() action:@selector(held:)];
    hold.minimumPressDuration = 0.4;
    hold.allowableMovement = 10.0;
    hold.cancelsTouchesInView = YES;
    hold.delegate = barHoldTarget();
    [view addGestureRecognizer:hold];
    objc_setAssociatedObject(view, &kHoldKey, hold, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    SGRequireClasses(@[@"_TtC18NowPlaying_BarImpl27NowPlayingBarViewController"]);
}
