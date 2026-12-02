// Spotify reads each feature's remote-config flags once, through the configuration provider, keyed
// "component.property": a few dozen as it starts, the rest when their feature first needs them. The value handed back is Core/SGFlagForce.h's: what the redesign forces
// (Redesigned/Kit/SGRedesign.h), which comes before an override so one left from Spotify's own screens
// cannot pull a redesigned one apart, then an override from the Flags page, then what the ad blocking
// and the lyrics sources force.
#import <mach/mach_time.h>
#import <os/lock.h>
#import <pthread.h>
#import <stdatomic.h>
#import "Core/SGCore.h"
#import "Flags.h"

// Diagnostic trace for Listening Activity / Campfire / Profile / SideDrawer / Gating flags.
static os_unfair_lock sg_socialLogLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, NSString *> *sg_socialFlagReads;

static BOOL isTrackedSocialFlag(NSString *key) {
    if (!key.length) return NO;
    return [key hasPrefix:@"ios-listening-activity."]
        || [key hasPrefix:@"ios-listeningactivity-"]
        || [key hasPrefix:@"ios-campfire-"]
        || [key hasPrefix:@"ios-jam-listeningactivityintegration."]
        || [key hasPrefix:@"ios-feature-profile."]
        || [key hasPrefix:@"ios-feature-sidedrawer-"]
        || [key hasPrefix:@"ios-gating."];
}

static void recordSocialFlag(NSString *key, NSString *kind, NSString *origText, NSString *retText, BOOL wasForced) {
    if (!isTrackedSocialFlag(key)) return;
    NSString *entry = [NSString stringWithFormat:@"[%@] orig=%@ -> ret=%@%@",
                       kind, origText ?: @"nil", retText ?: @"nil", wasForced ? @" (forced)" : @""];
    BOOL changed = NO;
    os_unfair_lock_lock(&sg_socialLogLock);
    if (!sg_socialFlagReads) sg_socialFlagReads = [NSMutableDictionary dictionary];
    if (![sg_socialFlagReads[key] isEqualToString:entry]) {
        sg_socialFlagReads[[key copy]] = entry;
        changed = YES;
    }
    os_unfair_lock_unlock(&sg_socialLogLock);
    if (changed) SGLog(@"flags-social: %@ %@", key, entry);
}

