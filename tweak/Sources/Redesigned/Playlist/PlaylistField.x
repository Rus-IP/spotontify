// Playlist redesign: the artwork field behind the whole page, and what the switch forces.
//
// Tree (trees/clean/playlist/02.txt:23 and :1096): FTPViewController's view holds the list
// (ListUXPlatform_FreeTierPlaylistImpl.FTPTouchCancellingCollectionView, id=SPTFreeTierPlaylistTableView,
// the size of the window) and, after it and so over it, the header (id=PL.Header). Neither scrolls the
// other: the list keeps its frame and the header's y runs from -134 at rest to -529 scrolled, so a field
// put behind both stays still while the cover at the top of the header slides up over it -- which is what
// the Music app does with the page color.
//
// So the field is the page's bottom-most view, the size of the view and bleeding past it, with no backdrop
// of its own: the sharp cover at the top of the header is the picture, and PlaylistHeader.x fades it into
// exactly this field's color. Liked Songs has no cover of Spotify's and is given one (PlaylistLiked.x). What Spotify paints over the field -- the page, the list and every row, all
// of them the base surface -- is kept clear by the Kit's repaint hook while sgr_playlistRoot is this page.
//
// The color is the main color of the cover the header shows (PlaylistHeader.x hands it over), not its
// bottom edge, and until that has loaded the field is the neutral one, as it is for a playlist with no
// cover at all.
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Playlist.h"
#import <objc/message.h>

NSString *const SGRPlaylistListIdentifier = @"SPTFreeTierPlaylistTableView";

// Above for the bounce at the top of the list, below for the one at the end of it.
static const UIEdgeInsets kBleed = {600, 0, 600, 0};

static char kFieldKey;

#pragma mark - the page's field

SGRArtworkField *SGRPlaylistFieldOn(UIView *view) {
    for (UIView *v = view; v; v = v.superview) {
        SGRArtworkField *field = objc_getAssociatedObject(v, &kFieldKey);
        if (field) return field;
    }
    return nil;
}

UIColor *SGRPlaylistFieldColor(UIView *view) {
    SGRArtworkField *field = SGRPlaylistFieldOn(view);
    return field.fieldColor ?: SGRNeutralField();
}

void SGRPlaylistSetArtwork(UIView *view, UIImage *image) {
    if (image) [SGRPlaylistFieldOn(view) setArtwork:image identity:nil animated:YES];
}

void SGRPlaylistShowPage(UIView *view) {
    [SGRPlaylistFieldOn(view) showPage];
}

