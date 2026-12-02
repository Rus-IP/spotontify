#import <Foundation/Foundation.h>

// Experimental ProductState override switches (off by default, take effect after restart).
extern NSString *const SGKeyForceCampfireProductState;
extern NSString *const SGKeyForceListeningActivityProductState;

// Builds a full multi-line diagnostic report of relevant SPTCoreProductState keys,
// CampfireFeatureAvailabilityImpl status, and tracked RemoteConfig flag reads.
NSString *SGFriendsGatingDiagnosticsReport(void);

// Emits the current report line-by-line via SGLog so Console.app captures it without truncation.
void SGFriendsGatingLogToConsole(void);
