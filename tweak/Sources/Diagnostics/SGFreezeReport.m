#import <UIKit/UIKit.h>
#import <mach/mach_time.h>
#import <pthread.h>
#import <stdatomic.h>
#import "Core/SGCore.h"
#import "SGFreezeReport.h"
#import "SGHangSampler.h"
#import "SGProcessLog.h"

static const double kStall = 2, kResample = 2, kAsleep = 1, kLeavingEvery = 60;
static const useconds_t kTick = 250000;
enum { kMaxStacks = 8, kLogLines = 20000 };
static NSString *sg_dir;
static atomic_uint_fast64_t sg_ping;   // mach time of the ping main has not answered yet, 0 when none
static atomic_bool sg_watching;        // Spotify on screen: pings only then, never for hours of background audio
static atomic_bool sg_saving;
static uint64_t sg_lastLeaving;        // main thread only

static NSString *path(NSString *name) {
    return [sg_dir stringByAppendingPathComponent:name];
}

static NSString *contents(NSString *name) {
    return sg_dir ? [NSString stringWithContentsOfFile:path(name) encoding:NSUTF8StringEncoding error:nil] : nil;
}

static double seconds(uint64_t mach) {
    static mach_timebase_info_data_t base;
    if (!base.denom) mach_timebase_info(&base);
    return (double)mach * base.numer / base.denom / 1e9;
}

static NSString *stamp(NSDate *date) {
    NSDateFormatter *format = [NSDateFormatter new];
    format.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    return [format stringFromDate:date];
}

