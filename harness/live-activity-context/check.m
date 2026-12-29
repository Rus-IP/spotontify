#import <Foundation/Foundation.h>
#import "Shared/LiveActivity/SGLiveActivityContext.h"

static int sPassed = 0;
static int sFailed = 0;

static BOOL eq(NSString *a, NSString *b) {
    return (a == b) || [a isEqualToString:b];
}

static void check(const char *label,
                  NSString *contextURI,
                  NSString *provider,
                  NSDictionary *contextMeta,
                  NSString *trackURI,
                  NSDictionary *trackMeta,
                  NSString *artistName,
                  NSString *originFeature,
                  NSString *originViewURI,
                  NSString *wantURI,
                  NSString *wantName,
                  NSString *wantKind) {
    NSString *gotURI = @"__unset__", *gotName = @"__unset__", *gotKind = @"__unset__";
    SGLiveActivityStripContextResolve(contextURI, provider, contextMeta, trackURI, trackMeta,
                                      artistName, originFeature, originViewURI,
                                      &gotURI, &gotName, &gotKind);
    if (eq(gotURI, wantURI) && eq(gotName, wantName) && eq(gotKind, wantKind)) {
        sPassed++;
    } else {
        sFailed++;
        fprintf(stderr, "FAIL [%s]:\n  got:  uri=%s name=%s kind=%s\n  want: uri=%s name=%s kind=%s\n",
                label,
                (gotURI ?: @"(nil)").UTF8String, (gotName ?: @"(nil)").UTF8String, (gotKind ?: @"(nil)").UTF8String,
                (wantURI ?: @"(nil)").UTF8String, (wantName ?: @"(nil)").UTF8String, (wantKind ?: @"(nil)").UTF8String);
    }
}

