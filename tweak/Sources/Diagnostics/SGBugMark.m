// See SGBugMark.h.
#import <objc/runtime.h>
#import <stdatomic.h>
#import <OSLog/OSLog.h>
#import "Core/SGCore.h"
#import "Diagnostics.h"
#import "SGBugMark.h"

// Marks whose files are kept; an older mark's screenshot and tree are deleted as a new one is made.
static const NSInteger kKeptMarks = 20;
// The button's side, its icon's, and how far it keeps from the screen's edges and the safe area's.
static const CGFloat kButtonSide = 58, kIconSide = 40, kEdgeGap = 6;
// How long the button stays bright after a touch, and how faint it is at rest, as AssistiveTouch's is.
static const NSTimeInterval kRestAfter = 3;
static const CGFloat kRestAlpha = 0.4;

static id sg_windowObserver;
// Cached presence of mark-* files (-1 unknown, 0 none, 1 present) so SGBugMarkHasMarks() on the main thread's
// 1 s settings ticker does not scan and sort Vitrine/Launch twice every second.
static atomic_int sg_hasMarks = -1;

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

// Where the button was left, "<side> <height>": 0 for the left edge, 1 for the right, and its center's height as a
// share of the room it can move in. A file beside the marks, not a setting, so a backup and a screen dump leave it out.
static NSString *spotPath(void) {
    return [markDirectory() stringByAppendingPathComponent:@"bugmark-spot.txt"];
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
    atomic_store(&sg_hasMarks, urls.count > 0 ? 1 : 0);
    return urls;
}

@class SGBugMarkWindow;
static SGBugMarkWindow *sg_window;
static BOOL takesMark(UIWindow *window);

@interface SGBugMarkButton : UIView
// 0 against the left edge, 1 the right; the center's height as a share of the room it moves in.
@property (nonatomic) NSInteger side;
@property (nonatomic) CGFloat share;
@property (nonatomic, readonly) BOOL dragging;
- (void)settleOn:(NSInteger)side height:(CGFloat)share animated:(BOOL)animated;
@end

@interface SGBugMarkWindow : UIWindow
@property (nonatomic, strong, readonly) SGBugMarkButton *button;
@end

@interface SGBugMarkRoot : UIViewController
@end

// The keyboard's windows draw what another process shows; nothing to mark there, and no button goes with them.
static BOOL takesMark(UIWindow *window) {
    NSString *name = NSStringFromClass(window.class);
    return ![name hasPrefix:@"UIRemoteKeyboard"] && ![name hasPrefix:@"UITextEffects"];
}

// The button's window in the scene an app window of the scene just appeared in.
static void showButtonIn(UIWindowScene *scene) {
    if (!scene) return;
    if (!sg_window) sg_window = [[SGBugMarkWindow alloc] initWithWindowScene:scene];
    else if (sg_window.windowScene != scene) sg_window.windowScene = scene;
    if (sg_window.hidden) sg_window.hidden = NO;
}

static UIWindowScene *activeScene(void) {
    UIWindowScene *found = nil;
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        if (!found || scene.activationState == UISceneActivationStateForegroundActive) found = (UIWindowScene *)scene;
    }
    return found;
}

// Every visible window of the scene but the button's, bottom to top, drawn as the screen shows them now. The
// renderer's own format for the screen: an opaque standard-range one (P3 screens are extended-range) came out
// black from every window, marks 10-12 of 4 Dec 2026.
static UIImage *screenshot(UIWindowScene *scene) {
    if (!scene) return nil;
    NSArray<UIWindow *> *windows = [scene.windows sortedArrayUsingComparator:^NSComparisonResult(UIWindow *a, UIWindow *b) {
        return a.windowLevel < b.windowLevel ? NSOrderedAscending : a.windowLevel > b.windowLevel ? NSOrderedDescending : NSOrderedSame;
    }];
    CGRect bounds = scene.coordinateSpace.bounds;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithBounds:bounds format:[UIGraphicsImageRendererFormat preferredFormat]];
    __block NSUInteger drawn = 0, failed = 0;
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        [UIColor.blackColor setFill];
        UIRectFill(bounds);
        for (UIWindow *window in windows) {
            if (window.hidden || window.alpha <= 0 || [window isKindOfClass:SGBugMarkWindow.class]) continue;
            if ([window drawViewHierarchyInRect:window.frame afterScreenUpdates:NO]) drawn++;
            else failed++;
        }
    }];
    if (failed) SGLog(@"[diag:mark] screenshot: %lu windows drawn, %lu failed", (unsigned long)drawn, (unsigned long)failed);
    return image;
}

