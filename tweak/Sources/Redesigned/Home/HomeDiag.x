// Home redesign, diagnostics for the feed that jerks as it scrolls and seems to end too early (marks 20, 27, 35, 36
// and 39, 4-5 Dec 2026; .agents/notes/home-feed-jumps-preload.md). Nothing here changes what Home does: it logs, each
// kind of line a limited number of times per launch.
//
//   [diag:home-model]  the model's kind for each section (HomeFeed.swift) whenever the list's section count changes:
//                      Spotify's feed coming in, again, or a page more of it, and where the list stood then
//   [diag:home-layout] each relayout of the whole list (a full invalidation, or one with new section and item counts),
//                      with the mod's reason when the mod asked for it, and the first frames outside the mod otherwise
//   [diag:home-drop]   each section the mod hides or shows again (HomeSections.x), with its kind in the model and how far
//                      it was from the screen, the decision arriving as the preload measures the section
//   [diag:home-size]   a section whose measured height differs from its height in the layout by 40pt or more, with its
//                      kind, and whether it was above the screen, where a change moves everything under the finger
//   [diag:home-end]    where a scroll comes to rest near the end of the feed: the content, the offset, the last sections
//                      with their kinds and heights, and the relayouts and re-measurings since the last such line
#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Home.h"

// HomeFeed.swift.
@interface SGRHomeFeed : NSObject
+ (NSArray *)kindsOf:(id)page;
@end

static const CGFloat kSizeChange = 40;
static const NSUInteger kSectionsPerLine = 8;

static NSUInteger sg_fullRelayouts, sg_sizingInvalidations, sg_sizeChanges;
static NSString *sg_cause;
static BOOL sg_inFull;

static BOOL isHomeList(UICollectionView *list) {
    static Class page;
    if (!page) page = NSClassFromString(@"_TtC16Home_EvoPageImpl33EvoLoadableResourceViewController");
    return list && page && [(id)list.delegate isKindOfClass:page];
}

static CGFloat visibleTop(UICollectionView *list) {
    return list.contentOffset.y + list.adjustedContentInset.top;
}

static NSString *where(UICollectionView *list) {
    return [NSString stringWithFormat:@"offset %.0f of %.0f, dragging %d decelerating %d", visibleTop(list),
            list.contentSize.height, list.isDragging, list.isDecelerating];
}

#pragma mark - the model

static NSArray<NSString *> *sg_kinds;
static NSInteger sg_kindsSections = -1;

// The model's kind per section, read again when the list's section count changes; nil when it can't be read.
static NSArray<NSString *> *kinds(UICollectionView *list) {
    NSInteger sections = list.numberOfSections;
    if (sections == sg_kindsSections) return sg_kinds;
    sg_kinds = [SGRHomeFeed kindsOf:list.delegate];
    sg_kindsSections = sections;
    return sg_kinds;
}

static NSString *kindOf(UICollectionView *list, NSInteger section) {
    NSArray<NSString *> *all = kinds(list);
    return section >= 0 && section < (NSInteger)all.count ? all[section] : @"(no model)";
}

static NSMutableDictionary<NSNumber *, NSNumber *> *sg_heights;
static void followEnd(UICollectionView *list);

static void noteModel(UICollectionView *list) {
    static NSInteger loggedSections = -1;
    static NSUInteger lines;
    NSInteger sections = list.numberOfSections;
    if (sections == loggedSections) return;
    NSInteger was = loggedSections;
    loggedSections = sections;
    [sg_heights removeAllObjects];
    followEnd(list);
    if (lines >= 12) return;
    lines++;
    NSArray<NSString *> *all = kinds(list);
    SGLog(@"[diag:home-model] %ld sections (was %ld), model %@, %@", (long)sections, (long)was,
          all ? [NSString stringWithFormat:@"%lu", (unsigned long)all.count] : @"unreadable", where(list));
    for (NSUInteger start = 0; start < all.count; start += kSectionsPerLine) {
        NSMutableArray<NSString *> *parts = [NSMutableArray array];
        for (NSUInteger i = start; i < MIN(all.count, start + kSectionsPerLine); i++) {
            [parts addObject:[NSString stringWithFormat:@"%lu %@", (unsigned long)i, all[i]]];
        }
        SGLog(@"[diag:home-model]   %@", [parts componentsJoinedByString:@" | "]);
    }
}

#pragma mark - who relaid the list out

