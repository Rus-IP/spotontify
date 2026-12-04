// A freeze Spotify does not come out of (issue #11: the menu of a long press on an album on Home stays stuck until
// Spotify is closed) takes its launch's log with it, and the system lets an app read only its own launch's log, so
// nothing shared after the restart would show it. Every build therefore keeps two files in Caches/Vitrine/Launch,
// which the next launch moves to "previous" (only those it finds, so a launch that wrote none keeps the older ones),
// for Mod > Share full log:
//
// - the freeze report: while Spotify is on screen a thread of its own pings the main queue every 250 ms, and once a
//   ping has waited 2 s it writes the time at once, then the main thread's stack and this process's log of the 2
//   minutes before, a stack again every 2 s while the freeze lasts (8 at most), and when main answers again;
// - the leaving log: this process's log of the last minute, written as Spotify leaves the screen (the app switcher,
//   Control Center), once a minute at most, for a stuck screen whose main thread still runs and that is closed.
//
// Threading: installed by a constructor on the main thread; the getters from any thread.
#import <Foundation/Foundation.h>

// What earlier launches left, both files under headings, nil when there is neither.
NSString *SGPreviousLaunchReport(void);
// This launch's freeze report, nil while none was written.
NSString *SGCurrentFreezeReport(void);
