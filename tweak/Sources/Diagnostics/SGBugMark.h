// Bug mark: while Mod > Bug mark is on, holding three fingers on the screen anywhere puts a numbered line in the
// log, "[spotifyglass] [diag:mark] N ...", which the log triage on the Mac cuts the log at, so a bug found on the
// phone can be pointed at in a log of megabytes. Each mark also keeps a screenshot and the screen's view tree in
// Caches/Vitrine/Launch (mark-N.jpg, mark-N.txt; the last kept marks only), answers with a tap of the Taptic
// Engine and shows "Mark N" for a moment. The number goes on across launches.
//
// Off (the default), no recognizer is added and nothing is logged. The switch takes effect at once; a launch with
// it on adds the recognizer to every window of the app as it appears, the mod's own included.
//
// Threading: main thread only.
#import <UIKit/UIKit.h>

#define SGKeyBugMark @"spotifyglass.bugmark"
// The last mark's number. Belongs to the install: left out of backups. Neither key shows in the mod state of
// screen dumps (Diagnostics.x), so the switch does not make a recorded tree unclean.
#define SGKeyBugMarkCount @"spotifyglass.bugmark.count"

// Adds the gesture to every window (and to each one that appears later) or takes it away.
void SGBugMarkApply(BOOL on);
// The files the kept marks left, oldest first.
NSArray<NSURL *> *SGBugMarkFiles(void);
