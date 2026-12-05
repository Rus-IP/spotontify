// [diag:library-reload] Who rebuilds Your Library's list (issue #18; marks 64-69, 5 Dec 2026: Playlists by You
// showed 17 cells, then 5, then 15 within 600 ms). Every reload, batch update and snapshot that reaches the list
// (YourLibraryContent.collectionView), and each layout pass that changes what it holds or shows, is logged with the items before and after, the cells on screen, and which
// binary asked for it (Spotify, UIKit or the mod), then the list is looked at again 100 ms later. Both looks, so the
// native one shows whether Spotify does the same there. Only while Bug mark is on, and at most 80 lines a launch.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "Core/SGCore.h"

static NSUInteger sg_libLines;
static __weak UICollectionView *sg_libList; // the list on screen, so a data source can be matched to it

static BOOL isLibraryList(UICollectionView *cv) {
    return [cv.accessibilityIdentifier isEqualToString:@"YourLibraryContent.collectionView"];
}

static BOOL libraryWatching(void) {
    return NSThread.isMainThread && sg_libLines < 80 && SGHidden(@"spotifyglass.bugmark");
}

// Items the data source reports now, over every section.
static NSInteger itemCount(UICollectionView *cv) {
    id<UICollectionViewDataSource> ds = cv.dataSource;
    if (!ds) return -1;
    NSInteger sections = [ds respondsToSelector:@selector(numberOfSectionsInCollectionView:)]
        ? [ds numberOfSectionsInCollectionView:cv] : 1;
    NSInteger total = 0;
    for (NSInteger s = 0; s < sections; s++) total += [ds collectionView:cv numberOfItemsInSection:s];
    return total;
}

// The binaries on the stack above the hook, by image name. The mod's own frames at the top (this function, logList and
// the hook, however many of them the compiler inlined) are passed over by name, not by count; one of the mod's further
// up is kept, since that is the mod asking.
static NSString *caller(void) __attribute__((noinline));
static NSString *caller(void) {
    NSArray<NSString *> *frames = NSThread.callStackSymbols;
    NSMutableArray<NSString *> *images = [NSMutableArray array];
    BOOL pastOwn = NO;
    for (NSUInteger i = 1; i < frames.count && images.count < 5; i++) {
        NSArray<NSString *> *parts = [frames[i] componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        NSMutableArray<NSString *> *words = [NSMutableArray array];
        for (NSString *p in parts) if (p.length) [words addObject:p];
        if (words.count < 2) continue;
        NSString *image = words[1];
        if (!pastOwn && [image hasPrefix:@"spotifyglass"]) continue;
        pastOwn = YES;
        if (![images.lastObject isEqualToString:image]) [images addObject:image];
    }
    return [images componentsJoinedByString:@" < "];
}

static void logList(UICollectionView *cv, NSString *what, NSInteger before) {
    sg_libLines++;
    SGLog(@"[diag:library-reload] %@ items %ld -> %ld, cells on screen %lu, offset %.0f, from %@", what, (long)before,
          (long)itemCount(cv), (unsigned long)cv.visibleCells.count, cv.contentOffset.y, caller());
    __weak UICollectionView *weak = cv;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UICollectionView *list = weak;
        if (!list || sg_libLines >= 80) return;
        sg_libLines++;
        NSUInteger faded = 0;
        for (UICollectionViewCell *c in list.visibleCells) if (c.alpha < 0.99 || c.hidden) faded++;
        SGLog(@"[diag:library-reload] +100 ms after %@: items %ld, cells on screen %lu (%lu faded or hidden)", what,
              (long)itemCount(list), (unsigned long)list.visibleCells.count, (unsigned long)faded);
    });
}

