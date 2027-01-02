// Search redesign: cold-open skeleton and smooth reveal on BrowsePageViewController.
//
// When Browse opens cold with an empty collection view (`BrowsePage.ContentScrollView`), its list is held at alpha 0
// while an SGRSkeleton of 2-column category cards and section heading bars sits over the list's content area below
// the Search header/search bar (keeping the header, toolbar and search bar fully visible and interactive at alpha 1).
// Once Browse populates (or at kSafetyNet), the list crossfades in over 0.22 s (or snaps in 1 frame under Reduce
// Motion). Once Browse has revealed populated content, returning to Search is always instant.
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Redesigned/Navbar/Navbar.h"
#import "Search.h"

static const CFTimeInterval kSafetyNet = 1.2;
static const NSTimeInterval kRevealDuration = 0.22;

static __weak UICollectionView *sg_held;
static __weak UIView *sg_heldPage;
static CFTimeInterval sg_heldAt;
static SGRSkeleton *sg_skeleton;
static __weak SGRSkeleton *sg_fadingSkeleton;
static NSString *sg_skeletonKey;
static NSUInteger sg_holdTurn;
static BOOL sg_revealed;

static NSInteger itemsIn(UICollectionView *list);
static UICollectionView *findBrowseList(UIView *view);
static UIView *findOutsideList(UIView *view, NSString *identifier);
static CGFloat browseSkeletonTop(UICollectionView *list, UIView *host);
static void layoutSkeleton(UICollectionView *list, UIView *page);
static void reveal(NSString *why);
static void restoreImmediate(NSString *why);
static void hold(UICollectionView *list, UIView *page);
static void checkAndHoldPage(UIViewController *vc);
static void layoutBrowsePage(UIViewController *vc);

static NSInteger itemsIn(UICollectionView *list) {
    NSInteger items = 0;
    for (NSInteger s = 0; s < list.numberOfSections; s++) items += [list numberOfItemsInSection:s];
    return items;
}

static UICollectionView *findBrowseList(UIView *view) {
    if (!view) return nil;
    for (UIView *sub in view.subviews) {
        if ([sub isKindOfClass:UICollectionView.class] && [sub.accessibilityIdentifier isEqualToString:SGRSearchListIdentifier]) {
            return (UICollectionView *)sub;
        }
    }
    for (UIView *sub in view.subviews) {
        if ([sub isKindOfClass:UICollectionView.class]) continue;
        UICollectionView *found = findBrowseList(sub);
        if (found) return found;
    }
    return nil;
}

static UIView *findOutsideList(UIView *view, NSString *identifier) {
    if (!view) return nil;
    for (UIView *sub in view.subviews) {
        if ([sub isKindOfClass:UICollectionView.class]) continue;
        if ([sub.accessibilityIdentifier isEqualToString:identifier]) return sub;
        UIView *found = findOutsideList(sub, identifier);
        if (found) return found;
    }
    return nil;
}