NSString *SGSocialFlagsDiagnosticReport(void) {
    os_unfair_lock_lock(&sg_socialLogLock);
    NSDictionary<NSString *, NSString *> *snap = [sg_socialFlagReads copy] ?: @{};
    os_unfair_lock_unlock(&sg_socialLogLock);
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    [lines addObject:[NSString stringWithFormat:@"Overrides: %@", SGFlagOverrideReport()]];
    [lines addObject:[NSString stringWithFormat:@"Tracked social/activity/campfire flag reads (%lu):", (unsigned long)snap.count]];
    for (NSString *key in [snap.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        [lines addObject:[NSString stringWithFormat:@"  %@ : %@", key, snap[key]]];
    }
    return [lines componentsJoinedByString:@"\n"];
}

// What the mod's answers cost as Spotify starts, logged once (harness/launch measures it on the Mac).
static _Atomic uint64_t sg_reads, sg_mainReads, sg_ticks;
static const NSTimeInterval kCountFor = 15;

static id forced(NSString *key) {
    uint64_t start = mach_absolute_time();
    id value = SGForcedFlagValue(key);
    atomic_fetch_add_explicit(&sg_ticks, mach_absolute_time() - start, memory_order_relaxed);
    atomic_fetch_add_explicit(&sg_reads, 1, memory_order_relaxed);
    if (pthread_main_np()) atomic_fetch_add_explicit(&sg_mainReads, 1, memory_order_relaxed);
    return value;
}

static BOOL boolFor(NSString *key, BOOL orig) {
    id value = forced(key);
    BOOL result = value ? [value boolValue] : orig;
    if (isTrackedSocialFlag(key)) {
        recordSocialFlag(key, @"bool", orig ? @"1" : @"0", result ? @"1" : @"0", value != nil);
    }
    return result;
}

static long intFor(NSString *key, long lower, long upper, long orig) {
    id value = forced(key);
    long result = value ? MAX(lower, MIN(upper, (long)[value longLongValue])) : orig;
    if (isTrackedSocialFlag(key)) {
        recordSocialFlag(key, @"int",
                         [NSString stringWithFormat:@"%ld", orig],
                         [NSString stringWithFormat:@"%ld", result],
                         value != nil);
    }
    return result;
}

// 9.1.88's switch over the system's own glass (default, force_enabled, force_disabled). Default leaves it to
// Info.plist, where the IPA build turns glass on; a force_disabled from Spotify's servers would take the glass
// off the redesign's bars. Pinned to default in both looks, after an override from the All flags page.
static NSString *const kGlassOverride = @"ios-reprise-liquid-glass-override.mode";

static id enumFor(NSString *key, id orig) {
    id value = forced(key);
    id result = [value isKindOfClass:NSString.class] ? value : orig;
    if (isTrackedSocialFlag(key)) {
        recordSocialFlag(key, @"enum", [orig description], [result description], [value isKindOfClass:NSString.class]);
    }
    static atomic_bool toldGlass;
    if ([key isEqualToString:kGlassOverride] && !atomic_exchange(&toldGlass, true)) {
        SGLog(@"flags: Spotify's own %@ is %@, handed %@", kGlassOverride, orig, result);
    }
    return result;
}

%hook _TtC22RemoteConfigurationSDK25ConfigurationProviderImpl
- (BOOL)boolValueForId:(NSString *)key defaultValue:(BOOL)fallback {
    BOOL orig = %orig;
    return boolFor(key, orig);
}
- (long)intValueForId:(NSString *)key lower:(long)lower upper:(long)upper defaultValue:(long)fallback {
    long orig = %orig;
    return intFor(key, lower, upper, orig);
}
- (id)enumValueForId:(NSString *)key values:(NSArray *)values defaultValue:(id)fallback {
    id orig = %orig;
    return enumFor(key, orig);
}
%end

// The observable properties listed in Info.plist go through a second provider.
%hook _TtC22RemoteConfigurationSDK35ObservableConfigurationProviderImpl
- (BOOL)boolValueForId:(NSString *)key defaultValue:(BOOL)fallback {
    BOOL orig = %orig;
    return boolFor(key, orig);
}
- (long)intValueForId:(NSString *)key lower:(long)lower upper:(long)upper defaultValue:(long)fallback {
    long orig = %orig;
    return intFor(key, lower, upper, orig);
}
- (id)enumValueForId:(NSString *)key values:(NSArray *)values defaultValue:(id)fallback {
    id orig = %orig;
    return enumFor(key, orig);
}
%end

%ctor {
    // 9.1.90's switch to a Liquid Glass tab bar of Spotify's own, off by default. Both looks build on the tab bar
    // as it is, so a server turning it on would pull them apart: pinned off.
    SGRegisterFlagForcer(NO, ^id(NSString *key) {
        if ([key isEqualToString:kGlassOverride]) return @"default";
        return [key isEqualToString:@"ios-navigationui-tabbar-impl.is_liquid_glass_tab_bar_enabled"] ? @NO : nil;
    }, nil);
    %init;
    SGRequireClasses(@[
        @"_TtC22RemoteConfigurationSDK25ConfigurationProviderImpl",
        @"_TtC22RemoteConfigurationSDK35ObservableConfigurationProviderImpl",
    ]);
    // Off the main queue, so a main thread held up at launch does not hold the report back with it.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kCountFor * NSEC_PER_SEC)), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        mach_timebase_info_data_t base;
        mach_timebase_info(&base);
        double ms = (double)atomic_load(&sg_ticks) * base.numer / base.denom / 1e6;
        SGLog(@"flags: %llu reads in the first %.0f s, %llu on the main thread, %.1f ms in the mod's answers",
              atomic_load(&sg_reads), kCountFor, atomic_load(&sg_mainReads), ms);
        SGLog(@"flags: %@", SGFlagOverrideReport());
    });
}
