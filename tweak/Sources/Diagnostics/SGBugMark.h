// Bug mark: while Mod > Bug mark is on, a translucent button with a flag floats over the app, as AssistiveTouch's
// does: dragged anywhere, it settles against the nearer side and stays there across launches. A double tap on it
// puts a numbered line in the log, "[spotifyglass] [diag:mark] N ...", which the log triage on the Mac cuts the log at, so a bug found on the
// phone can be pointed at in a log of megabytes. Each mark also keeps a screenshot and the screen's view tree in
// Caches/Vitrine/Launch (mark-N.jpg, mark-N.txt with the views on screen only, mark-N.log with the app's log over the two
// minutes before it; the last kept marks only), answers with a tap of the Taptic
// Engine and shows "Mark N" for a few seconds with a Comment button: what is typed there is kept as mark-N.comment.txt and
// logged on the mark's line. The number goes on across launches.
//
// The button is a window of its own above the app's, which takes no touch but the button's and is left out of the
// marks' screenshots and trees. Off (the default), no window is made and nothing is logged. Switching off deletes
// every mark's files, so a share holds only marks made since the switch last went on; the numbers go on. The switch
// takes effect at once; a launch with it on shows the button as the app's first window appears.
//
// Threading: main thread only.
#import <UIKit/UIKit.h>

#define SGKeyBugMark @"spotifyglass.bugmark"
// The last mark's number (also kept in a file beside the marks, which Reset all leaves). Belongs to the install:
// left out of backups. Neither key shows in the mod state of
// screen dumps (Diagnostics.x), so the switch does not make a recorded tree unclean.
#define SGKeyBugMarkCount @"spotifyglass.bugmark.count"

// Shows the button (now, or with the app's first window) or takes it away.
void SGBugMarkApply(BOOL on);
// The files the kept marks left, oldest first.
NSArray<NSURL *> *SGBugMarkFiles(void);
// The kept marks in one zip in the temporary folder, vitrine-marks-<yyyyMMdd-HHmmss>.zip, holding a folder of that
// name with mark-N.jpg, mark-N.txt and mark-N.log. `done` gets it on the main thread with the number of files that went in;
// nil when there is no mark (files 0) or zipping failed. Each call first deletes the zips earlier calls made.
// `progress` (main thread, may be nil) tells each step in a line for the page, and how far the copying is (0 to 1;
// -1 while iOS compresses, which tells nothing of how far it is).
void SGBugMarkZip(void (^progress)(NSString *step, double fraction), void (^done)(NSURL *zip, NSUInteger files));
// Whether any mark's files are kept: Share and Reset are offered only then.
BOOL SGBugMarkHasMarks(void);
// The Bug mark page in a sheet over the app (a long press on the flag). Declared here, defined in App/About/AboutSettings.m.
void SGBugMarkShowSettings(void);
// `done` on the main thread once the file work queued so far (a switch off's deletion) is over.
void SGBugMarkAfterFileWork(void (^done)(void));
// Deletes every kept mark's files and the zips shares left, whether Bug mark is on or off, and starts the numbers
// again: the next mark is 1. `done` gets the number of files deleted, on the main thread.
void SGBugMarkReset(void (^done)(NSUInteger files));
