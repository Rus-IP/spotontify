#import "Core/SGCore.h"
#import "Shared/Lyrics/Lyrics.h"
#import "FriendsActivityAPI.h"
#import "FriendsActivityGating.h"

static NSString *const kListeningActivityFeedURL = @"https://spclient.wg.spotify.com/listening-activity/v1/feed";
static NSString *const kBuddyListURL = @"https://spclient.wg.spotify.com/presence-view/v1/buddylist";
static NSString *const kUserProfileBaseURL = @"https://spclient.wg.spotify.com/user-profile-view/v3/profile/";
static NSString *const kContextResolveBaseURL = @"https://spclient.wg.spotify.com/context-resolve/v1/";
static NSString *const kMetadata4TrackBaseURL = @"https://spclient.wg.spotify.com/metadata/4/track/";
static NSString *const kWebAPITracksURL = @"https://api.spotify.com/v1/tracks?ids=";
static NSString *const kWebAPIEpisodesURL = @"https://api.spotify.com/v1/episodes?ids=";
// Matches Spotify Desktop's 15-minute fallback threshold (9e5 ms) when explicit isPlaying is absent.
static const int64_t kListeningNowThresholdMs = 15 * 60 * 1000;

@implementation SGFriendActivityItem

- (BOOL)listeningNow {
    return SGFriendsActivityIsLive(self.hasIsPlaying, self.isPlaying, self.timestampMs);
}

- (NSString *)relativeTimeText {
    if (self.listeningNow) return @"Now";
    if (self.timestampMs <= 0) return @"";
    int64_t nowMs = (int64_t)([[NSDate date] timeIntervalSince1970] * 1000.0);
    int64_t diffSec = (nowMs - self.timestampMs) / 1000;
    if (diffSec < 60) return @"1m";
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

#pragma mark - Helpers & Caches

static NSString *asString(id value) {
    return [value isKindOfClass:NSString.class] ? (NSString *)value : nil;
}

static NSDictionary *asDict(id value) {
    return [value isKindOfClass:NSDictionary.class] ? (NSDictionary *)value : nil;
}

static NSArray *asArray(id value) {
    return [value isKindOfClass:NSArray.class] ? (NSArray *)value : nil;
}

static int64_t asInt64(id value) {
    if ([value isKindOfClass:NSNumber.class]) return [(NSNumber *)value longLongValue];
    if ([value isKindOfClass:NSString.class]) return [(NSString *)value longLongValue];
    return 0;
}

static int64_t parseTimestampMs(id value) {
    if (!value || value == NSNull.null) return 0;
    if ([value isKindOfClass:NSNumber.class]) {
        int64_t raw = [(NSNumber *)value longLongValue];
        return (raw > 0 && raw < 100000000000LL) ? (raw * 1000LL) : raw;
    }
    if ([value isKindOfClass:NSDictionary.class]) {
        NSDictionary *d = (NSDictionary *)value;
        int64_t secs = asInt64(d[@"seconds"]);
        int64_t nanos = asInt64(d[@"nanos"]);
        return secs > 0 ? (secs * 1000LL + nanos / 1000000LL) : 0;
    }
    if ([value isKindOfClass:NSString.class]) {
        NSString *str = (NSString *)value;
        static NSISO8601DateFormatter *fracFmt;
        static NSISO8601DateFormatter *plainFmt;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            fracFmt = [NSISO8601DateFormatter new];
            fracFmt.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
            plainFmt = [NSISO8601DateFormatter new];
            plainFmt.formatOptions = NSISO8601DateFormatWithInternetDateTime;
        });
        NSDate *date = nil;
        @synchronized (fracFmt) {
            date = [fracFmt dateFromString:str] ?: [plainFmt dateFromString:str];
        }
        if (date) return (int64_t)([date timeIntervalSince1970] * 1000.0);
        int64_t num = [str longLongValue];
        return (num > 0 && num < 100000000000LL) ? (num * 1000LL) : num;
    }
    return 0;
}

static NSString *uriComponent(NSString *uri, NSString *expectedType) {
    if (!uri.length) return nil;
    NSArray<NSString *> *parts = [uri componentsSeparatedByString:@":"];
    if (parts.count < 3 || ![parts[0] isEqualToString:@"spotify"]) return nil;
    if (expectedType && ![parts[1] isEqualToString:expectedType]) return nil;
    NSString *last = parts.lastObject;
    return last.length ? last : nil;
}

static NSString *usernameFromUserURI(NSString *uri) {
    NSString *raw = uriComponent(uri, @"user");
    return raw.length ? raw : uri;
}

