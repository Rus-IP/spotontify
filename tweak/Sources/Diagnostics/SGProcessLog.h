// This process's lines in the system log, the way Console on a Mac shows them for Spotify: Spotify's own, UIKit's and
// every other framework's in the app, the mod's among them. The system lets an app read only its own launch.
//
// Threading: reading takes seconds on a busy launch, so never on the main thread.
#import <Foundation/Foundation.h>

// The last `seconds` of the log, the newest `limit` lines of them, one a line:
// "12:03:04.567 error UIKitCore com.apple.UIKit:Touch text". `total`, when given, gets how many there were.
// An empty log gives a line saying why.
NSString *SGProcessLog(NSTimeInterval seconds, NSUInteger limit, NSUInteger *total);
