// The Kit's bridge into Spotify: the now playing artwork. The player's state, its open and close and
// links are Shared's (Shared/Player/PlayerState.h, Shared/Player/PlayerEvents.h,
// Shared/Navigation/Links.h). SGRBridges.h names the hook and why it is the one.
#import "Core/SGCore.h"
#import "Shared/LocalFiles/LocalFiles.h"
#import "Shared/Player/PlayerEvents.h"
#import "Shared/Player/PlayerVoice.h"
#import "SGRBridges.h"
#import "SGRedesign.h"
#import "SGRRestyle.h"

#pragma mark - now playing artwork

NSNotificationName const SGRNowPlayingArtworkDidChangeNotification = @"spotifyglass.redesign.nowPlayingArtworkDidChange";
NSNotificationName const SGRNowPlayingArtworkStateDidChangeNotification = @"spotifyglass.redesign.nowPlayingArtworkStateDidChange";

// The picture published, the track it was published for, the picture it is (its key) and how it was had.
static UIImage *sg_artwork;
static NSString *sg_artworkURI, *sg_artworkKey;
static SGRArtworkQuality sg_artworkQuality;
static NSUInteger sg_artworkSerial;
// The playing track and the picture its metadata names.
static NSString *sg_wantedURI, *sg_wantedKey;
static NSUInteger sg_wantedGen;
static BOOL sg_wantedHasURL, sg_wantedFailed;
// Every picture published, held weakly, with the key it was published as. A view still showing one of
// these while another picture is wanted is showing the last track's.
static NSMapTable<UIImage *, NSString *> *sg_published;
// Bounded in-memory cache of decoded covers for instant swaps across nearby tracks (future + reverse).
static NSCache<NSString *, UIImage *> *sg_artworkCache;
static NSURLSessionDataTask *sg_fetch;
static NSMutableDictionary<NSString *, NSURLSessionDataTask *> *sg_prefetchTasks;
static NSMutableSet<NSString *> *sg_prefetchFiles;
static NSOrderedSet<NSString *> *sg_lastPrefetchKeys;

// Retries of a fetch that failed, and how long before each.
static const NSTimeInterval kFetchRetry = 2;
static const NSUInteger kFetchAttempts = 2;
// Memory-bounded decoded cover cache and queue prefetch window (upcoming + recent tracks).
static const NSUInteger kArtworkCacheCount = 24;
static const NSUInteger kArtworkCacheBytes = 32 * 1024 * 1024;
static const NSUInteger kPrefetchFuture = 5;
static const NSUInteger kPrefetchReverse = 2;

static void artworkLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void artworkLog(NSString *format, ...) {
    static NSUInteger logged;
    if (logged++ >= 40) return;
    va_list args;
    va_start(args, format);
    SGLog(@"redesign kit: artwork %@", [[NSString alloc] initWithFormat:format arguments:args]);
    va_end(args);
}

// The image id in a metadata value: spotify:image:<id>, or an https URL ending in it.
static NSString *imageIDIn(id value) {
    if (![value isKindOfClass:NSString.class] || ![value length]) return nil;
    NSString *string = value;
    if ([string hasPrefix:@"spotify:image:"]) return [string substringFromIndex:@"spotify:image:".length];
    if ([string hasPrefix:@"https://"]) return string.lastPathComponent;
    return nil;
}

