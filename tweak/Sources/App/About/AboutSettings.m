#import "Core/SGCore.h"
#import "Settings/SGPageStyle.h"
#import "About.h"
#import "Diagnostics/SGBugMark.h"
#import "App/Onboarding/Onboarding.h"
#import "Shared/SponsorBlock/SGSponsorBlockContribute.h"
#import "Shared/AutoMix/AutoMix.h"
#import "Shared/Lossless/LosslessQuality.h"
#import "Shared/SpotifyPrefs/SpotifyPrefs.h"
#import "Shared/LyricsSources/LyricsSources.h"
#import "Shared/LyricsTranslation/LyricsTranslation.h"

// The commit this build is of, written by scripts/build-stamp.sh when tweak/Makefile runs.
#if __has_include("SGBuildStamp.h")
#import "SGBuildStamp.h"
#else
#define SG_BUILD_STAMP ""
#endif

// Every key of the mod's is under one prefix, so a reset is a sweep of the defaults with the stock
// marker of SGPrefs.h left behind; the hooks read them at launch, so it ends in a restart. Run last, or what saves at a
// restart would put its keys back.
static void sweep(void) {
    NSUserDefaults *store = NSUserDefaults.standardUserDefaults;
    NSUInteger removed = 0;
    for (NSString *key in [store persistentDomainForName:NSBundle.mainBundle.bundleIdentifier].allKeys) {
        if (![key hasPrefix:@"spotifyglass."]) continue;
        [store removeObjectForKey:key];
        removed++;
    }
    [store setBool:YES forKey:SGKeyStock];
    SGLog(@"reset: removed %lu keys", (unsigned long)removed);
}

static void resetAll(void) {
    // Spotify's own settings that AutoMix and Lossless changed go back first, while the keys that hold them are there.
    dispatch_async(SGSpotifyPreferencesQueue(), ^{
        SGAutoMixApply(NO);
        SGLosslessQualityEnd();
        dispatch_async(dispatch_get_main_queue(), ^{ SGRestartSpotifyAfter(^{ sweep(); }); });
    });
}

static void confirmReset(void) {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:SGL(@"Reset all settings?")
                                                                  message:SGL(@"Every setting goes back to how Spotify came, flag overrides and the tab bar layout are cleared, and Spotify restarts with the mod doing nothing until asked. Spotify's own settings are untouched.")
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"Reset and restart") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) { resetAll(); }]];
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    SGPresentDark(alert);
    [SGTopController() presentViewController:alert animated:YES completion:nil];
}

// Reset all leaves the Keychain alone, so a key outlives a reset; this takes every item Vitrine keeps there.
static void confirmClearKeychain(void) {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:SGL(@"Delete saved keys?")
                                                                  message:SGL(@"Every translator's API key, the OpenAI-compatible server, the Spicy Lyrics key and your SponsorBlock private ID are removed from this iPhone. Settings stay as they are.")
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"Delete") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        SGAIForgetKeys();
        SGSpicyLyricsForgetKey();
        SGSponsorBlockForgetUserIDs();
        SGLog(@"reset: keychain cleared");
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    SGPresentDark(alert);
    [SGTopController() presentViewController:alert animated:YES completion:nil];
}

static SGModRow *withSymbol(SGModRow *row, NSString *symbol) {
    row.symbol = symbol;
    return row;
}

// The zip being made (owner, 5 Dec 2026, variant A of the board): the Share row itself shows it, its step and size in
// the line under it, a spinner, and a bar while the marks are copied; Reset waits until it is done.
static BOOL sg_zipping;
static NSString *sg_zipStep;
static double sg_zipFraction = -1;
static NSHashTable<SGModPage *> *sg_bugMarkPages;

static void refreshZipRows(void) {
    for (SGModPage *page in sg_bugMarkPages.allObjects) {
        for (SGModSection *section in page.settingsSections) {
            for (SGModRow *row in section.rows) if (row.busy || row.enabled) [page refreshRow:row];
        }
    }
}

// Minimal lifecycle trace for Bug mark sheet dismissal so any future crash during swipe-down leaves the exact phase.
@interface SGBugMarkSheetDelegate : NSObject <UIAdaptivePresentationControllerDelegate>
@end

