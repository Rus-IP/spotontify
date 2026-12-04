// Pure Foundation state tracker for collapsing compositional layout sections whose cells were dropped.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, SGRSectionCollapseAction) {
    SGRSectionCollapseNone = 0,
    SGRSectionCollapseFull,         // all items in section dropped -> zero top/bottom insets, interGroupSpacing, boundarySupplementaryItems
    SGRSectionCollapseMixed,        // mixed section with collapseMixedSpacing enabled -> zero interGroupSpacing (no trailing bottom drop)
    SGRSectionCollapseMixedTrailing,// mixed section with trailing item dropped -> zero interGroupSpacing AND bottom inset
    SGRSectionCollapseTrailingOnly, // non-mixed section where trailing item is dropped -> zero bottom inset only
};

@interface SGRSectionCollapseTracker : NSObject

@property (nonatomic) BOOL collapseMixedSpacing;

- (BOOL)setItem:(NSInteger)item inSection:(NSInteger)section dropped:(BOOL)dropped totalItems:(NSInteger)totalItems;
- (SGRSectionCollapseAction)actionForSection:(NSInteger)section;
- (void)reset;

@end

NS_ASSUME_NONNULL_END
