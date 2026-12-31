// The artwork field: one continuous color taken from the artwork (SGRPalette.h) behind a whole
// redesigned page, with no card and no seam anywhere. The player's field also carries the
// artwork itself at the top, blurred and dimmed and dissolving into the color (showsBackdrop).
//
// Nothing is blurred live and nothing is masked: the view draws a solid color layer, a black gradient
// layer (fading the player's color to black, and a page's to a darker shade of itself) and at most one
// bitmap layer rendered off the main thread, so it costs a few composited layers while the page moves. A new color or bitmap crossfades over
// SGRCrossfade; the same image again is a no-op.
//
// Ownership: the screen that installs a field owns it (usually retained by its superview and an
// associated object). The field retains its last image and palette only.
// Threading: main thread only; the palette work it starts runs off it.
#import <UIKit/UIKit.h>
#import "SGRSkeleton.h"

@interface SGRArtworkField : UIView
// Where the color, the fade to black and the backdrop reach past the bounds (overscroll, a plane
// that does not clip): positive values draw outside. The field never clips.
@property (nonatomic) UIEdgeInsets bleed;
@property (nonatomic) BOOL showsBackdrop;
// The player's moving field instead of the still backdrop (SGRFlow.h): the artwork's colors drifting
// over the whole of the bounds, with no fade to black. It moves only while the field is in a window,
// the app is in front, the player is not opening or closing, Reduce Motion and Low Power Mode are off
// and nothing holds it (motionHeld); otherwise it stays still where it was.
@property (nonatomic) BOOL flows;
// Fluid artwork instead (SGRFluid.h): the cover itself blurred and slowly turning over the whole of the
// bounds, under the same conditions for moving as `flows`. Setting one turns the other off.
@property (nonatomic) BOOL fluid;
// Plain black (#000000) over the whole of the bounds and the bleed instead of any of the above: no color read
// from the artwork, no backdrop, nothing moving. Turns `flows` and `fluid` off. Turned off, the field reads the
// last artwork again for the `flows` and `fluid` it has then, so set those first.
@property (nonatomic) BOOL solidBlack;
// A picture of the owner's over the black, aspect-fill over the whole of the bounds and the bleed, under a dark
// veil. Still: nothing is read from it and nothing moves. Meant for `solidBlack`; nil for none.
@property (nonatomic, strong) UIImage *photo;
// Held still by the owner (the player while playback is paused, or while an Animated artwork clip covers
// the field).
@property (nonatomic) BOOL motionHeld;
// Covered by something opaque the owner lays over the whole of the bounds (the player's Animated artwork
// clip): the Fluid copies are hidden rather than composited under it for nothing, and come back where they
// were when it is NO again. Set it only once the cover is opaque, and back before it starts to fade.
@property (nonatomic) BOOL covered;
// The backdrop's height in points from the top of the bounds; 0 is the window's height.
@property (nonatomic) CGFloat backdropHeight;
// SGRNeutralField until a color arrives.
@property (nonatomic, readonly) UIColor *fieldColor;
// YES once the colors read from an artwork are in (a provisional color is not); copied by copyVisualStateFrom:.
@property (nonatomic, readonly, getter=isArtworkRead) BOOL artworkRead;
// Posted on the main thread with the field as its object when fieldColor changes, for a view that paints
// itself with it and is not laid out again.
#define SGRFieldColorChangedNotification @"SGRFieldColorChanged"

// The color from the artwork's main color rather than its bottom edge (SGRPaletteRequest's mainColor): a
// playlist, album or artist page, whose cover dissolves into the field. The player keeps the edge, where its
// backdrop meets the color. Such a page keeps the color to its foot, a little darker there, instead of fading to
// black (SGRPageColorFor). Set before the first artwork.
@property (nonatomic) BOOL mainColor;

// A color Spotify already has for the page (the player's background color, the album's wash), made fit
// to be a field and shown until the first artwork has been read; ignored after that.
- (void)setProvisionalColor:(UIColor *)color;
// Reads the artwork off the main thread and crossfades the result in (without animation when
// `animated` is NO or the field is not in a window). The same image, or the same non-nil identity,
// as the last call is a no-op, and a result that lands after a newer call is dropped. nil keeps
// what the field shows.
- (void)setArtwork:(UIImage *)image identity:(NSString *)identity animated:(BOOL)animated;