@implementation SGBugMarkSheetDelegate
- (void)presentationControllerWillDismiss:(UIPresentationController *)presentationController {
    SGLog(@"[diag:c5-bugmark] sheet willDismiss (zipping=%d)", sg_zipping);
}
- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    SGLog(@"[diag:c5-bugmark] sheet didDismiss (zipping=%d)", sg_zipping);
}
- (void)presentationControllerDidAttemptToDismiss:(UIPresentationController *)presentationController {
    SGLog(@"[diag:c5-bugmark] sheet didAttemptToDismiss (zipping=%d)", sg_zipping);
}
@end

static SGBugMarkSheetDelegate *bugMarkSheetDelegate(void) {
    static SGBugMarkSheetDelegate *delegate;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ delegate = [SGBugMarkSheetDelegate new]; });
    return delegate;
}

// Present over SGTopController once any in-flight modal transition settles, so a zip finishing or a flag hold
// mid-dismissal never calls presentViewController: on a dismissing or already-presenting controller.
// A plain recursive helper avoids a self-retaining __block block, which ARC frees mid-execution if cleared
// synchronously before the remaining captures are read.
static void presentSafelyAttempt(UIViewController *controller, NSString *tag,
                                 BOOL (^canPresent)(UIViewController *top), int tries) {
    UIViewController *top = SGTopController();
    if (!top) return;
    if ((top.isBeingDismissed || top.isBeingPresented || top.presentedViewController || top.transitionCoordinator) && tries < 20) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            presentSafelyAttempt(controller, tag, canPresent, tries + 1);
        });
        return;
    }
    if (controller.presentingViewController) return;
    if (top.isBeingDismissed || top.isBeingPresented || top.presentedViewController) {
        SGLog(@"[diag:c5-bugmark] skipped %@: top %@ still busy after %d tries", tag, NSStringFromClass(top.class), tries);
        return;
    }
    if (canPresent && !canPresent(top)) {
        SGLog(@"[diag:c5-bugmark] skipped %@: precondition no longer met (tries=%d)", tag, tries);
        return;
    }
    if ([controller isKindOfClass:UIActivityViewController.class]) {
        controller.popoverPresentationController.sourceView = top.view;
    }
    SGLog(@"[diag:c5-bugmark] present %@ on %@ (tries=%d)", tag, NSStringFromClass(top.class), tries);
    [top presentViewController:controller animated:YES completion:nil];
}

static void presentSafely(UIViewController *controller, NSString *tag, BOOL (^canPresent)(UIViewController *top)) {
    presentSafelyAttempt(controller, tag, canPresent, 0);
}

static void shareBugMarks(void) {
    // One zip at a time: a second tap would present a sheet over the first.
    if (sg_zipping) return;
    sg_zipping = YES;
    sg_zipStep = @"Getting the marks ready";
    sg_zipFraction = 0;
    SGLog(@"[diag:c5-bugmark] share-start");
    refreshZipRows();
    SGBugMarkZip(^(NSString *step, double fraction) {
        if (!sg_zipping) return;
        sg_zipStep = step;
        sg_zipFraction = fraction;
        refreshZipRows();
    }, ^(NSURL *zip, NSUInteger files) {
        sg_zipping = NO;
        sg_zipStep = nil;
        refreshZipRows();
        if (!zip) {
            UIAlertController *alert = [UIAlertController alertControllerWithTitle:files ? SGL(@"Couldn't make the zip") : SGL(@"No marks yet")
                                                                          message:files ? SGL(@"Try again in a moment.")
                                                                                        : SGL(@"Double-tap the flag button floating over Spotify to make one.")
                                                                   preferredStyle:UIAlertControllerStyleAlert];
            [alert addAction:[UIAlertAction actionWithTitle:SGL(@"OK") style:UIAlertActionStyleCancel handler:nil]];
            presentSafely(alert, @"no-zip-alert", nil);
            return;
        }
        UIActivityViewController *sheet = [[UIActivityViewController alloc] initWithActivityItems:@[zip] applicationActivities:nil];
        presentSafely(sheet, @"share-sheet", nil);
    });
}

// The Bug mark pages alive, for Share and Reset to come and go on each: a page sits in a navigation controller, which
// the top presented controller never is, and one can be open in Mod Settings while the flag's sheet shows another, the
// one under it getting no appearance call when the sheet goes (review, 5 Dec 2026). sg_bugMarkPages is above, with the zip.

static void refreshBugMarkPages(void) {
    for (SGModPage *page in sg_bugMarkPages.allObjects) [page refreshVisibility];
}