static CGFloat browseSkeletonTop(UICollectionView *list, UIView *host) {
    UIView *row = findOutsideList(host, @"SearchToolBar.Header");
    UIView *field = findOutsideList(host, @"SearchHeaderFind.SearchBar");
    BOOL bottomHosted = SGHidden(SGRKeyBottomSearch) &&
        (SGRLegacyBrowseSearchIsHosted(field) || host.traitCollection.horizontalSizeClass == UIUserInterfaceSizeClassCompact);
    CGFloat hostedGap = 0;
    if (bottomHosted) {
        if (field && field.bounds.size.height >= 1) {
            UIView *slot = field.superview;
            UIView *toolbar = row;
            while (toolbar && toolbar.superview && toolbar.superview != slot.superview) toolbar = toolbar.superview;
            if (slot && slot.superview && toolbar && toolbar.superview == slot.superview) {
                hostedGap = CGRectGetHeight(slot.frame) + MAX(0, CGRectGetMinY(slot.frame) - CGRectGetMaxY(toolbar.frame));
            } else {
                hostedGap = CGRectGetHeight(field.bounds);
            }
        } else {
            hostedGap = 60;
        }
    }

    CGFloat top = 0;
    CGFloat safeTop = SGRSkeletonSafeTop(host);
    CGFloat insetTop = MAX(list.adjustedContentInset.top, -list.contentOffset.y);
    if (list.contentInset.top >= 1 || insetTop > safeTop + 1) {
        CGFloat topInList = bottomHosted ? MAX(0, insetTop - hostedGap) : insetTop;
        top = CGRectGetMinY(list.frame) + topInList;
    } else if (bottomHosted) {
        if (row && row.bounds.size.height >= 1) {
            top = CGRectGetMaxY([row convertRect:row.bounds toView:host]) + 16;
        } else {
            top = safeTop + 64;
        }
    } else {
        if (field && field.bounds.size.height >= 1) {
            top = CGRectGetMaxY([field convertRect:field.bounds toView:host]) + 16;
        } else {
            top = safeTop + 124;
        }
    }

    top = MAX(top, CGRectGetMinY(list.frame));
    // Never draw over the toolbar row, a visible top search bar, or the safe top floor before header layout.
    if (row && row.bounds.size.height >= 1) {
        CGFloat rowBottom = CGRectGetMaxY([row convertRect:row.bounds toView:host]);
        if (rowBottom >= 1) top = MAX(top, rowBottom + 8);
    } else if (bottomHosted) {
        top = MAX(top, safeTop + 56);
    }
    if (!bottomHosted) {
        if (field && field.bounds.size.height >= 1 && field.alpha > 0.01) {
            CGFloat fieldBottom = CGRectGetMaxY([field convertRect:field.bounds toView:host]);
            if (fieldBottom >= 1) top = MAX(top, fieldBottom + 8);
        } else {
            top = MAX(top, safeTop + 116);
        }
    }
    return top;
}

static void layoutSkeleton(UICollectionView *list, UIView *page) {
    if (!list || list != sg_held) return;
    UIView *host = list.superview ?: page;
    if (!host || list.bounds.size.width < 1 || list.bounds.size.height < 1) return;

    CGFloat top = browseSkeletonTop(list, host);
    CGFloat height = MAX(0, CGRectGetMaxY(list.frame) - top);
    if (height < 1) return;

    CGRect frame = CGRectMake(CGRectGetMinX(list.frame), top, list.bounds.size.width, height);
    if (!sg_skeleton) {
        sg_skeleton = [[SGRSkeleton alloc] initWithFrame:frame];
        sg_skeleton.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
        sg_skeleton.userInteractionEnabled = NO;
        sg_skeleton.isAccessibilityElement = YES;
        sg_skeleton.accessibilityLabel = SGL(@"Loading");
        sg_skeleton.accessibilityTraits = UIAccessibilityTraitStaticText;
    }
    if (sg_skeleton.superview != host) {
        if (list.superview == host) [host insertSubview:sg_skeleton aboveSubview:list];
        else [host addSubview:sg_skeleton];
    }
    if (!CGRectEqualToRect(sg_skeleton.frame, frame)) sg_skeleton.frame = frame;

    BOOL rtl = sg_skeleton.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    NSString *key = [NSString stringWithFormat:@"%.0fx%.0f r%d", frame.size.width, frame.size.height, rtl ? 1 : 0];
    if (sg_skeleton.drawn && [key isEqualToString:sg_skeletonKey]) return;
    [sg_skeleton clear];
    sg_skeletonKey = key;
    [sg_skeleton addBrowseFromY:0];
}

static void reveal(NSString *why) {
    sg_holdTurn++;
    NSUInteger turn = sg_holdTurn;
    UICollectionView *list = sg_held;
    sg_held = nil;
    sg_heldPage = nil;
    SGRSkeleton *skeleton = sg_skeleton;
    sg_skeleton = nil;
    sg_skeletonKey = nil;
    sg_revealed = YES;
    if (!list && !skeleton) return;
    SGLog(@"redesign search: browse revealed after %.0f ms, %@%@",
          (CACurrentMediaTime() - sg_heldAt) * 1000, why,
          skeleton ? @", from skeleton" : @"");
    if (SGRReduceMotion() || !skeleton || !skeleton.window) {
        list.alpha = 1;
        [skeleton removeFromSuperview];
        return;
    }
    sg_fadingSkeleton = skeleton;
    [UIView animateWithDuration:kRevealDuration
                          delay:0
                        options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionCurveEaseOut | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        list.alpha = 1;
        skeleton.alpha = 0;
    } completion:^(BOOL finished) {
        (void)finished;
        if (sg_holdTurn == turn && sg_fadingSkeleton == skeleton) sg_fadingSkeleton = nil;
        [skeleton removeFromSuperview];
    }];
}