void SGRHomeDiagCause(NSString *cause) {
    sg_cause = cause;
}

// The first frames of the stack outside the mod and the hooking library: Spotify or UIKit, and what in them.
static NSString *callers(void) {
    NSArray<NSString *> *stack = NSThread.callStackSymbols;
    NSMutableArray<NSString *> *outside = [NSMutableArray array];
    for (NSUInteger i = 1; i < stack.count && outside.count < 4; i++) {
        NSString *frame = stack[i];
        if ([frame containsString:@"spotifyglass"] || [frame containsString:@"libsubstrate"] || [frame containsString:@"ellekit"] ||
            [frame containsString:@"libhooker"] || [frame containsString:@"CydiaSubstrate"]) continue;
        // "12  UIKitCore  0x00000001a2b3c4d5 -[UICollectionView _updateWithItems:] + 1234": the image and the symbol.
        NSString *compact = [frame stringByReplacingOccurrencesOfString:@"^\\d+\\s+|0x[0-9a-f]+\\s+" withString:@""
                                                                options:NSRegularExpressionSearch range:NSMakeRange(0, frame.length)];
        [outside addObject:[compact stringByReplacingOccurrencesOfString:@"\\s+" withString:@" " options:NSRegularExpressionSearch
                                                                   range:NSMakeRange(0, compact.length)]];
    }
    return [outside componentsJoinedByString:@" < "];
}

static void noteRelayout(UICollectionView *list, NSString *what) {
    sg_fullRelayouts++;
    static NSUInteger logged;
    if (logged >= 60) return;
    logged++;
    SGLog(@"[diag:home-layout] %@ #%lu by %@, %@", what, (unsigned long)sg_fullRelayouts,
          sg_cause ? [@"the mod: " stringByAppendingString:sg_cause] : callers(), where(list));
}

%hook UICollectionViewCompositionalLayout
- (void)prepareLayout {
    %orig;
    UICollectionView *list = ((UICollectionViewLayout *)self).collectionView;
    if (isHomeList(list)) noteModel(list);
}

- (void)invalidateLayout {
    UICollectionView *list = ((UICollectionViewLayout *)self).collectionView;
    if (!isHomeList(list) || sg_inFull) {
        %orig;
        return;
    }
    noteRelayout(list, @"whole relayout");
    sg_inFull = YES;
    %orig;
    sg_inFull = NO;
}

- (void)invalidateLayoutWithContext:(UICollectionViewLayoutInvalidationContext *)context {
    UICollectionView *list = ((UICollectionViewLayout *)self).collectionView;
    if (!sg_inFull && isHomeList(list)) {
        if (context.invalidateEverything) noteRelayout(list, @"whole relayout (context)");
        else if (context.invalidateDataSourceCounts) noteRelayout(list, @"new counts");
        else sg_sizingInvalidations++;
    }
    %orig;
}
%end

%hook UICollectionView
- (void)reloadData {
    if (isHomeList((UICollectionView *)self)) noteRelayout((UICollectionView *)self, @"reloadData");
    %orig;
}
%end

#pragma mark - what the mod hides, and what changes size

void SGRHomeDiagDropped(UICollectionView *list, NSInteger section, BOOL dropped) {
    if (!isHomeList(list)) return;
    static NSUInteger logged;
    if (logged >= 80) return;
    logged++;
    CGRect frame = CGRectNull;
    if (section < list.numberOfSections && [list numberOfItemsInSection:section] > 0) {
        frame = [list.collectionViewLayout layoutAttributesForItemAtIndexPath:[NSIndexPath indexPathForItem:0 inSection:section]].frame;
    }
    CGFloat top = visibleTop(list), bottom = list.contentOffset.y + list.bounds.size.height - list.adjustedContentInset.bottom;
    NSString *place = CGRectIsNull(frame) ? @"not laid out"
        : CGRectGetMaxY(frame) <= top ? [NSString stringWithFormat:@"%.0f above the screen", top - CGRectGetMaxY(frame)]
        : CGRectGetMinY(frame) >= bottom ? [NSString stringWithFormat:@"%.0f below the screen", CGRectGetMinY(frame) - bottom]
        : @"on screen";
    SGLog(@"[diag:home-drop] %@ section %ld (%@), %.0f tall in the layout, %@; %@", dropped ? @"hid" : @"showed again",
          (long)section, kindOf(list, section), CGRectIsNull(frame) ? 0 : frame.size.height, place, where(list));
}

