#import <Foundation/Foundation.h>

// Enables Spotify's native Listening Activity carousel & details sheet (takes effect after restart).
extern NSString *const SGKeyListeningActivity;

// Drives Spotify's native Home avatar pulse ring from the live Listening Activity feed (live toggle, on by default).
extern NSString *const SGKeyListeningActivityHomeRing;

// Updates the live "any friend is listening now" state from either passive or active feed checks.
void SGFriendsActivityUpdateLiveState(BOOL anyPlaying);

// Re-evaluates the Home avatar pulse ring immediately after toggling SGKeyListeningActivityHomeRing.
void SGFriendsActivityNotifyRingSettingChanged(void);
