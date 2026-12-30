// Temporary diagnostic probe [DIAG:album-genres] (Mode C, 0 UI changes).
// Logs raw Spotify extended-metadata responses (ALBUM_V4, TRACK_DESCRIPTOR, ARTIST_V4, TRACK_V4, CONCEPT)
// once per opened album page so live genre/descriptor payloads can be inspected via Share diagnostics.
#import <UIKit/UIKit.h>
#import <math.h>
#import <objc/message.h>
#import "Core/SGCore.h"
#import "Shared/AdBlock/Protobuf.h"
#import "SpotifyMetadata.h"

@interface SGAlbumQueuePage : NSObject
+ (NSString *)albumURI:(id)controller;
@end

enum {
    kKindDescriptor = 6,
    kKindArtistV4 = 8,
    kKindAlbumV4 = 9,
    kKindTrackV4 = 10,
    kKindConcept = 84,
};

// BatchedExtensionResponse / EntityExtensionDataArray / EntityExtensionData / google.protobuf.Any.
enum {
    kPBReplyArrays = 2,
    kPBArrayHeader = 1,
    kPBArrayKind = 2,
    kPBArrayData = 3,
    kPBArrayStatus = 1,
    kPBDataHeader = 1,
    kPBDataURI = 2,
    kPBDataAny = 3,
    kPBDataStatus = 1,
    kPBAnyType = 1,
    kPBAnyValue = 2,
};

static const NSUInteger kMaxProbedTracks = 15;
static const NSUInteger kMaxProbedArtists = 5;
static const NSUInteger kMaxDumpStrings = 40;
static const NSUInteger kMaxAggTags = 40;
static const NSUInteger kMaxStringLen = 120;
static const NSUInteger kMaxDisplayLen = 80;
static const NSUInteger kMaxNestedLen = 4096;

static NSMutableSet<NSString *> *seenAlbums(void) {
    static NSMutableSet<NSString *> *set;
    if (!set) set = [NSMutableSet set];
    return set;
}

static NSMutableSet<NSString *> *seenArtists(void) {
    static NSMutableSet<NSString *> *set;
    if (!set) set = [NSMutableSet set];
    return set;
}

static void forEachExtension(NSData *reply, void (^visit)(uint64_t kind, uint64_t providerStatus, NSString *uri, uint64_t itemStatus, NSString *typeURL, NSData *value)) {
    NSArray<SGPBField *> *root = SGPBParse(reply);
    if (!root) return;
    for (SGPBField *arrayField in root) {
        if (arrayField.number != kPBReplyArrays || arrayField.wire != 2) continue;
        NSArray<SGPBField *> *array = SGPBParse(arrayField.payload);
        if (!array) continue;
        uint64_t kind = SGPBFirst(array, kPBArrayKind).varint;
        SGPBField *headerField = SGPBFirst(array, kPBArrayHeader);
        NSArray<SGPBField *> *arrayHeader = headerField.payload ? SGPBParse(headerField.payload) : nil;
        SGPBField *providerField = arrayHeader ? SGPBFirst(arrayHeader, kPBArrayStatus) : nil;
        uint64_t providerStatus = providerField ? providerField.varint : 200;
        BOOL sawItem = NO;
        for (SGPBField *dataField in array) {
            if (dataField.number != kPBArrayData || dataField.wire != 2) continue;
            sawItem = YES;
            NSArray<SGPBField *> *data = SGPBParse(dataField.payload);
            if (!data) continue;
            NSString *uri = SGPBText(SGPBFirst(data, kPBDataURI)) ?: @"";
            SGPBField *itemHeaderField = SGPBFirst(data, kPBDataHeader);
            NSArray<SGPBField *> *itemHeader = itemHeaderField.payload ? SGPBParse(itemHeaderField.payload) : nil;
            uint64_t itemStatus = itemHeader ? SGPBFirst(itemHeader, kPBDataStatus).varint : 0;
            SGPBField *anyField = SGPBFirst(data, kPBDataAny);
            NSArray<SGPBField *> *any = anyField.payload ? SGPBParse(anyField.payload) : nil;
            NSString *typeURL = any ? (SGPBText(SGPBFirst(any, kPBAnyType)) ?: @"") : @"";
            NSData *value = any ? SGPBFirst(any, kPBAnyValue).payload : nil;
            visit(kind, providerStatus, uri, itemStatus, typeURL, value);
        }
        if (!sawItem) {
            visit(kind, providerStatus, @"", 0, @"", nil);
        }
    }
}