static SGRArtworkField *fieldIn(UIView *page) {
    SGRArtworkField *field = objc_getAssociatedObject(page, &kFieldKey);
    if (field) return field;
    field = [[SGRArtworkField alloc] initWithFrame:page.bounds];
    field.bleed = kBleed;
    field.mainColor = YES;
    objc_setAssociatedObject(page, &kFieldKey, field, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    SGLog(@"redesign playlist: field on the page %.0fx%.0f", page.bounds.size.width, page.bounds.size.height);
    return field;
}

// The field goes under the page as its bottom-most view and the repaint hook keeps what Spotify paints over it
// clear. The same for the playlist page and for the page of the songs the user liked by one artist, which is
// Liked Songs' header kit and is given the artist's photo.
static SGRArtworkField *putFieldUnder(UIView *page) {
    sgr_playlistRoot = page;
    SGRArtworkField *field = fieldIn(page);
    if (field.superview != page) [page insertSubview:field atIndex:0];
    else if (page.subviews.firstObject != field) [page sendSubviewToBack:field];
    if (!CGRectEqualToRect(field.frame, page.bounds)) field.frame = page.bounds;
    return field;
}

static UIScrollView *playlistListIn(UIView *page) {
    for (UIView *sub in page.subviews) {
        if ([sub isKindOfClass:UIScrollView.class] && [sub.accessibilityIdentifier isEqualToString:SGRPlaylistListIdentifier]) {
            return (UIScrollView *)sub;
        }
    }
    return nil;
}

static UIScrollView *collectionArtistTableIn(UIView *page) {
    for (UIView *sub in page.subviews) {
        if ([sub isKindOfClass:UITableView.class] && [sub.accessibilityIdentifier isEqualToString:@"CollectionArtistView.tableView"]) {
            return (UIScrollView *)sub;
        }
    }
    return nil;
}

// Compact coverless playlists (Liked Songs, Your Episodes) read from SPTFreeTierPlaylistEncoreHeaderViewController's
// defaultHeaderViewModel. Regular user playlists often have formatListType == nil or @"", so once the view model is
// reached any non-compact value returns 0 (Media) without falling through to layout heuristics.
// Returns: 1 = explicitly compact/artless, 0 = regular Media playlist, -1 = view model not attached yet.
static NSInteger compactStateFromModel(UIViewController *vc) {
    SEL controllerSel = NSSelectorFromString(@"headerController");
    SEL modelSel = NSSelectorFromString(@"defaultHeaderViewModel");
    SEL typeSel = NSSelectorFromString(@"formatListType");
    for (UIViewController *child in vc.childViewControllers) {
        if (![child respondsToSelector:controllerSel]) continue;
        id controller = ((id (*)(id, SEL))objc_msgSend)(child, controllerSel);
        if (![controller respondsToSelector:modelSel]) continue;
        id model = ((id (*)(id, SEL))objc_msgSend)(controller, modelSel);
        if (!model) continue;
        if (![model respondsToSelector:typeSel]) return 0;
        id type = ((id (*)(id, SEL))objc_msgSend)(model, typeSel);
        if ([type isKindOfClass:NSString.class] &&
            ([(NSString *)type isEqualToString:@"liked-songs"] || [(NSString *)type isEqualToString:@"your-episodes"])) {
            return 1;
        }
        return 0;
    }
    return -1;
}

// Returns: 1 = compact (model or short artless PL.Header), 0 = media (model or tall/artwork PL.Header),
// -1 = undecided (view model not attached yet and PL.Header not laid out yet).
static NSInteger playlistCompactState(UIViewController *vc, UIView *page, BOOL *outExplicitArtless) {
    NSInteger state = compactStateFromModel(vc);
    if (outExplicitArtless) *outExplicitArtless = (state == 1);
    if (state >= 0) return state;
    for (UIView *sub in page.subviews) {
        if (![sub.accessibilityIdentifier isEqualToString:@"PL.Header"]) continue;
        if (sub.bounds.size.height <= 1) return -1;
        if (sub.bounds.size.height < 320 && !SGRFindByIdentifier(sub, @"Components.Header.UI.ArtworkImage", NULL)) {
            return 1;
        }
        return 0;
    }
    return -1;
}

static void capturePlaylistLayout(UIView *page, NSString *uri) {
    if (!page || !uri.length) return;
    static Class infoClass, playClass, mirrorClass;
    if (!infoClass) infoClass = NSClassFromString(@"SGRHeaderInfo");
    if (!playClass) playClass = NSClassFromString(@"SGRPlayCapsule");
    if (!mirrorClass) mirrorClass = NSClassFromString(@"SGRMirrorButton");
    if (!infoClass || !playClass) return;
    UIView *header = SGRFindByIdentifier(page, @"PL.Header", NULL) ?: page;
    UIView *headerInfo = SGFirstView(header, ^BOOL(UIView *v) { return [v isKindOfClass:infoClass]; });
    if (!headerInfo) return;
    UIView *play = SGFirstView(headerInfo, ^BOOL(UIView *v) { return [v isKindOfClass:playClass]; });
    if (!play) return;
    CGRect infoFrame = [headerInfo convertRect:headerInfo.bounds toView:page];
    CGRect playFrame = [play convertRect:play.bounds toView:page];
    __block NSUInteger buttonCount = 0;
    SGForEachView(headerInfo, ^(UIView *v) {
        if (!v.hidden && v.bounds.size.width > 1 && ([v isKindOfClass:playClass] || (mirrorClass && [v isKindOfClass:mirrorClass]))) {
            buttonCount++;
        }
    });
    BOOL hasCuration = (SGRFindByIdentifier(page, @"PlaylistCuration.AddButton", NULL) != nil)
        || (SGFirstView(page, ^BOOL(UIView *v) {
                return [v.accessibilityIdentifier isEqualToString:SGRPlaylistCurationIdentifier]
                    || SGClassNamed(v.class, @"ActionsBarChipCollectionView")
                    || SGClassNamed(v.class, @"DefaultToolbarElementUI");
            }) != nil);
    CGFloat minY = CGFLOAT_MAX, rowH = 0;
    UIScrollView *list = playlistListIn(page);
    if ([list isKindOfClass:UICollectionView.class]) {
        for (UIView *sub in ((UICollectionView *)list).visibleCells) {
            if (![sub.accessibilityIdentifier isEqualToString:@"Playlist.ItemCell"] || sub.hidden) continue;
            CGRect f = [sub convertRect:sub.bounds toView:page];
            if (f.size.height < 36 || f.size.height > 100) continue;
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
        layout.hasCuration = hasCuration;
        SGRFieldCachePageLayout(uri, layout);
    }
}

static NSString *playlistSkeletonKey(UIView *view, CGSize size, BOOL compact, NSString *uri) {
    CGFloat safeTop = SGRSkeletonSafeTop(view);
    BOOL fullBleed = SGRFullBleedCovers();
    SGRSkeletonLayout *cached = !compact ? SGRFieldCachedPageLayout(uri, size.width) : nil;
    BOOL curationVisible = !compact && cached && cached.hasCuration;
    return [NSString stringWithFormat:@"playlist %.0fx%.0f s%.0f c%d fb%d cur%d hb%.0f ay%.0f rt%.0f rh%.0f ac%lu",
            size.width, size.height, safeTop, compact, fullBleed, curationVisible,
            cached ? cached.headerBottom : 0, cached ? cached.actionRowY : 0,
            cached ? cached.rowsTop : 0, cached ? cached.rowHeight : 0,
            (unsigned long)(cached ? cached.actionCount : 0)];
}

static void drawPlaylistSkeletonInto(SGRSkeleton *skeleton, UIView *view, BOOL compact, NSString *uri) {
    CGFloat safeTop = SGRSkeletonSafeTop(view);
    BOOL fullBleed = SGRFullBleedCovers();
    CGFloat width = skeleton.bounds.size.width;
    SGRSkeletonLayout *cached = !compact ? SGRFieldCachedPageLayout(uri, width) : nil;
    CGFloat headerH = compact ? 0 : (cached ? cached.headerBottom : round(safeTop + width * 0.90 + 62));
    CGFloat rowHeight = 56;
    if (!compact && cached) {
        skeleton.actionRowY = cached.actionRowY;
        skeleton.actionCount = cached.actionCount;
        skeleton.hasCurationChips = cached.hasCuration;
        skeleton.rowsTopOverride = cached.rowsTop;
        if (cached.rowHeight > 0) rowHeight = cached.rowHeight;
    }
    CGFloat rowsTop = 0;
    [skeleton drawHeader:compact ? SGRSkeletonHeaderCompact : SGRSkeletonHeaderMedia
                 safeTop:safeTop
            headerHeight:headerH
               fullBleed:fullBleed
              artistLogo:NO
               showsTabs:NO
               rowsStart:&rowsTop];
    [skeleton addRowsFromY:rowsTop
                 rowHeight:rowHeight
                 thumbSize:48
               thumbRadius:SGRRadiusThumb
             leadingNumber:NO
                  twoLines:YES];
}

// -1 = not a playlist page, 0 = media playlist, 1 = compact coverless playlist.
static NSInteger playlistKindForURI(NSString *uri) {
    if (!uri.length) return -1;
    if ([uri isEqualToString:@"spotify:collection:tracks"] ||
        [uri isEqualToString:@"spotify:collection:your-episodes"]) {
        return 1;
    }
    NSArray<NSString *> *parts = [uri componentsSeparatedByString:@":"];
    if (parts.count == 3 && [parts[0] isEqualToString:@"spotify"] && [parts[1] isEqualToString:@"playlist"] && parts[2].length) {
        return 0;
    }
    if (parts.count == 5 && [parts[0] isEqualToString:@"spotify"] && [parts[1] isEqualToString:@"user"] &&
        parts[2].length && [parts[3] isEqualToString:@"playlist"] && parts[4].length) {
        return 0;
    }
    if (parts.count == 4 && [parts[0] isEqualToString:@"spotify"] && [parts[1] isEqualToString:@"collection"] &&
        [parts[2] isEqualToString:@"artist"] && parts[3].length) {
        return 1;
    }
    if (parts.count == 4 && [parts[0] isEqualToString:@"spotify"] && [parts[1] isEqualToString:@"user"] &&
        parts[2].length && [parts[3] isEqualToString:@"collection"]) {
        return 1;
    }
    return -1;
}

static void drawPlaylistSkeleton(SGRArtworkField *field, UIView *page, BOOL compact) {
    if (!field.holding || page.bounds.size.width < 1 || page.bounds.size.height < 1) return;
    NSString *uri = field.pageURI;
    NSString *key = playlistSkeletonKey(page, page.bounds.size, compact, uri);
    [field drawSkeletonFor:key draw:^(SGRSkeleton *skeleton) {
        drawPlaylistSkeletonInto(skeleton, page, compact, uri);
    }];
}

%hook _TtC35ListUXPlatform_FreeTierPlaylistImpl17FTPViewController
- (void)viewDidLayoutSubviews {
    %orig;
    UIView *page = ((UIViewController *)self).viewIfLoaded;
    if (!page || page.bounds.size.height < 200) return;
    UIScrollView *list = playlistListIn(page);
    SGRArtworkField *field = putFieldUnder(page);
    [field holdPage:page list:list];
    BOOL explicitArtless = NO;
    NSInteger compactState = playlistCompactState((UIViewController *)self, page, &explicitArtless);
    if (explicitArtless) [field showPage];
    if (field.holding && compactState == 0 && !field.onBeforeReveal) {
        field.onBeforeReveal = ^(UIView *p, NSString *u) { capturePlaylistLayout(p, u); };
    }
    if (compactState >= 0 || !SGRFieldHasSkeleton(field)) {
        drawPlaylistSkeleton(field, page, compactState == 1);
    }
}

// The page the repaint hook keeps clear is the one on screen; another playlist pushed over this one sets
// itself from its own pass, and this one sets itself again when it comes back.
- (void)viewWillAppear:(BOOL)animated {
    %orig;
    UIView *page = ((UIViewController *)self).viewIfLoaded;
    if (page) sgr_playlistRoot = page;
}
- (void)viewDidAppear:(BOOL)animated {
    %orig;
    if (SGBelowiOS26()) SGRPlaylistFindDidReturn(((UIViewController *)self).viewIfLoaded);
}
%end

// The songs liked by one artist (CollectionArtistView: the list, then the 207pt header over it, as here).
// Compact coverless header, held until its SPTTableView populates and settles.
%hook _TtC27CollectionArtist_ArtistImpl30CollectionArtistViewController
- (void)viewDidLayoutSubviews {
    %orig;
    UIView *page = ((UIViewController *)self).viewIfLoaded;
    if (!page || page.bounds.size.height < 200) return;
    UIScrollView *table = collectionArtistTableIn(page);
    SGRArtworkField *field = putFieldUnder(page);
    [field holdPage:page list:table];
    [field showPage];
    drawPlaylistSkeleton(field, page, YES);
}

- (void)viewWillAppear:(BOOL)animated {
    %orig;
    UIView *page = ((UIViewController *)self).viewIfLoaded;
    if (page) sgr_playlistRoot = page;
}
%end

// The list paints itself the base surface from its own pass rather than through a layer that the repaint
// hook would hear about, so it is cleared where it is laid out. So is the recommendations heading at the
// bottom of some playlists (This Is ...): Spotify mounts it as a plain UICollectionViewCell straight into the
// list, outside visibleCells, where nothing else clears it and it sat on a black strip. Only the plain class:
// the track cells are subclasses, which PlaylistRows.x already clears.
// The class is FTPTouchCancellingCollectionView up to 9.2.2 and FTPPlaylistCollectionView in 9.2.4 (the %ctor).
%hook SGRPlaylistList
- (void)layoutSubviews {
    // On its side 9.1.x adds the notch to margins that already hold the songs in a column (seen on 9.1.90, 2026-12-22).
    if (SGRAppTurns()) ((UIView *)self).insetsLayoutMarginsFromSafeArea = NO;
    %orig;
    UIScrollView *list = (UIScrollView *)self;
    if (list.backgroundColor && SGIsBaseSurface(list.backgroundColor.CGColor)) list.backgroundColor = UIColor.clearColor;
    SGRPlaylistLikedScrolled(list);
    SGRPlaylistSquareScrolled(list);
    for (UIView *sub in list.subviews) {
        if (![sub isMemberOfClass:UICollectionViewCell.class]) continue;
        SGRClearCellPaint(sub);
        // A new one gets its label after this pass, and a playlist too short to need a scroll has no next one.
        static char kSeenKey;
        if (objc_getAssociatedObject(sub, &kSeenKey)) continue;
        objc_setAssociatedObject(sub, &kSeenKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        dispatch_async(dispatch_get_main_queue(), ^{ SGRClearCellPaint(sub); });
    }
    [SGRPlaylistFieldOn(list) attachHeldList:list];
}
%end

// That page's list is an SPTTableView painted the base surface from its own pass, like the one above. Every
// list of the app is one, so it is told by its identifier first.
%hook SPTTableView
- (void)layoutSubviews {
    %orig;
    UIView *list = (UIView *)self;
    if (![list.accessibilityIdentifier isEqualToString:@"CollectionArtistView.tableView"]) return;
    SGRPlaylistCoverScrolled((UIScrollView *)self, 0);
    SGRPlaylistArtistListed((UITableView *)self);
    if (list.backgroundColor && SGIsBaseSurface(list.backgroundColor.CGColor)) list.backgroundColor = UIColor.clearColor;
    if ([list isKindOfClass:UIScrollView.class]) [SGRPlaylistFieldOn(list) attachHeldList:(UIScrollView *)list];
}
%end

%ctor {
    // Registered whatever the switch says: the flag rows elsewhere lock to these while it is on.
    SGRedesignForceFlags(@"playlist", @{
        // The page the trees were recorded with (trees/clean/playlist/02.txt).
        @"ios-feature-freetierplaylist.use_collection_view": @YES,
        // More stays in Spotify's own header row, concealed with the rest of the block, and the redesign
        // pins its own glass ⋯ over the page (Kit/SGRActionRow.h). Moving it into the navigation bar --
        // which this flag is Spotify's own way of doing, and which the redesign forced until 2026-09-20 --
        // put it somewhere Spotify empties on the way down the page: scrolled, the bar's trailing slot held
        // an empty 48x44 view and there was no ⋯ anywhere (trees/continuous/1.txt, issue #57).
        @"ios-feature-freetierplaylist.context_menu_in_navigation_bar_enabled": @NO,
        // A row is a cover, a title and an artist. The video badge is none of them.
        @"ios-feature-freetierplaylist.hide_video_badge_for_tracks": @YES,
        // The curation row keeps Sort and Mix and gives the rest up to ⋯ (PlaylistRows.x). It scrolls away
        // with the tracks rather than pinning itself over them, as the Music app's sort does.
        @"ios-feature-freetierplaylist.pin_curation_actions": @NO,
    });
    if (!SGRedesignedUI()) return;
    NSString *list = NSClassFromString(@"_TtC35ListUXPlatform_FreeTierPlaylistImpl25FTPPlaylistCollectionView")
        ? @"_TtC35ListUXPlatform_FreeTierPlaylistImpl25FTPPlaylistCollectionView"
        : @"_TtC35ListUXPlatform_FreeTierPlaylistImpl32FTPTouchCancellingCollectionView";
    %init(SGRPlaylistList = NSClassFromString(list));
    SGRRegisterPushSkeleton(^BOOL(UIViewController *page, NSString *uri, CGRect fallbackBounds) {
        NSInteger kind = playlistKindForURI(uri);
        if (kind < 0) return NO;
        UIView *hostView = page.view;
        if (!hostView) return NO;
        BOOL compact = (kind == 1);
        SGRFieldMountHostSkeleton(hostView, uri, fallbackBounds,
                                  ^NSString *(UIView *host, CGSize size) { return playlistSkeletonKey(host, size, compact, uri); },
                                  ^(SGRSkeleton *skeleton, UIView *host) { drawPlaylistSkeletonInto(skeleton, host, compact, uri); });
        return YES;
    });
    SGRequireClasses(@[
        @"_TtC35ListUXPlatform_FreeTierPlaylistImpl17FTPViewController",
        list,
        @"_TtC27CollectionArtist_ArtistImpl30CollectionArtistViewController",
        @"SPTTableView",
    ]);
}