// MUI's FlagCircle (@mui/icons-material/FlagCircle, Apache 2.0, the Material Symbols glyph) in its 24-unit box:
// a disc with a flag cut out of it.
static UIImage *flagCircle(CGFloat side) {
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side)];
    UIImage *image = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGFloat u = side / 24;
        UIBezierPath *path = [UIBezierPath bezierPathWithOvalInRect:CGRectMake(2 * u, 2 * u, 20 * u, 20 * u)];
        CGPoint flag[] = {{18, 15}, {13, 15}, {12, 13}, {9.5, 13}, {9.5, 18}, {8, 18}, {8, 7}, {14, 7}, {15, 9}, {18, 9}};
        [path moveToPoint:CGPointMake(flag[0].x * u, flag[0].y * u)];
        for (NSUInteger i = 1; i < sizeof(flag) / sizeof(flag[0]); i++) [path addLineToPoint:CGPointMake(flag[i].x * u, flag[i].y * u)];
        [path closePath];
        path.usesEvenOddFillRule = YES;
        [UIColor.blackColor setFill];
        [path fill];
    }];
    return [image imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
}

// The badge on screen now, which the button's window lets touches through to (-hitTest:).
static __weak UIView *sg_badge;
static UIWindow *markedWindow(UIWindowScene *scene);

// Moved on by every reset and switch off (main thread): a comment alert left open across one belongs to marks that are
// gone, even when a new mark has taken its number since the numbers started again.
static NSUInteger sg_marksEpoch;

// The owner's own words on a mark, optional: kept as mark-N.comment.txt beside its files (so the share and the triage
// on the Mac carry it) and logged on the mark's own line.
static void saveComment(NSInteger number, NSString *text, NSUInteger epoch) {
    text = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!text.length || epoch != sg_marksEpoch) return;
    SGLog(@"[diag:mark] %ld comment: %@", (long)number, [[text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@" "]);
    dispatch_async(fileQueue(), ^{
        // Gone with a reset or a switch off while the alert was open: no comment left on its own to go in a share.
        if (![NSFileManager.defaultManager fileExistsAtPath:markPath(number, @"jpg")]) return;
        [text writeToFile:markPath(number, @"comment.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    });
}

// An alert with a text field over the app's topmost controller; Save keeps what was typed.
static void askComment(UIWindowScene *scene, NSInteger number) {
    UIViewController *top = markedWindow(scene).rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    if (!top) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"Comment on mark %ld", (long)number]
                                                                  message:@"What you did and what went wrong. It goes with the mark's files."
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = @"Comment";
        field.autocapitalizationType = UITextAutocapitalizationTypeSentences;
    }];
    __weak UIAlertController *weakAlert = alert;
    NSUInteger epoch = sg_marksEpoch;
    [alert addAction:[UIAlertAction actionWithTitle:@"Cancel" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:@"Save" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        saveComment(number, weakAlert.textFields.firstObject.text, epoch);
    }]];
    alert.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    [top presentViewController:alert animated:YES completion:nil];
}

static void hideBadge(UIView *badge, NSArray<UIVisualEffectView *> *glasses, NSArray<UIView *> *content) {
    if (!badge.superview || !badge.userInteractionEnabled) return;
    badge.userInteractionEnabled = NO;
    [UIView animateWithDuration:0.3 animations:^{
        for (UIVisualEffectView *glass in glasses) glass.effect = nil;
        for (UIView *view in content) view.alpha = 0;
    } completion:^(BOOL done) { [badge removeFromSuperview]; }];
}

// One glass capsule of the toast, `content` centred in it, `x` from the toast's leading edge.
static UIVisualEffectView *capsule(UIView *toast, UIView *content, CGFloat x, CGSize size) {
    UIVisualEffectView *glass = [[UIVisualEffectView alloc] initWithEffect:nil];
    glass.frame = CGRectMake(x, 0, size.width, size.height);
    glass.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    SGShapeGlass(glass, size.height / 2, YES);
    content.center = CGPointMake(size.width / 2, size.height / 2);
    content.alpha = 0;
    [glass.contentView addSubview:content];
    [toast addSubview:glass];
    return glass;
}

