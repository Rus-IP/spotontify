// Sends the activity a new state only when what its view shows changes: the lyrics' line, what is up
// next, the control menu's tab, track, shuffle, repeat or sleep timer, or a pause. A tick runs at each
// player change and seek, and a one-shot timer wakes it at the next lyric line, when a resend is due, and
// once a second while the app is in front (so a setting picked shows within a second). Spotify keeps
// playing in the background, where nothing but the line, the resend and the cover needs a wake. The sleep timer is
// Shared/Player/SleepTimer's, which keeps its own time; the card only sets it and shows it.
// The activity is started only while the app is in front, the one place ActivityKit allows it.
//
// The shortcuts (LiveActivityShared.swift's SGShortcutNotification) are answered here too, with the
// activity on or off: the control menu's actions, the like, Sing, and the same sleep timer, whose own clock
// runs whether anything here ticks or not.
#import <UIKit/UIKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <MediaPlayer/MediaPlayer.h>
#import <AVFoundation/AVFoundation.h>
#import <CallKit/CallKit.h>
#import <substrate.h>
#import "Core/SGCore.h"
#import "Shared/VitrineDJ/VitrineDJ.h"
#import "Shared/Player/PlayerState.h"
#import "Shared/Player/PlayerVoice.h"
#import "Shared/Player/PodcastChapters.h"
#import "Shared/Player/SleepTimer.h"
#import "Shared/Player/SpeedPitch.h"
#import "Headers/SPTPlayer.h"
#import "Shared/Lyrics/Lyrics.h"
#import "Shared/HeadGestures/HeadGestures.h"
#import "Shared/Sing/Sing.h"
#import "Shared/LyricsTranslation/LyricsTranslation.h"
#import "LiveActivity.h"
#import "SGLiveActivityContext.h"

@protocol SGLiveActivityQueuePlayer <SPTPlayer>
- (id)addToQueue:(SPTPlayerTrack *)track;
@end

@interface SPTPlayerTrack (SGLiveActivityQueue)
+ (instancetype)trackWithURI:(NSURL *)uri andUID:(NSString *)uid;
@end

API_AVAILABLE(ios(17.0))
@interface SGLiveActivityBridge : NSObject
@property (class, nonatomic, readonly) BOOL isShowing;
@property (class, nonatomic, readonly) NSString *showingID;
+ (NSDate *)startedAtFor:(NSString *)id;
@property (class, nonatomic, readonly) NSString *lifeDescription;
+ (void)watchStates;
@property (class, nonatomic, readonly) BOOL mayBeLeft;
@property (class, nonatomic, readonly) BOOL canStart;
+ (BOOL)showWithView:(NSInteger)view paused:(BOOL)paused line:(NSString *)line nextLine:(NSString *)nextLine
              titles:(NSArray<NSString *> *)titles artists:(NSArray<NSString *> *)artists uris:(NSArray<NSString *> *)uris
                 tab:(NSInteger)tab title:(NSString *)title artist:(NSString *)artist shuffle:(BOOL)shuffle repeatMode:(NSInteger)repeatMode
            timerEnd:(NSDate *)timerEnd timerEndOfTrack:(BOOL)timerEndOfTrack timerEndOfAlbum:(BOOL)timerEndOfAlbum timerEndOfChapter:(NSNumber *)timerEndOfChapter
                tint:(NSString *)tint trackStart:(NSDate *)trackStart trackEnd:(NSDate *)trackEnd pausedAt:(NSNumber *)pausedAt
         translation:(NSString *)translation cover:(NSData *)cover textSize:(NSInteger)textSize
           alignment:(NSInteger)alignment noLyrics:(BOOL)noLyrics withoutLyrics:(NSInteger)withoutLyrics
             colors:(NSInteger)colors accent:(NSString *)accent progressBar:(BOOL)progressBar
               liked:(NSNumber *)liked contextURI:(NSString *)contextURI contextName:(NSString *)contextName
        contextKind:(NSString *)contextKind locked:(NSInteger)locked queued:(BOOL)queued showing:(NSString *)showing;
+ (void)end;
+ (void)endWithCompletion:(void (^)(void))completion;
+ (void)endBeforeSuspend;
+ (void)endBeforeExit;
@end

// The control menu's tabs, SGLyricsAttributes.Tab's values.
typedef NS_ENUM(NSInteger, SGLiveActivityTab) {
    SGLiveActivityTabControls = 0,
    SGLiveActivityTabQueue,
    SGLiveActivityTabTimer,
};

// The longest wait in front, and while the cover is not read yet. Polling the lyrics four times a second
// woke a locked phone 240 times a minute; the line now wakes it only when it turns over.
static const NSTimeInterval kLooseTick = 1;
// Seconds between attempts to start one, so a refused request (activities turned off) is not retried every tick.
static const NSTimeInterval kStartRetry = 10;
// How often to check a live card's age for renewal or the 8 h background cap without resending unchanged state.
static const NSTimeInterval kAgeCheck = 60;
// Backoff after ActivityKit reports no card showing (in the background, or in front while paused).
static const NSTimeInterval kNoneBackoff = 60;
// Paused in the background: end the card once iOS's suspension countdown reaches this margin, or after this idle
// fallback if backgroundTimeRemaining stays unlimited.
static const NSTimeInterval kPauseEndMargin = 8;
static const NSTimeInterval kPausedIdleEnd = 3 * 60;
// iOS ends a card 8 h after it starts and leaves it frozen on the lock screen for up to 4 h more. With Spotify in
// front and playing, a card older than kRenewAfter (or of unknown age) is swapped for a fresh one; in the
// background, where none can start, the card is ended at kEndAfter, just short of the 8 h, so it goes rather than freezes.
static const NSTimeInterval kRenewAfter = 60 * 60;
static const NSTimeInterval kEndAfter = 8 * 60 * 60 - 5 * 60;
// With nothing playing for this long the card ends. Shorter, it may be the gap between two songs, and in the background
// an ended card cannot be started again.
static const NSTimeInterval kEmptyFor = 10;
static const NSTimeInterval kEmptyLate = 2;   // over the timer's leeway, a tenth of the wait
// Tracks up next: the queue view shows three on the lock screen and in the Dynamic Island, the
// control menu's queue tab three.
static const NSUInteger kUpNextQueue = 3;
static const NSUInteger kUpNextPanel = 3;
// The cover goes to the card in the state itself, which ActivityKit caps at 4 KB with everything else in
// it and encodes as JSON, the cover in base64: this many bytes of JPEG come to about 1.9 KB of it.
static const NSUInteger kCoverBytes = 1400;
// A new state takes about this long to show on the card, so the line is picked this far ahead and
// lands as it is sung rather than a beat after.
static const NSInteger kRenderLeadMs = 800;
// A track start this close to the one sent is the same start, rounded the other way.
static const NSTimeInterval kStartSlack = 1.5;
// The card's background is at most this light, as relative luminance (about #383838), so every white on
// it keeps 4.5:1: the dimmest, at 0.6, comes to about 5.3:1 there, the line itself over 11:1.
static const double kTintLuminance = 0.04;
// Colors' Artwork accent is at least this light, as relative luminance: about Spotify's green's, so a lit chip
// reads as well as it does in Spotify's colors, and text in it keeps over 5:1 on the lightest card,
// (0.48 + 0.05) / (0.04 + 0.05).
static const double kAccentLuminance = 0.48;

// Non-nil while the activity is on: every tick arms it for the next one. A strict GCD timer, as the lock screen's lyrics
// have: the main run loop's timers are throttled while the screen is off.
static dispatch_source_t sg_timer;
// Where the song was, how fast it went and when, as the timer was armed: a report that strays from it is a seek.
static NSInteger sg_armedMs = -1;
static double sg_armedSpeed;
static CFAbsoluteTime sg_armedAt;
// What the queue and panel views show of the queue and repeat as the timer was armed, which the player's change
// callback does not report; @"" in the lyrics view.
static NSString *sg_armedQueue;
static NSString *sg_shown;
static NSArray *sg_shownFields;   // the fields sg_shown was built from, as read
static NSString *sg_missingLyrics;
// The tracks whose look for lyrics ended (SGKaraokeLinesKeptNotification), with lines or without: a set, since
// the track up next is looked up too, ahead of the one playing.
// ponytail: grows by one short ID a track for the session; clear it on a track change if that ever matters.
static NSMutableSet<NSString *> *sg_lookEnded;
static NSDate *sg_lastStart;
// When a start was refused (activities off, or the request failed), leaving none showing.
static NSDate *sg_refusedAt;
static NSDate *sg_emptySince;   // when the player was first seen with no track under a card sent; nil with one
static SGLiveActivityTab sg_tab;
// The strip's heart: whether the playing track is in Liked Songs, nil while unknown. Asked of the collection platform
// at each new track and again every kLikedAgain, so a like or unlike made in Spotify shows too; the strip's own like
// sets it at once, and an answer to a question asked before that like is set aside.
static const NSTimeInterval kLikedAgain = 10;
static NSString *sg_likedTrack;
static NSNumber *sg_liked;
static NSDate *sg_likedAskedAt;
// The collection platform could not say for this track (on 9.2.2 it never has: SPTCollectionPlatformState answers no
// isInCollection), so it is not asked again every kLikedAgain for nothing; a new track asks afresh.
static BOOL sg_likedUnanswered;
static NSUInteger sg_likedTurn;
// The repeat mode a tap on the card asked for, -1 for none. Spotify's state takes a moment to show it, and the tick
// the tap runs reads the old one, so the card shows the mode asked for until the state agrees or kRepeatHold passes:
// otherwise the button lit before the tap stays lit beside the one the system lit on the tap. Short, so a command
// Spotify set aside without a word does not keep the card wrong for long; a refused mode is not asked at all.
static const NSTimeInterval kRepeatHold = 6;
static NSInteger sg_repeatAsked = -1;
static NSDate *sg_repeatAskedAt;
// How long the strip's Add to Queue button stays lit with a checkmark after a tap.
static const NSTimeInterval kQueueHold = 3;
static NSString *sg_queuedTrack;
static NSDate *sg_queuedUntil;

