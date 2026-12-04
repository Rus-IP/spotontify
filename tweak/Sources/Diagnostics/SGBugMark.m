// See SGBugMark.h.
#import <objc/runtime.h>
#import <UIKit/UIGestureRecognizerSubclass.h>
#import "Core/SGCore.h"
#import "Diagnostics.h"
#import "SGBugMark.h"

// Marks whose files are kept; an older mark's screenshot and tree are deleted as a new one is made.
static const NSInteger kKeptMarks = 20;
// Longer than a long press of Spotify's own, so a three-finger hold that means something else rarely makes a mark.
static const NSTimeInterval kHold = 0.8;

static char kRecognizerKey;
static id sg_windowObserver;

static NSString *markDirectory(void) {
    NSString *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    return [caches stringByAppendingPathComponent:@"Vitrine/Launch"];
}

static NSString *markPath(NSInteger number, NSString *extension) {
    return [markDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"mark-%ld.%@", (long)number, extension]];
}

NSArray<NSURL *> *SGBugMarkFiles(void) {
    NSString *directory = markDirectory();
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory error:nil]) {
        if ([name hasPrefix:@"mark-"]) [names addObject:name];
    }
    // By number, then the screenshot before the tree.
    [names sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        NSInteger na = [a substringFromIndex:5].integerValue, nb = [b substringFromIndex:5].integerValue;
        if (na != nb) return na < nb ? NSOrderedAscending : NSOrderedDescending;
        return [a compare:b];
    }];
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    for (NSString *name in names) [urls addObject:[NSURL fileURLWithPath:[directory stringByAppendingPathComponent:name]]];
    return urls;
}

// Every visible window of the scene, bottom to top, drawn as the screen shows them now.
static UIImage *screenshot(UIWindowScene *scene) {
    if (!scene) return nil;
    NSArray<UIWindow *> *windows = [scene.windows sortedArrayUsingComparator:^NSComparisonResult(UIWindow *a, UIWindow *b) {
        return a.windowLevel < b.windowLevel ? NSOrderedAscending : a.windowLevel > b.windowLevel ? NSOrderedDescending : NSOrderedSame;
    }];
    CGRect bounds = scene.coordinateSpace.bounds;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithBounds:bounds];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        for (UIWindow *window in windows) {
            if (window.hidden || window.alpha <= 0) continue;
            [window drawViewHierarchyInRect:window.frame afterScreenUpdates:NO];
        }
    }];
}

// "Mark N" in a glass capsule near the top of the window, gone after a moment; it takes no touches.
static void showBadge(UIWindow *window, NSInteger number) {
    UILabel *label = [UILabel new];
    label.text = [NSString stringWithFormat:@"Mark %ld", (long)number];
    label.textColor = UIColor.whiteColor;
    label.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    [label sizeToFit];
    CGSize size = CGSizeMake(label.bounds.size.width + 32, 36);
    UIView *badge = [[UIView alloc] initWithFrame:CGRectMake((window.bounds.size.width - size.width) / 2,
                                                             window.safeAreaInsets.top + 8, size.width, size.height)];
    badge.userInteractionEnabled = NO;
    badge.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    UIVisualEffectView *glass = [[UIVisualEffectView alloc] initWithEffect:SGGlassEffect()];
    glass.frame = badge.bounds;
    glass.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    SGShapeGlass(glass, size.height / 2, YES);
    [badge addSubview:glass];
    label.center = CGPointMake(size.width / 2, size.height / 2);
    [glass.contentView addSubview:label];
    badge.alpha = 0;
    [window addSubview:badge];
    [UIView animateWithDuration:0.2 animations:^{ badge.alpha = 1; } completion:^(BOOL finished) {
        [UIView animateWithDuration:0.3 delay:1.2 options:0 animations:^{ badge.alpha = 0; }
                         completion:^(BOOL done) { [badge removeFromSuperview]; }];
    }];
}

@interface SGBugMarkRecognizer : UILongPressGestureRecognizer <UIGestureRecognizerDelegate>
@end

@implementation SGBugMarkRecognizer {
    // The fingers of this hold, kept to find every recognizer UIKit sent them to.
    NSHashTable<UITouch *> *_touches;
}

- (instancetype)init {
    if (!(self = [super initWithTarget:nil action:NULL])) return nil;
    [self addTarget:self action:@selector(held)];
    self.numberOfTouchesRequired = 3;
    self.minimumPressDuration = kHold;
    self.allowableMovement = 30;
    // Until the hold is recognized Spotify's views get every touch as if the recognizer were not there; once it
    // is, their touches are cancelled, so a button under a finger is not tapped as the fingers lift.
    self.cancelsTouchesInView = YES;
    self.delaysTouchesBegan = NO;
    self.delaysTouchesEnded = NO;
    self.delegate = self;
    _touches = [NSHashTable weakObjectsHashTable];
    return self;
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    for (UITouch *touch in touches) [_touches addObject:touch];
    [super touchesBegan:touches withEvent:event];
}

- (void)reset {
    [super reset];
    [_touches removeAllObjects];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gesture shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    return YES;
}