static NSString *printableString(SGPBField *field) {
    NSString *text = SGPBText(field);
    if (!text || text.length < 1 || text.length > kMaxStringLen) return nil;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if ((c < 0x20 && c != '\t' && c != '\n' && c != '\r') || c == 0xFFFD) return nil;
    }
    // A nested submessage starting with field 1 wire 2 (0x0a) can look like a '\n'-prefixed UTF-8 string.
    if ([text hasPrefix:@"\n"] && field.payload && SGPBParse(field.payload).count > 0) return nil;
    return text;
}

static NSString *sanitizeForLog(NSString *text) {
    NSString *single = [text stringByReplacingOccurrencesOfString:@"[\\r\\n\\t]+"
                                                       withString:@" "
                                                          options:NSRegularExpressionSearch
                                                            range:NSMakeRange(0, text.length)];
    if (single.length <= kMaxDisplayLen) return single;
    NSUInteger end = [single rangeOfComposedCharacterSequenceAtIndex:kMaxDisplayLen].location;
    return [[single substringToIndex:end] stringByAppendingString:@"..."];
}

static void dumpStrings(NSData *payload, NSString *prefix, int depth, NSMutableArray<NSString *> *out, NSUInteger limit) {
    if (!payload.length || depth > 2 || out.count >= limit) return;
    NSArray<SGPBField *> *fields = SGPBParse(payload);
    if (!fields.count) return;
    for (SGPBField *field in fields) {
        if (out.count >= limit) break;
        if (field.wire != 2 || !field.payload.length) continue;
        NSString *text = printableString(field);
        if (text) {
            [out addObject:[NSString stringWithFormat:@"%@f%u=\"%@\"", prefix, field.number, sanitizeForLog(text)]];
        } else if (depth < 2 && field.payload.length >= 2 && field.payload.length <= kMaxNestedLen) {
            NSArray<SGPBField *> *sub = SGPBParse(field.payload);
            if (sub.count > 0) {
                NSString *nextPrefix = [NSString stringWithFormat:@"%@f%u.", prefix, field.number];
                dumpStrings(field.payload, nextPrefix, depth + 1, out, limit);
            }
        }
    }
}

static NSString *kindsOfWord(NSArray<SGPBField *> *word) {
    NSMutableArray<NSString *> *kinds = [NSMutableArray array];
    for (SGPBField *field in word) {
        if (field.number != 3) continue;
        if (field.wire == 0) {
            [kinds addObject:[NSString stringWithFormat:@"%llu", field.varint]];
        } else if (field.wire == 2 && field.payload.length) {
            const uint8_t *bytes = field.payload.bytes;
            for (NSUInteger i = 0; i < field.payload.length; i++) {
                [kinds addObject:[NSString stringWithFormat:@"%u", (unsigned)bytes[i]]];
            }
        }
    }
    return [kinds componentsJoinedByString:@"/"];
}

static NSString *extraFieldsOfWord(NSArray<SGPBField *> *word) {
    NSMutableArray<NSString *> *extras = [NSMutableArray array];
    for (SGPBField *field in word) {
        if (field.number < 4) continue;
        NSString *tag = [NSString stringWithFormat:@"f%u", field.number];
        if (![extras containsObject:tag]) [extras addObject:tag];
    }
    return extras.count ? [NSString stringWithFormat:@"(+%@)", [extras componentsJoinedByString:@","]] : @"";
}

