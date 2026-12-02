// Runtime diagnostics & experimental ProductState overrides for Spotify 9.2.2's built-in
// Listening Activity (GatingService / Spotify.Feature.ListeningActivity) and Campfire (Messages).
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import "Core/SGCore.h"
#import "Shared/Flags/Flags.h"
#import "FriendsActivityGating.h"

NSString *const SGKeyForceCampfireProductState = @"spotifyglass.friends.force_ps_campfire";
NSString *const SGKeyForceListeningActivityProductState = @"spotifyglass.friends.force_ps_listening_activity";

@interface SPTCoreProductState : NSObject
- (NSString *)stringForKey:(NSString *)key;
- (id)objectForKeyedSubscript:(id)key;
- (NSDictionary *)values;
- (NSDictionary *)originalValues;
@end

static BOOL sg_forceCampfirePS;
static BOOL sg_forceListeningPS;

static os_unfair_lock sg_psLock = OS_UNFAIR_LOCK_INIT;
static __weak SPTCoreProductState *sg_productState;
static NSMutableDictionary<NSString *, NSString *> *sg_rawPS;       // relevant raw keys seen from Spotify
static NSMutableDictionary<NSString *, NSString *> *sg_psLookups;   // key -> "orig -> ret"
static NSInteger sg_campfireAvailState = -1;                         // -1 unknown, 0 NO, 1 YES

// Bounded HTTP trace for Campfire / Listening Activity / Presence / Jam + any Spotify >=400 errors.
static const NSUInteger kMaxNetEvents = 100;
static NSMutableArray<NSString *> *sg_netEvents;
static char kNetBufKey, kNetTotalKey, kNetStatusKey, kNetTrackedKey, kNetErrBufKey;
static BOOL sg_hookDL, sg_hookHC, sg_hookCore;
static BOOL sg_hookHomeHeader, sg_hookFace, sg_hookPulse, sg_hookStack;
static NSMutableDictionary<NSString *, NSString *> *sg_ringSnapshots;
static char kRingSnapTimeKey;

static BOOL isSpotifyAPIHost(NSURL *url) {
    NSString *host = url.host.lowercaseString ?: @"";
    return [host containsString:@"spotify.com"] || [host containsString:@"spclient"];
}

static BOOL isNoisyPath(NSString *lowPath) {
    return [lowPath containsString:@"/ads/"]
        || [lowPath containsString:@"/ad-logic/"]
        || [lowPath containsString:@"/gabo-receiver-service/"]
        || [lowPath containsString:@"/image/"]
        || [lowPath containsString:@".jpg"]
        || [lowPath containsString:@".png"]
        || [lowPath containsString:@".webp"];
}

static BOOL isTrackedSocialURL(NSURL *url) {
    if (!url) return NO;
    NSString *full = [[NSString stringWithFormat:@"%@%@", url.host ?: @"", url.path ?: @""] lowercaseString];
    if (!full.length) return NO;
    if ([full containsString:@"campfire"]
        || [full containsString:@"listening-activity"]
        || [full containsString:@"listening_activity"]
        || [full containsString:@"listeningactivity"]
        || [full containsString:@"presence-view"]
        || [full containsString:@"buddylist"]
        || [full containsString:@"trusted-user"]
        || [full containsString:@"trusted_user"]
        || [full containsString:@"hidden-user"]
        || [full containsString:@"can-message"]
        || [full containsString:@"lookup-trusted"]
        || [full containsString:@"list-hidden"]
        || [full containsString:@"hierarch"]
        || [full containsString:@"social-chat"]
        || [full containsString:@"social-connect"]
        || [full containsString:@"social-graph"]
        || [full containsString:@"socialgraph"]
        || [full containsString:@"super-connect"]
        || [full containsString:@"chat-invite"]
        || [full containsString:@"chat_invite"]
        || [full containsString:@"messaging"]
        || [full containsString:@"age-assurance"]
        || [full containsString:@"usersetting"]
        || [full containsString:@"/jam"]
        || [full containsString:@"/chat"]
        || [full containsString:@"/messages"]
        || [full containsString:@"/invite"]
        || [full containsString:@"/friend"]) {
        return YES;
    }
    return NO;
}

