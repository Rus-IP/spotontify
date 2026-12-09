// Home redesign: of the sections the feed sends, only the music ones stay: the grid of shortcuts, the
// DJ and the shelves of cards (Recents, Jump back in, Your playlists, New releases, the mixes, For fans
// of...). Every other section reports no height, so the list closes up around it: the medium density
// previews (a video or an episode playing muted under Unmute and Watch full episode, or a playlist to
// Preview), a heading over one of those (Fitness for you, Videos from your top artists), the episode
// cards, and any kind the server adds later.
//
// An allow list, as for the cards under the player (Redesigned/Player/PlayerCards.x): the feed is the
// server's, and a new kind should not turn up on a redesigned Home.
//
// Tree (trees/clean/home/10.txt): a section is an Element_List.CollectionViewCell of the page's list whose
// first subview is an ElementContentView over Home_EvoPageImpl.HomeStructure, then an
// ElementView<HomeStructure>, then the section's own root, which names its kind:
//   Home_CarouselKit.TouchCancellingCollectionView     a shelf of SimpleCards under a heading (:2274)
//   UICollectionView with no identifier                 the shortcuts grid, Home_AnchorsAndShortcutsKit cells (01.txt:33)
//   UICollectionView id=ActionCardCarouselElement        episode cards (:696)
//   UIStackView                                         a heading over the DJ card's LazyElementView (01.txt:460),
//                                                       or over a medium density card (:973, :1443)
//   Discovery_MediumDensityCardKit.MediumCardAnimatingLayout   a preview card (:1300, :1746, :1882)
//
// The DJ stays without its heading ("Your own personal DJ" over a card that says DJ): the stack is a plain
// UIStackView, so the heading's LazyElementView is hidden before the cell is measured and the stack closes up.
//
// Each section is a section of the list's own, one item under a 24pt top inset its layout's provider gives it
// (the first, the shortcuts, has none). A dropped section is marked on the list's layout and asked for again
// without that inset, so the list closes up around it with one 24pt gap, not two.
#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Home.h"

typedef NS_ENUM(NSInteger, SGRHomeKind) {
    SGRHomeKindPending,   // the section's root is not in the cell yet: left as it is
    SGRHomeKindKeep,
    SGRHomeKindDrop,
};

static char kCollapsedKey, kDroppedKey, kDJRootKey, kDJShapeKey, kDJResultKey, kDJCheckedAtKey;

#pragma mark - the model: what is hidden, and each section's height, before any cell is measured

// Spotify estimates every section of Home at 500pt; a shelf is 230-310, the shortcuts 216, Recents 196, and a hidden
// section 0. The list sizes a section only as it nears the screen, and a whole relayout (the mod's, and Spotify's own,
// which come many times a scroll) lays every section out at its estimate again: the feed counted ~15500pt for ~6000
// of content and moved by up to 2200pt under the finger on each relayout (marks 20, 27, 35, 36, 39-50, 4-5 Dec 2026;
// .agents/notes/home-feed-jumps-preload.md). So the provider takes what it can from the model (HomeFeed.swift), on the
// first pass: a kind Home hides is a section of no height, never put on screen nor measured; any other section's
// estimate is the height it last measured, or one near its kind's. A relayout then moves nothing.
//
// What a cell measures still decides for a kind the model leaves open (below, preferredLayoutAttributes).

// HomeFeed.swift.
@interface SGRHomeFeed : NSObject
+ (NSArray *)sectionsOf:(id)page;
@end

typedef NS_ENUM(NSInteger, SGRHomeModelCall) {
    SGRHomeModelOpen,     // the model is not read, or the kind is left to the cell
    SGRHomeModelKeep,
    SGRHomeModelHide,
};

static BOOL isHomeList(UICollectionView *list) {
    static Class page;
    if (!page) page = NSClassFromString(@"_TtC16Home_EvoPageImpl33EvoLoadableResourceViewController");
    return list && page && [(id)list.delegate isKindOfClass:page];
}

// The model as last read, [kind, heading] per section, the list it belongs to, and whether a change of the list's
// data may have moved it on. `sg_modelAttemptedSections` prevents repeating the Swift Mirror walk N times within one
// layout pass when the snapshot count transiently disagrees with list.numberOfSections.
static __weak UICollectionView *sg_modelList;
static NSArray<NSArray *> *sg_model;
static BOOL sg_modelStale = YES;
static NSInteger sg_modelAttemptedSections = -1;
static BOOL sg_inKeepingPlace;