static NSString *formatWords(NSArray<SGPBField *> *message,
                             NSUInteger *outCount,
                             NSMutableDictionary<NSString *, NSNumber *> *weightSum,
                             NSMutableDictionary<NSString *, NSNumber *> *trackCount,
                             NSMutableDictionary<NSString *, NSString *> *kindMap) {
    NSMutableArray<NSDictionary *> *entries = [NSMutableArray array];
    NSMutableSet<NSString *> *seenInTrack = trackCount ? [NSMutableSet set] : nil;
    for (SGPBField *field in message) {
        if (field.number != 1 || field.wire != 2 || !field.payload.length) continue;
        NSArray<SGPBField *> *one = SGPBParse(field.payload);
        if (!one) continue;
        NSString *word = SGPBText(SGPBFirst(one, 1));
        NSData *weightData = SGPBFirst(one, 2).payload;
        float weight = 0;
        if (weightData.length == sizeof weight) memcpy(&weight, weightData.bytes, sizeof weight);
        if (!word.length || !isfinite(weight)) continue;
        NSString *kinds = kindsOfWord(one);
        NSString *extra = extraFieldsOfWord(one);
        [entries addObject:@{
            @"w": word,
            @"v": @(weight),
            @"k": kinds,
            @"e": extra,
        }];
        if (weightSum) {
            weightSum[word] = @(weightSum[word].doubleValue + weight);
        }
        if (trackCount && ![seenInTrack containsObject:word]) {
            [seenInTrack addObject:word];
            trackCount[word] = @(trackCount[word].unsignedIntegerValue + 1);
        }
        if (kindMap && kinds.length && !kindMap[word]) {
            kindMap[word] = kinds;
        }
    }
    [entries sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        float va = [a[@"v"] floatValue];
        float vb = [b[@"v"] floatValue];
        if (va > vb) return NSOrderedAscending;
        if (va < vb) return NSOrderedDescending;
        return [a[@"w"] compare:b[@"w"]];
    }];
    if (outCount) *outCount = entries.count;
    if (!entries.count) return @"(none)";
    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithCapacity:entries.count];
    for (NSDictionary *entry in entries) {
        int pct = (int)llroundf([entry[@"v"] floatValue] * 100.0f);
        NSString *w = sanitizeForLog(entry[@"w"]);
        NSString *k = entry[@"k"];
        NSString *e = entry[@"e"];
        [parts addObject:[NSString stringWithFormat:@"%@:%d:%@%@", w, pct, k, e]];
    }
    return [parts componentsJoinedByString:@", "];
}

static NSArray<NSString *> *extractArtistURIs(NSArray<SGPBField *> *fields, uint32_t artistFieldNum) {
    NSMutableArray<NSString *> *uris = [NSMutableArray array];
    for (SGPBField *field in fields) {
        if (field.number != artistFieldNum || field.wire != 2 || !field.payload.length) continue;
        NSArray<SGPBField *> *inner = SGPBParse(field.payload);
        NSData *gid = inner ? SGPBFirst(inner, 1).payload : nil;
        NSString *uri = gid ? SGMetadataURI(@"artist", gid) : nil;
        if (uri && ![uris containsObject:uri]) [uris addObject:uri];
    }
    return uris;
}

static NSString *stripQuery(NSString *uri) {
    if (!uri.length) return nil;
    NSRange cut = [uri rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"?#"]];
    return cut.location == NSNotFound ? uri : [uri substringToIndex:cut.location];
}

static BOOL isAlbumURI(NSString *uri) {
    return uri.length == 36 && [uri hasPrefix:@"spotify:album:"];
}

static NSString *albumURIFromController(UIViewController *vc, int depth) {
    if (!vc || depth > 4) return nil;
    NSString *fromQueue = stripQuery([SGAlbumQueuePage albumURI:vc]);
    if (isAlbumURI(fromQueue)) return fromQueue;
    for (NSString *name in @[@"spt_pageURI", @"URI"]) {
        SEL sel = NSSelectorFromString(name);
        if (![vc respondsToSelector:sel]) continue;
        id value = ((id (*)(id, SEL))objc_msgSend)(vc, sel);
        NSString *raw = [value isKindOfClass:NSURL.class] ? ((NSURL *)value).absoluteString
                      : [value isKindOfClass:NSString.class] ? (NSString *)value : nil;
        NSString *clean = stripQuery(raw);
        if (isAlbumURI(clean)) return clean;
    }
    for (UIViewController *child in vc.childViewControllers) {
        NSString *found = albumURIFromController(child, depth + 1);
        if (found) return found;
    }
    return nil;
}

