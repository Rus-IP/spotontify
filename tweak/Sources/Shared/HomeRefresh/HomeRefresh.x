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
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "Settings/SGModPage.h"
#import "HomeRefresh.h"

static BOOL sg_noAutoRefresh;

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

static void callSuperViewDidDisappear(UIViewController *vc, Class baseCls, BOOL animated) {
    Class superCls = baseCls ? class_getSuperclass(baseCls) : UIViewController.class;
    struct objc_super sup = { .receiver = vc, .super_class = superCls };
    ((void (*)(struct objc_super *, SEL, BOOL))objc_msgSendSuper)(&sup, @selector(viewDidDisappear:), animated);
}

%group HomeRefresh
%hook _TtC16Home_EvoPageImpl33EvoLoadableResourceViewController
- (void)viewDidDisappear:(BOOL)animated {
    if (!sg_noAutoRefresh) {
        %orig;
        return;
    }
    static Class evoClass;
    if (!evoClass) evoClass = NSClassFromString(@"_TtC16Home_EvoPageImpl33EvoLoadableResourceViewController");
    callSuperViewDidDisappear((UIViewController *)self, evoClass, animated);
}
%end
%end

// Spotify 9.2.10 has a second Home page controller class with the same lifecycle methods.
%group HomeRefreshIA
%hook _TtC16Home_EvoPageImpl39HomeIAEvoLoadableResourceViewController
- (void)viewDidDisappear:(BOOL)animated {
    if (!sg_noAutoRefresh) {
        %orig;
        return;
    }
    static Class iaClass;
    if (!iaClass) iaClass = NSClassFromString(@"_TtC16Home_EvoPageImpl39HomeIAEvoLoadableResourceViewController");
    callSuperViewDidDisappear((UIViewController *)self, iaClass, animated);
}
%end
%end

%ctor {
    sg_noAutoRefresh = SGHidden(SGKeyHomeNoAutoRefresh);
    // Registered regardless of the switch so flag rows reflect the locked state when stored on.
    // Pull to refresh is intentionally NOT forced here: it has its own independent toggle.
    SGRegisterFlagForcer(YES,
        ^id(NSString *key) { return sg_noAutoRefresh ? homeReloadFlags(key) : nil; },
        ^id(NSString *key) { return SGHidden(SGKeyHomeNoAutoRefresh) ? homeReloadFlags(key) : nil; });
    if (sg_noAutoRefresh) {
        %init(HomeRefresh);
        SGRequireClasses(@[@"_TtC16Home_EvoPageImpl33EvoLoadableResourceViewController"]);
        if (SGFindClass(@"_TtC16Home_EvoPageImpl39HomeIAEvoLoadableResourceViewController")) {
            %init(HomeRefreshIA);
        }
    }
}
