#import <UIKit/UIKit.h>
#import <mach/mach_time.h>
#import <os/lock.h>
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
static atomic_uint_fast64_t sg_ping;       // mach time of the ping main has not answered yet, 0 when none
static atomic_uint_fast64_t sg_answeredAt; // mach time main answered the last ping
static atomic_bool sg_watching;            // Spotify on screen: pings only then, never for hours of background audio
static atomic_bool sg_freezeLogPending;    // coalesces freeze log reads without dropping them for leaving logs
static atomic_bool sg_leavingPending;      // coalesces leaving log reads on sg_logQueue
static atomic_uint_fast64_t sg_leavingTask;
static uint64_t sg_lastLeaving;            // main thread only

static dispatch_queue_t sg_logQueue;
static os_unfair_lock sg_reportLock = OS_UNFAIR_LOCK_INIT;
static uint64_t sg_reportStall;
static NSDate *sg_reportSince;
static NSString *sg_reportState;
static NSString *sg_reportFrames;
static NSString *sg_reportLog;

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

static void publishFreezeSnapshot(uint64_t stallID, NSDate *since, NSString *state, NSString *frames) {
    os_unfair_lock_lock(&sg_reportLock);
    if (sg_reportStall != stallID) {
        sg_reportStall = stallID;
        sg_reportLog = nil;
    }
    sg_reportSince = since;
    sg_reportState = [state copy];
    sg_reportFrames = [frames copy];
    // Write under sg_reportLock so watch and sg_logQueue never race on current-freeze.txt
    // (SGProcessLog runs outside this lock; the atomic file write itself takes ~1-2 ms).
    writeFreeze(sg_reportSince, sg_reportState, sg_reportFrames, sg_reportLog);
    os_unfair_lock_unlock(&sg_reportLock);
}

// Read OSLogStore off the watch thread so a slow (20 s+) store scan never blinds the 250 ms ping loop or
// inflates the reported recovery duration, and never overwrites a recovered stall with "still stuck".
// Queued on serial sg_logQueue with its own pending flag so an in-flight saveLeavingLog never drops a freeze log.
static void fetchFreezeLogAsync(uint64_t stallID) {
    if (!sg_logQueue || atomic_exchange(&sg_freezeLogPending, true)) return;
    dispatch_async(sg_logQueue, ^{
        @autoreleasepool {
            NSString *captured = SGProcessLog(120, kLogLines, NULL);
            os_unfair_lock_lock(&sg_reportLock);
            if (sg_reportStall == stallID && sg_reportSince && sg_reportState && sg_reportFrames) {
                sg_reportLog = captured;
                writeFreeze(sg_reportSince, sg_reportState, sg_reportFrames, captured);
            }
            os_unfair_lock_unlock(&sg_reportLock);
        }
        atomic_store(&sg_freezeLogPending, false);
    });
}

// [diag:perf] Lags under the 2 s stall (owner's mark 6, 2026-12-12): how late main answered the watch's pings while
// Spotify is on screen, summed up once a minute with the thermal state. Watch thread only. Remove when the lag
// bug is closed.
static unsigned sg_lateCounts[3];   // over 100, 250, 500 ms
static double sg_lateWorst;
static uint64_t sg_lateSince;
// Logs what was counted since sg_lateSince, if anything ran late, and starts afresh (0 when off screen).
static void flushPingLateness(uint64_t now, BOOL onScreen) {
    if (sg_lateSince && sg_lateCounts[0]) {
        SGLog(@"[diag:perf] main answered late in the last %.0f s: over 100 ms x%u, over 250 ms x%u, over 500 ms x%u, worst %.0f ms, thermal %ld",
              seconds(now - sg_lateSince), sg_lateCounts[0], sg_lateCounts[1], sg_lateCounts[2], sg_lateWorst * 1000,
              (long)NSProcessInfo.processInfo.thermalState);
    }
    sg_lateCounts[0] = sg_lateCounts[1] = sg_lateCounts[2] = 0;
    sg_lateWorst = 0;
    sg_lateSince = onScreen ? now : 0;
}

static void notePingLateness(double late, uint64_t now) {
    if (!sg_lateSince) sg_lateSince = now;
    if (late > 0.1) sg_lateCounts[0]++;
    if (late > 0.25) sg_lateCounts[1]++;
    if (late > 0.5) sg_lateCounts[2]++;
    if (late > sg_lateWorst) sg_lateWorst = late;
    if (seconds(now - sg_lateSince) >= 60) flushPingLateness(now, YES);
}

