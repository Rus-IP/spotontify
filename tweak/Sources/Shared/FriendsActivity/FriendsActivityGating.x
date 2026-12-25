// Unlocks Spotify 9.2.2's native Listening Activity (Side Drawer carousel & friend details sheet)
// by overriding the server-denied Spotify.Feature.ListeningActivity ProductState gate and required
// remote-config flags, and drives Spotify's native Home avatar pulse ring from the live
// /listening-activity/v1/feed stream so it lights up for followed friends as well.
#import <os/lock.h>
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "FriendsActivityAPI.h"
#import "FriendsActivityGating.h"

NSString *const SGKeyListeningActivity = @"spotifyglass.listeningActivity";
NSString *const SGFriendsActivityLiveChangedNotification = @"SGFriendsActivityLiveChanged";
NSString *const SGKeyListeningActivityHomeRing = @"spotifyglass.listeningActivity.homeRing";

static NSString *const kLegacyListeningActivityKey = @"spotifyglass.friends.forceListeningActivityPS";

// Base64 protobuf for Spotify.Feature.ListeningActivity granting ALLOWED (field 2 = { field 1 = {} })
// to all 5 actions defined by ListeningActivityFeatureDefinition:
// access, view, publish, modify_view_setting, modify_publish_setting.
static NSString *const kAllowedListeningActivityFeaturePB =
    @"CgwKBmFjY2VzcxICCgAKCgoEdmlldxICCgAKDQoHcHVibGlzaBICCgAKGQoTbW9kaWZ5X3ZpZXdfc2V0dGluZxICCgAKHAoWbW9kaWZ5X3B1Ymxpc2hfc2V0dGluZxICCgA=";

static BOOL sg_listeningActivityEnabled;

// Main-thread state for the Home avatar pulse ring.
static BOOL sg_feedHasActiveFriend;
static CFAbsoluteTime sg_lastFeedUpdateTime;
static BOOL sg_pollInFlight;
static BOOL sg_applyingRingState;
static NSTimer *sg_pollTimer;
static NSHashTable<UIView *> *sg_pulseViews;
static Class sg_pulseViewClass;
static Class sg_pulseContainerClass;

static char kFeedBodyKey;
static char kNativeHiddenKey;

static const NSTimeInterval kFeedPollInterval = 45.0;
static const NSTimeInterval kFeedFreshWindow = 15.0;
static const NSUInteger kFeedBodyCap = 512 * 1024;

#pragma mark - Forced RemoteConfig Flags

static NSSet<NSString *> *listeningActivityForcedFlags(void) {
    static NSSet<NSString *> *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keys = [NSSet setWithArray:@[
            @"ios-listening-activity.listening_activity_enabled",
            @"ios-listening-activity.carousel_enabled",
            @"ios-listening-activity.show_play_context",
            @"ios-listening-activity.show_view_others_listening_activity_setting",
            @"ios-listening-activity.show_track_row_in_settings_sheet",
            @"ios-listening-activity.activity_sheet_preview_play_enabled",
            @"ios-listeningactivity-commonflags.visibility_indicator_enabled",
        ]];
    });
    return keys;
}

// Spotify's chat in the friend sheet and the drawer: the reply field and Go to chat, the reactions row (a reaction is
// sent as a chat message) and the invite by message. Spotify's chat does not work in this app, so they are kept off
// while Listening Activity is on, over any override (mark 16, 4 Dec 2026). Jam's row stays.
static NSSet<NSString *> *listeningActivityChatFlags(void) {
    static NSSet<NSString *> *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keys = [NSSet setWithArray:@[
            @"ios-listening-activity.enable_text_input_detail_sheet",
            @"ios-listening-activity.custom_reactions_enabled",
            @"ios-listening-activity.following_reactions_enabled",
            @"ios-listening-activity.side_drawer_messaging_invite_enabled",
            @"ios-campfire-properties-impl.listening_activity_prompt_enabled",
            @"ios-campfire-properties-impl.listening_activity_prompt_group_chats_enabled",
            @"ios-campfire-properties-impl.custom_reactions_enabled",
            @"ios-campfire-properties-impl.recent_reactions_enabled",
        ]];
    });
    return keys;
}

