// A skeleton of a page: placeholder shapes where its picture, its text, its buttons and its rows will be, on the
// redesign's field (or on a glass popover), with a GPU-only shimmer sweep (disabled under Reduce Motion) until the
// page itself replaces it in one frame.
//
// Ownership: the view that adds it (SGRArtworkField's veil, LibraryTabOpen, HomeFriendsPopover).
// Threading: main thread only.
#import <UIKit/UIKit.h>

typedef NS_ENUM(NSInteger, SGRSkeletonHeaderStyle) {
    SGRSkeletonHeaderMedia,    // album / playlist: hero or square cover, title/creator/meta, 4-button centered row
    SGRSkeletonHeaderShow,     // show / podcast: hero or square cover, title/creator/meta, Info + round Play + Trailing
    SGRSkeletonHeaderCompact,  // Liked Songs / Your Episodes / liked-by-artist: no cover, compact title/count + action row
    SGRSkeletonHeaderArtist,   // artist: full-bleed hero, name/logo + listeners, info + round Play + Follow, optional tab strip
};

// Resolves the top safe-area inset reliably even before `view` has attached to a window (falling back through
// view -> view.window -> key/foreground UIWindowScene window -> 47) so frame-0 and frame-1 keys never jump.
CGFloat SGRSkeletonSafeTop(UIView *view);

@interface SGRSkeleton : UIView
// Fill color for bars, circles and thumbnails. Defaults to opaque white 0.17 (strictly above 0.10 so SGRAmoled.x
// never repaints it black). Glass surfaces (such as the friends popover) may set a translucent white instead.
@property (nonatomic, strong) UIColor *shapeColor;
// Optional layout hints for SGRSkeletonHeaderMedia, reset on -clear.
@property (nonatomic) CGFloat actionRowY;
@property (nonatomic) NSUInteger actionCount;
@property (nonatomic) BOOL hasEditorialNote;
@property (nonatomic) BOOL hasCurationChips;
@property (nonatomic) CGFloat rowsTopOverride;
// The picture's place at the top of the page, from y 0 down to `bottom`, its last stretch fading into the field
// as the cover dissolves into it.
- (void)addPictureTo:(CGFloat)bottom;
// A shape with rounded corners: a line of text (a bar), a button, a cover.
- (void)addShape:(CGRect)frame radius:(CGFloat)radius;
// Draws a canonical page header matching the screen's layout and active mod settings, returning where rows start.
// `headerHeight` <= 0 picks the canonical height for `style` and `self.bounds.size.width`.
- (void)drawHeader:(SGRSkeletonHeaderStyle)style
           safeTop:(CGFloat)safeTop
      headerHeight:(CGFloat)headerHeight
         fullBleed:(BOOL)fullBleed
        artistLogo:(BOOL)artistLogo
         showsTabs:(BOOL)showsTabs
         rowsStart:(CGFloat *)outRowsTop;
// Fills the remaining vertical height from `top` with list row shapes matching the screen's row geometry.
- (void)addRowsFromY:(CGFloat)top
           rowHeight:(CGFloat)rowHeight
           thumbSize:(CGFloat)thumbSize
         thumbRadius:(CGFloat)thumbRadius
       leadingNumber:(BOOL)leadingNumber
            twoLines:(BOOL)twoLines;
// Fills the remaining vertical height from `top` with square-cover grid cards (Library grid view).
- (void)addGridFromY:(CGFloat)top columns:(NSUInteger)columns;
// Fills the remaining vertical height from `top` with 2-column category cards and section headings (Search Browse).
- (void)addBrowseFromY:(CGFloat)top;
// Draws horizontal friend-activity slots matching SGRHomeFriendsItem geometry.
- (void)addFriendSlotsFromX:(CGFloat)startX
                      count:(NSUInteger)count
                  itemWidth:(CGFloat)itemWidth
                        gap:(CGFloat)gap
                   ringSize:(CGFloat)ringSize
                   faceSize:(CGFloat)faceSize;
// Takes everything drawn away, to draw again when bounds change.
- (void)clear;
// Whether anything has been drawn.
@property (nonatomic, readonly) BOOL drawn;
@end
