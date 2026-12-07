#import <Foundation/Foundation.h>

// Enables Spotify's native Listening Activity carousel & details sheet (takes effect after restart).
extern NSString *const SGKeyListeningActivity;

// Drives Spotify's native Home avatar pulse ring from the live Listening Activity feed (live toggle, on by default).
extern NSString *const SGKeyListeningActivityHomeRing;

// Decodes a /listening-activity/v1/feed body, JSON or protobuf; *parsed says whether it was either.
// Returns whether a friend is listening now (SGFriendsActivityIsLive).
BOOL SGFriendsFeedPayloadHasLiveFriend(NSData *data, BOOL *parsed);
// Updates the live "any friend is listening now" state from either passive or active feed checks.
void SGFriendsActivityUpdateLiveState(BOOL anyPlaying);
// Posted on the main thread when that state turns (a friend starts or everyone stops), for views that show who is
// listening (the redesign's Home badge).
extern NSString *const SGFriendsActivityLiveChangedNotification;
// Spotify's product state as Spotify itself last set it, before this file's overrides: the entries whose key names
// listening, activity or social, "key=value" joined by ", ". The drawer's sharing switches are read from product state,
// so the popover logs this to learn their keys. Nil before Spotify has set it.
NSString *SGListeningActivityProductStateDump(void);
// One of your two switches as Spotify's product state last answered it, before any override: share-listening-activity
// (others see yours) or view-listening-activity (you see theirs). 1 on, 0 off, -1 not read yet.
NSInteger SGListeningActivityRawSwitch(NSString *key);

// Re-evaluates the Home avatar pulse ring immediately after toggling SGKeyListeningActivityHomeRing.
void SGFriendsActivityNotifyRingSettingChanged(void);
