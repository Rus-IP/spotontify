#import "SGAlbumSound.h"
#import "SGExtendedMetadata.h"
#import "Shared/AdBlock/Protobuf.h"
#import <math.h>

// Protobuf field numbers matching Spotify's extended-metadata payloads (verified live on 9.2.10).
enum {
    kTrackTitleField = 2,
    kDescEntryField = 1,
    kDescWordField = 1,
    kDescWeightField = 2,
    kTempoValueField = 1,
    kTempoKeyContainerField = 2,
    kTempoCamelotSubField = 3,
    kTempoCamelotTextField = 1,
    kVoiceSamplesField = 5,
    kVoiceThreshold = 50,
};

static const NSUInteger kMaxAlbumGenres = 16;

@interface SGAlbumTagWeight ()
@property (nonatomic, copy, readwrite) NSString *raw;
@property (nonatomic, copy, readwrite) NSString *name;
@property (nonatomic, copy, readwrite) NSString *shortName;
@property (nonatomic, readwrite) NSInteger percent;
@property (nonatomic, readwrite) NSUInteger trackCount;
@end
@implementation SGAlbumTagWeight
@end

@interface SGAlbumLeadBucket ()
@property (nonatomic, copy, readwrite) NSString *name;
@property (nonatomic, copy, readwrite) NSString *shortName;
@property (nonatomic, readwrite) NSUInteger count;
@end
@implementation SGAlbumLeadBucket
@end

@interface SGAlbumTrackSound ()
@property (nonatomic, readwrite) NSUInteger number;
@property (nonatomic, copy, readwrite) NSString *uri;
@property (nonatomic, copy, readwrite) NSString *title;
@property (nonatomic, readwrite) NSInteger bpm;
@property (nonatomic, copy, readwrite) NSString *key;
@property (nonatomic, readwrite) NSInteger vocalPct;
@property (nonatomic, copy, readwrite) NSArray<SGAlbumTagWeight *> *tags;
@end
@implementation SGAlbumTrackSound
@end

@interface SGAlbumSound ()
@property (nonatomic, copy, readwrite) NSString *albumURI;
@property (nonatomic, copy, readwrite) NSArray<SGAlbumTrackSound *> *tracks;
@property (nonatomic, copy, readwrite) NSArray<SGAlbumTagWeight *> *genres;
@property (nonatomic, copy, readwrite) NSArray<SGAlbumLeadBucket *> *leadBuckets;
@property (nonatomic, readwrite) NSInteger minBPM;
@property (nonatomic, readwrite) NSInteger maxBPM;
@property (nonatomic, readwrite) NSInteger meanBPM;
@property (nonatomic, copy, readwrite) NSString *dominantKey;
@property (nonatomic, readwrite) NSInteger minVocalPct;
@property (nonatomic, readwrite) NSInteger maxVocalPct;
@property (nonatomic, readwrite) NSInteger meanVocalPct;
@property (nonatomic, readwrite) NSUInteger tracksWithSound;
@end
@implementation SGAlbumSound
@end

NSString *SGAlbumSoundKeyFromCamelot(NSString *camelot) {
    NSString *clean = [camelot stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].uppercaseString;
    if (clean.length < 2 || clean.length > 3) return nil;
    unichar mode = [clean characterAtIndex:clean.length - 1];
    if (mode != 'A' && mode != 'B') return nil;
    NSString *digits = [clean substringToIndex:clean.length - 1];
    for (NSUInteger i = 0; i < digits.length; i++) {
        unichar ch = [digits characterAtIndex:i];
        if (ch < '0' || ch > '9') return nil;
    }
    NSInteger num = digits.integerValue;
    if (num < 1 || num > 12) return nil;
    static NSString *const kMinor[12] = {
        @"Abm", @"Ebm", @"Bbm", @"Fm", @"Cm", @"Gm",
        @"Dm", @"Am", @"Em", @"Bm", @"F#m", @"C#m"
    };
    static NSString *const kMajor[12] = {
        @"B", @"Gb", @"Db", @"Ab", @"Eb", @"Bb",
        @"F", @"C", @"G", @"D", @"A", @"E"
    };
    return mode == 'A' ? kMinor[num - 1] : kMajor[num - 1];
}

