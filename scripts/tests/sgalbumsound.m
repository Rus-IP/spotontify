// Unit tests for Shared/SpotifyMetadata/SGAlbumSoundParse.m: Camelot key conversion,
// tag display formatting, protobuf BatchedExtensionResponse decoding, and album aggregation.
#import <Foundation/Foundation.h>
#import <assert.h>
#import "Shared/AdBlock/Protobuf.h"
#import "Shared/SpotifyMetadata/SGExtendedMetadata.h"
#import "Shared/SpotifyMetadata/SGAlbumSound.h"

static SGPBField *makeFixed32(uint32_t number, float v) {
    SGPBField *f = [SGPBField new];
    f.number = number;
    f.wire = 5;
    f.payload = [NSData dataWithBytes:&v length:sizeof v];
    return f;
}

static SGPBField *makeFixed64(uint32_t number, double v) {
    SGPBField *f = [SGPBField new];
    f.number = number;
    f.wire = 1;
    f.payload = [NSData dataWithBytes:&v length:sizeof v];
    return f;
}

static NSData *makeDescriptor(NSArray<NSArray *> *pairs) {
    NSMutableArray<SGPBField *> *fields = [NSMutableArray array];
    for (NSArray *pair in pairs) {
        NSString *word = pair[0];
        float w = [pair[1] floatValue];
        NSData *entry = SGPBSerialize(@[SGPBString(1, word), makeFixed32(2, w)]);
        [fields addObject:SGPBBytes(1, entry)];
    }
    return SGPBSerialize(fields);
}

static NSData *makeTempo(double bpm, NSString *camelot) {
    NSMutableArray<SGPBField *> *fields = [NSMutableArray arrayWithObject:makeFixed64(1, bpm)];
    if (camelot.length) {
        NSData *cam = SGPBSerialize(@[SGPBString(1, camelot)]);
        NSData *box = SGPBSerialize(@[SGPBBytes(3, cam)]);
        [fields addObject:SGPBBytes(2, box)];
    }
    return SGPBSerialize(fields);
}

static NSData *makeVoice(NSUInteger sungSamples, NSUInteger totalSamples) {
    NSMutableData *buf = [NSMutableData dataWithLength:totalSamples];
    uint8_t *p = buf.mutableBytes;
    for (NSUInteger i = 0; i < totalSamples; i++) p[i] = i < sungSamples ? 80 : 10;
    return SGPBSerialize(@[SGPBBytes(5, buf)]);
}

static NSData *makeTrack(NSString *title) {
    return SGPBSerialize(@[SGPBString(2, title)]);
}

static SGPBField *makeExtArray(uint64_t kind, NSArray<NSArray *> *items) {
    NSMutableArray<SGPBField *> *arr = [NSMutableArray array];
    [arr addObject:SGPBBytes(1, SGPBSerialize(@[SGPBVarint(1, 200)]))];
    [arr addObject:SGPBVarint(2, kind)];
    for (NSArray *item in items) {
        NSString *uri = item[0];
        NSData *payload = item[1];
        NSData *hdr = SGPBSerialize(@[SGPBVarint(1, 200)]);
        NSData *any = SGPBSerialize(@[SGPBString(1, @"type.googleapis.com/test"), SGPBBytes(2, payload)]);
        NSData *ed = SGPBSerialize(@[SGPBBytes(1, hdr), SGPBString(2, uri), SGPBBytes(3, any)]);
        [arr addObject:SGPBBytes(3, ed)];
    }
    return SGPBBytes(2, SGPBSerialize(arr));
}

