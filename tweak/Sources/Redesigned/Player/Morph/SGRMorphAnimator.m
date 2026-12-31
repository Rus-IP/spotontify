#import "Redesigned/Player/Morph/SGRMorphAnimator.h"
#import "Redesigned/Player/Morph/SGRMorphStage.h"
#import "Redesigned/Player/Morph/SGRMorphSpec.h"
#import <TargetConditionals.h>
#import <math.h>

// How long what a cold open could not show at first (the player's field, then its header, title and controls) takes
// to fade in once it is there.
static const NSTimeInterval kSGRMorphColdFade = 0.20;
static const NSTimeInterval kSGRMorphColdHoldCap = 0.45;

#if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
#import "Core/SGLog.h"
#import "Redesigned/Kit/SGRField.h"
#import "Redesigned/Player/Player.h"

// Runs `step` on the main queue after `delay`, then every `interval` while it answers YES, at most `times` times.
static void SGRMorphPollUntil(NSTimeInterval delay, NSTimeInterval interval, NSInteger times, BOOL (^step)(void)) {
    if (times <= 0 || !step) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (step()) SGRMorphPollUntil(interval, interval, times - 1, step);
    });
}

static const NSTimeInterval kSGRMorphColdBackdropFade = 0.18;
// How long a paused interactive close may sit with no scrub updates and no active touch gesture before the
// watchdog recovers it so a lost pan/cancel never freezes the app behind UITransitionView.
static const NSTimeInterval kSGRMorphStallIdleSec = 1.2;

static BOOL SGRMorphHasActiveGestureInView(UIView *view) {
    if (!view) return NO;
    for (UIGestureRecognizer *gr in view.gestureRecognizers) {
        UIGestureRecognizerState st = gr.state;
        if (st == UIGestureRecognizerStateBegan || st == UIGestureRecognizerStateChanged) return YES;
    }
    for (UIView *sub in view.subviews) {
        if (SGRMorphHasActiveGestureInView(sub)) return YES;
    }
    return NO;
}

static BOOL SGRMorphHasActiveGesture(SGRMorphStage *stage) {
    UIView *root = stage.sheetPositionHost.window ?: stage.overlayView.window ?: stage.sheetPositionHost.superview;
    return SGRMorphHasActiveGestureInView(root);
}
#endif

@implementation SGRMorphAnimator {
    SGRMorphStage *_stage;
    UIViewPropertyAnimator *_originalAnimator;
    __weak id<UIViewControllerContextTransitioning> _transitionContext;
    UIViewPropertyAnimator *_openAnimator;
    UIViewPropertyAnimator *_sizeAnimator;
    UIViewPropertyAnimator *_positionAnimator;
    UIViewPropertyAnimator *_scrubAnimator;
    UIViewPropertyAnimator *_backdropFadeAnimator;
    NSMutableArray<UIViewPropertyAnimator *> *_fadeAnimators;
    NSMutableArray<void (^)(UIViewAnimatingPosition)> *_completions;

    BOOL _presenting;
    BOOL _interactive;
    BOOL _autoOpeningInteractive;
    BOOL _reversed;
    BOOL _running;
    UIViewAnimatingState _state;
    CGFloat _fractionComplete;
    NSUInteger _generation;

    BOOL _hasLastFraction;
    CGFloat _lastFraction;
    // When the last fade a cold open started in flight ends (system uptime); the open is not torn down before it,
    // so the teardown never puts up at once what was still fading in. 0 when none.
    NSTimeInterval _coldFadesEnd;
    NSInteger _pendingColdFades;
    BOOL _coldTeardownHeld;
    NSTimeInterval _lastTimestamp;
    NSTimeInterval _lastInteractionUptime;
    CGFloat _smoothedVelocityPtPerSec;
}

- (instancetype)initWithStage:(SGRMorphStage *)stage
                   presenting:(BOOL)presenting
             originalAnimator:(nullable UIViewPropertyAnimator *)originalAnimator
            transitionContext:(nullable id<UIViewControllerContextTransitioning>)context {
    self = [super initWithDuration:0.3 curve:UIViewAnimationCurveLinear animations:nil];
    if (!self) return nil;

    _stage = stage;
    _presenting = presenting;
    _originalAnimator = originalAnimator;
    _transitionContext = context;
    _fadeAnimators = [NSMutableArray array];
    _completions = [NSMutableArray array];
    _state = UIViewAnimatingStateInactive;
    _running = NO;
    _reversed = NO;
    _fractionComplete = 0.0;
    return self;
}

- (UIViewAnimatingState)state {
    return _state;
}

- (BOOL)isRunning {
    return _running;
}

- (BOOL)isReversed {
    return _reversed;
}

- (void)setReversed:(BOOL)reversed {
    if (_autoOpeningInteractive) return;
    _reversed = reversed;
}

- (CGFloat)fractionComplete {
    return _fractionComplete;
}

- (void)setFractionComplete:(CGFloat)fractionComplete {
    if (_finalized || _autoOpeningInteractive) return;
    CGFloat f = isfinite(fractionComplete) ? fmax(0.0, fmin(1.0, fractionComplete)) : 0.0;

    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    CGFloat dragDistance = fmax(1.0, _stage.endpoints.cardRect.origin.y - _stage.endpoints.containerBounds.origin.y);
    if (_hasLastFraction) {
        NSTimeInterval dt = now - _lastTimestamp;
        if (dt > 1e-4 && dt < 0.25) {
            CGFloat instV = ((f - _lastFraction) * dragDistance) / dt;
            _smoothedVelocityPtPerSec = (_smoothedVelocityPtPerSec == 0.0)
                ? instV
                : (0.65 * instV + 0.35 * _smoothedVelocityPtPerSec);
        } else if (dt >= 0.25) {
            _smoothedVelocityPtPerSec = 0.0;
        }
    }
    _lastFraction = f;
    _lastTimestamp = now;
    _lastInteractionUptime = now;
    _hasLastFraction = YES;

    _fractionComplete = f;
    if (_scrubAnimator) {
        _scrubAnimator.fractionComplete = f;
    }
}

- (void)addCompletion:(void (^)(UIViewAnimatingPosition finalPosition))completion {
    if (!completion || _finalized) return;
    [_completions addObject:[completion copy]];
}

