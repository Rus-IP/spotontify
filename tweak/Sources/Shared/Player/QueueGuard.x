// Queue protection (QueueGuard.h): intercepts foreground Play commands on SPTEsperantoCosmosTransport
// when manually queued tracks (provider == "queue") are waiting in SPTPlayerState.future, and asks
// the listener to confirm before playing another track ahead of / replacing the queue.
#import <UIKit/UIKit.h>
#import <stdatomic.h>
#import "Core/SGCore.h"
#import "Settings/SGPageStyle.h"
#import "Shared/VitrineDJ/SGDJMessages.h"
#import "EpisodeStep.h"
#import "PlayerState.h"
#import "QueueGuard.h"

@interface SPTEsperantoCosmosTransport : NSObject
- (id)callSingle:(NSString *)service method:(NSString *)method payload:(NSData *)payload onResponse:(void (^)(NSData *answer))done;
@end

@interface SPTEsperantoLifetimeImpl : NSObject
- (instancetype)initWithCancelBlock:(void (^)(void))cancel;
@end

@interface SGQueueGuardCancelToken : NSObject
- (BOOL)isCancelled;
- (void)cancel;
- (void)attachInnerLifetime:(id)lifetime;
- (void)markFinished;
@end

@implementation SGQueueGuardCancelToken {
    BOOL _cancelled;
    BOOL _finished;
    id _innerLifetime;
}
- (BOOL)isCancelled {
    @synchronized (self) { return _cancelled; }
}
- (void)cancel {
    id old = nil;
    @synchronized (self) {
        _cancelled = YES;
        old = _innerLifetime;
        _innerLifetime = nil;
    }
    (void)old;
}
- (void)attachInnerLifetime:(id)lifetime {
    @synchronized (self) {
        if (_cancelled || _finished) return;
        _innerLifetime = lifetime;
    }
}
- (void)markFinished {
    id old = nil;
    @synchronized (self) {
        _finished = YES;
        old = _innerLifetime;
        _innerLifetime = nil;
    }
    (void)old;
}
@end

static atomic_uint sQueuedCount;
static atomic_bool sAppActive;
static atomic_bool sGuardOn;
static atomic_bool sAllowNext;
static _Thread_local NSInteger sBypassDepth;
static __weak UIAlertController *sShownAlert;

void SGQueueGuardAllowNextPlay(void) {
    atomic_store(&sAllowNext, true);
}

void SGQueueGuardClearAllowNextPlay(void) {
    atomic_store(&sAllowNext, false);
}

static NSUInteger queuedCountIn(SPTPlayerState *state) {
    if (!state || ![state.future isKindOfClass:NSArray.class]) return 0;
    Class trackClass = NSClassFromString(@"SPTPlayerTrack");
    if (!trackClass) return 0;
    NSUInteger count = 0;
    for (id item in state.future) {
        if (![item isKindOfClass:trackClass]) continue;
        SPTPlayerTrack *track = (SPTPlayerTrack *)item;
        if ([SGURIString(track.URI) isEqualToString:@"spotify:delimiter"]) break;
        NSString *provider = [track respondsToSelector:@selector(provider)] ? track.provider : nil;
        if ([provider isKindOfClass:NSString.class] && [provider isEqualToString:@"queue"]) count++;
    }
    return count;
}

static BOOL inJam(SPTPlayerState *state) {
    NSString *jam = state.options.modes[@"jam"];
    return jam && ![jam isEqualToString:@"off"];
}

static BOOL payloadContainsString(NSData *payload, NSString *text) {
    if (!payload.length || !text.length) return NO;
    NSData *needle = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!needle.length) return NO;
    return [payload rangeOfData:needle options:0 range:NSMakeRange(0, payload.length)].location != NSNotFound;
}

// If the Play command explicitly targets a track already waiting in the manual queue (by UID),
// allow it straight through without prompting.
static BOOL payloadTargetsQueuedTrack(NSData *payload, SPTPlayerState *state) {
    if (!payload.length || ![state.future isKindOfClass:NSArray.class]) return NO;
    Class trackClass = NSClassFromString(@"SPTPlayerTrack");
    if (!trackClass) return NO;
    for (id item in state.future) {
        if (![item isKindOfClass:trackClass]) continue;
        SPTPlayerTrack *track = (SPTPlayerTrack *)item;
        if ([SGURIString(track.URI) isEqualToString:@"spotify:delimiter"]) break;
        NSString *provider = [track respondsToSelector:@selector(provider)] ? track.provider : nil;
        if (![provider isKindOfClass:NSString.class] || ![provider isEqualToString:@"queue"]) continue;
        if (track.UID.length && payloadContainsString(payload, track.UID)) return YES;
    }
    return NO;
}

static void completeCancelledPlay(NSString *service, void (^done)(NSData *)) {
    if (!done) return;
    if ([service isEqualToString:@"spotify.playlist_esperanto.proto.PlaylistPlayService"]) {
        done(SGDJPlayAnswer());
    } else {
        done([NSData data]);
    }
}

static void replayPlay(SPTEsperantoCosmosTransport *transport, NSString *service, NSString *method,
                       NSData *payload, void (^done)(NSData *), SGQueueGuardCancelToken *token) {
    if (!transport || [token isCancelled]) return;
    __weak SGQueueGuardCancelToken *weakToken = token;
    sBypassDepth++;
    id call = [transport callSingle:service method:method payload:payload onResponse:^(NSData *answer) {
        [weakToken markFinished];
        if (done) done(answer);
    }];
    sBypassDepth--;
    [token attachInnerLifetime:call];
}