static void tick(void) API_AVAILABLE(ios(17.0));
// One-shot permission to start a card while paused: set only when the user manually flips the switch on in
// Mod Settings, cleared once a start is attempted, playback begins, or the app backgrounds. Otherwise a new
// card only starts while playing (no card on a paused launch, and no zombie respawn after pause-end).
static BOOL sg_allowPausedStart;
// When send() last found none showing while paused: ActivityKit is not polled again within kNoneBackoff.
static NSDate *sg_waitAskedAt;
// When ActivityKit last said none is showing in the background (or after pause-end); skipped for kNoneBackoff.
static NSDate *sg_noneAt;
// When the periodic age maintenance check (kRenewAfter / kEndAfter) last ran.
static NSDate *sg_ageCheckedAt;
// True between WillEnterForeground and DidBecomeActive (where UIApplicationState is still .background for ~300 ms).
static BOOL sg_enteringForeground;
// Background pause-end monitor: holds a background task while idle in the background so the card is ended cleanly
// right before iOS suspends Spotify (issue #21), rather than outliving the system lock screen player.
static UIBackgroundTaskIdentifier sg_pauseTask;
static NSUInteger sg_pauseTaskGen;
static NSDate *sg_pausedInBgSince;
static BOOL sg_pauseEnding;
// When an audio interruption began, nil when none is on, and whether Spotify was playing then. A call stops
// Spotify and it goes on after, so through a call that cut into playback the card is kept rather than ended as an
// idle pause: iOS suspends Spotify meanwhile and wakes it at the interruption's end (log 2026-12-12 20:42-20:43).
// Only a call, as CallKit sees one going on: another app's audio, a recorder or Siri may never end the
// interruption, and Spotify, suspended, could not end the card then (issue #21's zombie); those keep the countdown.
// No longer than kInterruptionKeep either, once Spotify runs to check.
static NSDate *sg_interruptedSince;
static BOOL sg_interruptedWhilePlaying;
static BOOL sg_lastTickPlaying;
// Spotify's pause for the interruption has reached a tick: only after it does "playing" mean the interruption is over,
// as ticks right after Began still read the state from before the pause.
static BOOL sg_interruptionPauseSeen;
// A call was seen within kCallWindow of Began: the interruption is the call's, not another app's audio that a later
// call happens to overlap.
static BOOL sg_interruptedByCall;
static const NSTimeInterval kInterruptionKeep = 10 * 60, kCallWindow = 5;

static BOOL callGoingOn(void) {
    static CXCallObserver *calls;
    if (!calls) calls = [CXCallObserver new];
    for (CXCall *call in calls.calls) {
        if (!call.hasEnded) return YES;
    }
    return NO;
}

static BOOL interruptionHolds(void) {
    if (!sg_interruptedSince || !sg_interruptedWhilePlaying) return NO;
    NSTimeInterval since = -sg_interruptedSince.timeIntervalSinceNow;
    if (since >= kInterruptionKeep) return NO;
    BOOL call = callGoingOn();
    if (call && since < kCallWindow) sg_interruptedByCall = YES;
    return call && sg_interruptedByCall;
}

static BOOL isInBackground(void) {
    return !sg_enteringForeground && UIApplication.sharedApplication.applicationState == UIApplicationStateBackground;
}

// In the background with none showing, as ActivityKit said within kNoneBackoff, or a start refused within kStartRetry:
// skip XPC polls.
static BOOL heldBack(void) {
    if (sg_refusedAt && -sg_refusedAt.timeIntervalSinceNow < kStartRetry) return YES;
    return sg_noneAt && -sg_noneAt.timeIntervalSinceNow < kNoneBackoff
        && UIApplication.sharedApplication.applicationState != UIApplicationStateActive;
}

// Periodic age maintenance (every kAgeCheck): ends a card over kEndAfter in the background, or renews one over
// kRenewAfter in front while playing. Returns YES when a fresh card should be sent immediately.
static BOOL maintenanceNeeded(BOOL playing) API_AVAILABLE(ios(17.0)) {
    if (sg_ageCheckedAt && -sg_ageCheckedAt.timeIntervalSinceNow < kAgeCheck) return NO;
    if (sg_pauseEnding || heldBack()) return NO;
    sg_ageCheckedAt = [NSDate date];
    BOOL background = UIApplication.sharedApplication.applicationState != UIApplicationStateActive;
    if (!background && !playing) return NO;
    NSString *showing = SGLiveActivityBridge.showingID;
    if (!showing) {
        if (background) sg_noneAt = [NSDate date];
        return NO;
    }
    NSDate *started = [SGLiveActivityBridge startedAtFor:showing];
    NSTimeInterval age = started ? -started.timeIntervalSinceNow : 0;
    if (background) {
        if (age > kEndAfter) {
            SGLog(@"live activity: %.0f min old, ended before iOS freezes it", age / 60);
            [SGLiveActivityBridge end];
            sg_lastStart = nil;
            sg_shown = nil;
            sg_shownFields = nil;
            sg_noneAt = [NSDate date];
        }
        return NO;
    }
    // Foreground and playing only: never destroy a paused foreground card without replacing it.
    if ((!started || age > kRenewAfter) && SGLiveActivityBridge.canStart) {
        SGLog(@"live activity: %.0f min old, started again", age / 60);
        [SGLiveActivityBridge end];
        sg_lastStart = nil;
        sg_shown = nil;
        sg_shownFields = nil;
        return YES;
    }
    return NO;
}

// Sends `shown`, what the activity is to show as one string, when it changed (or `force` after renewal/foreground);
// starts the activity when there is none, the app is active in front, and playback is playing (or manual switch toggle).
static void send(NSString *shown, NSArray *fields, BOOL playing, BOOL force, BOOL (^show)(NSString *showing)) API_AVAILABLE(ios(17.0)) {
    if (!force && [shown isEqualToString:sg_shown]) return;
    if (sg_pauseEnding || heldBack()) return;
    BOOL canStartNow = playing || sg_allowPausedStart;
    if (!canStartNow && sg_waitAskedAt && -sg_waitAskedAt.timeIntervalSinceNow < kNoneBackoff) return;
    sg_noneAt = nil;
    BOOL background = UIApplication.sharedApplication.applicationState != UIApplicationStateActive;
    // Asked once a send, and handed on to show(), which would otherwise ask again.
    NSString *showing = SGLiveActivityBridge.showingID;
    if (!showing) {
        if (background) {
            // Nothing to send to, and none can start in the background: asked again after kNoneBackoff.
            static NSUInteger told;
            if (told++ < 5) SGLog(@"live activity: none showing, not sent in the background");
            sg_noneAt = [NSDate date];
            return;
        }
        if (!canStartNow) {
            static BOOL told;
            if (!told) SGLog(@"live activity: none started, nothing is playing");
            told = YES;
            sg_waitAskedAt = [NSDate date];
            return;
        }
        if (sg_lastStart && -sg_lastStart.timeIntervalSinceNow < kStartRetry) return;
        sg_lastStart = [NSDate date];
        sg_allowPausedStart = NO;
    }
    if (show(showing)) {
        sg_shown = shown;
        sg_shownFields = fields;
        sg_refusedAt = nil;
    } else {
        sg_shown = nil;
        sg_shownFields = nil;
        sg_refusedAt = [NSDate date];
    }
}

// A track's URI as a string; the player hands out NSURL or NSString.
static NSString *uriOf(SPTPlayerTrack *track) {
    id uri = track.URI;
    if ([uri isKindOfClass:NSURL.class]) return [(NSURL *)uri absoluteString];
    return [uri isKindOfClass:NSString.class] ? uri : nil;
}

// What a card asks for a track by: its URI, and after a space its UID when the same song comes before it in `uris`. A URI
// alone is the first of them, as on a card drawn by a version before this.
static NSString *cardURI(SPTPlayerTrack *track, NSArray<NSString *> *uris) {
    NSString *uri = uriOf(track);
    return [uris containsObject:uri] ? [NSString stringWithFormat:@"%@ %@", uri, track.UID] : uri;
}

// The track a card asks for. A UID that is no longer up next leaves its URI.
static SPTPlayerTrack *trackAskedFor(NSString *asked, NSArray<SPTPlayerTrack *> *tracks) {
    NSArray<NSString *> *parts = [asked componentsSeparatedByString:@" "];
    SPTPlayerTrack *first = nil;
    for (SPTPlayerTrack *track in tracks) {
        if (![uriOf(track) isEqualToString:parts[0]]) continue;
        if (parts.count < 2 || [track.UID isEqualToString:parts[1]]) return track;
        if (!first) first = track;
    }
    return first;
}

// The state's first `limit` tracks up next, skipping what is not a track or has no title or URI. The queue can
// hold hundreds, and the cards show three.
static NSArray<SPTPlayerTrack *> *upNext(SPTPlayerState *state, NSUInteger limit) {
    NSMutableArray<SPTPlayerTrack *> *tracks = [NSMutableArray array];
    id future = [state respondsToSelector:@selector(future)] ? state.future : nil;
    for (id track in [future isKindOfClass:NSArray.class] ? future : @[]) {
        if (![track isKindOfClass:objc_getClass("SPTPlayerTrack")]) continue;
        if (![(SPTPlayerTrack *)track trackTitle].length || !uriOf(track)) continue;
        [tracks addObject:track];
        if (tracks.count == limit) break;
    }
    return tracks;
}

// The lyrics' player, or the mod's own while nothing reads the lyrics (the %ctor of Shared/Lyrics/KaraokeSource.x).
static id<SPTPlayer> songPlayer(void) {
    return SGKaraokePlayer() ?: SGPlayer();
}

// SGKaraokePositionMs of that player, -1 without a state.
static NSInteger songMs(void) {
    SPTPlayerState *state = songPlayer().state;
    return state ? (NSInteger)((state.isPaused ? state.positionAsOfTimestamp : state.position) * 1000) : -1;
}

// 0 off, 1 the playlist or album, 2 the track.
static NSInteger repeatModeOf(SPTPlayerOptions *options) {
    return options.repeatingTrack ? 2 : options.repeatingContext ? 1 : 0;
}

// The strip's heart for `track`, as last answered; asks again when due, and ticks when the answer changes it.
static NSNumber *likedState(SPTPlayerTrack *track) API_AVAILABLE(ios(17.0)) {
    NSString *uri = uriOf(track);
    if (![uri isEqualToString:sg_likedTrack]) {
        sg_likedTrack = uri;
        sg_liked = nil;
        sg_likedAskedAt = nil;
        sg_likedUnanswered = NO;
        sg_likedTurn++;
        static int logged;
        if (logged++ < 3) SGLog(@"live activity: %@, in_collection in its metadata %@, context %@", uri,
                                track.metadata[@"collection.in_collection"], SGPlayerState().contextMetadata[@"context_description"]);
    }
    if (!sg_likedAskedAt || (!sg_likedUnanswered && -sg_likedAskedAt.timeIntervalSinceNow > kLikedAgain)) {
        sg_likedAskedAt = [NSDate date];
        NSUInteger turn = sg_likedTurn;
        SGTrackLiked(uri, ^(BOOL known, BOOL liked) {
            if (turn != sg_likedTurn) return;
            if (!known) {
                sg_likedUnanswered = YES;
                // The core's own word, when the track carries it, until the platform answers.
                id meta = track.metadata[@"collection.in_collection"];
                if (!sg_liked && [meta respondsToSelector:@selector(boolValue)]) sg_liked = @([meta boolValue]);
                return;
            }
            if (sg_liked && sg_liked.boolValue == liked) return;
            sg_liked = @(liked);
            if (sg_timer) tick();
        });
    } else if (sg_likedUnanswered && !sg_liked) {
        // Not asked again, but the core's word may come in a later state of the same track.
        id meta = track.metadata[@"collection.in_collection"];
        if ([meta respondsToSelector:@selector(boolValue)]) sg_liked = @([meta boolValue]);
    }
    return sg_liked;
}

