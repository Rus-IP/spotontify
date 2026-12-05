// [diag:page-load] What a page shows while it loads (marks 44, 52, 53, 5 Dec 2026: no skeleton, a slow feel): after a
// page is pushed, or a tab of the mod's opens one without a push, the screen is sampled every 100 ms for 1.5 s and a line
// is logged each time what it shows changes: cells, loaded pictures, texts, Spotify's loading views by class (shimmer,
// skeleton, placeholder, spinner), and the redesign's veil. Both looks, so the native one shows what Spotify draws.
// Only while Bug mark is on.
#import <UIKit/UIKit.h>

// Samples `view`'s window, or the key window when nil, from now; `why` names the page in the log.
void SGPageLoadWatch(UIView *view, NSString *why);