// Every other recognizer the fingers went to (UIKit's own list per touch, so the views they landed on, whatever
// is under them now) is reset by switching it off and on: one that has begun (a scroll, a long press) is
// cancelled, one still waiting (a tap) fails, so none acts as the fingers lift. Recognizing alongside every other
// (above) lets the mark win over one that began first.
- (void)cancelOthers {
    NSMutableSet<UIGestureRecognizer *> *others = [NSMutableSet set];
    for (UITouch *touch in _touches) {
        for (UIGestureRecognizer *other in touch.gestureRecognizers) {
            if (other != self && other.enabled) [others addObject:other];
        }
    }
    for (UIGestureRecognizer *other in others) {
        other.enabled = NO;
        other.enabled = YES;
    }
}

- (void)held {
    // Switched off while this window was out of every scene, so the recognizer was not taken off it.
    if (self.state != UIGestureRecognizerStateBegan || !sg_windowObserver) return;
    [self cancelOthers];
    UIWindow *window = (UIWindow *)self.view;
    // Reset all settings clears the count but not the files: the numbers go on past those, so no file is
    // overwritten and a number in the log means one hold.
    NSInteger onDisk = 0;
    for (NSURL *url in SGBugMarkFiles()) onDisk = MAX(onDisk, [url.lastPathComponent substringFromIndex:5].integerValue);
    __block NSInteger number = 0;
    SGPrefsWriteUnmemoized(^{
        NSUserDefaults *store = NSUserDefaults.standardUserDefaults;
        number = MAX([store integerForKey:SGKeyBugMarkCount], onDisk) + 1;
        [store setInteger:number forKey:SGKeyBugMarkCount];
    });
    UIViewController *top = window.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    SGLog(@"[diag:mark] %ld window %@ top %@", (long)number, NSStringFromClass(window.class), top ? NSStringFromClass(top.class) : @"none");
    [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeSuccess];
    // Before the badge, so the screenshot shows the screen as it was.
    UIImage *image = screenshot(window.windowScene);
    NSString *tree = SGScreenTree();
    showBadge(window, number);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSFileManager *files = NSFileManager.defaultManager;
        [files createDirectoryAtPath:markDirectory() withIntermediateDirectories:YES attributes:nil error:nil];
        BOOL shot = [UIImageJPEGRepresentation(image, 0.8) writeToFile:markPath(number, @"jpg") atomically:YES];
        BOOL saved = [tree writeToFile:markPath(number, @"txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
        for (NSURL *url in SGBugMarkFiles()) {
            if ([url.lastPathComponent substringFromIndex:5].integerValue <= number - kKeptMarks) [files removeItemAtURL:url error:nil];
        }
        SGLog(@"[diag:mark] %ld saved: screenshot %d, tree %d", (long)number, shot, saved);
    });
}

@end

// The keyboard's windows draw what another process shows; nothing to mark there.
static BOOL takesMark(UIWindow *window) {
    NSString *name = NSStringFromClass(window.class);
    return ![name hasPrefix:@"UIRemoteKeyboard"] && ![name hasPrefix:@"UITextEffects"];
}

static void addTo(UIWindow *window) {
    if (!takesMark(window) || objc_getAssociatedObject(window, &kRecognizerKey)) return;
    SGBugMarkRecognizer *recognizer = [SGBugMarkRecognizer new];
    [window addGestureRecognizer:recognizer];
    objc_setAssociatedObject(window, &kRecognizerKey, recognizer, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void removeFrom(UIWindow *window) {
    UIGestureRecognizer *recognizer = objc_getAssociatedObject(window, &kRecognizerKey);
    if (!recognizer) return;
    [window removeGestureRecognizer:recognizer];
    objc_setAssociatedObject(window, &kRecognizerKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void forEachWindow(void (^fn)(UIWindow *)) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) fn(window);
    }
}

void SGBugMarkApply(BOOL on) {
    if (on == (sg_windowObserver != nil)) return;
    if (on) {
        // Posted on the main thread for the window that appears: Spotify's, a sheet window of the mod's, an alert's.
        sg_windowObserver = [NSNotificationCenter.defaultCenter addObserverForName:UIWindowDidBecomeVisibleNotification object:nil queue:nil
                                                                        usingBlock:^(NSNotification *note) {
            if ([note.object isKindOfClass:UIWindow.class]) addTo(note.object);
        }];
        // At launch there is no application yet; the notification brings each window as it appears.
        if (UIApplication.sharedApplication) forEachWindow(^(UIWindow *window) { if (!window.hidden) addTo(window); });
    } else {
        [NSNotificationCenter.defaultCenter removeObserver:sg_windowObserver];
        sg_windowObserver = nil;
        if (UIApplication.sharedApplication) forEachWindow(^(UIWindow *window) { removeFrom(window); });
    }
    SGLog(@"bug mark: %@", on ? @"on, hold three fingers to mark" : @"off");
}

__attribute__((constructor)) static void SGBugMarkInit(void) {
    if (SGHidden(SGKeyBugMark)) SGBugMarkApply(YES);
}