static NSString *base62ToHex32(NSString *base62) {
    if (base62.length != 22) return nil;
    static const char *kAlphabet = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ";
    uint8_t bytes[16] = {0};
    for (NSUInteger i = 0; i < base62.length; i++) {
        unichar ch = [base62 characterAtIndex:i];
        if (ch > 127) return nil;
        const char *pos = strchr(kAlphabet, (char)ch);
        if (!pos) return nil;
        uint32_t carry = (uint32_t)(pos - kAlphabet);
        for (int b = 15; b >= 0; b--) {
            uint32_t val = (uint32_t)bytes[b] * 62U + carry;
            bytes[b] = (uint8_t)(val & 0xFFU);
            carry = val >> 8;
        }
        if (carry != 0) return nil;
    }
    NSMutableString *hex = [NSMutableString stringWithCapacity:32];
    for (int i = 0; i < 16; i++) [hex appendFormat:@"%02x", bytes[i]];
    return hex;
}

static NSString *hex32ToBase62(NSString *hex) {
    if (hex.length != 32) return nil;
    static const char *kAlphabet = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ";
    uint8_t bytes[16] = {0};
    for (int i = 0; i < 16; i++) {
        unsigned int v = 0;
        NSScanner *sc = [NSScanner scannerWithString:[hex substringWithRange:NSMakeRange((NSUInteger)(i * 2), 2)]];
        if (![sc scanHexInt:&v]) return nil;
        bytes[i] = (uint8_t)v;
    }
    char out[23];
    out[22] = '\0';
    for (int pos = 21; pos >= 0; pos--) {
        uint32_t rem = 0;
        for (int i = 0; i < 16; i++) {
            uint32_t cur = (rem << 8) | bytes[i];
            bytes[i] = (uint8_t)(cur / 62U);
            rem = cur % 62U;
        }
        out[pos] = kAlphabet[rem];
    }
    return [NSString stringWithUTF8String:out];
}

static NSCache<NSString *, NSDictionary *> *userMetaCache(void) {
    static NSCache<NSString *, NSDictionary *> *c;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ c = [NSCache new]; c.countLimit = 200; });
    return c;
}

static NSCache<NSString *, NSDictionary *> *trackMetaCache(void) {
    static NSCache<NSString *, NSDictionary *> *c;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ c = [NSCache new]; c.countLimit = 400; });
    return c;
}

static NSCache<NSString *, NSString *> *contextNameCache(void) {
    static NSCache<NSString *, NSString *> *c;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ c = [NSCache new]; c.countLimit = 200; });
    return c;
}