// The picture a track names, largest first, and where it can be fetched from. A local file's cover the
// user picked (Shared/LocalFiles) is a file of its own, named afresh for every new one, so its name is
// the picture.
static NSString *pictureOf(SPTPlayerTrack *track, NSURL **url) {
    NSDictionary *metadata = [track respondsToSelector:@selector(metadata)] ? track.metadata : nil;
    if (![metadata isKindOfClass:NSDictionary.class]) return nil;
    for (NSString *field in @[@"image_xlarge_url", @"image_large_url", @"image_url", @"image_small_url"]) {
        NSString *stored = SGLocalFileCoverInURL(metadata[field]);
        if (stored) {
            if (url) *url = [NSURL fileURLWithPath:stored];
            return [@"local:" stringByAppendingString:stored.lastPathComponent];
        }
        NSString *value = metadata[field], *identifier = imageIDIn(value);
        if (!identifier) continue;
        if (url) *url = [value hasPrefix:@"https://"] ? [NSURL URLWithString:value]
                                                     : [NSURL URLWithString:[@"https://i.scdn.co/image/" stringByAppendingString:identifier]];
        // Every size of one picture shares its last 24 digits; the first 16 are the size.
        return identifier.length == 40 ? [identifier substringFromIndex:16] : identifier;
    }
    return nil;
}

static void cacheArtwork(NSString *key, UIImage *image) {
    if (!key.length || !image || !sg_artworkCache) return;
    CGFloat scale = image.scale > 0 ? image.scale : 1;
    NSUInteger pixels = (NSUInteger)(image.size.width * scale * image.size.height * scale);
    NSUInteger cost = pixels > 0 ? pixels * 4 : 640 * 640 * 4;
    [sg_artworkCache setObject:image forKey:key cost:cost];
}

static void postArtworkState(void) {
    [NSNotificationCenter.defaultCenter postNotificationName:SGRNowPlayingArtworkStateDidChangeNotification object:nil];
}

static BOOL isOfflineError(NSError *error) {
    if (![error.domain isEqualToString:NSURLErrorDomain]) return NO;
    return error.code == NSURLErrorNotConnectedToInternet
        || error.code == NSURLErrorDataNotAllowed
        || error.code == NSURLErrorNetworkConnectionLost;
}

static void publish(UIImage *image, NSString *key, SGRArtworkQuality quality) {
    if (quality == SGRArtworkQualityExact) cacheArtwork(key, image);
    sg_artwork = image;
    sg_artworkURI = sg_wantedURI;
    sg_artworkKey = key;
    sg_artworkQuality = quality;
    sg_artworkSerial++;
    [sg_published setObject:key forKey:image];
    [NSNotificationCenter.defaultCenter postNotificationName:SGRNowPlayingArtworkDidChangeNotification object:nil userInfo:@{
        @"image": image,
        @"trackURI": sg_wantedURI ?: @"",
        @"quality": @(quality),
    }];
}

static NSURLSession *artworkSession(void) {
    static NSURLSession *session;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.defaultSessionConfiguration;
        // An image id is the picture's own digest, so a stored answer never goes stale.
        NSURL *caches = [NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask].firstObject;
        configuration.URLCache = [[NSURLCache alloc] initWithMemoryCapacity:0 diskCapacity:24 * 1024 * 1024
                                                               directoryURL:[caches URLByAppendingPathComponent:@"spotifyglass-artwork"]];
        configuration.requestCachePolicy = NSURLRequestReturnCacheDataElseLoad;
        configuration.timeoutIntervalForRequest = 20;
        session = [NSURLSession sessionWithConfiguration:configuration];
    });
    return session;
}

// A stored cover is read and decoded off the main thread; there is nothing to try again.
static void loadStoredPicture(NSString *key, NSURL *url, NSUInteger gen, BOOL prefetch) {
    if (prefetch) {
        if ([sg_prefetchFiles containsObject:key]) return;
        [sg_prefetchFiles addObject:key];
    }
    qos_class_t qos = prefetch ? QOS_CLASS_UTILITY : QOS_CLASS_USER_INITIATED;
    dispatch_async(dispatch_get_global_queue(qos, 0), ^{
        UIImage *image = [UIImage imageWithContentsOfFile:url.path];
        image = image.imageByPreparingForDisplay ?: image;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (prefetch) [sg_prefetchFiles removeObject:key];
            if (image) {
                cacheArtwork(key, image);
                if ([key isEqualToString:sg_wantedKey]
                    && !([sg_artworkKey isEqualToString:key] && sg_artworkQuality == SGRArtworkQualityExact)) {
                    publish(image, key, SGRArtworkQualityExact);
                }
            } else if ([key isEqualToString:sg_wantedKey] && (prefetch || gen == sg_wantedGen)
                       && ![sg_artworkCache objectForKey:key]) {
                artworkLog(@"%@ not read, the screens stand in", key);
                sg_wantedFailed = YES;
                postArtworkState();
            }
        });
    });
}

