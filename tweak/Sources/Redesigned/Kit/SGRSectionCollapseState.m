#import "SGRSectionCollapseState.h"

@interface SGRSectionCollapseEntry : NSObject
@property (nonatomic, readonly) NSMutableIndexSet *droppedItems;
@property (nonatomic, readonly) NSMutableIndexSet *keptItems;
@property (nonatomic) NSInteger totalItems;
@end

@implementation SGRSectionCollapseEntry

- (instancetype)init {
    self = [super init];
    if (self) {
        _droppedItems = [NSMutableIndexSet indexSet];
        _keptItems = [NSMutableIndexSet indexSet];
    }
    return self;
}

@end

@implementation SGRSectionCollapseTracker {
    NSMutableDictionary<NSNumber *, SGRSectionCollapseEntry *> *_sections;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _sections = [NSMutableDictionary dictionary];
    }
    return self;
}

- (BOOL)setItem:(NSInteger)item inSection:(NSInteger)section dropped:(BOOL)dropped totalItems:(NSInteger)totalItems {
    if (item < 0 || section < 0) return NO;

    SGRSectionCollapseAction beforeAction = [self actionForSection:section];

    NSNumber *key = @(section);
    SGRSectionCollapseEntry *entry = _sections[key];
    if (!entry) {
        entry = [[SGRSectionCollapseEntry alloc] init];
        _sections[key] = entry;
    }

    NSUInteger index = (NSUInteger)item;
    if (dropped) {
        [entry.droppedItems addIndex:index];
        [entry.keptItems removeIndex:index];
    } else {
        [entry.keptItems addIndex:index];
        [entry.droppedItems removeIndex:index];
    }

    if (totalItems > 0) {
        if (entry.totalItems > totalItems) {
            NSRange stale = NSMakeRange((NSUInteger)totalItems, NSUIntegerMax - (NSUInteger)totalItems);
            [entry.droppedItems removeIndexesInRange:stale];
            [entry.keptItems removeIndexesInRange:stale];
        }
        entry.totalItems = totalItems;
    }

    SGRSectionCollapseAction afterAction = [self actionForSection:section];
    return beforeAction != afterAction;
}

- (SGRSectionCollapseAction)actionForSection:(NSInteger)section {
    if (section < 0) return SGRSectionCollapseNone;
    SGRSectionCollapseEntry *entry = _sections[@(section)];
    if (!entry) return SGRSectionCollapseNone;

    NSUInteger droppedCount = entry.droppedItems.count;
    if (droppedCount == 0) return SGRSectionCollapseNone;

    NSUInteger keptCount = entry.keptItems.count;
    NSInteger totalItems = entry.totalItems;
    BOOL allDropped = (keptCount == 0) && (totalItems <= 0 ? YES : droppedCount >= (NSUInteger)totalItems);
    if (allDropped) return SGRSectionCollapseFull;

    BOOL trailingDropped = (totalItems > 0) && [entry.droppedItems containsIndex:(NSUInteger)(totalItems - 1)];
    if (_collapseMixedSpacing) {
        return trailingDropped ? SGRSectionCollapseMixedTrailing : SGRSectionCollapseMixed;
    }
    return trailingDropped ? SGRSectionCollapseTrailingOnly : SGRSectionCollapseNone;
}

- (void)reset {
    [_sections removeAllObjects];
}

@end