- (void)startAnimation {
    if (_finalized || _state == UIViewAnimatingStateStopped) return;

    if (_interactive && _scrubAnimator) {
        [self continueAnimationWithTimingParameters:nil durationFactor:1.0];
        return;
    }

    _state = UIViewAnimatingStateActive;
    _running = YES;

    if (_presenting) {
        SGRMorphFrameState s0 = SGRMorphEvaluateOpen(_stage.endpoints, 0.0);
        s0.glassActive = YES;
        [_stage applyState:s0];
        [self _launchOpenSpringFromP:0.0];
    } else {
        [_stage retargetFromLiveBar];
        SGRMorphFrameState sStart = SGRMorphEvaluateOpen(_stage.endpoints, 1.0);
        sStart.glassActive = YES;
        [_stage applyState:sStart];
        [self _launchCloseDualSpringsWithVelocity:0.0];
    }
}

- (void)startAutoOpenInteractive {
    if (_finalized || _state == UIViewAnimatingStateStopped || !_presenting) return;
    _autoOpeningInteractive = YES;
    _interactive = NO;
    _state = UIViewAnimatingStateActive;
    _running = YES;

    id<UIViewControllerContextTransitioning> ctx = _transitionContext;
    if (ctx && [ctx respondsToSelector:@selector(finishInteractiveTransition)]) {
        [ctx finishInteractiveTransition];
    }

    SGRMorphFrameState s0 = SGRMorphEvaluateOpen(_stage.endpoints, 0.0);
    s0.glassActive = YES;
    [_stage applyState:s0];
    [self _launchOpenSpringFromP:0.0];
}

- (void)pauseAnimation {
    if (_finalized || _autoOpeningInteractive || _state == UIViewAnimatingStateStopped) return;

    _interactive = YES;
    _state = UIViewAnimatingStateActive;
    _running = NO;
    _hasLastFraction = NO;
    _lastInteractionUptime = NSProcessInfo.processInfo.systemUptime;
    _smoothedVelocityPtPerSec = 0.0;

    if (_scrubAnimator) return;
    [self _stopChildAnimators];

    SGRMorphEndpoints ep = _stage.endpoints;
    if (_presenting) {
        SGRMorphFrameState s0 = SGRMorphEvaluateOpen(ep, 0.0);
        s0.glassActive = YES;
        [_stage applyState:s0];

        SGRMorphFrameState s1 = SGRMorphEvaluateOpen(ep, 1.0);
        CGRect s1Local = CGRectOffset(s1.sheetRect, -ep.containerBounds.origin.x, -ep.containerBounds.origin.y);
        SGRMorphStage *stage = _stage;
        _scrubAnimator = [[UIViewPropertyAnimator alloc] initWithDuration:1.0 curve:UIViewAnimationCurveLinear animations:^{
            [stage applySheetFrame:s1Local cornerRadius:s1.sheetCornerRadius];
            stage.playerContentView.transform = CGAffineTransformIdentity;
            [stage applyHeaderProxiesToEnd];
            stage.coverView.frame = s1.coverRect;
            stage.coverView.layer.cornerRadius = s1.coverCornerRadius;
            [stage syncCoverShadowToFrame:s1.coverRect];
            stage.scrimView.alpha = s1.scrimAlpha;

            [UIView animateKeyframesWithDuration:0.0 delay:0.0 options:0 animations:^{
                SGRMorphWindow barW = SGRMorphOpenBarWindow();
                [UIView addKeyframeWithRelativeStartTime:barW.start
                                        relativeDuration:(barW.end - barW.start)
                                              animations:^{
                    stage.barContentView.alpha = 0.0;
                }];
                SGRMorphWindow bdW = SGRMorphOpenBackdropWindow();
                [UIView addKeyframeWithRelativeStartTime:bdW.start
                                        relativeDuration:(bdW.end - bdW.start)
                                              animations:^{
                    stage.backdropFillView.alpha = 1.0;
                    [stage setRimAlpha:0.0];
                }];
                if (stage.backdropAboveOverlay) {
                    // Flip overlay to full alpha=1.0 behind opaque backdropFillView, then fade
                    // backdropFillView away so header UIGlassEffect buttons are never alpha-faded.
                    CGFloat flipStart = fmax(bdW.start, bdW.end - 0.01);
                    [UIView addKeyframeWithRelativeStartTime:flipStart
                                            relativeDuration:(bdW.end - flipStart)
                                                  animations:^{
                        stage.playerContentView.alpha = 1.0;
                    }];
                    CGFloat revealEnd = 0.99;
                    [UIView addKeyframeWithRelativeStartTime:bdW.end
                                            relativeDuration:fmax(0.01, revealEnd - bdW.end)
                                                  animations:^{
                        stage.backdropFillView.alpha = 0.0;
                    }];
                } else {
                    SGRMorphWindow plW = SGRMorphOpenPlayerWindow();
                    [UIView addKeyframeWithRelativeStartTime:plW.start
                                            relativeDuration:(plW.end - plW.start)
                                                  animations:^{
                        stage.playerContentView.alpha = 1.0;
                    }];
                }
                if (ep.hasJamStrip) {
                    SGRMorphWindow jamW = SGRMorphOpenJamWindow();
                    [UIView addKeyframeWithRelativeStartTime:jamW.start
                                            relativeDuration:(jamW.end - jamW.start)
                                                  animations:^{
                        stage.jamStripView.alpha = 0.0;
                    }];
                }
                if (ep.animatedArtwork) {
                    SGRMorphWindow animW = SGRMorphOpenAnimatedCoverWindow();
                    [UIView addKeyframeWithRelativeStartTime:animW.start
                                            relativeDuration:(animW.end - animW.start)
                                                  animations:^{
                        stage.coverView.alpha = 0.0;
                    }];
                } else {
                    SGRMorphWindow shW = SGRMorphOpenCoverShadowWindow();
                    [UIView addKeyframeWithRelativeStartTime:shW.start
                                            relativeDuration:(shW.end - shW.start)
                                                  animations:^{
                        stage.coverShadowView.alpha = 1.0;
                    }];
                }
            } completion:nil];
        }];
    } else {
        [_stage retargetFromLiveBar];
        ep = _stage.endpoints;
        SGRMorphFrameState d0 = SGRMorphEvaluateDragDown(ep, 0.0);
        d0.glassActive = YES;
        [_stage applyState:d0];

        SGRMorphFrameState d1 = SGRMorphEvaluateDragDown(ep, 1.0);
        CGRect d1Local = CGRectOffset(d1.sheetRect, -ep.containerBounds.origin.x, -ep.containerBounds.origin.y);
        SGRMorphStage *stage = _stage;
        _scrubAnimator = [[UIViewPropertyAnimator alloc] initWithDuration:1.0 curve:UIViewAnimationCurveLinear animations:^{
            stage.sheetView.frame = d1Local;

            [UIView animateKeyframesWithDuration:0.0 delay:0.0 options:0 animations:^{
                [UIView addKeyframeWithRelativeStartTime:0.0
                                        relativeDuration:0.30
                                              animations:^{
                    [stage applyCornerRadius:kSGRMorphDragCornerRadius];
                }];
                [UIView addKeyframeWithRelativeStartTime:0.0
                                        relativeDuration:0.50
                                              animations:^{
                    stage.scrimView.alpha = kSGRMorphDragScrimMinAlpha;
                }];
            } completion:nil];
        }];
    }

    [_scrubAnimator pauseAnimation];
    _scrubAnimator.fractionComplete = _fractionComplete;

    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    if (!_presenting) {
        NSUInteger watchGen = _generation;
        __weak typeof(self) weakSelf = self;
        SGRMorphPollUntil(0.25, 0.25, 120, ^BOOL{
            __strong typeof(self) s = weakSelf;
            if (!s || s->_finalized || s->_generation != watchGen || !s->_interactive || s->_running) return NO;
            id<UIViewControllerContextTransitioning> ctx = s->_transitionContext;
            BOOL ctxInteractive = ctx && (![ctx respondsToSelector:@selector(isInteractive)] || ctx.isInteractive);
            if (!ctxInteractive) {
                BOOL rev = ctx && [ctx respondsToSelector:@selector(transitionWasCancelled)]
                    ? ctx.transitionWasCancelled
                    : (s->_fractionComplete < 0.25);
                SGLog(@"[diag:c5-morph] watchdog: paused close lost interactive context (ctx=%d cancel=%d f=%.2f) -> continuing rev=%d",
                      ctx != nil, rev, s->_fractionComplete, rev);
                s->_reversed = rev;
                [s continueAnimationWithTimingParameters:nil durationFactor:1.0];
                return NO;
            }
            NSTimeInterval idle = NSProcessInfo.processInfo.systemUptime - s->_lastInteractionUptime;
            if (idle >= kSGRMorphStallIdleSec && !SGRMorphHasActiveGesture(s->_stage)) {
                BOOL rev = (s->_fractionComplete < 0.25);
                SGLog(@"[diag:c5-morph] watchdog: orphaned paused close idle=%.2fs f=%.2f -> recovering rev=%d",
                      idle, s->_fractionComplete, rev);
                s->_reversed = rev;
                if (rev && [ctx respondsToSelector:@selector(cancelInteractiveTransition)]) {
                    [ctx cancelInteractiveTransition];
                } else if (!rev && [ctx respondsToSelector:@selector(finishInteractiveTransition)]) {
                    [ctx finishInteractiveTransition];
                }
                [s continueAnimationWithTimingParameters:nil durationFactor:1.0];
                return NO;
            }
            return YES;
        });
    }
    #endif
}

