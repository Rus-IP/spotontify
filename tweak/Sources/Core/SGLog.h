#import <Foundation/Foundation.h>
#import <os/log.h>

// %{public}s so idevicesyslog on the Mac sees the text instead of <private>. The line is also kept in memory while
// something asks for it: always in a build with the phone driver (FLEX builds, SG_DRIVER in tweak/Makefile), for the
// driver's log and wait commands (Diagnostics/Driver.m); in any build while Bug mark is on, for the marks' logs
// (Diagnostics/SGBugMark.m), which the system log's own store does not always reach. Off, SGLogRemember returns at once.
#define SGLog(fmt, ...) do { \
    NSString *sg_log_line_ = [NSString stringWithFormat:(fmt), ##__VA_ARGS__]; \
    os_log_with_type(OS_LOG_DEFAULT, OS_LOG_TYPE_DEFAULT, "[spotifyglass] %{public}s", sg_log_line_.UTF8String); \
    SGLogRemember(sg_log_line_); \
} while (0)
void SGLogRemember(NSString *line);
// Keeps the last lines in memory from now on, or stops and forgets them (a driver build keeps them whatever this says).
void SGLogKeepRecent(BOOL on);
// The remembered lines numbered after `after`, oldest first, each {seq, t (seconds since 1970), text}.
NSArray<NSDictionary *> *SGLogRecent(uint64_t after);
uint64_t SGLogLastSeq(void);
// The first lines remembered since launch (up to 2000), kept after the recent ones have moved on.
NSArray<NSDictionary *> *SGLogLaunch(void);

// Long dumps, split into numbered parts under the unified log's size cap.
void SGLogLong(NSString *tag, NSString *text);
// Logs every class of the list that this Spotify does not have; a feature calls it from its %ctor.
void SGRequireClasses(NSArray<NSString *> *names);
