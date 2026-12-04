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

// Writing, pruning, deleting and zipping the files one after another, so switching off never races a write.
static dispatch_queue_t fileQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("spotifyglass.bugmark.files", DISPATCH_QUEUE_SERIAL); });
    return queue;
}

static NSString *markDirectory(void) {
    NSString *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    return [caches stringByAppendingPathComponent:@"Vitrine/Launch"];
}

static NSString *markPath(NSInteger number, NSString *extension) {
    return [markDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"mark-%ld.%@", (long)number, extension]];
}

static NSString *countPath(void) {
    return [markDirectory() stringByAppendingPathComponent:@"bugmark-count.txt"];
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
    // The screen's own resolution (a drawing bug can be a pixel wide), in 8-bit color: a wide-range context of a P3
    // screen would double the memory and the time for nothing a JPEG keeps.
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.opaque = YES;
    format.preferredRange = UIGraphicsImageRendererFormatRangeStandard;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithBounds:bounds format:format];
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
    // A number in the log means one hold, ever: the count is kept in the defaults and in a file beside the marks,
    // as Reset all settings clears the one and switching off the marks' files, and the numbers go on past both
    // and past any mark still on disk.
    NSInteger onDisk = [[NSString stringWithContentsOfFile:countPath() encoding:NSUTF8StringEncoding error:nil] integerValue];
    for (NSURL *url in SGBugMarkFiles()) onDisk = MAX(onDisk, [url.lastPathComponent substringFromIndex:5].integerValue);
    __block NSInteger number = 0;
    SGPrefsWriteUnmemoized(^{
        NSUserDefaults *store = NSUserDefaults.standardUserDefaults;
        number = MAX([store integerForKey:SGKeyBugMarkCount], onDisk) + 1;
        [store setInteger:number forKey:SGKeyBugMarkCount];
    });
    [NSFileManager.defaultManager createDirectoryAtPath:markDirectory() withIntermediateDirectories:YES attributes:nil error:nil];
    [[NSString stringWithFormat:@"%ld", (long)number] writeToFile:countPath() atomically:YES encoding:NSUTF8StringEncoding error:nil];
    UIViewController *top = window.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    SGLog(@"[diag:mark] %ld window %@ top %@", (long)number, NSStringFromClass(window.class), top ? NSStringFromClass(top.class) : @"none");
    [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeSuccess];
    // Before the badge, so the screenshot shows the screen as it was.
    UIImage *image = screenshot(window.windowScene);
    NSString *tree = SGVisibleScreenTree();
    showBadge(window, number);
    dispatch_async(fileQueue(), ^{
        NSFileManager *files = NSFileManager.defaultManager;
        [files createDirectoryAtPath:markDirectory() withIntermediateDirectories:YES attributes:nil error:nil];
        BOOL shot = [UIImageJPEGRepresentation(image, 0.8) writeToFile:markPath(number, @"jpg") atomically:YES];
        BOOL saved = [tree writeToFile:markPath(number, @"txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
        for (NSURL *url in SGBugMarkFiles()) {
            if ([url.lastPathComponent substringFromIndex:5].integerValue <= number - kKeptMarks) [files removeItemAtURL:url error:nil];
        }
        unsigned long long shotBytes = [files attributesOfItemAtPath:markPath(number, @"jpg") error:nil].fileSize;
        unsigned long long treeBytes = [files attributesOfItemAtPath:markPath(number, @"txt") error:nil].fileSize;
        SGLog(@"[diag:mark] %ld saved: screenshot %d %llu KB, tree %d %llu KB", (long)number, shot, shotBytes / 1024, saved, treeBytes / 1024);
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

// The zips and folders earlier shares left in the temporary folder.
static void forgetZips(void) {
    NSString *tmp = NSTemporaryDirectory();
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:tmp error:nil]) {
        if ([name hasPrefix:@"vitrine-marks-"]) [NSFileManager.defaultManager removeItemAtPath:[tmp stringByAppendingPathComponent:name] error:nil];
    }
}

// Switching off takes every mark away, so a share after the next switch on carries only marks made since.
// The numbers go on (see -held).
static void forgetMarks(void) {
    dispatch_async(fileQueue(), ^{
        for (NSURL *url in SGBugMarkFiles()) [NSFileManager.defaultManager removeItemAtURL:url error:nil];
        forgetZips();
    });
}

void SGBugMarkZip(void (^done)(NSURL *zip, NSUInteger files)) {
    dispatch_async(fileQueue(), ^{
        forgetZips();
        NSArray<NSURL *> *marks = SGBugMarkFiles();
        NSURL *zip = nil;
        if (marks.count) {
            NSDateFormatter *format = [NSDateFormatter new];
            format.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
            format.dateFormat = @"yyyyMMdd-HHmmss";
            NSString *name = [@"vitrine-marks-" stringByAppendingString:[format stringFromDate:NSDate.date]];
            NSFileManager *files = NSFileManager.defaultManager;
            NSURL *folder = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:name isDirectory:YES];
            [files removeItemAtURL:folder error:nil];
            [files createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:nil];
            for (NSURL *url in marks) [files copyItemAtURL:url toURL:[folder URLByAppendingPathComponent:url.lastPathComponent] error:nil];
            // Reading a folder for uploading hands over a zip of it, the one zipper iOS gives an app; the zip holds
            // the folder, the marks inside it.
            NSURL *target = [[NSURL fileURLWithPath:NSTemporaryDirectory()] URLByAppendingPathComponent:[name stringByAppendingPathExtension:@"zip"]];
            __block BOOL zipped = NO;
            NSError *error = nil;
            [[NSFileCoordinator new] coordinateReadingItemAtURL:folder options:NSFileCoordinatorReadingForUploading error:&error
                                                     byAccessor:^(NSURL *made) {
                [files removeItemAtURL:target error:nil];
                zipped = [files copyItemAtURL:made toURL:target error:nil];
            }];
            [files removeItemAtURL:folder error:nil];
            if (zipped) zip = target;
            SGLog(@"bug mark: %lu files zipped %d%@", (unsigned long)marks.count, zipped, error ? [@", " stringByAppendingString:error.localizedDescription] : @"");
        }
        dispatch_async(dispatch_get_main_queue(), ^{ done(zip, marks.count); });
    });
}

void SGBugMarkApply(BOOL on) {
    if (!on) forgetMarks();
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