static void confirmResetBugMarks(void) {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:SGL(@"Reset bug marks?")
                                                                  message:SGL(@"Every mark's screenshot, view tree and log is deleted from this iPhone, with the zips made to share them. The next mark is number 1.")
                                                           preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"Reset") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        // Share and Reset go once there is nothing left to share or delete.
        SGBugMarkReset(^(NSUInteger files) { refreshBugMarkPages(); });
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:SGL(@"Cancel") style:UIAlertActionStyleCancel handler:nil]];
    SGPresentDark(alert);
    [SGTopController() presentViewController:alert animated:YES completion:nil];
}

// Bug mark (Diagnostics/SGBugMark.h): a numbered line in the log from a double tap on a floating flag button, to find a bug by in the
// logs shared above. Off until switched on, and on or off at once. A page of its own (owner, 5 Dec 2026): its three rows
// in sight without scrolling, from About or from a long press on the flag.
static UIViewController *bugMarkPage(void) {
    SGModRow *mark = withSymbol(SGOptionRow(@"Bug mark", @"A flag button floats over Spotify; drag it anywhere, double-tap it to put a numbered mark in the log, with a screenshot and the screen's views. Hold it to come back here.", SGKeyBugMark), @"flag");
    mark.changed = ^(BOOL on) {
        SGBugMarkApply(on);
        // Off deletes the marks' files on the marks' file queue; Share and Reset go once that is done.
        if (!on) SGBugMarkAfterFileWork(^{ refreshBugMarkPages(); });
    };
    SGModRow *share = withSymbol(SGActionRow(@"Share bug marks", @"One zip of the screenshots, view trees and logs of the marks made since Bug mark went on (the last 20). Song names can show.",
                                             ^{ shareBugMarks(); }), @"photo.on.rectangle");
    share.waitsOn = SGKeyBugMark;
    share.busyTitle = @"Preparing zip…";
    share.busy = ^NSString *{ return sg_zipping ? sg_zipStep : nil; };
    share.progress = ^NSNumber *{ return sg_zipping && sg_zipFraction >= 0 ? @(sg_zipFraction) : nil; };
    // With no mark kept there is nothing to share or delete (owner, 5 Dec 2026).
    share.visible = ^BOOL { return SGBugMarkHasMarks(); };
    SGModRow *reset = withSymbol(SGActionRow(@"Reset bug marks", @"Deletes the marks' screenshots, view trees and logs, and the zips made to share them",
                                             ^{ confirmResetBugMarks(); }), @"trash");
    reset.color = SGRed();
    reset.visible = ^BOOL { return SGBugMarkHasMarks(); };
    reset.enabled = ^BOOL { return !sg_zipping; };
    SGModPage *page = [[SGModPage alloc] initWithTitle:@"Bug mark" intro:nil sections:@[SGSection(nil, @[mark, share, reset])] footer:nil];
    if (!sg_bugMarkPages) sg_bugMarkPages = [NSHashTable weakObjectsHashTable];
    [sg_bugMarkPages addObject:page];
    return page;
}

// From a long press on the flag (Diagnostics/SGBugMark.m): the page in a sheet of its own over whatever is on screen,
// the Mod Settings stack left as it was.
void SGBugMarkShowSettings(void) {
    UIViewController *top = SGTopController();
    if (!top) return;
    // Not over an alert (the mark's comment, a reset's question), and not a second page while one is on screen.
    if ([top isKindOfClass:UIAlertController.class]) return;
    for (SGModPage *shown in sg_bugMarkPages.allObjects) {
        if (shown.viewIfLoaded.window && !shown.isBeingDismissed && !shown.navigationController.isBeingDismissed) return;
    }
    UIViewController *page = bugMarkPage();
    __weak UIViewController *weakPage = page;
    page.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone
        primaryAction:[UIAction actionWithHandler:^(UIAction *action) {
            SGLog(@"[diag:c5-bugmark] done-tap (zipping=%d)", sg_zipping);
            [weakPage dismissViewControllerAnimated:YES completion:nil];
        }]];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:page];
    SGPresentDark(nav);
    nav.presentationController.delegate = bugMarkSheetDelegate();
    presentSafely(nav, @"bugmark-sheet", ^BOOL(UIViewController *curTop) {
        if ([curTop isKindOfClass:UIAlertController.class]) return NO;
        // Re-check after any retry delay so a cancelled swipe-down never ends up with a second Bug mark sheet.
        for (SGModPage *shown in sg_bugMarkPages.allObjects) {
            if (shown != weakPage && shown.viewIfLoaded.window && !shown.isBeingDismissed && !shown.navigationController.isBeingDismissed) {
                return NO;
            }
        }
        return YES;
    });
}

