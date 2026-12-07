#import <OSLog/OSLog.h>
#import "SGProcessLog.h"

static NSString *levelName(OSLogEntryLogLevel level) {
    switch (level) {
        case OSLogEntryLogLevelDebug: return @"debug";
        case OSLogEntryLogLevelInfo: return @"info";
        case OSLogEntryLogLevelNotice: return @"notice";
        case OSLogEntryLogLevelError: return @"error";
        case OSLogEntryLogLevelFault: return @"fault";
        default: return @"-";
    }
}

NSString *SGProcessLog(NSTimeInterval seconds, NSUInteger limit, NSUInteger *total) {
    if (!limit) limit = 1;
    NSError *error;
    OSLogStore *store = [OSLogStore storeWithScope:OSLogStoreCurrentProcessIdentifier error:&error];
    OSLogPosition *start = [store positionWithTimeIntervalSinceEnd:-seconds];
    NSDateFormatter *time = [NSDateFormatter new];
    time.dateFormat = @"HH:mm:ss.SSS";
    // A ring of the newest lines: Spotify writes up to a thousand a second, so a busy window never holds more than
    // the caller keeps.
    NSMutableArray<NSString *> *ring = [NSMutableArray arrayWithCapacity:MIN(limit, 4096)];
    NSUInteger seen = 0;
    // Some iOS versions may start the current process's store at its beginning whatever the position says, so the
    // dates are checked too.
    NSDate *cutoff = [NSDate dateWithTimeIntervalSinceNow:-seconds];
    for (OSLogEntry *entry in [store entriesEnumeratorWithOptions:0 position:start predicate:nil error:&error]) {
        // Each entry's objects go at once: ten minutes can be hundreds of thousands of entries, and the ring caps
        // only what is kept.
        @autoreleasepool {
            if ([entry isKindOfClass:OSLogEntrySignpost.class] || [entry.date compare:cutoff] == NSOrderedAscending) continue;
            NSString *level = @"-", *where = @"";
            if ([entry isKindOfClass:OSLogEntryLog.class]) {
                OSLogEntryLog *log = (OSLogEntryLog *)entry;
                level = levelName(log.level);
                where = [NSString stringWithFormat:@"%@ %@%@%@", log.sender ?: @"?", log.subsystem ?: @"",
                         log.category.length ? @":" : @"", log.category ?: @""];
            }
            NSString *line = [NSString stringWithFormat:@"%@ %@ %@ %@", [time stringFromDate:entry.date], level, where, entry.composedMessage];
            if (ring.count < limit) [ring addObject:line];
            else ring[seen % limit] = line;
            seen++;
        }
    }
    if (total) *total = seen;
    if (!seen) return [NSString stringWithFormat:@"(none: %@)", error.localizedDescription ?: @"the log is empty"];
    NSArray<NSString *> *lines = ring;
    if (seen > limit) {
        NSUInteger oldest = seen % limit;
        lines = [[ring subarrayWithRange:NSMakeRange(oldest, limit - oldest)]
                 arrayByAddingObjectsFromArray:[ring subarrayWithRange:NSMakeRange(0, oldest)]];
    }
    return [lines componentsJoinedByString:@"\n"];
}
