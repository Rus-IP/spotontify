// [diag:library-reload] and [diag:home-reload]: who rebuilds Your Library's list and Home's feed.
// Library (issue #18; marks 64-69, 5 Dec 2026): Playlists by You showed 17 cells, then 5, then 15 within 600 ms.
// Home (mark 1, 5 Dec 2026): at launch the feed's model went 31 -> 22 -> 31 sections in 0.6 s and the page flickered,
// with whole relayouts in pairs every 2-4 s around the friends' poll.
// Every reload, batch update and snapshot that reaches either list (YourLibraryContent.collectionView; the collection
// view Home's Evo page is the delegate of), and each layout pass that changes what it holds or shows, is logged with
// the items before and after, the cells on screen, the cells made since the list's last line, and which binary asked
// for it (Spotify, UIKit or the mod); then the list is looked at again 100 ms later. Both looks, so the native one shows
// whether Spotify does the same there. Only while Bug mark is on, and at most 80 lines a list a launch.
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import "Core/SGCore.h"

typedef NS_ENUM(NSInteger, SGWatchedList) {
    SGWatchedNone = -1,
    SGWatchedLibrary = 0,
    SGWatchedHome = 1,
};

static NSUInteger sg_lines[2];
static __weak UICollectionView *sg_lists[2]; // the lists on screen, so a data source can be matched to them
static NSString *const kTags[2] = {@"[diag:library-reload]", @"[diag:home-reload]"};

static SGWatchedList watchedKind(UICollectionView *cv) {
    if ([cv.accessibilityIdentifier isEqualToString:@"YourLibraryContent.collectionView"]) return SGWatchedLibrary;
    static Class homePage;
    if (!homePage) homePage = NSClassFromString(@"_TtC16Home_EvoPageImpl33EvoLoadableResourceViewController");
    if (homePage && [(id)cv.delegate isKindOfClass:homePage]) return SGWatchedHome;
    return SGWatchedNone;
}

static BOOL bugMarkOn(SGWatchedList kind) {
    return kind != SGWatchedNone && NSThread.isMainThread && sg_lines[kind] < 80 && SGHidden(@"spotifyglass.bugmark");
}

// The list's kind when it is watched now, else SGWatchedNone. Bug mark first: every collection view's reload comes here.
static SGWatchedList watching(UICollectionView *cv) {
    if (!NSThread.isMainThread || !SGHidden(@"spotifyglass.bugmark")) return SGWatchedNone;
    SGWatchedList kind = watchedKind(cv);
    return bugMarkOn(kind) ? kind : SGWatchedNone;
}

// Cells the list dequeued since its last line: how much of it a pass made again.
static char kMadeKey;

static NSUInteger takeMade(UICollectionView *cv) {
    NSUInteger made = [objc_getAssociatedObject(cv, &kMadeKey) unsignedIntegerValue];
    objc_setAssociatedObject(cv, &kMadeKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return made;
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

static void logList(UICollectionView *cv, SGWatchedList kind, NSString *what, NSInteger before) {
    sg_lines[kind]++;
    SGLog(@"%@ %@ items %ld -> %ld, cells on screen %lu, made %lu, offset %.0f, from %@", kTags[kind], what, (long)before,
          (long)itemCount(cv), (unsigned long)cv.visibleCells.count, (unsigned long)takeMade(cv), cv.contentOffset.y, caller());
    __weak UICollectionView *weak = cv;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.1 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        UICollectionView *list = weak;
        if (!list || sg_lines[kind] >= 80) return;
        sg_lines[kind]++;
        NSUInteger faded = 0;
        for (UICollectionViewCell *c in list.visibleCells) if (c.alpha < 0.99 || c.hidden) faded++;
        SGLog(@"%@ +100 ms after %@: items %ld, cells on screen %lu (%lu faded or hidden), made %lu", kTags[kind], what,
              (long)itemCount(list), (unsigned long)list.visibleCells.count, (unsigned long)faded, (unsigned long)takeMade(list));
    });
}