// [diag:live-context] Once per context: everything the player says about where the track plays from, so a play
// "from library" that leaves the strip's name empty (owner, 5 Dec 2026) shows its URI, metadata and play origin.
static id askObject(id object, NSString *name) {
    SEL selector = NSSelectorFromString(name);
    if (!object || ![object respondsToSelector:selector]) return nil;
    // Only a method that returns an object: a scalar read as one would be retained as garbage.
    Method method = class_getInstanceMethod([object class], selector);
    char type[8] = {0};
    if (!method) return nil;
    method_getReturnType(method, type, sizeof type);
    if (type[0] != '@') return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static void logContext(SPTPlayerState *state, NSString *context, NSDictionary *meta, NSString *title) {
    static NSString *logged;
    static NSUInteger count;
    NSString *key = context ?: @"";
    if ([logged isEqualToString:key] || count >= 12) return;
    logged = [key copy];
    count++;
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (id key in meta) {
        NSString *value = [meta[key] description];
        if (value.length > 60) value = [[value substringToIndex:60] stringByAppendingString:@"…"];
        [parts addObject:[NSString stringWithFormat:@"%@=%@", key, value]];
    }
    id origin = askObject(state, @"playOrigin");
    NSMutableArray<NSString *> *originParts = [NSMutableArray array];
    for (NSString *field in @[@"featureIdentifier", @"featureVersion", @"viewURI", @"referrerIdentifier", @"externalReferrer"]) {
        id value = askObject(origin, field);
        if (value) [originParts addObject:[NSString stringWithFormat:@"%@=%@", field, value]];
    }
    SGLog(@"[diag:live-context] %@ -> name %@ | metadata %@ | origin %@ %@", context.length ? context : @"(none)",
          title.length ? title : @"(none)", [parts componentsJoinedByString:@", "], origin ? NSStringFromClass([origin class]) : @"(none)",
          [originParts componentsJoinedByString:@", "]);
}

// The strip's link: the page the track plays from and its name, or neither when it plays from no page (a search,
// the queue) or the page has no name to show.
// Where the track comes from among the player's tracks: the page's own list, a hand queue ("queue") or autoplay
// after the page's last track ("autoplay", or autoplay.is_autoplay in its metadata); read as SleepTimer.m reads it.
static NSString *providerOf(SPTPlayerTrack *track) {
    NSString *provider = [track respondsToSelector:@selector(provider)] ? track.provider : nil;
    if ([track.metadata[@"autoplay.is_autoplay"] isEqual:@"true"]) return @"autoplay";
    if ([track.metadata[@"is_queued"] isEqual:@"true"]) return @"queue";
    return [provider isKindOfClass:NSString.class] ? provider : nil;
}

static void contextOf(SPTPlayerState *state, SPTPlayerTrack *track, NSString **uri, NSString **name, NSString **kind) {
    NSString *context = SGURIString(state.contextURI);
    NSString *provider = providerOf(track);
    NSDictionary *meta = [state respondsToSelector:@selector(contextMetadata)] ? state.contextMetadata : nil;
    id origin = askObject(state, @"playOrigin");
    NSString *originFeature = askObject(origin, @"featureIdentifier");
    NSString *originView = SGURIString(askObject(origin, @"viewURI"));
    SGLiveActivityStripContextResolve(context, provider, meta, uriOf(track), track.metadata, track.artistName,
                                      originFeature, originView, uri, name, kind);
    NSString *logKey = ([provider isEqualToString:@"autoplay"] || [provider isEqualToString:@"queue"])
        ? [(context ?: @"(none)") stringByAppendingFormat:@" (%@)", provider]
        : context;
    logContext(state, logKey, meta, name ? *name : nil);
}

// The line being sung and the one after it; before the first line, between lines and without lyrics
// at all, a note holds the place. `none` says the track has no timed lines to follow, no lyrics or plain text,
// and only once a look for them has ended and no other is under way: a look that never ends, as with
// EeveeSpotify answering the lyrics, leaves the track in the note's place without the line saying so.
// `changeMs` is the song ms until the line can next change, left as it is while paused or with nothing to follow.
static NSString *lyricsLine(NSString *trackID, NSString **next, NSString **translation, BOOL *none, NSInteger *changeMs) {
    NSArray<SGKaraokeLine *> *lines = SGKaraokeLinesForTrack(trackID);
    if (!lines) {
        SGKaraokeRequestLyrics(trackID);
        if (trackID && ![trackID isEqualToString:sg_missingLyrics]) {
            sg_missingLyrics = trackID;
            SGLog(@"live activity: no lyrics yet for %@", trackID);
        }
    }
    // Plain text has no line being sung: the note, as for a track with no lyrics.
    if (lines && SGKaraokeLinesTiming(lines) == SGKaraokeTimingNone) lines = nil;
    if (lines && SGFlag(SGKeyLiveActivityTranslation, NO)) SGLyricsSyncSavedTranslationOnce(trackID, lines);
    // What has no track ID, an episode, is never looked up.
    *none = !lines && (!trackID || ([sg_lookEnded containsObject:trackID] && !SGKaraokeLooking(trackID)));
    NSInteger position = SGKaraokePositionMs();
    BOOL known = position >= 0;
    if (known && !SGPlayerState().isPaused) position += kRenderLeadMs;
    // Below 0 at a track's start under a long delay, where the first line's wake is still to be armed.
    if (known) position -= SGKaraokeDelayMs();
    // With two voices at once, the one that came in first, and the one singing over it as the next.
    NSInteger index = SGKaraokeLeadLine(lines, position);
    // Only the lyrics follow the song line by line, and only while it plays; the bar runs by itself from its dates.
    if (lines && known && !SGPlayerState().isPaused) *changeMs = SGKaraokeMsToChange(lines, position, -1);
    BOOL replace = SGFlag(SGKeyLyricsRomanised, NO) && SGFlag(SGKeyLyricsRomanisedReplace, NO);
    BOOL japanese = replace && SGLyricsLooksJapanese(lines);
    if (index + 1 < (NSInteger)lines.count) {
        SGKaraokeLine *nextLine = lines[index + 1];
        if (replace) nextLine = SGLyricsRomanisedLine(nextLine, japanese) ?: nextLine;
        *next = SGKaraokeLineText(nextLine);
    } else {
        *next = @"";
    }
    if (index < 0) return @"♪";
    SGKaraokeLine *current = lines[index];
    if (replace) current = SGLyricsRomanisedLine(current, japanese) ?: current;
    if (SGKaraokeInBreak(lines, index, position)) return @"♪";
    *translation = current.translation;
    return SGKaraokeLineText(current);
}

// The cover for the card, read once a track from Spotify's now playing artwork: its color, darkened so
// white text keeps its contrast, and a small JPEG of it. At a track change the player moves a moment
// before Spotify hands over the new artwork, so it is read only once the now playing title is the
// track's (as Shared/LockScreenLyrics/LyricsArtwork.x does); until then the last track's stays. Spotify
// hands over a placeholder first and the cover after it, a new artwork object each time, so a new
// object for the same track is read again. What has no track ID, an episode, goes by its URI, and shows
// no cover until its own is in.
static NSString *sg_artTrack, *sg_tint, *sg_accent;
static NSData *sg_cover;
static __weak id sg_artObject;

// The cover at the largest of a few sizes whose JPEG fits kCoverBytes, drawn in device RGB so no color
// profile rides along; nil when none fits.
static NSData *coverJPEG(CGImageRef image) {
    for (NSNumber *side in @[@56, @48, @40, @32]) {
        size_t pixels = side.unsignedIntegerValue;
        CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
        CGContextRef context = CGBitmapContextCreate(NULL, pixels, pixels, 8, 0, space, (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
        CGColorSpaceRelease(space);
        if (!context) return nil;
        CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
        CGContextDrawImage(context, CGRectMake(0, 0, pixels, pixels), image);
        CGImageRef small = CGBitmapContextCreateImage(context);
        CGContextRelease(context);
        NSData *data = small ? UIImageJPEGRepresentation([UIImage imageWithCGImage:small], 0.5) : nil;
        CGImageRelease(small);
        if (data.length && data.length <= kCoverBytes) return data;
    }
    return nil;
}

// A channel of 0 to 255 as light, the sRGB curve undone.
static double linear(double channel) {
    channel /= 255;
    return channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4);
}

// The card's background, RRGGBB: at most 0.55 of the cover's color, the rest black, and darker still
// until it is no lighter than kTintLuminance. At a fixed 0.55 a white or yellow cover came out #8C8C8C.
static NSString *tintOf(double red, double green, double blue) {
    double keep = 0.55;
    while (keep > 0 && 0.2126 * linear(red * keep) + 0.7152 * linear(green * keep) + 0.0722 * linear(blue * keep) > kTintLuminance) keep -= 0.01;
    keep = MAX(keep, 0);
    return [NSString stringWithFormat:@"%02X%02X%02X", (int)(red * keep), (int)(green * keep), (int)(blue * keep)];
}

// Colors' Artwork accent, RRGGBB: the cover's color mixed with white until it is at least kAccentLuminance.
static NSString *accentOf(double red, double green, double blue) {
    double white = 0;
    while (white < 1 && 0.2126 * linear(red + (255 - red) * white) + 0.7152 * linear(green + (255 - green) * white)
                        + 0.0722 * linear(blue + (255 - blue) * white) < kAccentLuminance) white += 0.02;
    white = MIN(white, 1);
    return [NSString stringWithFormat:@"%02X%02X%02X", (int)(red + (255 - red) * white), (int)(green + (255 - green) * white),
            (int)(blue + (255 - blue) * white)];
}

// What the cover of the track playing is kept under.
static NSString *artKey(SPTPlayerState *state) {
    return SGKaraokePlayingTrack() ?: uriOf(state.track);
}

static void readArtwork(SPTPlayerState *state) {
    NSString *key = artKey(state);
    if (!SGKaraokePlayingTrack() && ![key isEqualToString:sg_artTrack]) {
        sg_artTrack = sg_tint = sg_accent = nil;
        sg_cover = nil;
    }
    if (!key) return;
    NSDictionary *info = MPNowPlayingInfoCenter.defaultCenter.nowPlayingInfo;
    if (![info[MPMediaItemPropertyTitle] isEqual:state.track.trackTitle]) return;
    MPMediaItemArtwork *artwork = info[MPMediaItemPropertyArtwork];
    if ([key isEqualToString:sg_artTrack] && artwork == sg_artObject) return;
    sg_artObject = artwork;
    UIImage *image = [artwork isKindOfClass:MPMediaItemArtwork.class] ? [artwork imageWithSize:CGSizeMake(64, 64)] : nil;
    if (!image.CGImage) return;
    unsigned char pixel[4] = {0};
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(pixel, 1, 1, 8, 4, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (!context) return;
    CGContextSetInterpolationQuality(context, kCGInterpolationMedium);
    CGContextDrawImage(context, CGRectMake(0, 0, 1, 1), image.CGImage);
    CGContextRelease(context);
    sg_artTrack = key;
    sg_tint = tintOf(pixel[0], pixel[1], pixel[2]);
    sg_accent = accentOf(pixel[0], pixel[1], pixel[2]);
    sg_cover = coverJPEG(image.CGImage);
    static int logged;
    if (logged++ < 6) SGLog(@"live activity: cover of %@, %lu bytes", key, (unsigned long)sg_cover.length);
}

// [diag:la-life] Why a card outlives the lock-screen player (issue #21): the app's state changes with the player's,
// the time iOS still gives in the background, and the last tick a process made, kept in a file the next launch reads,
// so a process frozen or killed while paused says when it stopped. Only while Bug mark is on.
static NSString *appStateName(UIApplicationState state) {
    return state == UIApplicationStateActive ? @"active" : state == UIApplicationStateInactive ? @"inactive" : @"background";
}

static NSURL *lifeFile(void) {
    NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
    return [caches URLByAppendingPathComponent:@"spotifyglass-la-life.plist"];
}

static NSString *backgroundTime(void) {
    NSTimeInterval left = UIApplication.sharedApplication.backgroundTimeRemaining;
    return left > 24 * 60 * 60 ? @"unlimited" : [NSString stringWithFormat:@"%.0f s", left];
}

static void logLife(NSString *what, BOOL paused) API_AVAILABLE(ios(17.0)) {
    if (!SGHidden(@"spotifyglass.bugmark")) return;
    [SGLiveActivityBridge watchStates];
    SGLog(@"[diag:la-life] %@: app %@, %@, card %@, background time %@", what,
          appStateName(UIApplication.sharedApplication.applicationState), paused ? @"paused" : @"playing",
          SGLiveActivityBridge.lifeDescription, backgroundTime());
}

// Every tick watches the pause; in the background the tick is also written down, at most every 5 s.
static void noteTick(BOOL paused) API_AVAILABLE(ios(17.0)) {
    if (!SGHidden(@"spotifyglass.bugmark")) return;
    static int lastPaused = -1;
    UIApplicationState app = UIApplication.sharedApplication.applicationState;
    if (lastPaused != (int)paused) {
        if (lastPaused >= 0) logLife(paused ? @"paused" : @"playing", paused);
        lastPaused = paused;
    }
    static NSDate *written;
    if (app != UIApplicationStateBackground || (written && -written.timeIntervalSinceNow < 5)) return;
    written = [NSDate date];
    NSDictionary *tickInfo = @{@"t" : @(written.timeIntervalSince1970), @"paused" : @(paused), @"showing" : @(SGLiveActivityBridge.isShowing),
                               @"app" : appStateName(app), @"left" : backgroundTime()};
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:tickInfo format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    [data writeToURL:lifeFile() atomically:YES];
}

// Back in front in the same process: when it last ticked in the background, so a gap in the log reads as the time
// iOS held it suspended (A6, 5 Dec: 4 minutes with no line, the card said to be showing and not seen).
static void logLastTick(void) API_AVAILABLE(ios(17.0)) {
    if (!SGHidden(@"spotifyglass.bugmark")) return;
    NSData *data = [NSData dataWithContentsOfURL:lifeFile()];
    NSDictionary *last = data ? [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:nil] : nil;
    if (![last isKindOfClass:NSDictionary.class]) {
        SGLog(@"[diag:la-life] no background tick written since launch");
        return;
    }
    NSDate *at = [NSDate dateWithTimeIntervalSince1970:[last[@"t"] doubleValue]];
    NSDateFormatter *format = [NSDateFormatter new];
    format.dateFormat = @"HH:mm:ss";
    SGLog(@"[diag:la-life] last background tick at %@ (%.0f s ago): %@, card %@, background time %@", [format stringFromDate:at],
          -at.timeIntervalSinceNow, [last[@"paused"] boolValue] ? @"paused" : @"playing", [last[@"showing"] boolValue] ? @"showing" : @"none",
          last[@"left"]);
}

// At launch: what the last process wrote before it stopped, then the file goes.
static void readLastLife(void) API_AVAILABLE(ios(17.0)) {
    NSURL *file = lifeFile();
    NSData *data = [NSData dataWithContentsOfURL:file];
    if (!data) return;
    [NSFileManager.defaultManager removeItemAtURL:file error:nil];
    if (!SGHidden(@"spotifyglass.bugmark")) return;
    NSDictionary *last = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:nil];
    if (![last isKindOfClass:NSDictionary.class]) return;
    NSDate *at = [NSDate dateWithTimeIntervalSince1970:[last[@"t"] doubleValue]];
    NSDateFormatter *format = [NSDateFormatter new];
    format.dateFormat = @"HH:mm:ss";
    SGLog(@"[diag:la-life] last process's last background tick at %@ (%.0f s before this launch): %@, card %@, app %@, background time %@; "
          @"this launch: app %@, card %@", [format stringFromDate:at], -at.timeIntervalSinceNow,
          [last[@"paused"] boolValue] ? @"paused" : @"playing", [last[@"showing"] boolValue] ? @"showing" : @"none", last[@"app"],
          last[@"left"], appStateName(UIApplication.sharedApplication.applicationState),
          SGLiveActivityBridge.lifeDescription);
}

static void cancelPauseEnd(NSString *reason) API_AVAILABLE(ios(17.0)) {
    BOOL active = sg_pauseTask != UIBackgroundTaskInvalid || sg_pausedInBgSince != nil || sg_pauseEnding;
    sg_pausedInBgSince = nil;
    sg_pauseEnding = NO;
    sg_pauseTaskGen++;
    UIBackgroundTaskIdentifier task = sg_pauseTask;
    sg_pauseTask = UIBackgroundTaskInvalid;
    if (task != UIBackgroundTaskInvalid) {
        [UIApplication.sharedApplication endBackgroundTask:task];
    }
    if (active && SGHidden(@"spotifyglass.bugmark")) {
        SGLog(@"[diag:la-life] pause-end cancelled (%@), card %@", reason, SGLiveActivityBridge.lifeDescription);
    }
}

static void firePauseEndAsync(NSString *reason) API_AVAILABLE(ios(17.0)) {
    sg_pauseEnding = YES;
    NSUInteger gen = sg_pauseTaskGen;
    // Always logged: the card going is what the owner sees, Bug mark or not.
    NSTimeInterval pausedFor = sg_pausedInBgSince ? -sg_pausedInBgSince.timeIntervalSinceNow : 0;
    SGLog(@"live activity: ending it, paused in the background (%@, paused %.0f s, left %@), card %@",
          reason, pausedFor, backgroundTime(), SGLiveActivityBridge.lifeDescription);
    sg_shown = nil;
    sg_shownFields = nil;
    sg_noneAt = [NSDate date];
    [SGLiveActivityBridge endWithCompletion:^{
        if (SGHidden(@"spotifyglass.bugmark")) {
            SGLog(@"[diag:la-life] pause-end done: card %@", SGLiveActivityBridge.lifeDescription);
        }
        if (gen != sg_pauseTaskGen) return;
        sg_pauseEnding = NO;
        sg_pausedInBgSince = nil;
        UIBackgroundTaskIdentifier task = sg_pauseTask;
        sg_pauseTask = UIBackgroundTaskInvalid;
        if (task != UIBackgroundTaskInvalid) {
            [UIApplication.sharedApplication endBackgroundTask:task];
        }
    }];
}

// Ends a live card just before iOS suspends Spotify while idle in the background (issue #21), keeping short
// pauses (< ~22 s) alive, and a call that cut into playback (interruptionHolds).
static void updatePauseEnd(BOOL idle) API_AVAILABLE(ios(17.0)) {
    if (idle && sg_interruptedSince) sg_interruptionPauseSeen = YES;
    if (!idle || !isInBackground()) {
        // Playing again, after the interruption's pause, is its end too, should iOS not say so.
        if (!idle && sg_interruptionPauseSeen) sg_interruptedSince = nil;
        cancelPauseEnd(!idle ? @"resumed" : @"foreground");
        return;
    }
    if (sg_pauseEnding) return;
    // Paused by a call: the card is not ended. A background task already armed is left to run out (its expiration
    // skips the end too), so the paused state still reaches the card before iOS suspends Spotify; none is armed.
    if (interruptionHolds()) return;
    if (sg_noneAt && -sg_noneAt.timeIntervalSinceNow < kNoneBackoff) return;
    if (!SGLiveActivityBridge.isShowing) {
        sg_noneAt = [NSDate date];
        cancelPauseEnd(@"none showing");
        return;
    }
    sg_noneAt = nil;
    if (!sg_pausedInBgSince) sg_pausedInBgSince = [NSDate date];
    if (sg_pauseTask == UIBackgroundTaskInvalid) {
        NSUInteger gen = ++sg_pauseTaskGen;
        UIBackgroundTaskIdentifier task = [UIApplication.sharedApplication beginBackgroundTaskWithName:@"VitrineLiveActivityPauseEnd"
                                                                                     expirationHandler:^{
            if (gen == sg_pauseTaskGen && isInBackground() && !interruptionHolds()) {
                sg_pauseEnding = YES;
                NSTimeInterval pausedFor = sg_pausedInBgSince ? -sg_pausedInBgSince.timeIntervalSinceNow : 0;
                SGLog(@"live activity: ending it, the background time ran out (paused %.0f s), card %@",
                      pausedFor, SGLiveActivityBridge.lifeDescription);
                [SGLiveActivityBridge endBeforeSuspend];
                sg_shown = nil;
                sg_shownFields = nil;
                sg_noneAt = [NSDate date];
                if (SGHidden(@"spotifyglass.bugmark")) {
                    SGLog(@"[diag:la-life] pause-end expiration done: card %@", SGLiveActivityBridge.lifeDescription);
                }
            }
            if (gen == sg_pauseTaskGen) {
                sg_pauseTaskGen++;
                sg_pauseEnding = NO;
                sg_pausedInBgSince = nil;
                UIBackgroundTaskIdentifier endingTask = sg_pauseTask;
                sg_pauseTask = UIBackgroundTaskInvalid;
                if (endingTask != UIBackgroundTaskInvalid) {
                    [UIApplication.sharedApplication endBackgroundTask:endingTask];
                }
            }
        }];
        if (task == UIBackgroundTaskInvalid) {
            // iOS refused a background task while already idle in the background: end now rather than spin.
            firePauseEndAsync(@"no bg task");
            return;
        }
        sg_pauseTask = task;
        if (SGHidden(@"spotifyglass.bugmark")) {
            SGLog(@"[diag:la-life] pause-end armed (left %@), card %@", backgroundTime(), SGLiveActivityBridge.lifeDescription);
        }
    }
    NSTimeInterval left = UIApplication.sharedApplication.backgroundTimeRemaining;
    NSTimeInterval pausedFor = -sg_pausedInBgSince.timeIntervalSinceNow;
    BOOL lowBgTime = left < 24 * 60 * 60 && left <= kPauseEndMargin;
    if (lowBgTime || pausedFor >= kPausedIdleEnd) {
        firePauseEndAsync(lowBgTime ? @"low bg time" : @"idle timeout");
    }
}

// The repeat mode and the URIs of the tracks up next that the queue and panel views show, as one string; @"" in the
// lyrics view, which shows neither.
static NSString *queueMark(SPTPlayerState *state) {
    if (SGInt(SGKeyLiveActivityView, SGLiveActivityLyrics) == SGLiveActivityLyrics) return @"";
    NSMutableString *mark = [NSMutableString stringWithFormat:@"%ld", (long)repeatModeOf(state.options)];
    for (SPTPlayerTrack *track in upNext(state, MAX(kUpNextQueue, kUpNextPanel))) [mark appendFormat:@"\n%@", uriOf(track)];
    return mark;
}

// Whether the cover is still to be read for the track playing: looked for each kLooseTick, for kStartRetry at most a
// track, so a track whose cover never comes (no artwork, no URI) does not keep waking the phone.
static BOOL awaitingCover(void) {
    static NSString *track;
    static CFAbsoluteTime since;
    NSString *playing = artKey(songPlayer().state);
    if (playing == sg_artTrack || [playing isEqualToString:sg_artTrack]) return NO;
    if (!(playing == track || [playing isEqualToString:track])) {
        track = playing;
        since = CFAbsoluteTimeGetCurrent();
    }
    return CFAbsoluteTimeGetCurrent() - since < kStartRetry;
}

// The next tick, `changeMs` of the song from now at the lyrics' next change, at the sleep timer's end, within
// kLooseTick while the app is in front, the cover is awaited or a background pause-end countdown is active,
// and kAgeCheck at most.
static void arm(NSInteger changeMs) API_AVAILABLE(ios(17.0)) {
    if (!sg_timer) return;
    SPTPlayerState *state = SGPlayerState();
    double speed = state.playbackSpeed > 0 ? state.playbackSpeed : 1;
    NSTimeInterval wait = kAgeCheck;
    NSTimeInterval sleepIn = SGSleepTimerEnd().timeIntervalSinceNow;
    if (sleepIn > 0) wait = MIN(wait, sleepIn + 0.5);
    if (sg_queuedUntil) {
        NSTimeInterval queuedIn = sg_queuedUntil.timeIntervalSinceNow;
        if (queuedIn > 0) wait = MIN(wait, queuedIn + 0.05);
    }
    BOOL front = UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
    if (front || awaitingCover() || sg_pauseTask != UIBackgroundTaskInvalid) wait = MIN(wait, kLooseTick);
    if (sg_emptySince) wait = MIN(wait, MAX(0, kEmptyFor + sg_emptySince.timeIntervalSinceNow));
    // A ms on, past the truncation of the position; the line is the one wake that has to be on time.
    NSTimeInterval line = changeMs > 0 ? (changeMs + 1) / 1000.0 / speed : -1;
    BOOL exact = line > 0 && line < wait;
    if (exact) wait = line;
    sg_armedMs = songMs();
    sg_armedSpeed = speed;
    sg_armedAt = CFAbsoluteTimeGetCurrent();
    sg_armedQueue = queueMark(state);
    dispatch_source_set_timer(sg_timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), DISPATCH_TIME_FOREVER,
                              (uint64_t)((exact ? 0.05 : wait / 10) * NSEC_PER_SEC));
}

// The player has no track: the card would keep the last song up. Only one sent by this launch ends: before that the
// player's track is not in yet, and a card left from the launch before waits for it.
static void endWhenEmpty(void) API_AVAILABLE(ios(17.0)) {
    if (!sg_shown) return;
    NSTimeInterval empty = -sg_emptySince.timeIntervalSinceNow;
    // Well past the tick arm() set for it, Spotify was suspended meanwhile and may be waking to play: counted again.
    if (!sg_emptySince || empty > kEmptyFor + kEmptyLate) {
        sg_emptySince = [NSDate date];
        return;
    }
    if (empty < kEmptyFor) return;
    [SGLiveActivityBridge end];
    SGLog(@"live activity: ended, nothing playing for %.0f s", kEmptyFor);
    sg_shown = nil;
    sg_shownFields = nil;
    sg_lastStart = nil;
    sg_emptySince = nil;
}

// Answers the song ms until the lyrics' line can next change, -1 for none.
static NSInteger update(void) API_AVAILABLE(ios(17.0)) {
    NSInteger changeMs = -1;
    id<SPTPlayer> player = songPlayer();
    SPTPlayerState *state = SGPlayerVoiceShown(player.state);
    SPTPlayerTrack *track = state.track;
    BOOL paused = !state || state.isPaused;
    BOOL playing = state && state.isPlaying && !paused;
    sg_lastTickPlaying = playing;
    updatePauseEnd(!playing);
    // Not without a state, or with a track whose title is still to come: neither says that nothing plays.
    if (state && !track) {
        endWhenEmpty();
        return changeMs;
    }
    sg_emptySince = nil;
    if (!track.trackTitle.length) return changeMs;
    NSString *trackID = SGKaraokePlayingTrack();

    NSInteger view = SGInt(SGKeyLiveActivityView, SGLiveActivityLyrics);
    if (playing) {
        sg_allowPausedStart = NO;
        sg_waitAskedAt = nil;
    }
    noteTick(paused);
    // send() would send nothing yet, so nothing is worked out for it.
    // The lyrics are still asked for, so they are there when it sends again.
    if (sg_pauseEnding || heldBack()) {
        if (view == SGLiveActivityLyrics && !SGKaraokeLinesForTrack(trackID)) SGKaraokeRequestLyrics(trackID);
        return changeMs;
    }
    BOOL forceSend = maintenanceNeeded(playing);
    NSString *line = @"", *next = @"", *translation = nil;
    BOOL noLyrics = NO;
    if (view == SGLiveActivityLyrics) line = lyricsLine(trackID, &next, &translation, &noLyrics, &changeMs);
    if (!SGFlag(SGKeyLiveActivityTranslation, NO)) translation = nil;
    NSInteger textSize = view == SGLiveActivityLyrics ? SGInt(SGKeyLiveActivityTextSize, SGLiveActivityTextMedium) : SGLiveActivityTextMedium;
    NSInteger alignment = SGInt(SGKeyLiveActivityAlignment, SGLiveActivityAlignCenter);
    NSInteger withoutLyrics = SGInt(SGKeyLiveActivityWithoutLyrics, SGLiveActivityWithoutLyricsNote);
    readArtwork(state);
    NSString *tint = sg_tint;
    // Artwork off: no cover anywhere, the Dynamic Island's note in its place; the color is still the cover's.
    NSData *cover = SGEnabled(SGKeyLiveActivityArtwork) ? sg_cover : nil;
    NSInteger colors = SGInt(SGKeyLiveActivityColors, SGLiveActivityColorsSpotify);
    NSString *accent = SGLiveActivityAccentHex(colors, sg_accent);
    BOOL progressBar = SGEnabled(SGKeyLiveActivityProgressBar);
    // The bar runs by itself from where the track started; paused, it holds at the share played.
    double duration = [state respondsToSelector:@selector(duration)] ? state.duration : 0;
    NSInteger position = songMs();
    NSDate *trackStart = nil, *trackEnd = nil;
    NSNumber *pausedAt = nil;
    static NSDate *sentStart;
    if (duration > 0 && position >= 0) {
        // The bar runs by the clock, so at another speed the track's times are scaled to it: the start then stays
        // where it is as the track plays, and is not sent again every few seconds.
        double played = position / 1000.0, speed = state.playbackSpeed > 0 ? state.playbackSpeed : 1;
        trackStart = [NSDate dateWithTimeIntervalSinceNow:-played / speed];
        trackStart = [NSDate dateWithTimeIntervalSince1970:round(trackStart.timeIntervalSince1970)];
        // Playing, the start only moves on a seek or a new track; paused, it creeps on with the clock and
        // the bar is drawn from pausedAt, so it is left out of what tells a new state.
        if (paused) pausedAt = @(MIN(1, played / duration));
        else if (sentStart && fabs([trackStart timeIntervalSinceDate:sentStart]) < kStartSlack) trackStart = sentStart;
        else sentStart = trackStart;
        trackEnd = [trackStart dateByAddingTimeInterval:duration / speed];
    }

    NSMutableArray<NSString *> *titles = [NSMutableArray array], *artists = [NSMutableArray array], *uris = [NSMutableArray array];
    if (view != SGLiveActivityLyrics) {
        NSUInteger limit = view == SGLiveActivityQueue ? kUpNextQueue : kUpNextPanel;
        for (SPTPlayerTrack *upcoming in upNext(state, limit)) {
            [titles addObject:upcoming.trackTitle];
            [artists addObject:upcoming.artistName ?: @""];
            [uris addObject:cardURI(upcoming, uris)];
        }
    }

    BOOL panel = view == SGLiveActivityPanel, strip = view == SGLiveActivityStrip;
    // Every view sends the track, which Apple Watch and CarPlay show beside the cover.
    NSString *title = track.trackTitle ?: @"", *artist = track.artistName ?: @"";
    BOOL shuffle = panel && state.options.shufflingContext;
    NSInteger repeatMode = panel || strip ? repeatModeOf(state.options) : 0;
    // The modes Spotify refuses now (radio, autoplay): the card draws their buttons dimmed, as Spotify's go grey.
    NSArray *lockReasons = nil;
    SGPlayerModes locked = panel || strip ? SGPlayerRefusedModes(state, &lockReasons) : 0;
    if (panel || strip) {
        static NSString *toldLocks;
        NSString *now = [NSString stringWithFormat:@"refused %lu, reasons shuffle %@, repeat context %@, repeat track %@, provider %@",
                         (unsigned long)locked, lockReasons[0], lockReasons[1], lockReasons[2], providerOf(track) ?: @"-"];
        now = [[now componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@" "];
        if (![now isEqualToString:toldLocks]) {
            toldLocks = now;
            SGLog(@"[diag:la-repeat] %@", now);
        }
    }
    if (sg_repeatAsked >= 0) {
        if (repeatMode == sg_repeatAsked || -sg_repeatAskedAt.timeIntervalSinceNow > kRepeatHold) {
            if (repeatMode != sg_repeatAsked) SGLog(@"live activity: repeat %ld asked, the player still says %ld", (long)sg_repeatAsked, (long)repeatMode);
            sg_repeatAsked = -1;
        } else if (panel || strip) {
            repeatMode = sg_repeatAsked;
        }
    }
    NSNumber *liked = strip ? likedState(track) : nil;
    NSString *contextURI = nil, *contextName = nil, *contextKind = nil;
    if (strip) {
        contextOf(state, track, &contextURI, &contextName, &contextKind);
        // What the strip shows, logged when it moves, so the log says how long a tap or a new track took to reach it.
        static NSString *told;
        NSString *now = [NSString stringWithFormat:@"repeat %ld, liked %@, %@ [%@] (%@) from context %@, provider %@", (long)repeatMode,
                         liked ? liked.stringValue : @"unknown", contextName ?: @"no link", contextKind ?: @"-", contextURI ?: @"-", SGURIString(state.contextURI), providerOf(track) ?: @"-"];
        if (![now isEqualToString:told]) {
            told = now;
            SGLog(@"live activity: strip shows %@", now);
        }
    }
    BOOL queued = NO;
    if (sg_queuedUntil) {
        if (strip && [uriOf(track) isEqualToString:sg_queuedTrack] && sg_queuedUntil.timeIntervalSinceNow > 0) {
            queued = YES;
        } else {
            sg_queuedUntil = nil;
            sg_queuedTrack = nil;
        }
    }
    NSInteger tab = panel ? sg_tab : 0;
    SGSleepTimerMode sleepMode = SGSleepTimerCurrentMode();
    NSDate *sleepEnd = SGSleepTimerEnd();
    // Whether the timer waits for the chapter's end, nil when none plays. Read for the timer page, which offers it.
    NSNumber *chapterTimer = sleepMode == SGSleepTimerEndOfChapter ? @YES : nil;
    if (!chapterTimer && panel && tab == SGLiveActivityTabTimer) {
        SGPodcastChaptersPrefetch(SGURIString(track.URI));
        if (SGPodcastChapterAt(state, position)) chapterTimer = @NO;
    }

    // The fields as read, before the string below is built from them: equal fields give an equal string, which
    // send would set aside, so the string and its two dozen pieces are built only once a field moved (or after
    // foreground return / renewal). The string stays what send compares, as two fields with a line break between
    // them could read as one. The small numbers are tagged pointers, so this is one array a tick.
    NSArray *fields = @[@(view), @(paused), line, next, @(tab), title, artist, @(shuffle), @(repeatMode),
        @((long long)sleepEnd.timeIntervalSince1970), @(sleepMode), tint ?: @"", translation ?: @"",
        paused ? @0 : @((long long)trackStart.timeIntervalSince1970), paused ? @0 : @((long long)trackEnd.timeIntervalSince1970),
        paused ? @(round(pausedAt.doubleValue * 100)) : @0,
        cover ? sg_artTrack : @"", @(textSize), @(alignment), @(noLyrics), @(withoutLyrics), @(colors), accent ?: @"", @(progressBar),
        liked ?: @-1, contextURI ?: @"", contextName ?: @"", contextKind ?: @"", @(locked), @(queued), chapterTimer ?: @"", titles, artists, uris];
    if (!forceSend && [fields isEqualToArray:sg_shownFields]) return changeMs;

    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithObjects:@(view).stringValue, paused ? @"1" : @"0", line, next,
        @(tab).stringValue, title, artist, shuffle ? @"1" : @"0", @(repeatMode).stringValue,
        @((long long)sleepEnd.timeIntervalSince1970).stringValue, @(sleepMode).stringValue, tint ?: @"", translation ?: @"",
        paused ? @"" : @((long long)trackStart.timeIntervalSince1970).stringValue,
        paused ? @"" : @((long long)trackEnd.timeIntervalSince1970).stringValue, paused ? @(round(pausedAt.doubleValue * 100)).stringValue : @"",
        cover ? sg_artTrack : @"", @(textSize).stringValue, @(alignment).stringValue, noLyrics ? @"1" : @"0",
        @(withoutLyrics).stringValue, @(colors).stringValue, accent ?: @"", progressBar ? @"1" : @"0",
        liked ? liked.stringValue : @"", contextURI ?: @"", contextName ?: @"", contextKind ?: @"", @(locked).stringValue,
        queued ? @"1" : @"0", chapterTimer.stringValue ?: @"", nil];
    for (NSUInteger i = 0; i < titles.count; i++) [parts addObject:[NSString stringWithFormat:@"%@\t%@\t%@", titles[i], artists[i], uris[i]]];
    send([parts componentsJoinedByString:@"\n"], fields, playing, forceSend, ^BOOL(NSString *showing) {
        return [SGLiveActivityBridge showWithView:view paused:paused line:line nextLine:next titles:titles artists:artists uris:uris
                                        tab:tab title:title artist:artist shuffle:shuffle repeatMode:repeatMode
                                   timerEnd:sleepEnd timerEndOfTrack:sleepMode == SGSleepTimerEndOfTrack
                            timerEndOfAlbum:sleepMode == SGSleepTimerEndOfAlbum
                          timerEndOfChapter:chapterTimer
                                       tint:tint trackStart:trackStart trackEnd:trackEnd pausedAt:pausedAt translation:translation
                                      cover:cover textSize:textSize alignment:alignment noLyrics:noLyrics
                              withoutLyrics:withoutLyrics colors:colors accent:accent progressBar:progressBar
                                      liked:liked contextURI:contextURI contextName:contextName contextKind:contextKind locked:locked queued:queued showing:showing];
    });
    return changeMs;
}

static void tick(void) API_AVAILABLE(ios(17.0)) {
    if (sg_timer) arm(update());
}

// Main thread. A tick on the next pass, one however many events ask: a pause or a new track is both a report that
// strays and a change, and a batch translation posts once a chunk.
static void tickSoon(void) API_AVAILABLE(ios(17.0)) {
    static BOOL pending;
    if (pending) return;
    pending = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        pending = NO;
        tick();
    });
}

