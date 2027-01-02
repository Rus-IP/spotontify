#import "Core/SGCore.h"
#import "SGAlbumSound.h"
#import "SpotifyMetadata.h"

static const NSUInteger kMaxTracks = 100;
static const NSUInteger kChunkSize = 40;

static NSCache<NSString *, SGAlbumSound *> *soundCache(void) {
    static NSCache<NSString *, SGAlbumSound *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSCache new];
        cache.countLimit = 60;
    });
    return cache;
}

SGAlbumSound *SGAlbumSoundCached(NSString *albumURI) {
    if (!albumURI.length) return nil;
    return [soundCache() objectForKey:albumURI];
}

static void deliverOnMain(void (^done)(SGAlbumSound *sound, BOOL answered), SGAlbumSound *sound, BOOL answered) {
    if (NSThread.isMainThread) {
        done(sound, answered);
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{ done(sound, answered); });
    }
}

void SGAlbumSoundFetch(NSString *albumURI, void (^done)(SGAlbumSound *sound, BOOL answered)) {
    if (!done) return;
    if (![albumURI hasPrefix:@"spotify:album:"]) {
        deliverOnMain(done, nil, YES);
        return;
    }
    SGAlbumSound *cached = SGAlbumSoundCached(albumURI);
    if (cached) {
        deliverOnMain(done, cached, YES);
        return;
    }
    SGSpotifyAlbumTracks(albumURI, ^(NSArray<NSString *> *uris, NSString *reason) {
        if (!uris.count) {
            SGLog(@"album sound: context-resolve returned no tracks");
            done(nil, NO);
            return;
        }
        NSArray<NSString *> *capped = uris.count > kMaxTracks ? [uris subarrayWithRange:NSMakeRange(0, kMaxTracks)] : uris;
        NSArray<NSNumber *> *kinds = @[@(SGMetadataTrack), @(SGMetadataDescriptor), @(SGMetadataTempo), @(SGMetadataVoice)];
        NSUInteger chunkCount = (capped.count + kChunkSize - 1) / kChunkSize;
        NSMutableArray<id> *replies = [NSMutableArray arrayWithCapacity:chunkCount];
        for (NSUInteger i = 0; i < chunkCount; i++) [replies addObject:NSNull.null];

        dispatch_group_t group = dispatch_group_create();
        __block BOOL anyFailed = NO;
        __block BOOL anyOK = NO;
        NSObject *lock = [NSObject new];

        for (NSUInteger idx = 0; idx < chunkCount; idx++) {
            NSUInteger start = idx * kChunkSize;
            NSUInteger len = MIN(kChunkSize, capped.count - start);
            NSArray<NSString *> *slice = [capped subarrayWithRange:NSMakeRange(start, len)];
            dispatch_group_enter(group);
            SGSpotifyMetadata(SGMetadataRequest(slice, kinds), ^(NSData *data, NSInteger status, NSError *error) {
                @synchronized(lock) {
                    if (status == 200 && data.length) {
                        replies[idx] = data;
                        anyOK = YES;
                    } else {
                        anyFailed = YES;
                        SGLog(@"album sound: metadata chunk %lu/%lu status %ld, %@",
                              (unsigned long)(idx + 1), (unsigned long)chunkCount, (long)status, SGErrorCode(error));
                    }
                }
                dispatch_group_leave(group);
            });
        }

        dispatch_group_notify(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            if (!anyOK && anyFailed) {
                dispatch_async(dispatch_get_main_queue(), ^{ done(nil, NO); });
                return;
            }
            NSMutableArray<NSData *> *valid = [NSMutableArray arrayWithCapacity:chunkCount];
            for (id item in replies) {
                if ([item isKindOfClass:NSData.class]) [valid addObject:item];
            }
            SGAlbumSound *sound = SGAlbumSoundBuild(albumURI, capped, valid);
            SGLog(@"album sound: built %lu genres across %lu/%lu tracks",
                  (unsigned long)sound.genres.count, (unsigned long)sound.tracksWithSound, (unsigned long)sound.tracks.count);
            dispatch_async(dispatch_get_main_queue(), ^{
                if (!anyFailed && (sound.genres.count || sound.minBPM > 0 || sound.meanVocalPct >= 0)) {
                    [soundCache() setObject:sound forKey:albumURI];
                }
                done(sound, !anyFailed || sound.genres.count > 0);
            });
        });
    });
}