static void probeArtists(NSString *albumURI, NSArray<NSString *> *artistURIs) {
    if (!artistURIs.count) return;
    NSMutableSet<NSString *> *seen = seenArtists();
    NSMutableArray<NSString *> *batch = [NSMutableArray array];
    for (NSString *uri in artistURIs) {
        if (!uri.length || [seen containsObject:uri]) continue;
        [seen addObject:uri];
        [batch addObject:uri];
        if (batch.count >= kMaxProbedArtists) break;
    }
    if (!batch.count) return;
    NSArray<NSNumber *> *kinds = @[@(kKindArtistV4), @(kKindDescriptor), @(kKindConcept)];
    SGSpotifyMetadata(SGMetadataRequest(batch, kinds), ^(NSData *data, NSInteger status, NSError *error) {
        NSMutableArray<NSString *> *lines = [NSMutableArray array];
        [lines addObject:[NSString stringWithFormat:@"artists(%@) count=%lu http=%ld err=%@",
                          albumURI, (unsigned long)batch.count, (long)status, SGErrorCode(error) ?: @"none"]];
        if (status == 200 && data.length) {
            forEachExtension(data, ^(uint64_t kind, uint64_t providerStatus, NSString *uri, uint64_t itemStatus, NSString *typeURL, NSData *value) {
                NSString *body = @"";
                if (value.length) {
                    if (kind == kKindDescriptor) {
                        NSArray<SGPBField *> *msg = SGPBParse(value);
                        NSUInteger count = 0;
                        NSString *words = msg ? formatWords(msg, &count, nil, nil, nil) : @"(parse-err)";
                        body = [NSString stringWithFormat:@"words(%lu)=%@", (unsigned long)count, words];
                    } else {
                        NSMutableArray<NSString *> *strings = [NSMutableArray array];
                        dumpStrings(value, @"", 0, strings, kMaxDumpStrings);
                        body = strings.count ? [strings componentsJoinedByString:@" "] : @"(no-strings)";
                    }
                }
                [lines addObject:[NSString stringWithFormat:@"  k=%llu ps=%llu st=%llu uri=%@ type=%@ len=%lu %@",
                                  kind, providerStatus, itemStatus, uri, typeURL, (unsigned long)value.length, body]];
            });
        }
        SGLogLong(@"[DIAG:album-genres]", [lines componentsJoinedByString:@"\n"]);
    });
}