static NSInteger (*sg_modAccent)(void);

void SGLiveActivitySetModAccent(NSInteger (*rgb)(void)) {
    sg_modAccent = rgb;
}

NSString *SGLiveActivityAccentHex(NSInteger colors, NSString *cover) {
    NSInteger rgb;
    switch (SGInt(SGKeyLiveActivityAccent, SGLiveActivityAccentAuto)) {
        case SGLiveActivityAccentSpotify: rgb = SGSpotifyGreen; break;
        // Unread, the widget's own: Colors' accent.
        case SGLiveActivityAccentCover: return cover;
        case SGLiveActivityAccentWhite: rgb = 0xFFFFFF; break;
        case SGLiveActivityAccentMod: rgb = sg_modAccent ? sg_modAccent() : SGSpotifyGreen; break;
        case SGLiveActivityAccentCustom: rgb = SGInt(SGKeyLiveActivityAccentColor, SGSpotifyGreen); break;
        default: return colors == SGLiveActivityColorsArtwork ? cover : nil;
    }
    if (rgb < 0 || rgb > 0xFFFFFF) rgb = SGSpotifyGreen;
    return [NSString stringWithFormat:@"%06lX", (long)rgb];
}

// A tap on a track up next: skips ahead to it, found again in case the queue moved since the card
// was drawn (trackAskedFor). NO while nothing is up next, as at a launch in the background.
static BOOL playQueued(NSString *uri) {
    id<SPTPlayer> player = songPlayer();
    NSArray<SPTPlayerTrack *> *tracks = upNext(player.state, NSUIntegerMax);
    if (!tracks.count) return NO;
    SPTPlayerTrack *target = trackAskedFor(uri, tracks);
    if (!target || ![player respondsToSelector:@selector(skipToNextTrackWithOptions:track:)]) {
        SGLog(@"live activity: cannot play %@ (in the queue: %@, player %@)", uri, target ? @"yes" : @"no", player ? NSStringFromClass([player class]) : @"nil");
        return YES;
    }
    id result = [player skipToNextTrackWithOptions:nil track:target];
    SGLog(@"live activity: play %@ -> %@", uri, result);
    return YES;
}