static NSString *header(void) {
    return [NSString stringWithFormat:@"Vitrine %s, Spotify %@, %@\n", SG_VERSION,
        [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"unknown",
        NSProcessInfo.processInfo.operatingSystemVersionString];
}

static void writeFreeze(NSDate *since, NSString *state, NSString *stacks, NSString *log) {
    NSMutableString *text = [NSMutableString stringWithString:header()];
    [text appendFormat:@"Spotify's main thread stopped answering at %@; %@\n\n%@", stamp(since), state, stacks];
    if (log) [text appendFormat:@"\n== this process's log, the 2 minutes before\n%@\n", log];
    [text writeToFile:path(@"current-freeze.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

static NSString *stuck(double stalled) {
    return [NSString stringWithFormat:@"still stuck %.1f s later, when this was written", stalled];
}

static void *watch(void *unused) {
    uint64_t stall = 0;   // the ping a stall began with, 0 when none
    int stacks = 0;
    double lastStack = 0;
    NSDate *since;
    NSMutableString *frames;
    NSString *log;
    for (;;) {
        // Only the sleep is timed: a report's own reads take seconds.
        uint64_t slept = mach_absolute_time();
        usleep(kTick);
        @autoreleasepool {
            uint64_t now = mach_absolute_time();
            uint64_t ping = atomic_load(&sg_ping);
            bool watching = atomic_load(&sg_watching);
            // Off screen means main delivered the notification, so a stall that was on has ended too.
            if (!ping || !watching) {
                if (stall) {
                    double lasted = seconds(now - stall);
                    writeFreeze(since, [NSString stringWithFormat:@"it answered again about %.1f s later", lasted], frames, log);
                    SGLog(@"freeze report: the main thread answered again after %.1f s", lasted);
                    stall = 0;
                }
                if (!watching) {
                    atomic_store(&sg_ping, 0);
                    continue;
                }
                atomic_store(&sg_ping, now);
                dispatch_async(dispatch_get_main_queue(), ^{ atomic_store(&sg_ping, 0); });
                continue;
            }
            // A sleep that ran long means the whole process was suspended, ping and all. Without a stall on, the
            // wait was not main's: ping again. With one on, it goes on, as main has not answered either.
            if (seconds(now - slept) > kAsleep && !stall) {
                atomic_store(&sg_ping, 0);
                continue;
            }
            double stalled = seconds(now - ping);
            if (stalled < kStall) continue;
            if (stall != ping) {
                stall = ping;
                stacks = 0;
                lastStack = 0;
                since = [NSDate dateWithTimeIntervalSinceNow:-stalled];
                frames = [NSMutableString string];
                log = nil;
                // On disk before anything that could block behind what main holds (dyld's lock for the stack's
                // names, the log): a kill from here on still leaves the time.
                writeFreeze(since, stuck(stalled), frames, nil);
                SGLog(@"freeze report: the main thread has not answered for %.1f s", stalled);
            }
            if (stacks >= kMaxStacks || (stacks && stalled - lastStack < kResample)) continue;
            stacks++;
            lastStack = stalled;
            [frames appendFormat:@"-- main thread %.1f s in\n%@\n", stalled, SGHangMainStack()];
            writeFreeze(since, stuck(stalled), frames, log);
            // The log once at the start and once more a few stacks on, for what other threads wrote meanwhile,
            // each read after the stack is on disk, so a slow read never holds the stack back.
            if (stacks == 1 || stacks == 4) {
                log = SGProcessLog(120, kLogLines, NULL);
                writeFreeze(since, stuck(seconds(mach_absolute_time() - ping)), frames, log);
            }
        }
    }
    return NULL;
}

// The app switcher, Control Center, a call: once a minute at most, as each read takes a second or two.
static void saveLeavingLog(void) {
    uint64_t now = mach_absolute_time();
    if (sg_lastLeaving && seconds(now - sg_lastLeaving) < kLeavingEvery) return;
    if (atomic_exchange(&sg_saving, true)) return;
    sg_lastLeaving = now;
    UIApplication *app = UIApplication.sharedApplication;
    __block UIBackgroundTaskIdentifier task = UIBackgroundTaskInvalid;
    dispatch_block_t end = ^{
        if (task == UIBackgroundTaskInvalid) return;
        [app endBackgroundTask:task];
        task = UIBackgroundTaskInvalid;
    };
    task = [app beginBackgroundTaskWithName:@"Vitrine leaving log" expirationHandler:end];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            NSString *text = [NSString stringWithFormat:@"%@Spotify left the screen at %@\n\n%@\n", header(), stamp(NSDate.date),
                              SGProcessLog(60, kLogLines, NULL)];
            [text writeToFile:path(@"current-leaving.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
        }
        atomic_store(&sg_saving, false);
        dispatch_async(dispatch_get_main_queue(), end);
    });
}

NSString *SGPreviousLaunchReport(void) {
    NSString *freeze = contents(@"previous-freeze.txt"), *leaving = contents(@"previous-leaving.txt");
    if (!freeze && !leaving) return nil;
    NSMutableString *text = [NSMutableString string];
    if (freeze) [text appendFormat:@"== the last stall of an earlier launch (its second line says when)\n%@\n", freeze];
    if (leaving) [text appendFormat:@"== the log of an earlier launch, as Spotify last left the screen\n%@\n", leaving];
    return text;
}

NSString *SGCurrentFreezeReport(void) {
    return contents(@"current-freeze.txt");
}

__attribute__((constructor)) static void SGFreezeReportInit(void) {
    NSString *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    if (!caches) return;
    sg_dir = [caches stringByAppendingPathComponent:@"Vitrine/Launch"];
    NSFileManager *files = NSFileManager.defaultManager;
    [files createDirectoryAtPath:sg_dir withIntermediateDirectories:YES attributes:nil error:nil];
    // Only what the last launch wrote replaces the previous file: a launch that wrote nothing (opened and closed at
    // once, or woken in the background) leaves an earlier freeze for the next share.
    for (NSString *name in @[@"freeze", @"leaving"]) {
        NSString *current = path([NSString stringWithFormat:@"current-%@.txt", name]);
        if (![files fileExistsAtPath:current]) continue;
        NSString *previous = path([NSString stringWithFormat:@"previous-%@.txt", name]);
        [files removeItemAtPath:previous error:nil];
        [files moveItemAtPath:current toPath:previous error:nil];
        if ([name isEqualToString:@"freeze"]) SGLog(@"freeze report: the last launch stalled, Mod > Share full log carries its report");
    }
    SGHangSamplerPrepare();
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    // Pings run only while Spotify is on screen: launching before that is not a freeze, and in the background
    // they would wake main four times a second for as long as music plays.
    static dispatch_once_t once;
    [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        atomic_store(&sg_watching, true);
        dispatch_once(&once, ^{
            pthread_t thread;
            if (pthread_create(&thread, NULL, watch, NULL) == 0) pthread_detach(thread);
        });
    }];
    [center addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        atomic_store(&sg_watching, false);
    }];
    // Resign, not background: going to the app switcher only resigns, and a stuck Spotify is closed from there.
    [center addObserverForName:UIApplicationWillResignActiveNotification object:nil queue:nil
                    usingBlock:^(NSNotification *note) { saveLeavingLog(); }];
}