// Two toasts side by side at the foot of the screen, above the tab bar and the now playing bar of either look
// (owner, 5 Dec 2026; it was one capsule near the top): "Mark N", and Comment as a toast of its
// own beside it. Gone after a few seconds unless Comment is tapped. They come and go by their glass's effect and
// their content's alpha, never an alpha on the glass or above it, which UIKit draws wrongly.
static const CGFloat kToastAboveBottom = 150; // the tallest foot of the two looks: tab bar and now playing bar
static void showBadge(UIWindow *window, NSInteger number) {
    [sg_badge removeFromSuperview];
    UIFont *font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    UILabel *label = [UILabel new];
    label.text = [NSString stringWithFormat:@"Mark %ld", (long)number];
    label.textColor = UIColor.whiteColor;
    label.font = font;
    [label sizeToFit];
    UIButtonConfiguration *look = [UIButtonConfiguration plainButtonConfiguration];
    look.image = [UIImage systemImageNamed:@"text.bubble" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightSemibold]];
    look.imagePadding = 5;
    look.contentInsets = NSDirectionalEdgeInsetsZero;
    look.baseForegroundColor = UIColor.whiteColor;
    look.attributedTitle = [[NSAttributedString alloc] initWithString:@"Comment" attributes:@{NSFontAttributeName: font}];
    UIButton *comment = [UIButton buttonWithConfiguration:look primaryAction:nil];
    [comment sizeToFit];
    CGFloat gap = 8, side = 16, height = 40;
    CGSize markSize = CGSizeMake(side + label.bounds.size.width + side, height);
    // The whole capsule is the button's: a tap anywhere on the Comment toast counts.
    CGSize commentSize = CGSizeMake(side + comment.bounds.size.width + side, height);
    comment.bounds = CGRectMake(0, 0, commentSize.width, commentSize.height);
    CGFloat width = markSize.width + gap + commentSize.width;
    CGFloat bottom = window.bounds.size.height - MAX(window.safeAreaInsets.bottom, 0) - kToastAboveBottom;
    UIView *badge = [[UIView alloc] initWithFrame:CGRectMake((window.bounds.size.width - width) / 2, bottom - height, width, height)];
    badge.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    UIVisualEffectView *markGlass = capsule(badge, label, 0, markSize);
    UIVisualEffectView *commentGlass = capsule(badge, comment, markSize.width + gap, commentSize);
    [window addSubview:badge];
    sg_badge = badge;
    UIWindowScene *scene = window.windowScene;
    __weak UIView *weakBadge = badge;
    __weak UIVisualEffectView *weakMarkGlass = markGlass, *weakCommentGlass = commentGlass;
    __weak UILabel *weakLabel = label;
    __weak UIButton *weakComment = comment;
    void (^hide)(void) = ^{
        UIVisualEffectView *a = weakMarkGlass, *b = weakCommentGlass;
        UILabel *l = weakLabel;
        UIButton *c = weakComment;
        if (a && b && l && c) hideBadge(weakBadge, @[a, b], @[l, c]);
    };
    [comment addAction:[UIAction actionWithHandler:^(UIAction *action) {
        SGLog(@"[diag:mark] %ld comment asked", (long)number);
        hide();
        askComment(scene, number);
    }] forControlEvents:UIControlEventTouchUpInside];
    [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionAllowUserInteraction animations:^{
        markGlass.effect = SGGlassEffect();
        commentGlass.effect = SGGlassEffect();
        label.alpha = 1;
        comment.alpha = 1;
    } completion:nil];
    // Gone a few seconds on, by a timer and not a delayed animation: a delayed animation sets the end values at once,
    // so the button was at alpha 0 to touches while still drawn, and its taps went through to nothing (4 Dec 2026).
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)), dispatch_get_main_queue(), hide);
}

// The window a mark names in the log: the scene's key window, or its topmost visible one of the app's.
static UIWindow *markedWindow(UIWindowScene *scene) {
    UIWindow *key = scene.keyWindow;
    if (key && ![key isKindOfClass:SGBugMarkWindow.class]) return key;
    UIWindow *top = nil;
    for (UIWindow *window in scene.windows) {
        if (window.hidden || [window isKindOfClass:SGBugMarkWindow.class] || !takesMark(window)) continue;
        if (!top || window.windowLevel >= top.windowLevel) top = window;
    }
    return top;
}

