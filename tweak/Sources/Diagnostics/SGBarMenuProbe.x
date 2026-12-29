// [DIAG:bar-menu] Mode C read-only probe for Redesigned UI: discovers how Spotify 9.2.10
// constructs/presents ContextMenu_InternalImpl.ContextMenuViewController for the playing track
// when the full-screen player is closed, and whether HeaderElementsUnit / its More button
// stay alive after dismissal. Makes zero behavioral or UI changes.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "Core/SGCore.h"

static __weak UIViewController *sg_headerUnit;
static __weak UIControl *sg_playerMore;
static __weak UIControl *sg_lastLoggedMore;
static NSUInteger sg_moreLogs;
static NSUInteger sg_presentLogs;
static NSUInteger sg_disappearLogs;

static NSString *safeUTF8(const char *cstr) {
    return cstr ? ([NSString stringWithUTF8String:cstr] ?: @"?") : @"?";
}

static BOOL containsAny(const char *haystack, const char *const *needles, size_t count) {
    for (size_t i = 0; i < count; i++) {
        if (strstr(haystack, needles[i]) != NULL) return YES;
    }
    return NO;
}

static void appendWrapped(NSMutableString *out, NSString *prefix, NSArray<NSString *> *items) {
    if (!items.count) {
        [out appendFormat:@"%@ (none)\n", prefix];
        return;
    }
    NSMutableString *line = [NSMutableString stringWithString:prefix];
    for (NSString *item in items) {
        NSUInteger added = item.length + 2;
        if (line.length > prefix.length && line.length + added > 700) {
            [out appendFormat:@"%@\n", line];
            line = [NSMutableString stringWithFormat:@"  %@", item];
        } else {
            if (line.length > prefix.length) [line appendString:@","];
            [line appendFormat:@" %@", item];
        }
    }
    [out appendFormat:@"%@\n", line];
}

static BOOL isSkippedInstanceMethod(const char *name) {
    return strcmp(name, ".cxx_destruct") == 0
        || strcmp(name, "dealloc") == 0
        || strcmp(name, "init") == 0
        || strcmp(name, "initWithCoder:") == 0
        || strcmp(name, "initWithNibName:bundle:") == 0;
}

static NSString *dumpClassMeta(Class cls) {
    if (!cls) return nil;
    Class superCls = class_getSuperclass(cls);
    NSMutableString *out = [NSMutableString stringWithFormat:@"[%@] super=%@\n",
                            safeUTF8(class_getName(cls)),
                            superCls ? safeUTF8(class_getName(superCls)) : @"(none)"];

    unsigned int ivarCount = 0;
    Ivar *ivars = class_copyIvarList(cls, &ivarCount);
    NSMutableArray<NSString *> *ivarItems = [NSMutableArray array];
    for (unsigned int i = 0; ivars && i < ivarCount && ivarItems.count < 40; i++) {
        const char *name = ivar_getName(ivars[i]);
        const char *enc = ivar_getTypeEncoding(ivars[i]);
        [ivarItems addObject:[NSString stringWithFormat:@"%@(%@)", safeUTF8(name), safeUTF8(enc)]];
    }
    if (ivars) free(ivars);
    appendWrapped(out, @"  ivars:", ivarItems);

    unsigned int mCount = 0;
    Method *methods = class_copyMethodList(cls, &mCount);
    NSMutableArray<NSString *> *imethodItems = [NSMutableArray array];
    for (unsigned int i = 0; methods && i < mCount && imethodItems.count < 60; i++) {
        SEL sel = method_getName(methods[i]);
        const char *name = sel ? sel_getName(sel) : NULL;
        if (!name || isSkippedInstanceMethod(name)) continue;
        [imethodItems addObject:safeUTF8(name)];
    }
    if (methods) free(methods);
    appendWrapped(out, @"  imethods:", imethodItems);

    Class meta = object_getClass(cls);
    unsigned int cmCount = 0;
    Method *cmethods = meta ? class_copyMethodList(meta, &cmCount) : NULL;
    NSMutableArray<NSString *> *cmethodItems = [NSMutableArray array];
    for (unsigned int i = 0; cmethods && i < cmCount && cmethodItems.count < 20; i++) {
        SEL sel = method_getName(cmethods[i]);
        const char *name = sel ? sel_getName(sel) : NULL;
        if (!name) continue;
        [cmethodItems addObject:safeUTF8(name)];
    }
    if (cmethods) free(cmethods);
    appendWrapped(out, @"  cmethods:", cmethodItems);

    return out;
}