static void fetchPicture(NSString *key, NSURL *url, NSUInteger gen, NSUInteger attempt) {
    if (url.isFileURL) {
        loadStoredPicture(key, url, gen, NO);
        return;
    }
    CFTimeInterval started = CACurrentMediaTime();
    __block __weak NSURLSessionDataTask *weakTask = nil;
    NSURLSessionDataTask *task = [artworkSession() dataTaskWithURL:url completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        UIImage *image = data.length && status == 200 ? [UIImage imageWithData:data] : nil;
        // Decoded here, off the main thread, rather than on the first frame that draws it.
        image = image.imageByPreparingForDisplay ?: image;
        dispatch_async(dispatch_get_main_queue(), ^{
            NSURLSessionDataTask *t = weakTask;
            if (t && sg_fetch == t) sg_fetch = nil;
            if (image) cacheArtwork(key, image);
            if (error.code == NSURLErrorCancelled) return;
            // A newer track asked for another picture meanwhile: keep it cached, do not overwrite current.
            if (gen != sg_wantedGen || ![key isEqualToString:sg_wantedKey]) {
                artworkLog(@"%@ came after the track moved on to %@, cached", key, sg_wantedKey);
                return;
            }
            if (!image) {
                artworkLog(@"%@ not fetched (%ld, %@), attempt %lu", key, (long)status, SGErrorCode(error), (unsigned long)attempt + 1);
                if (isOfflineError(error) || attempt + 1 >= kFetchAttempts) {
                    sg_wantedFailed = YES;
                    postArtworkState();
                    return;
                }
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kFetchRetry * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                    if (gen == sg_wantedGen && [key isEqualToString:sg_wantedKey]
                        && !([sg_artworkKey isEqualToString:key] && sg_artworkQuality == SGRArtworkQualityExact)) {
                        fetchPicture(key, url, gen, attempt + 1);
                    }
                });
                return;
            }
            artworkLog(@"%@ fetched %.0fx%.0f in %.0f ms", key, image.size.width, image.size.height, (CACurrentMediaTime() - started) * 1000);
            publish(image, key, SGRArtworkQualityExact);
        });
    }];
    weakTask = task;
    task.priority = NSURLSessionTaskPriorityHigh;
    sg_fetch = task;
    [task resume];
}

static void prefetchPicture(NSString *key, NSURL *url) {
    if (!key.length || !url || [sg_artworkCache objectForKey:key]) return;
    if (url.isFileURL) {
        loadStoredPicture(key, url, 0, YES);
        return;
    }
    if (sg_prefetchTasks[key]) return;
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url];
    request.allowsConstrainedNetworkAccess = NO;
    __block __weak NSURLSessionDataTask *weakTask = nil;
    NSURLSessionDataTask *task = [artworkSession() dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 0;
        UIImage *image = data.length && status == 200 ? [UIImage imageWithData:data] : nil;
        image = image.imageByPreparingForDisplay ?: image;
        dispatch_async(dispatch_get_main_queue(), ^{
            NSURLSessionDataTask *t = weakTask;
            if (t && sg_prefetchTasks[key] == t) [sg_prefetchTasks removeObjectForKey:key];
            if (image) {
                cacheArtwork(key, image);
                if ([key isEqualToString:sg_wantedKey]
                    && !([sg_artworkKey isEqualToString:key] && sg_artworkQuality == SGRArtworkQualityExact)) {
                    publish(image, key, SGRArtworkQualityExact);
                }
                return;
            }
            if (error.code == NSURLErrorCancelled) return;
            // If the user switched to this track while its prefetch was in flight and it failed,
            // fall through to the primary retry path so it gets another attempt or falls back cleanly.
            if ([key isEqualToString:sg_wantedKey] && !sg_fetch
                && !([sg_artworkKey isEqualToString:key] && sg_artworkQuality == SGRArtworkQualityExact)) {
                if (isOfflineError(error)) {
                    sg_wantedFailed = YES;
                    postArtworkState();
                } else {
                    fetchPicture(key, url, sg_wantedGen, 1);
                }
            }
        });
    }];
    weakTask = task;
    task.priority = NSURLSessionTaskPriorityLow;
    sg_prefetchTasks[key] = task;
    [task resume];
}