static NSArray *modelEntry(UICollectionView *list, NSInteger section) {
    if (!list) return nil;
    if (list != sg_modelList) {
        sg_modelList = list;
        sg_model = nil;
        sg_modelStale = YES;
        sg_modelAttemptedSections = -1;
    }
    NSInteger sections = list.numberOfSections;
    if (sg_modelStale || ((NSInteger)sg_model.count != sections && sg_modelAttemptedSections != sections)) {
        sg_modelStale = NO;
        sg_modelAttemptedSections = sections;
        NSArray *model = [SGRHomeFeed sectionsOf:list.delegate];
        sg_model = (NSInteger)model.count == sections ? model : nil;
        for (NSArray *entry in sg_model) {
            id heading = entry.count > 1 ? entry[1] : nil;
            if ([heading isKindOfClass:NSArray.class] && [heading count] == 2) SGRHomeNoteShelf(SGRHomeShelfIdentityFrom(heading[0], heading[1]));
        }
    }
    return section >= 0 && section < (NSInteger)sg_model.count ? sg_model[section] : nil;
}

// The payload's type, the second word of the kind ("shelf ShelfData").
static NSString *payloadOf(NSArray *entry) {
    NSString *kind = entry.firstObject;
    NSRange space = [kind rangeOfString:@" "];
    return space.location == NSNotFound ? kind : [kind substringFromIndex:space.location + 1];
}

static NSString *headingOf(NSArray *entry) {
    id heading = entry.count > 1 ? entry[1] : nil;
    return [heading isKindOfClass:NSArray.class] && [heading count] == 2 ? SGRHomeShelfIdentityFrom(heading[0], heading[1]) : nil;
}

// Raw "small|title" heading (preserving the specific artist name, unlike headingOf which collapses "More like …").
static NSString *rawHeadingOf(NSArray *entry) {
    id heading = entry.count > 1 ? entry[1] : nil;
    if (![heading isKindOfClass:NSArray.class] || [heading count] != 2) return nil;
    NSString *small = [heading[0] isKindOfClass:NSString.class] ? heading[0] : @"";
    NSString *title = [heading[1] isKindOfClass:NSString.class] ? heading[1] : @"";
    if (!small.length && !title.length) return nil;
    return [NSString stringWithFormat:@"%@|%@", small, title];
}

static BOOL isSingletonPayload(NSString *payload) {
    return [payload isEqualToString:@"ShortcutsData"] ||
           [payload isEqualToString:@"RecentsData"] ||
           [payload isEqualToString:@"YourDJData"];
}

// The kinds the redesign never shows (the cells' allow list below drops them too, once measured): video, ads, promos,
// banners, episode cards, Spotify's AI. A kind not named here is left to the cell.
static NSSet<NSString *> *alwaysHidden(void) {
    static NSSet *set;
    if (!set) set = [NSSet setWithArray:@[@"WrappedBannerData", @"WatchFeedData", @"WatchFeedDecoratedData", @"VideoPromoData",
        @"VideoRecommendationsData", @"VideoAdCardData", @"DisplayAdCardData", @"AudioPromoData", @"ActionCardCarouselData",
        @"PromoV1Data", @"PromoV3Data", @"DSABannerData", @"InteractiveEntrypointData", @"PromptData", @"PromptableSectionData",
        @"PromptedWorldSectionData"]];
    return set;
}

static NSSet<NSString *> *previewKinds(void) {
    static NSSet *set;
    if (!set) set = [NSSet setWithArray:@[@"MusicPreviewData", @"SinglePreviewData", @"PreviewCarouselData", @"AssociatedPreviewData",
        @"PrereleasePreviewData"]];
    return set;
}

static SGRHomeModelCall modelCall(NSArray *entry) {
    if (!entry) return SGRHomeModelOpen;
    NSString *payload = payloadOf(entry);
    if ([payload isEqualToString:@"ShortcutsData"]) return SGHidden(SGRKeyHomeHideShortcuts) ? SGRHomeModelHide : SGRHomeModelKeep;
    if ([payload isEqualToString:@"RecentsData"]) return SGRHomeModelKeep;
    if ([payload isEqualToString:@"YourDJData"]) return SGHidden(SGRKeyHomeHideDJ) ? SGRHomeModelHide : SGRHomeModelKeep;
    if ([payload isEqualToString:@"ShelfData"]) {
        NSString *identity = headingOf(entry);
        return identity && SGRHomeShelfHidden(identity) ? SGRHomeModelHide : SGRHomeModelKeep;
    }
    // The previews and the song suggestions stay only when asked for (optionalKind below); shown, the cell decides.
    if ([previewKinds() containsObject:payload]) return SGHidden(SGRKeyHomePreviews) ? SGRHomeModelOpen : SGRHomeModelHide;
    if ([payload isEqualToString:@"ContentEvaluationListData"]) return SGHidden(SGRKeyHomeSongSuggestions) ? SGRHomeModelOpen : SGRHomeModelHide;
    return [alwaysHidden() containsObject:payload] ? SGRHomeModelHide : SGRHomeModelOpen;
}

