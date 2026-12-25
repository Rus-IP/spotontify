// Library redesign: a tab of the bar that opens Your Library filtered (Playlists, Playlists by You) shows no list
// but the filtered one (issue #18).
//
// Spotify opens such a page with the whole library and applies the filter itself a third of a second later: on a
// tap of Playlists by You the list held 207 items for ~350 ms, then two reloadData from a layout pass took it to 58
// (combined #7, 5 Dec 2026, [diag:library-reload]; the same in the native look). So the rows were built, torn down and
// built again, the wrong list on screen in between.
//
// From the tab's tap, the new page's list is held out of sight (its header and chips show at once), and a still
// SGRSkeleton matching the current Library layout (List rows or 3-column Grid cards) is shown immediately on frame 0
// with no delay, no pulse and no fade. Once the filtered set lands (item count changes from the initial unfiltered
// set) — or at kSafetyNet if the filtered set matches the whole library — the skeleton is removed in one frame.
// A list that comes back already populated (items > 0) is never held.
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Library.h"

static const CFTimeInterval kTapToList = 1.5;   // the page's list appears this soon after the tap, or it is not the tab's
static const CFTimeInterval kSafetyNet = 1.2;
static NSString *const kLibraryGridKey = @"spotifyglass.redesign.library.lastGrid";

static CFTimeInterval sg_tappedAt = -1;
static NSString *sg_tappedURI;

static __weak UICollectionView *sg_held;
static CFTimeInterval sg_heldAt;
static NSInteger sg_firstCount;
static SGRSkeleton *sg_skeleton;
static NSString *sg_skeletonKey;
static BOOL sg_gridLoaded, sg_libraryIsGrid;
static CGFloat sg_lastInsetTop;
// Moves on with every hold and reveal, so a reveal scheduled for one hold never acts on, or blocks, another.
static NSUInteger sg_holdTurn;

static BOOL loadSavedGrid(void) {
    if (!sg_gridLoaded) {
        sg_gridLoaded = YES;
        sg_libraryIsGrid = [NSUserDefaults.standardUserDefaults boolForKey:kLibraryGridKey];
    }
    return sg_libraryIsGrid;
}

static void saveObservedGrid(BOOL isGrid) {
    loadSavedGrid();
    if (isGrid == sg_libraryIsGrid) return;
    sg_libraryIsGrid = isGrid;
    SGPrefsWriteUnmemoized(^{
        [NSUserDefaults.standardUserDefaults setBool:isGrid forKey:kLibraryGridKey];
    });
}

void SGRLibraryTabOpening(NSString *uri) {
    if (![uri isEqualToString:@"spotify:playlists"] && ![uri isEqualToString:@"spotify:playlists:by-you"]) return;
    sg_tappedAt = CACurrentMediaTime();
    sg_tappedURI = uri;
}

static NSInteger itemsIn(UICollectionView *list) {
    NSInteger items = 0;
    for (NSInteger s = 0; s < list.numberOfSections; s++) items += [list numberOfItemsInSection:s];
    return items;
}

// Detects Grid vs List strictly from observed visibleCells (ignoring narrow sort headers under 60pt tall) and
// persists the result in NSUserDefaults so frame 0 after a cold relaunch matches immediately.
static BOOL detectGridLayout(UICollectionView *list, CGFloat *outRowHeight) {
    loadSavedGrid();
    CGFloat width = list.bounds.size.width;
    NSUInteger narrow = 0, wide = 0;
    NSCountedSet<NSNumber *> *heights = [NSCountedSet set];
    for (UICollectionViewCell *cell in list.visibleCells) {
        CGSize sz = cell.bounds.size;
        if (sz.width < 1 || sz.height < 60) continue;
        if (width > 1 && sz.width < width * 0.7) narrow++;
        else {
            wide++;
            [heights addObject:@(round(sz.height))];
        }
    }
    if (narrow > 0 || wide > 0) saveObservedGrid(narrow > wide);
    if (outRowHeight) {
        CGFloat rowHeight = 80;
        NSNumber *most = nil;
        for (NSNumber *h in heights) {
            if (!most || [heights countForObject:h] > [heights countForObject:most]) most = h;
        }
        if (most && most.doubleValue >= 70 && most.doubleValue <= 90) rowHeight = most.doubleValue;
        *outRowHeight = rowHeight;
    }
    return sg_libraryIsGrid;
}