- (void)continueAnimationWithTimingParameters:(nullable id<UITimingCurveProvider>)parameters
                               durationFactor:(CGFloat)durationFactor {
    (void)parameters;
    (void)durationFactor;
    if (_finalized || _autoOpeningInteractive || _state == UIViewAnimatingStateStopped) return;

    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    if (!_presenting) {
        SGRMorphDiagLogPhase([NSString stringWithFormat:@"continueAnim pres=0 rev=%d f=%.2f",
                              _reversed, _scrubAnimator ? _scrubAnimator.fractionComplete : _fractionComplete],
                             _stage.overlayView);
    }
    #endif

    CGFloat p = _scrubAnimator ? _scrubAnimator.fractionComplete : _fractionComplete;
    p = isfinite(p) ? fmax(0.0, fmin(1.0, p)) : 0.0;

    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    if (_hasLastFraction && (now - _lastTimestamp) > 0.12) {
        _smoothedVelocityPtPerSec = 0.0;
    }

    if (_scrubAnimator) {
        [_scrubAnimator stopAnimation:YES];
        _scrubAnimator = nil;
    }

    _state = UIViewAnimatingStateActive;
    _running = YES;

    SGRMorphEndpoints ep = _stage.endpoints;
    if (_presenting) {
        SGRMorphFrameState s = SGRMorphEvaluateOpen(ep, p);
        s.glassActive = YES;
        [_stage applyState:s];
        if (_reversed) {
            [self _launchCancelSpringToOpen:NO];
        } else {
            [self _launchOpenSpringFromP:p];
        }
    } else {
        SGRMorphFrameState d = SGRMorphEvaluateDragDown(ep, p);
        d.glassActive = YES;
        [_stage applyState:d];
        if (_reversed) {
            [self _launchCancelSpringToOpen:YES];
        } else {
            [_stage retargetFromLiveBar];
            [_stage setGlassEnabled:YES];
            [self _launchCloseDualSpringsWithVelocity:_smoothedVelocityPtPerSec];
        }
    }
}

- (void)stopAnimation:(BOOL)withoutFinishing {
    if (_autoOpeningInteractive && !withoutFinishing) return;
    _generation++;
    [self _stopChildAnimators];
    _running = NO;
    if (withoutFinishing) {
        _state = UIViewAnimatingStateInactive;
        if (!_finalized) {
            _finalized = YES;
            [_stage tearDownCompleted:NO presenting:_presenting];
            [_completions removeAllObjects];
        }
        UIViewPropertyAnimator *orig = _originalAnimator;
        _originalAnimator = nil;
        _transitionContext = nil;
        if (orig) {
            if (orig.state == UIViewAnimatingStateActive) {
                [orig stopAnimation:YES];
            } else if (orig.state == UIViewAnimatingStateStopped) {
                [orig finishAnimationAtPosition:UIViewAnimatingPositionStart];
            }
        }
    } else {
        _state = UIViewAnimatingStateStopped;
    }
}

- (void)finishAnimationAtPosition:(UIViewAnimatingPosition)finalPosition {
    BOOL completed = (finalPosition == UIViewAnimatingPositionEnd);
    [self _finalizeWithCompleted:completed];
}

- (void)invalidateForReuse {
    if (_finalized) return;
    [self _finalizeWithCompleted:NO];
}

#pragma mark - Private Spring Launchers & Finalization

