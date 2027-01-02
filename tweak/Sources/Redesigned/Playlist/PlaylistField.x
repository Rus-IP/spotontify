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
        if ([type isKindOfClass:NSString.class] && [(NSString *)type isEqualToString:@"your-episodes"]) {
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

// -1 = not a playlist page, 0 = media playlist (including Liked Songs and Local Files), 1 = compact coverless playlist.
static NSInteger playlistKindForURI(NSString *uri) {
    if (!uri.length) return -1;
    if ([uri isEqualToString:@"spotify:collection:your-episodes"]) return 1;
    if ([uri isEqualToString:@"spotify:collection:tracks"] || [uri containsString:@"local-files"]) return 0;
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
        return 0;
    }
    if (parts.count == 4 && [parts[0] isEqualToString:@"spotify"] && [parts[1] isEqualToString:@"user"] &&
        parts[2].length && [parts[3] isEqualToString:@"collection"]) {
        return 0;
    }
    return -1;
}

static NSString *diagSafePlaylistURI(NSString *uri) {
    if (!uri.length) return @"(nil)";
    if ([uri hasPrefix:@"spotify:local:"]) return @"spotify:local:(redacted)";
    NSArray<NSString *> *parts = [uri componentsSeparatedByString:@":"];
    if (parts.count >= 3 && [parts[0] isEqualToString:@"spotify"] && [parts[1] isEqualToString:@"user"]) {
        NSMutableArray<NSString *> *masked = [parts mutableCopy];
        masked[2] = @"<user>";
        return [masked componentsJoinedByString:@":"];
    }
    return uri;
}

static NSString *diagColorString(UIColor *color) {
    if (!color) return @"nil";
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if ([color getRed:&r green:&g blue:&b alpha:&a]) {
        return [NSString stringWithFormat:@"rgba(%.3f,%.3f,%.3f,%.2f)", r, g, b, a];
    }
    CGFloat w = 0;
    if ([color getWhite:&w alpha:&a]) {
        return [NSString stringWithFormat:@"white(%.3f,%.2f)", w, a];
    }
    return @"non-rgb";
}

static BOOL isLikedPlaylistURI(NSString *uri) {
    if (!uri.length) return NO;
    if ([uri isEqualToString:@"spotify:collection:tracks"]) return YES;
    NSArray<NSString *> *parts = [uri componentsSeparatedByString:@":"];
    return parts.count == 4 && [parts[0] isEqualToString:@"spotify"] &&
           [parts[1] isEqualToString:@"user"] && [parts[3] isEqualToString:@"collection"];
}

static BOOL isPlainPlaylistURI(NSString *uri) {
    if (!uri.length) return NO;
    NSArray<NSString *> *parts = [uri componentsSeparatedByString:@":"];
    if (parts.count == 3 && [parts[0] isEqualToString:@"spotify"] && [parts[1] isEqualToString:@"playlist"] && parts[2].length) {
        return YES;
    }
    if (parts.count == 5 && [parts[0] isEqualToString:@"spotify"] && [parts[1] isEqualToString:@"user"] &&
        parts[2].length && [parts[3] isEqualToString:@"playlist"] && parts[4].length) {
        return YES;
    }
    return NO;
}

static UIColor *seedColorForPlaylistURI(NSString *uri, NSString *navigatedURI) {
    if (!uri.length && !navigatedURI.length) return nil;
    if (uri.length && playlistKindForURI(uri) != 0) return nil;
    BOOL canFallback = (navigatedURI.length > 0) && (!uri.length || isPlainPlaylistURI(uri));
    BOOL isLiked = isLikedPlaylistURI(uri) || (canFallback && isLikedPlaylistURI(navigatedURI));
    BOOL isLocal = !isLiked && ([uri containsString:@"local-files"] || (canFallback && [navigatedURI containsString:@"local-files"]));
    UIImage *cover = (isLiked || isLocal) ? (isLiked ? SGRLikedSongsCover() : SGRLocalFilesCover()) : nil;
    UIColor *color = cover ? SGRPageColorForImage(cover) : nil;
    SGLog(@"[DIAG:liked-veil] seed uri=%@ nav=%@ isLiked=%d isLocal=%d cover=%d(%.0fx%.0f) color=%@",
          diagSafePlaylistURI(uri), diagSafePlaylistURI(navigatedURI), isLiked, isLocal, cover != nil,
          cover ? cover.size.width : 0, cover ? cover.size.height : 0, diagColorString(color));
    return color;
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
    playlistCompactState((UIViewController *)self, page, &explicitArtless);
    if (explicitArtless) [field showPage];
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
    NSString *list = SGFindClass(@"_TtC35ListUXPlatform_FreeTierPlaylistImpl25FTPPlaylistCollectionView")
        ? @"_TtC35ListUXPlatform_FreeTierPlaylistImpl25FTPPlaylistCollectionView"
        : @"_TtC35ListUXPlatform_FreeTierPlaylistImpl32FTPTouchCancellingCollectionView";
    %init(SGRPlaylistList = NSClassFromString(list));
    SGRRegisterPushSkeleton(^BOOL(UIViewController *page, NSString *uri, NSString *navigatedURI, CGRect fallbackBounds) {
        NSInteger kind = playlistKindForURI(uri);
        if (kind < 0) return NO;
        UIView *hostView = page.view;
        if (!hostView) return NO;
        UIColor *fallbackColor = (kind == 0) ? seedColorForPlaylistURI(uri, navigatedURI) : nil;
        SGRFieldMountHostVeil(hostView, uri, fallbackBounds, fallbackColor);
        return YES;
    });
    SGRequireClasses(@[
        @"_TtC35ListUXPlatform_FreeTierPlaylistImpl17FTPViewController",
        list,
        @"_TtC27CollectionArtist_ArtistImpl30CollectionArtistViewController",
        @"SPTTableView",
    ]);
}
