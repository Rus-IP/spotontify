#import "Core/SGCore.h"
#import "Shared/Lyrics/Lyrics.h"
#import "FriendsActivityAPI.h"

static NSString *const kBuddyListURL = @"https://spclient.wg.spotify.com/presence-view/v1/buddylist";
static const int64_t kListeningNowThresholdMs = 5 * 60 * 1000;

@implementation SGFriendActivityItem

- (BOOL)listeningNow {
    if (self.timestampMs <= 0) return NO;
    int64_t nowMs = (int64_t)([[NSDate date] timeIntervalSince1970] * 1000.0);
    int64_t ageMs = nowMs - self.timestampMs;
    return ageMs >= -60000 && ageMs <= kListeningNowThresholdMs;
}

- (NSString *)relativeTimeText {
    if (self.timestampMs <= 0) return @"";
    int64_t nowMs = (int64_t)([[NSDate date] timeIntervalSince1970] * 1000.0);
    int64_t diffSec = (nowMs - self.timestampMs) / 1000;
    if (diffSec < 180) return @"Now";
    int64_t mins = diffSec / 60;
    if (mins < 60) return [NSString stringWithFormat:@"%lldm", mins];
    int64_t hours = mins / 60;
    if (hours < 24) return [NSString stringWithFormat:@"%lldh", hours];
    int64_t days = hours / 24;
    if (days < 30) return [NSString stringWithFormat:@"%lldd", days];
    return [NSString stringWithFormat:@"%lldw", days / 7];
}

@end

@implementation SGFriendsActivityResult
@end

static NSString *asString(id value) {
    return [value isKindOfClass:NSString.class] ? (NSString *)value : nil;
}

static NSDictionary *asDict(id value) {
    return [value isKindOfClass:NSDictionary.class] ? (NSDictionary *)value : nil;
}

static int64_t asInt64(id value) {
    if ([value isKindOfClass:NSNumber.class]) return [(NSNumber *)value longLongValue];
    if ([value isKindOfClass:NSString.class]) return [(NSString *)value longLongValue];
    return 0;
}