#pragma mark - ProductState Overrides

@interface SPTCoreProductState : NSObject
- (NSString *)stringForKey:(NSString *)key;
- (id)objectForKeyedSubscript:(id)key;
- (NSDictionary *)values;
- (NSDictionary *)originalValues;
- (void)setOriginalValues:(NSDictionary *)dict;
- (void)setOverrides:(NSDictionary *)dict;
@end

// Only the gate is forced: the feature itself and the account's access to it. Your two switches
// (share-listening-activity: others see yours; view-listening-activity: you see theirs) are the account's own and are
// left as Spotify has them. Forced to 1 they read On whatever the switch wrote, and Activity could not be turned off
// (mark 57, 5 Dec 2026).
static NSString *forcedPSValue(NSString *key) {
    if (![key isKindOfClass:NSString.class]) return nil;
    if ([key isEqualToString:@"Spotify.Feature.ListeningActivity"]) return kAllowedListeningActivityFeaturePB;
    if ([key isEqualToString:@"listening-activity"]) return @"1";
    return nil;
}

// Set on Spotify's thread, read on main.
static NSDictionary *sg_rawProductState;
static NSMutableDictionary<NSString *, NSString *> *sg_rawSeen;     // "path key" -> value last logged, per read path
static NSMutableDictionary<NSString *, NSString *> *sg_rawAnswer;   // key -> what Spotify answers, overrides applied
static os_unfair_lock sg_rawLock = OS_UNFAIR_LOCK_INIT;

// Asked on every product-state read, so built once.
static NSSet<NSString *> *watchedPSKeys(void) {
    static NSSet<NSString *> *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keys = [NSSet setWithArray:@[@"share-listening-activity", @"view-listening-activity", @"listening-activity",
                                     @"Spotify.Feature.ListeningActivity"]];
    });
    return keys;
}

// [diag:friends] What Spotify itself answers for the watched keys, once per change and per read path, so a log shows
// the account's real values and whether flipping Activity in Spotify's drawer moves them. Spotify's original values
// (setOriginalValues, originalValues) can differ from its local overrides right after a toggle: only the reads with
// Spotify's overrides applied (`answer`) say what Spotify itself goes by.
static void seeRawValue(NSString *key, id value, const char *path, BOOL answer) {
    if (![key isKindOfClass:NSString.class] || ![watchedPSKeys() containsObject:key]) return;
    NSString *text = value ? [value description] : @"(none)";
    if (text.length > 24) text = [[text substringToIndex:24] stringByAppendingString:@"…"];
    NSString *slot = [NSString stringWithFormat:@"%s %@", path, key];
    os_unfair_lock_lock(&sg_rawLock);
    if (!sg_rawSeen) sg_rawSeen = [NSMutableDictionary dictionary];
    if (!sg_rawAnswer) sg_rawAnswer = [NSMutableDictionary dictionary];
    NSString *was = sg_rawSeen[slot];
    BOOL changed = ![was isEqualToString:text];
    if (changed) sg_rawSeen[slot] = text;
    if (answer) sg_rawAnswer[key] = text;
    os_unfair_lock_unlock(&sg_rawLock);
    if (changed) SGLog(@"[diag:friends] ps %@=%@ (was %@) via %s, %@ thread", key, text, was ?: @"unseen", path,
                       NSThread.isMainThread ? @"main" : @"other");
}

static void seeRawDict(NSDictionary *dict, const char *path, BOOL answer) {
    if (![dict isKindOfClass:NSDictionary.class]) return;
    for (NSString *key in watchedPSKeys()) if (dict[key]) seeRawValue(key, dict[key], path, answer);
}

static void keepRawProductState(NSDictionary *dict) {
    NSDictionary *copy = [dict copy];
    os_unfair_lock_lock(&sg_rawLock);
    sg_rawProductState = copy;
    os_unfair_lock_unlock(&sg_rawLock);
}

