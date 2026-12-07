#import "SGPageLoad.h"
#import "Core/SGCore.h"

static const NSTimeInterval kStep = 0.1, kSpan = 1.5;
static NSUInteger sg_watchGeneration;
static NSUInteger sg_watchesLogged;

// Main thread only; one answer per class.
static BOOL loadingClass(Class cls) {
    static NSMutableDictionary<NSString *, NSNumber *> *answers;
    static NSArray<NSString *> *words;
    if (!answers) {
        answers = [NSMutableDictionary dictionary];
        words = @[@"shimmer", @"skeleton", @"placeholder", @"loading", @"spinner", @"activityindicator", @"veil"];
    }
    NSString *name = NSStringFromClass(cls);
    NSNumber *known = answers[name];
    if (known) return known.boolValue;
    NSString *lower = name.lowercaseString;
    BOOL load = NO;
    for (NSString *word in words) if ([lower containsString:word]) { load = YES; break; }
    answers[name] = @(load);
    return load;
}

typedef struct { NSUInteger cells, images, texts; } SGPageCounts;

// Hidden or see-through subtrees are skipped whole, so a tick costs the visible views only.
static void walk(UIView *v, UIWindow *window, SGPageCounts *counts, NSMutableDictionary<NSString *, NSNumber *> *loading) {
    if (v.hidden || v.alpha < 0.02 || v.bounds.size.width < 1) return;
    BOOL cell = [v isKindOfClass:UICollectionViewCell.class] || [v isKindOfClass:UITableViewCell.class];
    BOOL image = [v isKindOfClass:UIImageView.class] && ((UIImageView *)v).image && v.bounds.size.width >= 24;
    BOOL text = [v isKindOfClass:UILabel.class] && ((UILabel *)v).text.length;
    BOOL load = loadingClass(v.class);
    if ((cell || image || text || load) && CGRectIntersectsRect([v convertRect:v.bounds toView:window], window.bounds)) {
        if (cell) counts->cells++;
        if (image) counts->images++;
        if (text) counts->texts++;
        if (load) {
            NSString *name = NSStringFromClass(v.class);
            NSString *key = [NSString stringWithFormat:@"%@ a%.2f", name.length > 48 ? [name substringFromIndex:name.length - 48] : name, v.alpha];
            loading[key] = @(loading[key].integerValue + 1);
        }
    }
    for (UIView *sub in v.subviews) walk(sub, window, counts, loading);
}

// What the screen shows, in one line; only views on screen and not hidden count.
static NSString *sample(UIWindow *window) {
    SGPageCounts counts = {0, 0, 0};
    NSMutableDictionary<NSString *, NSNumber *> *loading = [NSMutableDictionary dictionary];
    walk(window, window, &counts, loading);
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *key in [loading.allKeys sortedArrayUsingSelector:@selector(compare:)])
        [parts addObject:[NSString stringWithFormat:@"%@ x%@", key, loading[key]]];
    return [NSString stringWithFormat:@"cells %lu, pictures %lu, texts %lu, loading views [%@]", (unsigned long)counts.cells,
            (unsigned long)counts.images, (unsigned long)counts.texts, [parts componentsJoinedByString:@"; "]];
}

static UIWindow *keyWindow(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) if (window.isKeyWindow) return window;
    }
    return nil;
}

void SGPageLoadWatch(UIView *view, NSString *why) {
    // Only while Bug mark is on (Diagnostics/SGBugMark.m's key): the owner is testing then, and nobody else pays for it.
    if (!NSThread.isMainThread || sg_watchesLogged >= 40 || !SGHidden(@"spotifyglass.bugmark")) return;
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