// This process's log over the `seconds` before `until`: every line of the mod's, and of the app's others (Spotify's,
// UIKit's) the newest `limit`, as tab-separated system log lines the log triage on the Mac reads as it reads a Console export:
// "level<TAB>HH:mm:ss.SSS<TAB>Spotify(sender)<TAB>text". The mod's own lines keep their [spotifyglass] tag, so the
// triage finds the mark's line in it and cuts around it. The system lets an app read only its own launch. Slow:
// never on the main thread.
//
// The store does not always reach the mark: of the marks of 4 and 5 Dec 2026, 21, 24, 28, 29 and 39 read nothing at
// all, 22's newest line was 5 minutes before it, 23's 13, and 36's older than the mark before it. So the mod's own
// lines kept in memory while Bug mark is on (Core/SGLog.h) follow the store's newest, and the last line says what was
// read; a mark's log always holds the mod's lines up to the mark and its own line.
static NSString *markLog(NSDate *until, NSTimeInterval seconds, NSUInteger limit) {
    NSDate *since = [until dateByAddingTimeInterval:-seconds];
    NSDateFormatter *clock = [NSDateFormatter new];
    clock.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    clock.dateFormat = @"HH:mm:ss.SSS";
    NSString *process = NSProcessInfo.processInfo.processName;
    NSString *(^line)(NSString *, NSDate *, NSString *, NSString *) = ^(NSString *level, NSDate *date, NSString *sender, NSString *text) {
        text = [[text stringByReplacingOccurrencesOfString:@"\n" withString:@" "] stringByReplacingOccurrencesOfString:@"\t" withString:@" "];
        return [NSString stringWithFormat:@"%@\t%@\t%@(%@)\t%@", level, [clock stringFromDate:date], process, sender ?: @"?", text];
    };
    // The app's other lines, the newest `limit` with their dates, and every line of the mod's: a busy launch is 16 000
    // entries in half a minute, so the newest 6000 began after the mod had told how Home came up (A1, A7, 5 Dec).
    // The first mark of a launch also carries the mod's first lines of it, those older than the window (SGLogLaunch).
    static BOOL launchGiven;
    NSMutableArray<NSString *> *launch = [NSMutableArray array];
    if (!launchGiven) {
        launchGiven = YES;
        for (NSDictionary *remembered in SGLogLaunch()) {
            NSDate *date = [NSDate dateWithTimeIntervalSince1970:[remembered[@"t"] doubleValue]];
            NSString *text = remembered[@"text"];
            if ([date compare:since] != NSOrderedAscending || [text hasPrefix:@"screen dump"]) continue;
            [launch addObject:line(@"default", date, @"spotifyglass.dylib", [@"[spotifyglass] " stringByAppendingString:text])];
        }
    }
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    NSMutableArray<NSDate *> *outDates = [NSMutableArray array];
    NSMutableArray<NSString *> *mine = [NSMutableArray array];
    NSMutableArray<NSDate *> *mineDates = [NSMutableArray array];
    NSUInteger read = 0;
    NSDate *first = nil, *last = nil;
    NSError *error = nil;
    OSLogStore *store = [OSLogStore storeWithScope:OSLogStoreCurrentProcessIdentifier error:&error];
    // FLEX builds dump the screen's views into the log, page after page; the mark keeps its own tree.
    NSPredicate *lines = [NSPredicate predicateWithFormat:@"NOT composedMessage BEGINSWITH '[spotifyglass] screen dump'"];
    OSLogEnumerator *entries = store ? [store entriesEnumeratorWithOptions:0 position:[store positionWithDate:since] predicate:lines error:&error] : nil;
    // Two minutes of a busy launch are tens of thousands of entries: each one's temporaries go with it.
    for (OSLogEntry *entry in entries) @autoreleasepool {
        if (![entry isKindOfClass:OSLogEntryLog.class]) continue;
        OSLogEntryLog *log = (OSLogEntryLog *)entry;
        read++;
        if (!first) first = log.date;
        last = log.date;
        NSString *level = log.level == OSLogEntryLogLevelError ? @"error" : log.level == OSLogEntryLogLevelFault ? @"fault"
                        : log.level == OSLogEntryLogLevelInfo ? @"info" : log.level == OSLogEntryLogLevelDebug ? @"debug" : @"default";
        NSString *text = log.composedMessage ?: @"";
        if ([text hasPrefix:@"[spotifyglass] "]) {
            [mine addObject:line(level, log.date, log.sender, text)];
            [mineDates addObject:log.date];
            continue;
        }
        [out addObject:line(level, log.date, log.sender, text)];
        [outDates addObject:log.date];
        if (out.count > limit * 2) {
            [out removeObjectsInRange:NSMakeRange(0, out.count - limit)];
            [outDates removeObjectsInRange:NSMakeRange(0, outDates.count - limit)];
        }
    }
    if (out.count > limit) {
        [out removeObjectsInRange:NSMakeRange(0, out.count - limit)];
        [outDates removeObjectsInRange:NSMakeRange(0, outDates.count - limit)];
    }
    NSUInteger kept = out.count;
    NSUInteger launched = launch.count;
    // The mod's lines go back among the others in time order (both are in order already).
    if (mine.count) {
        NSMutableArray<NSString *> *merged = [NSMutableArray arrayWithCapacity:out.count + mine.count];
        NSUInteger i = 0, j = 0;
        while (i < out.count || j < mine.count) {
            BOOL takeMine = j < mine.count && (i >= out.count || [mineDates[j] compare:outDates[i]] != NSOrderedDescending);
            [merged addObject:takeMine ? mine[j++] : out[i++]];
        }
        out = merged;
    }
    if (launch.count) out = [[launch arrayByAddingObjectsFromArray:out] mutableCopy];
    // The mod's own lines the store did not reach: after its newest, or the whole window when it gave none in it.
    NSDate *after = last && [last compare:since] == NSOrderedDescending ? last : since;
    NSUInteger own = 0;
    for (NSDictionary *remembered in SGLogRecent(0)) {
        NSDate *date = [NSDate dateWithTimeIntervalSince1970:[remembered[@"t"] doubleValue]];
        NSString *text = remembered[@"text"];
        if ([date compare:after] != NSOrderedDescending || [text hasPrefix:@"screen dump"]) continue;
        [out addObject:line(@"default", date, @"spotifyglass.dylib", [@"[spotifyglass] " stringByAppendingString:text])];
        own++;
    }
    // Logged in every outcome, and written as the log's last line, so an empty or short store read explains itself.
    NSString *summary = [NSString stringWithFormat:@"[diag:mark] log read: %lu entries from %@ to %@, for %@ back from %@, kept %lu and the mod's %lu, "
                                                   @"%lu of the mod's own lines after %@ added from memory, %lu of the launch's before it%@%@",
        (unsigned long)read, first ? [clock stringFromDate:first] : @"-", last ? [clock stringFromDate:last] : @"-",
        [clock stringFromDate:since], [clock stringFromDate:until], (unsigned long)kept, (unsigned long)mine.count, (unsigned long)own, [clock stringFromDate:after], (unsigned long)launched,
        store ? @"" : @", no store", error ? [@", error " stringByAppendingString:error.localizedDescription] : @""];
    SGLog(@"%@", summary);
    [out addObject:line(@"default", NSDate.date, @"spotifyglass.dylib", [@"[spotifyglass] " stringByAppendingString:summary])];
    return [[out componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"];
}

static void makeMark(UIWindowScene *scene) {
    // Switched off between the tap and now.
    if (!sg_windowObserver || !scene) return;
    UIWindow *window = markedWindow(scene);
    // The count is kept in the defaults and in a file beside the marks, as Reset all settings clears the one and
    // switching off the marks' files, and the numbers go on past both and past any mark still on disk. Only Reset bug
    // marks starts them again.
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
    SGLog(@"[diag:mark] %ld window %@ top %@", (long)number, window ? NSStringFromClass(window.class) : @"none", top ? NSStringFromClass(top.class) : @"none");
    [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeSuccess];
    // Before the badge, so the screenshot shows the screen as it was; the button's window is left out of both.
    UIImage *image = screenshot(scene);
    NSString *tree = SGVisibleScreenTree();
    if (sg_window) showBadge(sg_window, number);
    dispatch_async(fileQueue(), ^{
        NSFileManager *files = NSFileManager.defaultManager;
        [files createDirectoryAtPath:markDirectory() withIntermediateDirectories:YES attributes:nil error:nil];
        BOOL shot = [UIImageJPEGRepresentation(image, 0.8) writeToFile:markPath(number, @"jpg") atomically:YES];
        BOOL saved = [tree writeToFile:markPath(number, @"txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
        if (shot || saved) atomic_store(&sg_hasMarks, 1);
        for (NSURL *url in SGBugMarkFiles()) {
            if ([url.lastPathComponent substringFromIndex:5].integerValue <= number - kKeptMarks) [files removeItemAtURL:url error:nil];
        }
        // The log over the two minutes before the mark, the mark's own line included: os_log hands a line on to the
        // store a moment after it is written, hence the wait.
        [NSThread sleepForTimeInterval:1];
        NSString *log = markLog(NSDate.date, 120, 6000);
        BOOL logged = [log writeToFile:markPath(number, @"log") atomically:YES encoding:NSUTF8StringEncoding error:nil];
        unsigned long long shotBytes = [files attributesOfItemAtPath:markPath(number, @"jpg") error:nil].fileSize;
        unsigned long long treeBytes = [files attributesOfItemAtPath:markPath(number, @"txt") error:nil].fileSize;
        unsigned long long logBytes = [files attributesOfItemAtPath:markPath(number, @"log") error:nil].fileSize;
        SGLog(@"[diag:mark] %ld saved: screenshot %d %llu KB %.0fx%.0f@%.0f, tree %d %llu KB, log %d %llu KB", (long)number, shot,
              shotBytes / 1024, image.size.width, image.size.height, image.scale, saved, treeBytes / 1024, logged, logBytes / 1024);
    });
}

#pragma mark - the button

// A dark, translucent rounded square with the flag on it, as AssistiveTouch's button is with its rings: dragged
// anywhere, it settles against the nearer side; a double tap makes a mark. Faint at rest, bright while touched.
@implementation SGBugMarkButton {
    UIImageView *_icon;
    CGPoint _grab;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.backgroundColor = [UIColor colorWithWhite:0.08 alpha:0.62];
    self.layer.cornerRadius = 16;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.borderWidth = 1;
    self.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.14].CGColor;
    self.layer.shadowColor = UIColor.blackColor.CGColor;
    self.layer.shadowOpacity = 0.3;
    self.layer.shadowRadius = 8;
    self.layer.shadowOffset = CGSizeMake(0, 3);
    _icon = [[UIImageView alloc] initWithImage:flagCircle(kIconSide)];
    _icon.tintColor = [UIColor colorWithWhite:1 alpha:0.92];
    _icon.frame = CGRectMake((kButtonSide - kIconSide) / 2, (kButtonSide - kIconSide) / 2, kIconSide, kIconSide);
    [self addSubview:_icon];

    UITapGestureRecognizer *twice = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tappedTwice:)];
    twice.numberOfTapsRequired = 2;
    [self addGestureRecognizer:twice];
    UIPanGestureRecognizer *drag = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(dragged:)];
    [self addGestureRecognizer:drag];
    // Held still: the Bug mark page (owner, 5 Dec 2026). A drag that starts first takes the touch, so a hold never moves it.
    UILongPressGestureRecognizer *hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(held:)];
    hold.minimumPressDuration = 0.5;
    [self addGestureRecognizer:hold];

    self.isAccessibilityElement = YES;
    self.accessibilityLabel = @"Bug mark";
    self.accessibilityHint = @"Puts a numbered mark in the log, with a screenshot.";
    self.accessibilityTraits = UIAccessibilityTraitButton;
    self.alpha = kRestAlpha;
    return self;
}