static NSString *safeNetSnippet(NSData *data) {
    if (!data.length) return @"";
    NSUInteger cap = MIN(data.length, (NSUInteger)160);
    NSString *text = [[NSString alloc] initWithBytes:data.bytes length:cap encoding:NSUTF8StringEncoding];
    if (!text) return [NSString stringWithFormat:@"(%lu bin bytes)", (unsigned long)data.length];
    text = [text stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    text = [text stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
    if ([text.lowercaseString containsString:@"bearer "]) return @"(redacted)";
    return text;
}

static void recordNetEvent(NSString *line) {
    if (!line.length) return;
    os_unfair_lock_lock(&sg_psLock);
    if (!sg_netEvents) sg_netEvents = [NSMutableArray array];
    if (sg_netEvents.count >= kMaxNetEvents) [sg_netEvents removeObjectAtIndex:0];
    [sg_netEvents addObject:line];
    os_unfair_lock_unlock(&sg_psLock);
    SGLog(@"friends-net: %@", line);
}

static void traceResponse(NSURLSessionTask *task, NSURLResponse *response) {
    NSURL *url = task.currentRequest.URL ?: task.originalRequest.URL ?: response.URL;
    NSInteger code = [response isKindOfClass:NSHTTPURLResponse.class]
        ? ((NSHTTPURLResponse *)response).statusCode : -1;
    BOOL social = isTrackedSocialURL(url);
    BOOL apiErr = (code >= 400) && isSpotifyAPIHost(url) && !isNoisyPath(url.path.lowercaseString ?: @"");
    if (!social && !apiErr) return;
    objc_setAssociatedObject(task, &kNetTrackedKey, social ? @1 : @2, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(task, &kNetStatusKey, @(code), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

static void traceData(NSURLSessionTask *task, NSData *data) {
    if (!data.length || !objc_getAssociatedObject(task, &kNetTrackedKey)) return;
    NSUInteger total = [objc_getAssociatedObject(task, &kNetTotalKey) unsignedIntegerValue] + data.length;
    objc_setAssociatedObject(task, &kNetTotalKey, @(total), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    NSMutableData *buf = objc_getAssociatedObject(task, &kNetBufKey);
    if (!buf) {
        buf = [NSMutableData data];
        objc_setAssociatedObject(task, &kNetBufKey, buf, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (buf.length < 512) {
        NSUInteger take = MIN(data.length, (NSUInteger)(512 - buf.length));
        [buf appendBytes:data.bytes length:take];
    }
}

static void traceComplete(NSString *tag, NSURLSessionTask *task, NSError *error) {
    NSURL *url = task.currentRequest.URL ?: task.originalRequest.URL;
    NSNumber *codeObj = objc_getAssociatedObject(task, &kNetStatusKey);
    NSInteger code = codeObj ? codeObj.integerValue : ([task.response isKindOfClass:NSHTTPURLResponse.class]
                                                       ? ((NSHTTPURLResponse *)task.response).statusCode : 0);
    BOOL social = isTrackedSocialURL(url);
    BOOL apiErr = (code >= 400 || error != nil) && isSpotifyAPIHost(url) && !isNoisyPath(url.path.lowercaseString ?: @"");
    BOOL tracked = objc_getAssociatedObject(task, &kNetTrackedKey) != nil || social || apiErr;
    if (!tracked) return;
    NSString *method = task.currentRequest.HTTPMethod ?: task.originalRequest.HTTPMethod ?: @"?";
    NSUInteger totalBytes = [objc_getAssociatedObject(task, &kNetTotalKey) unsignedIntegerValue];
    NSMutableData *buf = objc_getAssociatedObject(task, &kNetBufKey);
    NSString *hostPath = [NSString stringWithFormat:@"%@%@", url.host ?: @"", url.path ?: @""];
    if (url.query.length && url.query.length <= 60) {
        hostPath = [hostPath stringByAppendingFormat:@"?%@", url.query];
    }
    NSMutableString *entry = [NSMutableString stringWithFormat:@"[%@%@] %@ %@ -> HTTP %ld (%luB)",
                              tag, social ? @"" : @"!", method, hostPath, (long)code, (unsigned long)totalBytes];
    if (error) {
        [entry appendFormat:@" ERR=%@:%ld (%@)", error.domain, (long)error.code, error.localizedDescription ?: @""];
    }
    if ((code >= 400 || code == 0 || error != nil) && buf.length) {
        [entry appendFormat:@" body=%@", safeNetSnippet(buf)];
    }
    objc_setAssociatedObject(task, &kNetBufKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(task, &kNetTotalKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(task, &kNetStatusKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(task, &kNetTrackedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(task, &kNetErrBufKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    recordNetEvent(entry);
}

static BOOL isTrackedPSKey(NSString *key) {
    if (![key isKindOfClass:NSString.class] || !key.length) return NO;
    if ([key hasPrefix:@"Spotify.Feature."]) return YES;
    if ([key isEqualToString:@"type"] || [key isEqualToString:@"catalogue"] || [key isEqualToString:@"product"]
        || [key isEqualToString:@"country"] || [key isEqualToString:@"market"]
        || [key isEqualToString:@"age"] || [key hasPrefix:@"age-"]) return YES;
    NSString *low = key.lowercaseString;
    return [low containsString:@"listen"]
        || [low containsString:@"campfire"]
        || [low containsString:@"chat"]
        || [low containsString:@"friend"]
        || [low containsString:@"social"]
        || [low containsString:@"drawer"]
        || [low containsString:@"gating"]
        || [low containsString:@"entitlement"];
}

// Base64 protobuf for Spotify.Feature.ListeningActivity granting ALLOWED (field 2 = { field 1 = {} })
// to all 5 actions defined by ListeningActivityFeatureDefinition:
// access, view, publish, modify_view_setting, modify_publish_setting.
static NSString *const kAllowedListeningActivityFeaturePB =
    @"CgwKBmFjY2VzcxICCgAKCgoEdmlldxICCgAKDQoHcHVibGlzaBICCgAKGQoTbW9kaWZ5X3ZpZXdfc2V0dGluZxICCgAKHAoWbW9kaWZ5X3B1Ymxpc2hfc2V0dGluZxICCgA=";

static NSString *forcedPSValue(NSString *key) {
    if (![key isKindOfClass:NSString.class]) return nil;
    if (sg_forceCampfirePS && [key isEqualToString:@"campfire"]) return @"ENABLED";
    if (sg_forceListeningPS) {
        if ([key isEqualToString:@"Spotify.Feature.ListeningActivity"]) return kAllowedListeningActivityFeaturePB;
        if ([key isEqualToString:@"listening-activity"]) return @"1";
        if ([key isEqualToString:@"view-listening-activity"]) return @"1";
        if ([key isEqualToString:@"share-listening-activity"]) return @"1";
    }
    return nil;
}

static NSArray<NSString *> *activeForcedPSKeys(void) {
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    if (sg_forceCampfirePS) [keys addObject:@"campfire"];
    if (sg_forceListeningPS) {
        [keys addObject:@"Spotify.Feature.ListeningActivity"];
        [keys addObject:@"listening-activity"];
        [keys addObject:@"view-listening-activity"];
        [keys addObject:@"share-listening-activity"];
    }
    return keys;
}

static NSString *describePSValue(id val) {
    if (!val || val == NSNull.null) return @"<nil>";
    NSString *s = [val description];
    if (s.length > 180) s = [[s substringToIndex:180] stringByAppendingString:@"..."];
    return s;
}

static void recordRawDict(NSDictionary *dict) {
    if (![dict isKindOfClass:NSDictionary.class] || !dict.count) return;
    os_unfair_lock_lock(&sg_psLock);
    if (!sg_rawPS) sg_rawPS = [NSMutableDictionary dictionary];
    [dict enumerateKeysAndObjectsUsingBlock:^(id k, id v, BOOL *stop) {
        if ([k isKindOfClass:NSString.class] && isTrackedPSKey(k)) {
            sg_rawPS[(NSString *)k] = describePSValue(v);
        }
    }];
    os_unfair_lock_unlock(&sg_psLock);
}

static void recordPSLookup(NSString *key, id origVal, id retVal, BOOL forced) {
    if (!isTrackedPSKey(key)) return;
    NSString *entry = [NSString stringWithFormat:@"orig=%@ -> ret=%@%@",
                       describePSValue(origVal), describePSValue(retVal), forced ? @" (forced)" : @""];
    BOOL changed = NO;
    os_unfair_lock_lock(&sg_psLock);
    if (!sg_psLookups) sg_psLookups = [NSMutableDictionary dictionary];
    if (![sg_psLookups[key] isEqualToString:entry]) {
        sg_psLookups[[key copy]] = entry;
        changed = YES;
    }
    os_unfair_lock_unlock(&sg_psLock);
    if (changed) SGLog(@"friends-gating: PS[%@] %@", key, entry);
}

static NSDictionary *applyPSOverridesToDict(NSDictionary *dict) {
    if (!sg_forceCampfirePS && !sg_forceListeningPS) return dict;
    if (![dict isKindOfClass:NSDictionary.class]) return dict;
    NSMutableDictionary *out = [NSMutableDictionary dictionaryWithDictionary:dict];
    for (NSString *key in activeForcedPSKeys()) {
        NSString *val = forcedPSValue(key);
        if (val) out[key] = val;
    }
    return [out copy];
}

%group SGFriendsProductState

%hook SPTCoreProductState

- (id)initWithCoreProductState:(void *)state {
    id made = %orig;
    if (made) {
        os_unfair_lock_lock(&sg_psLock);
        sg_productState = made;
        os_unfair_lock_unlock(&sg_psLock);
    }
    return made;
}

- (void)setOriginalValues:(NSDictionary *)dict {
    recordRawDict(dict);
    %orig(applyPSOverridesToDict(dict));
}

- (void)setOverrides:(NSDictionary *)dict {
    recordRawDict(dict);
    %orig(applyPSOverridesToDict(dict));
}

- (NSString *)stringForKey:(NSString *)key {
    NSString *orig = %orig;
    NSString *forced = forcedPSValue(key);
    NSString *ret = forced ?: orig;
    if (isTrackedPSKey(key)) recordPSLookup(key, orig, ret, forced != nil);
    return ret;
}

- (id)objectForKeyedSubscript:(id)key {
    id orig = %orig;
    NSString *forced = [key isKindOfClass:NSString.class] ? forcedPSValue((NSString *)key) : nil;
    id ret = forced ?: orig;
    if ([key isKindOfClass:NSString.class] && isTrackedPSKey((NSString *)key)) {
        recordPSLookup((NSString *)key, orig, ret, forced != nil);
    }
    return ret;
}

- (NSDictionary *)values {
    NSDictionary *vals = %orig;
    recordRawDict(vals);
    return applyPSOverridesToDict(vals);
}

- (NSDictionary *)originalValues {
    NSDictionary *vals = %orig;
    recordRawDict(vals);
    return applyPSOverridesToDict(vals);
}

%end

%end

%group SGFriendsCampfireAvailability

%hook _TtC21Campfire_SettingsImpl31CampfireFeatureAvailabilityImpl

- (BOOL)isFeatureEnabled {
    BOOL res = %orig;
    BOOL changed = NO;
    os_unfair_lock_lock(&sg_psLock);
    NSInteger next = res ? 1 : 0;
    if (sg_campfireAvailState != next) {
        sg_campfireAvailState = next;
        changed = YES;
    }
    os_unfair_lock_unlock(&sg_psLock);
    if (changed) SGLog(@"friends-gating: CampfireFeatureAvailabilityImpl.isFeatureEnabled -> %@", res ? @"YES" : @"NO");
    return res;
}

%end

%end

%group SGFriendsNetDataLoader
%hook SPTDataLoaderService
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task
didReceiveResponse:(NSURLResponse *)response completionHandler:(void (^)(NSURLSessionResponseDisposition))handler {
    traceResponse(task, response);
    %orig;
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    traceData(task, data);
    %orig;
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    traceComplete(@"DL", task, error);
    %orig;
}
%end
%end

%group SGFriendsNetHttpClient
%hook _TtC26Connectivity_HttpClientKit20HttpClientURLSession
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task
didReceiveResponse:(NSURLResponse *)response completionHandler:(void (^)(NSURLSessionResponseDisposition))handler {
    traceResponse(task, response);
    %orig;
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    traceData(task, data);
    %orig;
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    traceComplete(@"HC", task, error);
    %orig;
}
%end
%end

%group SGFriendsNetCore
%hook SPTCoreURLSessionDataDelegate
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task
didReceiveResponse:(NSURLResponse *)response completionHandler:(void (^)(NSURLSessionResponseDisposition))handler {
    traceResponse(task, response);
    %orig;
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    traceData(task, data);
    %orig;
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    traceComplete(@"Core", task, error);
    %orig;
}
%end
%end

static NSString *readBoolIvarSafe(id obj, const char *name) {
    if (!obj || !name) return @"?";
    Class cls = object_getClass(obj);
    Ivar iv = class_getInstanceVariable(cls, name);
    if (!iv) return @"?";
    ptrdiff_t off = ivar_getOffset(iv);
    size_t sz = class_getInstanceSize(cls);
    if (off <= 0 || (size_t)off >= sz) return @"?";
    uint8_t val = *((const uint8_t *)(__bridge const void *)obj + off);
    return val ? @"1" : @"0";
}

static NSString *shortClassName(id obj) {
    if (!obj) return @"nil";
    NSString *full = NSStringFromClass([obj class]);
    // Trim Swift mangled prefix if long, keeping module/type readable.
    return full ?: @"?";
}

static void dumpViewSubtree(UIView *view, NSInteger depth, NSInteger maxDepth, NSMutableArray<NSString *> *lines) {
    if (!view || depth > maxDepth) return;
    NSMutableString *indent = [NSMutableString stringWithString:@"  "];
    for (NSInteger i = 0; i < depth; i++) [indent appendString:@"  "];
    NSString *cls = shortClassName(view);
    NSMutableString *line = [NSMutableString stringWithFormat:@"%@%@ f=%@ a=%.2f h=%d clip=%d",
                             indent, cls, NSStringFromCGRect(view.frame),
                             view.alpha, view.hidden ? 1 : 0, view.clipsToBounds ? 1 : 0];
    if (view.accessibilityIdentifier.length) {
        [line appendFormat:@" id=%@", view.accessibilityIdentifier];
    }
    if ([cls containsString:@"ListeningActivityPulseView"]) {
        [line appendFormat:@" pulsing=%@ staticRing=%@ fallback=%@ reduceMotion=%@",
         readBoolIvarSafe(view, "isPulsing"),
         readBoolIvarSafe(view, "forcesStaticRing"),
         readBoolIvarSafe(view, "usesStaticRingFallback"),
         readBoolIvarSafe(view, "isReduceMotionEnabled")];
    }
    [lines addObject:line];
    if ([cls containsString:@"ListeningActivityPulseView"] || [cls containsString:@"PulseContainerView"]) {
        for (CALayer *layer in view.layer.sublayers) {
            NSArray<NSString *> *anims = [layer animationKeys];
            [lines addObject:[NSString stringWithFormat:@"%@  [layer %@ b=%@ op=%.2f h=%d anims=%@]",
                              indent, NSStringFromClass(layer.class), NSStringFromCGRect(layer.bounds),
                              layer.opacity, layer.hidden ? 1 : 0,
                              anims.count ? [anims componentsJoinedByString:@","] : @"none"]];
        }
    }
    for (UIView *sub in view.subviews) {
        dumpViewSubtree(sub, depth + 1, maxDepth, lines);
    }
}

static void captureRingSnapshot(NSString *tag, UIView *view) {
    if (!view || !view.window) return;
    CFTimeInterval now = CACurrentMediaTime();
    NSNumber *last = objc_getAssociatedObject(view, &kRingSnapTimeKey);
    if (last && (now - last.doubleValue) < 1.5) return;
    objc_setAssociatedObject(view, &kRingSnapTimeKey, @(now), OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    NSMutableArray<NSString *> *sublines = [NSMutableArray array];
    NSString *sup = view.superview ? [NSString stringWithFormat:@"%@ f=%@ clip=%d",
                                      shortClassName(view.superview), NSStringFromCGRect(view.superview.frame),
                                      view.superview.clipsToBounds ? 1 : 0] : @"nil";
    [sublines addObject:[NSString stringWithFormat:@"  [%@ %p] super=%@", tag, view, sup]];
    dumpViewSubtree(view, 1, 5, sublines);
    NSString *key = [NSString stringWithFormat:@"%@:%p", tag, view];
    NSString *body = [sublines componentsJoinedByString:@"\n"];
    os_unfair_lock_lock(&sg_psLock);
    if (!sg_ringSnapshots) sg_ringSnapshots = [NSMutableDictionary dictionary];
    if (sg_ringSnapshots.count >= 12 && !sg_ringSnapshots[key]) {
        NSString *first = sg_ringSnapshots.allKeys.firstObject;
        if (first) [sg_ringSnapshots removeObjectForKey:first];
    }
    sg_ringSnapshots[key] = body;
    os_unfair_lock_unlock(&sg_psLock);
}

%group SGFriendsNetTaskOut
%hook NSURLSessionTask
- (void)resume {
    NSURL *url = self.currentRequest.URL ?: self.originalRequest.URL;
    if (isTrackedSocialURL(url)) {
        NSString *method = self.currentRequest.HTTPMethod ?: self.originalRequest.HTTPMethod ?: @"?";
        NSString *hostPath = [NSString stringWithFormat:@"%@%@", url.host ?: @"", url.path ?: @""];
        recordNetEvent([NSString stringWithFormat:@"[OUT] %@ %@", method, hostPath]);
    }
    %orig;
}
%end
%end

%group SGFriendsRingHomeHeader
%hook _TtC19Home_FunkisPageImplP33_297EC57FD07AE9FCEAA7B66079FC278C14HomeHeaderView
- (void)layoutSubviews {
    %orig;
    captureRingSnapshot(@"HomeHeader", (UIView *)self);
}
%end
%end

%group SGFriendsRingFace
%hook _TtC29ListeningActivity_ElementsKit21AdaptiveFaceContainer
- (void)layoutSubviews {
    %orig;
    captureRingSnapshot(@"Face", (UIView *)self);
}
%end
%end

%group SGFriendsRingPulse
%hook _TtC26ListeningActivity_PulseKit26ListeningActivityPulseView
- (void)layoutSubviews {
    %orig;
    captureRingSnapshot(@"Pulse", (UIView *)self);
}
%end
%end

%group SGFriendsRingStack
%hook _TtC29ListeningActivity_ElementsKit20ActiveUsersStackView
- (void)layoutSubviews {
    %orig;
    captureRingSnapshot(@"Stack", (UIView *)self);
}
%end
%end

static void appendRingDiagnostics(NSMutableArray<NSString *> *lines) {
    NSDictionary<NSString *, NSString *> *snaps = nil;
    os_unfair_lock_lock(&sg_psLock);
    snaps = [sg_ringSnapshots copy] ?: @{};
    os_unfair_lock_unlock(&sg_psLock);
    [lines addObject:[NSString stringWithFormat:@"--- Home/Avatar Ring UI (captured=%lu, hooks Home:%d Face:%d Pulse:%d Stack:%d) ---",
                      (unsigned long)snaps.count, sg_hookHomeHeader, sg_hookFace, sg_hookPulse, sg_hookStack]];
    for (NSString *key in [snaps.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        [lines addObject:snaps[key]];
    }
}

NSString *SGFriendsGatingDiagnosticsReport(void) {
    SPTCoreProductState *ps = nil;
    os_unfair_lock_lock(&sg_psLock);
    ps = sg_productState;
    os_unfair_lock_unlock(&sg_psLock);

    // Pull a fresh snapshot from SPTCoreProductState if captured.
    NSDictionary *liveValues = nil;
    if (ps) {
        if ([ps respondsToSelector:@selector(values)]) liveValues = [ps values];
        if ([ps respondsToSelector:@selector(originalValues)]) [ps originalValues];
    }

    NSDictionary<NSString *, NSString *> *rawSnap = nil;
    NSDictionary<NSString *, NSString *> *lookupSnap = nil;
    NSArray<NSString *> *netSnap = nil;
    NSInteger campfireAvail = -1;
    os_unfair_lock_lock(&sg_psLock);
    rawSnap = [sg_rawPS copy] ?: @{};
    lookupSnap = [sg_psLookups copy] ?: @{};
    netSnap = [sg_netEvents copy] ?: @[];
    campfireAvail = sg_campfireAvailState;
    os_unfair_lock_unlock(&sg_psLock);

    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    [lines addObject:[NSString stringWithFormat:@"Launch PS overrides: campfire=%@, listeningActivity=%@",
                      sg_forceCampfirePS ? @"ON" : @"OFF", sg_forceListeningPS ? @"ON" : @"OFF"]];
    [lines addObject:[NSString stringWithFormat:@"CampfireFeatureAvailabilityImpl.isFeatureEnabled: %@",
                      campfireAvail < 0 ? @"not queried yet" : (campfireAvail ? @"YES" : @"NO")]];
    [lines addObject:[NSString stringWithFormat:@"SPTCoreProductState captured: %@ (live keys=%lu) | netHooks DL:%d HC:%d Core:%d",
                      ps ? @"YES" : @"NO", (unsigned long)liveValues.count, sg_hookDL, sg_hookHC, sg_hookCore]];

    [lines addObject:[NSString stringWithFormat:@"--- Social/Campfire HTTP trace (%lu) ---", (unsigned long)netSnap.count]];
    for (NSString *ev in netSnap) {
        [lines addObject:[@"  " stringByAppendingString:ev]];
    }

    appendRingDiagnostics(lines);

    [lines addObject:[NSString stringWithFormat:@"--- ProductState matching keys (%lu) ---", (unsigned long)rawSnap.count]];
    for (NSString *key in [rawSnap.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSString *forced = forcedPSValue(key);
        if (forced) {
            [lines addObject:[NSString stringWithFormat:@"  %@ = %@ [forced -> %@]", key, rawSnap[key], forced]];
        } else {
            [lines addObject:[NSString stringWithFormat:@"  %@ = %@", key, rawSnap[key]]];
        }
    }

    [lines addObject:[NSString stringWithFormat:@"--- ProductState lookups (%lu) ---", (unsigned long)lookupSnap.count]];
    for (NSString *key in [lookupSnap.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        [lines addObject:[NSString stringWithFormat:@"  %@ : %@", key, lookupSnap[key]]];
    }

    [lines addObject:@"--- RemoteConfig social/activity flags ---"];
    [lines addObject:SGSocialFlagsDiagnosticReport()];
    return [lines componentsJoinedByString:@"\n"];
}

void SGFriendsGatingLogToConsole(void) {
    NSString *report = SGFriendsGatingDiagnosticsReport();
    SGLog(@"friends-gating: ===== BEGIN REPORT =====");
    for (NSString *line in [report componentsSeparatedByString:@"\n"]) {
        SGLog(@"friends-gating: %@", line);
    }
    SGLog(@"friends-gating: ===== END REPORT =====");
}

static Class checkedNetDelegate(NSString *name) {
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
    sg_forceCampfirePS = SGFlag(SGKeyForceCampfireProductState, NO);
    sg_forceListeningPS = SGFlag(SGKeyForceListeningActivityProductState, NO);
    if (NSClassFromString(@"SPTCoreProductState")) {
        %init(SGFriendsProductState);
    }
    if (NSClassFromString(@"_TtC21Campfire_SettingsImpl31CampfireFeatureAvailabilityImpl")) {
        %init(SGFriendsCampfireAvailability);
    }
    Class dl = checkedNetDelegate(@"SPTDataLoaderService");
    if (dl) { %init(SGFriendsNetDataLoader, SPTDataLoaderService = dl); sg_hookDL = YES; }
    Class hc = checkedNetDelegate(@"_TtC26Connectivity_HttpClientKit20HttpClientURLSession");
    if (hc) { %init(SGFriendsNetHttpClient, _TtC26Connectivity_HttpClientKit20HttpClientURLSession = hc); sg_hookHC = YES; }
    Class core = checkedNetDelegate(@"SPTCoreURLSessionDataDelegate");
    if (core) { %init(SGFriendsNetCore, SPTCoreURLSessionDataDelegate = core); sg_hookCore = YES; }
    %init(SGFriendsNetTaskOut);

    if (NSClassFromString(@"_TtC19Home_FunkisPageImplP33_297EC57FD07AE9FCEAA7B66079FC278C14HomeHeaderView")) {
        %init(SGFriendsRingHomeHeader); sg_hookHomeHeader = YES;
    }
    if (NSClassFromString(@"_TtC29ListeningActivity_ElementsKit21AdaptiveFaceContainer")) {
        %init(SGFriendsRingFace); sg_hookFace = YES;
    }
    if (NSClassFromString(@"_TtC26ListeningActivity_PulseKit26ListeningActivityPulseView")) {
        %init(SGFriendsRingPulse); sg_hookPulse = YES;
    }
    if (NSClassFromString(@"_TtC29ListeningActivity_ElementsKit20ActiveUsersStackView")) {
        %init(SGFriendsRingStack); sg_hookStack = YES;
    }

    SGLog(@"friends-gating: active (forceCampfirePS=%d, forceListeningPS=%d, net=%d/%d/%d, ring=%d/%d/%d/%d)",
          sg_forceCampfirePS, sg_forceListeningPS, sg_hookDL, sg_hookHC, sg_hookCore,
          sg_hookHomeHeader, sg_hookFace, sg_hookPulse, sg_hookStack);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        SGFriendsGatingLogToConsole();
    });
}