static NSString *safeSnippet(NSData *data) {
    if (!data.length) return @"(empty)";
    NSUInteger cap = MIN(data.length, (NSUInteger)160);
    NSString *text = [[NSString alloc] initWithBytes:data.bytes length:cap encoding:NSUTF8StringEncoding];
    if (!text) return [NSString stringWithFormat:@"(%lu binary bytes)", (unsigned long)data.length];
    text = [text stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    text = [text stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
    if ([text.lowercaseString containsString:@"bearer "]) return @"(redacted)";
    return text;
}

static void sortActivityItems(NSMutableArray<SGFriendActivityItem *> *items) {
    [items sortUsingComparator:^NSComparisonResult(SGFriendActivityItem *a, SGFriendActivityItem *b) {
        BOOL aLive = a.listeningNow;
        BOOL bLive = b.listeningNow;
        if (aLive != bLive) return aLive ? NSOrderedAscending : NSOrderedDescending;
        if (a.timestampMs > b.timestampMs) return NSOrderedAscending;
        if (a.timestampMs < b.timestampMs) return NSOrderedDescending;
        return NSOrderedSame;
    }];
}

#pragma mark - Response Parsers

BOOL SGFriendsActivityIsLive(BOOL hasIsPlaying, BOOL isPlaying, int64_t timestampMs) {
    if (hasIsPlaying && isPlaying) return YES;
    if (hasIsPlaying) return NO;
    if (timestampMs <= 0) return NO;
    int64_t nowMs = (int64_t)([[NSDate date] timeIntervalSince1970] * 1000.0);
    int64_t ageMs = nowMs - timestampMs;
    return ageMs >= -60000 && ageMs <= kListeningNowThresholdMs;
}

static BOOL feedActivityJSONIsLive(NSDictionary *activity) {
    if (!activity) return NO;
    id playingVal = activity[@"isPlaying"] ?: activity[@"is_playing"];
    BOOL has = [playingVal isKindOfClass:NSNumber.class];
    return SGFriendsActivityIsLive(has, has && [(NSNumber *)playingVal boolValue], parseTimestampMs(activity[@"timestamp"]));
}

BOOL SGFriendsFeedJSONHasLiveFriend(NSDictionary *json) {
    NSArray *rawEntities = asArray(json[@"entities"]);
    for (id entry in rawEntities) {
        NSDictionary *wrapper = asDict(entry);
        if (!wrapper) continue;
        NSDictionary *entity = asDict(wrapper[@"userEntity"])
            ?: asDict(wrapper[@"followEntity"])
            ?: asDict(wrapper[@"user_entity"])
            ?: asDict(wrapper[@"follow_entity"]);
        if (entity && feedActivityJSONIsLive(asDict(entity[@"activity"]))) return YES;
        NSDictionary *group = asDict(wrapper[@"groupEntity"]) ?: asDict(wrapper[@"group_entity"]);
        for (id m in asArray(group[@"members"])) {
            if (feedActivityJSONIsLive(asDict(asDict(m)[@"activity"]))) return YES;
        }
    }
    return NO;
}

static NSArray<SGFriendActivityItem *> *parseListeningActivityFeed(NSDictionary *json) {
    NSArray *rawEntities = asArray(json[@"entities"]);
    if (!rawEntities) return nil;
    NSMutableArray<SGFriendActivityItem *> *parsed = [NSMutableArray array];
    for (id entry in rawEntities) {
        NSDictionary *wrapper = asDict(entry);
        if (!wrapper) continue;
        NSDictionary *entity = asDict(wrapper[@"userEntity"])
            ?: asDict(wrapper[@"followEntity"])
            ?: asDict(wrapper[@"user_entity"])
            ?: asDict(wrapper[@"follow_entity"]);
        if (!entity) continue;
        NSDictionary *activity = asDict(entity[@"activity"]);
        if (!activity) continue;

        NSString *userURI = asString(entity[@"uri"]);
        NSString *entityURI = asString(activity[@"entityUri"]) ?: asString(activity[@"entity_uri"]) ?: asString(activity[@"uri"]);
        if (!userURI.length || !entityURI.length) continue;

        SGFriendActivityItem *item = [SGFriendActivityItem new];
        item.userURI = userURI;
        item.userName = usernameFromUserURI(userURI) ?: @"Friend";
        item.trackURI = entityURI;
        item.contextURI = asString(activity[@"contextUri"]) ?: asString(activity[@"context_uri"]);
        item.timestampMs = parseTimestampMs(activity[@"timestamp"]);
        id playingVal = activity[@"isPlaying"] ?: activity[@"is_playing"];
        if ([playingVal isKindOfClass:NSNumber.class]) {
            item.hasIsPlaying = YES;
            item.isPlaying = [(NSNumber *)playingVal boolValue];
        }
        [parsed addObject:item];
    }
    sortActivityItems(parsed);
    return parsed;
}

static NSArray<SGFriendActivityItem *> *parseLegacyBuddylist(NSDictionary *json) {
    NSArray *rawFriends = asArray(json[@"friends"]);
    if (!rawFriends) return nil;
    NSMutableArray<SGFriendActivityItem *> *parsed = [NSMutableArray array];
    for (id entry in rawFriends) {
        NSDictionary *row = asDict(entry);
        if (!row) continue;
        NSDictionary *user = asDict(row[@"user"]);
        NSDictionary *track = asDict(row[@"track"]);
        if (!user && !track) continue;
        NSDictionary *artist = asDict(track[@"artist"]);
        NSDictionary *album = asDict(track[@"album"]);
        NSDictionary *context = asDict(track[@"context"]);

        SGFriendActivityItem *item = [SGFriendActivityItem new];
        item.timestampMs = parseTimestampMs(row[@"timestamp"]);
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
    sortActivityItems(parsed);
    return parsed;
}

#pragma mark - Metadata Enrichment

static NSString *pickImageURL(NSArray *images) {
    if (!images.count) return nil;
    NSString *fallback = nil;
    for (id obj in images) {
        NSDictionary *img = asDict(obj);
        NSString *url = asString(img[@"url"]);
        if (!url.length) continue;
        if (!fallback) fallback = url;
        NSInteger w = [img[@"width"] respondsToSelector:@selector(integerValue)] ? [img[@"width"] integerValue] : 0;
        if (w >= 160 && w <= 400) return url;
    }
    return fallback;
}

static void applyTrackMeta(SGFriendActivityItem *item, NSDictionary *meta) {
    if (!meta) return;
    if (asString(meta[@"name"]).length) item.trackName = meta[@"name"];
    if (asString(meta[@"artistName"]).length) item.artistName = meta[@"artistName"];
    if (asString(meta[@"artistURI"]).length) item.artistURI = meta[@"artistURI"];
    if (asString(meta[@"albumName"]).length) item.albumName = meta[@"albumName"];
    if (asString(meta[@"albumURI"]).length) item.albumURI = meta[@"albumURI"];
    if (asString(meta[@"imageURL"]).length) item.trackImageURL = meta[@"imageURL"];
}

static void fetchMetadata4Track(NSString *trackURI, NSDictionary<NSString *, NSString *> *headers, dispatch_group_t group, dispatch_queue_t lockQueue) {
    NSString *trackID = uriComponent(trackURI, @"track");
    NSString *hex = base62ToHex32(trackID);
    if (!hex) return;
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[kMetadata4TrackBaseURL stringByAppendingString:hex]]];
    req.HTTPMethod = @"GET";
    req.timeoutInterval = 10;
    req.allHTTPHeaderFields = headers;
    [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    dispatch_group_enter(group);
    [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)response : nil;
        if (http.statusCode == 200 && data.length > 0) {
            NSDictionary *json = asDict([NSJSONSerialization JSONObjectWithData:data options:0 error:nil]);
            if (json) {
                NSMutableDictionary *meta = [NSMutableDictionary dictionary];
                NSString *name = asString(json[@"name"]);
                if (name.length) meta[@"name"] = name;
                NSArray *artists = asArray(json[@"artist"]);
                NSMutableArray<NSString *> *artistNames = [NSMutableArray array];
                for (id a in artists) {
                    NSDictionary *ad = asDict(a);
                    NSString *an = asString(ad[@"name"]);
                    if (an.length) [artistNames addObject:an];
                    if (!meta[@"artistURI"]) {
                        NSString *b62 = hex32ToBase62(asString(ad[@"gid"]));
                        if (b62) meta[@"artistURI"] = [@"spotify:artist:" stringByAppendingString:b62];
                    }
                }
                if (artistNames.count) meta[@"artistName"] = [artistNames componentsJoinedByString:@", "];
                NSDictionary *album = asDict(json[@"album"]);
                if (album) {
                    NSString *albName = asString(album[@"name"]);
                    if (albName.length) meta[@"albumName"] = albName;
                    NSString *albB62 = hex32ToBase62(asString(album[@"gid"]));
                    if (albB62) meta[@"albumURI"] = [@"spotify:album:" stringByAppendingString:albB62];
                    NSDictionary *coverGroup = asDict(album[@"cover_group"]);
                    NSArray *imgs = asArray(coverGroup[@"image"]);
                    NSDictionary *firstImg = asDict(imgs.firstObject);
                    NSString *fileID = asString(firstImg[@"file_id"]);
                    if (fileID.length) meta[@"imageURL"] = [@"https://i.scdn.co/image/" stringByAppendingString:fileID];
                }
                if (meta.count) {
                    dispatch_sync(lockQueue, ^{ [trackMetaCache() setObject:meta forKey:trackURI]; });
                }
            }
        }
        dispatch_group_leave(group);
    }] resume];
}