static void probeAlbum(NSString *albumURI) {
    if (!isAlbumURI(albumURI)) return;
    NSMutableSet<NSString *> *seen = seenAlbums();
    if ([seen containsObject:albumURI]) return;
    [seen addObject:albumURI];

    SGLog(@"[DIAG:album-genres] start %@", albumURI);

    // Request 1: album entity extensions (ALBUM_V4, TRACK_DESCRIPTOR, CONCEPT).
    NSArray<NSNumber *> *albumKinds = @[@(kKindAlbumV4), @(kKindDescriptor), @(kKindConcept)];
    SGSpotifyMetadata(SGMetadataRequest(@[albumURI], albumKinds), ^(NSData *data, NSInteger status, NSError *error) {
        NSMutableArray<NSString *> *lines = [NSMutableArray array];
        NSMutableArray<NSString *> *albumArtists = [NSMutableArray array];
        [lines addObject:[NSString stringWithFormat:@"album(%@) http=%ld err=%@",
                          albumURI, (long)status, SGErrorCode(error) ?: @"none"]];
        if (status == 200 && data.length) {
            forEachExtension(data, ^(uint64_t kind, uint64_t providerStatus, NSString *uri, uint64_t itemStatus, NSString *typeURL, NSData *value) {
                NSString *body = @"";
                if (value.length) {
                    if (kind == kKindDescriptor) {
                        NSArray<SGPBField *> *msg = SGPBParse(value);
                        NSUInteger count = 0;
                        NSString *words = msg ? formatWords(msg, &count, nil, nil, nil) : @"(parse-err)";
                        body = [NSString stringWithFormat:@"words(%lu)=%@", (unsigned long)count, words];
                    } else {
                        if (kind == kKindAlbumV4) {
                            NSArray<SGPBField *> *albumMsg = SGPBParse(value);
                            if (albumMsg) {
                                for (NSString *aURI in extractArtistURIs(albumMsg, 3)) {
                                    if (![albumArtists containsObject:aURI]) [albumArtists addObject:aURI];
                                }
                            }
                        }
                        NSMutableArray<NSString *> *strings = [NSMutableArray array];
                        dumpStrings(value, @"", 0, strings, kMaxDumpStrings);
                        body = strings.count ? [strings componentsJoinedByString:@" "] : @"(no-strings)";
                    }
                }
                [lines addObject:[NSString stringWithFormat:@"  k=%llu ps=%llu st=%llu uri=%@ type=%@ len=%lu %@",
                                  kind, providerStatus, itemStatus, uri, typeURL, (unsigned long)value.length, body]];
            });
        }
        SGLogLong(@"[DIAG:album-genres]", [lines componentsJoinedByString:@"\n"]);
        if (albumArtists.count) {
            dispatch_async(dispatch_get_main_queue(), ^{
                probeArtists(albumURI, albumArtists);
            });
        }
    });

    // Request 2: album tracks -> TRACK_DESCRIPTOR + TRACK_V4.
    SGSpotifyAlbumTracks(albumURI, ^(NSArray<NSString *> *uris, NSString *reason) {
        if (!uris.count) {
            SGLog(@"[DIAG:album-genres] tracks %@ failed: %@", albumURI, reason ?: @"empty");
            return;
        }
        NSUInteger probeCount = MIN(uris.count, kMaxProbedTracks);
        NSArray<NSString *> *batch = [uris subarrayWithRange:NSMakeRange(0, probeCount)];
        NSArray<NSNumber *> *trackKinds = @[@(kKindDescriptor), @(kKindTrackV4)];
        SGSpotifyMetadata(SGMetadataRequest(batch, trackKinds), ^(NSData *data, NSInteger status, NSError *error) {
            NSMutableDictionary<NSString *, NSString *> *trackNames = [NSMutableDictionary dictionary];
            NSMutableDictionary<NSString *, NSString *> *descText = [NSMutableDictionary dictionary];
            NSMutableDictionary<NSString *, NSNumber *> *descCount = [NSMutableDictionary dictionary];
            NSMutableDictionary<NSString *, NSNumber *> *descStatus = [NSMutableDictionary dictionary];
            NSMutableDictionary<NSString *, NSNumber *> *weightSum = [NSMutableDictionary dictionary];
            NSMutableDictionary<NSString *, NSNumber *> *trackCount = [NSMutableDictionary dictionary];
            NSMutableDictionary<NSString *, NSString *> *kindMap = [NSMutableDictionary dictionary];
            NSMutableArray<NSString *> *trackArtists = [NSMutableArray array];
            __block NSString *descType = @"";
            __block uint64_t descProviderStatus = 0;
            __block NSUInteger tracksWithDesc = 0;

            if (status == 200 && data.length) {
                forEachExtension(data, ^(uint64_t kind, uint64_t providerStatus, NSString *uri, uint64_t itemStatus, NSString *typeURL, NSData *value) {
                    if (kind == kKindDescriptor) {
                        descProviderStatus = providerStatus;
                        if (typeURL.length && !descType.length) descType = typeURL;
                        if (!uri.length) return;
                        descStatus[uri] = @(itemStatus);
                        if (itemStatus == 200 && value.length) {
                            NSArray<SGPBField *> *msg = SGPBParse(value);
                            NSUInteger count = 0;
                            NSString *words = msg ? formatWords(msg, &count, weightSum, trackCount, kindMap) : @"(parse-err)";
                            descText[uri] = words;
                            descCount[uri] = @(count);
                            if (count > 0) tracksWithDesc++;
                        }
                    } else if (kind == kKindTrackV4 && itemStatus == 200 && uri.length && value.length) {
                        NSArray<SGPBField *> *trackMsg = SGPBParse(value);
                        if (!trackMsg) return;
                        NSString *name = SGPBText(SGPBFirst(trackMsg, 2));
                        if (name.length) trackNames[uri] = name;
                        for (NSString *aURI in extractArtistURIs(trackMsg, 4)) {
                            if (![trackArtists containsObject:aURI]) [trackArtists addObject:aURI];
                        }
                    }
                });
            }

            NSMutableArray<NSString *> *lines = [NSMutableArray array];
            [lines addObject:[NSString stringWithFormat:@"tracks %@ total=%lu probed=%lu withDesc=%lu http=%ld ps=%llu err=%@ descType=%@",
                              albumURI, (unsigned long)uris.count, (unsigned long)batch.count, (unsigned long)tracksWithDesc,
                              (long)status, descProviderStatus, SGErrorCode(error) ?: @"none", descType]];
            for (NSUInteger i = 0; i < batch.count; i++) {
                NSString *tURI = batch[i];
                NSString *safeName = sanitizeForLog(SGLogName(tURI, trackNames[tURI] ?: @"?"));
                NSNumber *st = descStatus[tURI];
                NSUInteger count = descCount[tURI].unsignedIntegerValue;
                NSString *words = descText[tURI] ?: @"(missing)";
                [lines addObject:[NSString stringWithFormat:@"  t[%lu] %@ \"%@\" status=%@ (%lu): %@",
                                  (unsigned long)i, tURI, safeName, st ? st.stringValue : @"?", (unsigned long)count, words]];
            }

            NSArray<NSString *> *sortedWords = [weightSum keysSortedByValueUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
                return [b compare:a];
            }];
            NSMutableArray<NSString *> *aggParts = [NSMutableArray array];
            NSUInteger denom = MAX(batch.count, (NSUInteger)1);
            for (NSUInteger i = 0; i < sortedWords.count && i < kMaxAggTags; i++) {
                NSString *word = sortedWords[i];
                int avgPct = (int)llround((weightSum[word].doubleValue / (double)denom) * 100.0);
                NSUInteger n = trackCount[word].unsignedIntegerValue;
                NSString *k = kindMap[word] ?: @"";
                [aggParts addObject:[NSString stringWithFormat:@"%@(avg=%d,n=%lu/%lu,k=%@)",
                                     sanitizeForLog(word), avgPct, (unsigned long)n, (unsigned long)batch.count, k]];
            }
            [lines addObject:[NSString stringWithFormat:@"AGG(%@): %@", albumURI,
                              aggParts.count ? [aggParts componentsJoinedByString:@"; "] : @"(none)"]];

            SGLogLong(@"[DIAG:album-genres]", [lines componentsJoinedByString:@"\n"]);
            if (trackArtists.count) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    probeArtists(albumURI, trackArtists);
                });
            }
        });
    });
}

static void maybeProbeController(UIViewController *page, BOOL scheduleRetry) {
    NSString *uri = albumURIFromController(page, 0);
    if (uri) {
        probeAlbum(uri);
        return;
    }
    if (!scheduleRetry || !page) return;
    __weak UIViewController *weakPage = page;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UIViewController *strongPage = weakPage;
        if (!strongPage) return;
        NSString *later = albumURIFromController(strongPage, 0);
        if (later) probeAlbum(later);
    });
}

%hook SPNavigationController

- (void)navigationController:(UINavigationController *)controller willShowViewController:(UIViewController *)page animated:(BOOL)animated {
    %orig;
    maybeProbeController(page, YES);
}

- (void)navigationController:(UINavigationController *)controller didShowViewController:(UIViewController *)page animated:(BOOL)animated {
    %orig;
    maybeProbeController(page, NO);
}

%end

%ctor {
    %init;
    SGRequireClasses(@[@"SPNavigationController"]);
}
