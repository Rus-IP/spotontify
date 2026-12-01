#import "Redesigned/Player/Morph/SGRMorphAnimator.h"
#import "Redesigned/Player/Morph/SGRMorphStage.h"
#import "Redesigned/Player/Morph/SGRMorphSpec.h"
#import <math.h>

@implementation SGRMorphAnimator {
    SGRMorphStage *_stage;
    UIViewPropertyAnimator *_originalAnimator;
    __weak id<UIViewControllerContextTransitioning> _transitionContext;
    UIViewPropertyAnimator *_openAnimator;
    UIViewPropertyAnimator *_sizeAnimator;
    UIViewPropertyAnimator *_positionAnimator;
    UIViewPropertyAnimator *_scrubAnimator;
    NSMutableArray<void (^)(UIViewAnimatingPosition)> *_completions;

    BOOL _presenting;
    BOOL _interactive;
    BOOL _reversed;
    BOOL _running;
    UIViewAnimatingState _state;
    CGFloat _fractionComplete;
    NSUInteger _generation;

    BOOL _hasLastFraction;
    CGFloat _lastFraction;
    NSTimeInterval _lastTimestamp;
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
    _reversed = reversed;
}

- (CGFloat)fractionComplete {
    return _fractionComplete;
}

- (void)setFractionComplete:(CGFloat)fractionComplete {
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
    _hasLastFraction = YES;

    _fractionComplete = f;
    if (_scrubAnimator) {
        _scrubAnimator.fractionComplete = f;
    }
    if (_presenting && _interactive) {
        [_stage setGlassEnabled:(f < SGRMorphOpenBackdropWindow().end)];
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

- (void)pauseAnimation {
    if (_finalized || _state == UIViewAnimatingStateStopped) return;

    _interactive = YES;
    _state = UIViewAnimatingStateActive;
    _running = NO;
    _hasLastFraction = NO;
    _smoothedVelocityPtPerSec = 0.0;

    if (_scrubAnimator) return;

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
            stage.coverView.frame = s1.coverRect;
            stage.coverView.layer.cornerRadius = s1.coverCornerRadius;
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
                SGRMorphWindow plW = SGRMorphOpenPlayerWindow();
                [UIView addKeyframeWithRelativeStartTime:plW.start
                                        relativeDuration:(plW.end - plW.start)
                                              animations:^{
                    stage.overlayView.alpha = 1.0;
                }];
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
                }
            } completion:nil];
        }];
    } else {
        [_stage retargetFromLiveBar];
        ep = _stage.endpoints;
        SGRMorphFrameState d0 = SGRMorphEvaluateDragDown(ep, 0.0);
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
}