BOOL SGRHomeSectionCanBeTopPicks(UICollectionView *list, NSInteger section, NSString **identityOut) {
    if (identityOut) *identityOut = nil;
    if (!isHomeList(list)) return YES;
    NSArray *entry = modelEntry(list, section);
    if (!entry) return YES;
    NSString *identity = headingOf(entry);
    if (identityOut) *identityOut = identity;
    if (!SGRHomeFollowingFeed(list) && modelCall(entry) == SGRHomeModelHide) return NO;
    NSString *payload = payloadOf(entry);
    return [payload isEqualToString:@"ShelfData"] || [payload isEqualToString:@"RecentsData"];
}

// The heights measured, keyed by Top picks state + kind + raw heading (surviving section index shifts on background
// refreshes without collapsing distinct "More like <Artist>" shelves or letting Top picks contaminate normal shelves).
// Unnamed non-singleton sections still key by section index. Following feed neither reads nor writes this cache.
static NSMutableDictionary<NSString *, NSNumber *> *sg_measured;

static NSString *measuredKey(UICollectionView *list, NSInteger section, NSArray *entry) {
    NSString *kind = entry.firstObject ?: @"";
    NSString *payload = payloadOf(entry);
    NSString *raw = rawHeadingOf(entry);
    BOOL topPicks = SGRHomeIsTopPicksSection(list, section);
    if (raw.length) return [NSString stringWithFormat:@"%d %@ %@", topPicks, kind, raw];
    if (isSingletonPayload(payload)) return [NSString stringWithFormat:@"%d %@", topPicks, kind];
    return [NSString stringWithFormat:@"%d %ld %@", topPicks, (long)section, kind];
}

static void noteMeasured(UICollectionView *list, NSInteger section, CGFloat height) {
    if (SGRHomeFollowingFeed(list)) return;
    NSArray *entry = modelEntry(list, section);
    if (!entry) return;
    if (!sg_measured) sg_measured = [NSMutableDictionary dictionary];
    if (sg_measured.count > 400) [sg_measured removeAllObjects];
    sg_measured[measuredKey(list, section, entry)] = @(height);
}

// The estimate for a section: what it measured last, else one near what its kind measures (5 Dec 2026, Spotify 9.2.2);
// 0 to leave Spotify's. A section the cells hid measured 0, which no estimate may be: 1, so it is still measured.
static CGFloat estimateFor(UICollectionView *list, NSInteger section, NSArray *entry, BOOL following) {
    if (!following) {
        NSNumber *measured = entry ? sg_measured[measuredKey(list, section, entry)] : nil;
        if (measured) return MAX(1, measured.doubleValue);
    }
    NSString *payload = payloadOf(entry);
    if ([payload isEqualToString:@"ShelfData"]) return 270;
    if ([payload isEqualToString:@"ShortcutsData"]) return 216;
    if ([payload isEqualToString:@"RecentsData"]) return 196;
    return 0;
}

// A hidden section: a custom group of valid positive height (0.001pt; 10 hidden sections = 0.01pt = 0px) whose single
// item has CGRectZero. UIKit on iOS 26 rejects absoluteDimension:0 with CollectionViewCore/UIKitCore layout errors on
// every pass; CGRectZero never intersects any visible rect, so no hidden cell is dequeued or measured.
static NSCollectionLayoutSection *hiddenSection(void) {
    NSCollectionLayoutSize *size = [NSCollectionLayoutSize sizeWithWidthDimension:[NSCollectionLayoutDimension fractionalWidthDimension:1]
                                                                  heightDimension:[NSCollectionLayoutDimension absoluteDimension:0.001]];
    NSCollectionLayoutGroup *group = [NSCollectionLayoutGroup customGroupWithLayoutSize:size
        itemProvider:^NSArray<NSCollectionLayoutGroupCustomItem *> *(id<NSCollectionLayoutEnvironment> environment) {
            (void)environment;
            return @[[NSCollectionLayoutGroupCustomItem customItemWithFrame:CGRectZero]];
        }];
    NSCollectionLayoutSection *section = [NSCollectionLayoutSection sectionWithGroup:group];
    section.contentInsets = NSDirectionalEdgeInsetsZero;
    section.interGroupSpacing = 0;
    return section;
}

// The estimate the section being made takes, while Spotify's provider makes it; 0 outside one.
static CGFloat sg_estimate;
// Spotify's section estimate is 500; a heading's or a footer's in the same section is far less, and keeps its own.
static const CGFloat kSectionEstimateAtLeast = 300;

static void logModelOnce(UICollectionView *list) {
    static BOOL logged;
    if (logged || !sg_model) return;
    logged = YES;
    NSUInteger hidden = 0, kept = 0;
    for (NSArray *entry in sg_model) {
        SGRHomeModelCall call = modelCall(entry);
        if (call == SGRHomeModelHide) hidden++;
        else if (call == SGRHomeModelKeep) kept++;
    }
    SGLog(@"redesign home: the model decides %lu sections up front: %lu hidden, %lu kept, %lu left to the cells",
          (unsigned long)sg_model.count, (unsigned long)hidden, (unsigned long)kept, (unsigned long)(sg_model.count - hidden - kept));
}