int main(void) {
    @autoreleasepool {
        // 1. Camelot key mapping
        assert([SGAlbumSoundKeyFromCamelot(@"8A") isEqualToString:@"Am"]);
        assert([SGAlbumSoundKeyFromCamelot(@"8B") isEqualToString:@"C"]);
        assert([SGAlbumSoundKeyFromCamelot(@"4a") isEqualToString:@"Fm"]);
        assert([SGAlbumSoundKeyFromCamelot(@"7A") isEqualToString:@"Dm"]);
        assert([SGAlbumSoundKeyFromCamelot(@"12B") isEqualToString:@"E"]);
        assert(SGAlbumSoundKeyFromCamelot(@"13A") == nil);
        assert(SGAlbumSoundKeyFromCamelot(@"") == nil);
        assert(SGAlbumSoundKeyFromCamelot(@"bad") == nil);

        // 2. Tag formatting & deduplication synonyms
        assert([SGAlbumSoundFormatTag(@"house") isEqualToString:@"House"]);
        assert([SGAlbumSoundFormatTag(@"electropop") isEqualToString:@"Electro Pop"]);
        assert([SGAlbumSoundFormatTag(@"electro pop") isEqualToString:@"Electro Pop"]);
        assert([SGAlbumSoundFormatTag(@"edm") isEqualToString:@"EDM"]);
        assert([SGAlbumSoundFormatTag(@"uk garage") isEqualToString:@"UK Garage"]);
        assert([SGAlbumSoundShortTag(@"Electro Pop") isEqualToString:@"El. Pop"]);

        // 3. Full BatchedExtensionResponse parsing & album aggregation
        NSString *t1 = @"spotify:track:t1";
        NSString *t2 = @"spotify:track:t2";
        NSString *t3 = @"spotify:track:t3";

        NSData *reply = SGPBSerialize(@[
            makeExtArray(SGMetadataTrack, @[
                @[t1, makeTrack(@"Boytoy")],
                @[t2, makeTrack(@"Girls My Age")],
                @[t3, makeTrack(@"Subway Lullaby")],
            ]),
            makeExtArray(SGMetadataDescriptor, @[
                @[t1, makeDescriptor(@[@[@"house", @0.84], @[@"club", @0.71]])],
                @[t2, makeDescriptor(@[@[@"electropop", @0.80], @[@"house", @0.66]])],
                @[t3, makeDescriptor(@[@[@"house", @0.72], @[@"dark", @0.64]])],
            ]),
            makeExtArray(SGMetadataTempo, @[
                @[t1, makeTempo(130.0, @"8A")],
                @[t2, makeTempo(128.0, @"8B")],
                @[t3, makeTempo(124.0, @"4A")],
            ]),
            makeExtArray(SGMetadataVoice, @[
                @[t1, makeVoice(84, 100)],
                @[t2, makeVoice(90, 100)],
                @[t3, makeVoice(76, 100)],
            ]),
        ]);

        SGAlbumSound *sound = SGAlbumSoundBuild(@"spotify:album:abc", @[t1, t2, t3], @[reply]);
        assert(sound.tracks.count == 3);
        assert(sound.tracksWithSound == 3);
        assert(sound.minBPM == 124);
        assert(sound.maxBPM == 130);
        assert(sound.meanBPM == 127);
        assert(sound.minVocalPct == 76);
        assert(sound.maxVocalPct == 90);
        assert(sound.meanVocalPct == 83);
        assert([sound.dominantKey isEqualToString:@"Am"]);

        // Genres ranked by album-wide presence-weighted score:
        // House: (0.84 + 0.66 + 0.72) / 3 = 74% (3/3)
        // Electro Pop: 0.80 / 3 = 27% (1/3)
        // Club: 0.71 / 3 = 24% (1/3)
        // Dark: 0.64 / 3 = 21% (1/3)
        assert(sound.genres.count == 4);
        assert([sound.genres[0].name isEqualToString:@"House"]);
        assert(sound.genres[0].percent == 74);
        assert(sound.genres[0].trackCount == 3);
        assert([sound.genres[1].name isEqualToString:@"Electro Pop"]);
        assert(sound.genres[1].percent == 27);

        // Lead genre buckets: 2 House (t1, t3), 1 Electro Pop (t2)
        assert(sound.leadBuckets.count == 2);
        assert([sound.leadBuckets[0].name isEqualToString:@"House"]);
        assert(sound.leadBuckets[0].count == 2);
        assert([sound.leadBuckets[1].name isEqualToString:@"Electro Pop"]);
        assert(sound.leadBuckets[1].count == 1);

        // Track 3 checks
        SGAlbumTrackSound *tr3 = sound.tracks[2];
        assert(tr3.number == 3);
        assert([tr3.title isEqualToString:@"Subway Lullaby"]);
        assert(tr3.bpm == 124);
        assert([tr3.key isEqualToString:@"Fm"]);
        assert(tr3.vocalPct == 76);
        assert(tr3.tags.count == 2);
        assert([tr3.tags[1].name isEqualToString:@"Dark"]);
        assert(tr3.tags[1].trackCount == 1);

        // 4. Empty / missing data gracefully handled
        SGAlbumSound *empty = SGAlbumSoundBuild(@"spotify:album:empty", @[t1], @[]);
        assert(empty.tracks.count == 1);
        assert(empty.genres.count == 0);
        assert(empty.minBPM == 0);
        assert(empty.meanVocalPct == -1);
        assert(empty.dominantKey == nil);
    }
    return 0;
}