static void confirmPlayWithQueue(SPTEsperantoCosmosTransport *transport, NSString *service, NSString *method,
                                 NSData *payload, void (^done)(NSData *), SGQueueGuardCancelToken *token) {
    if ([token isCancelled] || !transport) return;
    SPTPlayerState *state = SGPlayerState();
    NSUInteger count = queuedCountIn(state);
    atomic_store(&sQueuedCount, (unsigned int)count);
    if (!SGEnabled(SGKeyQueueGuard) || count == 0 || SGPlaysElsewhere() || inJam(state)
        || UIApplication.sharedApplication.applicationState != UIApplicationStateActive
        || payloadTargetsQueuedTrack(payload, state)) {
        replayPlay(transport, service, method, payload, done, token);
        return;
    }
    __block void (^pendingDone)(NSData *) = done;
    if (sShownAlert) {
        void (^cb)(NSData *) = pendingDone;
        pendingDone = nil;
        completeCancelledPlay(service, cb);
        return;
    }
    UIViewController *top = SGTopController();
    if (!top) {
        void (^cb)(NSData *) = pendingDone;
        pendingDone = nil;
        replayPlay(transport, service, method, payload, cb, token);
        return;
    }
    NSString *message = [NSString stringWithFormat:SGL(@"%lu track(s) are waiting in your queue. Play this track now instead?"),
                         (unsigned long)count];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:SGL(@"Queue has upcoming tracks")
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"Play now") style:UIAlertActionStyleDestructive handler:^(__unused UIAlertAction *action) {
        sShownAlert = nil;
        void (^cb)(NSData *) = pendingDone;
        pendingDone = nil;
        if (![token isCancelled]) replayPlay(transport, service, method, payload, cb, token);
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"Cancel") style:UIAlertActionStyleCancel handler:^(__unused UIAlertAction *action) {
        sShownAlert = nil;
        void (^cb)(NSData *) = pendingDone;
        pendingDone = nil;
        if (![token isCancelled]) completeCancelledPlay(service, cb);
    }]];
    sShownAlert = alert;
    SGPresentDark(alert);
    [top presentViewController:alert animated:YES completion:nil];
}

@interface SGQueueGuardWatcher : NSObject <SGPlayerStateObserver>
@end

@implementation SGQueueGuardWatcher
- (void)playerStateDidReport:(SPTPlayerState *)state {
    atomic_store(&sQueuedCount, (unsigned int)queuedCountIn(state));
}
- (void)playerStateDidChange:(SPTPlayerState *)state {
    atomic_store(&sQueuedCount, (unsigned int)queuedCountIn(state));
}
@end

static SGQueueGuardWatcher *sWatcher;

%hook SPTEsperantoCosmosTransport
- (id)callSingle:(NSString *)service method:(NSString *)method payload:(NSData *)payload onResponse:(void (^)(NSData *))done {
    if (sBypassDepth > 0 || ![method isEqualToString:@"Play"]) return %orig;
    BOOL isPlayService = [service isEqualToString:@"spotify.player.esperanto.proto.ContextPlayer"]
        || [service isEqualToString:@"spotify.playlist_esperanto.proto.PlaylistPlayService"];
    if (!isPlayService) return %orig;
    if (atomic_exchange(&sAllowNext, false)) return %orig;
    if (!atomic_load(&sGuardOn) || !atomic_load(&sAppActive) || atomic_load(&sQueuedCount) == 0) return %orig;
    NSString *djPrompt = nil;
    if ([service isEqualToString:@"spotify.playlist_esperanto.proto.PlaylistPlayService"] && SGDJPlayRequest(payload, &djPrompt)) return %orig;
    if (payloadContainsString(payload, @"spotify:internal:vitrine-dj:")) return %orig;
    Class lifetimeClass = NSClassFromString(@"SPTEsperantoLifetimeImpl");
    if (!lifetimeClass || ![lifetimeClass instancesRespondToSelector:@selector(initWithCancelBlock:)]) return %orig;

    SGQueueGuardCancelToken *token = [SGQueueGuardCancelToken new];
    SPTEsperantoCosmosTransport *transport = self;
    NSString *svcCopy = [service copy];
    NSString *methodCopy = [method copy];
    NSData *payloadCopy = [payload copy];
    void (^doneCopy)(NSData *) = [done copy];
    dispatch_async(dispatch_get_main_queue(), ^{
        confirmPlayWithQueue(transport, svcCopy, methodCopy, payloadCopy, doneCopy, token);
    });
    return [[lifetimeClass alloc] initWithCancelBlock:^{
        [token cancel];
    }];
}
%end

%ctor {
    atomic_store(&sGuardOn, SGEnabled(SGKeyQueueGuard));
    atomic_store(&sAppActive, UIApplication.sharedApplication && UIApplication.sharedApplication.applicationState == UIApplicationStateActive);
    %init;
    SGRequireClasses(@[@"SPTEsperantoCosmosTransport"]);
    sWatcher = [SGQueueGuardWatcher new];
    SGAddPlayerStateObserver(sWatcher);
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    [center addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:nil usingBlock:^(__unused NSNotification *note) {
        atomic_store(&sAppActive, true);
    }];
    for (NSNotificationName name in @[UIApplicationWillResignActiveNotification, UIApplicationDidEnterBackgroundNotification]) {
        [center addObserverForName:name object:nil queue:nil usingBlock:^(__unused NSNotification *note) {
            atomic_store(&sAppActive, false);
        }];
    }
    [center addObserverForName:NSUserDefaultsDidChangeNotification object:nil queue:nil usingBlock:^(__unused NSNotification *note) {
        SGPrefsChanged();
        dispatch_async(dispatch_get_main_queue(), ^{
            atomic_store(&sGuardOn, SGEnabled(SGKeyQueueGuard));
        });
    }];
}
