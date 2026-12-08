// Frame-0 push skeletons on SPNavigationController (issue #19).
//
// Spotify wraps album and playlist pages in Navigation_PageAPIIntegrationImpl.MusicAppPageHostingViewController
// -> Tome_PageTemplateImpl.LoadableTemplateViewController, which does not instantiate CreativeWorkTemplateView
// or FTPViewController until ~300-500 ms after the push starts and then crossfades the inner page in over
// ~300 ms. Mounting SGRFieldVeil + SGRSkeleton directly on the pushed host view during pushViewController:
// keeps the skeleton visible from frame 0 of the slide-in and opaque above the child crossfade until
// SGRArtworkField adopts it and performs the single-frame reveal.
#import "Core/SGCore.h"
#import "Shared/Navigation/Links.h"
#import "SGRField.h"
#import <objc/message.h>

static const CFTimeInterval kRecentNavAge = 0.45;

static NSString *uriFromController(UIViewController *vc, int depth) {
    if (!vc || depth > 4) return nil;
    for (NSString *name in @[@"spt_pageURI", @"URI"]) {
        SEL selector = NSSelectorFromString(name);
        if (![vc respondsToSelector:selector]) continue;
        id value = ((id (*)(id, SEL))objc_msgSend)(vc, selector);
        NSString *uri = [value isKindOfClass:NSURL.class] ? ((NSURL *)value).absoluteString
                      : [value isKindOfClass:NSString.class] ? (NSString *)value : nil;
        if (uri.length) return uri;
    }
    for (UIViewController *child in vc.childViewControllers) {
        NSString *uri = uriFromController(child, depth + 1);
        if (uri.length) return uri;
    }
    return nil;
}

static NSString *stripQueryAndFragment(NSString *uri) {
    if (!uri.length) return nil;
    NSRange cut = [uri rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"?#"]];
    return cut.location == NSNotFound ? uri : [uri substringToIndex:cut.location];
}

%hook SPNavigationController
- (void)pushViewController:(UIViewController *)page animated:(BOOL)animated {
    NSString *recent = SGConsumeRecentNavigatedURI(kRecentNavAge);
    BOOL isHosting = page && [NSStringFromClass(page.class) containsString:@"MusicAppPageHostingViewController"];
    CGRect navBounds = ((UINavigationController *)self).viewIfLoaded.bounds;
    BOOL mounted = NO;
    if (page) {
        NSString *uri = uriFromController(page, 0);
        if (!uri.length && isHosting) uri = recent;
        NSString *clean = stripQueryAndFragment(uri);
        if (clean.length) mounted = SGRFieldRunPushSkeleton(page, clean, navBounds);
    }
    %orig;
    if (!mounted && page) {
        NSString *uri = uriFromController(page, 0);
        NSString *clean = stripQueryAndFragment(uri);
        UIView *loaded = page.viewIfLoaded;
        if (clean.length && (!loaded || !SGRFieldExistsInSubtree(loaded))) {
            SGRFieldRunPushSkeleton(page, clean, ((UINavigationController *)self).view.bounds);
        }
    }
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    SGRequireClasses(@[@"SPNavigationController"]);
}