NSString *SGAlbumSoundFormatTag(NSString *raw) {
    NSString *trimmed = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!trimmed.length) return @"";
    NSString *lower = trimmed.lowercaseString;
    static NSDictionary<NSString *, NSString *> *kExact;
    static dispatch_once_t onceExact;
    dispatch_once(&onceExact, ^{
        kExact = @{
            @"edm": @"EDM",
            @"r&b": @"R&B",
            @"rnb": @"R&B",
            @"idm": @"IDM",
            @"dnb": @"DnB",
            @"k-pop": @"K-Pop",
            @"j-pop": @"J-Pop",
            @"c-pop": @"C-Pop",
            @"lo-fi": @"Lo-Fi",
            @"lofi": @"Lo-Fi",
            @"hi-nrg": @"Hi-NRG",
            @"hip hop": @"Hip-Hop",
            @"hip-hop": @"Hip-Hop",
            @"electropop": @"Electro Pop",
            @"electro-pop": @"Electro Pop",
            @"synth-pop": @"Synth-Pop",
            @"nu-disco": @"Nu-Disco",
            @"post-punk": @"Post-Punk",
            @"post-rock": @"Post-Rock",
            @"alt-rock": @"Alt-Rock",
            @"uk garage": @"UK Garage",
            @"uk drill": @"UK Drill",
            @"drum and bass": @"Drum & Bass",
            @"mpb": @"MPB",
        };
    });
    NSString *exact = kExact[lower];
    if (exact) return exact;

    static NSDictionary<NSString *, NSString *> *kWordMap;
    static dispatch_once_t onceWords;
    dispatch_once(&onceWords, ^{
        kWordMap = @{
            @"edm": @"EDM",
            @"r&b": @"R&B",
            @"idm": @"IDM",
            @"uk": @"UK",
            @"us": @"US",
            @"dj": @"DJ",
            @"dnb": @"DnB",
            @"nyc": @"NYC",
            @"la": @"LA",
            @"ost": @"OST",
        };
    });

    NSArray<NSString *> *parts = [lower componentsSeparatedByString:@" "];
    NSMutableArray<NSString *> *out = [NSMutableArray arrayWithCapacity:parts.count];
    for (NSString *part in parts) {
        if (!part.length) continue;
        NSString *mapped = kWordMap[part];
        if (mapped) {
            [out addObject:mapped];
            continue;
        }
        if ([part containsString:@"-"]) {
            NSArray<NSString *> *subs = [part componentsSeparatedByString:@"-"];
            NSMutableArray<NSString *> *subOut = [NSMutableArray arrayWithCapacity:subs.count];
            for (NSString *sub in subs) {
                if (!sub.length) continue;
                NSString *sm = kWordMap[sub];
                if (sm) [subOut addObject:sm];
                else [subOut addObject:[[sub substringToIndex:1].uppercaseString stringByAppendingString:[sub substringFromIndex:1]]];
            }
            [out addObject:[subOut componentsJoinedByString:@"-"]];
        } else {
            [out addObject:[[part substringToIndex:1].uppercaseString stringByAppendingString:[part substringFromIndex:1]]];
        }
    }
    return [out componentsJoinedByString:@" "];
}

NSString *SGAlbumSoundShortTag(NSString *formatted) {
    if (!formatted.length) return @"";
    static NSDictionary<NSString *, NSString *> *kShort;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        kShort = @{
            @"Electro Pop": @"El. Pop",
            @"Electronic": @"Electr.",
            @"Energetic": @"Energ.",
            @"Alternative Rock": @"Alt. Rock",
            @"Alternative": @"Alt.",
            @"Contemporary R&B": @"R&B",
            @"Drum & Bass": @"DnB",
            @"Instrumental": @"Instr.",
            @"Experimental": @"Exper.",
            @"Atmospheric": @"Atmos.",
            @"Psychedelic": @"Psych.",
            @"Melancholic": @"Melanch.",
        };
    });
    return kShort[formatted] ?: formatted;
}

