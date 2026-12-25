// Album redesign: the artwork field behind the whole page, and what the switch forces.
//
// Tree (trees/clean/album/01.txt:22). The page is CreativeWorkPlatform.CreativeWorkTemplateView, and it
// holds, in this order: the header's color wash (a LegacyUI HeaderView the height of the header, with
// Spotify's GradientView in it), CreativeWorkPlatform.Tab with the scrolling list inside it, the sticky
// HeaderNavigationBar, and the two controls Spotify floats over the page, shuffle and play. Nothing of it
// scrolls except what is inside the Tab, so a field put behind the lot stays still while the cover at the
// top of the header slides up over it -- which is what the Music app does with the page color.
//
// So the field is the page's bottom-most view, the size of the view and bleeding past it, with no backdrop
// of its own: the sharp cover at the top of the header is the picture, and AlbumHeader.x fades it into
// exactly this field's color, and conceals Spotify's wash so the field is what shows. What Spotify paints
// over the field -- the list and every row, all of them the base surface -- is kept clear by the Kit's
// repaint hook while sgr_albumRoot is this page, and by the list's own pass below, which paints itself
// rather than through a layer the repaint hook would hear about.
//
// The color is the cover's main color, as the playlist's and the artist's are. Read off the bottom edge
// it was a scanned cover's pale border, which turned the field gray where the cover is blue (device,
// 2026-09-18); for a while Spotify's own color, read off the wash it paints behind the header, won over
// it for that reason. That color is now only what shows until the cover has been read (AlbumHeader.x
// hands it over as it conceals the wash), and before either the field is the neutral one.
//
// The page is the album's by its identifier, which is how Native/Album/Album.x has told it apart since it
// shipped: the artist page is TemplateKit's TemplateView instead. A podcast's episode page is built from
// this same template (trees/continuous/1.txt 2026-09-20: CreativeWorkTemplateView over Element_List cells
// of EpisodePage_ModernEpisodePageImpl), so it is given the field too, and everything below that holds for
// the album holds for it. What it puts on the field is its own -- a description, a comments card, Episode
// Transcript, See all episodes -- and only the paint is taken off it; AlbumHeader.x and AlbumSections.x
// look for the album's own elements and find none of them there.
#import "Core/SGCore.h"
#import "Redesigned/Pages/Pages.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Album.h"

static NSString *const kPageIdentifier = @"CreativeWorkPlatform.CreativeWorkTemplateView";

// Above for the bounce at the top of the list, below for the one at the end of it.
static const UIEdgeInsets kBleed = {600, 0, 600, 0};

static char kFieldKey;

#pragma mark - the page

// Where a cell of a list is: the page it is on, and whether it is a row of the page's own list rather than a card
// inside one of its carousels -- a card is a cell of the same class, and the row that carries the carousel decides
// for it (Artist/ArtistSections.x). Worked out once the cell is in a window and kept on it, since a cell never
// leaves its list nor the list its page; every cell of the class asks on every pass, Home's and Search's included.
@interface SGRAlbumPlace : NSObject
@property (nonatomic, weak) UIView *page;
@property (nonatomic) BOOL pageCell;
// pagesFound when no page was found: a cell measured before Spotify names its page looks again once one turns up.
@property (nonatomic) NSInteger pagesFound;
@end

@implementation SGRAlbumPlace
@end

static char kPlaceKey;
static NSInteger pagesFound;
static __weak UIView *lastPage;

