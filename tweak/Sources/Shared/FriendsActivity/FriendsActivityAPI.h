#import <Foundation/Foundation.h>

@interface SGFriendActivityItem : NSObject
@property (nonatomic, copy) NSString *userName;
@property (nonatomic, copy) NSString *userURI;
@property (nonatomic, copy) NSString *userImageURL;
@property (nonatomic, copy) NSString *trackName;
@property (nonatomic, copy) NSString *trackURI;
@property (nonatomic, copy) NSString *trackImageURL;
@property (nonatomic, copy) NSString *artistName;
@property (nonatomic, copy) NSString *artistURI;
@property (nonatomic, copy) NSString *albumName;
@property (nonatomic, copy) NSString *albumURI;
@property (nonatomic, copy) NSString *contextName;
@property (nonatomic, copy) NSString *contextURI;
@property (nonatomic) int64_t timestampMs;
@property (nonatomic) BOOL hasIsPlaying;
@property (nonatomic) BOOL isPlaying;
@property (nonatomic, readonly) BOOL listeningNow;
- (NSString *)relativeTimeText;
@end

@interface SGFriendsActivityResult : NSObject
@property (nonatomic, copy) NSArray<SGFriendActivityItem *> *items;
@property (nonatomic) NSInteger statusCode;
@property (nonatomic, copy) NSString *strategy;
@property (nonatomic, copy) NSString *diagnostics;
@property (nonatomic, copy) NSString *errorText;
@end

// Fetches Spotify's live Friend Activity feed (POST /listening-activity/v1/feed) via
// SGSpclientHeaders and resolves user/track/context metadata. Main queue callback.
void SGFriendsActivityFetch(void (^completion)(SGFriendsActivityResult *result));

// Whether a feed activity counts as listening now: its is_playing when the feed sends one, else a timestamp
// from the last 15 minutes (the feed leaves is_playing out, so a friend playing now can come without it).
BOOL SGFriendsActivityIsLive(BOOL hasIsPlaying, BOOL isPlaying, int64_t timestampMs);
// Whether a decoded JSON /listening-activity/v1/feed body has a friend listening now.
BOOL SGFriendsFeedJSONHasLiveFriend(NSDictionary *json);

// Lightweight check against POST /listening-activity/v1/feed without metadata enrichment.
// Reports on the main queue whether the request succeeded and whether any friend is playing now.
void SGFriendsActivityCheckLivePlaying(void (^completion)(BOOL ok, BOOL anyPlaying));