- (void)wake {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(rest) object:nil];
    if (self.alpha < 1) [UIView animateWithDuration:0.15 animations:^{ self.alpha = 1; }];
    [self performSelector:@selector(rest) withObject:nil afterDelay:kRestAfter];
}

- (void)rest {
    [UIView animateWithDuration:0.4 animations:^{ self.alpha = kRestAlpha; }];
}

- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event {
    [self wake];
    [super touchesBegan:touches withEvent:event];
}

- (void)mark {
    [self wake];
    [UIView animateWithDuration:0.1 animations:^{ self.transform = CGAffineTransformMakeScale(0.88, 0.88); } completion:^(BOOL done) {
        [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.5 initialSpringVelocity:0 options:0
                         animations:^{ self.transform = CGAffineTransformIdentity; } completion:nil];
    }];
    makeMark(self.window.windowScene);
}

- (void)held:(UILongPressGestureRecognizer *)hold {
    if (hold.state != UIGestureRecognizerStateBegan) return;
    [self wake];
    [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
    SGLog(@"[diag:mark] flag held: Bug mark page");
    SGBugMarkShowSettings();
}

- (void)tappedTwice:(UITapGestureRecognizer *)tap {
    if (tap.state == UIGestureRecognizerStateRecognized) [self mark];
}

- (BOOL)accessibilityActivate {
    [self mark];
    return YES;
}

// The room the button's center can move in: the window less the safe area and a gap.
- (CGRect)room {
    UIView *host = self.superview;
    if (!host) return CGRectZero;
    UIEdgeInsets safe = host.safeAreaInsets;
    CGFloat half = kButtonSide / 2 + kEdgeGap;
    CGRect bounds = host.bounds;
    return CGRectMake(safe.left + half, safe.top + half, MAX(0, bounds.size.width - safe.left - safe.right - half * 2),
                      MAX(0, bounds.size.height - safe.top - safe.bottom - half * 2));
}

- (void)dragged:(UIPanGestureRecognizer *)drag {
    UIView *host = self.superview;
    CGPoint at = [drag locationInView:host];
    switch (drag.state) {
        case UIGestureRecognizerStateBegan:
            _dragging = YES;
            [self wake];
            _grab = CGPointMake(at.x - self.center.x, at.y - self.center.y);
            break;
        case UIGestureRecognizerStateChanged:
            self.center = CGPointMake(at.x - _grab.x, at.y - _grab.y);
            break;
        case UIGestureRecognizerStateEnded:
        case UIGestureRecognizerStateCancelled: {
            _dragging = NO;
            // The way it was thrown decides the side, as it does for AssistiveTouch.
            CGPoint velocity = [drag velocityInView:host];
            CGFloat landing = self.center.x + velocity.x * 0.15;
            CGRect room = [self room];
            NSInteger side = landing > CGRectGetMidX(room) ? 1 : 0;
            CGFloat y = self.center.y + velocity.y * 0.1;
            CGFloat share = room.size.height > 0 ? MIN(1, MAX(0, (y - CGRectGetMinY(room)) / room.size.height)) : 0.5;
            [self settleOn:side height:share animated:YES];
            [self wake];
            NSString *spot = [NSString stringWithFormat:@"%ld %.4f", (long)side, share];
            dispatch_async(fileQueue(), ^{
                [NSFileManager.defaultManager createDirectoryAtPath:markDirectory() withIntermediateDirectories:YES attributes:nil error:nil];
                [spot writeToFile:spotPath() atomically:YES encoding:NSUTF8StringEncoding error:nil];
            });
            break;
        }
        default:
            break;
    }
}

- (void)settleOn:(NSInteger)side height:(CGFloat)share animated:(BOOL)animated {
    self.side = side;
    self.share = share;
    CGRect room = [self room];
    CGPoint center = CGPointMake(side ? CGRectGetMaxX(room) : CGRectGetMinX(room), CGRectGetMinY(room) + room.size.height * share);
    if (!animated) {
        self.center = center;
        return;
    }
    [UIView animateWithDuration:0.45 delay:0 usingSpringWithDamping:0.78 initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction animations:^{ self.center = center; } completion:nil];
}
@end

// Above every window of the app's, as AssistiveTouch is; a touch anywhere but on the button goes through it to the
// windows under it. It never becomes key, never decides the status bar's look, and is left out of the
// screenshots and view trees of the marks.
@implementation SGBugMarkWindow

- (instancetype)initWithWindowScene:(UIWindowScene *)scene {
    if (!(self = [super initWithWindowScene:scene])) return nil;
    self.windowLevel = UIWindowLevelAlert + 1;
    self.backgroundColor = UIColor.clearColor;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    SGBugMarkRoot *root = [SGBugMarkRoot new];
    self.rootViewController = root;
    _button = [[SGBugMarkButton alloc] initWithFrame:CGRectMake(0, 0, kButtonSide, kButtonSide)];
    [root.view addSubview:_button];
    NSArray<NSString *> *spot = [[NSString stringWithContentsOfFile:spotPath() encoding:NSUTF8StringEncoding error:nil]
        componentsSeparatedByString:@" "];
    _button.side = spot.count == 2 ? (spot[0].integerValue ? 1 : 0) : 1;
    _button.share = spot.count == 2 ? MIN(1, MAX(0, spot[1].doubleValue)) : 0.62;
    return self;
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    UIView *hit = [super hitTest:point withEvent:event];
    // The toast's own view is only the room around its two capsules: a touch in the gap between them goes through.
    return [hit isDescendantOfView:self.button] || (sg_badge && hit != sg_badge && [hit isDescendantOfView:sg_badge]) ? hit : nil;
}

- (BOOL)canBecomeKeyWindow {
    return NO;
}

- (BOOL)_canAffectStatusBarAppearance {
    return NO;
}

@end

// The window's controller: no look of its own, and the app's own say on which ways the screen turns.
@implementation SGBugMarkRoot
- (void)loadView {
    UIView *view = [UIView new];
    view.backgroundColor = UIColor.clearColor;
    self.view = view;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    UIWindow *app = markedWindow(self.view.window.windowScene);
    UIViewController *root = app.rootViewController;
    return root ? root.supportedInterfaceOrientations : UIInterfaceOrientationMaskPortrait;
}

// A turn of the screen or a new safe area puts the button back on its side at the same height; not while it is
// held, which the drag moves itself.
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    SGBugMarkButton *button = ((SGBugMarkWindow *)self.view.window).button;
    if (![button isKindOfClass:SGBugMarkButton.class] || button.dragging) return;
    [button settleOn:button.side height:button.share animated:NO];
}
@end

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
    sg_marksEpoch++;
    atomic_store(&sg_hasMarks, 0);
    dispatch_async(fileQueue(), ^{
        for (NSURL *url in SGBugMarkFiles()) [NSFileManager.defaultManager removeItemAtURL:url error:nil];
        forgetZips();
        atomic_store(&sg_hasMarks, 0);
    });
}