// A tap on a mode Spotify refuses now: nothing is sent, and the card is drawn again so a button the system lit on
// the tap goes back to what plays.
static void refused(NSString *action) {
    SGLog(@"live activity: %@ not sent, Spotify refuses it here", action);
    sg_shown = nil;
    sg_shownFields = nil;
}

// A tap in the control menu, one of SGLiveActivityActionIntent's actions.
static void runAction(NSString *action) {
    id<SPTPlayer> player = songPlayer();
    SPTPlayerState *state = player.state ?: SGPlayerState();
    NSArray<NSString *> *parts = [action componentsSeparatedByString:@":"];
    NSString *name = parts.firstObject, *value = parts.count > 1 ? parts[1] : @"";
    id result = nil;
    if ([name isEqualToString:@"tab"]) {
        sg_tab = MAX(SGLiveActivityTabControls, MIN(SGLiveActivityTabTimer, value.integerValue));
    } else if ([name isEqualToString:@"toggle"]) {
        result = state.isPaused ? [player resume:nil] : [player pause:nil];
    } else if ([name isEqualToString:@"previous"]) {
        result = [player skipToPreviousTrackWithOptions:nil];
    } else if ([name isEqualToString:@"next"]) {
        result = [player skipToNextTrackWithOptions:nil];
    } else if ([name isEqualToString:@"shuffle"]) {
        if (SGPlayerRefusedModes(state, NULL) & SGPlayerModeShuffle) { refused(action); return; }
        result = [player setShufflingContext:!state.options.shufflingContext];
    } else if ([name isEqualToString:@"repeat"] && value.length) {
        // The strip's: one button a mode, so a tap sets that mode whatever the card showed when it was tapped.
        NSInteger mode = MAX(0, MIN(2, value.integerValue));
        if (SGPlayerRefusedModes(state, NULL) & SGRepeatModesToggled(state.options, mode)) { refused(action); return; }
        sg_repeatAsked = mode;
        sg_repeatAskedAt = [NSDate date];
        switch (mode) {
            case 0:
                [player setRepeatingTrack:NO];
                result = [player setRepeatingContext:NO];
                break;
            case 1:
                [player setRepeatingTrack:NO];
                result = [player setRepeatingContext:YES];
                break;
            default:
                [player setRepeatingContext:YES];
                result = [player setRepeatingTrack:YES];
        }
    } else if ([name isEqualToString:@"queue"]) {
        SPTPlayerTrack *current = state.track;
        NSString *uri = uriOf(current);
        if (![uri hasPrefix:@"spotify:track:"] && ![uri hasPrefix:@"spotify:episode:"]) {
            refused(action);
            return;
        }
        if (sg_queuedUntil && [uri isEqualToString:sg_queuedTrack] && sg_queuedUntil.timeIntervalSinceNow > 0) {
            SGLog(@"live activity: queue, %@ queued moments ago", uri);
            return;
        }
        id mainPlayer = SGPlayer();
        id queuePlayer = [mainPlayer respondsToSelector:@selector(addToQueue:)] ? mainPlayer : player;
        if (![queuePlayer respondsToSelector:@selector(addToQueue:)]) {
            refused(action);
            return;
        }
        Class trackClass = NSClassFromString(@"SPTPlayerTrack");
        NSURL *trackURL = [NSURL URLWithString:uri];
        SPTPlayerTrack *item = (trackURL && [trackClass respondsToSelector:@selector(trackWithURI:andUID:)])
            ? [trackClass trackWithURI:trackURL andUID:nil]
            : nil;
        if (!item) item = current;
        if (!item) {
            refused(action);
            return;
        }
        result = [(id<SGLiveActivityQueuePlayer>)queuePlayer addToQueue:item];
        sg_queuedTrack = [uri copy];
        sg_queuedUntil = [NSDate dateWithTimeIntervalSinceNow:kQueueHold];
    } else if ([name isEqualToString:@"like"]) {
        // The strip's heart adds and never takes out: on a track already liked, the tap does nothing.
        NSString *uri = uriOf(state.track);
        if (sg_liked.boolValue && [uri isEqualToString:sg_likedTrack]) {
            SGLog(@"live activity: like, %@ is liked already", uri);
            return;
        }
        if (!SGLikePlayingTrack()) {
            SGLog(@"live activity: like, not sent for %@", uri);
            return;
        }
        sg_likedTrack = uri;
        sg_liked = @YES;
        sg_likedAskedAt = [NSDate date];
        sg_likedTurn++;
    } else if ([name isEqualToString:@"repeat"]) {
        // Off, then the playlist or album, then the track, then off again, the way Spotify's button goes.
        NSInteger from = sg_repeatAsked >= 0 ? sg_repeatAsked : repeatModeOf(state.options);
        if (SGPlayerRefusedModes(state, NULL) & SGRepeatModesToggled(state.options, (from + 1) % 3)) { refused(action); return; }
        sg_repeatAsked = (from + 1) % 3;
        sg_repeatAskedAt = [NSDate date];
        switch (from) {
            case 0: result = [player setRepeatingContext:YES]; break;
            case 1: result = [player setRepeatingTrack:YES]; break;
            default:
                [player setRepeatingContext:NO];
                result = [player setRepeatingTrack:NO];
        }
    } else if ([name isEqualToString:@"timer"]) {
        BOOL valid = [value isEqualToString:@"cancel"] || [value isEqualToString:@"track"]
            || [value isEqualToString:@"album"] || [value isEqualToString:@"chapter"]
            || [value isEqualToString:@"add"] || value.integerValue > 0;
        if (!valid) {
            SGLog(@"live activity: unknown timer value %@", value);
            return;
        }
        SPTSleepTimer *native = [state respondsToSelector:@selector(sleepTimer)] ? state.sleepTimer : nil;
        if ([native respondsToSelector:@selector(type)] && native.type != 0 &&
            [player respondsToSelector:@selector(setSleepTimer:durationSeconds:options:loggingParams:)]) {
            SGSleepTimerNoteNativeCleared();
            @try {
                [(id<SGPlayerSleepTimerControl>)player setSleepTimer:0 durationSeconds:nil options:nil loggingParams:nil];
            } @catch (__unused NSException *e) {}
        }
        if ([value isEqualToString:@"cancel"]) SGSetSleepTimer(SGSleepTimerOff, 0);
        else if ([value isEqualToString:@"track"]) SGSetSleepTimer(SGSleepTimerEndOfTrack, 0);
        else if ([value isEqualToString:@"album"]) SGSetSleepTimer(SGSleepTimerEndOfAlbum, 0);
        else if ([value isEqualToString:@"chapter"]) {
            NSString *trackURI = SGURIString(state.track.URI);
            BOOL isEpisode = [trackURI hasPrefix:@"spotify:episode:"];
            if (SGPodcastChapterAt(state, songMs()) || (isEpisode && !SGPodcastChaptersForURI(trackURI) && !SGPodcastChaptersFailedForURI(trackURI))) {
                SGSetSleepTimer(SGSleepTimerEndOfChapter, 0);
            } else {
                SGSetSleepTimer(SGSleepTimerEndOfTrack, 0);
            }
        }
        else if ([value isEqualToString:@"add"]) SGSleepTimerAdd(15 * 60);
        else SGSetSleepTimer(SGSleepTimerAtTime, value.integerValue * 60);
    } else {
        SGLog(@"live activity: unknown action %@", action);
        return;
    }
    SGLog(@"live activity: %@ -> %@", action, result);
}

