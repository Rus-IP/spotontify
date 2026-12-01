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

// Fetches https://spclient.wg.spotify.com/presence-view/v1/buddylist via SGSpclientHeaders,
// falling back through minimal header sets if mobile headers are rejected. Main queue callback.
// Captured tokens are never logged or included in diagnostics.
void SGFriendsActivityFetch(void (^completion)(SGFriendsActivityResult *result));