static void scanRuntimeClasses(void) {
    static const char *const kBarMatch[] = {"NowPlaying_Bar", "CompactNowPlaying"};
    static const char *const kCtxInclude[] = {
        "Presenter", "Factory", "Action", "Trigger", "Launcher", "Bridge",
        "Coordinator", "Handler", "Service", "Provider", "Router",
        "NowPlaying", "Track", "Bar", "URI", "Page",
    };
    static const char *const kCtxExclude[] = {
        "Cell", "Row", "Theme", "Style", "Analytics", "UBI", "Logger",
        "Spec", "Mock", "Test",
    };
    static const char *const kUriInclude[] = {"ContextMenu", "NowPlaying", "Track"};
    static const char *const kMetaMatch[] = {"Presenter", "Launcher", "Router", "NowPlaying"};

    unsigned int count = 0;
    Class *classes = objc_copyClassList(&count);
    NSMutableArray<NSString *> *barClasses = [NSMutableArray array];
    NSMutableArray<NSString *> *ctxClasses = [NSMutableArray array];
    NSMutableArray<NSString *> *uriClasses = [NSMutableArray array];
    NSMutableArray<NSString *> *extraMetaNames = [NSMutableArray array];

    for (unsigned int i = 0; classes && i < count; i++) {
        const char *name = class_getName(classes[i]);
        if (!name) continue;
        if (barClasses.count < 60 && containsAny(name, kBarMatch, sizeof(kBarMatch) / sizeof(kBarMatch[0]))) {
            [barClasses addObject:safeUTF8(name)];
        }
        if (ctxClasses.count < 120
            && strstr(name, "ContextMenu") != NULL
            && containsAny(name, kCtxInclude, sizeof(kCtxInclude) / sizeof(kCtxInclude[0]))
            && !containsAny(name, kCtxExclude, sizeof(kCtxExclude) / sizeof(kCtxExclude[0]))) {
            NSString *nsName = safeUTF8(name);
            [ctxClasses addObject:nsName];
            if (extraMetaNames.count < 8
                && containsAny(name, kMetaMatch, sizeof(kMetaMatch) / sizeof(kMetaMatch[0]))) {
                [extraMetaNames addObject:nsName];
            }
        }
        if (uriClasses.count < 30
            && strstr(name, "URISubtypeHandler") != NULL
            && containsAny(name, kUriInclude, sizeof(kUriInclude) / sizeof(kUriInclude[0]))) {
            [uriClasses addObject:safeUTF8(name)];
        }
    }
    if (classes) free(classes);

    NSMutableString *classDump = [NSMutableString string];
    appendWrapped(classDump, [NSString stringWithFormat:@"bar(%lu):", (unsigned long)barClasses.count], barClasses);
    appendWrapped(classDump, [NSString stringWithFormat:@"ctx(%lu):", (unsigned long)ctxClasses.count], ctxClasses);
    appendWrapped(classDump, [NSString stringWithFormat:@"uri(%lu):", (unsigned long)uriClasses.count], uriClasses);
    SGLogLong(@"[DIAG:bar-menu] classes", classDump);

    NSArray<NSString *> *fixedNames = @[
        @"_TtC18NowPlaying_BarImpl27NowPlayingBarViewController",
        @"_TtC18NowPlaying_BarImpl36NowPlayingBarContainerViewController",
        @"_TtC22NowPlaying_BarPageImpl31CompactNowPlayingViewController",
        @"_TtC20NowPlaying_ModesImpl18HeaderElementsUnit",
        @"_TtC24ContextMenu_InternalImpl25ContextMenuViewController",
    ];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    NSMutableString *metaDump = [NSMutableString string];
    for (NSString *name in [fixedNames arrayByAddingObjectsFromArray:extraMetaNames]) {
        if ([seen containsObject:name]) continue;
        [seen addObject:name];
        Class cls = NSClassFromString(name);
        if (!cls) {
            [metaDump appendFormat:@"[%@] missing\n", name];
            continue;
        }
        NSString *meta = dumpClassMeta(cls);
        if (meta) [metaDump appendString:meta];
    }
    SGLogLong(@"[DIAG:bar-menu] meta", metaDump);
}