BOOL SGBugMarkHasMarks(void) {
    int cached = atomic_load(&sg_hasMarks);
    if (cached >= 0) return cached != 0;
    BOOL found = NO;
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:markDirectory() error:nil]) {
        if ([name hasPrefix:@"mark-"]) { found = YES; break; }
    }
    atomic_store(&sg_hasMarks, found ? 1 : 0);
    return found;
}

void SGBugMarkAfterFileWork(void (^done)(void)) {
    // The file queue is serial: this runs after every deletion queued before it.
    dispatch_async(fileQueue(), ^{ dispatch_async(dispatch_get_main_queue(), done); });
}

void SGBugMarkReset(void (^done)(NSUInteger files)) {
    sg_marksEpoch++;
    atomic_store(&sg_hasMarks, 0);
    dispatch_async(fileQueue(), ^{
        NSUInteger deleted = 0;
        for (NSURL *url in SGBugMarkFiles()) deleted += [NSFileManager.defaultManager removeItemAtURL:url error:nil];
        forgetZips();
        atomic_store(&sg_hasMarks, 0);
        // The numbers start again (owner, 5 Dec 2026): both places the count is kept.
        [NSFileManager.defaultManager removeItemAtPath:countPath() error:nil];
        SGLog(@"bug mark: reset, %lu files deleted, numbers start again at 1", (unsigned long)deleted);
        dispatch_async(dispatch_get_main_queue(), ^{
            SGPrefsWriteUnmemoized(^{ [NSUserDefaults.standardUserDefaults removeObjectForKey:SGKeyBugMarkCount]; });
            if (done) done(deleted);
        });
    });
}