%hook UICollectionView
- (void)didMoveToWindow {
    %orig;
    if (self.window && isLibraryList(self)) sg_libList = self;
}
// Whatever the path (a Swift diffable data source never sends the calls below), a change in what the list holds
// or shows lands in its layout pass: logged when the items the list knows of change, or the cells on screen by more
// than scrolling moves them (a row or two), so plain scrolling doesn't spend the line budget.
- (void)layoutSubviews {
    %orig;
    if (self != sg_libList || !libraryWatching()) return;
    static NSInteger lastItems = -2;
    static NSUInteger lastCells = NSUIntegerMax;
    NSInteger items = 0;
    for (NSInteger s = 0; s < self.numberOfSections; s++) items += [self numberOfItemsInSection:s];
    NSUInteger cells = self.visibleCells.count;
    BOOL cellsJumped = lastCells == NSUIntegerMax || (NSInteger)cells - (NSInteger)lastCells > 2 || (NSInteger)lastCells - (NSInteger)cells > 2;
    // Against the last line logged, not the last pass: a fall that comes over a few passes still shows.
    if (items == lastItems && !cellsJumped) return;
    sg_libLines++;
    SGLog(@"[diag:library-reload] layout: items %ld -> %ld, cells on screen %lu -> %lu, offset %.0f", (long)lastItems,
          (long)items, (unsigned long)(lastCells == NSUIntegerMax ? 0 : lastCells), (unsigned long)cells, self.contentOffset.y);
    lastItems = items;
    lastCells = cells;
}
- (void)reloadData {
    BOOL watch = libraryWatching() && isLibraryList(self);
    NSInteger before = watch ? itemCount(self) : 0;
    %orig;
    if (watch) logList(self, @"reloadData", before);
}
- (void)performBatchUpdates:(void (^)(void))updates completion:(void (^)(BOOL))completion {
    BOOL watch = libraryWatching() && isLibraryList(self);
    NSInteger before = watch ? itemCount(self) : 0;
    %orig;
    if (watch) logList(self, @"performBatchUpdates", before);
}
- (void)reloadSections:(NSIndexSet *)sections {
    BOOL watch = libraryWatching() && isLibraryList(self);
    NSInteger before = watch ? itemCount(self) : 0;
    %orig;
    if (watch) logList(self, [NSString stringWithFormat:@"reloadSections %lu", (unsigned long)sections.count], before);
}
- (void)reloadItemsAtIndexPaths:(NSArray<NSIndexPath *> *)paths {
    BOOL watch = libraryWatching() && isLibraryList(self);
    NSInteger before = watch ? itemCount(self) : 0;
    %orig;
    if (watch) logList(self, [NSString stringWithFormat:@"reloadItems %lu", (unsigned long)paths.count], before);
}
- (void)setCollectionViewLayout:(UICollectionViewLayout *)layout animated:(BOOL)animated {
    BOOL watch = libraryWatching() && isLibraryList(self);
    NSInteger before = watch ? itemCount(self) : 0;
    %orig;
    if (watch) logList(self, [NSString stringWithFormat:@"setCollectionViewLayout %@", NSStringFromClass(layout.class)], before);
}
- (void)setDataSource:(id<UICollectionViewDataSource>)ds {
    BOOL watch = libraryWatching() && isLibraryList(self);
    %orig;
    if (watch) logList(self, [NSString stringWithFormat:@"setDataSource %@", NSStringFromClass([(NSObject *)ds class])], -1);
}
%end

// A diffable data source applies snapshots without a public call on the collection view; it is matched to the list
// by being the list's data source.
static UICollectionView *listOf(id source) {
    UICollectionView *list = sg_libList;
    return (list && (id)list.dataSource == source && libraryWatching()) ? list : nil;
}

%hook UICollectionViewDiffableDataSource
- (void)applySnapshot:(id)snapshot animatingDifferences:(BOOL)animate completion:(void (^)(void))completion {
    UICollectionView *cv = listOf(self);
    NSInteger before = cv ? itemCount(cv) : 0;
    %orig;
    if (cv) logList(cv, animate ? @"applySnapshot animated" : @"applySnapshot", before);
}
- (void)applySnapshotUsingReloadData:(id)snapshot completion:(void (^)(void))completion {
    UICollectionView *cv = listOf(self);
    NSInteger before = cv ? itemCount(cv) : 0;
    %orig;
    if (cv) logList(cv, @"applySnapshotUsingReloadData", before);
}
%end

%ctor {
    %init;
}
