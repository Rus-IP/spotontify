// Touch-down Liquid Glass plump feedback on the redesigned iOS 26 now playing bar (#146):
// touching down on the card itself (not on Play/Pause, Connect, or Add controls) springs
// the card container outward slightly and fades in a subtle inner specular rim on the glass
// pane, preserving any inline minimized translation (`tx`/`ty`).
//
// Observes UIWindow's existing touch events rather than attaching a competing gesture
// recognizer (matching LegacyNowPlayingTouch.x), so Spotify's own tap/swipe recognizers
// stay untouched.
#import <QuartzCore/QuartzCore.h>
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRTokens.h"
#import "Redesigned/NowPlayingBar/NowPlayingBar.h"
#import "Redesigned/Player/Morph/SGRMorphSpec.h"

static char kPlumpRimKey;
static NSHashTable<UITouch *> *sg_plumpTouches;
static BOOL sg_plumped;
static __weak UIView *sg_plumpedHost;
static __weak UIView *sg_plumpedPane;

static UIView *rimViewForPane(UIView *pane, CGFloat cornerRadius, CGRect card) {
    if (!pane) return nil;
    UIView *rimHost = [pane isKindOfClass:UIVisualEffectView.class]
        ? ((UIVisualEffectView *)pane).contentView
        : pane;
    UIView *rim = objc_getAssociatedObject(pane, &kPlumpRimKey);
    if (!rim) {
        rim = [[UIView alloc] initWithFrame:rimHost.bounds];
        rim.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        rim.userInteractionEnabled = NO;
        rim.backgroundColor = UIColor.clearColor;
        rim.alpha = 0.0;
        rim.layer.cornerCurve = kCACornerCurveContinuous;
        rim.layer.borderColor = UIColor.whiteColor.CGColor;
        CGFloat scale = rimHost.window.screen.scale;
        if (scale <= 0.0) scale = rimHost.traitCollection.displayScale;
        if (scale <= 0.0) scale = 2.0;
        rim.layer.borderWidth = 1.0 / scale;
        objc_setAssociatedObject(pane, &kPlumpRimKey, rim, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (rim.superview != rimHost) {
        rim.frame = rimHost.bounds;
        [rimHost addSubview:rim];
    }
    rim.layer.cornerCurve = (cornerRadius >= card.size.height * 0.5 - 0.5)
        ? kCACornerCurveCircular
        : kCACornerCurveContinuous;
    rim.layer.cornerRadius = cornerRadius;
    return rim;
}

static BOOL isControlHit(UIView *hit, UIView *barHost) {
    for (UIView *v = hit; v && v != barHost; v = v.superview) {
        if ([v isKindOfClass:UIControl.class]) return YES;
    }
    return NO;
}

static void resetPlump(BOOL animated) {
    [sg_plumpTouches removeAllObjects];
    if (animated && !sg_plumped && !sg_plumpedHost && !sg_plumpedPane) return;
    sg_plumped = NO;
    UIView *pane = sg_plumpedPane ?: SGRNowPlayingBarGlassPane();
    UIView *host = sg_plumpedHost ?: pane.superview;
    sg_plumpedHost = nil;
    sg_plumpedPane = nil;
    if (!host && !pane) return;
    UIView *rim = pane ? objc_getAssociatedObject(pane, &kPlumpRimKey) : nil;

    void (^applyRest)(void) = ^{
        if (host) {
            CGAffineTransform t = host.transform;
            t.a = 1.0;
            t.d = 1.0;
            host.transform = t;
        }
        if (rim) rim.alpha = 0.0;
    };

    if (animated) {
        [UIView animateWithDuration:0.22
                              delay:0.0
             usingSpringWithDamping:0.85
              initialSpringVelocity:0.0
                            options:(UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction)
                         animations:applyRest
                         completion:nil];
    } else {
        for (NSString *key in [host.layer.animationKeys copy]) {
            if ([key hasPrefix:@"transform"]) {
                [host.layer removeAnimationForKey:key];
            }
        }
        [rim.layer removeAllAnimations];
        [UIView performWithoutAnimation:applyRest];
    }
}

static void applyPlump(UIView *pane, UIView *host, CGRect card, CGFloat cardRadius) {
    if (!pane || !host) return;
    if (sg_plumpedHost && sg_plumpedHost != host) {
        resetPlump(NO);
    }
    sg_plumped = YES;
    sg_plumpedHost = host;
    sg_plumpedPane = pane;

    CGFloat sx = SGRMorphPlumpScaleX(card.size.width);
    CGFloat sy = kSGRMorphPlumpScaleY;
    UIView *rim = rimViewForPane(pane, cardRadius, card);

    [UIView animateWithDuration:0.22
                          delay:0.0
         usingSpringWithDamping:0.85
          initialSpringVelocity:0.0
                        options:(UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction)
                     animations:^{
        // Mutate only scale components so NowPlayingBar.x's inline ty translation is preserved.
        CGAffineTransform t = host.transform;
        t.a = sx;
        t.d = sy;
        host.transform = t;
        rim.alpha = kSGRMorphPlumpRimAlpha;
    } completion:nil];
}

void SGRNowPlayingBarPlumpReset(void) {
    resetPlump(NO);
}

%hook UIWindow
- (void)sendEvent:(UIEvent *)event {
    if (event.type == UIEventTypeTouches) {
        if (!sg_plumpTouches) sg_plumpTouches = [NSHashTable weakObjectsHashTable];
        for (UITouch *touch in event.allTouches) {
            if (touch.window != (UIWindow *)self) continue;
            if (touch.phase == UITouchPhaseBegan) {
                if (SGRReduceMotion()) continue;
                CGFloat cardRadius = 0.0;
                CGRect card = SGRNowPlayingCardFrameIn((UIView *)self, &cardRadius);
                if (CGRectIsNull(card) || CGRectIsEmpty(card)) continue;
                UIView *pane = SGRNowPlayingBarGlassPane();
                UIView *host = pane.superview;
                if (!pane || !host) continue;
                CGPoint pt = [touch locationInView:(UIView *)self];
                if (!CGRectContainsPoint(card, pt)) continue;
                UIView *hit = touch.view ?: [(UIWindow *)self hitTest:pt withEvent:event];
                if (!hit || ![hit isDescendantOfView:host]) continue;
                if (isControlHit(hit, host)) continue;
                [sg_plumpTouches addObject:touch];
                applyPlump(pane, host, card, cardRadius);
            } else if (touch.phase == UITouchPhaseMoved) {
                if (![sg_plumpTouches containsObject:touch]) continue;
                CGRect card = SGRNowPlayingCardFrameIn((UIView *)self, NULL);
                CGPoint pt = [touch locationInView:(UIView *)self];
                if (CGRectIsNull(card) || !CGRectContainsPoint(CGRectInset(card, -16.0, -16.0), pt)) {
                    [sg_plumpTouches removeObject:touch];
                    if (sg_plumpTouches.allObjects.count == 0) resetPlump(YES);
                }
            } else if (touch.phase == UITouchPhaseEnded || touch.phase == UITouchPhaseCancelled) {
                if (![sg_plumpTouches containsObject:touch]) continue;
                [sg_plumpTouches removeObject:touch];
                if (sg_plumpTouches.allObjects.count == 0) resetPlump(YES);
            }
        }
    }
    %orig;
}
%end

%ctor {
    if (!SGRedesignedUI() || SGBelowiOS26()) return;
    %init;
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillResignActiveNotification
                                                    object:nil
                                                     queue:nil
                                                usingBlock:^(__unused NSNotification *note) {
        dispatch_async(dispatch_get_main_queue(), ^{
            resetPlump(YES);
        });
    }];
}