// A page that comes in whole rather than a piece at a time: until the field has read its first artwork, a veil
// of the neutral field lies over everything `page` holds but its pinned ⋯ (SGRPinnedMore), and then fades away
// at once, with the cover, the color and the text that arrived under it. The back button is the navigation
// bar's, outside the page, and stays. A page whose artwork never comes is shown after SGRFieldHoldLimit, and
// one that knows it has none releases itself (-showPage). Called from the page's own pass, which keeps the
// veil on top; nothing once the page has been shown, so a page coming back is never held again.
- (void)holdPage:(UIView *)page;
- (void)showPage;
// A page held the way the sample loading screen holds one (owner, 5 Dec 2026): the veil carries a skeleton of
// the page, and the page is shown once its artwork is read *and* `list` (its one list) has non-empty content
// that has not changed for SGRFieldListSettle, so the sections under the tracks are in when it comes, not after;
// then the veil goes in one frame, no fade, and the skeleton with it. A list that does not settle is shown
// after SGRFieldListLimit. `list` may be nil until the page has one (-attachHeldList:).
- (void)holdPage:(UIView *)page list:(UIScrollView *)list;
// Attaches or upgrades the list watched while held (replacing nil or an empty list once the real list appears).
- (void)attachHeldList:(UIScrollView *)list;
// Optional callback run on each settle tick while held (e.g. to catch KVO-swizzled headers whose layoutSubviews
// cannot be observed directly). Automatically cleared when the page is shown or deallocated.
@property (nonatomic, copy) void (^onHoldTick)(void);
// Clean page URI adopted from the frame-0 push skeleton, if any.
@property (nonatomic, readonly, copy) NSString *pageURI;
// Optional callback invoked just before a held page with content is revealed on screen, to record its settled geometry.
@property (nonatomic, copy) void (^onBeforeReveal)(UIView *page, NSString *pageURI);
// Draws the skeleton while the page is held, again only when `key` (where the page lays out what it draws) has
// changed since the last drawing; `draw` gets it at the veil's size, in the page's coordinates. Called from the
// page's own pass.
- (void)drawSkeletonFor:(NSString *)key draw:(void (^)(SGRSkeleton *skeleton))draw;
// Whether a page is held now, so a page's pass does no skeleton work once it has been shown.
@property (nonatomic, readonly) BOOL holding;
// Synchronously copies the rendered layers and visual state from `source`, holding motion still.
- (void)copyVisualStateFrom:(SGRArtworkField *)source;
@end

// How long a page waits for its artwork before it is shown anyway. The Music app shows something at once
// (HIG, Loading: "Show something as soon as possible"), so the wait is short; a page then loads as it used to.
extern const NSTimeInterval SGRFieldHoldLimit;
// A page held with its list (-holdPage:list:): how long the list must stay unchanged, and the longest the page
// is held whatever it waits for. Longer than SGRFieldHoldLimit: the skeleton is the something shown at once.
extern const NSTimeInterval SGRFieldListSettle;
extern const NSTimeInterval SGRFieldListLimit;

// Frame-0 push skeletons: mounted directly on the pushed host controller's view (e.g.
// MusicAppPageHostingViewController.view) as SPNavigationController pushes it, so the skeleton slides in from
// the very first frame (before LoadableTemplateViewController creates or crossfades the inner page) and is
// seamlessly adopted by SGRArtworkField once the inner page mounts.
typedef BOOL (^SGRPushSkeletonHandler)(UIViewController *page, NSString *uri, NSString *navigatedURI, CGRect fallbackBounds);
void SGRRegisterPushSkeleton(SGRPushSkeletonHandler handler);
BOOL SGRFieldRunPushSkeleton(UIViewController *page, NSString *uri, NSString *navigatedURI, CGRect fallbackBounds);
void SGRFieldRecordTappedCover(UIImage *image);
@interface SGRSkeletonLayout : NSObject
@property (nonatomic) CGFloat width;
@property (nonatomic) CGFloat headerBottom;
@property (nonatomic) CGFloat actionRowY;
@property (nonatomic) CGFloat rowsTop;
@property (nonatomic) CGFloat rowHeight;
@property (nonatomic) NSUInteger actionCount;
@property (nonatomic) BOOL hasNote;
@property (nonatomic) BOOL hasCuration;
@end

void SGRFieldCachePageLayout(NSString *uri, SGRSkeletonLayout *layout);
SGRSkeletonLayout *SGRFieldCachedPageLayout(NSString *uri, CGFloat width);

void SGRFieldCachePageColor(NSString *uri, UIColor *color);
void SGRFieldMountHostVeil(UIView *hostView,
                           NSString *uri,
                           CGRect fallbackBounds,
                           UIColor *fallbackColor);
void SGRFieldMountHostSkeleton(UIView *hostView,
                               NSString *uri,
                               CGRect fallbackBounds,
                               NSString *(^keyForBounds)(UIView *host, CGSize size),
                               void (^draw)(SGRSkeleton *skeleton, UIView *host));
BOOL SGRFieldHasPendingHostSkeleton(UIView *view);
BOOL SGRFieldExistsInSubtree(UIView *view);
BOOL SGRFieldHasSkeleton(SGRArtworkField *field);