// What a shortcut set the sleep timer to, for Siri to say.
static NSString *sleepTimerText(void) {
    SPTPlayerState *state = songPlayer().state ?: SGPlayerState();
    BOOL isEpisode = [SGURIString(state.track.URI) hasPrefix:@"spotify:episode:"];
    BOOL isPodcast = isEpisode || [SGURIString(state.contextURI) hasPrefix:@"spotify:show:"];
    switch (SGSleepTimerCurrentMode()) {
        case SGSleepTimerEndOfTrack: return isEpisode ? @"Spotify will pause at the end of this episode." : @"Spotify will pause at the end of this track.";
        case SGSleepTimerEndOfAlbum: return isPodcast ? @"Spotify will pause at the end of this show or playlist." : @"Spotify will pause at the end of this album or playlist.";
        case SGSleepTimerEndOfChapter: return @"Spotify will pause at the end of this chapter.";
        case SGSleepTimerAtTime: {
            NSInteger minutes = lround(SGSleepTimerEnd().timeIntervalSinceNow / 60);
            return [NSString stringWithFormat:@"Spotify will pause in %ld minutes.", (long)minutes];
        }
        default: return @"The sleep timer is off.";
    }
}

// A shortcut's action, LiveActivityShared.swift's SGShortcutNotification: done, and answered in `reply`
// with "said" or "failed"; left unanswered while the player has no track, which a launch in the background
// takes a moment to load, and the intent asks again.
static void runShortcut(NSString *action, NSMutableDictionary *reply) API_AVAILABLE(ios(17.0)) {
    id<SPTPlayer> player = songPlayer();
    NSString *title = player.state.track.trackTitle;
    if ([action hasPrefix:@"dj:"]) {
        SGVitrineDJShortcut([action substringFromIndex:3], reply);
        if (reply.count) SGLog(@"shortcut: dj -> %@", reply[@"failed"] ? @"failed" : @"done");   // no words of the request's
        return;
    } else if ([action hasPrefix:@"sing:"]) {
        NSString *mode = [action substringFromIndex:5];
        BOOL on = [mode isEqualToString:@"toggle"] ? !SGSingOn() : [mode isEqualToString:@"on"];
        NSString *missing = on ? SGSingMissing() : nil;
        if (missing) {
            reply[@"failed"] = missing;
        } else {
            if (on != SGSingOn()) SGSetSingOn(on);
            reply[@"said"] = on ? @"Karaoke is on." : @"Karaoke is off.";
        }
    } else if (!title.length) {
        SGLog(@"shortcut: %@ waits for the player", action);
        return;
    } else if ([action isEqualToString:@"like"]) {
        // The like reads the shared player state and the collection platform, which a launch in the background
        // can reach after the player has a track: only what is surely no track fails, the rest waits.
        NSString *uri = SGURIString(SGPlayerState().track.URI);
        if (SGLikePlayingTrack()) {
            reply[@"said"] = [NSString stringWithFormat:@"Added %@ to Liked Songs.", title];
        } else if (uri.length && ![uri hasPrefix:@"spotify:track:"]) {
            reply[@"failed"] = @"What's playing can't be added to Liked Songs.";
        } else {
            SGLog(@"shortcut: like waits for the player state and the collection platform");
            return;
        }
    } else {
        runAction(action);
        tick();
        reply[@"said"] = [action hasPrefix:@"timer:"] ? sleepTimerText() : @"";
    }
    SGLog(@"shortcut: %@ -> %@", action, reply);
}