NSInteger SGListeningActivityRawSwitch(NSString *key) {
    os_unfair_lock_lock(&sg_rawLock);
    id rawVal = sg_rawAnswer[key];
    if (!rawVal || ([rawVal isKindOfClass:NSString.class] && [rawVal isEqualToString:@"(none)"])) {
        rawVal = sg_rawProductState[key];
    }
    os_unfair_lock_unlock(&sg_rawLock);
    NSString *text = [rawVal isKindOfClass:NSString.class] ? rawVal
        : ([rawVal respondsToSelector:@selector(stringValue)] ? [rawVal stringValue] : nil);
    if (!text || [text isEqualToString:@"(none)"]) return -1;
    if ([text isEqualToString:@"1"] || [text caseInsensitiveCompare:@"true"] == NSOrderedSame) return 1;
    if ([text isEqualToString:@"0"] || [text caseInsensitiveCompare:@"false"] == NSOrderedSame) return 0;
    return -1;
}

NSString *SGListeningActivityProductStateDump(void) {
    os_unfair_lock_lock(&sg_rawLock);
    NSDictionary *raw = sg_rawProductState;
    NSDictionary *seen = [sg_rawAnswer copy];
    os_unfair_lock_unlock(&sg_rawLock);
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (raw) {
        NSMutableArray<NSString *> *keys = [NSMutableArray array];
        for (id key in raw.allKeys) if ([key isKindOfClass:NSString.class]) [keys addObject:key];
        for (NSString *key in [keys sortedArrayUsingSelector:@selector(compare:)]) {
            NSString *lower = [key lowercaseString];
            if (![lower containsString:@"listening"] && ![lower containsString:@"activity"] && ![lower containsString:@"social"]) continue;
            NSString *value = [raw[key] description];
            if (value.length > 40) value = [[value substringToIndex:40] stringByAppendingString:@"…"];
            [parts addObject:[NSString stringWithFormat:@"%@=%@", key, value]];
        }
    }
    for (NSString *key in [seen.allKeys sortedArrayUsingSelector:@selector(compare:)])
        [parts addObject:[NSString stringWithFormat:@"read %@=%@", key, seen[key]]];
    return parts.count ? [parts componentsJoinedByString:@", "] : nil;
}

static NSDictionary *applyPSOverridesToDict(NSDictionary *dict) {
    if (![dict isKindOfClass:NSDictionary.class]) return dict;
    NSMutableDictionary *out = [NSMutableDictionary dictionaryWithDictionary:dict];
    out[@"Spotify.Feature.ListeningActivity"] = kAllowedListeningActivityFeaturePB;
    out[@"listening-activity"] = @"1";
    return [out copy];
}

%group SGListeningActivityPS

%hook SPTCoreProductState

- (void)setOriginalValues:(NSDictionary *)dict {
    if ([dict isKindOfClass:NSDictionary.class]) keepRawProductState(dict);
    seeRawDict(dict, "setOriginalValues", NO);
    %orig(applyPSOverridesToDict(dict));
}

- (void)setOverrides:(NSDictionary *)dict {
    seeRawDict(dict, "setOverrides", NO);
    %orig(applyPSOverridesToDict(dict));
}

- (NSString *)stringForKey:(NSString *)key {
    NSString *forced = forcedPSValue(key);
    NSString *orig = %orig;
    seeRawValue(key, orig, "stringForKey", YES);
    return forced ?: orig;
}

- (id)objectForKeyedSubscript:(id)key {
    NSString *forced = [key isKindOfClass:NSString.class] ? forcedPSValue((NSString *)key) : nil;
    id orig = %orig;
    seeRawValue(key, orig, "subscript", YES);
    return forced ?: orig;
}

- (NSDictionary *)values {
    NSDictionary *orig = %orig;
    seeRawDict(orig, "values", YES);
    return applyPSOverridesToDict(orig);
}

- (NSDictionary *)originalValues {
    NSDictionary *orig = %orig;
    seeRawDict(orig, "originalValues", NO);
    return applyPSOverridesToDict(orig);
}

%end

%end

#pragma mark - Feed Response Decoder (Protobuf + JSON)

// Decodes spotify.listeningactivity.v1.GetFeedResponse wire format:
//   GetFeedResponse { repeated FeedEntityWrapper entities = 1; }
//   FeedEntityWrapper { oneof { UserFeedEntity user = 1; GroupFeedEntity group = 2; FollowFeedEntity follow = 3; } }
//   UserFeedEntity / FollowFeedEntity / GroupMember { string uri = 1; FeedActivity activity = 2; }
//   GroupFeedEntity { string name = 1; string conversation_uri = 2; repeated GroupMember members = 3; }
//   FeedActivity { string entity_uri = 1; string context_uri = 2; bool is_playing = 3; Timestamp timestamp = 4; }