static void enrichListeningActivityItems(NSArray<SGFriendActivityItem *> *items,
                                         NSDictionary<NSString *, NSString *> *headers,
                                         NSMutableArray<NSString *> *logLines,
                                         void (^completion)(void)) {
    if (!items.count) {
        completion();
        return;
    }

    dispatch_group_t group = dispatch_group_create();
    dispatch_queue_t lockQueue = dispatch_queue_create("spotifyglass.friends.meta", DISPATCH_QUEUE_SERIAL);

    // 1. Resolve unique user profiles via spclient user-profile-view/v3.
    NSMutableSet<NSString *> *missingUsers = [NSMutableSet set];
    for (SGFriendActivityItem *item in items) {
        NSString *username = usernameFromUserURI(item.userURI);
        if (username.length && ![userMetaCache() objectForKey:username]) {
            [missingUsers addObject:username];
        }
    }
    __block NSInteger userResolved = 0;
    __block NSInteger userStatusSample = 0;
    for (NSString *username in missingUsers) {
        NSString *encoded = [username stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet];
        if (!encoded.length) continue;
        NSString *urlStr = [NSString stringWithFormat:@"%@%@?playlist_limit=0&artist_limit=0&episode_limit=0", kUserProfileBaseURL, encoded];
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlStr]];
        req.HTTPMethod = @"GET";
        req.timeoutInterval = 10;
        req.allHTTPHeaderFields = headers;
        [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
        dispatch_group_enter(group);
        [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)response : nil;
            NSInteger st = http ? http.statusCode : 0;
            NSDictionary *json = (st == 200 && data.length > 0) ? asDict([NSJSONSerialization JSONObjectWithData:data options:0 error:nil]) : nil;
            dispatch_sync(lockQueue, ^{
                if (userStatusSample == 0) userStatusSample = st;
                if (json) {
                    NSMutableDictionary *meta = [NSMutableDictionary dictionary];
                    NSString *name = asString(json[@"name"]);
                    if (name.length) meta[@"name"] = name;
                    NSString *img = asString(json[@"image_url"]) ?: asString(json[@"imageUrl"]);
                    if (img.length) meta[@"imageURL"] = img;
                    [userMetaCache() setObject:meta forKey:username];
                    userResolved++;
                }
            });
            dispatch_group_leave(group);
        }] resume];
    }

    // 2. Resolve unique tracks (and podcast episodes) in batches via Web API, with metadata/4 fallback.
    NSMutableArray<NSString *> *missingTrackIDs = [NSMutableArray array];
    NSMutableSet<NSString *> *seenTrackIDs = [NSMutableSet set];
    NSMutableArray<NSString *> *missingEpisodeIDs = [NSMutableArray array];
    NSMutableSet<NSString *> *seenEpisodeIDs = [NSMutableSet set];
    for (SGFriendActivityItem *item in items) {
        if (!item.trackURI.length || [trackMetaCache() objectForKey:item.trackURI]) continue;
        NSString *tid = uriComponent(item.trackURI, @"track");
        if (tid.length && ![seenTrackIDs containsObject:tid]) {
            [seenTrackIDs addObject:tid];
            [missingTrackIDs addObject:tid];
            continue;
        }
        NSString *eid = uriComponent(item.trackURI, @"episode");
        if (eid.length && ![seenEpisodeIDs containsObject:eid]) {
            [seenEpisodeIDs addObject:eid];
            [missingEpisodeIDs addObject:eid];
        }
    }

    __block NSInteger trackAPIStatus = 0;
    __block NSInteger tracksResolved = 0;
    for (NSUInteger offset = 0; offset < missingTrackIDs.count; offset += 50) {
        NSUInteger len = MIN((NSUInteger)50, missingTrackIDs.count - offset);
        NSArray<NSString *> *chunk = [missingTrackIDs subarrayWithRange:NSMakeRange(offset, len)];
        NSString *urlStr = [kWebAPITracksURL stringByAppendingString:[chunk componentsJoinedByString:@","]];
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlStr]];
        req.HTTPMethod = @"GET";
        req.timeoutInterval = 10;
        if (headers[@"authorization"]) [req setValue:headers[@"authorization"] forHTTPHeaderField:@"Authorization"];
        [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
        dispatch_group_enter(group);
        [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)response : nil;
            NSInteger st = http ? http.statusCode : 0;
            NSDictionary *json = (st == 200 && data.length > 0) ? asDict([NSJSONSerialization JSONObjectWithData:data options:0 error:nil]) : nil;
            NSArray *tracks = asArray(json[@"tracks"]);
            if (tracks.count > 0) {
                dispatch_sync(lockQueue, ^{
                    if (trackAPIStatus == 0) trackAPIStatus = st;
                    for (id t in tracks) {
                        NSDictionary *td = asDict(t);
                        NSString *uri = asString(td[@"uri"]);
                        if (!uri.length) continue;
                        NSMutableDictionary *meta = [NSMutableDictionary dictionary];
                        NSString *name = asString(td[@"name"]);
                        if (name.length) meta[@"name"] = name;
                        NSArray *artists = asArray(td[@"artists"]);
                        NSMutableArray<NSString *> *artistNames = [NSMutableArray array];
                        for (id a in artists) {
                            NSDictionary *ad = asDict(a);
                            NSString *an = asString(ad[@"name"]);
                            if (an.length) [artistNames addObject:an];
                            if (!meta[@"artistURI"] && asString(ad[@"uri"]).length) meta[@"artistURI"] = ad[@"uri"];
                        }
                        if (artistNames.count) meta[@"artistName"] = [artistNames componentsJoinedByString:@", "];
                        NSDictionary *album = asDict(td[@"album"]);
                        if (album) {
                            if (asString(album[@"name"]).length) meta[@"albumName"] = album[@"name"];
                            if (asString(album[@"uri"]).length) meta[@"albumURI"] = album[@"uri"];
                            NSString *img = pickImageURL(asArray(album[@"images"]));
                            if (img.length) meta[@"imageURL"] = img;
                        }
                        [trackMetaCache() setObject:meta forKey:uri];
                        tracksResolved++;
                    }
                });
            } else {
                dispatch_sync(lockQueue, ^{ if (trackAPIStatus == 0) trackAPIStatus = st; });
                // Fallback to spclient metadata/4 for each track in this chunk.
                for (NSString *tid in chunk) {
                    fetchMetadata4Track([@"spotify:track:" stringByAppendingString:tid], headers, group, lockQueue);
                }
            }
            dispatch_group_leave(group);
        }] resume];
    }

    for (NSUInteger offset = 0; offset < missingEpisodeIDs.count; offset += 50) {
        NSUInteger len = MIN((NSUInteger)50, missingEpisodeIDs.count - offset);
        NSArray<NSString *> *chunk = [missingEpisodeIDs subarrayWithRange:NSMakeRange(offset, len)];
        NSString *urlStr = [kWebAPIEpisodesURL stringByAppendingString:[chunk componentsJoinedByString:@","]];
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlStr]];
        req.HTTPMethod = @"GET";
        req.timeoutInterval = 10;
        if (headers[@"authorization"]) [req setValue:headers[@"authorization"] forHTTPHeaderField:@"Authorization"];
        [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
        dispatch_group_enter(group);
        [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)response : nil;
            NSDictionary *json = (http.statusCode == 200 && data.length > 0) ? asDict([NSJSONSerialization JSONObjectWithData:data options:0 error:nil]) : nil;
            NSArray *episodes = asArray(json[@"episodes"]);
            if (episodes.count > 0) {
                dispatch_sync(lockQueue, ^{
                    for (id ep in episodes) {
                        NSDictionary *ed = asDict(ep);
                        NSString *uri = asString(ed[@"uri"]);
                        if (!uri.length) continue;
                        NSMutableDictionary *meta = [NSMutableDictionary dictionary];
                        if (asString(ed[@"name"]).length) meta[@"name"] = ed[@"name"];
                        NSDictionary *show = asDict(ed[@"show"]);
                        if (asString(show[@"name"]).length) meta[@"artistName"] = show[@"name"];
                        if (asString(show[@"uri"]).length) meta[@"artistURI"] = show[@"uri"];
                        NSString *img = pickImageURL(asArray(ed[@"images"])) ?: pickImageURL(asArray(show[@"images"]));
                        if (img.length) meta[@"imageURL"] = img;
                        [trackMetaCache() setObject:meta forKey:uri];
                    }
                });
            }
            dispatch_group_leave(group);
        }] resume];
    }

    // 3. Resolve playlist / non-album context names via spclient context-resolve/v1.
    NSMutableSet<NSString *> *missingContexts = [NSMutableSet set];
    for (SGFriendActivityItem *item in items) {
        if (!item.contextURI.length || [contextNameCache() objectForKey:item.contextURI]) continue;
        if ([item.contextURI hasPrefix:@"spotify:playlist:"] || [item.contextURI hasPrefix:@"spotify:show:"]) {
            [missingContexts addObject:item.contextURI];
        }
    }
    for (NSString *ctxURI in missingContexts) {
        NSString *urlStr = [kContextResolveBaseURL stringByAppendingString:ctxURI];
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlStr]];
        req.HTTPMethod = @"GET";
        req.timeoutInterval = 8;
        req.allHTTPHeaderFields = headers;
        [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
        dispatch_group_enter(group);
        [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)response : nil;
            if (http.statusCode == 200 && data.length > 0) {
                NSDictionary *json = asDict([NSJSONSerialization JSONObjectWithData:data options:0 error:nil]);
                NSDictionary *md = asDict(json[@"metadata"]);
                NSString *title = asString(md[@"context_description"]) ?: asString(md[@"title"]) ?: asString(json[@"name"]);
                if (title.length) {
                    dispatch_sync(lockQueue, ^{ [contextNameCache() setObject:title forKey:ctxURI]; });
                }
            }
            dispatch_group_leave(group);
        }] resume];
    }

    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        for (SGFriendActivityItem *item in items) {
            NSString *username = usernameFromUserURI(item.userURI);
            NSDictionary *uMeta = username.length ? [userMetaCache() objectForKey:username] : nil;
            if (uMeta) {
                if (asString(uMeta[@"name"]).length) item.userName = uMeta[@"name"];
                if (asString(uMeta[@"imageURL"]).length) item.userImageURL = uMeta[@"imageURL"];
            }
            NSDictionary *tMeta = item.trackURI.length ? [trackMetaCache() objectForKey:item.trackURI] : nil;
            applyTrackMeta(item, tMeta);

            if (item.contextURI.length) {
                NSString *cachedCtx = [contextNameCache() objectForKey:item.contextURI];
                if (cachedCtx.length) {
                    item.contextName = cachedCtx;
                } else if (item.albumURI.length && [item.contextURI isEqualToString:item.albumURI]) {
                    item.contextName = item.albumName;
                } else if (item.artistURI.length && [item.contextURI isEqualToString:item.artistURI]) {
                    item.contextName = item.artistName;
                }
            }
        }
        [logLines addObject:[NSString stringWithFormat:@"Meta: users %ld/%lu (HTTP %ld), tracks %ld/%lu (HTTP %ld)",
                             (long)userResolved, (unsigned long)missingUsers.count, (long)userStatusSample,
                             (long)tracksResolved, (unsigned long)missingTrackIDs.count, (long)trackAPIStatus]];
        completion();
    });
}