- (void)continueAnimationWithTimingParameters:(nullable id<UITimingCurveProvider>)parameters
                               durationFactor:(CGFloat)durationFactor {
    (void)parameters;
    (void)durationFactor;
    if (_finalized || _state == UIViewAnimatingStateStopped) return;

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
        [_stage applyState:SGRMorphEvaluateOpen(ep, p)];
        if (_reversed) {
            [_stage setGlassEnabled:YES];
            [self _launchCancelSpringToOpen:NO];
        } else {
            [self _launchOpenSpringFromP:p];
        }
    } else {
        [_stage applyState:SGRMorphEvaluateDragDown(ep, p)];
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

- (void)_launchOpenSpringFromP:(CGFloat)fromP {
    SGRMorphSpringParams spring = SGRMorphOpenSpring();
    UISpringTimingParameters *timing = [[UISpringTimingParameters alloc] initWithMass:1.0
                                                                            stiffness:spring.stiffness
                                                                              damping:spring.damping
                                                                      initialVelocity:CGVectorMake(0.0, 0.0)];
    _openAnimator = [[UIViewPropertyAnimator alloc] initWithDuration:0.0 timingParameters:timing];
    NSTimeInterval uikitSettle = (_openAnimator.duration > 0.0) ? _openAnimator.duration : 0.85;

    SGRMorphEndpoints ep = _stage.endpoints;
    SGRMorphFrameState s1 = SGRMorphEvaluateOpen(ep, 1.0);
    CGRect s1Local = CGRectOffset(s1.sheetRect, -ep.containerBounds.origin.x, -ep.containerBounds.origin.y);
    SGRMorphStage *stage = _stage;

    [_openAnimator addAnimations:^{
        [stage applySheetFrame:s1Local cornerRadius:s1.sheetCornerRadius];
        stage.coverView.frame = s1.coverRect;
        stage.coverView.layer.cornerRadius = s1.coverCornerRadius;
        stage.scrimView.alpha = s1.scrimAlpha;

        [UIView animateKeyframesWithDuration:0.0 delay:0.0 options:0 animations:^{
            SGRMorphWindow barRem = SGRMorphRemainingOpenWindow(SGRMorphOpenBarWindow(), fromP);
            if (fromP < SGRMorphOpenBarWindow().end) {
                SGRMorphKeyframeRange barKR = SGRMorphWindowToRelativeTime(barRem, spring, uikitSettle);
                [UIView addKeyframeWithRelativeStartTime:barKR.relativeStart
                                        relativeDuration:barKR.relativeDuration
                                              animations:^{
                    stage.barContentView.alpha = 0.0;
                }];
            }

            SGRMorphWindow bdRem = SGRMorphRemainingOpenWindow(SGRMorphOpenBackdropWindow(), fromP);
            if (fromP < SGRMorphOpenBackdropWindow().end) {
                SGRMorphKeyframeRange bdKR = SGRMorphWindowToRelativeTime(bdRem, spring, uikitSettle);
                [UIView addKeyframeWithRelativeStartTime:bdKR.relativeStart
                                        relativeDuration:bdKR.relativeDuration
                                              animations:^{
                    stage.backdropFillView.alpha = 1.0;
                    [stage setRimAlpha:0.0];
                }];
            }

            SGRMorphWindow plRem = SGRMorphRemainingOpenWindow(SGRMorphOpenPlayerWindow(), fromP);
            if (fromP < SGRMorphOpenPlayerWindow().end) {
                SGRMorphKeyframeRange plKR = SGRMorphWindowToRelativeTime(plRem, spring, uikitSettle);
                [UIView addKeyframeWithRelativeStartTime:plKR.relativeStart
                                        relativeDuration:plKR.relativeDuration
                                              animations:^{
                    stage.overlayView.alpha = 1.0;
                }];
            }

            if (ep.hasJamStrip && fromP < SGRMorphOpenJamWindow().end) {
                SGRMorphWindow jamRem = SGRMorphRemainingOpenWindow(SGRMorphOpenJamWindow(), fromP);
                SGRMorphKeyframeRange jamKR = SGRMorphWindowToRelativeTime(jamRem, spring, uikitSettle);
                [UIView addKeyframeWithRelativeStartTime:jamKR.relativeStart
                                        relativeDuration:jamKR.relativeDuration
                                              animations:^{
                    stage.jamStripView.alpha = 0.0;
                }];
            }

            if (ep.animatedArtwork && fromP < SGRMorphOpenAnimatedCoverWindow().end) {
                SGRMorphWindow animRem = SGRMorphRemainingOpenWindow(SGRMorphOpenAnimatedCoverWindow(), fromP);
                SGRMorphKeyframeRange animKR = SGRMorphWindowToRelativeTime(animRem, spring, uikitSettle);
                [UIView addKeyframeWithRelativeStartTime:animKR.relativeStart
                                        relativeDuration:animKR.relativeDuration
                                              animations:^{
                    stage.coverView.alpha = 0.0;
                }];
            }
        } completion:nil];
    }];

    NSUInteger gen = ++_generation;
    __weak typeof(self) weakSelf = self;

    [_openAnimator addCompletion:^(__unused UIViewAnimatingPosition pos) {
        __strong typeof(self) s = weakSelf;
        if (!s || s->_generation != gen || s->_finalized) return;
        [s _finalizeWithCompleted:YES];
    }];

    [_openAnimator startAnimation];

    if (fromP >= SGRMorphOpenBackdropWindow().end) {
        [_stage setGlassEnabled:NO];
    } else {
        SGRMorphWindow bdRem = SGRMorphRemainingOpenWindow(SGRMorphOpenBackdropWindow(), fromP);
        CGFloat opaqueSec = SGRMorphSpringTimeForProgress(spring, bdRem.end);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(opaqueSec * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            __strong typeof(self) s = weakSelf;
            if (!s || s->_generation != gen || s->_finalized) return;
            [s->_stage setGlassEnabled:NO];
        });
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(spring.visualSettleDuration * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(self) s = weakSelf;
        if (!s || s->_generation != gen || s->_finalized) return;
        [s _finalizeWithCompleted:YES];
    });
}

