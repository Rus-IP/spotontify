// A skeleton of a page: grey shapes where its picture, its text, its buttons and its rows will be, on the
// redesign's black field, drawn once and then left still -- no shimmer, no fade -- until the page itself
// replaces it in one frame. The page that draws it gives the shapes in its own coordinates, read from its
// own layout, so the skeleton stands where the content will.
//
// Ownership: the view that adds it (SGRArtworkField's veil). Threading: main thread only.
#import <UIKit/UIKit.h>

@interface SGRSkeleton : UIView
// The picture's place at the top of the page, from y 0 down to `bottom`, its last stretch fading into the field
// as the cover dissolves into it.
- (void)addPictureTo:(CGFloat)bottom;
// A shape with rounded corners: a line of text (a bar), a button, a cover.
- (void)addShape:(CGRect)frame radius:(CGFloat)radius;
// Takes everything drawn away, to draw again where the page now lays out.
- (void)clear;
// Whether anything has been drawn.
@property (nonatomic, readonly) BOOL drawn;
@end