- (nullable UIViewPropertyAnimator *)_launchAlphaFadeWithDelay:(NSTimeInterval)delay
                                                      duration:(NSTimeInterval)duration
                                                         curve:(UIViewAnimationCurve)curve
                                                    animations:(void (^)(void))animations {
    if (!animations) return nil;
    NSTimeInterval d = (isfinite(delay) && delay > 0.0) ? delay : 0.0;
    NSTimeInterval dur = (isfinite(duration) && duration > 0.0) ? duration : 0.0;
    if (dur <= 0.001 && d <= 0.001) {
        animations();
        return nil;
    }
    UIViewPropertyAnimator *anim = [[UIViewPropertyAnimator alloc] initWithDuration:MAX(0.01, dur)
                                                                              curve:curve
                                                                         animations:animations];
    [_fadeAnimators addObject:anim];
    if (d > 0.001) {
        [anim startAnimationAfterDelay:d];
    } else {
        [anim startAnimation];
    }
    return anim;
}

- (nullable UIViewPropertyAnimator *)_launchLinearAlphaFadeWithDelay:(NSTimeInterval)delay
                                                            duration:(NSTimeInterval)duration
                                                          animations:(void (^)(void))animations {
    return [self _launchAlphaFadeWithDelay:delay
                                  duration:duration
                                     curve:UIViewAnimationCurveLinear
                                animations:animations];
}

- (void)_launchLinearAlphaFadeOnView:(UIView *)view
                             toAlpha:(CGFloat)target
                               delay:(NSTimeInterval)delay
                            duration:(NSTimeInterval)duration {
    if (!view) return;
    [self _launchLinearAlphaFadeWithDelay:delay duration:duration animations:^{
        view.alpha = target;
    }];
}

- (nullable UIViewPropertyAnimator *)_launchOpenLinearWindow:(SGRMorphWindow)spatialWindow
                                                       fromP:(CGFloat)fromP
                                                      spring:(SGRMorphSpringParams)spring
                                                  animations:(void (^)(void))animations {
    if (fromP >= spatialWindow.end) {
        return [self _launchLinearAlphaFadeWithDelay:0.0 duration:0.0 animations:animations];
    }
    SGRMorphWindow rem = SGRMorphRemainingOpenWindow(spatialWindow, fromP);
    NSTimeInterval tStart = SGRMorphSpringTimeForProgress(spring, rem.start);
    NSTimeInterval tEnd = SGRMorphSpringTimeForProgress(spring, rem.end);
    return [self _launchLinearAlphaFadeWithDelay:tStart
                                        duration:fmax(0.0, tEnd - tStart)
                                      animations:animations];
}