static NSArray<SGFriendActivityItem *> *parseFriends(NSDictionary *json) {
    id rawFriends = json[@"friends"];
    if (![rawFriends isKindOfClass:NSArray.class]) return nil;
    NSMutableArray<SGFriendActivityItem *> *parsed = [NSMutableArray array];
    for (id entry in (NSArray *)rawFriends) {
        NSDictionary *row = asDict(entry);
        if (!row) continue;
        NSDictionary *user = asDict(row[@"user"]);
        NSDictionary *track = asDict(row[@"track"]);
        if (!user && !track) continue;
        NSDictionary *artist = asDict(track[@"artist"]);
        NSDictionary *album = asDict(track[@"album"]);
        NSDictionary *context = asDict(track[@"context"]);

        SGFriendActivityItem *item = [SGFriendActivityItem new];
        item.timestampMs = asInt64(row[@"timestamp"]);
        item.userName = asString(user[@"name"]) ?: @"Friend";
        item.userURI = asString(user[@"uri"]);
        item.userImageURL = asString(user[@"imageUrl"]);
        item.trackName = asString(track[@"name"]) ?: @"";
        item.trackURI = asString(track[@"uri"]);
        item.trackImageURL = asString(track[@"imageUrl"]);
        item.artistName = asString(artist[@"name"]) ?: @"";
        item.artistURI = asString(artist[@"uri"]);
        item.albumName = asString(album[@"name"]) ?: @"";
        item.albumURI = asString(album[@"uri"]);
        item.contextName = asString(context[@"name"]) ?: @"";
        item.contextURI = asString(context[@"uri"]);
        [parsed addObject:item];
    }
    [parsed sortUsingComparator:^NSComparisonResult(SGFriendActivityItem *a, SGFriendActivityItem *b) {
        if (a.timestampMs > b.timestampMs) return NSOrderedAscending;
        if (a.timestampMs < b.timestampMs) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    return parsed;
}

static NSString *safeSnippet(NSData *data) {
    if (!data.length) return @"(empty)";
    NSUInteger cap = MIN(data.length, (NSUInteger)160);
    NSString *text = [[NSString alloc] initWithBytes:data.bytes length:cap encoding:NSUTF8StringEncoding];
    if (!text) return [NSString stringWithFormat:@"(%lu binary bytes)", (unsigned long)data.length];
    text = [text stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    text = [text stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
    // Never leak anything resembling a bearer token even if a server echoes headers back.
    if ([text.lowercaseString containsString:@"bearer "]) return @"(redacted)";
    return text;
}

static NSDictionary<NSString *, NSString *> *buildHeaders(NSDictionary<NSString *, NSString *> *captured, NSString *strategy) {
    NSMutableDictionary<NSString *, NSString *> *out = [NSMutableDictionary dictionary];
    if ([strategy isEqualToString:@"full"]) {
        [out addEntriesFromDictionary:captured];
    } else if ([strategy isEqualToString:@"bearer+client-token"]) {
        if (captured[@"authorization"]) out[@"authorization"] = captured[@"authorization"];
        if (captured[@"client-token"]) out[@"client-token"] = captured[@"client-token"];
    } else {
        if (captured[@"authorization"]) out[@"authorization"] = captured[@"authorization"];
    }
    out[@"Accept"] = @"application/json";
    return out;
}

@interface SGFriendsProbeRunner : NSObject
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *capturedHeaders;
@property (nonatomic, copy) NSArray<NSString *> *strategies;
@property (nonatomic) NSUInteger index;
@property (nonatomic, strong) NSMutableArray<NSString *> *logLines;
@property (nonatomic, copy) void (^completion)(SGFriendsActivityResult *result);
@property (nonatomic) BOOL finished;
@end

@implementation SGFriendsProbeRunner

- (void)finishWithResult:(SGFriendsActivityResult *)result {
    if (self.finished) return;
    self.finished = YES;
    void (^done)(SGFriendsActivityResult *) = self.completion;
    self.completion = nil;
    if (done) done(result);
}

- (void)runNext {
    if (self.finished) return;
    if (self.index >= self.strategies.count) {
        SGFriendsActivityResult *failed = [SGFriendsActivityResult new];
        failed.statusCode = 0;
        failed.strategy = @"none";
        failed.diagnostics = [self.logLines componentsJoinedByString:@"\n"];
        failed.errorText = @"All buddylist probe attempts failed.";
        [self finishWithResult:failed];
        return;
    }

    NSString *strategy = self.strategies[self.index++];
    NSDictionary<NSString *, NSString *> *headers = buildHeaders(self.capturedHeaders, strategy);
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:kBuddyListURL]];
    req.HTTPMethod = @"GET";
    req.timeoutInterval = 15;
    req.allHTTPHeaderFields = headers;

    [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)response : nil;
        NSInteger status = http ? http.statusCode : 0;
        NSString *contentType = http ? (asString(http.allHeaderFields[@"Content-Type"]) ?: @"unknown") : @"none";

        NSError *jsonError = nil;
        id obj = (data.length > 0 && data.length <= 4 * 1024 * 1024)
            ? [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError]
            : nil;
        NSDictionary *dict = asDict(obj);
        NSArray<SGFriendActivityItem *> *items = (status == 200 && dict) ? parseFriends(dict) : nil;

        NSString *keysText = dict ? [[dict.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@", "] : @"n/a";
        NSString *line = nil;
        if (error) {
            line = [NSString stringWithFormat:@"[%@] transport error: %@ (%ld)", strategy, error.localizedDescription, (long)error.code];
        } else if (status == 200 && items) {
            line = [NSString stringWithFormat:@"[%@] HTTP 200 (%lu bytes, %@, keys=[%@], friends=%lu)",
                    strategy, (unsigned long)data.length, contentType, keysText, (unsigned long)items.count];
        } else {
            line = [NSString stringWithFormat:@"[%@] HTTP %ld (%lu bytes, %@, keys=[%@], body=%@)",
                    strategy, (long)status, (unsigned long)data.length, contentType, keysText, safeSnippet(data)];
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.finished) return;
            [self.logLines addObject:line];
            SGLog(@"friends-activity: %@", line);

            if (status == 200 && items) {
                SGFriendsActivityResult *ok = [SGFriendsActivityResult new];
                ok.items = items;
                ok.statusCode = status;
                ok.strategy = strategy;
                ok.diagnostics = [self.logLines componentsJoinedByString:@"\n"];
                [self finishWithResult:ok];
                return;
            }

            if (self.index < self.strategies.count) {
                [self runNext];
                return;
            }

            SGFriendsActivityResult *res = [SGFriendsActivityResult new];
            res.statusCode = status;
            res.strategy = strategy;
            res.diagnostics = [self.logLines componentsJoinedByString:@"\n"];
            res.errorText = error
                ? error.localizedDescription
                : [NSString stringWithFormat:@"HTTP %ld from presence-view/v1/buddylist", (long)status];
            [self finishWithResult:res];
        });
    }] resume];
}

@end

void SGFriendsActivityFetch(void (^completion)(SGFriendsActivityResult *result)) {
    NSCAssert(NSThread.isMainThread, @"SGFriendsActivityFetch must be called on main");
    SGFriendsProbeRunner *runner = [SGFriendsProbeRunner new];
    runner.completion = completion;
    runner.logLines = [NSMutableArray array];
    runner.strategies = @[@"full", @"bearer+client-token", @"bearer-only"];

    __block BOOL gotHeaders = NO;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 12 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (gotHeaders || runner.finished) return;
        [runner.logLines addObject:@"Timed out waiting for SGSpclientHeaders (open Home or play a track so Spotify hits spclient)."];
        SGFriendsActivityResult *timeout = [SGFriendsActivityResult new];
        timeout.statusCode = 0;
        timeout.strategy = @"wait-headers";
        timeout.diagnostics = [runner.logLines componentsJoinedByString:@"\n"];
        timeout.errorText = @"No spclient token captured yet. Browse Home or play a track, then pull to refresh.";
        [runner finishWithResult:timeout];
    });

    SGSpclientHeaders(^(NSDictionary<NSString *, NSString *> *headers) {
        if (runner.finished) return;
        gotHeaders = YES;
        NSArray<NSString *> *names = [[headers.allKeys sortedArrayUsingSelector:@selector(compare:)] copy];
        [runner.logLines addObject:[NSString stringWithFormat:@"Captured header names: [%@]", [names componentsJoinedByString:@", "]]];
        runner.capturedHeaders = headers;
        [runner runNext];
    });
}