// Preloads covers for the next few tracks in `state.future` and the most recent tracks in `state.reverse`
// so switching tracks swaps from RAM in 0 ms, cancelling prefetches that fall out of the window.
static void prefetchNearby(SPTPlayerState *state) {
    if (!state || !sg_artworkCache || NSProcessInfo.processInfo.lowPowerModeEnabled) return;
    NSMutableOrderedSet<NSString *> *desiredKeys = [NSMutableOrderedSet orderedSetWithCapacity:kPrefetchFuture + kPrefetchReverse];
    NSMutableDictionary<NSString *, NSURL *> *desiredURLs = [NSMutableDictionary dictionaryWithCapacity:kPrefetchFuture + kPrefetchReverse];

    void (^collect)(id<NSFastEnumeration>, NSUInteger) = ^(id<NSFastEnumeration> tracks, NSUInteger limit) {
        NSUInteger added = 0;
        for (id raw in tracks) {
            if (added >= limit) break;
            if (![raw respondsToSelector:@selector(metadata)]) continue;
            NSURL *url = nil;
            NSString *key = pictureOf((SPTPlayerTrack *)raw, &url);
            if (!key.length || !url || [key isEqualToString:sg_wantedKey]) continue;
            if (![desiredKeys containsObject:key]) {
                [desiredKeys addObject:key];
                desiredURLs[key] = url;
            }
            added++;
        }
    };

    id future = [state respondsToSelector:@selector(future)] ? state.future : nil;
    if ([future isKindOfClass:NSArray.class]) collect((NSArray *)future, kPrefetchFuture);
    id reverse = [state respondsToSelector:@selector(reverse)] ? state.reverse : nil;
    if ([reverse isKindOfClass:NSArray.class]) collect([(NSArray *)reverse reverseObjectEnumerator], kPrefetchReverse);

    BOOL allReadyOrPending = [desiredKeys isEqualToOrderedSet:sg_lastPrefetchKeys];
    if (allReadyOrPending) {
        for (NSString *key in desiredKeys) {
            if (![sg_artworkCache objectForKey:key] && !sg_prefetchTasks[key] && ![sg_prefetchFiles containsObject:key]) {
                allReadyOrPending = NO;
                break;
            }
        }
        if (allReadyOrPending) return;
    }
    sg_lastPrefetchKeys = [desiredKeys copy];

    for (NSString *inFlight in [sg_prefetchTasks allKeys]) {
        if (![desiredKeys containsObject:inFlight] && ![inFlight isEqualToString:sg_wantedKey]) {
            [sg_prefetchTasks[inFlight] cancel];
            [sg_prefetchTasks removeObjectForKey:inFlight];
        }
    }
    for (NSString *key in desiredKeys) {
        prefetchPicture(key, desiredURLs[key]);
    }
}

