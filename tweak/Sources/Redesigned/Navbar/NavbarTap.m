// A finger's tap on the redesign's tab bars, passed on to Spotify's hidden bar (Navbar.h).
#import "Core/SGCore.h"
#import "Navbar.h"
#import "Shared/Haptics/Haptics.h"
#import "Shared/Navigation/TabItems.h"

static UIViewController *shownIn(UIViewController *container) {
    if (![container respondsToSelector:@selector(selectedViewController)]) return nil;
    return ((UIViewController *(*)(id, SEL))objc_msgSend)(container, @selector(selectedViewController));
}

UINavigationController *SGRNavigationIn(UIViewController *page) {
    if (!page) return nil;
    if ([page isKindOfClass:UINavigationController.class]) return (UINavigationController *)page;
    if ([page isKindOfClass:UITabBarController.class]) return SGRNavigationIn(((UITabBarController *)page).selectedViewController);
    for (UIViewController *child in page.childViewControllers) {
        UINavigationController *found = SGRNavigationIn(child);
        if (found) return found;
    }
    return nil;
}

static void visitVisibleViews(UIView *view, BOOL *stop, void (^visitor)(UIView *v, BOOL *stop)) {
    if (*stop || !view || view.hidden || view.alpha < 0.01) return;
    visitor(view, stop);
    if (*stop) return;
    for (UIView *sub in view.subviews) {
        visitVisibleViews(sub, stop, visitor);
        if (*stop) return;
    }
}

UIScrollView *SGRPrimaryScrollViewIn(UIView *root) {
    if (!root || !root.window) return nil;
    __block UIScrollView *overlay = nil;
    __block UIScrollView *best = nil;
    __block BOOL bestScrolled = NO;
    __block CGFloat bestArea = 0;
    __block BOOL bestScrollsToTop = NO;
    BOOL stop = NO;
    visitVisibleViews(root, &stop, ^(UIView *v, BOOL *stopWalk) {
        if (![v isKindOfClass:UIScrollView.class]) return;
        UIScrollView *sv = (UIScrollView *)v;
        if (!sv.window || !sv.scrollEnabled) return;
        UIEdgeInsets inset = sv.adjustedContentInset;
        CGFloat travel = sv.contentSize.height + inset.top + inset.bottom - sv.bounds.size.height;
        if (travel <= 1.0) return;
        NSString *ident = sv.accessibilityIdentifier;
        if ([ident isEqualToString:@"PCFFTabLayoutViewController.overlayScrollView"]) {
            overlay = sv;
            *stopWalk = YES;
            return;
        }
        if ([ident isEqualToString:@"PCFFTabLayoutViewController.containerScrollView"]) return;
        if (SGClassNamed(sv.class, @"_UICollectionViewOrthogonalScrollView")) return;
        if (sv.bounds.size.height < 200.0) return;
        BOOL scrolled = sv.contentOffset.y > -inset.top + 1.0;
        CGFloat area = sv.bounds.size.width * sv.bounds.size.height;
        BOOL scrollsToTop = sv.scrollsToTop;
        BOOL better = !best;
        if (!better && scrolled != bestScrolled) better = scrolled;
        else if (!better && fabs(area - bestArea) > 0.5) better = area > bestArea;
        else if (!better && scrollsToTop != bestScrollsToTop) better = scrollsToTop;
        if (better) {
            best = sv;
            bestScrolled = scrolled;
            bestArea = area;
            bestScrollsToTop = scrollsToTop;
        }
    });
    return overlay ?: best;
}

BOOL SGRScrollPageToTop(UIViewController *page) {
    UIScrollView *list = SGRPrimaryScrollViewIn(page.viewIfLoaded);
    if (!list || !list.window || list.hidden || list.alpha < 0.01 || list.isDragging || list.isTracking) return NO;
    CGFloat topY = -list.adjustedContentInset.top;
    if (list.contentOffset.y <= topY + 1.0) return NO;
    [list setContentOffset:CGPointMake(list.contentOffset.x, topY) animated:YES];
    return YES;
}

BOOL SGRScrollToTopFallbackIfIdle(UIViewController *rootPage, BOOL (^stillSame)(void), BOOL (^runTap)(void)) {
    UINavigationController *nav = SGRNavigationIn(rootPage);
    UIViewController *topBefore = nav.topViewController ?: rootPage;
    BOOL atRoot = !nav || nav.viewControllers.count <= 1;
    UIScrollView *list = atRoot ? SGRPrimaryScrollViewIn(topBefore.viewIfLoaded) : nil;
    CGFloat beforeOffset = list ? list.contentOffset.y + list.adjustedContentInset.top : 0;

    BOOL ok = runTap ? runTap() : YES;
    if (!ok || !list || beforeOffset <= 1.0) return ok;
    if ((stillSame && !stillSame()) || (nav && nav.topViewController != topBefore)) return ok;

    __weak UIScrollView *weakList = list;
    __weak UINavigationController *weakNav = nav;
    __weak UIViewController *weakTop = topBefore;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.06 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIScrollView *strongList = weakList;
        UINavigationController *strongNav = weakNav;
        UIViewController *strongTop = weakTop;
        if (!strongList || !strongList.window || strongList.hidden || strongList.alpha < 0.01) return;
        if (stillSame && !stillSame()) return;
        if (strongNav && strongNav.topViewController != strongTop) return;
        if (strongList.isTracking || strongList.isDragging) return;
        CGFloat topY = -strongList.adjustedContentInset.top;
        CGFloat nowOffset = strongList.contentOffset.y - topY;
        if (nowOffset <= 1.0 || nowOffset < beforeOffset - 1.0) return;
        [strongList setContentOffset:CGPointMake(strongList.contentOffset.x, topY) animated:YES];
        SGPlayTabFeedback();
    });
    return ok;
}

void SGRNavbarPassTap(UIView *source, UIView *stockBar, UIView *was) {
    if (SGRIsFriendsTabSource(source)) {
        forwardTap(source);
        return;
    }
    // Create pops its menu and opens no tab. The row holds it in a wrapper of Spotify's.
    BOOL create = SGFirstView(source, ^BOOL(UIView *v) { return SGClassNamed(v.class, @"CreateMenuTabBarItemView"); }) != nil;
    if (create) {
        forwardTap(source);
        return;
    }
    BOOL own = SGClassIs(source.class, @"SGRTabItemView"), another = own ? source != was : was != nil;
    SGTabTap *tap = own || another ? nil : SGTabTapBegan(stockBar);
    if (!own && !another && !SGRIsSearchTab(source) && isActive(source)) {
        UIViewController *container = containerOf(stockBar);
        UIViewController *shownBefore = shownIn(container);
        __weak UIViewController *weakContainer = container;
        __weak UIViewController *weakShown = shownBefore;
        SGRScrollToTopFallbackIfIdle(shownBefore, ^BOOL {
            return weakContainer && weakShown && shownIn(weakContainer) == weakShown;
        }, ^BOOL {
            return forwardTap(source);
        });
    } else {
        forwardTap(source);
    }
    if (another) SGPlayTabFeedback();
    else SGTabTapDone(tap);
}