#pragma mark - Probe Runner

static NSDictionary<NSString *, NSString *> *buildHeaders(NSDictionary<NSString *, NSString *> *captured, NSString *headerMode, BOOL isJSONPost) {
    NSMutableDictionary<NSString *, NSString *> *out = [NSMutableDictionary dictionary];
    if ([headerMode isEqualToString:@"full"]) {
        [out addEntriesFromDictionary:captured];
    } else if ([headerMode isEqualToString:@"bearer+client-token"]) {
        if (captured[@"authorization"]) out[@"authorization"] = captured[@"authorization"];
        if (captured[@"client-token"]) out[@"client-token"] = captured[@"client-token"];
    } else {
        if (captured[@"authorization"]) out[@"authorization"] = captured[@"authorization"];
    }
    out[@"Accept"] = @"application/json";
    if (isJSONPost) out[@"Content-Type"] = @"application/json";
    return out;
}

@interface SGFriendsProbeStep : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *urlString;
@property (nonatomic, copy) NSString *method;
@property (nonatomic, copy) NSString *headerMode;
@property (nonatomic) BOOL isListeningActivity;
@end

@implementation SGFriendsProbeStep
@end

@interface SGFriendsProbeRunner : NSObject
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *capturedHeaders;
@property (nonatomic, copy) NSArray<SGFriendsProbeStep *> *steps;
@property (nonatomic) NSUInteger index;
@property (nonatomic, strong) NSMutableArray<NSString *> *logLines;
@property (nonatomic, strong) SGFriendsActivityResult *bestEmptyResult;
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
    if (self.index >= self.steps.count) {
        if (self.bestEmptyResult) {
            self.bestEmptyResult.diagnostics = [self.logLines componentsJoinedByString:@"\n"];
            [self finishWithResult:self.bestEmptyResult];
            return;
        }
        SGFriendsActivityResult *failed = [SGFriendsActivityResult new];
        failed.statusCode = 0;
        failed.strategy = @"none";
        failed.diagnostics = [self.logLines componentsJoinedByString:@"\n"];
        failed.errorText = @"All activity probe attempts failed.";
        [self finishWithResult:failed];
        return;
    }

    SGFriendsProbeStep *step = self.steps[self.index++];
    BOOL isPost = [step.method isEqualToString:@"POST"];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:step.urlString]];
    req.HTTPMethod = step.method;
    req.timeoutInterval = 15;
    req.allHTTPHeaderFields = buildHeaders(self.capturedHeaders, step.headerMode, isPost);
    if (isPost) {
        req.HTTPBody = [@"{\"unused\":true,\"resultLimit\":100}" dataUsingEncoding:NSUTF8StringEncoding];
    }

    [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)response : nil;
        NSInteger status = http ? http.statusCode : 0;
        NSString *contentType = http ? (asString(http.allHeaderFields[@"Content-Type"]) ?: @"unknown") : @"none";

        id obj = (data.length > 0 && data.length <= 4 * 1024 * 1024)
            ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil]
            : nil;
        NSDictionary *dict = asDict(obj);
        NSArray<SGFriendActivityItem *> *items = nil;
        if (status == 200 && dict) {
            items = step.isListeningActivity ? parseListeningActivityFeed(dict) : parseLegacyBuddylist(dict);
        }

        NSString *keysText = dict ? [[dict.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@", "] : @"n/a";
        NSString *line = nil;
        if (error) {
            line = [NSString stringWithFormat:@"[%@] transport error: %@ (%ld)", step.name, error.localizedDescription, (long)error.code];
        } else if (status == 200 && items) {
            if (items.count == 0 && data.length > 24) {
                line = [NSString stringWithFormat:@"[%@] HTTP 200 (%lu bytes, %@, keys=[%@], items=0, body=%@)",
                        step.name, (unsigned long)data.length, contentType, keysText, safeSnippet(data)];
            } else {
                line = [NSString stringWithFormat:@"[%@] HTTP 200 (%lu bytes, %@, keys=[%@], items=%lu)",
                        step.name, (unsigned long)data.length, contentType, keysText, (unsigned long)items.count];
            }
        } else {
            line = [NSString stringWithFormat:@"[%@] HTTP %ld (%lu bytes, %@, keys=[%@], body=%@)",
                    step.name, (long)status, (unsigned long)data.length, contentType, keysText, safeSnippet(data)];
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.finished) return;
            [self.logLines addObject:line];
            SGLog(@"friends-activity: %@", line);

            if (status == 200 && step.isListeningActivity && dict) {
                SGFriendsActivityUpdateLiveState(SGFriendsFeedJSONHasLiveFriend(dict));
            }

            if (status == 200 && items.count > 0) {
                if (step.isListeningActivity) {
                    enrichListeningActivityItems(items, self.capturedHeaders, self.logLines, ^{
                        SGFriendsActivityResult *ok = [SGFriendsActivityResult new];
                        ok.items = items;
                        ok.statusCode = status;
                        ok.strategy = step.name;
                        ok.diagnostics = [self.logLines componentsJoinedByString:@"\n"];
                        [self finishWithResult:ok];
                    });
                } else {
                    SGFriendsActivityResult *ok = [SGFriendsActivityResult new];
                    ok.items = items;
                    ok.statusCode = status;
                    ok.strategy = step.name;
                    ok.diagnostics = [self.logLines componentsJoinedByString:@"\n"];
                    [self finishWithResult:ok];
                }
                return;
            }

            if (status == 200 && items && !self.bestEmptyResult) {
                SGFriendsActivityResult *empty = [SGFriendsActivityResult new];
                empty.items = @[];
                empty.statusCode = status;
                empty.strategy = step.name;
                self.bestEmptyResult = empty;
            }

            [self runNext];
        });
    }] resume];
}