- (void)_launchOpenSpringFromP:(CGFloat)fromP {
    SGRMorphSpringParams spring = SGRMorphOpenSpring();
    UISpringTimingParameters *timing = [[UISpringTimingParameters alloc] initWithMass:1.0
                                                                            stiffness:spring.stiffness
                                                                              damping:spring.damping
                                                                      initialVelocity:CGVectorMake(0.0, 0.0)];
    _openAnimator = [[UIViewPropertyAnimator alloc] initWithDuration:0.0 timingParameters:timing];

    SGRMorphEndpoints ep = _stage.endpoints;
    SGRMorphFrameState s1 = SGRMorphEvaluateOpen(ep, 1.0);
    CGRect s1Local = CGRectOffset(s1.sheetRect, -ep.containerBounds.origin.x, -ep.containerBounds.origin.y);
    SGRMorphStage *stage = _stage;

    [_openAnimator addAnimations:^{
        [stage applySheetFrame:s1Local cornerRadius:s1.sheetCornerRadius];
        stage.playerContentView.transform = CGAffineTransformIdentity;
        [stage applyHeaderProxiesToEnd];
        stage.coverView.frame = s1.coverRect;
        stage.coverView.layer.cornerRadius = s1.coverCornerRadius;
        [stage syncCoverShadowToFrame:s1.coverRect];
    }];

    NSUInteger gen = ++_generation;
    __weak typeof(self) weakSelf = self;

    _coldFadesEnd = 0.0;
    _pendingColdFades = 0;
    _coldTeardownHeld = NO;
    [_openAnimator addCompletion:^(__unused UIViewAnimatingPosition pos) {
        __strong typeof(self) s = weakSelf;
        if (!s || s->_generation != gen || s->_finalized) return;
        [s _finishOpenAfterColdFades];
    }];

    [_openAnimator startAnimation];

    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    __block BOOL revealedColdOverlay = !stage.coldOpen;
    NSTimeInterval openStartUptime = NSProcessInfo.processInfo.systemUptime;
    NSTimeInterval coldMinRevealDelay = SGRMorphSpringTimeForProgress(
        spring, SGRMorphRemainingOpenWindow(SGRMorphOpenPlayerWindow(), fromP).start);
    void (^recheckCover)(void) = ^{
        __strong typeof(self) s = weakSelf;
        if (!s || s->_generation != gen || s->_finalized) return;
        SGRMorphStage *st = s->_stage;
        if ([st refreshLiveCoverRectIfNeeded] &&
            s->_openAnimator &&
            s->_openAnimator.state == UIViewAnimatingStateActive &&
            s->_openAnimator.isRunning) {
            SGRMorphFrameState updated = SGRMorphEvaluateOpen(st.endpoints, 1.0);
            [s->_openAnimator addAnimations:^{
                st.coverView.frame = updated.coverRect;
                [st syncCoverShadowToFrame:updated.coverRect];
            }];
        }
        UIView *adopted = [st adoptLivePlayerFieldIfReady];
        if (adopted) {
            NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
            s->_pendingColdFades++;
            UIViewPropertyAnimator *bdAdoptAnim = [s _launchAlphaFadeWithDelay:0.0
                                                                      duration:kSGRMorphColdBackdropFade
                                                                         curve:UIViewAnimationCurveEaseOut
                                                                    animations:^{
                adopted.alpha = 1.0;
            }];
            s->_coldFadesEnd = fmax(s->_coldFadesEnd, now + kSGRMorphColdBackdropFade + 0.02);
            if (bdAdoptAnim) {
                [bdAdoptAnim addCompletion:^(UIViewAnimatingPosition pos) {
                    __strong typeof(self) inner = weakSelf;
                    if (!inner || inner->_generation != gen || inner->_finalized) return;
                    if (pos == UIViewAnimatingPositionEnd && [adopted isKindOfClass:SGRArtworkField.class]) {
                        UIColor *fc = ((SGRArtworkField *)adopted).fieldColor;
                        if (fc) inner->_stage.backdropFillView.backgroundColor = fc;
                    }
                    inner->_pendingColdFades = MAX(0, inner->_pendingColdFades - 1);
                    if (inner->_coldTeardownHeld && inner->_pendingColdFades == 0) {
                        [inner _finalizeWithCompleted:YES];
                    }
                }];
            } else {
                s->_pendingColdFades = MAX(0, s->_pendingColdFades - 1);
            }
            SGRArtworkField *live = SGRPlayerField();
            SGLog(@"[diag:morph] cold backdrop takes the player's field at +%.3fs (fade %.2fs): color=%@ from the artwork's palette (read=%d, mode=%@)",
                  now - openStartUptime, kSGRMorphColdBackdropFade, live.fieldColor, live.artworkRead,
                  live.solidBlack ? (live.photo ? @"photo" : @"black") : (live.fluid ? @"fluid" : (live.flows ? @"colors" : @"still")));
        }
        if (!revealedColdOverlay && [st isOverlayContentReady]) {
            revealedColdOverlay = YES;
            NSTimeInterval readyAt = NSProcessInfo.processInfo.systemUptime;
            NSTimeInterval readyElapsed = readyAt - openStartUptime;
            s->_pendingColdFades++;
            s->_coldFadesEnd = fmax(s->_coldFadesEnd,
                                    readyAt + fmax(0.0, coldMinRevealDelay - readyElapsed) + kSGRMorphColdFade + 0.03);
            SGLog(@"[diag:morph] cold overlay ready at +%.3fs (landing +%.3fs) coverSrc=%@ planned=%@ backdrop=%@",
                  readyElapsed, spring.visualSettleDuration,
                  st.coverSourceName, NSStringFromCGRect(st.endpoints.playerCoverRect), st.backdropSourceName);
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(self) inner = weakSelf;
                if (!inner || inner->_generation != gen || inner->_finalized) return;
                SGRMorphStage *stageNow = inner->_stage;
                [stageNow.overlayView layoutIfNeeded];
                NSTimeInterval fadeStart = NSProcessInfo.processInfo.systemUptime;
                NSTimeInterval fadeDelay = fmax(0.0, coldMinRevealDelay - (fadeStart - openStartUptime));
                inner->_coldFadesEnd = fmax(inner->_coldFadesEnd, fadeStart + fadeDelay + kSGRMorphColdFade + 0.02);
                UIViewPropertyAnimator *revealAnim = [inner _launchAlphaFadeWithDelay:fadeDelay
                                                                            duration:kSGRMorphColdFade
                                                                               curve:UIViewAnimationCurveEaseOut
                                                                          animations:^{
                    stageNow.playerContentView.alpha = 1.0;
                }];
                if (revealAnim) {
                    [revealAnim addCompletion:^(UIViewAnimatingPosition pos) {
                        __strong typeof(self) doneSelf = weakSelf;
                        if (!doneSelf || doneSelf->_generation != gen || doneSelf->_finalized) return;
                        NSTimeInterval fadeDone = NSProcessInfo.processInfo.systemUptime;
                        SGLog(@"[DIAG:morph-cold] reveal start=+%.3fs end=+%.3fs dur=%.3fs pos=%ld ovAlpha=%.2f backdrop=%@",
                              fadeStart - openStartUptime, fadeDone - openStartUptime,
                              fadeDone - fadeStart, (long)pos,
                              doneSelf->_stage.playerContentView.alpha,
                              doneSelf->_stage.backdropSourceName ?: @"?");
                        doneSelf->_pendingColdFades = MAX(0, doneSelf->_pendingColdFades - 1);
                        if (doneSelf->_coldTeardownHeld && doneSelf->_pendingColdFades == 0) {
                            [doneSelf _finalizeWithCompleted:YES];
                        }
                    }];
                } else {
                    inner->_pendingColdFades = MAX(0, inner->_pendingColdFades - 1);
                    if (inner->_coldTeardownHeld && inner->_pendingColdFades == 0) {
                        [inner _finalizeWithCompleted:YES];
                    }
                }
            });
        }
    };
    dispatch_async(dispatch_get_main_queue(), recheckCover);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.08 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), recheckCover);
    if (stage.coldOpen) {
        // Spotify adds the player's units about 0.3 s into the first open after launch (mark 70: the cover's first
        // layout at +0.29 s), past fixed checks at 0.16 and 0.24 s, so a cold open keeps looking every 40 ms until
        // the cover is laid out or the open ends, and the cover is moved to it in flight if the planned rect missed.
        // The player's field comes first (about +0.1 s), so the same checks give the backdrop a copy of it.
        SGRMorphPollUntil(0.04, 0.04, 27, ^BOOL{
            __strong typeof(self) s = weakSelf;
            if (!s || s->_generation != gen || s->_finalized) return NO;
            recheckCover();
            BOOL backdropWaits = [s->_stage.backdropSourceName isEqualToString:@"estimate"];
            return !revealedColdOverlay || backdropWaits;
        });
    }
    #endif

    [self _launchOpenLinearWindow:(SGRMorphWindow){ 0.0, 0.92 }
                            fromP:fromP
                           spring:spring
                       animations:^{
        stage.scrimView.alpha = s1.scrimAlpha;
    }];

    [self _launchOpenLinearWindow:SGRMorphOpenBarWindow()
                            fromP:fromP
                           spring:spring
                       animations:^{
        stage.barContentView.alpha = 0.0;
    }];

    if (stage.backdropAboveOverlay) {
        SGRMorphWindow bdW = SGRMorphOpenBackdropWindow();
        SGRMorphWindow revW = (SGRMorphWindow){ bdW.end, 0.99 };
        if (fromP < bdW.end) {
            SGRMorphWindow remBd = SGRMorphRemainingOpenWindow(bdW, fromP);
            NSTimeInterval tBdStart = SGRMorphSpringTimeForProgress(spring, remBd.start);
            NSTimeInterval tBdEnd = SGRMorphSpringTimeForProgress(spring, remBd.end);
            SGRMorphWindow remRev = SGRMorphRemainingOpenWindow(revW, fromP);
            NSTimeInterval tRevEnd = SGRMorphSpringTimeForProgress(spring, remRev.end);
            NSTimeInterval revDur = fmax(0.03, tRevEnd - tBdEnd);

            _backdropFadeAnimator = [self _launchLinearAlphaFadeWithDelay:tBdStart
                                                                 duration:fmax(0.0, tBdEnd - tBdStart)
                                                               animations:^{
                stage.backdropFillView.alpha = 1.0;
                [stage setRimAlpha:0.0];
            }];

            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(tBdEnd * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                __strong typeof(self) s = weakSelf;
                if (!s || s->_generation != gen || s->_finalized) return;
                if (s->_backdropFadeAnimator) {
                    [s->_backdropFadeAnimator stopAnimation:YES];
                    [s->_fadeAnimators removeObject:s->_backdropFadeAnimator];
                    s->_backdropFadeAnimator = nil;
                }
                SGRMorphStage *st = s->_stage;
                [UIView performWithoutAnimation:^{
                    [st disableSheetClipping];
                    st.backdropFillView.alpha = 1.0;
                    [st setRimAlpha:0.0];
                    st.playerContentView.alpha = 1.0;
                }];
                [s _launchLinearAlphaFadeOnView:st.backdropFillView
                                        toAlpha:0.0
                                          delay:0.0
                                       duration:revDur];
            });

            #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((tBdEnd + revDur) * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                __strong typeof(self) s = weakSelf;
                if (!s || s->_generation != gen || s->_finalized) return;
                SGRMorphDiagLogPhase(@"mid-open(post-unveil)", s->_stage.overlayView);
            });
            #endif
        } else {
            SGRMorphWindow remRev = SGRMorphRemainingOpenWindow(revW, fromP);
            NSTimeInterval revDur = (fromP >= revW.end) ? 0.0 : SGRMorphSpringTimeForProgress(spring, remRev.end);
            [UIView performWithoutAnimation:^{
                [stage disableSheetClipping];
                [stage setRimAlpha:0.0];
                stage.playerContentView.alpha = 1.0;
            }];
            if (stage.backdropFillView.alpha > 0.001) {
                [self _launchLinearAlphaFadeOnView:stage.backdropFillView
                                           toAlpha:0.0
                                             delay:0.0
                                          duration:fmax(0.03, revDur)];
            }
        }
    } else {
        SGRMorphWindow bdW = SGRMorphOpenBackdropWindow();
        UIViewPropertyAnimator *bdAnim = [self _launchOpenLinearWindow:bdW
                                                                 fromP:fromP
                                                                spring:spring
                                                            animations:^{
            stage.backdropFillView.alpha = 1.0;
            [stage setRimAlpha:0.0];
        }];
        // Disable live full-screen UIGlassEffect only once the opaque backdrop fade completes
        // (instead of an uncoupled timer that can fire early during a cold-open layout hitch).
        if (!bdAnim) {
            [stage setGlassEnabled:NO];
        } else {
            #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
            NSTimeInterval bdLaunchUptime = NSProcessInfo.processInfo.systemUptime;
            #endif
            [bdAnim addCompletion:^(UIViewAnimatingPosition pos) {
                __strong typeof(self) s = weakSelf;
                if (!s || s->_generation != gen || s->_finalized || pos != UIViewAnimatingPositionEnd) return;
                [s->_stage setGlassEnabled:NO];
                #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
                if (s->_stage.coldOpen) {
                    CALayer *pres = s->_stage.backdropFillView.layer.presentationLayer;
                    SGLog(@"[DIAG:morph-cold] glassOff +%.3fs bdAlpha=%.2f presAlpha=%.2f sheet=%@ bd=%@",
                          NSProcessInfo.processInfo.systemUptime - bdLaunchUptime,
                          s->_stage.backdropFillView.alpha,
                          pres ? pres.opacity : -1.0f,
                          NSStringFromCGRect(s->_stage.sheetView.frame),
                          NSStringFromCGRect(s->_stage.backdropFillView.frame));
                }
                #endif
            }];
        }

        if (!stage.coldOpen) {
            [self _launchOpenLinearWindow:SGRMorphOpenPlayerWindow()
                                    fromP:fromP
                                   spring:spring
                               animations:^{
                stage.playerContentView.alpha = 1.0;
            }];
        }

        // Materialize standalone Liquid Glass header button proxies in container once their
        // gliding position is fully inside the expanding sheet (p=0.54..0.88), bypassing
        // _sheetView's rounded clip and overlay's alpha/scale group that suppress UIGlassEffect.
        SGRMorphWindow proxyW = (SGRMorphWindow){ 0.54, 0.88 };
        if (fromP >= proxyW.end) {
            [stage setHeaderProxiesMaterialized:YES];
        } else {
            SGRMorphWindow remProxy = SGRMorphRemainingOpenWindow(proxyW, fromP);
            NSTimeInterval tProxyStart = SGRMorphSpringTimeForProgress(spring, remProxy.start);
            NSTimeInterval tProxyEnd = SGRMorphSpringTimeForProgress(spring, remProxy.end);
            NSTimeInterval proxyDur = fmax(0.08, tProxyEnd - tProxyStart);
            void (^materializeProxies)(void) = ^{
                __strong typeof(self) s = weakSelf;
                if (!s || s->_generation != gen || s->_finalized) return;
                SGRMorphStage *st = s->_stage;
                UIViewPropertyAnimator *anim = [[UIViewPropertyAnimator alloc] initWithDuration:proxyDur
                                                                                          curve:UIViewAnimationCurveEaseOut
                                                                                     animations:^{
                    [st setHeaderProxiesMaterialized:YES];
                }];
                [s->_fadeAnimators addObject:anim];
                [anim startAnimation];
                #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
                SGLog(@"[diag:morph] headerProxies materialized dur=%.3f", proxyDur);
                #endif
            };
            if (tProxyStart <= 0.001) {
                materializeProxies();
            } else {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(tProxyStart * NSEC_PER_SEC)),
                               dispatch_get_main_queue(),
                               materializeProxies);
            }
        }

        // Once the expanding sheet reaches the top bezel (p=0.94, ~165ms before teardown) and
        // overlay + backdrop are opaque, drop sheet clipping and remove _glassView so header
        // UIGlassEffect circles render live throughout the settle instead of popping on teardown.
        SGRMorphWindow clipW = (SGRMorphWindow){ 0.0, 0.94 };
        NSTimeInterval tClip = (fromP >= clipW.end)
            ? 0.0
            : SGRMorphSpringTimeForProgress(spring, SGRMorphRemainingOpenWindow(clipW, fromP).end);
        if (tClip <= 0.001) {
            [UIView performWithoutAnimation:^{
                [stage disableSheetClipping];
            }];
        } else {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(tClip * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                __strong typeof(self) s = weakSelf;
                if (!s || s->_generation != gen || s->_finalized) return;
                [UIView performWithoutAnimation:^{
                    [s->_stage disableSheetClipping];
                }];
                #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
                SGRMorphDiagLogPhase(@"mid-open(post-clip)", s->_stage.overlayView);
                #endif
            });
        }
    }

    if (ep.hasJamStrip) {
        [self _launchOpenLinearWindow:SGRMorphOpenJamWindow()
                                fromP:fromP
                               spring:spring
                           animations:^{
            stage.jamStripView.alpha = 0.0;
        }];
    }

    if (ep.animatedArtwork) {
        [self _launchOpenLinearWindow:SGRMorphOpenAnimatedCoverWindow()
                                fromP:fromP
                               spring:spring
                           animations:^{
            stage.coverView.alpha = 0.0;
        }];
        if (stage.coverShadowView.alpha > 0.001) {
            [self _launchOpenLinearWindow:SGRMorphOpenAnimatedCoverWindow()
                                    fromP:fromP
                                   spring:spring
                               animations:^{
                stage.coverShadowView.alpha = 0.0;
            }];
        }
    } else {
        [self _launchOpenLinearWindow:SGRMorphOpenCoverShadowWindow()
                                fromP:fromP
                               spring:spring
                           animations:^{
            stage.coverShadowView.alpha = 1.0;
        }];
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(spring.visualSettleDuration * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(self) s = weakSelf;
        if (!s || s->_generation != gen || s->_finalized) return;
        [s _finishOpenAfterColdFades];
    });
}