- (void)_launchCloseDualSpringsWithVelocity:(CGFloat)velocityPtPerSec {
    SGRMorphEndpoints ep = _stage.endpoints;
    SGRMorphFrameState sTarget = SGRMorphEvaluateOpen(ep, 0.0);
    SGRMorphSpringParams sizeSpring = SGRMorphCloseSizeSpring();

    [UIView performWithoutAnimation:^{
        [_stage prepareTopAnchoredClose];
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
    NSTimeInterval sizeSettle = (_sizeAnimator.duration > 0.0) ? _sizeAnimator.duration : 0.90;

    [_sizeAnimator addAnimations:^{
        [stage applySheetSize:sTarget.sheetRect.size
                 cornerRadius:sTarget.sheetCornerRadius
                    coverSize:sTarget.coverRect.size
                  coverRadius:sTarget.coverCornerRadius];

        [UIView animateKeyframesWithDuration:0.0 delay:0.0 options:0 animations:^{
            SGRMorphKeyframeRange scrimKR = SGRMorphWallClockToRelativeTime(SGRMorphCloseScrimWindowSec(), sizeSettle);
            [UIView addKeyframeWithRelativeStartTime:scrimKR.relativeStart
                                    relativeDuration:scrimKR.relativeDuration
                                          animations:^{
                stage.scrimView.alpha = 0.0;
            }];

            SGRMorphKeyframeRange plKR = SGRMorphWallClockToRelativeTime(SGRMorphClosePlayerWindowSec(), sizeSettle);
            [UIView addKeyframeWithRelativeStartTime:plKR.relativeStart
                                    relativeDuration:plKR.relativeDuration
                                          animations:^{
                stage.overlayView.alpha = 0.0;
            }];

            SGRMorphKeyframeRange bdKR = SGRMorphWallClockToRelativeTime(SGRMorphCloseBackdropWindowSec(), sizeSettle);
            [UIView addKeyframeWithRelativeStartTime:bdKR.relativeStart
                                    relativeDuration:bdKR.relativeDuration
                                          animations:^{
                stage.backdropFillView.alpha = 0.0;
                [stage setRimAlpha:1.0];
                if (ep.animatedArtwork) {
                    stage.coverView.alpha = 1.0;
                }
            }];

            SGRMorphKeyframeRange barKR = SGRMorphWallClockToRelativeTime(SGRMorphCloseBarWindowSec(), sizeSettle);
            [UIView addKeyframeWithRelativeStartTime:barKR.relativeStart
                                    relativeDuration:barKR.relativeDuration
                                          animations:^{
                stage.barContentView.alpha = 1.0;
                if (ep.hasJamStrip) {
                    stage.jamStripView.alpha = 1.0;
                }
            }];
        } completion:nil];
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

    CGFloat cutoff = fmax(sizeSpring.visualSettleDuration, posSpring.visualSettleDuration);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(cutoff * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(self) s = weakSelf;
        if (!s || s->_generation != gen || s->_finalized) return;
        [s _finalizeWithCompleted:YES];
    });
}

- (void)_launchCancelSpringToOpen:(BOOL)returnToOpen {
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
}

- (void)_finalizeWithCompleted:(BOOL)completed {
    if (_finalized) return;
    _finalized = YES;
    _generation++;
    _running = NO;
    _state = UIViewAnimatingStateInactive;
    _fractionComplete = completed ? 1.0 : 0.0;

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
}

@end