// A local file whose metadata names no picture: its own cover, found where Spotify shows it elsewhere
// (Shared/LocalFiles/LocalCover.m), as the picture the track names, so a screen's placeholder never
// replaces it. A cover picked in Edit info is named by the metadata and never gets here. NO when there
// is none to publish.
static BOOL publishLocalCover(void) {
    if (![sg_wantedKey hasPrefix:@"track:"]) return NO;
    UIImage *cover = SGLocalFileFallbackCover(SGPlayerState().track);
    if (!cover) return NO;
    if (cover != sg_artwork) publish(cover, sg_wantedKey, SGRArtworkQualityExact);
    return YES;
}

// What is wanted while the DJ speaks before a song: its cover, and nothing that a screen read for the song.
static NSString *const kVoice = @"voice";

// Brings the playing track's picture up to date with the player's state, and fetches a picture newly
// wanted. Called on every state report and before any view read is believed, whichever comes first.
static void followPlayer(void) {
    SPTPlayerState *state = SGPlayerState();
    SPTPlayerTrack *track = SGPlayerVoiceShown(state).track;
    NSString *uri = SGPlayerVoice() ? kVoice : SGURIString(track.URI);
    if (!uri) return;
    // The same track is looked at again only while its metadata has named no picture yet;
    // queue changes can still update the nearby prefetch window.
    if ([uri isEqualToString:sg_wantedURI] && ![sg_wantedKey hasPrefix:@"track:"]) {
        prefetchNearby(state);
        return;
    }
    BOOL uriChanged = ![uri isEqualToString:sg_wantedURI];
    sg_wantedURI = uri;
    NSURL *url = nil;
    // A track whose metadata names no picture is its own key: only the screens can show it then.
    NSString *key = pictureOf(track, &url) ?: [@"track:" stringByAppendingString:uri];
    if ([key isEqualToString:sg_artworkKey]) sg_artworkURI = uri;
    if ([key isEqualToString:sg_wantedKey]) {
        prefetchNearby(state);
        if (uriChanged) postArtworkState();
        return;
    }
    sg_wantedKey = key;
    sg_wantedGen++;
    sg_wantedHasURL = (url != nil);
    sg_wantedFailed = NO;
    [sg_fetch cancel];
    sg_fetch = nil;
    if ([key isEqualToString:sg_artworkKey] && sg_artworkQuality == SGRArtworkQualityExact) {
        sg_artworkURI = uri;
        prefetchNearby(state);
        postArtworkState();
        return;
    }
    UIImage *cached = [sg_artworkCache objectForKey:key];
    if (cached) {
        publish(cached, key, SGRArtworkQualityExact);
        prefetchNearby(state);
        return;
    }
    NSURLSessionDataTask *inFlight = sg_prefetchTasks[key];
    if (inFlight) {
        inFlight.priority = NSURLSessionTaskPriorityHigh;
        prefetchNearby(state);
        postArtworkState();
        return;
    }
    if ([sg_prefetchFiles containsObject:key]) {
        prefetchNearby(state);
        postArtworkState();
        return;
    }
    if (url) {
        fetchPicture(key, url, sg_wantedGen, 0);
        postArtworkState();
    } else {
        if (!publishLocalCover()) postArtworkState();
    }
    prefetchNearby(state);
}

void SGRSetNowPlayingArtwork(UIImage *image, NSString *trackURI, SGRArtworkQuality quality) {
    if (!image || !trackURI) return;
    followPlayer();
    // Read for a track that is no longer playing.
    if (![trackURI isEqualToString:sg_wantedURI]) return;
    NSString *key = sg_wantedKey;
    NSString *publishedAs = [sg_published objectForKey:image];
    // The screen still shows a picture published for another one.
    if (publishedAs && ![publishedAs isEqualToString:key]) {
        artworkLog(@"%@ still on screen while %@ is wanted, not believed", publishedAs, key);
        return;
    }
    if ([key isEqualToString:sg_artworkKey] && (image == sg_artwork || quality < sg_artworkQuality)) return;
    publish(image, key, MIN(quality, SGRArtworkQualityHigh));
}

