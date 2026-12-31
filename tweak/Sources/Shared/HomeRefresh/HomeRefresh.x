// Home refresh control (works under both Native and Redesigned UI):
// On Spotify 9.2.2+, Home_EvoPageImpl.EvoLoadableResourceViewController -viewDidDisappear: only calls super
// and publishes .disappeared to viewAppearancePublisher; when Home reappears, PageStructureLogic.update
// sees the .disappeared -> .appeared transition and emits a refetch (bypassing cache when PubSub
// hm://casita/v1/new-content invalidated the feed). Suppressing -viewDidDisappear:'s publish keeps
// model.viewAppearance at .appeared so tab switches and returns leave the loaded feed and scroll intact,
// while cold launch, filter switches, and user Pull-to-Refresh (-refresh) continue working normally.
//
// Because Spotify wraps EvoLoadableResourceViewController in a KVO subclass at runtime
// (NSKVONotifying_Home_EvoPageImpl.EvoLoadableResourceViewController), calling super MUST resolve
// class_getSuperclass(evoClass) from the base class rather than object_getClass(self).
//
// Mode B probes ([DIAG:home-ptr]) log only when Bug mark is on and cap at 60 lines per launch so iPhone
// testing on Spotify 9.2.10 catches any extra foreground refetch path.
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdatomic.h>
#import <time.h>
#import "Core/SGCore.h"
#import "Settings/SGModPage.h"
#import "HomeRefresh.h"

static BOOL sg_noAutoRefresh;
static BOOL sg_diag;
static _Atomic uint64_t sg_lastUserRefreshNs;
static _Atomic uint32_t sg_diagLines;
static const uint32_t kDiagLineCap = 60;

BOOL SGHomeNoAutoRefreshEnabled(void) {
    return sg_noAutoRefresh;
}

SGModRow *SGHomeNoAutoRefreshRow(void) {
    return SGOptionRow(@"Keep feed on return",
                       @"Stops Home from reloading when you switch tabs or return to it",
                       SGKeyHomeNoAutoRefresh);
}

static id homeReloadFlags(NSString *key) {
    if ([key isEqualToString:@"ios-feature-contextualattributesmanager.home_reload_enabled"] ||
        [key isEqualToString:@"ios-home-evopage-impl.reload_on_video_settings_changed"]) {
        return @NO;
    }
    return nil;
}

static BOOL hasPullToRefreshView(UIViewController *vc) {
    UIView *root = vc.viewIfLoaded;
    if (!root) return NO;
    for (UIView *sub in root.subviews) {
        if (SGClassEndsWith(sub.class, @"HomePullToRefreshControl")) return YES;
        if ([sub isKindOfClass:UICollectionView.class]) {
            for (UIView *inner in sub.subviews) {
                if (SGClassEndsWith(inner.class, @"HomePullToRefreshControl")) return YES;
            }
        }
    }
    return NO;
}

static BOOL canLogDiag(void) {
    if (!sg_diag) return NO;
    if (atomic_load_explicit(&sg_diagLines, memory_order_relaxed) >= kDiagLineCap) return NO;
    uint32_t prev = atomic_fetch_add_explicit(&sg_diagLines, 1, memory_order_relaxed);
    return prev < kDiagLineCap;
}

static void logHomeAppear(UIViewController *vc, const char *clsTag) {
    if (canLogDiag()) {
        SGLog(@"[DIAG:home-ptr] %s viewDidAppear: noAutoRefresh=%d ptrView=%d",
              clsTag, sg_noAutoRefresh, hasPullToRefreshView(vc));
    }
}

static void markUserRefresh(const char *clsTag) {
    atomic_store_explicit(&sg_lastUserRefreshNs, clock_gettime_nsec_np(CLOCK_UPTIME_RAW), memory_order_relaxed);
    if (canLogDiag()) {
        SGLog(@"[DIAG:home-ptr] %s refresh: user PTR triggered", clsTag);
    }
}