static void *watch(void *unused) {
    uint64_t sent = 0;    // [diag:perf] when the last ping went out, 0 when none is to be measured
    uint64_t stall = 0;   // the ping a stall began with, 0 when none
    int stacks = 0;
    double lastStack = 0;
    NSDate *since;
    NSMutableString *frames;
    for (;;) {
        // Only the sleep is timed: stack sampling can take milliseconds.
        uint64_t slept = mach_absolute_time();
        usleep(kTick);
        @autoreleasepool {
            uint64_t now = mach_absolute_time();
            uint64_t ping = atomic_load(&sg_ping);
            bool watching = atomic_load(&sg_watching);
            // Off screen means main delivered the notification, so a stall that was on has ended too.
            if (!ping || !watching) {
                if (stall) {
                    uint64_t answered = atomic_load(&sg_answeredAt);
                    uint64_t endTime = (answered > stall && answered <= now) ? answered : now;
                    double lasted = seconds(endTime - stall);
                    NSString *state = [NSString stringWithFormat:@"it answered again about %.1f s later", lasted];
                    publishFreezeSnapshot(stall, since, state, frames);
                    SGLog(@"freeze report: the main thread answered again after %.1f s", lasted);
                    stall = 0;
                }
                if (!watching) {
                    atomic_store(&sg_ping, 0);
                    sent = 0;
                    // Off screen: what a short visit counted is told now, and the next minute starts on return.
                    if (sg_lateSince) flushPingLateness(now, NO);
                    continue;
                }
                uint64_t answered = atomic_load(&sg_answeredAt);
                if (sent && answered >= sent) notePingLateness(seconds(answered - sent), now);
                sent = now;
                atomic_store(&sg_ping, now);
                dispatch_async(dispatch_get_main_queue(), ^{
                    atomic_store(&sg_answeredAt, mach_absolute_time());
                    atomic_store(&sg_ping, 0);
                });
                continue;
            }
            // A sleep that ran long means the whole process was suspended, ping and all. Without a stall on, the
            // wait was not main's: ping again. With one on, it goes on, as main has not answered either.
            if (seconds(now - slept) > kAsleep && !stall) {
                atomic_store(&sg_ping, 0);
                sent = 0;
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
                // On disk before anything that could block behind what main holds (dyld's lock for the stack's
                // names, the log): a kill from here on still leaves the time.
                publishFreezeSnapshot(stall, since, stuck(stalled), frames);
                SGLog(@"freeze report: the main thread has not answered for %.1f s", stalled);
            }
            if (stacks >= kMaxStacks || (stacks && stalled - lastStack < kResample)) continue;
            stacks++;
            lastStack = stalled;
            [frames appendFormat:@"-- main thread %.1f s in\n%@\n", stalled, SGHangMainStack()];
            publishFreezeSnapshot(stall, since, stuck(stalled), frames);
            // The log once at the start and once more a few stacks on, read asynchronously off the watch thread.
            if (stacks == 1 || stacks == 4) fetchFreezeLogAsync(stall);
        }
    }
    return NULL;
}

// The app switcher, Control Center, a call: once a minute at most, as each read takes a second or two.
static void saveLeavingLog(void) {
    uint64_t now = mach_absolute_time();
    if (sg_lastLeaving && seconds(now - sg_lastLeaving) < kLeavingEvery) return;
    if (!sg_logQueue || atomic_exchange(&sg_leavingPending, true)) return;
    sg_lastLeaving = now;
    UIApplication *app = UIApplication.sharedApplication;
    dispatch_block_t end = ^{
        UIBackgroundTaskIdentifier tid = (UIBackgroundTaskIdentifier)atomic_exchange(&sg_leavingTask, (uint64_t)UIBackgroundTaskInvalid);
        if (tid != UIBackgroundTaskInvalid) [app endBackgroundTask:tid];
    };
    UIBackgroundTaskIdentifier started = [app beginBackgroundTaskWithName:@"Vitrine leaving log" expirationHandler:end];
    atomic_store(&sg_leavingTask, (uint64_t)started);
    dispatch_async(sg_logQueue, ^{
        @autoreleasepool {
            // [diag:perf] What each read costs: it runs at every leave, at most once a minute (mark 6, 2026-12-12).
            uint64_t began = mach_absolute_time();
            NSUInteger total = 0;
            NSString *log = SGProcessLog(60, kLogLines, &total);
            SGLog(@"[diag:perf] leaving log: %lu entries read in %.2f s", (unsigned long)total, seconds(mach_absolute_time() - began));
            NSString *text = [NSString stringWithFormat:@"%@Spotify left the screen at %@\n\n%@\n", header(), stamp(NSDate.date), log];
            [text writeToFile:path(@"current-leaving.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
        }
        atomic_store(&sg_leavingPending, false);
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
    sg_logQueue = dispatch_queue_create("spotifyglass.freeze.log", DISPATCH_QUEUE_SERIAL);
    atomic_store(&sg_leavingTask, (uint64_t)UIBackgroundTaskInvalid);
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