// Diagnostics for the strip's link: a tap on it should open Spotify with the page's spotify: URI, through the scene's
// openURLContexts while Spotify runs, or through the app delegate's openURL. Logged on the way through, nothing changed;
// only a page's URI, since other URLs (a sign-in's callback) can carry what the log should not.
static NSString *pageURL(NSURL *url) {
    NSString *text = url.absoluteString;
    return [text hasPrefix:@"spotify:"] && ![text containsString:@"?"] ? text : [NSString stringWithFormat:@"a %@: URL", url.scheme];
}

static void (*orig_sceneOpenURLs)(id, SEL, UIScene *, NSSet<UIOpenURLContext *> *);
static void sceneOpenURLs(id self, SEL _cmd, UIScene *scene, NSSet<UIOpenURLContext *> *contexts) {
    for (UIOpenURLContext *context in contexts) SGLog(@"live activity: Spotify opened with %@ (scene)", pageURL(context.URL));
    orig_sceneOpenURLs(self, _cmd, scene, contexts);
}

static BOOL (*orig_appOpenURL)(id, SEL, UIApplication *, NSURL *, NSDictionary *);
static BOOL appOpenURL(id self, SEL _cmd, UIApplication *app, NSURL *url, NSDictionary *options) {
    BOOL handled = orig_appOpenURL(self, _cmd, app, url, options);
    SGLog(@"live activity: Spotify opened with %@ (app delegate, handled %@)", pageURL(url), handled ? @"yes" : @"no");
    return handled;
}

static void watchOpenedURLs(void) {
    static BOOL watching;
    if (watching) return;
    UIApplication *app = UIApplication.sharedApplication;
    Class appDelegate = [app.delegate class];
    SEL appSelector = @selector(application:openURL:options:);
    if (appDelegate && class_getInstanceMethod(appDelegate, appSelector)) {
        MSHookMessageEx(appDelegate, appSelector, (IMP)appOpenURL, (IMP *)&orig_appOpenURL);
        watching = YES;
    }
    for (UIScene *scene in app.connectedScenes) {
        Class sceneDelegate = [scene.delegate class];
        SEL sceneSelector = @selector(scene:openURLContexts:);
        if (!sceneDelegate || !class_getInstanceMethod(sceneDelegate, sceneSelector)) continue;
        MSHookMessageEx(sceneDelegate, sceneSelector, (IMP)sceneOpenURLs, (IMP *)&orig_sceneOpenURLs);
        watching = YES;
        break;
    }
    SGLog(@"live activity: watching opened URLs on %@ and %@", appDelegate ? NSStringFromClass(appDelegate) : @"no app delegate",
          watching ? @"the scene delegate" : @"no scene delegate");
}

API_AVAILABLE(ios(17.0))
@interface SGLiveActivityWatcher : NSObject <SGPlayerStateObserver>
@end