// The provider's sections: a hidden one from the model, the others with the estimate above, a dropped one without its
// top inset. `layout` gives the layout once it is made.
static UICollectionViewCompositionalLayoutSectionProvider withoutDroppedInsets(UICollectionViewCompositionalLayoutSectionProvider inner,
                                                                               UICollectionViewCompositionalLayout *(^layout)(void)) {
    return ^NSCollectionLayoutSection *(NSInteger section, id<NSCollectionLayoutEnvironment> environment) {
        UICollectionViewCompositionalLayout *owner = layout();
        UICollectionView *list = owner.collectionView;
        BOOL home = isHomeList(list);
        BOOL following = home && SGRHomeFollowingFeed(list);
        NSArray *entry = home ? modelEntry(list, section) : nil;
        if (entry) logModelOnce(list);
        if (!following && modelCall(entry) == SGRHomeModelHide) return hiddenSection();
        CGFloat outer = sg_estimate;
        sg_estimate = entry ? estimateFor(list, section, entry, following) : 0;
        NSCollectionLayoutSection *made = inner(section, environment);
        sg_estimate = outer;
        NSIndexSet *dropped = !following && owner ? objc_getAssociatedObject(owner, &kDroppedKey) : nil;
        if ([dropped containsIndex:(NSUInteger)section]) {
            NSDirectionalEdgeInsets insets = made.contentInsets;
            insets.top = 0;
            made.contentInsets = insets;
        }
        return made;
    };
}

%hook NSCollectionLayoutSize
+ (instancetype)sizeWithWidthDimension:(NSCollectionLayoutDimension *)width heightDimension:(NSCollectionLayoutDimension *)height {
    if (sg_estimate <= 0 || !height.isEstimated || height.dimension < kSectionEstimateAtLeast) return %orig;
    return %orig(width, [NSCollectionLayoutDimension estimatedDimension:sg_estimate]);
}
%end

%hook UICollectionViewCompositionalLayout
- (instancetype)initWithSectionProvider:(UICollectionViewCompositionalLayoutSectionProvider)provider
                          configuration:(UICollectionViewCompositionalLayoutConfiguration *)configuration {
    if (!provider) return %orig;
    __block __weak UICollectionViewCompositionalLayout *made = nil;
    UICollectionViewCompositionalLayout *layout = %orig(withoutDroppedInsets(provider, ^{ return made; }), configuration);
    made = layout;
    return layout;
}
- (instancetype)initWithSectionProvider:(UICollectionViewCompositionalLayoutSectionProvider)provider {
    if (!provider) return %orig;
    __block __weak UICollectionViewCompositionalLayout *made = nil;
    UICollectionViewCompositionalLayout *layout = %orig(withoutDroppedInsets(provider, ^{ return made; }));
    made = layout;
    return layout;
}

// What a cell measured, after every hook of the cell's (HomeTopPicks.x draws the top shelf larger): the estimate the
// section takes from now on.
- (BOOL)shouldInvalidateLayoutForPreferredLayoutAttributes:(UICollectionViewLayoutAttributes *)preferred
                                    withOriginalAttributes:(UICollectionViewLayoutAttributes *)original {
    UICollectionView *list = ((UICollectionViewLayout *)self).collectionView;
    if (preferred.representedElementCategory == UICollectionElementCategoryCell && isHomeList(list)) {
        noteMeasured(list, preferred.indexPath.section, preferred.size.height);
        SGRHomeDiagSized(list, original, preferred.size.height);
    }
    return %orig;
}

// The list's data changing is the model changing: it is read again at the next section asked for.
- (void)prepareLayout {
    if (isHomeList(((UICollectionViewLayout *)self).collectionView)) sg_modelAttemptedSections = -1;
    %orig;
}