static NSString *describeGestures(UIView *view, NSString *label) {
    if (!view) return [NSString stringWithFormat:@"%@: (nil)", label];
    NSMutableArray<NSString *> *items = [NSMutableArray array];
    for (UIGestureRecognizer *gr in view.gestureRecognizers) {
        NSString *del = gr.delegate ? safeUTF8(class_getName([gr.delegate class])) : @"nil";
        [items addObject:[NSString stringWithFormat:@"%@(en=%d,del=%@)",
                          safeUTF8(class_getName([gr class])), gr.enabled ? 1 : 0, del]];
    }
    return [NSString stringWithFormat:@"%@ %@: [%@]",
            label, safeUTF8(class_getName([view class])), [items componentsJoinedByString:@", "]];
}

static NSString *describeControlTargets(UIControl *control) {
    if (!control) return @"(nil)";
    NSMutableString *out = [NSMutableString stringWithFormat:@"cls=%@ id=%@ events=0x%lx",
                            safeUTF8(class_getName([control class])),
                            control.accessibilityIdentifier ?: @"(nil)",
                            (unsigned long)control.allControlEvents];
    NSMutableArray<NSString *> *targetItems = [NSMutableArray array];
    for (id target in control.allTargets) {
        NSString *tName = safeUTF8(class_getName([target class]));
        NSArray<NSString *> *touchUp = [control actionsForTarget:target forControlEvent:UIControlEventTouchUpInside];
        NSArray<NSString *> *primary = [control actionsForTarget:target forControlEvent:UIControlEventPrimaryActionTriggered];
        NSArray<NSString *> *touchDown = [control actionsForTarget:target forControlEvent:UIControlEventTouchDown];
        [targetItems addObject:[NSString stringWithFormat:@"%@(up=[%@],pri=[%@],dn=[%@])",
                                tName,
                                [touchUp componentsJoinedByString:@"|"] ?: @"",
                                [primary componentsJoinedByString:@"|"] ?: @"",
                                [touchDown componentsJoinedByString:@"|"] ?: @""]];
    }
    [out appendFormat:@" targets=[%@]", [targetItems componentsJoinedByString:@", "]];

    if ([control respondsToSelector:@selector(enumerateEventHandlers:)]) {
        NSMutableArray<NSString *> *handlers = [NSMutableArray array];
        [control enumerateEventHandlers:^(UIAction *action, id target, SEL actionSelector, UIControlEvents controlEvents, BOOL *stop) {
            if (action) {
                [handlers addObject:[NSString stringWithFormat:@"action(title=%@,id=%@,ev=0x%lx)",
                                     action.title ?: @"", action.identifier ?: @"", (unsigned long)controlEvents]];
            } else {
                [handlers addObject:[NSString stringWithFormat:@"ts(t=%@,s=%@,ev=0x%lx)",
                                     target ? safeUTF8(class_getName([target class])) : @"nil",
                                     actionSelector ? safeUTF8(sel_getName(actionSelector)) : @"nil",
                                     (unsigned long)controlEvents]];
            }
        }];
        [out appendFormat:@" handlers=[%@]", [handlers componentsJoinedByString:@", "]];
    }
    return out;
}

static BOOL isContextMenuController(UIViewController *vc, int depth) {
    if (!vc || depth > 3) return NO;
    static Class ctxClass;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        ctxClass = NSClassFromString(@"_TtC24ContextMenu_InternalImpl25ContextMenuViewController");
    });
    if (!ctxClass) return NO;
    if ([vc isKindOfClass:ctxClass]) return YES;
    if ([vc isKindOfClass:UINavigationController.class]) {
        UIViewController *first = ((UINavigationController *)vc).viewControllers.firstObject;
        if (first && [first isKindOfClass:ctxClass]) return YES;
    }
    for (UIViewController *child in vc.childViewControllers) {
        if (isContextMenuController(child, depth + 1)) return YES;
    }
    return NO;
}

%hook _TtC18NowPlaying_BarImpl27NowPlayingBarViewController
- (void)viewDidLayoutSubviews {
    %orig;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        UIViewController *vc = (UIViewController *)self;
        scanRuntimeClasses();

        UIViewController *parent = vc.parentViewController;
        NSMutableArray<NSString *> *children = [NSMutableArray array];
        for (UIViewController *child in vc.childViewControllers) {
            [children addObject:safeUTF8(class_getName([child class]))];
        }
        SGLog(@"[DIAG:bar-menu] bar parent=%@ children=[%@]",
              parent ? safeUTF8(class_getName([parent class])) : @"nil",
              [children componentsJoinedByString:@", "]);

        NSMutableString *gestures = [NSMutableString string];
        [gestures appendFormat:@"%@\n", describeGestures(vc.viewIfLoaded, @"bar.view")];
        [gestures appendFormat:@"%@\n", describeGestures(parent.viewIfLoaded, @"parent.view")];
        if (vc.viewIfLoaded) {
            __block NSUInteger surfaceCount = 0;
            SGForEachView(vc.viewIfLoaded, ^(UIView *view) {
                if (surfaceCount >= 4) return;
                BOOL isBarId = [view.accessibilityIdentifier isEqualToString:@"SPTNowPlayingBar"];
                BOOL isSurface = strstr(class_getName([view class]) ?: "", "BarCardPresentationSurface") != NULL;
                if (isBarId || isSurface) {
                    surfaceCount++;
                    [gestures appendFormat:@"%@\n", describeGestures(view, @"surface")];
                }
            });
        }
        SGLogLong(@"[DIAG:bar-menu] gestures", gestures);
    });
}
%end