static NSInteger parseVocalPercent(NSArray<SGPBField *> *voice) {
    NSData *values = SGPBFirst(voice, kVoiceSamplesField).payload;
    if (!values.length) return -1;
    const uint8_t *heard = values.bytes;
    NSUInteger sung = 0;
    for (NSUInteger i = 0; i < values.length; i++) {
        if (heard[i] > 100) return -1;
        if (heard[i] >= kVoiceThreshold) sung++;
    }
    return (NSInteger)llround((double)sung * 100.0 / (double)values.length);
}

static NSDictionary<NSString *, NSNumber *> *parseDescriptorWeights(NSArray<SGPBField *> *message) {
    NSMutableDictionary<NSString *, NSNumber *> *words = [NSMutableDictionary dictionary];
    for (SGPBField *field in message) {
        if (field.number != kDescEntryField || field.wire != 2 || !field.payload.length) continue;
        NSArray<SGPBField *> *one = SGPBParse(field.payload);
        if (!one) continue;
        NSString *word = SGPBText(SGPBFirst(one, kDescWordField));
        NSData *data = SGPBFirst(one, kDescWeightField).payload;
        float weight = 0;
        if (data.length == sizeof weight) memcpy(&weight, data.bytes, sizeof weight);
        if (word.length && weight > 0 && isfinite(weight)) {
            NSString *norm = [word stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString;
            if (norm.length) {
                NSNumber *prev = words[norm];
                if (!prev || weight > prev.floatValue) words[norm] = @(MIN(1.0f, weight));
            }
        }
    }
    return words;
}

static void parseTempoAndKey(NSArray<SGPBField *> *message, NSInteger *outBPM, NSString **outKey) {
    NSData *tempoData = SGPBFirst(message, kTempoValueField).payload;
    double beats = 0;
    if (tempoData.length == sizeof beats) memcpy(&beats, tempoData.bytes, sizeof beats);
    if (isfinite(beats) && beats >= 20 && beats <= 320) *outBPM = (NSInteger)llround(beats);

    NSData *keyBox = SGPBFirst(message, kTempoKeyContainerField).payload;
    if (keyBox.length) {
        NSArray<SGPBField *> *keyFields = SGPBParse(keyBox);
        NSData *camelotBox = keyFields ? SGPBFirst(keyFields, kTempoCamelotSubField).payload : nil;
        NSArray<SGPBField *> *camelotFields = camelotBox.length ? SGPBParse(camelotBox) : nil;
        NSString *camelot = camelotFields ? SGPBText(SGPBFirst(camelotFields, kTempoCamelotTextField)) : nil;
        NSString *musical = camelot.length ? SGAlbumSoundKeyFromCamelot(camelot) : nil;
        if (musical.length) *outKey = musical;
    }
}

SGAlbumSound *SGAlbumSoundBuild(NSString *albumURI,
                                NSArray<NSString *> *orderedURIs,
                                NSArray<NSData *> *metadataReplies) {
    NSMutableDictionary<NSString *, NSString *> *titles = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSDictionary<NSString *, NSNumber *> *> *rawTags = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSNumber *> *bpms = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *keys = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSNumber *> *vocals = [NSMutableDictionary dictionary];

    for (NSData *reply in metadataReplies) {
        if (!reply.length) continue;
        SGMetadataEach(reply, ^(NSString *uri, uint64_t kind, NSArray<SGPBField *> *message) {
            if (!uri.length || !message.count) return;
            if (kind == SGMetadataTrack) {
                NSString *name = SGPBText(SGPBFirst(message, kTrackTitleField));
                if (name.length) titles[uri] = name;
            } else if (kind == SGMetadataDescriptor) {
                NSDictionary<NSString *, NSNumber *> *w = parseDescriptorWeights(message);
                if (w.count) rawTags[uri] = w;
            } else if (kind == SGMetadataTempo) {
                NSInteger bpm = 0;
                NSString *key = nil;
                parseTempoAndKey(message, &bpm, &key);
                if (bpm > 0) bpms[uri] = @(bpm);
                if (key.length) keys[uri] = key;
            } else if (kind == SGMetadataVoice) {
                NSInteger pct = parseVocalPercent(message);
                if (pct >= 0) vocals[uri] = @(pct);
            }
        });
    }

    // Track frequency and summed weight per formatted display tag across the album.
    // Normalizing by formatted display name merges synonyms such as "electropop" and "electro pop".
    NSMutableDictionary<NSString *, NSNumber *> *tagWeightSum = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSNumber *> *tagTrackCount = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *tagRawFirst = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSNumber *> *leadCounts = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSNumber *> *keyCounts = [NSMutableDictionary dictionary];

    NSUInteger tracksWithDesc = 0;
    NSInteger minBPM = 0, maxBPM = 0;
    long long bpmSum = 0;
    NSUInteger bpmCount = 0;
    NSInteger minVocal = -1, maxVocal = -1;
    long long vocalSum = 0;
    NSUInteger vocalCount = 0;

    // First pass: per-track deduplicated tag lists + album totals.
    NSMutableArray<NSArray<NSDictionary *> *> *perTrackRaw = [NSMutableArray arrayWithCapacity:orderedURIs.count];
    for (NSString *uri in orderedURIs) {
        NSDictionary<NSString *, NSNumber *> *weights = rawTags[uri];
        NSMutableDictionary<NSString *, NSDictionary *> *byName = [NSMutableDictionary dictionary];
        for (NSString *raw in weights) {
            NSString *formatted = SGAlbumSoundFormatTag(raw);
            if (!formatted.length) continue;
            double w = weights[raw].doubleValue;
            NSDictionary *prev = byName[formatted];
            if (!prev || w > [prev[@"w"] doubleValue]) {
                byName[formatted] = @{@"raw": raw, @"name": formatted, @"w": @(w)};
            }
        }
        NSArray<NSDictionary *> *sorted = [byName.allValues sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            double wa = [a[@"w"] doubleValue], wb = [b[@"w"] doubleValue];
            if (wa > wb) return NSOrderedAscending;
            if (wa < wb) return NSOrderedDescending;
            NSString *na = a[@"name"] ?: @"";
            NSString *nb = b[@"name"] ?: @"";
            return [na compare:nb];
        }];
        [perTrackRaw addObject:sorted];
        if (sorted.count) {
            tracksWithDesc++;
            NSString *lead = sorted.firstObject[@"name"];
            if (lead.length) leadCounts[lead] = @(leadCounts[lead].unsignedIntegerValue + 1);
            for (NSDictionary *entry in sorted) {
                NSString *name = entry[@"name"];
                double w = [entry[@"w"] doubleValue];
                tagWeightSum[name] = @(tagWeightSum[name].doubleValue + w);
                tagTrackCount[name] = @(tagTrackCount[name].unsignedIntegerValue + 1);
                if (!tagRawFirst[name]) tagRawFirst[name] = entry[@"raw"];
            }
        }
        NSInteger bpm = bpms[uri].integerValue;
        if (bpm > 0) {
            minBPM = minBPM == 0 ? bpm : MIN(minBPM, bpm);
            maxBPM = MAX(maxBPM, bpm);
            bpmSum += bpm;
            bpmCount++;
        }
        NSString *key = keys[uri];
        if (key.length) keyCounts[key] = @(keyCounts[key].unsignedIntegerValue + 1);
        NSNumber *vNum = vocals[uri];
        if (vNum != nil) {
            NSInteger v = vNum.integerValue;
            minVocal = minVocal < 0 ? v : MIN(minVocal, v);
            maxVocal = maxVocal < 0 ? v : MAX(maxVocal, v);
            vocalSum += v;
            vocalCount++;
        }
    }

    // Build ordered tracks with album-wide trackCount stamped onto each tag.
    NSMutableArray<SGAlbumTrackSound *> *trackModels = [NSMutableArray arrayWithCapacity:orderedURIs.count];
    for (NSUInteger i = 0; i < orderedURIs.count; i++) {
        NSString *uri = orderedURIs[i];
        SGAlbumTrackSound *tr = [SGAlbumTrackSound new];
        tr.number = i + 1;
        tr.uri = uri;
        tr.title = titles[uri] ?: @"";
        tr.bpm = bpms[uri].integerValue;
        tr.key = keys[uri];
        tr.vocalPct = vocals[uri] != nil ? vocals[uri].integerValue : -1;

        NSArray<NSDictionary *> *entries = perTrackRaw[i];
        NSMutableArray<SGAlbumTagWeight *> *tags = [NSMutableArray arrayWithCapacity:entries.count];
        for (NSDictionary *entry in entries) {
            NSString *name = entry[@"name"];
            SGAlbumTagWeight *tw = [SGAlbumTagWeight new];
            tw.raw = entry[@"raw"];
            tw.name = name;
            tw.shortName = SGAlbumSoundShortTag(name);
            tw.percent = (NSInteger)llround([entry[@"w"] doubleValue] * 100.0);
            tw.trackCount = tagTrackCount[name].unsignedIntegerValue;
            [tags addObject:tw];
        }
        tr.tags = tags;
        [trackModels addObject:tr];
    }

    // Build album-level genre mosaic entries ranked by album-wide presence-weighted score.
    NSUInteger denom = MAX(tracksWithDesc, (NSUInteger)1);
    NSArray<NSString *> *genreNames = [tagWeightSum.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        double sa = tagWeightSum[a].doubleValue, sb = tagWeightSum[b].doubleValue;
        if (fabs(sa - sb) > 1e-6) return sa > sb ? NSOrderedAscending : NSOrderedDescending;
        NSUInteger ca = tagTrackCount[a].unsignedIntegerValue, cb = tagTrackCount[b].unsignedIntegerValue;
        if (ca != cb) return ca > cb ? NSOrderedAscending : NSOrderedDescending;
        return [a compare:b];
    }];
    NSMutableArray<SGAlbumTagWeight *> *genres = [NSMutableArray array];
    for (NSString *name in genreNames) {
        if (genres.count >= kMaxAlbumGenres) break;
        NSInteger pct = (NSInteger)llround((tagWeightSum[name].doubleValue / (double)denom) * 100.0);
        if (pct < 1) continue;
        SGAlbumTagWeight *g = [SGAlbumTagWeight new];
        g.raw = tagRawFirst[name] ?: name.lowercaseString;
        g.name = name;
        g.shortName = SGAlbumSoundShortTag(name);
        g.percent = MIN(100, pct);
        g.trackCount = tagTrackCount[name].unsignedIntegerValue;
        [genres addObject:g];
    }

    // Build lead-genre track count buckets (for the 4C block).
    NSArray<NSString *> *bucketNames = [leadCounts.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        NSUInteger ca = leadCounts[a].unsignedIntegerValue, cb = leadCounts[b].unsignedIntegerValue;
        if (ca != cb) return ca > cb ? NSOrderedAscending : NSOrderedDescending;
        double sa = tagWeightSum[a].doubleValue, sb = tagWeightSum[b].doubleValue;
        if (fabs(sa - sb) > 1e-6) return sa > sb ? NSOrderedAscending : NSOrderedDescending;
        return [a compare:b];
    }];
    NSMutableArray<SGAlbumLeadBucket *> *buckets = [NSMutableArray arrayWithCapacity:bucketNames.count];
    for (NSString *name in bucketNames) {
        SGAlbumLeadBucket *b = [SGAlbumLeadBucket new];
        b.name = name;
        b.shortName = SGAlbumSoundShortTag(name);
        b.count = leadCounts[name].unsignedIntegerValue;
        [buckets addObject:b];
    }

    // Dominant key (mode across tracks with a known key; ties break by earliest track).
    NSString *dominantKey = nil;
    NSUInteger dominantCount = 0;
    for (SGAlbumTrackSound *tr in trackModels) {
        if (!tr.key.length) continue;
        NSUInteger c = keyCounts[tr.key].unsignedIntegerValue;
        if (c > dominantCount) {
            dominantCount = c;
            dominantKey = tr.key;
        }
    }

    SGAlbumSound *sound = [SGAlbumSound new];
    sound.albumURI = albumURI ?: @"";
    sound.tracks = trackModels;
    sound.genres = genres;
    sound.leadBuckets = buckets;
    sound.minBPM = minBPM;
    sound.maxBPM = maxBPM;
    sound.meanBPM = bpmCount ? (NSInteger)llround((double)bpmSum / (double)bpmCount) : 0;
    sound.dominantKey = dominantKey;
    sound.minVocalPct = minVocal;
    sound.maxVocalPct = maxVocal;
    sound.meanVocalPct = vocalCount ? (NSInteger)llround((double)vocalSum / (double)vocalCount) : -1;
    sound.tracksWithSound = tracksWithDesc;
    return sound;
}