UIImage *SGRNowPlayingArtwork(NSString **trackURI, NSString **identity) {
    if (trackURI) *trackURI = sg_artworkURI;
    // A fetched picture is known for what it is; one read off a screen is only what it looked like then,
    // so each of those is a picture of its own and a field redraws it.
    if (identity) {
        *identity = !sg_artwork ? nil : sg_artworkQuality == SGRArtworkQualityExact
            ? [sg_artworkKey stringByAppendingString:@"#exact"]
            : [NSString stringWithFormat:@"%@#%lu", sg_artworkKey, (unsigned long)sg_artworkSerial];
    }
    return sg_artwork;
}

UIImage *SGRCurrentTrackArtwork(SGRArtworkState *state, NSString **trackURI) {
    followPlayer();
    if (trackURI) *trackURI = sg_wantedURI;
    if (!sg_wantedKey) {
        if (state) *state = SGRArtworkStateUnavailable;
        return nil;
    }
    if ([sg_artworkKey isEqualToString:sg_wantedKey] && sg_artwork) {
        if (sg_artworkQuality >= SGRArtworkQualityHigh || !sg_wantedHasURL || sg_wantedFailed) {
            if (state) *state = SGRArtworkStateReady;
            return sg_artwork;
        }
    }
    UIImage *cached = [sg_artworkCache objectForKey:sg_wantedKey];
    if (cached) {
        publish(cached, sg_wantedKey, SGRArtworkQualityExact);
        if (state) *state = SGRArtworkStateReady;
        return cached;
    }
    if (sg_wantedHasURL && !sg_wantedFailed) {
        if (state) *state = SGRArtworkStateLoading;
        return nil;
    }
    if (state) *state = SGRArtworkStateUnavailable;
    return nil;
}

// The player's reports, in the order they come.
@interface SGRArtworkFollower : NSObject <SGPlayerStateObserver>
@end

@implementation SGRArtworkFollower
- (void)playerStateDidChange:(SPTPlayerState *)state {
    followPlayer();
}
@end

static SGRArtworkFollower *sg_follower;

static char kBarCardKey, kBarImageKey;
static __weak UIView *sg_barView;

static void publishBarArtwork(void) {
    followPlayer();
    if (publishLocalCover()) return;
    UIView *card = SGRFindByIdentifier(sg_barView, @"SPTNowPlayingBar", &kBarCardKey);
    UIView *holder = SGRFindByIdentifier(card, @"Encore.ImageView", &kBarImageKey);
    UIImageView *cover = nil;
    for (UIView *sub in holder.subviews) {
        if ([sub isMemberOfClass:UIImageView.class]) cover = (UIImageView *)sub;
    }
    UIImage *image = cover.image;
    NSString *uri = SGURIString(SGPlayerState().track.URI);
    if (!image || !uri || image.renderingMode == UIImageRenderingModeAlwaysTemplate || image.isSymbolImage) return;
    SGRSetNowPlayingArtwork(image, uri, SGRArtworkQualityLow);
}

// The bar sets its picture when the image has loaded, which lays nothing out, so a track change looks
// again a few times while the picture comes in. One that loads later still is the fetch's to bring.
@interface SGRBarArtworkWatcher : NSObject <SGPlayerStateObserver>
@end

@implementation SGRBarArtworkWatcher {
    NSString *_track;
}

- (void)playerStateDidChange:(SPTPlayerState *)state {
    NSString *track = SGURIString(state.track.URI);
    if (!track || [track isEqualToString:_track]) return;
    _track = track;
    for (NSNumber *delay in @[@0, @0.3, @1, @2.5]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ publishBarArtwork(); });
    }
}

@end

static SGRBarArtworkWatcher *sg_barWatcher;

