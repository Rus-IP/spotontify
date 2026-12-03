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

// Lightweight check against POST /listening-activity/v1/feed without metadata enrichment.
// Reports on the main queue whether the request succeeded and whether any friend is playing now.
void SGFriendsActivityCheckLivePlaying(void (^completion)(BOOL ok, BOOL anyPlaying));