static void layoutSkeleton(UICollectionView *list) {
    if (!list || list != sg_held) return;
    UIView *host = list.superview;
    if (!host || list.bounds.size.width < 1 || list.bounds.size.height < 1) return;
    CGFloat insetTop = MAX(list.adjustedContentInset.top, -list.contentOffset.y);
    if (insetTop >= 1) sg_lastInsetTop = insetTop;
    else if (sg_lastInsetTop >= 1) insetTop = sg_lastInsetTop;
    else return;   // wait for the same-frame layoutSubviews inset so rows never draw at y=0 behind the header/chips
    CGFloat top = CGRectGetMinY(list.frame) + insetTop;
    CGFloat height = MAX(0, CGRectGetMaxY(list.frame) - top);
    if (height < 1) return;
    CGRect frame = CGRectMake(CGRectGetMinX(list.frame), top, list.bounds.size.width, height);
    if (!sg_skeleton) {
        sg_skeleton = [[SGRSkeleton alloc] initWithFrame:frame];
        sg_skeleton.isAccessibilityElement = YES;
        sg_skeleton.accessibilityLabel = SGL(@"Loading");
        sg_skeleton.accessibilityTraits = UIAccessibilityTraitStaticText;
    }
    if (sg_skeleton.superview != host) [host insertSubview:sg_skeleton aboveSubview:list];
    if (!CGRectEqualToRect(sg_skeleton.frame, frame)) sg_skeleton.frame = frame;

    CGFloat rowHeight = 80;
    BOOL isGrid = detectGridLayout(list, &rowHeight);
    NSString *key = [NSString stringWithFormat:@"%.0fx%.0f g%d r%.0f", frame.size.width, frame.size.height, isGrid, rowHeight];
    if (sg_skeleton.drawn && [key isEqualToString:sg_skeletonKey]) return;
    [sg_skeleton clear];
    sg_skeletonKey = key;
    if (isGrid) {
        [sg_skeleton addGridFromY:0 columns:3];
    } else {
        [sg_skeleton addRowsFromY:0
                        rowHeight:rowHeight
                        thumbSize:64
                      thumbRadius:SGRRadiusThumb
                    leadingNumber:NO
                         twoLines:YES];
    }
}

static void reveal(NSString *why) {
    sg_holdTurn++;
    UICollectionView *list = sg_held;
    sg_held = nil;
    SGRSkeleton *skeleton = sg_skeleton;
    sg_skeleton = nil;
    sg_skeletonKey = nil;
    CFTimeInterval now = CACurrentMediaTime();
    SGLog(@"redesign library: %@ list in after %.0f ms, %@%@", sg_tappedURI, (now - sg_heldAt) * 1000, why,
          skeleton ? @", from skeleton" : @"");
    list.alpha = 1;
    [skeleton removeFromSuperview];
}

static void hold(UICollectionView *list) {
    if (sg_held) reveal(@"another list held");
    sg_holdTurn++;
    NSUInteger turn = sg_holdTurn;
    sg_tappedAt = -1;
    sg_held = list;
    sg_heldAt = CACurrentMediaTime();
    sg_firstCount = -1;
    list.alpha = 0;
    layoutSkeleton(list);
    // Safety net when the list arrives already filtered or the filter keeps every item so the count never changes.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kSafetyNet * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (sg_held && sg_holdTurn == turn) reveal([NSString stringWithFormat:@"by the safety net, the set never changed from %ld", (long)sg_firstCount]);
    });
}

%hook UICollectionView
- (void)didMoveToWindow {
    %orig;
    if (!self.window || ![self.accessibilityIdentifier isEqualToString:SGRLibraryListIdentifier]) return;
    if (self.visibleCells.count > 0) detectGridLayout(self, NULL);
    if (self.adjustedContentInset.top >= 1) sg_lastInsetTop = self.adjustedContentInset.top;
    if (sg_tappedAt < 0) return;
    if (CACurrentMediaTime() - sg_tappedAt > kTapToList) {
        sg_tappedAt = -1;
        return;
    }
    // Playlists by You lands on Spotify's Library tab: a list already there comes back into the window holding a set,
    // which no reload may follow. Only a new list, empty when it appears, is held (each open in the log was one).
    NSInteger items = itemsIn(self);
    if (items > 0) {
        SGLog(@"redesign library: %@ list came back with %ld items, not held", sg_tappedURI, (long)items);
        sg_tappedAt = -1;
        return;
    }
    hold(self);
}
// Every way the set arrives (reloadData, batch updates, a snapshot) lands in a layout pass.
- (void)layoutSubviews {
    %orig;
    if (self != sg_held) return;
    layoutSkeleton(self);
    NSInteger items = itemsIn(self);
    // The first set is the first with anything in it (the list starts empty); after it, a filter that leaves nothing
    // is a change like any other.
    if (sg_firstCount < 0) {
        if (items > 0) sg_firstCount = items;
        return;
    }
    if (items != sg_firstCount) reveal([NSString stringWithFormat:@"the set went %ld -> %ld", (long)sg_firstCount, (long)items]);
}
- (void)willMoveToWindow:(UIWindow *)window {
    if (!window && [self.accessibilityIdentifier isEqualToString:SGRLibraryListIdentifier]) {
        if (self.visibleCells.count > 0) detectGridLayout(self, NULL);
        if (self.adjustedContentInset.top >= 1) sg_lastInsetTop = self.adjustedContentInset.top;
    }
    if (!window && self == sg_held) reveal(@"the list left the screen");
    %orig;
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
}
