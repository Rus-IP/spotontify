// Album sound and genre insights built from Spotify's extended-metadata extensions on each track of an album:
// weighted descriptors (kind 6), track title (kind 10), tempo and Camelot key (kind 222), and vocal share (kind 218).
//
// Parsing and aggregation (SGAlbumSoundParse.m) use Foundation only so they can be unit-tested on a Mac.
// Fetching and caching (SGAlbumSound.m) run through SpotifyMetadata.h.
#import <Foundation/Foundation.h>

@interface SGAlbumTagWeight : NSObject
@property (nonatomic, copy, readonly) NSString *raw;
@property (nonatomic, copy, readonly) NSString *name;
@property (nonatomic, copy, readonly) NSString *shortName;
@property (nonatomic, readonly) NSInteger percent;       // 0..100
@property (nonatomic, readonly) NSUInteger trackCount;   // tracks on this album carrying this tag
@end

@interface SGAlbumLeadBucket : NSObject
@property (nonatomic, copy, readonly) NSString *name;
@property (nonatomic, copy, readonly) NSString *shortName;
@property (nonatomic, readonly) NSUInteger count;
@end

@interface SGAlbumTrackSound : NSObject
@property (nonatomic, readonly) NSUInteger number;       // 1-based position on album
@property (nonatomic, copy, readonly) NSString *uri;
@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, readonly) NSInteger bpm;           // rounded BPM, 0 when unknown
@property (nonatomic, copy, readonly) NSString *key;     // musical key ("Am", "Fm", "C"), nil when unknown
@property (nonatomic, readonly) NSInteger vocalPct;      // 0..100, -1 when unknown
@property (nonatomic, copy, readonly) NSArray<SGAlbumTagWeight *> *tags;
@end

@interface SGAlbumSound : NSObject
@property (nonatomic, copy, readonly) NSString *albumURI;
@property (nonatomic, copy, readonly) NSArray<SGAlbumTrackSound *> *tracks;
@property (nonatomic, copy, readonly) NSArray<SGAlbumTagWeight *> *genres;
@property (nonatomic, copy, readonly) NSArray<SGAlbumLeadBucket *> *leadBuckets;
@property (nonatomic, readonly) NSInteger minBPM;
@property (nonatomic, readonly) NSInteger maxBPM;
@property (nonatomic, readonly) NSInteger meanBPM;
@property (nonatomic, copy, readonly) NSString *dominantKey;
@property (nonatomic, readonly) NSInteger minVocalPct;   // -1 when no track has vocal data
@property (nonatomic, readonly) NSInteger maxVocalPct;   // -1 when no track has vocal data
@property (nonatomic, readonly) NSInteger meanVocalPct;  // -1 when no track has vocal data
@property (nonatomic, readonly) NSUInteger tracksWithSound;
@end

// Pure Foundation helpers (SGAlbumSoundParse.m).
NSString *SGAlbumSoundKeyFromCamelot(NSString *camelot);
NSString *SGAlbumSoundFormatTag(NSString *raw);
NSString *SGAlbumSoundShortTag(NSString *formatted);
SGAlbumSound *SGAlbumSoundBuild(NSString *albumURI,
                                NSArray<NSString *> *orderedURIs,
                                NSArray<NSData *> *metadataReplies);

// Cached fetcher (SGAlbumSound.m). `done` runs on the main queue. `answered` is NO on network/server failure.
SGAlbumSound *SGAlbumSoundCached(NSString *albumURI);
void SGAlbumSoundFetch(NSString *albumURI, void (^done)(SGAlbumSound *sound, BOOL answered));