static BOOL pbReadVarint(const uint8_t *buf, size_t len, size_t *pos, uint64_t *out) {
    uint64_t val = 0;
    unsigned shift = 0;
    while (*pos < len && shift < 64) {
        uint8_t b = buf[(*pos)++];
        val |= (uint64_t)(b & 0x7FU) << shift;
        if (!(b & 0x80U)) {
            if (out) *out = val;
            return YES;
        }
        shift += 7;
    }
    return NO;
}

static BOOL pbSkipField(const uint8_t *buf, size_t len, size_t *pos, uint32_t wireType) {
    uint64_t subLen = 0;
    switch (wireType) {
        case 0:
            return pbReadVarint(buf, len, pos, NULL);
        case 1:
            if (*pos + 8 > len) return NO;
            *pos += 8;
            return YES;
        case 2:
            if (!pbReadVarint(buf, len, pos, &subLen) || subLen > len - *pos) return NO;
            *pos += (size_t)subLen;
            return YES;
        case 5:
            if (*pos + 4 > len) return NO;
            *pos += 4;
            return YES;
        default:
            return NO;
    }
}

// google.protobuf.Timestamp { int64 seconds = 1; int32 nanos = 2; }, in ms.
static int64_t pbTimestampMs(const uint8_t *buf, size_t len) {
    size_t pos = 0;
    uint64_t seconds = 0, nanos = 0;
    while (pos < len) {
        uint64_t tag = 0;
        if (!pbReadVarint(buf, len, &pos, &tag)) return 0;
        uint32_t field = (uint32_t)(tag >> 3);
        uint32_t wire = (uint32_t)(tag & 7U);
        if (field == 1 && wire == 0) {
            if (!pbReadVarint(buf, len, &pos, &seconds)) return 0;
        } else if (field == 2 && wire == 0) {
            if (!pbReadVarint(buf, len, &pos, &nanos)) return 0;
        } else if (!pbSkipField(buf, len, &pos, wire)) {
            return 0;
        }
    }
    return seconds > 0 ? (int64_t)seconds * 1000LL + (int64_t)(nanos / 1000000ULL) : 0;
}

// FeedActivity: proto3 leaves is_playing out when false, so a missing one falls back to the timestamp.
static BOOL pbFeedActivityIsPlaying(const uint8_t *buf, size_t len) {
    size_t pos = 0;
    BOOL playing = NO;
    int64_t timestampMs = 0;
    while (pos < len) {
        uint64_t tag = 0;
        if (!pbReadVarint(buf, len, &pos, &tag)) break;
        uint32_t field = (uint32_t)(tag >> 3);
        uint32_t wire = (uint32_t)(tag & 7U);
        if (field == 3 && wire == 0) {
            uint64_t v = 0;
            if (!pbReadVarint(buf, len, &pos, &v)) break;
            if (v != 0) playing = YES;
        } else if (field == 4 && wire == 2) {
            uint64_t subLen = 0;
            if (!pbReadVarint(buf, len, &pos, &subLen) || subLen > len - pos) break;
            timestampMs = pbTimestampMs(buf + pos, (size_t)subLen);
            pos += (size_t)subLen;
        } else if (field == 4 && wire == 0) {
            uint64_t raw = 0;
            if (!pbReadVarint(buf, len, &pos, &raw)) break;
            timestampMs = (raw > 0 && raw < 100000000000ULL) ? (int64_t)raw * 1000LL : (int64_t)raw;
        } else if (!pbSkipField(buf, len, &pos, wire)) {
            break;
        }
    }
    return SGFriendsActivityIsLive(playing, playing, timestampMs);
}