// Which build this is, whether GitHub has a newer release, and where to reach the mod: without these
// rows a build that is already installed has no way of telling its user that anything moved on.
UIViewController *SGAboutPage(void) {
    SGModRow *reset = withSymbol(SGEraseRow(@"Reset all settings", nil, ^{ confirmReset(); }), @"trash");
    SGModRow *clearKeys = withSymbol(SGFormerly(SGEraseRow(@"Delete saved keys", @"API keys and your SponsorBlock ID", ^{ confirmClearKeychain(); }), @"Clear Keychain"), @"key");
    NSString *spotify = SGSpotifyVersion();
    if ([SGSpotifyLikelyWorksVersions containsObject:spotify]) spotify = [NSString stringWithFormat:SGL(@"%@, likely works"), spotify];
    else if (![SGSpotifySupportedVersions containsObject:spotify]) spotify = [NSString stringWithFormat:SGL(@"%@, made for %@"), spotify, SGSpotifyMadeFor];
    SGModRow *updates = SGPageRow(@"Updates", ^UIViewController *{ return SGUpdatePage(); });
    updates.value = ^NSString *{ return SGUpdateStatus(); };
    // A release build can opt into betas; a beta build starts opted in. Either way a check follows at
    // once, since the stored list only holds what counted at the last one.
    SGModRow *betas = SGSwitchRow(@"Include betas", @"Offer test builds ahead of each release", SGKeyUpdateBetas);
    betas.defaultOn = SGBuildIsBeta();
    betas.changed = ^(BOOL on) { SGCheckForUpdate(YES); };
    NSMutableArray<SGModRow *> *links = [NSMutableArray array];
    if (SGRepoURL) [links addObject:withSymbol(SGLinkRow(@"GitHub", nil, SGRepoURL), @"chevron.left.forwardslash.chevron.right")];
    [links addObjectsFromArray:@[
        withSymbol(SGPageRow(@"Licenses", ^UIViewController *{ return SGLicensesPage(); }), @"doc.text"),
        withSymbol(SGActionRow(@"Welcome tour", nil, ^{ SGShowOnboarding(); }), @"map"),
    ]];
    if (SGWhatsNewChanges().count) [links insertObject:withSymbol(SGActionRow(@"What's New", nil, ^{ SGShowWhatsNew(); }), @"sparkles") atIndex:links.count - 1];
    NSMutableArray<SGModRow *> *build = [NSMutableArray arrayWithObjects:updates, betas,
        SGStatRow(@"Version", ^NSString *{ return SG_BUILD_STAMP[0] ? @(SG_VERSION " (" SG_BUILD_STAMP ")") : @(SG_VERSION); }),
        SGStatRow(@"Spotify", ^NSString *{ return spotify; }), nil];
    SGModRow *signedUntil = SGSigningExpiryRow();
    if (signedUntil) [build addObject:signedUntil];
    __block __weak SGModPage *weakPage;
    SGModPage *page = [[SGModPage alloc] initWithTitle:@"About" intro:nil sections:@[
        SGSection(nil, build),
        SGSection(nil, links),
        SGSection(nil, @[
            withSymbol(SGActionRow(@"Export settings", nil, ^{ SGExportSettings(); }), @"square.and.arrow.up"),
            withSymbol(SGActionRow(@"Import settings", nil, ^{ SGImportSettings(); }), @"square.and.arrow.down"),
            withSymbol(SGStatActionRow(@"Share diagnostics", @"For a bug report: versions, ad counts, this launch's log and Spotify's config. Song names can show.",
                                       ^NSString *{ return SGPreparingDiagnostics() ? @"Preparing…" : nil; },
                                       ^{ SGShareDiagnostics(weakPage, ^{ [weakPage readValues]; }); }), @"stethoscope"),
            withSymbol(SGActionRow(@"Share full log", @"For a bug report: Spotify's whole log of the last 10 minutes, and what the last launch left if Spotify froze or was closed. Song names, links and account or device IDs can show.",
                                   ^{ SGShareFullLog(); }), @"doc.text.magnifyingglass"),
        ]),
        SGSection(nil, @[withSymbol(SGPageRow(@"Bug mark", ^UIViewController *{ return bugMarkPage(); }), @"flag")]),
        SGSection(nil, @[clearKeys, reset]),
    ] footer:nil];
    weakPage = page;
    return page;
}
