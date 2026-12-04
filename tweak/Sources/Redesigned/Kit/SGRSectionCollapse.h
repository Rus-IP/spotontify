// Collapses compositional layout section spacing and supplementary items when cells inside a section
// are dropped by a redesigned screen.
#import <UIKit/UIKit.h>

void SGRSectionCollapseConfigureList(UICollectionView *list, BOOL collapseMixedSpacing);
void SGRSectionCollapseSetItem(UICollectionView *list, NSIndexPath *path, BOOL dropped);