// The height the layout is given, after every hook of the cell's: from inside HomeSections.x's own hook it read the
// cell before HomeTopPicks.x draws the top shelf larger, so Top picks logged 333 -> 251 on every pass while the layout
// kept 333 (combined #7, 5 Dec 2026), and a real move of the feed was lost among them.
void SGRHomeDiagSized(UICollectionView *list, UICollectionViewLayoutAttributes *before, CGFloat height) {
    if (!isHomeList(list) || !before.indexPath) return;
    NSInteger section = before.indexPath.section;
    if (!sg_heights) sg_heights = [NSMutableDictionary dictionary];
    NSNumber *measured = sg_heights[@(section)];
    sg_heights[@(section)] = @(height);
    CGFloat change = height - before.size.height;
    if (fabs(change) < kSizeChange) return;
    BOOL above = CGRectGetMaxY(before.frame) <= visibleTop(list);
    // A first measuring below the screen only replaces the estimate where nothing is seen: counted, not logged.
    if (!measured && !above) return;
    sg_sizeChanges++;
    static NSUInteger logged;
    if (logged >= 80) return;
    logged++;
    SGLog(@"[diag:home-size] section %ld (%@) %.0f -> %.0f, %@, %@; %@", (long)section, kindOf(list, section),
          before.size.height, height, measured ? [NSString stringWithFormat:@"measured %.0f before", measured.doubleValue] : @"first measuring",
          above ? @"above the screen: the feed moves" : @"on or below the screen", where(list));
}

#pragma mark - where a scroll ends

static void logEnd(UICollectionView *list) {
    CGFloat maxOffset = list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.size.height;
    // Only near the end: within a screen and a half of the furthest the list can go.
    if (list.contentOffset.y < maxOffset - list.bounds.size.height * 1.5) return;
    static CGFloat loggedContent = -1;
    static NSInteger loggedSections = -1;
    NSInteger sections = list.numberOfSections;
    if (list.contentSize.height == loggedContent && sections == loggedSections) return;
    loggedContent = list.contentSize.height;
    loggedSections = sections;
    static NSUInteger logged;
    if (logged >= 20) return;
    logged++;
    NSMutableArray<NSString *> *last = [NSMutableArray array];
    for (NSInteger section = MAX(0, sections - 6); section < sections; section++) {
        CGFloat height = 0;
        if ([list numberOfItemsInSection:section] > 0) {
            height = [list.collectionViewLayout layoutAttributesForItemAtIndexPath:[NSIndexPath indexPathForItem:0 inSection:section]].frame.size.height;
        }
        [last addObject:[NSString stringWithFormat:@"%ld %@ %.0f", (long)section, kindOf(list, section), height]];
    }
    SGLog(@"[diag:home-end] content %.0f, offset %.0f of max %.0f, inset %@, %ld sections, model %lu; whole relayouts %lu, "
          @"sizing invalidations %lu, size changes %lu; last: %@",
          list.contentSize.height, list.contentOffset.y, maxOffset, NSStringFromUIEdgeInsets(list.adjustedContentInset),
          (long)sections, (unsigned long)kinds(list).count, (unsigned long)sg_fullRelayouts, (unsigned long)sg_sizingInvalidations,
          (unsigned long)sg_sizeChanges, [last componentsJoinedByString:@" | "]);
    sg_sizingInvalidations = 0;
}

// Once the list has stood still for a third of a second: one pending check at a time, not one per frame.
static void followEnd(UICollectionView *list) {
    static char kEndKey;
    static CFTimeInterval lastMove;
    static BOOL pending;
    SGRFollowOffset(list, &kEndKey, ^(UIScrollView *scroll) {
        lastMove = CACurrentMediaTime();
        if (pending) return;
        pending = YES;
        __weak UIScrollView *weakScroll = scroll;
        __block void (^check)(void);
        void (^body)(void) = ^{
            UICollectionView *list = (UICollectionView *)weakScroll;
            if (!list) { pending = NO; check = nil; return; }
            CFTimeInterval still = CACurrentMediaTime() - lastMove;
            if (still < 0.33 || list.isDragging || list.isDecelerating) {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.33 * NSEC_PER_SEC)), dispatch_get_main_queue(), check);
                return;
            }
            pending = NO;
            check = nil;
            logEnd(list);
        };
        check = body;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.33 * NSEC_PER_SEC)), dispatch_get_main_queue(), check);
    });
}

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
}