%hook _TtC20NowPlaying_ModesImpl18HeaderElementsUnit
- (void)viewDidLayoutSubviews {
    %orig;
    UIViewController *vc = (UIViewController *)self;
    sg_headerUnit = vc;
    UIView *root = vc.viewIfLoaded;
    if (!root) return;
    __block UIControl *found = nil;
    SGForEachView(root, ^(UIView *view) {
        if (!found && [view isKindOfClass:UIControl.class] && [view.accessibilityIdentifier isEqualToString:@"Context menu"]) {
            found = (UIControl *)view;
        }
    });
    if (found) {
        sg_playerMore = found;
        if (found != sg_lastLoggedMore && sg_moreLogs < 3) {
            sg_lastLoggedMore = found;
            sg_moreLogs++;
            NSMutableArray<NSString *> *subs = [NSMutableArray array];
            for (UIView *sub in found.subviews) {
                [subs addObject:safeUTF8(class_getName([sub class]))];
            }
            SGLogLong(@"[DIAG:bar-menu] more",
                      [NSString stringWithFormat:@"%@\n  subviews=[%@]",
                       describeControlTargets(found),
                       [subs componentsJoinedByString:@", "]]);
        }
    }
}
%end

%hook UIViewController
- (void)presentViewController:(UIViewController *)presented animated:(BOOL)animated completion:(void (^)(void))completion {
    if (sg_presentLogs < 6 && isContextMenuController(presented, 0)) {
        sg_presentLogs++;
        UIViewController *presenter = (UIViewController *)self;
        UIWindow *win = presenter.viewIfLoaded.window;
        NSMutableString *dump = [NSMutableString stringWithFormat:
                                 @"#%lu presenter=%@ window=%@ presented=%@ headerUnit=%d playerMore=%d\n",
                                 (unsigned long)sg_presentLogs,
                                 safeUTF8(class_getName([presenter class])),
                                 win ? safeUTF8(class_getName([win class])) : @"nil",
                                 safeUTF8(class_getName([presented class])),
                                 sg_headerUnit != nil ? 1 : 0,
                                 sg_playerMore != nil ? 1 : 0];
        NSArray<NSString *> *frames = [NSThread callStackSymbols];
        NSUInteger limit = MIN((NSUInteger)18, frames.count);
        for (NSUInteger i = 0; i < limit; i++) {
            [dump appendFormat:@"  %@\n", frames[i]];
        }
        SGLogLong(@"[DIAG:bar-menu] present", dump);
    }
    %orig;
}
%end

%hook _TtC21NowPlaying_ScrollImpl27NPVBackgroundViewController
- (void)viewDidDisappear:(BOOL)animated {
    %orig;
    if (sg_disappearLogs < 3) {
        sg_disappearLogs++;
        NSUInteger seq = sg_disappearLogs;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            UIViewController *header = sg_headerUnit;
            UIControl *more = sg_playerMore;
            SGLog(@"[DIAG:bar-menu] after-dismiss #%lu headerUnit=%d headerInWindow=%d playerMore=%d moreInWindow=%d moreTargets=%lu",
                  (unsigned long)seq,
                  header != nil ? 1 : 0,
                  header.viewIfLoaded.window != nil ? 1 : 0,
                  more != nil ? 1 : 0,
                  more.window != nil ? 1 : 0,
                  (unsigned long)more.allTargets.count);
        });
    }
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    SGRequireClasses(@[
        @"_TtC18NowPlaying_BarImpl27NowPlayingBarViewController",
        @"_TtC20NowPlaying_ModesImpl18HeaderElementsUnit",
        @"_TtC24ContextMenu_InternalImpl25ContextMenuViewController",
        @"_TtC21NowPlaying_ScrollImpl27NPVBackgroundViewController",
    ]);
}