- (void)_launchCloseDualSpringsWithVelocity:(CGFloat)velocityPtPerSec {
    SGRMorphEndpoints ep = _stage.endpoints;
    SGRMorphFrameState sTarget = SGRMorphEvaluateOpen(ep, 0.0);
    SGRMorphSpringParams sizeSpring = SGRMorphCloseSizeSpring();

    [UIView performWithoutAnimation:^{
        [_stage prepareTopAnchoredClose];
        [_stage setGlassEnabled:YES];
    }];

    CGFloat currentSheetTopY = _stage.sheetPositionHost.frame.origin.y + _stage.sheetView.frame.origin.y;
    CGFloat targetSheetTopY = CGRectGetMinY(sTarget.sheetRect);
    CGFloat deltaY = targetSheetTopY - currentSheetTopY;
    SGRMorphSpringParams posSpring = SGRMorphClosePositionSpring(velocityPtPerSec, deltaY, ep.compact);
    CGFloat targetHostMidY = _stage.sheetPositionHost.center.y + deltaY;

    SGRMorphStage *stage = _stage;
    NSUInteger gen = ++_generation;
    __block BOOL sizeDone = NO;
    __block BOOL posDone = NO;
    __weak typeof(self) weakSelf = self;

    UISpringTimingParameters *sizeTP = [[UISpringTimingParameters alloc] initWithMass:1.0
                                                                            stiffness:sizeSpring.stiffness
                                                                              damping:sizeSpring.damping
                                                                      initialVelocity:CGVectorMake(0.0, 0.0)];
    _sizeAnimator = [[UIViewPropertyAnimator alloc] initWithDuration:0.0 timingParameters:sizeTP];

    [_sizeAnimator addAnimations:^{
        [stage applySheetSize:sTarget.sheetRect.size
                 cornerRadius:sTarget.sheetCornerRadius
                    coverSize:sTarget.coverRect.size
                  coverRadius:sTarget.coverCornerRadius];
    }];

    [_sizeAnimator addCompletion:^(__unused UIViewAnimatingPosition pos) {
        __strong typeof(self) s = weakSelf;
        if (!s || s->_generation != gen || s->_finalized) return;
        sizeDone = YES;
        if (posDone) {
            [s _finalizeWithCompleted:YES];
        }
    }];

    UISpringTimingParameters *posTP = [[UISpringTimingParameters alloc] initWithMass:1.0
                                                                           stiffness:posSpring.stiffness
                                                                             damping:posSpring.damping
                                                                     initialVelocity:CGVectorMake(0.0, posSpring.initialVelocity)];
    _positionAnimator = [[UIViewPropertyAnimator alloc] initWithDuration:0.0 timingParameters:posTP];

    [_positionAnimator addAnimations:^{
        [stage applySheetHostCenterY:targetHostMidY];
    }];

    [_positionAnimator addCompletion:^(__unused UIViewAnimatingPosition pos) {
        __strong typeof(self) s = weakSelf;
        if (!s || s->_generation != gen || s->_finalized) return;
        posDone = YES;
        if (sizeDone) {
            [s _finalizeWithCompleted:YES];
        }
    }];

    [_sizeAnimator startAnimation];
    [_positionAnimator startAnimation];

    SGRMorphWindow scrimSec = SGRMorphCloseScrimWindowSec();
    [self _launchLinearAlphaFadeOnView:stage.scrimView
                               toAlpha:0.0
                                 delay:scrimSec.start
                              duration:(scrimSec.end - scrimSec.start)];

    if (!stage.usesOverlaySnapshot && (!ep.animatedArtwork || stage.coverShadowView.alpha > 0.001)) {
        SGRMorphWindow shadowSec = SGRMorphCloseCoverShadowWindowSec();
        [self _launchLinearAlphaFadeOnView:stage.coverShadowView
                                   toAlpha:0.0
                                     delay:shadowSec.start
                                  duration:(shadowSec.end - shadowSec.start)];
    }

    SGRMorphWindow plSec = SGRMorphClosePlayerWindowSec();
    [self _launchLinearAlphaFadeOnView:stage.playerContentView
                               toAlpha:0.0
                                 delay:plSec.start
                              duration:(plSec.end - plSec.start)];

    SGRMorphWindow bdSec = SGRMorphCloseBackdropWindowSec();
    [self _launchLinearAlphaFadeWithDelay:bdSec.start
                                 duration:(bdSec.end - bdSec.start)
                               animations:^{
        stage.backdropFillView.alpha = 0.0;
        [stage setRimAlpha:1.0];
        if (ep.animatedArtwork) {
            stage.coverView.alpha = 1.0;
        }
    }];

    SGRMorphWindow barSec = SGRMorphCloseBarWindowSec();
    [self _launchLinearAlphaFadeWithDelay:barSec.start
                                 duration:(barSec.end - barSec.start)
                               animations:^{
        stage.barContentView.alpha = 1.0;
        if (ep.hasJamStrip) {
            stage.jamStripView.alpha = 1.0;
        }
    }];

    CGFloat cutoff = fmax(sizeSpring.visualSettleDuration, posSpring.visualSettleDuration);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(cutoff * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(self) s = weakSelf;
        if (!s || s->_generation != gen || s->_finalized) return;
        [s _finalizeWithCompleted:YES];
    });
}