%hook UICollectionView
- (void)didMoveToWindow {
    %orig;
    if (!self.window || !SGHidden(@"spotifyglass.bugmark")) return;
    SGWatchedList kind = watchedKind(self);
    if (kind == SGWatchedNone || sg_lists[kind] == self) return;
    sg_lists[kind] = self;
    objc_setAssociatedObject(self, &kMadeKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
// Counted only with Bug mark on, on the lists followed; a list Spotify fills through a cell registration goes through
// this call as well (dequeueConfiguredReusableCell… dequeues by the registration's identifier).
- (__kindof UICollectionViewCell *)dequeueReusableCellWithReuseIdentifier:(NSString *)identifier forIndexPath:(NSIndexPath *)path {
    if ((self == sg_lists[SGWatchedLibrary] || self == sg_lists[SGWatchedHome]) && SGHidden(@"spotifyglass.bugmark")) {
        NSUInteger made = [objc_getAssociatedObject(self, &kMadeKey) unsignedIntegerValue];
        objc_setAssociatedObject(self, &kMadeKey, @(made + 1), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return %orig;
}
// Whatever the path (a Swift diffable data source never sends the calls below), a change in what the list holds
// or shows lands in its layout pass: logged when the items the list knows of change, or the cells on screen by more
// than scrolling moves them (a row or two), so plain scrolling doesn't spend the line budget.
- (void)layoutSubviews {
    %orig;
    SGWatchedList kind = self == sg_lists[SGWatchedLibrary] ? SGWatchedLibrary : self == sg_lists[SGWatchedHome] ? SGWatchedHome : SGWatchedNone;
    if (!bugMarkOn(kind)) return;
    static NSInteger lastItems[2] = {-2, -2};
    static NSUInteger lastCells[2] = {NSUIntegerMax, NSUIntegerMax};
    NSInteger items = 0;
    for (NSInteger s = 0; s < self.numberOfSections; s++) items += [self numberOfItemsInSection:s];
    NSUInteger cells = self.visibleCells.count, last = lastCells[kind];
    BOOL cellsJumped = last == NSUIntegerMax || (NSInteger)cells - (NSInteger)last > 2 || (NSInteger)last - (NSInteger)cells > 2;
    // Against the last line logged, not the last pass: a fall that comes over a few passes still shows.
    if (items == lastItems[kind] && !cellsJumped) return;
    sg_lines[kind]++;
    SGLog(@"%@ layout: items %ld -> %ld, cells on screen %lu -> %lu, made %lu, offset %.0f", kTags[kind], (long)lastItems[kind],
          (long)items, (unsigned long)(last == NSUIntegerMax ? 0 : last), (unsigned long)cells, (unsigned long)takeMade(self),
          self.contentOffset.y);
    lastItems[kind] = items;
    lastCells[kind] = cells;
}
- (void)reloadData {
    SGWatchedList kind = watching(self);
    NSInteger before = kind != SGWatchedNone ? itemCount(self) : 0;
    %orig;
    if (kind != SGWatchedNone) logList(self, kind, @"reloadData", before);
}
- (void)performBatchUpdates:(void (^)(void))updates completion:(void (^)(BOOL))completion {
    SGWatchedList kind = watching(self);
    NSInteger before = kind != SGWatchedNone ? itemCount(self) : 0;
    %orig;
    if (kind != SGWatchedNone) logList(self, kind, @"performBatchUpdates", before);
}
- (void)reloadSections:(NSIndexSet *)sections {
    SGWatchedList kind = watching(self);
    NSInteger before = kind != SGWatchedNone ? itemCount(self) : 0;
    %orig;
    if (kind != SGWatchedNone) logList(self, kind, [NSString stringWithFormat:@"reloadSections %lu", (unsigned long)sections.count], before);
}
- (void)reloadItemsAtIndexPaths:(NSArray<NSIndexPath *> *)paths {
    SGWatchedList kind = watching(self);
    NSInteger before = kind != SGWatchedNone ? itemCount(self) : 0;
    %orig;
    if (kind != SGWatchedNone) logList(self, kind, [NSString stringWithFormat:@"reloadItems %lu", (unsigned long)paths.count], before);
}
- (void)setCollectionViewLayout:(UICollectionViewLayout *)layout animated:(BOOL)animated {
    SGWatchedList kind = watching(self);
    NSInteger before = kind != SGWatchedNone ? itemCount(self) : 0;
    %orig;
    if (kind != SGWatchedNone) logList(self, kind, [NSString stringWithFormat:@"setCollectionViewLayout %@", NSStringFromClass(layout.class)], before);
}
- (void)setDataSource:(id<UICollectionViewDataSource>)ds {
    SGWatchedList kind = watching(self);
    %orig;
    if (kind != SGWatchedNone) logList(self, kind, [NSString stringWithFormat:@"setDataSource %@", NSStringFromClass([(NSObject *)ds class])], -1);
}
%end

// A diffable data source applies snapshots without a public call on the collection view; it is matched to a list
// by being that list's data source.
static UICollectionView *listOf(id source, SGWatchedList *kind) {
    for (NSInteger k = SGWatchedLibrary; k <= SGWatchedHome; k++) {
        UICollectionView *list = sg_lists[k];
        if (list && (id)list.dataSource == source && bugMarkOn((SGWatchedList)k)) {
            *kind = (SGWatchedList)k;
            return list;
        }
    }
    return nil;
}

%hook UICollectionViewDiffableDataSource
- (void)applySnapshot:(id)snapshot animatingDifferences:(BOOL)animate completion:(void (^)(void))completion {
    SGWatchedList kind = SGWatchedNone;
    UICollectionView *cv = listOf(self, &kind);
    NSInteger before = cv ? itemCount(cv) : 0;
    %orig;
    if (cv) logList(cv, kind, animate ? @"applySnapshot animated" : @"applySnapshot", before);
}
- (void)applySnapshotUsingReloadData:(id)snapshot completion:(void (^)(void))completion {
    SGWatchedList kind = SGWatchedNone;
    UICollectionView *cv = listOf(self, &kind);
    NSInteger before = cv ? itemCount(cv) : 0;
    %orig;
    if (cv) logList(cv, kind, @"applySnapshotUsingReloadData", before);
}
%end

%ctor {
    %init;
}