static BOOL pbEntityWithActivityIsPlaying(const uint8_t *buf, size_t len) {
    size_t pos = 0;
    while (pos < len) {
        uint64_t tag = 0;
        if (!pbReadVarint(buf, len, &pos, &tag)) return NO;
        uint32_t field = (uint32_t)(tag >> 3);
        uint32_t wire = (uint32_t)(tag & 7U);
        if (field == 2 && wire == 2) {
            uint64_t subLen = 0;
            if (!pbReadVarint(buf, len, &pos, &subLen) || subLen > len - pos) return NO;
            if (pbFeedActivityIsPlaying(buf + pos, (size_t)subLen)) return YES;
            pos += (size_t)subLen;
        } else if (!pbSkipField(buf, len, &pos, wire)) {
            return NO;
        }
    }
    return NO;
}

static BOOL pbGroupEntityIsPlaying(const uint8_t *buf, size_t len) {
    size_t pos = 0;
    while (pos < len) {
        uint64_t tag = 0;
        if (!pbReadVarint(buf, len, &pos, &tag)) return NO;
        uint32_t field = (uint32_t)(tag >> 3);
        uint32_t wire = (uint32_t)(tag & 7U);
        if (field == 3 && wire == 2) {
            uint64_t subLen = 0;
            if (!pbReadVarint(buf, len, &pos, &subLen) || subLen > len - pos) return NO;
            if (pbEntityWithActivityIsPlaying(buf + pos, (size_t)subLen)) return YES;
            pos += (size_t)subLen;
        } else if (!pbSkipField(buf, len, &pos, wire)) {
            return NO;
        }
    }
    return NO;
}

static BOOL pbFeedWrapperIsPlaying(const uint8_t *buf, size_t len) {
    size_t pos = 0;
    while (pos < len) {
        uint64_t tag = 0;
        if (!pbReadVarint(buf, len, &pos, &tag)) return NO;
        uint32_t field = (uint32_t)(tag >> 3);
        uint32_t wire = (uint32_t)(tag & 7U);
        if ((field == 1 || field == 3) && wire == 2) {
            uint64_t subLen = 0;
            if (!pbReadVarint(buf, len, &pos, &subLen) || subLen > len - pos) return NO;
            if (pbEntityWithActivityIsPlaying(buf + pos, (size_t)subLen)) return YES;
            pos += (size_t)subLen;
        } else if (field == 2 && wire == 2) {
            uint64_t subLen = 0;
            if (!pbReadVarint(buf, len, &pos, &subLen) || subLen > len - pos) return NO;
            if (pbGroupEntityIsPlaying(buf + pos, (size_t)subLen)) return YES;
            pos += (size_t)subLen;
        } else if (!pbSkipField(buf, len, &pos, wire)) {
            return NO;
        }
    }
    return NO;
}

BOOL SGFriendsFeedPayloadHasLiveFriend(NSData *data, BOOL *parsed) {
    if (parsed) *parsed = NO;
    if (!data.length) return NO;
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    size_t len = data.length;

    // JSON when a request asked for application/json.
    if (bytes[0] == '{') {
        id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![obj isKindOfClass:NSDictionary.class]) return NO;
        if (parsed) *parsed = YES;
        return SGFriendsFeedJSONHasLiveFriend((NSDictionary *)obj);
    }

    // Protobuf GetFeedResponse: repeated FeedEntityWrapper entities = 1.
    size_t pos = 0;
    BOOL anyPlaying = NO;
    while (pos < len) {
        uint64_t tag = 0;
        if (!pbReadVarint(bytes, len, &pos, &tag)) return NO;
        uint32_t field = (uint32_t)(tag >> 3);
        uint32_t wire = (uint32_t)(tag & 7U);
        if (field == 1 && wire == 2) {
            uint64_t subLen = 0;
            if (!pbReadVarint(bytes, len, &pos, &subLen) || subLen > len - pos) return NO;
            if (!anyPlaying && pbFeedWrapperIsPlaying(bytes + pos, (size_t)subLen)) anyPlaying = YES;
            pos += (size_t)subLen;
        } else if (!pbSkipField(bytes, len, &pos, wire)) {
            return NO;
        }
    }
    if (parsed) *parsed = YES;
    return anyPlaying;
}

#pragma mark - Home Avatar Pulse Ring Controller

@interface NSObject (SGListeningActivityPulse)
- (void)updatePulseAnimation;
@end