- (void)_launchCancelSpringToOpen:(BOOL)returnToOpen {
    [self _stopChildAnimators];
    SGRMorphSpringParams spring = SGRMorphCancelSpring();
    UISpringTimingParameters *timing = [[UISpringTimingParameters alloc] initWithMass:1.0
                                                                            stiffness:spring.stiffness
                                                                              damping:spring.damping
                                                                      initialVelocity:CGVectorMake(0.0, 0.0)];
    _openAnimator = [[UIViewPropertyAnimator alloc] initWithDuration:0.0 timingParameters:timing];

    SGRMorphEndpoints ep = _stage.endpoints;
    SGRMorphFrameState target = returnToOpen
        ? SGRMorphEvaluateDragDown(ep, 0.0)
        : SGRMorphEvaluateOpen(ep, 0.0);
    target.glassActive = YES;
    SGRMorphStage *stage = _stage;

    [_openAnimator addAnimations:^{
        [stage applyState:target];
    }];

    NSUInteger gen = ++_generation;
    __weak typeof(self) weakSelf = self;

    [_openAnimator addCompletion:^(__unused UIViewAnimatingPosition pos) {
        __strong typeof(self) s = weakSelf;
        if (!s || s->_generation != gen || s->_finalized) return;
        [s _finalizeWithCompleted:NO];
    }];

    [_openAnimator startAnimation];

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(spring.visualSettleDuration * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(self) s = weakSelf;
        if (!s || s->_generation != gen || s->_finalized) return;
        [s _finalizeWithCompleted:NO];
    });
}