void SGBugMarkZip(void (^progress)(NSString *step, double fraction), void (^done)(NSURL *zip, NSUInteger files)) {
    void (^tell)(NSString *, double) = ^(NSString *step, double fraction) {
        if (progress) dispatch_async(dispatch_get_main_queue(), ^{ progress(step, fraction); });
    };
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
            // mark-N.jpg, .txt, .log, .comment.txt: the marks by number, and their size, for the page's line.
            NSMutableOrderedSet<NSString *> *numbers = [NSMutableOrderedSet orderedSet];
            unsigned long long bytes = 0;
            for (NSURL *url in marks) {
                [numbers addObject:[url.lastPathComponent componentsSeparatedByString:@"."].firstObject];
                bytes += [files attributesOfItemAtPath:url.path error:nil].fileSize;
            }
            NSString *size = [NSByteCountFormatter stringFromByteCount:(long long)bytes countStyle:NSByteCountFormatterCountStyleFile];
            NSUInteger copied = 0;
            NSString *current = nil;
            for (NSURL *url in marks) {
                NSString *number = [url.lastPathComponent componentsSeparatedByString:@"."].firstObject;
                if (![number isEqualToString:current]) {
                    current = number;
                    tell([NSString stringWithFormat:@"Copying mark %lu of %lu · %@", (unsigned long)[numbers indexOfObject:number] + 1,
                          (unsigned long)numbers.count, size], (double)copied / marks.count);
                }
                [files copyItemAtURL:url toURL:[folder URLByAppendingPathComponent:url.lastPathComponent] error:nil];
                copied++;
            }
            tell([NSString stringWithFormat:@"Compressing %lu marks · %@", (unsigned long)numbers.count, size], -1);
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
    // The mod's lines from now on, for the marks' logs (markLog); off, the kept lines go.
    SGLogKeepRecent(on);
    if (!on) forgetMarks();
    if (on == (sg_windowObserver != nil)) return;
    if (on) {
        // Posted on the main thread for the window that appears: Spotify's, a sheet window of the mod's, an alert's.
        // The button's own appearing is posted too, and passed over.
        sg_windowObserver = [NSNotificationCenter.defaultCenter addObserverForName:UIWindowDidBecomeVisibleNotification object:nil queue:nil
                                                                        usingBlock:^(NSNotification *note) {
            UIWindow *window = note.object;
            if (![window isKindOfClass:UIWindow.class] || [window isKindOfClass:SGBugMarkWindow.class] || !takesMark(window)) return;
            showButtonIn(window.windowScene);
        }];
        // At launch there is no application yet; the notification brings the first window as it appears.
        if (UIApplication.sharedApplication) showButtonIn(activeScene());
    } else {
        [NSNotificationCenter.defaultCenter removeObserver:sg_windowObserver];
        sg_windowObserver = nil;
        sg_window.hidden = YES;
        sg_window = nil;
    }
    SGLog(@"bug mark: %@", on ? @"on, double-tap the flag button to mark" : @"off");
}

__attribute__((constructor)) static void SGBugMarkInit(void) {
    if (SGHidden(SGKeyBugMark)) SGBugMarkApply(YES);
}