%group SGRBarArtworkHooks
%hook _TtC18NowPlaying_BarImpl27NowPlayingBarViewController
- (void)viewDidLayoutSubviews {
    %orig;
    sg_barView = ((UIViewController *)self).viewIfLoaded;
    publishBarArtwork();
}
%end
%end

#pragma mark - the player's open and close

BOOL SGRPlayerIsTransitioning(void) {
    return SGPlayerTransitionEnds() > 0;
}

@interface SGRTransitionObservation : NSObject
@property (nonatomic, strong) NSArray *tokens;
@end

@implementation SGRTransitionObservation
- (void)dealloc {
    for (id token in self.tokens) [NSNotificationCenter.defaultCenter removeObserver:token];
}
@end

static char kTransitionKey;

NSNotificationName const SGRCoveringWindowDidChangeNotification = @"SGRCoveringWindowDidChange";
static __weak UIWindow *sg_coveringWindow;

void SGRSetCoveringWindow(UIWindow *window) {
    if (window == sg_coveringWindow) return;
    sg_coveringWindow = window;
    [NSNotificationCenter.defaultCenter postNotificationName:SGRCoveringWindowDidChangeNotification object:nil];
}

BOOL SGRCoveredByWindow(UIView *view) {
    UIWindow *covering = sg_coveringWindow;
    return covering && view.window && view.window != covering;
}

void SGRObservePlayerTransition(id owner, void (^began)(id owner), void (^ended)(id owner)) {
    if (!owner) return;
    __weak id weakOwner = owner;
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    NSMutableArray *tokens = [NSMutableArray array];
    if (began) {
        [tokens addObject:[center addObserverForName:SGPlayerTransitionNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            id strongOwner = weakOwner;
            if (strongOwner) began(strongOwner);
        }]];
    }
    if (ended) {
        [tokens addObject:[center addObserverForName:SGPlayerTransitionEndedNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
            id strongOwner = weakOwner;
            if (strongOwner) ended(strongOwner);
        }]];
    }
    SGRTransitionObservation *observation = [SGRTransitionObservation new];
    observation.tokens = tokens;
    NSMutableArray *kept = objc_getAssociatedObject(owner, &kTransitionKey);
    if (!kept) {
        kept = [NSMutableArray array];
        objc_setAssociatedObject(owner, &kTransitionKey, kept, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [kept addObject:observation];
}

%ctor {
    if (!SGRedesignedUI()) return;
    // By pointer: two images of one picture are still two reads.
    sg_published = [[NSMapTable alloc] initWithKeyOptions:NSPointerFunctionsWeakMemory | NSPointerFunctionsObjectPointerPersonality
                                             valueOptions:NSPointerFunctionsStrongMemory capacity:16];
    sg_artworkCache = [NSCache new];
    sg_artworkCache.countLimit = kArtworkCacheCount;
    sg_artworkCache.totalCostLimit = kArtworkCacheBytes;
    sg_prefetchTasks = [NSMutableDictionary dictionary];
    sg_prefetchFiles = [NSMutableSet set];
    // Ahead of the watchers, so the picture a track wants is known before any screen is read for it.
    sg_follower = [SGRArtworkFollower new];
    SGAddPlayerStateObserver(sg_follower);
    sg_barWatcher = [SGRBarArtworkWatcher new];
    SGAddPlayerStateObserver(sg_barWatcher);
    // A cover picked or removed for the local file playing changes the picture with no new track, so the
    // track is looked at again. Posted on the main thread.
    [NSNotificationCenter.defaultCenter addObserverForName:SGLocalFileEditsDidChangeNotification object:nil queue:nil
                                                usingBlock:^(NSNotification *note) {
        if (![note.object isEqual:sg_wantedURI]) return;
        sg_wantedURI = nil;
        followPlayer();
    }];
    %init(SGRBarArtworkHooks);
    SGRequireClasses(@[@"_TtC18NowPlaying_BarImpl27NowPlayingBarViewController"]);
}
