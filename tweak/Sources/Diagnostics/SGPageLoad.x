#import "SGPageLoad.h"
#import "Core/SGCore.h"

static const NSTimeInterval kStep = 0.1, kSpan = 1.5;
static NSUInteger sg_watchGeneration;
static NSUInteger sg_watchesLogged;

static BOOL loadingClass(NSString *name) {
    static NSArray<NSString *> *words;
    if (!words) words = @[@"Shimmer", @"Skeleton", @"Placeholder", @"Loading", @"Spinner", @"ActivityIndicator", @"Veil"];
    for (NSString *word in words) if ([name rangeOfString:word options:NSCaseInsensitiveSearch].location != NSNotFound) return YES;
    return NO;
}

// What the screen shows, in one line; only views on screen and not hidden count.
static NSString *sample(UIWindow *window) {
    __block NSUInteger cells = 0, images = 0, texts = 0;
    NSMutableDictionary<NSString *, NSNumber *> *loading = [NSMutableDictionary dictionary];
    CGRect screen = window.bounds;
    SGForEachView(window, ^(UIView *v) {
        if (v.hidden || v.alpha < 0.02 || v.bounds.size.width < 1) return;
        BOOL cell = [v isKindOfClass:UICollectionViewCell.class] || [v isKindOfClass:UITableViewCell.class];
        BOOL image = [v isKindOfClass:UIImageView.class] && ((UIImageView *)v).image && v.bounds.size.width >= 24;
        BOOL text = [v isKindOfClass:UILabel.class] && ((UILabel *)v).text.length;
        NSString *name = NSStringFromClass(v.class);
        BOOL load = loadingClass(name);
        if (!cell && !image && !text && !load) return;
        if (!CGRectIntersectsRect(SGFrameIn(v, window), screen)) return;
        if (cell) cells++;
        if (image) images++;
        if (text) texts++;
        if (load) {
            NSString *key = [NSString stringWithFormat:@"%@ a%.2f", name.length > 48 ? [name substringFromIndex:name.length - 48] : name, v.alpha];
            loading[key] = @(loading[key].integerValue + 1);
        }
    });
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *key in [loading.allKeys sortedArrayUsingSelector:@selector(compare:)])
        [parts addObject:[NSString stringWithFormat:@"%@ x%@", key, loading[key]]];
    return [NSString stringWithFormat:@"cells %lu, pictures %lu, texts %lu, loading views [%@]", (unsigned long)cells,
            (unsigned long)images, (unsigned long)texts, [parts componentsJoinedByString:@"; "]];
}

static UIWindow *keyWindow(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) if (window.isKeyWindow) return window;
    }
    return nil;
}

void SGPageLoadWatch(UIView *view, NSString *why) {
    if (!NSThread.isMainThread || sg_watchesLogged >= 40) return;
    sg_watchesLogged++;
    NSUInteger generation = ++sg_watchGeneration;
    CFTimeInterval start = CACurrentMediaTime();
    __block NSString *last = nil;
    __weak UIView *weakView = view;
    __block void (^step)(void);
    void (^tick)(void) = ^{
        // A newer page replaces this one's watch.
        if (generation != sg_watchGeneration) { step = nil; return; }
        UIWindow *window = weakView.window ?: keyWindow();
        CFTimeInterval elapsed = CACurrentMediaTime() - start;
        if (window) {
            NSString *now = sample(window);
            if (![now isEqualToString:last]) {
                last = now;
                SGLog(@"[diag:page-load] %@ +%.0f ms: %@", why, elapsed * 1000, now);
            }
        }
        if (elapsed >= kSpan) { step = nil; return; }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kStep * NSEC_PER_SEC)), dispatch_get_main_queue(), step);
    };
    step = tick;
    dispatch_async(dispatch_get_main_queue(), step);
}

%hook SPNavigationController
- (void)pushViewController:(UIViewController *)page animated:(BOOL)animated {
    %orig;
    SGPageLoadWatch(((UINavigationController *)self).view, NSStringFromClass(page.class));
}
%end

%ctor {
    if (objc_getClass("SPNavigationController")) %init;
}