@end

static SGFriendsProbeStep *makeStep(NSString *name, NSString *url, NSString *method, NSString *headerMode, BOOL isLA) {
    SGFriendsProbeStep *s = [SGFriendsProbeStep new];
    s.name = name;
    s.urlString = url;
    s.method = method;
    s.headerMode = headerMode;
    s.isListeningActivity = isLA;
    return s;
}

void SGFriendsActivityFetch(void (^completion)(SGFriendsActivityResult *result)) {
    NSCAssert(NSThread.isMainThread, @"SGFriendsActivityFetch must be called on main");
    SGFriendsProbeRunner *runner = [SGFriendsProbeRunner new];
    runner.completion = completion;
    runner.logLines = [NSMutableArray array];
    runner.steps = @[
        makeStep(@"la-feed/full", kListeningActivityFeedURL, @"POST", @"full", YES),
        makeStep(@"la-feed/bearer+ct", kListeningActivityFeedURL, @"POST", @"bearer+client-token", YES),
        makeStep(@"la-feed/bearer", kListeningActivityFeedURL, @"POST", @"bearer-only", YES),
        makeStep(@"buddylist/bearer+ct", kBuddyListURL, @"GET", @"bearer+client-token", NO),
        makeStep(@"buddylist/bearer", kBuddyListURL, @"GET", @"bearer-only", NO),
    ];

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

void SGFriendsActivityCheckLivePlaying(void (^completion)(BOOL ok, BOOL anyPlaying)) {
    NSCAssert(NSThread.isMainThread, @"SGFriendsActivityCheckLivePlaying must be called on main");
    __block BOOL done = NO;
    void (^finish)(BOOL, BOOL) = ^(BOOL ok, BOOL anyPlaying) {
        if (done) return;
        done = YES;
        if (completion) completion(ok, anyPlaying);
    };

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        finish(NO, NO);
    });

    SGSpclientHeaders(^(NSDictionary<NSString *, NSString *> *headers) {
        if (done) return;
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:kListeningActivityFeedURL]];
        req.HTTPMethod = @"POST";
        req.timeoutInterval = 10;
        req.allHTTPHeaderFields = buildHeaders(headers, @"full", YES);
        req.HTTPBody = [@"{\"unused\":true,\"resultLimit\":100}" dataUsingEncoding:NSUTF8StringEncoding];
        [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)response : nil;
            BOOL ok = (!error && http.statusCode == 200 && data.length > 0 && data.length <= 2 * 1024 * 1024);
            BOOL anyPlaying = NO;
            if (ok) {
                // JSON is asked for, but a protobuf answer decodes as well.
                BOOL parsed = NO;
                anyPlaying = SGFriendsFeedPayloadHasLiveFriend(data, &parsed);
                ok = parsed;
            }
            SGLog(@"listening-activity: poll status=%ld bytes=%lu parsed=%d live=%d", (long)http.statusCode,
                  (unsigned long)data.length, ok ? 1 : 0, anyPlaying ? 1 : 0);
            dispatch_async(dispatch_get_main_queue(), ^{
                finish(ok, anyPlaying);
            });
        }] resume];
    });
}