static SGRAlbumPlace *placeOf(UIView *cell) {
    SGRAlbumPlace *place = objc_getAssociatedObject(cell, &kPlaceKey);
    if (place.page || (place && place.pagesFound == pagesFound)) return place;
    place = [SGRAlbumPlace new];
    BOOL nested = NO;
    for (UIView *v = cell; v; v = v.superview) {
        if (v != cell && [v isKindOfClass:UICollectionViewCell.class]) nested = YES;
        if ([v.accessibilityIdentifier isEqualToString:kPageIdentifier]) {
            place.page = v;
            place.pageCell = !nested;
            break;
        }
    }
    if (place.page && place.page != lastPage) {
        lastPage = place.page;
        pagesFound++;
    }
    place.pagesFound = pagesFound;
    if (cell.window) objc_setAssociatedObject(cell, &kPlaceKey, place, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return place;
}

UIView *SGRAlbumPageOf(UIView *view) {
    if ([view isKindOfClass:UICollectionViewCell.class]) return placeOf(view).page;
    for (UIView *v = view; v; v = v.superview) {
        if ([v.accessibilityIdentifier isEqualToString:kPageIdentifier]) return v;
    }
    return nil;
}

static BOOL isPageCell(UIView *cell) {
    SGRAlbumPlace *place = placeOf(cell);
    return place.pageCell && place.page;
}

#pragma mark - the page's field

static SGRArtworkField *fieldOn(UIView *view) {
    for (UIView *v = view; v; v = v.superview) {
        SGRArtworkField *field = objc_getAssociatedObject(v, &kFieldKey);
        if (field) return field;
    }
    return nil;
}

UIColor *SGRAlbumFieldColor(UIView *view) {
    SGRArtworkField *field = fieldOn(view);
    return field.fieldColor ?: SGRNeutralField();
}

void SGRAlbumSetArtwork(UIView *view, UIImage *image) {
    if (image) [fieldOn(view) setArtwork:image identity:nil animated:YES];
}

void SGRAlbumSetSpotifyColor(UIView *view, UIColor *color) {
    if (color) [fieldOn(view) setProvisionalColor:color];
}

// The page's one list: the collection view inside CreativeWorkTemplateListView (a sibling subtree of
// CreativeWorkHeader under CreativeWorkTemplateView in Spotify 9.2.2).
static UICollectionView *listIn(UIView *page) {
    static Class listHost;
    if (!listHost) listHost = NSClassFromString(@"_TtC32CreativeWorkPlatform_TemplateKit28CreativeWorkTemplateListView");
    if (!page || !listHost) return nil;
    __block UICollectionView *found = nil;
    SGForEachView(page, ^(UIView *v) {
        if (found || ![v isKindOfClass:listHost]) return;
        for (UIView *sub in v.subviews) {
            if ([sub isKindOfClass:UICollectionView.class]) {
                found = (UICollectionView *)sub;
                return;
            }
        }
    });
    return found;
}

static void captureAlbumLayout(UIView *page, NSString *uri) {
    if (!page || !uri.length || SGRAlbumIsShow(page)) return;
    static Class infoClass, playClass, mirrorClass, cellClass;
    if (!infoClass) infoClass = NSClassFromString(@"SGRHeaderInfo");
    if (!playClass) playClass = NSClassFromString(@"SGRPlayCapsule");
    if (!mirrorClass) mirrorClass = NSClassFromString(@"SGRMirrorButton");
    if (!cellClass) cellClass = NSClassFromString(@"_TtC12Element_List18CollectionViewCell");
    if (!infoClass || !playClass) return;
    UIView *headerInfo = SGFirstView(page, ^BOOL(UIView *v) { return [v isKindOfClass:infoClass]; });
    if (!headerInfo) return;
    UIView *play = SGFirstView(headerInfo, ^BOOL(UIView *v) { return [v isKindOfClass:playClass]; });
    if (!play) return;
    CGRect infoFrame = [headerInfo convertRect:headerInfo.bounds toView:page];
    CGRect playFrame = [play convertRect:play.bounds toView:page];
    CGRect playInHeader = [play convertRect:play.bounds toView:headerInfo];
    __block NSUInteger buttonCount = 0;
    __block BOOL hasNote = NO;
    SGForEachView(headerInfo, ^(UIView *v) {
        if (!v.hidden && v.bounds.size.width > 1 && ([v isKindOfClass:playClass] || (mirrorClass && [v isKindOfClass:mirrorClass]))) {
            buttonCount++;
        }
        if (!hasNote && [v isKindOfClass:UILabel.class] && !v.hidden && ((UILabel *)v).text.length > 0) {
            CGRect lf = [v convertRect:v.bounds toView:headerInfo];
            if (CGRectGetMinY(lf) >= CGRectGetMaxY(playInHeader) - 1) hasNote = YES;
        }
    });
    CGFloat minY = CGFLOAT_MAX, rowH = 0;
    UICollectionView *list = listIn(page);
    if (list && cellClass) {
        for (UIView *sub in list.visibleCells) {
            if (![sub isKindOfClass:cellClass] || sub.hidden) continue;
            CGRect f = [sub convertRect:sub.bounds toView:page];
            if (f.size.height < 36 || f.size.height > 120) continue;
            if (f.origin.y < minY) { minY = f.origin.y; rowH = f.size.height; }
        }
    }
    CGFloat headerBottom = round(CGRectGetMaxY(infoFrame));
    CGFloat actionRowY = round(CGRectGetMinY(playFrame));
    if (headerBottom > 120 && actionRowY > 80) {
        SGRSkeletonLayout *layout = [SGRSkeletonLayout new];
        layout.width = page.bounds.size.width;
        layout.headerBottom = headerBottom;
        layout.actionRowY = actionRowY;
        layout.rowsTop = (minY < CGFLOAT_MAX) ? round(minY) : 0;
        layout.rowHeight = round(rowH);
        layout.actionCount = buttonCount;
        layout.hasNote = hasNote;
        SGRFieldCachePageLayout(uri, layout);
    }
}

void SGRAlbumHoldPage(UIView *page, UIView *header, void (^tick)(void)) {
    (void)header;
    SGRArtworkField *field = fieldOn(page);
    if (!field) return;
    [field holdPage:page list:listIn(page)];
    if (field.holding && tick && !field.onHoldTick) field.onHoldTick = tick;
    if (field.holding && !SGRAlbumIsShow(page) && !field.onBeforeReveal) {
        field.onBeforeReveal = ^(UIView *p, NSString *u) { captureAlbumLayout(p, u); };
    }
    SGRAlbumDrawSkeleton(page);
}

// The skeleton of an album page, drawn once from the page's size and active mod settings (full-bleed vs square
// cover, track numbers, hidden repeated track artists) so it stands still from frame 0 until the 1-frame swap.
static NSString *albumSkeletonKey(UIView *view, CGSize size, BOOL isShow, NSString *uri) {
    CGFloat safeTop = SGRSkeletonSafeTop(view);
    BOOL fullBleed = SGRFullBleedCovers();
    BOOL numbers = !isShow && SGEnabled(SGRKeyAlbumTrackNumbers);
    BOOL hideArtists = !isShow && SGEnabled(SGRKeyAlbumHideTrackArtists);
    BOOL playCounts = !isShow && SGFlag(SGRKeyAlbumPlayCounts, NO);
    SGRSkeletonLayout *cached = !isShow ? SGRFieldCachedPageLayout(uri, size.width) : nil;
    return [NSString stringWithFormat:@"album %.0fx%.0f s%.0f sh%d fb%d n%d h%d pc%d hb%.0f ay%.0f rt%.0f rh%.0f ac%lu nt%d",
            size.width, size.height, safeTop, isShow, fullBleed, numbers, hideArtists, playCounts,
            cached ? cached.headerBottom : 0, cached ? cached.actionRowY : 0,
            cached ? cached.rowsTop : 0, cached ? cached.rowHeight : 0,
            (unsigned long)(cached ? cached.actionCount : 0), cached ? cached.hasNote : 0];
}

static void drawAlbumSkeletonInto(SGRSkeleton *skeleton, UIView *view, BOOL isShow, NSString *uri) {
    CGFloat safeTop = SGRSkeletonSafeTop(view);
    BOOL fullBleed = SGRFullBleedCovers();
    BOOL numbers = !isShow && SGEnabled(SGRKeyAlbumTrackNumbers);
    BOOL hideArtists = !isShow && SGEnabled(SGRKeyAlbumHideTrackArtists);
    BOOL playCounts = !isShow && SGFlag(SGRKeyAlbumPlayCounts, NO);
    BOOL twoLines = isShow || !hideArtists || playCounts;
    CGFloat rowHeight = isShow ? 64 : (twoLines ? 61 : 52);
    SGRSkeletonLayout *cached = !isShow ? SGRFieldCachedPageLayout(uri, skeleton.bounds.size.width) : nil;
    if (cached) {
        skeleton.actionRowY = cached.actionRowY;
        skeleton.actionCount = cached.actionCount;
        skeleton.hasEditorialNote = cached.hasNote;
        skeleton.rowsTopOverride = cached.rowsTop;
        if (cached.rowHeight > 0) rowHeight = cached.rowHeight;
    }
    CGFloat rowsTop = 0;
    [skeleton drawHeader:isShow ? SGRSkeletonHeaderShow : SGRSkeletonHeaderMedia
                 safeTop:safeTop
            headerHeight:cached ? cached.headerBottom : 0
               fullBleed:fullBleed
              artistLogo:NO
               showsTabs:NO
               rowsStart:&rowsTop];
    [skeleton addRowsFromY:rowsTop
                 rowHeight:rowHeight
                 thumbSize:isShow ? 48 : 0
               thumbRadius:isShow ? SGRRadiusThumb : 0
             leadingNumber:numbers
                  twoLines:twoLines];
}

static BOOL isAlbumPageURI(NSString *uri, BOOL *outIsShow) {
    for (NSString *prefix in @[@"spotify:album:", @"spotify:show:"]) {
        if (![uri hasPrefix:prefix] || uri.length <= prefix.length) continue;
        if ([[uri substringFromIndex:prefix.length] rangeOfString:@":"].location == NSNotFound) {
            if (outIsShow) *outIsShow = [prefix isEqualToString:@"spotify:show:"];
            return YES;
        }
    }
    return NO;
}

void SGRAlbumDrawSkeleton(UIView *page) {
    SGRArtworkField *field = fieldOn(page);
    if (!field.holding || page.bounds.size.width < 1 || page.bounds.size.height < 1) return;
    BOOL isShow = SGRAlbumIsShow(page);
    NSString *uri = field.pageURI;
    NSString *key = albumSkeletonKey(page, page.bounds.size, isShow, uri);
    [field drawSkeletonFor:key draw:^(SGRSkeleton *skeleton) {
        drawAlbumSkeletonInto(skeleton, page, isShow, uri);
    }];
}

static SGRArtworkField *fieldIn(UIView *page) {
    SGRArtworkField *field = objc_getAssociatedObject(page, &kFieldKey);
    if (field) return field;
    field = [[SGRArtworkField alloc] initWithFrame:page.bounds];
    field.bleed = kBleed;
    field.mainColor = YES;
    objc_setAssociatedObject(page, &kFieldKey, field, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    SGLog(@"redesign album: field on the page %.0fx%.0f", page.bounds.size.width, page.bounds.size.height);
    return field;
}

%hook _TtC28CreativeWorkPlatform_PageKit24CreativeWorkTemplateView
- (void)layoutSubviews {
    %orig;
    UIView *page = (UIView *)self;
    if (page.bounds.size.height < 200) return;
    // The page the repaint hook keeps clear is the one laying out, which is the one on screen; an album
    // pushed over this one sets itself from its own pass, and this one sets itself again coming back.
    sgr_albumRoot = page;
    SGRArtworkField *field = fieldIn(page);
    if (field.superview != page) [page insertSubview:field atIndex:0];
    else if (page.subviews.firstObject != field) [page sendSubviewToBack:field];
    if (!CGRectEqualToRect(field.frame, page.bounds)) field.frame = page.bounds;
    // Adopt a frame-0 push skeleton mounted on the hosting controller as soon as the album view appears,
    // before CreativeWorkHeader lays out, while keeping Podcast Episode pages (no push skeleton) unheld.
    if (!field.holding && SGRFieldHasPendingHostSkeleton(page)) {
        [field holdPage:page list:listIn(page)];
        if (field.holding && !SGRAlbumIsShow(page) && !field.onBeforeReveal) {
            field.onBeforeReveal = ^(UIView *p, NSString *u) { captureAlbumLayout(p, u); };
        }
    }
    SGRAlbumClearNavigationBar(page);
}
%end

// The list paints itself the base surface from its own pass. Its collection view is a private class whose
// name carries a build hash, so the list view around it -- one public name, one child -- is where it is
// cleared.
%hook _TtC32CreativeWorkPlatform_TemplateKit28CreativeWorkTemplateListView
- (void)layoutSubviews {
    %orig;
    UIView *list = (UIView *)self;
    UIView *page = SGRAlbumPageOf(list);
    if (!page) return;
    // Its container too: a podcast's tab filled in late (DeferredTabContainerView, 9.1.90) is painted before it is on the page.
    for (UIView *view in [@[list.superview ?: NSNull.null, list] arrayByAddingObjectsFromArray:list.subviews]) {
        if (![view isKindOfClass:UIView.class]) continue;
        if (view.backgroundColor && SGIsBaseSurface(view.backgroundColor.CGColor)) view.backgroundColor = UIColor.clearColor;
        if (view.superview == list && [view isKindOfClass:UICollectionView.class]) [fieldOn(page) attachHeldList:(UICollectionView *)view];
    }
}
%end

// An album card of a discovery section switched back on (More by, You might also like) paints the base surface
// behind its caption, a black box on the field. Only the card's own paint goes: its artwork, badges and
// placeholder are views of their own. Spotify paints it before the card is attached, so no color hook hears it;
// it is cleared on the pass of the cell it is in, which a card has to itself when it is reused.
static void clearCards(UIView *cell) {
    SGForEachView(cell, ^(UIView *v) {
        if (![v.accessibilityIdentifier isEqualToString:@"Components.UI.ContentCardAlbum"]) return;
        CGColorRef color = v.layer.backgroundColor;
        if (color && SGIsBaseSurface(color)) v.backgroundColor = UIColor.clearColor;
    });
}

// Episode navigation chips are not Encore_ChipsKit's ChipView. The phone
// tree shows NavChipView > its full-size rounded UIView > the label/chevron.
// Keep that native navigation control and replace only its grey backing.
static char kEpisodeNavChipGlass;
static void dressEpisodeNavChip(UIView *chip) {
    if (!chip.window || ![chip.accessibilityIdentifier hasPrefix:@"Components.UI.NavChip."]) return;
    BOOL navigation = NO, episode = NO;
    for (UIView *v = chip.superview; v; v = v.superview) {
        if ([v.accessibilityIdentifier isEqualToString:@"Components.UI.NavigationChips"]) navigation = YES;
        if (SGClassNamed(v.class, @"EpisodePage_ModernEpisodePageImpl")) episode = YES;
        if ([v.accessibilityIdentifier isEqualToString:kPageIdentifier]) break;
    }
    if (!navigation || !episode || !SGRAlbumPageOf(chip)) return;
    CGSize size = chip.bounds.size;
    if (size.width < 1 || size.height < 1) return;
    UIView *fill = nil;
    for (UIView *sub in chip.subviews) {
        if ([sub isMemberOfClass:UIView.class] && sub.layer.cornerRadius > 0 &&
            CGSizeEqualToSize(sub.bounds.size, size)) { fill = sub; break; }
    }
    if (!fill) return;
    SGRGlassChip(chip, fill, NO, &kEpisodeNavChipGlass);
    SGRHoldClear(fill);
    fill.opaque = NO;
    fill.layer.opaque = NO;
}

// Podcast episode comments: the device tree shows comments-card >
// container-stack-view, with opaque #282828 header and body bands. Dress
// that card and its separate comment affordance; leave avatars and actions native.
static char kCommentsCardGlass, kCommentsPreviewFieldGlass;

// The preview row paints three nested grey bands: the actual CommentRowView
// and the plain spacers above and below it. Clear those only inside the card;
// do not clear avatars, reaction pills, moderation labels or the full chat.
static void clearPreviewCommentRow(UIView *body) {
    if (!body.window || !SGClassIs(body.class, @"_TtCOO27PodcastInteractivity_ECMKit10CommentRow2UI14CommentRowView")) return;
    UIView *band = body.superview;
    if (![band.superview.accessibilityIdentifier isEqualToString:@"Components.UI.CommentRow"]) return;
    BOOL preview = NO;
    for (UIView *v = band.superview; v; v = v.superview) {
        if ([v.accessibilityIdentifier isEqualToString:@"comments-card"]) { preview = YES; break; }
    }
    if (!preview || !SGRAlbumPageOf(body)) return;
    for (UIView *v in band.subviews) {
        BOOL spacer = [v isMemberOfClass:UIView.class] && v.bounds.size.height > 1 &&
            v.bounds.size.height <= 16.5 && fabs(v.bounds.size.width - body.bounds.size.width) < 1;
        if ((v == body || spacer) && SGRIsSheetSurface(v.layer.backgroundColor)) {
            v.backgroundColor = UIColor.clearColor;
            v.opaque = NO;
            v.layer.opaque = NO;
        }
    }
}
static void dressCommentsStack(UIView *stack) {
    if (!stack.window || ![stack.accessibilityIdentifier isEqualToString:@"container-stack-view"] ||
        ![stack.superview.accessibilityIdentifier isEqualToString:@"comments-card"] ||
        stack.bounds.size.width < 1 || stack.bounds.size.height < 1 || !SGRAlbumPageOf(stack)) return;
    if (SGRIsSheetSurface(stack.layer.backgroundColor)) stack.backgroundColor = UIColor.clearColor;
    stack.opaque = NO;
    stack.layer.opaque = NO;
    CGFloat radius = stack.layer.cornerRadius > 0 ? stack.layer.cornerRadius : 16;
    UIView *glass = SGRGlassPaneIn(stack, &kCommentsCardGlass, radius);
    if (!glass) return;
    SGRDimSheetGlass(glass, 0.30);
    for (UIView *band in stack.subviews) {
        if (band == glass || band.bounds.size.width < stack.bounds.size.width * SGRSheetBandShare) continue;
        if (SGRIsSheetSurface(band.layer.backgroundColor)) band.backgroundColor = UIColor.clearColor;
        band.opaque = NO;
        band.layer.opaque = NO;
    }
    SGForEachView(stack, ^(UIView *view) { clearPreviewCommentRow(view); });
    UIView *field = SGRFindByIdentifier(stack, @"comment-textfield", NULL);
    if (field && field.bounds.size.width > 1 && field.bounds.size.height > 1) {
        SGRGlassFillBox(field, &kCommentsPreviewFieldGlass, YES);
        SGRHoldClear(field);
        field.opaque = NO;
        field.layer.opaque = NO;
    }
}

static void dressEpisodeComments(UIView *cell) {
    if (!SGBelowiOS26() || !SGUseLegacyGlass()) return;
    UIView *card = SGRFindByIdentifier(cell, @"comments-card", NULL);
    if (!card) return;
    UIView *stack = SGRFindByIdentifier(card, @"container-stack-view", NULL);
    if (!stack) return;
    dressCommentsStack(stack);
    SGRWatchLayout(stack, ^(UIView *view) { dressCommentsStack(view); });
}

// Every cell of the list paints the base surface too, and the repaint hook misses it: a cell is painted
// before it is inside the page, and a reused one brings its old paint with it. On the episode page the
// Episode Transcript row, the empty section under it and the rule under that sat on black bands (device,
// trees/continuous/1.txt 2026-09-20).
%hook _TtC12Element_List18CollectionViewCell
- (void)layoutSubviews {
    %orig;
    UIView *cell = (UIView *)self;
    if (isPageCell(cell)) {
        SGRClearCellPaint(cell);
        SGRLiftGrays(cell);
        dressEpisodeComments(cell);
    }
    if (SGRAlbumPageOf(cell)) clearCards(cell);
}
%end

// A header the list pins above its rows is a supplementary view, not a cell, and is cleared the same way a cell is.
// A show's "Newest • All Episodes" filter (Components.UI.SortAndFilterHeading, #000000) is the exception: it stayed
// a black band across the field, and pinned it has rows passing under it, so it takes the field's color instead of
// none. It is painted but still 0 x 0 on the only layout pass its header gets, so it is found by name, and the
// cover's color arrives after that pass, so the headers on screen are painted again when a field's changes.
static NSString *const kFilterHeading = @"Components.UI.SortAndFilterHeading";
static NSHashTable<UIView *> *sg_filterHeaders;
static char kFilterListKey, kFilterFillKey;

static void paintFilterHeader(UIView *header, BOOL animated) {
    UIView *heading = SGRFindByIdentifier(header, kFilterHeading, NULL);
    if (!heading) return;
    // Kept before the color check: a heading that already matches must still follow the field's next color.
    [sg_filterHeaders addObject:header];
    // Nothing passes under it until the list has moved, and at the page's foot the field is darker than its own color.
    UIScrollView *list = (UIScrollView *)header.superview;
    BOOL over = NO;
    if ([list isKindOfClass:UIScrollView.class]) {
        over = list.contentOffset.y > 0.5;
        __block BOOL was = over;
        // Followed once for each list, whose header can be another by then.
        SGRFollowOffset(list, &kFilterListKey, ^(UIScrollView *scroll) {
            if (was == (scroll.contentOffset.y > 0.5)) return;
            was = !was;
            for (UIView *other in sg_filterHeaders.allObjects) {
                if (other.superview == scroll) paintFilterHeader(other, NO);
            }
        });
    }
    // The color is an image view's, which the repaint hook leaves alone: on a black field it takes the heading's own away.
    UIView *fill = objc_getAssociatedObject(heading, &kFilterFillKey);
    if (!fill) {
        fill = [[UIImageView alloc] initWithFrame:heading.bounds];
        fill.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [heading insertSubview:fill atIndex:0];
        objc_setAssociatedObject(heading, &kFilterFillKey, fill, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    // Black counts as no visible color (SGIsVisibleColor), and 9.1.90 paints it before the page's hook knows the view.
    if (CGColorGetAlpha(heading.layer.backgroundColor) > 0) heading.backgroundColor = UIColor.clearColor;
    if (fill.hidden == over) fill.hidden = !over;
    UIColor *color = SGRAlbumFieldColor(header);
    if ([fill.backgroundColor isEqual:color]) return;
    // With the field, which fades to its new color over the same time.
    if (animated) [UIView animateWithDuration:SGRCrossfade animations:^{ fill.backgroundColor = color; }];
    else fill.backgroundColor = color;
}

%hook _TtC12Element_List21SupplementaryItemView
- (void)layoutSubviews {
    %orig;
    UIView *view = (UIView *)self;
    if (!isPageCell(view)) return;
    SGRClearCellPaint(view);
    paintFilterHeader(view, NO);
}
%end

void SGRAlbumClearNavigationBar(UIView *page) {
    UIResponder *responder = page;
    while (responder && !([responder isKindOfClass:UIViewController.class]
                          && [((UIViewController *)responder).parentViewController isKindOfClass:UINavigationController.class]))
        responder = responder.nextResponder;
    UIViewController *host = (UIViewController *)responder;
    if (!host) return;
    SGRClearPageNavigationAppearance(host);
}

%ctor {
    // Registered whatever the switch says: the flag rows elsewhere lock to these while it is on.
    SGRedesignForceFlags(@"album", @{
        // More stays in Spotify's own header row, blanked with the rest of the column, and the redesign pins
        // its own glass ⋯ over the page (Kit/SGRActionRow.h). In the navigation bar -- which this flag is
        // Spotify's own way of putting it, and which the redesign forced until 2026-09-20 -- it was gone as
        // soon as the page was scrolled (the playlist's tree caught the bar's trailing slot empty,
        // trees/continuous/1.txt, issue #57).
        @"ios-album-albumfeatureproperties-impl.context_menu_in_navigation_bar_enabled": @NO,
        @"ios-album-albumfeatureproperties-impl.share_in_action_row_enabled": @NO,
        // A row is a title and its artists. The video badge is neither.
        @"ios-creativeworkcommons-retrievalrow-impl.track_video_indicator_enabled": @NO,
        // On the album page Spotify's cover square is always concealed, the redesign drawing its own; on the playlist
        // page it is too unless Full bleed covers is off, and then it stays square and still, as in the Music app.
        @"ios-creativeworkcommons-cover-art-tilt-configuration-kit.album_playlist_and_podcast_pages_enabled": @NO,
    });
    if (!SGRedesignedUI()) return;
    %init;
    SGRRegisterPushSkeleton(^BOOL(UIViewController *page, NSString *uri, CGRect fallbackBounds) {
        BOOL isShow = NO;
        if (!isAlbumPageURI(uri, &isShow)) return NO;
        UIView *hostView = page.view;
        if (!hostView) return NO;
        SGRFieldMountHostSkeleton(hostView, uri, fallbackBounds,
                                  ^NSString *(UIView *host, CGSize size) { return albumSkeletonKey(host, size, isShow, uri); },
                                  ^(SGRSkeleton *skeleton, UIView *host) { drawAlbumSkeletonInto(skeleton, host, isShow, uri); });
        return YES;
    });
    sg_filterHeaders = [NSHashTable weakObjectsHashTable];
    [NSNotificationCenter.defaultCenter addObserverForName:SGRFieldColorChangedNotification object:nil queue:nil usingBlock:^(NSNotification *note) {
        // Every field posts, the player's too: only the headers on the field that changed are painted.
        for (UIView *header in sg_filterHeaders.allObjects) {
            if (fieldOn(header) == note.object) paintFilterHeader(header, header.window != nil);
        }
    }];
    if (SGBelowiOS26() && SGUseLegacyGlass()) {
        Class chip = SGRSwiftClass(@"EncoreConsumerMobile_BaseKit", @"NavChipView");
        SGRPassView(chip, ^(UIView *view) { dressEpisodeNavChip(view); });
        Class commentRow = NSClassFromString(@"_TtCOO27PodcastInteractivity_ECMKit10CommentRow2UI14CommentRowView");
        SGRPassView(commentRow, ^(UIView *view) { clearPreviewCommentRow(view); });
    }
    SGRequireClasses(@[
        @"_TtC28CreativeWorkPlatform_PageKit24CreativeWorkTemplateView",
        @"_TtC32CreativeWorkPlatform_TemplateKit28CreativeWorkTemplateListView",
        @"_TtC12Element_List18CollectionViewCell",
        @"_TtC12Element_List21SupplementaryItemView",
    ]);
}
