// Collapses compositional layout section insets, inter-group spacing, and boundary supplementary items
// when cells inside a section are dropped to zero height.
#import <objc/runtime.h>
#import "Core/SGCore.h"
#import "SGRSectionCollapse.h"
#import "SGRSectionCollapseState.h"

static char kTrackerKey, kPendingInvalidateKey;

static SGRSectionCollapseTracker *trackerForLayout(UICollectionViewLayout *layout) {
    if (![layout isKindOfClass:UICollectionViewCompositionalLayout.class]) return nil;
    SGRSectionCollapseTracker *tracker = objc_getAssociatedObject(layout, &kTrackerKey);
    if (!tracker) {
        tracker = [[SGRSectionCollapseTracker alloc] init];
        objc_setAssociatedObject(layout, &kTrackerKey, tracker, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    return tracker;
}

static UICollectionViewCompositionalLayoutSectionProvider collapsedSectionProvider(
    UICollectionViewCompositionalLayoutSectionProvider inner,
    UICollectionViewCompositionalLayout *(^layout)(void)) {
    return ^NSCollectionLayoutSection *(NSInteger section, id<NSCollectionLayoutEnvironment> environment) {
        NSCollectionLayoutSection *made = inner(section, environment);
        if (!made) return nil;
        UICollectionViewCompositionalLayout *owner = layout();
        SGRSectionCollapseTracker *tracker = owner ? objc_getAssociatedObject(owner, &kTrackerKey) : nil;
        if (!tracker) return made;
        switch ([tracker actionForSection:section]) {
            case SGRSectionCollapseNone:
                break;
            case SGRSectionCollapseFull: {
                NSDirectionalEdgeInsets insets = made.contentInsets;
                insets.top = 0;
                insets.bottom = 0;
                made.contentInsets = insets;
                made.interGroupSpacing = 0;
                made.boundarySupplementaryItems = @[];
                break;
            }
            case SGRSectionCollapseMixed:
                made.interGroupSpacing = 0;
                break;
            case SGRSectionCollapseMixedTrailing: {
                made.interGroupSpacing = 0;
                NSDirectionalEdgeInsets insets = made.contentInsets;
                insets.bottom = 0;
                made.contentInsets = insets;
                break;
            }
            case SGRSectionCollapseTrailingOnly: {
                NSDirectionalEdgeInsets insets = made.contentInsets;
                insets.bottom = 0;
                made.contentInsets = insets;
                break;
            }
        }
        return made;
    };
}

%hook UICollectionViewCompositionalLayout
- (instancetype)initWithSectionProvider:(UICollectionViewCompositionalLayoutSectionProvider)provider
                          configuration:(UICollectionViewCompositionalLayoutConfiguration *)configuration {
    if (!provider) return %orig;
    __block __weak UICollectionViewCompositionalLayout *made = nil;
    UICollectionViewCompositionalLayout *layout = %orig(collapsedSectionProvider(provider, ^{ return made; }), configuration);
    made = layout;
    return layout;
}

- (instancetype)initWithSectionProvider:(UICollectionViewCompositionalLayoutSectionProvider)provider {
    if (!provider) return %orig;
    __block __weak UICollectionViewCompositionalLayout *made = nil;
    UICollectionViewCompositionalLayout *layout = %orig(collapsedSectionProvider(provider, ^{ return made; }));
    made = layout;
    return layout;
}
%end

void SGRSectionCollapseConfigureList(UICollectionView *list, BOOL collapseMixedSpacing) {
    SGRSectionCollapseTracker *tracker = trackerForLayout(list.collectionViewLayout);
    if (!tracker) return;
    tracker.collapseMixedSpacing = collapseMixedSpacing;
}

static void scheduleCollapseInvalidate(UICollectionView *list, UICollectionViewLayout *layout) {
    __weak UICollectionView *weakList = list;
    __weak UICollectionViewLayout *weakLayout = layout;
    NSTimeInterval delay = list.isDragging ? 0.15 : 0.0;
    void (^run)(void) = ^{
        UICollectionView *strongList = weakList;
        UICollectionViewLayout *strongLayout = weakLayout;
        if (!strongLayout) return;
        // Defer mid-drag invalidations so compositional layout never jerks under the user's finger.
        if (strongList && strongList.window && strongList.isDragging) {
            scheduleCollapseInvalidate(strongList, strongLayout);
            return;
        }
        objc_setAssociatedObject(strongLayout, &kPendingInvalidateKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        CGPoint offset = strongList ? strongList.contentOffset : CGPointZero;
        [strongLayout invalidateLayout];
        if (strongList && !strongList.isDecelerating && !CGPointEqualToPoint(strongList.contentOffset, offset)) {
            strongList.contentOffset = offset;
        }
    };
    if (delay > 0) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), run);
    else dispatch_async(dispatch_get_main_queue(), run);
}

void SGRSectionCollapseSetItem(UICollectionView *list, NSIndexPath *path, BOOL dropped) {
    if (!list || !path) return;
    UICollectionViewLayout *layout = list.collectionViewLayout;
    SGRSectionCollapseTracker *tracker = trackerForLayout(layout);
    if (!tracker) return;
    NSInteger sections = [list numberOfSections];
    NSInteger totalItems = (path.section >= 0 && path.section < sections) ? [list numberOfItemsInSection:path.section] : 0;
    BOOL changed = [tracker setItem:path.item inSection:path.section dropped:dropped totalItems:totalItems];
    if (!changed) return;
    if (objc_getAssociatedObject(layout, &kPendingInvalidateKey)) return;
    objc_setAssociatedObject(layout, &kPendingInvalidateKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    scheduleCollapseInvalidate(list, layout);
}

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
}