static void restoreImmediate(NSString *why) {
    SGRSkeleton *fading = sg_fadingSkeleton;
    sg_fadingSkeleton = nil;
    [fading removeFromSuperview];
    if (!sg_held && !sg_skeleton) return;
    sg_holdTurn++;
    UICollectionView *list = sg_held;
    sg_held = nil;
    sg_heldPage = nil;
    SGRSkeleton *skeleton = sg_skeleton;
    sg_skeleton = nil;
    sg_skeletonKey = nil;
    if (list && itemsIn(list) > 0) sg_revealed = YES;
    list.alpha = 1;
    [skeleton removeFromSuperview];
    SGLog(@"redesign search: browse hold cancelled (%@)", why);
}

static void hold(UICollectionView *list, UIView *page) {
    if (!list || sg_revealed) return;
    if (sg_held == list) {
        layoutSkeleton(list, page);
        return;
    }
    if (sg_held) restoreImmediate(@"replaced by another list");
    SGRSkeleton *fading = sg_fadingSkeleton;
    sg_fadingSkeleton = nil;
    [fading removeFromSuperview];

    sg_holdTurn++;
    NSUInteger turn = sg_holdTurn;
    sg_held = list;
    sg_heldPage = page;
    sg_heldAt = CACurrentMediaTime();
    list.alpha = 0;
    layoutSkeleton(list, page);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kSafetyNet * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if ((sg_held || sg_skeleton) && sg_holdTurn == turn) reveal(@"by the safety net");
    });
}

static void checkAndHoldPage(UIViewController *vc) {
    if (sg_revealed) return;
    UIView *page = vc.viewIfLoaded;
    if (!page) return;
    UICollectionView *list = findBrowseList(page);
    if (!list) return;
    if (itemsIn(list) > 0) {
        sg_revealed = YES;
        return;
    }
    hold(list, page);
}

static void layoutBrowsePage(UIViewController *vc) {
    if (sg_revealed) return;
    UIView *page = vc.viewIfLoaded;
    if (!page) return;
    UICollectionView *list = sg_held ?: findBrowseList(page);
    if (!list) return;
    if (list != sg_held) {
        if (itemsIn(list) > 0) {
            sg_revealed = YES;
            return;
        }
        if (!page.window) return;
        hold(list, page);
        return;
    }
    layoutSkeleton(list, page);
    if (itemsIn(list) > 0 && list.visibleCells.count > 0) {
        SGRSearchCloseGap(list);
        reveal(@"content landed");
    }
}

%hook _TtC21Browse_BrowsePageImpl24BrowsePageViewController
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    if (sg_revealed) return;
    checkAndHoldPage((UIViewController *)self);
}

- (void)viewDidLayoutSubviews {
    %orig;
    if (sg_revealed) return;
    layoutBrowsePage((UIViewController *)self);
}

- (void)viewWillDisappear:(BOOL)animated {
    if (sg_held || sg_fadingSkeleton) restoreImmediate(@"the page left the screen");
    %orig;
}
%end

%hook UICollectionView
- (void)didMoveToWindow {
    %orig;
    if (sg_revealed || !self.window || ![self.accessibilityIdentifier isEqualToString:SGRSearchListIdentifier]) return;
    if (self == sg_held) {
        layoutSkeleton(self, sg_heldPage ?: self.superview);
        return;
    }
    if (itemsIn(self) > 0) {
        sg_revealed = YES;
        return;
    }
    hold(self, self.superview);
}

- (void)layoutSubviews {
    %orig;
    if (sg_revealed || self != sg_held) return;
    layoutSkeleton(self, sg_heldPage ?: self.superview);
    if (itemsIn(self) > 0 && self.visibleCells.count > 0) {
        SGRSearchCloseGap(self);
        reveal(@"content landed");
    }
}

- (void)willMoveToWindow:(UIWindow *)window {
    if (!window && self == sg_held) restoreImmediate(@"the list left the screen");
    %orig;
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    SGRequireClasses(@[@"_TtC21Browse_BrowsePageImpl24BrowsePageViewController"]);
}