int main(void) {
    @autoreleasepool {
        // 1. Autoplay via provider
        check("autoplay-provider", @"spotify:album:abc", @"autoplay",
              @{@"context_description": @"The Magnificent Void"}, @"spotify:track:1",
              @{@"album_title": @"The Magnificent Void"}, @"Steve Roach", nil, nil,
              nil, @"Recommended", @"autoplay");

        // 2. Autoplay via metadata flag
        check("autoplay-meta", @"spotify:playlist:123", @"context",
              @{@"context_description": @"My List"}, @"spotify:track:1",
              @{@"autoplay.is_autoplay": @"true"}, @"Artist", nil, nil,
              nil, @"Recommended", @"autoplay");

        // 3. Manual queue via provider
        check("queue-provider", @"spotify:album:abc", @"queue",
              @{@"context_description": @"Album Name"}, @"spotify:track:2",
              @{}, @"Artist", nil, nil,
              nil, @"Queue", @"queue");

        // 4. Manual queue via metadata flag
        check("queue-meta", @"spotify:album:abc", nil,
              @{}, @"spotify:track:2",
              @{@"is_queued": @"true"}, @"Artist", nil, nil,
              nil, @"Queue", @"queue");

        // 5. Spotify DJ (fixed URI)
        check("dj-fixed", @"spotify:playlist:37i9dQZF1EYkqdzj48dyYq", @"context",
              @{}, @"spotify:track:3",
              @{}, @"Artist", nil, nil,
              @"spotify:playlist:37i9dQZF1EYkqdzj48dyYq", @"DJ", @"dj");

        // 6. Spotify DJ (playlist + segment metadata + description)
        check("dj-segment", @"spotify:playlist:customdj", @"context",
              @{@"context_description": @"Your DJ"}, @"spotify:track:3",
              @{@"segment": @"seg-1"}, @"Artist", nil, nil,
              @"spotify:playlist:customdj", @"Your DJ", @"dj");

        // 7. Your Episodes
        check("your-episodes", @"spotify:user:alice:collection:your-episodes", @"context",
              @{}, @"spotify:episode:1",
              @{}, nil, nil, nil,
              @"spotify:user:alice:collection:your-episodes", @"Your Episodes", @"show");

        // 8. Liked Songs / Collection
        check("collection-default", @"spotify:user:alice:collection", @"context",
              @{}, @"spotify:track:4",
              @{}, @"Artist", nil, nil,
              @"spotify:user:alice:collection", @"Liked Songs", @"collection");

        // 9. Album (description, album_title fallback, generic fallback)
        check("album-desc", @"spotify:album:xyz", @"context",
              @{@"context_description": @"Structures"}, @"spotify:track:5",
              @{@"album_title": @"Other"}, @"Steve Roach", nil, nil,
              @"spotify:album:xyz", @"Structures", @"album");
        check("album-meta", @"spotify:album:xyz", @"context",
              @{}, @"spotify:track:5",
              @{@"album_title": @"Structures"}, @"Steve Roach", nil, nil,
              @"spotify:album:xyz", @"Structures", @"album");
        check("album-fallback", @"spotify:album:xyz", @"context",
              @{}, @"spotify:track:5",
              @{}, @"Steve Roach", nil, nil,
              @"spotify:album:xyz", @"Album", @"album");

        // 10. Artist (description, artistName fallback, generic fallback)
        check("artist-desc", @"spotify:artist:123", @"context",
              @{@"context_description": @"Steve Roach Radio? No, Artist"}, @"spotify:track:6",
              @{}, @"Steve Roach", nil, nil,
              @"spotify:artist:123", @"Steve Roach Radio? No, Artist", @"artist");
        check("artist-name", @"spotify:artist:123", @"context",
              @{}, @"spotify:track:6",
              @{}, @"Steve Roach", nil, nil,
              @"spotify:artist:123", @"Steve Roach", @"artist");
        check("artist-fallback", @"spotify:artist:123", @"context",
              @{}, @"spotify:track:6",
              @{}, nil, nil, nil,
              @"spotify:artist:123", @"Artist", @"artist");

        // 11. Playlist (with description and fallback)
        check("playlist-desc", @"spotify:playlist:abc", @"context",
              @{@"context_description": @"Late Night Drive"}, @"spotify:track:7",
              @{}, @"Artist", nil, nil,
              @"spotify:playlist:abc", @"Late Night Drive", @"playlist");
        check("playlist-fallback", @"spotify:playlist:abc", @"context",
              @{}, @"spotify:track:7",
              @{}, @"Artist", nil, nil,
              @"spotify:playlist:abc", @"Playlist", @"playlist");

        // 12. Radio / Station (with description and fallback)
        check("station-desc", @"spotify:station:track:123", @"context",
              @{@"context_description": @"Song Radio"}, @"spotify:track:8",
              @{}, @"Artist", nil, nil,
              @"spotify:station:track:123", @"Song Radio", @"radio");
        check("radio-fallback", @"spotify:radio:artist:123", @"context",
              @{}, @"spotify:track:8",
              @{}, @"Artist", nil, nil,
              @"spotify:radio:artist:123", @"Radio", @"radio");

        // 13. Show / Podcast (with description, album_title fallback, generic fallback)
        check("show-desc", @"spotify:show:123", @"context",
              @{@"context_description": @"My Show"}, @"spotify:episode:2",
              @{@"album_title": @"Fallback Show"}, nil, nil, nil,
              @"spotify:show:123", @"My Show", @"show");
        check("show-fallback", @"spotify:show:123", @"context",
              @{}, @"spotify:episode:2",
              @{}, nil, nil, nil,
              @"spotify:show:123", @"Podcast", @"show");

        // 14. Audiobook (with description and fallback)
        check("audiobook-desc", @"spotify:audiobook:123", @"context",
              @{@"context_description": @"Dune"}, @"spotify:chapter:1",
              @{}, nil, nil, nil,
              @"spotify:audiobook:123", @"Dune", @"audiobook");
        check("audiobook-fallback", @"spotify:audiobook:123", @"context",
              @{}, @"spotify:chapter:1",
              @{}, nil, nil, nil,
              @"spotify:audiobook:123", @"Audiobook", @"audiobook");

        // 15. Search (contextURI, viewURI, featureIdentifier)
        check("search-context", @"spotify:search:ambient", @"context",
              @{}, @"spotify:track:9",
              @{}, @"Artist", nil, nil,
              nil, @"Search", @"search");
        check("search-view", nil, nil,
              @{}, @"spotify:track:9",
              @{}, @"Artist", nil, @"spotify:search:ambient",
              nil, @"Search", @"search");
        check("search-feature", @"spotify:track:9", nil,
              @{}, @"spotify:track:9",
              @{}, @"Artist", @"search", nil,
              nil, @"Search", @"search");

        // 16. Local files
        check("local-track", nil, nil,
              @{}, @"spotify:local:Artist:Album:Song:180",
              @{}, @"Artist", nil, nil,
              nil, @"Local Files", @"local");
        check("local-view", nil, nil,
              @{}, @"spotify:track:10",
              @{}, @"Artist", nil, @"spotify:app:local-files",
              nil, @"Local Files", @"local");

        // 17. Single track / unknown context fallback
        check("single-with-album", @"spotify:track:11", nil,
              @{}, @"spotify:track:11",
              @{@"album_title": @"Quiet LP"}, @"Artist", nil, nil,
              nil, @"Quiet LP", @"album");
        check("single-empty", nil, nil,
              @{}, @"spotify:track:12",
              @{}, @"Artist", nil, nil,
              nil, @"Now Playing", @"track");

        // 18. Episode fallback without show context
        check("episode-fallback", nil, nil,
              @{}, @"spotify:episode:99",
              @{}, nil, nil, nil,
              nil, @"Podcast", @"show");

        // 19. Invalid URI with spaces degrades to non-linkable label
        check("invalid-uri-spaces", @"spotify:playlist:bad id", @"context",
              @{}, @"spotify:track:13",
              @{}, @"Artist", nil, nil,
              nil, @"Playlist", @"playlist");

        // 20. Whitespace-only context_description falls back cleanly
        check("whitespace-desc", @"spotify:playlist:clean", @"context",
              @{@"context_description": @"   \n\t  "}, @"spotify:track:14",
              @{}, @"Artist", nil, nil,
              @"spotify:playlist:clean", @"Playlist", @"playlist");

        // 21. context_title used when context_description is missing
        check("context-title-fallback", @"spotify:playlist:ct", @"context",
              @{@"context_title": @"Focus Mix"}, @"spotify:track:15",
              @{}, @"Artist", nil, nil,
              @"spotify:playlist:ct", @"Focus Mix", @"playlist");

        // 22. Empty/NSNull segment does not misclassify regular playlist as DJ
        check("playlist-empty-segment", @"spotify:playlist:normal1", @"context",
              @{@"context_description": @"Roadtrip"}, @"spotify:track:16",
              @{@"segment": @""}, @"Artist", nil, nil,
              @"spotify:playlist:normal1", @"Roadtrip", @"playlist");
        check("playlist-null-segment", @"spotify:playlist:normal2", @"context",
              @{@"context_description": @"Roadtrip"}, @"spotify:track:17",
              @{@"segment": NSNull.null}, @"Artist", nil, nil,
              @"spotify:playlist:normal2", @"Roadtrip", @"playlist");
    }
    printf("SGLiveActivityContext: %d passed, %d failed\n", sPassed, sFailed);
    return sFailed == 0 ? 0 : 1;
}