- (void)prepareForCollectionViewUpdates:(NSArray<UICollectionViewUpdateItem *> *)updateItems {
    UICollectionView *list = ((UICollectionViewLayout *)self).collectionView;
    if (updateItems.count > 0 && isHomeList(list)) {
        sg_modelStale = YES;
        sg_modelAttemptedSections = -1;
        objc_setAssociatedObject(self, &kDroppedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    %orig;
}

- (void)invalidateLayoutWithContext:(UICollectionViewLayoutInvalidationContext *)context {
    if ((context.invalidateEverything || context.invalidateDataSourceCounts) && isHomeList(((UICollectionViewLayout *)self).collectionView)) {
        sg_modelStale = YES;
        sg_modelAttemptedSections = -1;
        if (!sg_inKeepingPlace) objc_setAssociatedObject(self, &kDroppedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    %orig;
}
%end

// Marks or clears the list section `index` as dropped, and has the layout ask for it again when that changes.
// A whole relayout of the page (for the dropped sections' insets) sizes every section above the screen again from
// its estimate, which moved the feed under the finger by hundreds of points (marks 20 and 27, 4 Dec 2026, each right
// after "dropped a section"). Once per turn of the run loop, after the list's own sizing pass: the first item on screen
// keeps its place on screen, the offset moving by what the relayout moved it.
static void relayoutKeepingPlace(UICollectionView *list) {
    static char kPendingKey;
    if (!list || objc_getAssociatedObject(list, &kPendingKey)) return;
    objc_setAssociatedObject(list, &kPendingKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    __weak UICollectionView *weakList = list;
    dispatch_async(dispatch_get_main_queue(), ^{
        UICollectionView *list = weakList;
        if (!list) return;
        objc_setAssociatedObject(list, &kPendingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        NSIndexPath *anchor = nil;
        CGFloat before = 0, top = list.contentOffset.y + list.adjustedContentInset.top;
        for (NSIndexPath *path in list.indexPathsForVisibleItems) {
            CGRect frame = [list layoutAttributesForItemAtIndexPath:path].frame;
            if (CGRectGetMaxY(frame) <= top) continue;
            if (!anchor || frame.origin.y < before) { anchor = path; before = frame.origin.y; }
        }
        sg_inKeepingPlace = YES;
        SGRHomeDiagCause(@"relayoutKeepingPlace (a section hidden or shown)");
        [list.collectionViewLayout invalidateLayout];
        SGRHomeDiagCause(nil);
        sg_inKeepingPlace = NO;
        if (!anchor) return;
        [list layoutIfNeeded];
        if (anchor.section >= list.numberOfSections || anchor.item >= [list numberOfItemsInSection:anchor.section]) return;
        CGFloat moved = [list layoutAttributesForItemAtIndexPath:anchor].frame.origin.y - before;
        if (fabs(moved) < 0.5) return;
        CGPoint offset = list.contentOffset;
        CGFloat lowest = -list.adjustedContentInset.top;
        CGFloat highest = MAX(lowest, list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.size.height);
        offset.y = MIN(highest, MAX(lowest, offset.y + moved));
        list.contentOffset = offset;
        static NSUInteger logged;
        if (logged++ < 8) SGLog(@"[diag:home-jump] relayout moved section %ld by %.0f, offset kept, dragging %d decelerating %d",
                                (long)anchor.section, moved, list.isDragging, list.isDecelerating);
    });
}

static void markDropped(UICollectionViewCell *cell, NSInteger index, BOOL dropped) {
    UIView *v = cell.superview;
    while (v && ![v isKindOfClass:UICollectionView.class]) v = v.superview;
    UICollectionViewLayout *layout = ((UICollectionView *)v).collectionViewLayout;
    if (!layout || index < 0) return;
    NSMutableIndexSet *set = objc_getAssociatedObject(layout, &kDroppedKey);
    if ([set containsIndex:(NSUInteger)index] == dropped) return;
    if (!set) {
        set = [NSMutableIndexSet indexSet];
        objc_setAssociatedObject(layout, &kDroppedKey, set, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (dropped) [set addIndex:(NSUInteger)index];
    else [set removeIndex:(NSUInteger)index];
    SGRHomeDiagDropped((UICollectionView *)v, index, dropped);
    relayoutKeepingPlace((UICollectionView *)v);
}

static BOOL classNames(Class cls, NSString *marker, NSMutableDictionary<NSString *, NSMutableDictionary *> *cache) {
    if (!cls || !marker) return NO;
    NSMutableDictionary *answers = cache[marker];
    if (!answers) answers = cache[marker] = [NSMutableDictionary dictionary];
    NSNumber *answer = answers[(id<NSCopying>)cls];
    if (!answer) {
        answer = @([NSStringFromClass(cls) containsString:marker]);
        answers[(id<NSCopying>)cls] = answer;
    }
    return answer.boolValue;
}

static BOOL contentNames(UIView *content, NSString *marker) {
    static NSMutableDictionary<NSString *, NSMutableDictionary *> *cache;
    if (!cache) cache = [NSMutableDictionary dictionary];
    return content && classNames(object_getClass(content), marker, cache);
}

static BOOL isSection(UIView *content) {
    return contentNames(content, @"Home_EvoPageImpl13HomeStructure");
}

static void logOnce(NSString *what) {
    static NSMutableSet<NSString *> *logged;
    if (!logged) logged = [NSMutableSet set];
    if ([logged containsObject:what]) return;
    [logged addObject:what];
    SGLog(@"redesign home: %@", what);
}

// The shortcuts grid names no identifier; episode cards and whatever else comes as a bare list do.
static SGRHomeKind gridKind(UICollectionView *grid) {
    if (grid.accessibilityIdentifier.length) return SGRHomeKindDrop;
    UIView *cell = grid.visibleCells.firstObject;
    // A grid the list sized before it laid its own cells out: nothing but the shortcuts has come as one.
    if (cell && !contentNames(cell.subviews.firstObject, @"Home_AnchorsAndShortcutsKit")) return SGRHomeKindDrop;
    return SGHidden(SGRKeyHomeHideShortcuts) ? SGRHomeKindDrop : SGRHomeKindKeep;
}

// The previews (a video or a playlist playing as Home scrolls) are medium density cards, on their own or under a
// heading; the song suggestions are Spotify's content evaluation carousel. Each stays only when asked for.
static SGRHomeKind optionalKind(NSString *name) {
    // DJ is its own Home section, even when Spotify exposes its MDC view/element
    // directly instead of the older Discovery_DJElementKit wrapper. Preview hiding
    // must not suppress its transcript, animation or original navigation action.
    if ([name containsString:@"Discovery_DJElementKit"] || [name containsString:@"DJMDCElement"] ||
        [name containsString:@"DJMDCView"]) return SGHidden(SGRKeyHomeHideDJ) ? SGRHomeKindDrop : SGRHomeKindKeep;
    if ([name containsString:@"MediumDensityCard"] || [name containsString:@"Discovery_Preview"]) {
        return SGHidden(SGRKeyHomePreviews) ? SGRHomeKindKeep : SGRHomeKindDrop;
    }
    if ([name containsString:@"ContentEvaluationList"]) return SGHidden(SGRKeyHomeSongSuggestions) ? SGRHomeKindKeep : SGRHomeKindDrop;
    return SGRHomeKindDrop;
}

// Spotify can wrap the DJ element in ordinary stacks/views. Recognize the original
// card before treating its container as an optional preview. Nested shelves are separate sections.
static BOOL containsDJCard(UIView *view) {
    NSString *name = NSStringFromClass(view.class);
    if ([name containsString:@"Discovery_DJElementKit"] || [name containsString:@"DJMDCElement"] ||
        [name containsString:@"DJMDCView"]) return YES;
    if ([view isKindOfClass:UICollectionView.class]) return NO;
    for (UIView *child in view.subviews) if (containsDJCard(child)) return YES;
    return NO;
}

// Cache at the *section cell* instead of searching through the DJ subtree on
// every self-sizing pass. A shallow signature notices new LazyElementView
// children without paying for a full recursive walk. Negative results are
// short-lived because Spotify can populate deeper wrappers asynchronously.
static NSUInteger djRootShape(UIView *root) {
    NSUInteger shape = root.subviews.count * 131u + (uintptr_t)root.class;
    for (UIView *child in root.subviews) {
        shape = (shape * 33u) ^ (uintptr_t)child;
        shape = (shape * 33u) ^ child.subviews.count;
    }
    return shape;
}
static void invalidateDJSectionCache(UICollectionViewCell *cell) {
    objc_setAssociatedObject(cell, &kDJRootKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(cell, &kDJResultKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(cell, &kDJShapeKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(cell, &kDJCheckedAtKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
static BOOL sectionContainsDJ(UICollectionViewCell *cell, UIView *root) {
    if (!root) { invalidateDJSectionCache(cell); return NO; }
    NSUInteger shape = djRootShape(root);
    NSValue *cachedRoot = objc_getAssociatedObject(cell, &kDJRootKey);
    NSNumber *cachedShape = objc_getAssociatedObject(cell, &kDJShapeKey);
    NSNumber *cachedResult = objc_getAssociatedObject(cell, &kDJResultKey);
    NSNumber *checkedAt = objc_getAssociatedObject(cell, &kDJCheckedAtKey);
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (cachedResult && cachedRoot.nonretainedObjectValue == root && cachedShape.unsignedIntegerValue == shape &&
        (cachedResult.boolValue || (checkedAt && now - checkedAt.doubleValue < 0.25))) return cachedResult.boolValue;
    BOOL found = containsDJCard(root);
    objc_setAssociatedObject(cell, &kDJRootKey, [NSValue valueWithNonretainedObject:root], OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(cell, &kDJShapeKey, @(shape), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(cell, &kDJResultKey, @(found), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(cell, &kDJCheckedAtKey, @(now), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return found;
}

// The DJ subtree is recognized by the caller once for this sizing pass.
// This helper only classifies the other optional stack contents.
static SGRHomeKind stackKind(UIStackView *stack) {
    for (UIView *part in stack.arrangedSubviews) {
        NSString *name = NSStringFromClass(part.class);
        SGRHomeKind optional = optionalKind(name);
        if (optional == SGRHomeKindKeep) return optional;
    }
    return stack.arrangedSubviews.count >= 2 ? SGRHomeKindDrop : SGRHomeKindPending;
}

// A shelf stays unless its heading names one that is switched off; one with no heading to read yet stays, and
// HomeHeadings.x asks the cell to measure again once there is one.
static SGRHomeKind shelfKind(UIView *shelf) {
    NSString *identity = SGRHomeShelfIdentity(shelf);
    if (!identity) return SGRHomeKindKeep;
    SGRHomeNoteShelf(identity);
    return SGRHomeShelfHidden(identity) ? SGRHomeKindDrop : SGRHomeKindKeep;
}

// Before the cell is measured, so the height it reports is without the heading.
static void dropDJHeading(UIView *content, BOOL isDJ) {
    if (!isDJ) return;
    UIStackView *stack = (UIStackView *)content.subviews.firstObject.subviews.firstObject;
    if (![stack isKindOfClass:UIStackView.class]) return;
    for (UIView *part in stack.arrangedSubviews) {
        if (part.hidden || ![NSStringFromClass(part.class) containsString:@"Home_HeadingElementKit"]) continue;
        part.hidden = YES;
        logOnce(@"DJ heading hidden");
    }
}

static BOOL isNewMusicFridayBanner(UIView *root) {
    if (!SGBelowiOS26() || !SGUseLegacyGlass()) return NO;
    UIImageView *image = SGRHomeFridayBannerImageIn(root);
    if (image.image) SGRHomeTintFridayBanner(root, image.image);
    return image != nil;
}

static SGRHomeKind kindOf(UIView *content, NSString **rootName, BOOL isDJ) {
    UIView *root = content.subviews.firstObject.subviews.firstObject;
    if (!root) return SGRHomeKindPending;
    *rootName = NSStringFromClass(root.class);
    if (isDJ) return SGHidden(SGRKeyHomeHideDJ) ? SGRHomeKindDrop : SGRHomeKindKeep;
    if ([*rootName containsString:@"Discovery_BannerKit.FullBleedBannerElementView"] &&
        isNewMusicFridayBanner(root)) return SGRHomeKindKeep;
    static Class shelf;
    if (!shelf) shelf = NSClassFromString(@"_TtC16Home_CarouselKit29TouchCancellingCollectionView");
    if (shelf && [root isKindOfClass:shelf]) return shelfKind(root);
    if ([root isKindOfClass:UICollectionView.class]) return gridKind((UICollectionView *)root);
    if ([root isKindOfClass:UIStackView.class]) return stackKind((UIStackView *)root);
    return optionalKind(*rootName);
}

void SGRHomeMeasureAgain(UIView *view) {
    UIView *cell = view;
    while (cell && ![cell isKindOfClass:UICollectionViewCell.class]) cell = cell.superview;
    // A cell of a shelf's own list: the page's cell is the one around that.
    for (UIView *v = cell.superview; v; v = v.superview) {
        if ([v isKindOfClass:UICollectionViewCell.class]) cell = v;
    }
    if (!cell || !isSection(((UICollectionViewCell *)cell).contentView)) return;
    // The list asks a self-sizing cell for its size again once the cell's item is invalidated in the layout and the
    // cell lays out; the cell's intrinsic size alone was not enough for a cell already sized.
    dispatch_async(dispatch_get_main_queue(), ^{
        UIView *v = cell.superview;
        while (v && ![v isKindOfClass:UICollectionView.class]) v = v.superview;
        UICollectionView *list = (UICollectionView *)v;
        NSIndexPath *path = list ? [list indexPathForCell:(UICollectionViewCell *)cell] : nil;
        [cell invalidateIntrinsicContentSize];
        [cell setNeedsLayout];
        if (!path) return;
        UICollectionViewLayoutInvalidationContext *context = [[[list.collectionViewLayout class] invalidationContextClass] new];
        [context invalidateItemsAtIndexPaths:@[path]];
        [list.collectionViewLayout invalidateLayoutWithContext:context];
    });
}

// A dropped section's cell is 0 tall, but what it holds keeps the height it measured at, hidden and cut off
// by the cell. Spotify's content squeezed to 0 with the cell (trees/continuous/1.txt:375-381, every stack,
// heading and card at {402, 0}) breaks its required constraints on every layout pass of the cell, which
// held the main thread for up to 1.5 s at a time where dropped sections scrolled in (home perf, 2026-09-17).
static void collapse(UICollectionViewCell *cell, CGFloat natural) {
    UIView *content = cell.contentView;
    NSNumber *stored = objc_getAssociatedObject(cell, &kCollapsedKey);
    if (!stored || stored.doubleValue != natural) {
        objc_setAssociatedObject(cell, &kCollapsedKey, @(natural), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (content.autoresizingMask & UIViewAutoresizingFlexibleHeight) content.autoresizingMask &= ~UIViewAutoresizingFlexibleHeight;
    CGRect frame = CGRectMake(0, 0, cell.bounds.size.width, natural);
    if (!CGRectEqualToRect(content.frame, frame)) content.frame = frame;
    if (!content.hidden) content.hidden = YES;
    if (!cell.clipsToBounds) cell.clipsToBounds = YES;
    if (!cell.accessibilityElementsHidden) cell.accessibilityElementsHidden = YES;
}

static void expand(UICollectionViewCell *cell) {
    UIView *content = cell.contentView;
    objc_setAssociatedObject(cell, &kCollapsedKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    content.autoresizingMask |= UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    content.frame = cell.bounds;
    content.hidden = NO;
    cell.clipsToBounds = NO;
    cell.accessibilityElementsHidden = NO;
}

%hook _TtC12Element_List18CollectionViewCell
- (UICollectionViewLayoutAttributes *)preferredLayoutAttributesFittingAttributes:(UICollectionViewLayoutAttributes *)attributes {
    UICollectionViewCell *cell = (UICollectionViewCell *)self;
    UIView *content = cell.contentView;
    if (!isSection(content)) return %orig;
    CFTimeInterval began = SGRHomeProbeBegin();
    UIView *rootBefore = content.subviews.firstObject.subviews.firstObject;
    BOOL isDJ = sectionContainsDJ(cell, rootBefore);
    dropDJHeading(content, isDJ);
    UICollectionViewLayoutAttributes *result = %orig;

    // Reuse the subtree classification rather than rescanning every stack child.
    // A lazy section can install a different root during Spotify's sizing call;
    // only then must the new root be classified afresh.
    UIView *rootAfter = content.subviews.firstObject.subviews.firstObject;
    if (rootAfter != rootBefore) isDJ = sectionContainsDJ(cell, rootAfter);
    NSString *rootName = nil;
    SGRHomeKind kind = kindOf(content, &rootName, isDJ);
    if (kind == SGRHomeKindDrop && SGRHomeFollowingFeed(cell)) kind = SGRHomeKindKeep;
    BOOL collapsed = objc_getAssociatedObject(cell, &kCollapsedKey) != nil;
    if (kind == SGRHomeKindDrop) {
        collapse(cell, MAX(1, result.size.height));
        result.size = CGSizeMake(result.size.width, 0);
        markDropped(cell, attributes.indexPath.section, YES);
        logOnce([@"dropped a section of " stringByAppendingString:rootName]);
    } else if (kind == SGRHomeKindKeep) {
        // Cells are reused across kinds: one collapsed before holds a section to keep now.
        if (collapsed) expand(cell);
        // The page's color (HomeHeader.x) shows through a kept section; Spotify paints a shelf black on each configure.
        UIView *root = content.subviews.firstObject.subviews.firstObject;
        if (SGRHomeLook() && [root isKindOfClass:UICollectionView.class] && ![root.backgroundColor isEqual:UIColor.clearColor]) root.backgroundColor = UIColor.clearColor;
        markDropped(cell, attributes.indexPath.section, NO);
        logOnce([@"kept a section of " stringByAppendingString:rootName]);
    } else {
        logOnce([@"sized a section before its root was in, left as it is: " stringByAppendingString:rootName ?: @"no root"]);
    }
    SGRHomeProbeEnd(SGRHomeProbeSections, began);
    return result;
}

// The cell's own passes may size the content to the cell again. Skip %orig while collapsed:
// -[UICollectionViewCell layoutSubviews] resets contentView.frame back to cell.bounds (height 0), which fights
// collapse()'s natural height and deadlocks iOS 26's interactive sheet-dismissal layout pass in an infinite loop.
// Also guard against a model-hidden section cell ever being dequeued at < 1pt height without passing through
// preferredLayoutAttributesFittingAttributes:.
- (void)layoutSubviews {
    UICollectionViewCell *cell = (UICollectionViewCell *)self;
    NSNumber *natural = objc_getAssociatedObject(cell, &kCollapsedKey);
    if (natural) {
        if (isSection(cell.contentView)) {
            collapse(cell, natural.doubleValue);
            return;
        }
        expand(cell);
    }
    %orig;
    if (cell.bounds.size.height < 1 && isSection(cell.contentView)) {
        UIView *v = cell.superview;
        while (v && ![v isKindOfClass:UICollectionView.class]) v = v.superview;
        UICollectionView *list = (UICollectionView *)v;
        NSIndexPath *path = isHomeList(list) ? [list indexPathForCell:cell] : nil;
        if (path && !SGRHomeFollowingFeed(list)) {
            NSArray *entry = modelEntry(list, path.section);
            if (modelCall(entry) == SGRHomeModelHide) collapse(cell, 1);
        }
    }
}

- (void)prepareForReuse {
    %orig;
    invalidateDJSectionCache((UICollectionViewCell *)self);
    if (objc_getAssociatedObject(self, &kCollapsedKey)) expand((UICollectionViewCell *)self);
}
%end

BOOL SGRHomeSectionCollapsed(UIView *cell) {
    return objc_getAssociatedObject(cell, &kCollapsedKey) != nil;
}

%ctor {
    // Registered whatever the switch says: the flag rows elsewhere lock to these while it is on.
    SGRedesignForceFlags(@"home", @{
        // The badge on the DJ card.
        @"ios-home-evopage-impl.dj_mdc_beta_badge_enabled": @NO,
        // The prompt field for Spotify's AI on Home.
        @"ios-home-evopage-impl.interactive_entrypoint_enabled": @NO,
    });
    if (!SGRedesignedUI()) return;
    %init;
    SGRequireClasses(@[
        @"_TtC12Element_List18CollectionViewCell",
        @"_TtC16Home_CarouselKit29TouchCancellingCollectionView",
    ]);
}