static BOOL isListeningActivityFeedURL(NSURL *url) {
    NSString *path = url.path;
    return path.length > 0 && [path containsString:@"listening-activity/v1/feed"];
}

static BOOL homeRingPrefEnabled(void) {
    return sg_listeningActivityEnabled && SGFlag(SGKeyListeningActivityHomeRing, YES);
}

static BOOL hasWindowedPulseView(void) {
    if (!sg_pulseViews) return NO;
    for (UIView *v in sg_pulseViews.allObjects) {
        if (v.window) return YES;
    }
    return NO;
}

static void applyRingStateToPulseView(UIView *pulseView, BOOL forceRestartAnim) {
    if (!pulseView) return;
    UIView *container = pulseView.superview;
    BOOL nativeHidden = YES;
    if (container && sg_pulseContainerClass && [container isKindOfClass:sg_pulseContainerClass]) {
        NSNumber *stored = objc_getAssociatedObject(container, &kNativeHiddenKey);
        if (!stored) {
            nativeHidden = container.hidden;
            objc_setAssociatedObject(container, &kNativeHiddenKey, @(nativeHidden), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        } else {
            nativeHidden = stored.boolValue;
        }
    }

    // With the Home ring switch on, the ring follows the live feed alone: Spotify's own state also lights it
    // for friends who listened recently but are not playing now (issue #5). Switch off: Spotify's state.
    BOOL effectiveActive = homeRingPrefEnabled() ? sg_feedHasActiveFriend : !nativeHidden;

    if (container && sg_pulseContainerClass && [container isKindOfClass:sg_pulseContainerClass]) {
        BOOL desiredHidden = !effectiveActive;
        if (container.hidden != desiredHidden) {
            sg_applyingRingState = YES;
            container.hidden = desiredHidden;
            sg_applyingRingState = NO;
        }
    }

    Ivar iv = class_getInstanceVariable([pulseView class], "isPulsing");
    if (!iv) return;
    ptrdiff_t off = ivar_getOffset(iv);
    uint8_t *slot = ((uint8_t *)(__bridge void *)pulseView) + off;
    BOOL curPulsing = (*slot != 0);
    BOOL changed = (curPulsing != effectiveActive);
    *slot = effectiveActive ? 1 : 0;

    SEL updateSel = @selector(updatePulseAnimation);
    if ((changed || (forceRestartAnim && effectiveActive))
        && [pulseView respondsToSelector:updateSel]) {
        ((void (*)(id, SEL))objc_msgSend)(pulseView, updateSel);
    }
}

static void applyRingStateToAllViews(BOOL forceRestartAnim) {
    if (!sg_pulseViews) return;
    for (UIView *v in sg_pulseViews.allObjects) {
        applyRingStateToPulseView(v, forceRestartAnim);
    }
}

static void pollFeedIfNeeded(BOOL force) {
    if (!homeRingPrefEnabled()) return;
    if (sg_pollInFlight) return;
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    if (!hasWindowedPulseView()) return;

    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (!force && sg_lastFeedUpdateTime > 0 && (now - sg_lastFeedUpdateTime) < kFeedFreshWindow) return;

    sg_pollInFlight = YES;
    SGFriendsActivityCheckLivePlaying(^(BOOL ok, BOOL anyPlaying) {
        sg_pollInFlight = NO;
        if (ok) SGFriendsActivityUpdateLiveState(anyPlaying);
    });
}

static void updatePollingTimer(void) {
    BOOL shouldPoll = homeRingPrefEnabled()
        && UIApplication.sharedApplication.applicationState == UIApplicationStateActive
        && hasWindowedPulseView();
    if (shouldPoll) {
        if (!sg_pollTimer) {
            // repeats: Spotify's friend listening feed has no push/notification when friends start or stop playing; ends when the pulse view leaves its window, the app leaves active state, or the preference is turned off.
            sg_pollTimer = [NSTimer scheduledTimerWithTimeInterval:kFeedPollInterval
                                                           repeats:YES
                                                             block:^(NSTimer *timer) {
                pollFeedIfNeeded(NO);
            }];
            sg_pollTimer.tolerance = kFeedPollInterval * 0.1;
        }
        pollFeedIfNeeded(NO);
    } else if (sg_pollTimer) {
        [sg_pollTimer invalidate];
        sg_pollTimer = nil;
    }
}

void SGFriendsActivityUpdateLiveState(BOOL anyPlaying) {
    void (^apply)(void) = ^{
        sg_lastFeedUpdateTime = CFAbsoluteTimeGetCurrent();
        BOOL changed = (sg_feedHasActiveFriend != anyPlaying);
        sg_feedHasActiveFriend = anyPlaying;
        if (changed) {
            SGLog(@"listening-activity: live feed active=%d", anyPlaying ? 1 : 0);
            [NSNotificationCenter.defaultCenter postNotificationName:SGFriendsActivityLiveChangedNotification object:nil];
        }
        applyRingStateToAllViews(NO);
    };
    if (NSThread.isMainThread) apply();
    else dispatch_async(dispatch_get_main_queue(), apply);
}

void SGFriendsActivityNotifyRingSettingChanged(void) {
    void (^apply)(void) = ^{
        applyRingStateToAllViews(YES);
        updatePollingTimer();
    };
    if (NSThread.isMainThread) apply();
    else dispatch_async(dispatch_get_main_queue(), apply);
}

#pragma mark - Passive Feed Observer (HttpClientURLSession)

%group SGListeningActivityFeedObserver

%hook _TtC26Connectivity_HttpClientKit20HttpClientURLSession

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    NSURL *url = response.URL ?: dataTask.currentRequest.URL ?: dataTask.originalRequest.URL;
    NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class] ? (NSHTTPURLResponse *)response : nil;
    if (http && http.statusCode == 200 && isListeningActivityFeedURL(url)) {
        objc_setAssociatedObject(dataTask, &kFeedBodyKey, [NSMutableData data], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else {
        objc_setAssociatedObject(dataTask, &kFeedBodyKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    %orig;
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveData:(NSData *)data {
    NSMutableData *buf = objc_getAssociatedObject(dataTask, &kFeedBodyKey);
    if (buf && data.length && buf.length < kFeedBodyCap) {
        NSUInteger take = MIN(data.length, kFeedBodyCap - buf.length);
        [buf appendBytes:data.bytes length:take];
    }
    %orig;
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
didCompleteWithError:(NSError *)error {
    NSMutableData *buf = objc_getAssociatedObject(task, &kFeedBodyKey);
    if (buf) {
        objc_setAssociatedObject(task, &kFeedBodyKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!error && buf.length > 0) {
            BOOL parsed = NO;
            BOOL anyPlaying = SGFriendsFeedPayloadHasLiveFriend(buf, &parsed);
            SGLog(@"listening-activity: Spotify feed bytes=%lu parsed=%d live=%d", (unsigned long)buf.length,
                  parsed ? 1 : 0, anyPlaying ? 1 : 0);
            if (parsed) SGFriendsActivityUpdateLiveState(anyPlaying);
        }
    }
    %orig;
}

%end

%end

#pragma mark - Native Pulse View Hooks

%group SGListeningActivityPulse

%hook _TtC26ListeningActivity_PulseKit26ListeningActivityPulseView

- (void)didMoveToWindow {
    %orig;
    UIView *view = (UIView *)self;
    if (!sg_pulseViews) sg_pulseViews = [NSHashTable weakObjectsHashTable];
    [sg_pulseViews addObject:view];
    applyRingStateToPulseView(view, view.window != nil);
    updatePollingTimer();
}

- (void)layoutSubviews {
    %orig;
    UIView *view = (UIView *)self;
    if (!sg_pulseViews) sg_pulseViews = [NSHashTable weakObjectsHashTable];
    [sg_pulseViews addObject:view];
    applyRingStateToPulseView(view, NO);
}

%end

%hook _TtC29ListeningActivity_ElementsKitP33_6F4D895FC9141980FBBBDF708E84F56F18PulseContainerView

- (void)setHidden:(BOOL)hidden {
    if (sg_applyingRingState) {
        %orig(hidden);
        return;
    }
    UIView *container = (UIView *)self;
    objc_setAssociatedObject(container, &kNativeHiddenKey, @(hidden), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    BOOL ringOwned = homeRingPrefEnabled();
    BOOL feedActive = ringOwned && sg_feedHasActiveFriend;
    BOOL effectiveHidden = ringOwned ? !feedActive : hidden;
    %orig(effectiveHidden);
    if (ringOwned) {
        // ActiveUsersPulseElementUI clears pulseView.isPulsing immediately after hiding the container;
        // restore our feed-driven pulse state on the next main-queue turn.
        __weak UIView *weakContainer = container;
        dispatch_async(dispatch_get_main_queue(), ^{
            UIView *strongContainer = weakContainer;
            if (!strongContainer) return;
            for (UIView *sub in strongContainer.subviews) {
                if (sg_pulseViewClass && [sub isKindOfClass:sg_pulseViewClass]) {
                    if (!sg_pulseViews) sg_pulseViews = [NSHashTable weakObjectsHashTable];
                    [sg_pulseViews addObject:sub];
                    applyRingStateToPulseView(sub, YES);
                }
            }
        });
    }
}

%end

%end

static Class checkedFeedDelegate(NSString *name) {
    Class cls = NSClassFromString(name);
    SEL callbacks[] = {
        @selector(URLSession:dataTask:didReceiveResponse:completionHandler:),
        @selector(URLSession:dataTask:didReceiveData:),
        @selector(URLSession:task:didCompleteWithError:)
    };
    for (NSUInteger i = 0; i < sizeof(callbacks) / sizeof(callbacks[0]); i++) {
        if (!cls || !class_getInstanceMethod(cls, callbacks[i])) return Nil;
    }
    return cls;
}

%ctor {
    SGMigrateKey(kLegacyListeningActivityKey, SGKeyListeningActivity);
    sg_listeningActivityEnabled = SGFlag(SGKeyListeningActivity, NO);

    NSSet<NSString *> *forcedFlags = listeningActivityForcedFlags();
    SGRegisterFlagForcer(NO,
        ^id(NSString *key) {
            return (sg_listeningActivityEnabled && [forcedFlags containsObject:key]) ? @YES : nil;
        },
        ^id(NSString *key) {
            return (SGFlag(SGKeyListeningActivity, NO) && [forcedFlags containsObject:key]) ? @YES : nil;
        });
    NSSet<NSString *> *chatFlags = listeningActivityChatFlags();
    SGRegisterFlagForcer(YES,
        ^id(NSString *key) {
            return (sg_listeningActivityEnabled && [chatFlags containsObject:key]) ? @NO : nil;
        },
        ^id(NSString *key) {
            return (SGFlag(SGKeyListeningActivity, NO) && [chatFlags containsObject:key]) ? @NO : nil;
        });

    if (!sg_listeningActivityEnabled) return;

    if (NSClassFromString(@"SPTCoreProductState")) {
        %init(SGListeningActivityPS);
    }

    Class hc = checkedFeedDelegate(@"_TtC26Connectivity_HttpClientKit20HttpClientURLSession");
    if (hc) {
        %init(SGListeningActivityFeedObserver, _TtC26Connectivity_HttpClientKit20HttpClientURLSession = hc);
    }

    sg_pulseViewClass = NSClassFromString(@"_TtC26ListeningActivity_PulseKit26ListeningActivityPulseView");
    sg_pulseContainerClass = NSClassFromString(@"_TtC29ListeningActivity_ElementsKitP33_6F4D895FC9141980FBBBDF708E84F56F18PulseContainerView");
    if (sg_pulseViewClass && sg_pulseContainerClass) {
        %init(SGListeningActivityPulse);
    }

    // Observe app foreground/background off-main with queue:nil to avoid launch deadlocks.
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidBecomeActiveNotification
                                                    object:nil
                                                     queue:nil
                                                usingBlock:^(NSNotification *n) {
        dispatch_async(dispatch_get_main_queue(), ^{
            updatePollingTimer();
            pollFeedIfNeeded(YES);
        });
    }];
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification
                                                    object:nil
                                                     queue:nil
                                                usingBlock:^(NSNotification *n) {
        dispatch_async(dispatch_get_main_queue(), ^{
            updatePollingTimer();
        });
    }];

    SGLog(@"listening-activity: enabled (homeRing=%d)", SGFlag(SGKeyListeningActivityHomeRing, YES) ? 1 : 0);
}
