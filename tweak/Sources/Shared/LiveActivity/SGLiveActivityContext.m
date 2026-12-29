#import "SGLiveActivityContext.h"

static NSString *const kSpotifyDJURI = @"spotify:playlist:37i9dQZF1EYkqdzj48dyYq";

static NSString *trimmedString(id value) {
    if (![value isKindOfClass:NSString.class]) return nil;
    NSString *trimmed = [(NSString *)value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return trimmed.length ? trimmed : nil;
}

static NSString *openableSpotifyURI(NSString *uri) {
    NSString *trimmed = trimmedString(uri);
    if (!trimmed || ![trimmed hasPrefix:@"spotify:"]) return nil;
    if ([trimmed rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].location != NSNotFound) return nil;
    return [NSURL URLWithString:trimmed] ? trimmed : nil;
}

static BOOL isTrueFlag(id value) {
    if ([value isKindOfClass:NSNumber.class]) return [(NSNumber *)value boolValue];
    if ([value isKindOfClass:NSString.class]) {
        NSString *lower = trimmedString(value).lowercaseString;
        return [lower isEqualToString:@"true"] || [lower isEqualToString:@"1"];
    }
    return NO;
}

void SGLiveActivityStripContextResolve(NSString *contextURI,
                                       NSString *provider,
                                       NSDictionary *contextMetadata,
                                       NSString *trackURI,
                                       NSDictionary *trackMetadata,
                                       NSString *artistName,
                                       NSString *playOriginFeature,
                                       NSString *playOriginViewURI,
                                       NSString **outURI,
                                       NSString **outName,
                                       NSString **outKind) {
    if (outURI) *outURI = nil;
    if (outName) *outName = nil;
    if (outKind) *outKind = nil;

    NSString *context = trimmedString(contextURI);
    NSString *prov = trimmedString(provider);
    NSString *track = trimmedString(trackURI);
    NSString *originFeature = trimmedString(playOriginFeature);
    NSString *originView = trimmedString(playOriginViewURI);
    NSDictionary *ctxMeta = [contextMetadata isKindOfClass:NSDictionary.class] ? contextMetadata : nil;
    NSDictionary *trkMeta = [trackMetadata isKindOfClass:NSDictionary.class] ? trackMetadata : nil;

    NSString *contextTitle = trimmedString(ctxMeta[@"context_description"]) ?: trimmedString(ctxMeta[@"context_title"]);
    NSString *albumTitle = trimmedString(trkMeta[@"album_title"]);
    NSString *artist = trimmedString(artistName);

    NSString *uri = nil;
    NSString *name = nil;
    NSString *kind = nil;

    if ([prov isEqualToString:@"autoplay"] || isTrueFlag(trkMeta[@"autoplay.is_autoplay"])) {
        name = @"Recommended";
        kind = @"autoplay";
    } else if ([prov isEqualToString:@"queue"] || isTrueFlag(trkMeta[@"is_queued"])) {
        name = @"Queue";
        kind = @"queue";
    } else if ([context isEqualToString:kSpotifyDJURI] ||
               ([context containsString:@":playlist:"] && trimmedString(trkMeta[@"segment"]) != nil)) {
        uri = openableSpotifyURI(context);
        name = contextTitle ?: @"DJ";
        kind = @"dj";
    } else if ([context containsString:@":collection"] && [context containsString:@"your-episodes"]) {
        uri = openableSpotifyURI(context);
        name = contextTitle ?: @"Your Episodes";
        kind = @"show";
    } else if ([context containsString:@":collection"]) {
        uri = openableSpotifyURI(context);
        name = contextTitle ?: @"Liked Songs";
        kind = @"collection";
    } else if ([context hasPrefix:@"spotify:album:"]) {
        uri = openableSpotifyURI(context);
        name = contextTitle ?: albumTitle ?: @"Album";
        kind = @"album";
    } else if ([context hasPrefix:@"spotify:artist:"]) {
        uri = openableSpotifyURI(context);
        name = contextTitle ?: artist ?: @"Artist";
        kind = @"artist";
    } else if ([context containsString:@":playlist:"]) {
        uri = openableSpotifyURI(context);
        name = contextTitle ?: @"Playlist";
        kind = @"playlist";
    } else if ([context hasPrefix:@"spotify:station:"] || [context hasPrefix:@"spotify:radio:"]) {
        uri = openableSpotifyURI(context);
        name = contextTitle ?: @"Radio";
        kind = @"radio";
    } else if ([context hasPrefix:@"spotify:show:"]) {
        uri = openableSpotifyURI(context);
        name = contextTitle ?: albumTitle ?: @"Podcast";
        kind = @"show";
    } else if ([context hasPrefix:@"spotify:audiobook:"]) {
        uri = openableSpotifyURI(context);
        name = contextTitle ?: albumTitle ?: @"Audiobook";
        kind = @"audiobook";
    } else if ([context hasPrefix:@"spotify:search:"] ||
               [originView hasPrefix:@"spotify:search:"] ||
               [originFeature isEqualToString:@"search"]) {
        name = @"Search";
        kind = @"search";
    } else if ([context hasPrefix:@"spotify:local:"] ||
               [track hasPrefix:@"spotify:local:"] ||
               [context containsString:@"local-files"] ||
               [originView containsString:@"local-files"]) {
        name = @"Local Files";
        kind = @"local";
    } else if ([track hasPrefix:@"spotify:episode:"]) {
        name = contextTitle ?: albumTitle ?: @"Podcast";
        kind = @"show";
    } else if (contextTitle.length) {
        name = contextTitle;
        kind = @"track";
    } else if (albumTitle.length) {
        name = albumTitle;
        kind = @"album";
    } else {
        name = @"Now Playing";
        kind = @"track";
    }

    if (outURI) *outURI = uri;
    if (outName) *outName = name;
    if (outKind) *outKind = kind;
}