@implementation SGLiveActivityWatcher
// A new track, a pause or play, the queue's shuffle: sent at once rather than at the next wake.
- (void)playerStateDidChange:(SPTPlayerState *)state {
    tickSoon();
}
// A seek, or a new speed, moves the lyrics' next change; a report where the song is where it was headed does not.
- (void)playerStateDidReport:(SPTPlayerState *)state {
    if (!sg_timer) return;
    // The queue or repeat moved, from CarPlay or another device: no change callback says so.
    if (![queueMark(state) isEqualToString:sg_armedQueue]) {
        tickSoon();
        return;
    }
    if (sg_armedMs < 0) return;
    double expected = sg_armedMs + (state.isPaused ? 0 : (CFAbsoluteTimeGetCurrent() - sg_armedAt) * 1000 * sg_armedSpeed);
    // As SGKaraokePositionMs reads it, from the state reported.
    double position = (state.isPaused ? state.positionAsOfTimestamp : state.position) * 1000;
    double speed = state.playbackSpeed > 0 ? state.playbackSpeed : 1;
    if (speed == sg_armedSpeed && fabs(position - expected) <= 500) return;
    // Buffering, the song stands still and every report strays: the tick when it plays again is enough.
    if ([state respondsToSelector:@selector(isBuffering)] && state.isBuffering) return;
    tickSoon();
}
@end

// Where an intent waits for its answer, nil for a post that is none of theirs: they post on main, with a string.
static NSMutableDictionary *replyIn(NSNotification *note) {
    id reply = note.userInfo[@"reply"];
    return NSThread.isMainThread && [note.object isKindOfClass:NSString.class] && [reply isKindOfClass:NSMutableDictionary.class] ? reply : nil;
}

BOOL SGLiveActivityOffInSettings(void) {
    if (@available(iOS 17.0, *)) return !SGLiveActivityBridge.canStart;
    return NO;
}

static void setLiveActivityEnabled(BOOL on, BOOL allowPausedStart) API_AVAILABLE(ios(17.0)) {
    cancelPauseEnd(on ? @"re-enabled" : @"disabled");
    sg_allowPausedStart = on && allowPausedStart;
    if (sg_timer) dispatch_source_cancel(sg_timer);
    sg_timer = nil;
    sg_shown = nil;
    sg_shownFields = nil;
    sg_lastStart = nil;
    sg_refusedAt = nil;
    sg_emptySince = nil;
    sg_noneAt = nil;
    sg_waitAskedAt = nil;
    sg_ageCheckedAt = nil;
    // A sleep timer runs on its own clock (SleepTimer.m) and stays set: the shortcut and the control set it
    // with the card off, and a card switched back on shows it from its first tick.
    if (!on) {
        [SGLiveActivityBridge end];
        SGLog(@"live activity: off");
        return;
    }
    static dispatch_once_t observing;
    dispatch_once(&observing, ^{
        static SGLiveActivityWatcher *watcher;
        watcher = [SGLiveActivityWatcher new];
        SGAddPlayerStateObserver(watcher);
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        // A translation comes in between wakes: shown at once. It posts from other threads.
        [center addObserverForName:SGLyricsTranslationsDidChangeNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            dispatch_async(dispatch_get_main_queue(), ^{ tickSoon(); });
        }];
        // A song with a speed of its own, whose bar runs at that one, and an output with a delay of its own.
        // And an episode's chapters, for the timer page.
        for (NSNotificationName name in @[SGPlayerSongSpeedDidChangeNotification, SGLyricsDelayDidChangeNotification, SGPodcastChaptersDidLoadNotification]) {
            [center addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
                dispatch_async(dispatch_get_main_queue(), ^{ tickSoon(); });
            }];
        }
        // The card's intents, answered as the shortcuts are (the %ctor): not while the player has no track.
        [center addObserverForName:@"SGLiveActivityPlay" object:nil queue:nil usingBlock:^(NSNotification *note) {
            NSMutableDictionary *reply = replyIn(note);
            if (reply && playQueued(note.object)) reply[@"said"] = @"";
        }];
        // The new state goes out at once rather than on the next tick, the card being slow enough to redraw.
        [center addObserverForName:@"SGLiveActivityAction" object:nil queue:nil usingBlock:^(NSNotification *note) {
            NSMutableDictionary *reply = replyIn(note);
            NSString *action = note.object;
            if (!reply || (![action hasPrefix:@"tab:"] && !songPlayer().state.track)) return;
            runAction(action);
            tick();
            reply[@"said"] = @"";
        }];
        // Posted on the audio session's thread: no queue, and on to main without waiting (the CoreThread deadlock).
        [center addObserverForName:AVAudioSessionInterruptionNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            NSUInteger type = [note.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue];
            // 1, AVAudioSessionInterruptionReasonAppWasSuspended: a late note that Spotify was suspended, no interruption.
            NSUInteger reason = [note.userInfo[AVAudioSessionInterruptionReasonKey] unsignedIntegerValue];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (type == AVAudioSessionInterruptionTypeBegan && reason != 1) {
                    if (!sg_interruptedSince) {
                        sg_interruptedSince = [NSDate date];
                        sg_interruptedWhilePlaying = sg_lastTickPlaying;
                        sg_interruptionPauseSeen = NO;
                        sg_interruptedByCall = NO;
                    }
                    SGLog(@"live activity: an audio interruption began (reason %lu, a call %@, was playing %@), card %@",
                          (unsigned long)reason, callGoingOn() ? @"yes" : @"no", sg_interruptedWhilePlaying ? @"yes" : @"no",
                          SGLiveActivityBridge.lifeDescription);
                } else if (type == AVAudioSessionInterruptionTypeEnded) {
                    NSTimeInterval lasted = sg_interruptedSince ? -sg_interruptedSince.timeIntervalSinceNow : 0;
                    sg_interruptedSince = nil;
                    SGLog(@"live activity: the audio interruption ended after %.0f s, card %@", lasted,
                          SGLiveActivityBridge.lifeDescription);
                    // No resume after it: the pause-end countdown starts now rather than at the next tick.
                    tick();
                }
            });
        }];
        // Swiped away while it plays, Spotify is told it is ending, and the card goes with it rather than
        // staying up frozen over other apps' activities. No queue, so the block runs before the notification
        // returns, and with it the process.
        for (NSNotificationName name in @[UIApplicationWillTerminateNotification, SGWillRestartNotification]) {
            [center addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *note) {
                SGLog(@"live activity: app ending");
                [SGLiveActivityBridge endBeforeExit];
            }];
        }
        // Posted on the main thread, like every app state change.
        [center addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            sg_enteringForeground = NO;
            sg_allowPausedStart = NO;
            if (!sg_timer) return;
            SPTPlayerState *state = SGPlayerState() ?: ((id<SPTPlayer>)SGKaraokePlayer()).state;
            BOOL paused = !state || state.isPaused;
            BOOL idle = !state || !state.isPlaying || paused;
            logLife(@"DidEnterBackgroundNotification", paused);
            updatePauseEnd(idle);
            arm(-1);
        }];
        [center addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            sg_enteringForeground = YES;
            cancelPauseEnd(@"will enter foreground");
            if (!sg_timer) return;
            SPTPlayerState *state = SGPlayerState() ?: ((id<SPTPlayer>)SGKaraokePlayer()).state;
            BOOL paused = !state || state.isPaused;
            logLife(@"WillEnterForegroundNotification", paused);
            logLastTick();
        }];
        [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            sg_enteringForeground = NO;
            cancelPauseEnd(@"did become active");
            if (!sg_timer) return;
            SPTPlayerState *state = SGPlayerState() ?: ((id<SPTPlayer>)SGKaraokePlayer()).state;
            BOOL paused = !state || state.isPaused;
            logLife(@"DidBecomeActiveNotification", paused);
            sg_shown = nil;
            sg_shownFields = nil;
            sg_noneAt = nil;
            sg_waitAskedAt = nil;
            sg_ageCheckedAt = nil;
            tick();
        }];
    });
    sg_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, DISPATCH_TIMER_STRICT, dispatch_get_main_queue());
    dispatch_source_set_event_handler(sg_timer, ^{ tick(); });
    dispatch_resume(sg_timer);
    arm(-1);
    SGLog(@"live activity: on");
}

void SGSetLiveActivityEnabled(BOOL on) {
    if (@available(iOS 17.0, *)) {
        setLiveActivityEnabled(on, YES);
    }
}

%ctor {
    if (@available(iOS 17.0, *)) {
        sg_pauseTask = UIBackgroundTaskInvalid;
        // It was the redesign's alone until it moved to Shared/; whoever had it on keeps it on.
        SGMigrateKey(SGKeyLiveActivityWas, SGKeyLiveActivity);
        SGMigrateKey(SGKeyLiveActivityViewWas, SGKeyLiveActivityView);
        BOOL on = SGFlag(SGKeyLiveActivity, NO);
        // From launch, card on or off, so a look that ends before the card is switched on still counts. Posted on
        // the main queue, so no queue: it is noted before the post returns.
        sg_lookEnded = [NSMutableSet set];
        [NSNotificationCenter.defaultCenter addObserverForName:SGKaraokeLinesKeptNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            if (![note.object isKindOfClass:NSString.class]) return;
            [sg_lookEnded addObject:note.object];
            // The playing track's lines come in between wakes: shown at once. Those looked up ahead wait.
            if ([note.object isEqualToString:SGKaraokePlayingTrack()]) tickSoon();
        }];
        // Answered inside the post, which the intent makes on the main thread, so the reply is there when it returns.
        [NSNotificationCenter.defaultCenter addObserverForName:@"SGShortcut" object:nil queue:nil usingBlock:^(NSNotification *note) {
            NSMutableDictionary *reply = replyIn(note);
            if (reply) runShortcut(note.object, reply);
        }];
        // One left from the launch before is ended: Spotify may have been killed under it, so it shows a moment
        // long gone. On, a fresh one starts once it is: until then the first ticks update the leftover, which is
        // harmless, an update after the end being ignored. A launch in the background (a play from AirPods,
        // CarPlay or the lock screen) keeps it, since no new one can start there, and the first tick updates it.
        // Off, it is ended only if one shows, so nothing is queued for the many who never turned it on.
        dispatch_async(dispatch_get_main_queue(), ^{
            if ((!on && SGLiveActivityBridge.mayBeLeft && SGLiveActivityBridge.isShowing) || (on && UIApplication.sharedApplication.applicationState != UIApplicationStateBackground))
                [SGLiveActivityBridge end];
            readLastLife();
            if (on) setLiveActivityEnabled(YES, NO);
            // Only for the strip, whose link these logs follow; a scene connects a moment after launch.
            if (on && SGInt(SGKeyLiveActivityView, SGLiveActivityLyrics) == SGLiveActivityStrip)
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ watchOpenedURLs(); });
        });
    }
}
