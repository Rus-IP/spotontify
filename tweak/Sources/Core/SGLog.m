#import "SGLog.h"
#import <os/lock.h>
#import <stdatomic.h>

// tweak/Makefile sets it; the harnesses that build this file alone do not.
#ifndef SG_DRIVER
#define SG_DRIVER 0
#endif

// The last lines, for the phone driver and Bug mark: two minutes of the mod's busiest stretch are about 1200. They
// come from any thread, so a lock, never the main queue.
static const NSUInteger kRemembered = 3000;
static os_unfair_lock sg_logLock = OS_UNFAIR_LOCK_INIT;
static NSMutableArray<NSDictionary *> *sg_logLines;
static uint64_t sg_logSeq;
static atomic_bool sg_logKeep = SG_DRIVER;
// The launch's first lines too, kept whatever comes after: a mark made minutes into a launch still tells how the pages
// came up (A1, 5 Dec: Home came up black and nothing of its launch was in the mark).
static const NSUInteger kLaunchKept = 2000;
static NSMutableArray<NSDictionary *> *sg_launchLines;

void SGLogKeepRecent(BOOL on) {
    on = on || SG_DRIVER;
    atomic_store(&sg_logKeep, on);
    if (on) return;
    os_unfair_lock_lock(&sg_logLock);
    sg_logLines = nil;
    sg_launchLines = nil;
    os_unfair_lock_unlock(&sg_logLock);
}

void SGLogRemember(NSString *line) {
    if (!atomic_load_explicit(&sg_logKeep, memory_order_relaxed)) return;
    NSTimeInterval now = NSDate.date.timeIntervalSince1970;
    os_unfair_lock_lock(&sg_logLock);
    if (!sg_logLines) sg_logLines = [NSMutableArray array];
    NSDictionary *entry = @{@"seq" : @(++sg_logSeq), @"t" : @(now), @"text" : line ?: @""};
    [sg_logLines addObject:entry];
    if (!sg_launchLines) sg_launchLines = [NSMutableArray array];
    if (sg_launchLines.count < kLaunchKept) [sg_launchLines addObject:entry];
    if (sg_logLines.count > kRemembered) [sg_logLines removeObjectAtIndex:0];
    os_unfair_lock_unlock(&sg_logLock);
}

NSArray<NSDictionary *> *SGLogRecent(uint64_t after) {
    os_unfair_lock_lock(&sg_logLock);
    NSIndexSet *newer = [sg_logLines indexesOfObjectsPassingTest:^BOOL(NSDictionary *entry, NSUInteger i, BOOL *stop) {
        return [entry[@"seq"] unsignedLongLongValue] > after;
    }];
    NSArray<NSDictionary *> *lines = (sg_logLines ? [sg_logLines objectsAtIndexes:newer] : nil) ?: @[];
    os_unfair_lock_unlock(&sg_logLock);
    return lines;
}

NSArray<NSDictionary *> *SGLogLaunch(void) {
    os_unfair_lock_lock(&sg_logLock);
    NSArray<NSDictionary *> *lines = [sg_launchLines copy] ?: @[];
    os_unfair_lock_unlock(&sg_logLock);
    return lines;
}

uint64_t SGLogLastSeq(void) {
    os_unfair_lock_lock(&sg_logLock);
    uint64_t seq = sg_logSeq;
    os_unfair_lock_unlock(&sg_logLock);
    return seq;
}

// The unified log cuts a message at about 1 KB, so long dumps go out as numbered parts.
void SGLogLong(NSString *tag, NSString *text) {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    NSMutableString *current = [NSMutableString string];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if (current.length && [current lengthOfBytesUsingEncoding:NSUTF8StringEncoding] + [line lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 900) {
            [parts addObject:[current copy]];
            [current setString:@""];
        }
        [current appendFormat:@"%@\n", line];
    }
    if (current.length) [parts addObject:current];
    [parts enumerateObjectsUsingBlock:^(NSString *part, NSUInteger i, BOOL *stop) {
        SGLog(@"%@ %lu/%lu\n%@", tag, (unsigned long)i + 1, (unsigned long)parts.count, part);
    }];
}

Class SGFindClass(NSString *name) {
    static NSMutableSet<NSString *> *missing;
    if ([missing containsObject:name]) return Nil;
    Class found = NSClassFromString(name);
    if (found) return found;
    if (!missing) missing = [NSMutableSet set];
    [missing addObject:name];
    return Nil;
}

void SGRequireClasses(NSArray<NSString *> *names) {
    for (NSString *name in names) {
        if (!SGFindClass(name)) SGLog(@"class %@ not found, its hooks are inactive", name);
    }
}