static void callSuperViewDidDisappear(UIViewController *vc, Class baseCls, BOOL animated, const char *clsTag) {
    Class superCls = baseCls ? class_getSuperclass(baseCls) : UIViewController.class;
    struct objc_super sup = { .receiver = vc, .super_class = superCls };
    ((void (*)(struct objc_super *, SEL, BOOL))objc_msgSendSuper)(&sup, @selector(viewDidDisappear:), animated);
    if (canLogDiag()) {
        SGLog(@"[DIAG:home-ptr] %s viewDidDisappear: suppressed (super=%@)", clsTag, NSStringFromClass(superCls));
    }
}

%group HomeRefresh
%hook _TtC16Home_EvoPageImpl33EvoLoadableResourceViewController
- (void)viewDidDisappear:(BOOL)animated {
    if (!sg_noAutoRefresh) {
        %orig;
        if (canLogDiag()) {
            SGLog(@"[DIAG:home-ptr] Evo viewDidDisappear: pass-through (noAutoRefresh=0)");
        }
        return;
    }
    static Class evoClass;
    if (!evoClass) evoClass = NSClassFromString(@"_TtC16Home_EvoPageImpl33EvoLoadableResourceViewController");
    callSuperViewDidDisappear((UIViewController *)self, evoClass, animated, "Evo");
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    logHomeAppear((UIViewController *)self, "Evo");
}

- (void)refresh {
    markUserRefresh("Evo");
    %orig;
}
%end
%end

// Spotify 9.2.10 has a second Home page controller class with the same lifecycle methods.
%group HomeRefreshIA
%hook _TtC16Home_EvoPageImpl39HomeIAEvoLoadableResourceViewController
- (void)viewDidDisappear:(BOOL)animated {
    if (!sg_noAutoRefresh) {
        %orig;
        if (canLogDiag()) {
            SGLog(@"[DIAG:home-ptr] HomeIA viewDidDisappear: pass-through (noAutoRefresh=0)");
        }
        return;
    }
    static Class iaClass;
    if (!iaClass) iaClass = NSClassFromString(@"_TtC16Home_EvoPageImpl39HomeIAEvoLoadableResourceViewController");
    callSuperViewDidDisappear((UIViewController *)self, iaClass, animated, "HomeIA");
}

- (void)viewDidAppear:(BOOL)animated {
    %orig;
    logHomeAppear((UIViewController *)self, "HomeIA");
}

- (void)refresh {
    markUserRefresh("HomeIA");
    %orig;
}
%end
%end

%group HomeRefreshNetDiag
%hook NSURLSessionTask
- (void)resume {
    NSString *path = nil;
    if (sg_diag) {
        NSString *candidate = ((NSURLSessionTask *)self).currentRequest.URL.path;
        if (candidate.length && ([candidate containsString:@"/casita/v1/home"] ||
                                 [candidate containsString:@"/casita/v1-beta/slot-content"])) {
            path = candidate;
        }
    }
    %orig;
    if (!path) return;
    uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    uint64_t last = atomic_load_explicit(&sg_lastUserRefreshNs, memory_order_relaxed);
    BOOL fromPTR = (last > 0 && now >= last && (now - last) < 3ULL * NSEC_PER_SEC);
    if (canLogDiag()) {
        SGLog(@"[DIAG:home-ptr] fetch %@ fromPTR=%d noAutoRefresh=%d", path, fromPTR, sg_noAutoRefresh);
    }
}
%end
%end

%ctor {
    sg_noAutoRefresh = SGHidden(SGKeyHomeNoAutoRefresh);
    sg_diag = SGHidden(@"spotifyglass.bugmark");
    // Registered regardless of the switch so flag rows reflect the locked state when stored on.
    // Pull to refresh is intentionally NOT forced here: it has its own independent toggle.
    SGRegisterFlagForcer(YES,
        ^id(NSString *key) { return sg_noAutoRefresh ? homeReloadFlags(key) : nil; },
        ^id(NSString *key) { return SGHidden(SGKeyHomeNoAutoRefresh) ? homeReloadFlags(key) : nil; });
    if (sg_noAutoRefresh || sg_diag) {
        %init(HomeRefresh);
        SGRequireClasses(@[@"_TtC16Home_EvoPageImpl33EvoLoadableResourceViewController"]);
        if (SGFindClass(@"_TtC16Home_EvoPageImpl39HomeIAEvoLoadableResourceViewController")) {
            %init(HomeRefreshIA);
        }
    }
    if (sg_diag) {
        %init(HomeRefreshNetDiag);
    }
}