- (void)_stopChildAnimators {
    if (_openAnimator) {
        [_openAnimator stopAnimation:YES];
        _openAnimator = nil;
    }
    if (_sizeAnimator) {
        [_sizeAnimator stopAnimation:YES];
        _sizeAnimator = nil;
    }
    if (_positionAnimator) {
        [_positionAnimator stopAnimation:YES];
        _positionAnimator = nil;
    }
    if (_scrubAnimator) {
        [_scrubAnimator stopAnimation:YES];
        _scrubAnimator = nil;
    }
    _pendingColdFades = 0;
    _backdropFadeAnimator = nil;
    if (_fadeAnimators.count > 0) {
        NSArray<UIViewPropertyAnimator *> *fades = [_fadeAnimators copy];
        [_fadeAnimators removeAllObjects];
        for (UIViewPropertyAnimator *anim in fades) {
            [anim stopAnimation:YES];
        }
    }
}

// The open has landed: torn down now, or once a fade a cold open started in flight has ended. On a cold open Spotify
// adds the player's header, title and controls about 0.3 s in, near the landing, and a warm open fades them in;
// tearing down mid-fade put them up at once (mark 70, frame 29). Only a fade already running holds it, so the wait is
// at most kSGRMorphColdFade. The in-flight check keeps running through the hold, so a fade it starts then (the overlay
// ready right at the landing) moves the end on: the hold reads the end again when it is up, rather than tearing down
// in that fade's middle (review, 5 Dec 2026). Each fade starts once, so this holds twice at most.
- (void)_finishOpenAfterColdFades {
    NSTimeInterval wait = _coldFadesEnd - NSProcessInfo.processInfo.systemUptime;
    if (_pendingColdFades <= 0 && wait <= 0.005) {
        [self _finalizeWithCompleted:YES];
        return;
    }
    if (_coldTeardownHeld) return;
    _coldTeardownHeld = YES;
    NSTimeInterval capWait = fmin(kSGRMorphColdHoldCap, fmax(wait, kSGRMorphColdFade + 0.05));
    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    SGLog(@"[diag:morph] cold open landed: teardown waits up to %.3fs (pending=%ld)", capWait, (long)_pendingColdFades);
    #endif
    NSUInteger gen = _generation;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(capWait * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        __strong typeof(self) s = weakSelf;
        if (!s || s->_generation != gen || s->_finalized) return;
        [s _finalizeWithCompleted:YES];
    });
}

- (void)_finalizeWithCompleted:(BOOL)completed {
    if (_finalized) return;
    _finalized = YES;
    _generation++;
    _running = NO;
    _state = UIViewAnimatingStateInactive;
    _fractionComplete = completed ? 1.0 : 0.0;

    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    UIView *diagOverlay = _stage.overlayView;
    #endif
    [self _stopChildAnimators];
    [_stage tearDownCompleted:completed presenting:_presenting];

    UIViewAnimatingPosition pos = completed ? UIViewAnimatingPositionEnd : UIViewAnimatingPositionStart;
    NSArray<void (^)(UIViewAnimatingPosition)> *completions = [_completions copy];
    [_completions removeAllObjects];
    for (void (^block)(UIViewAnimatingPosition) in completions) {
        block(pos);
    }

    UIViewPropertyAnimator *orig = _originalAnimator;
    id<UIViewControllerContextTransitioning> ctx = _transitionContext;
    _originalAnimator = nil;
    _transitionContext = nil;

    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    if (!_presenting) {
        SGRMorphDiagLogPhase([NSString stringWithFormat:@"pre-origFinish pres=0 comp=%d", completed], diagOverlay);
    }
    #endif

    if (orig) {
        if (orig.state == UIViewAnimatingStateActive) {
            [orig stopAnimation:NO];
        }
        if (orig.state == UIViewAnimatingStateStopped) {
            [orig finishAnimationAtPosition:pos];
        } else if (ctx) {
            [ctx completeTransition:completed];
        }
    } else if (ctx) {
        [ctx completeTransition:completed];
    }

    #if TARGET_OS_IPHONE && !defined(SGR_MORPH_HOST_TEST)
    SGRPlayerLyricLineUpdate();
    if (!_presenting) {
        SGRMorphDiagLogPhase([NSString stringWithFormat:@"post-origFinish pres=0 comp=%d", completed], diagOverlay);
    }
    #endif
}

@end
