// Friends on Home (issue #12): the avatar in the title row's capsule opens a popover of friends' listening activity
// instead of the side drawer, so it is one tap away rather than in the drawer's carousel.
//
// The badge: the faces of friends listening now overlap at the avatar's bottom right, two at most, then a green +N
// (Spotify keeps a stack of such faces too, ListeningActivity_ElementsKit.ActiveUsersStackView). The pulse Spotify
// draws round the avatar spreads past the capsule's glass and is lost on it, so the faces stand in for it.
//
// The popover is the drawer's carousel on glass under the capsule (side drawer, 9.1.90, 2026-12-04): you first
// ("Activity", On or Off, with Spotify's sharing settings behind a tap), then each friend, the ring and green bars for
// one listening now, the track and how long ago otherwise, the cover at the face's corner, then Invite friends; it
// scrolls sideways. With others' activity hidden in Spotify's settings, a line says so in their place. A friend's tap
// opens Spotify's own activity sheet over the popover (spotify:listening-activity:details:), where one plays along,
// reacts and so on; the popover stays under it and goes only on a tap outside it. Its last row opens the side drawer,
// which the avatar opened before.
//
// The friends come from the live feed Shared/FriendsActivity reads (SGFriendsActivityFetch): fetched as Home shows,
// again a minute later at most while it stays, and whenever the popover opens. On only with Friends Activity on
// (SGKeyListeningActivity) and the Home look; read at launch.
#import "Core/SGCore.h"
#import "Core/SGFolderLimit.h"
#import "Core/SGGlass.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Shared/FriendsActivity/FriendsActivityAPI.h"
#import "Shared/FriendsActivity/FriendsActivityGating.h"
#import "Shared/Navigation/Links.h"
#import "Shared/Player/SGAccount.h"
#import "Shared/Player/SGLastTrack.h"
#import <CommonCrypto/CommonDigest.h>
#import <UIKit/UIGestureRecognizerSubclass.h>
#import <objc/message.h>
#import <substrate.h>
#import "Home.h"

static BOOL sg_friendsOn;
static NSArray<SGFriendActivityItem *> *sg_friends;
static NSInteger sg_friendsStatus = -1;  // -1 not fetched yet, else the feed's HTTP status (0 when it never answered)
static CFTimeInterval sg_friendsFetched;
static BOOL sg_friendsFetching;
static const CFTimeInterval kFriendsRefresh = 60;
static NSString *const SGRHomeFriendsChanged = @"SGRHomeFriendsChanged";

#pragma mark - Spotify's own settings

// Spotify's sharing settings: whether you share your activity and whether you see others'. Spotify asks its settings
// object both as it builds the drawer and Home's header; the object is kept as it does (captureSettings) and asked again.
// Held strongly with the last answers: weak, it was gone by the time the popover asked, and You showed neither On nor
// Off (mark 22, 4 Dec 2026).
static id sg_settings;
static NSInteger sg_sharing = -1, sg_viewOthers = -1;
static BOOL (*orig_isEnabled)(id, SEL);
static BOOL (*orig_isViewOthers)(id, SEL);
// The last answers are kept for the next launch: Spotify asks only once its drawer or Home's header needs them, and a
// popover opened before that showed You with neither ring nor On (mark 26, 4 Dec 2026). In a file of the install's,
// "sharing viewOthers", not a setting: they are the account's state, so backups and screen dumps leave them out.
static NSString *answersPath(void) {
    NSString *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
    return [caches stringByAppendingPathComponent:@"Vitrine/friends-sharing.txt"];
}
static NSInteger storedAnswer(BOOL sharing) {
    static NSArray<NSString *> *parts;
    if (!parts) parts = [[NSString stringWithContentsOfFile:answersPath() encoding:NSUTF8StringEncoding error:nil] componentsSeparatedByString:@" "] ?: @[];
    NSUInteger i = sharing ? 0 : 1;
    if (parts.count < 2 || ![@[@"0", @"1"] containsObject:parts[i]]) return -1;
    return parts[i].integerValue;
}
// Main thread only: Spotify can ask its settings from any thread, so the getters hand their answers here.
static void keepAnswers(id settings, NSInteger sharing, NSInteger viewOthers) {
    if (settings) sg_settings = settings;
    BOOL changed = NO;
    if (sharing >= 0 && sg_sharing != sharing) { sg_sharing = sharing; changed = YES; }
    if (viewOthers >= 0 && sg_viewOthers != viewOthers) { sg_viewOthers = viewOthers; changed = YES; }
    if (!changed || sg_sharing < 0) return;
    NSString *line = [NSString stringWithFormat:@"%ld %ld", (long)sg_sharing, (long)(sg_viewOthers < 0 ? storedAnswer(NO) : sg_viewOthers)];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [NSFileManager.defaultManager createDirectoryAtPath:answersPath().stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        [line writeToFile:answersPath() atomically:YES encoding:NSUTF8StringEncoding error:nil];
    });
}
static void handAnswers(id settings, NSInteger sharing, NSInteger viewOthers) {
    if (NSThread.isMainThread) keepAnswers(settings, sharing, viewOthers);
    else dispatch_async(dispatch_get_main_queue(), ^{ keepAnswers(settings, sharing, viewOthers); });
}
static BOOL capturedIsEnabled(id self, SEL _cmd) {
    BOOL on = orig_isEnabled(self, _cmd);
    handAnswers(self, on, -1);
    return on;
}
static BOOL capturedIsViewOthers(id self, SEL _cmd) {
    BOOL on = orig_isViewOthers(self, _cmd);
    handAnswers(self, -1, on);
    return on;
}

// 1 on, 0 off, -1 unknown (the settings object not seen yet, or its getter missing in this version).
static NSInteger settingState(SEL getter) {
    id settings = sg_settings;
    if (settings && [settings respondsToSelector:getter]) return ((BOOL (*)(id, SEL))objc_msgSend)(settings, getter) ? 1 : 0;
    BOOL sharing = getter == @selector(isListeningActivityEnabled);
    // 9.2.2's settings object has no such getters (mark 37): the switches are product-state keys, read as Spotify
    // answers them (mark 57).
    NSInteger raw = SGListeningActivityRawSwitch(sharing ? @"share-listening-activity" : @"view-listening-activity");
    if (raw >= 0) return raw;
    NSInteger last = sharing ? sg_sharing : sg_viewOthers;
    if (last < 0) last = storedAnswer(sharing);
    static BOOL logged;
    if (last < 0 && !logged) {
        logged = YES;
        SGLog(@"[diag:friends] %@ unknown: Spotify's settings not seen this launch or before; product state: %@",
              NSStringFromSelector(getter), SGListeningActivityProductStateDump() ?: @"not set yet");
    }
    return last;
}

// Through Spotify's link dispatcher, as its own links open. Whether it has somewhere to send each kind of URI is
// logged the first time, since the activity sheet's, the settings' and the invite's are read off the binary
// (SpotifyURI.ListeningActivityComponents, 9.1.90) and not seen opened.
static void openURI(NSString *uri) {
    NSURL *url = [NSURL URLWithString:uri];
    if (!url) return;
    static NSMutableSet<NSString *> *logged;
    if (!logged) logged = [NSMutableSet set];
    NSString *kind = [uri componentsSeparatedByString:@":"].count > 2
        ? [[[uri componentsSeparatedByString:@":"] subarrayWithRange:NSMakeRange(0, 3)] componentsJoinedByString:@":"] : uri;
    if (![logged containsObject:kind]) {
        [logged addObject:kind];
        NSString *via = nil;
        SGLinkRoute route = SGSpotifyURIRoute(url, &via);
        SGLog(@"redesign home: friends, %@ route %ld via %@", kind, (long)route, via);
    }
    if (!SGOpenSpotifyURI(url)) SGLog(@"redesign home: friends, Spotify's links not ready for %@", kind);
}

// "Track • 13h" as the drawer has it: the track cut short with its own ellipsis, so how long ago always shows.
static NSString *trackAndAgo(NSString *track, NSString *ago, UIFont *font, CGFloat width) {
    NSString *tail = [@" • " stringByAppendingString:ago];
    NSDictionary *attributes = @{NSFontAttributeName: font ?: [UIFont systemFontOfSize:12]};
    NSString *whole = [track stringByAppendingString:tail];
    if ([whole sizeWithAttributes:attributes].width <= width) return whole;
    NSString *cut = track;
    while (cut.length > 1) {
        NSRange last = [cut rangeOfComposedCharacterSequenceAtIndex:cut.length - 1];
        cut = [[cut substringToIndex:last.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        NSString *tried = [NSString stringWithFormat:@"%@…%@", cut, tail];
        if ([tried sizeWithAttributes:attributes].width <= width) return tried;
    }
    return ago;
}

#pragma mark - pictures

static const NSUInteger kPrefetchFriends = 8;
static const unsigned long long kFriendsDiskBytes = 20 * 1000 * 1000;
static char kPictureURLKey, kOwnTrackKey;

static NSCache<NSString *, UIImage *> *pictureCache(void) {
    static NSCache *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSCache new];
        cache.countLimit = 120;
    });
    return cache;
}

static NSString *pictureCacheDir(void) {
    static NSString *dir;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
        dir = [caches stringByAppendingPathComponent:@"Vitrine/friends-img"];
    });
    return dir;
}

static NSString *pictureDiskPath(NSString *url) {
    if (!url.length) return nil;
    NSData *utf8 = [url dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(utf8.bytes, (CC_LONG)utf8.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    return [pictureCacheDir() stringByAppendingPathComponent:hex];
}

// Accessed on main thread only.
static NSMutableDictionary<NSString *, NSHashTable<UIImageView *> *> *inFlightWaiters(void) {
    static NSMutableDictionary *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ map = [NSMutableDictionary dictionary]; });
    return map;
}

static void finishPicture(NSString *url, UIImage *decoded) {
    if (decoded) [pictureCache() setObject:decoded forKey:url];
    NSHashTable<UIImageView *> *waiters = inFlightWaiters()[url];
    [inFlightWaiters() removeObjectForKey:url];
    if (!decoded || !waiters) return;
    for (UIImageView *strong in waiters.allObjects) {
        if ([objc_getAssociatedObject(strong, &kPictureURLKey) isEqualToString:url]) strong.image = decoded;
    }
}

static void fetchPictureURL(NSString *url, UIImageView *view) {
    if (!url.length) return;
    UIImage *cached = [pictureCache() objectForKey:url];
    if (cached) {
        if (view) view.image = cached;
        return;
    }
    NSMutableDictionary<NSString *, NSHashTable<UIImageView *> *> *inFlight = inFlightWaiters();
    NSHashTable<UIImageView *> *existing = inFlight[url];
    if (existing) {
        if (view) [existing addObject:view];
        return;
    }
    NSHashTable<UIImageView *> *waiters = [NSHashTable weakObjectsHashTable];
    if (view) [waiters addObject:view];
    inFlight[url] = waiters;

    NSString *path = pictureDiskPath(url);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        if (path) {
            UIImage *diskImage = [UIImage imageWithContentsOfFile:path];
            if (diskImage) {
                UIImage *decoded = [diskImage imageByPreparingForDisplay] ?: diskImage;
                SGFileUsed([NSURL fileURLWithPath:path]);
                dispatch_async(dispatch_get_main_queue(), ^{ finishPicture(url, decoded); });
                return;
            }
        }
        NSURL *target = [NSURL URLWithString:url];
        if (!target) {
            dispatch_async(dispatch_get_main_queue(), ^{ finishPicture(url, nil); });
            return;
        }
        [[NSURLSession.sharedSession dataTaskWithURL:target completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            (void)response;
            if (!data.length) {
                if (error) SGLog(@"redesign home: friends image failed (%@)", SGErrorCode(error));
                dispatch_async(dispatch_get_main_queue(), ^{ finishPicture(url, nil); });
                return;
            }
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                UIImage *raw = [UIImage imageWithData:data];
                UIImage *decoded = raw ? ([raw imageByPreparingForDisplay] ?: raw) : nil;
                if (decoded && path) {
                    NSString *dir = path.stringByDeletingLastPathComponent;
                    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
                    [data writeToFile:path atomically:YES];
                    SGFolderTrim([NSURL fileURLWithPath:dir], kFriendsDiskBytes, nil);
                }
                dispatch_async(dispatch_get_main_queue(), ^{ finishPicture(url, decoded); });
            });
        }] resume];
    });
}

static void prefetchFriendsPictures(NSArray<SGFriendActivityItem *> *items) {
    NSUInteger limit = MIN(items.count, kPrefetchFriends);
    for (NSUInteger i = 0; i < limit; i++) {
        SGFriendActivityItem *item = items[i];
        if (item.userImageURL.length) fetchPictureURL(item.userImageURL, nil);
        if (item.trackImageURL.length) fetchPictureURL(item.trackImageURL, nil);
    }
}

// The picture at `url` into `view` when it comes, if the view still wants that one (a reused face asks for another).
static void loadPicture(UIImageView *view, NSString *url) {
    objc_setAssociatedObject(view, &kPictureURLKey, url, OBJC_ASSOCIATION_COPY_NONATOMIC);
    if (!url.length) {
        view.image = nil;
        return;
    }
    UIImage *cached = [pictureCache() objectForKey:url];
    if (cached) {
        view.image = cached;
        return;
    }
    view.image = nil;
    fetchPictureURL(url, view);
}

// Cached photo of the user's own avatar, learned from pages where Spotify renders the real photo (Home/Library),
// observed asynchronously when Spotify finishes loading into a concealed header face, and cached on disk per account.
// On Search (Browse), Spotify often places a visible initial label ("R") over a placeholder UIImageView; skipping
// initial labels and neutral outline silhouettes prevents polluting sg_ownAvatar or the disk cache with placeholders.
static UIImage *sg_ownAvatar;
static BOOL sg_ownAvatarLive;
static BOOL sg_ownAvatarHadAccount;
static NSString *sg_ownAvatarAccount;
static NSString *sg_ownAvatarLoadedAccount;
static NSString *sg_ownAvatarSavedAccount;
static __weak UIImage *sg_ownAvatarSavedImage;
static __weak UIImage *sg_lastRejectedOwnAvatar;
static __weak UIView *sg_drawerFace;
static char kOwnAvatarImageKey, kOwnAvatarWatchedKey, kOwnAvatarRecheckPendingKey;
static const unsigned long long kOwnAvatarDiskBytes = 2 * 1000 * 1000;
static const CGFloat kOwnAvatarMaxPixels = 160;

static void refreshTabOverlays(void);
static void refreshOwnAvatarViews(void);

static NSString *ownAvatarCacheDir(void) {
    static NSString *dir;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
        dir = [caches stringByAppendingPathComponent:@"Vitrine/own-avatar"];
    });
    return dir;
}

static NSString *ownAvatarDiskPath(NSString *account) {
    if (!account.length) return nil;
    if ([account rangeOfString:@"/"].location != NSNotFound || [account rangeOfString:@".."].location != NSNotFound) return nil;
    return [ownAvatarCacheDir() stringByAppendingPathComponent:[account stringByAppendingString:@".png"]];
}

static BOOL isPlaceholderSilhouetteImage(UIImage *image) {
    CGImageRef cg = image.CGImage;
    if (!cg) return YES;
    enum { SIDE = 16 };
    uint8_t pixels[SIDE * SIDE * 4] = {0};
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(pixels, SIDE, SIDE, 8, SIDE * 4, space,
                                                 kCGBitmapByteOrder32Big | (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (!context) return NO;
    CGContextDrawImage(context, CGRectMake(0, 0, SIDE, SIDE), cg);
    CGContextRelease(context);

    NSUInteger visible = 0, colored = 0, dominant = 0;
    NSUInteger bins[32] = {0};
    for (NSUInteger i = 0; i < SIDE * SIDE; i++) {
        const uint8_t *px = pixels + i * 4;
        if (px[3] < 60) continue;
        visible++;
        int r = px[0], g = px[1], b = px[2];
        if (MAX(r, MAX(g, b)) - MIN(r, MIN(g, b)) > 22) colored++;
        NSUInteger level = (NSUInteger)((r + g + b) / 3 / 8);
        bins[MIN(level, (NSUInteger)31)]++;
    }
    NSUInteger nonEmptyBins = 0;
    for (NSUInteger i = 0; i < 32; i++) {
        if (bins[i] > 0) nonEmptyBins++;
        dominant = MAX(dominant, bins[i]);
    }
    if (visible < 8) return YES;
    if (colored * 10 > visible) return NO;
    // Transparent outline glyph or flat 2-tone neutral silhouette (preserves shaded monochrome portraits).
    return visible < (SIDE * SIDE * 55) / 100
        || dominant * 4 > visible * 3
        || (nonEmptyBins <= 4 && dominant * 2 > visible);
}

static BOOL isRealOwnAvatarImage(UIImage *image) {
    if (!image) return NO;
    if (image == sg_ownAvatar) return YES;
    if (image == sg_lastRejectedOwnAvatar) return NO;
    CGImageRef cg = image.CGImage;
    BOOL real = cg != NULL
        && !image.isSymbolImage
        && image.renderingMode != UIImageRenderingModeAlwaysTemplate
        && CGImageGetWidth(cg) >= 32
        && CGImageGetHeight(cg) >= 32
        && !isPlaceholderSilhouetteImage(image);
    if (!real) sg_lastRejectedOwnAvatar = image;
    return real;
}

// The captured root `face` may be concealed by our headers (alpha == 0 or layer.hidden == YES) when the Friends tab
// is active; allow reading through the root while still skipping hidden descendants (such as a hidden initial label).
static BOOL hasVisibleInitialLabel(UIView *view, BOOL isRoot) {
    if (!view) return NO;
    if (!isRoot && (view.hidden || view.alpha <= 0.01)) return NO;
    if (!isRoot && SGClassNamed(view.class, @"PulseContainerView")) return NO;
    if ([view isKindOfClass:UILabel.class] && ((UILabel *)view).text.length > 0) return YES;
    for (UIView *sub in view.subviews) {
        if (hasVisibleInitialLabel(sub, NO)) return YES;
    }
    return NO;
}

static BOOL isInitialPlaceholderFace(UIView *face) {
    return hasVisibleInitialLabel(face, YES);
}

static UIImage *faceImageInView(UIView *view, BOOL isRoot, BOOL realOnly) {
    if (!view) return nil;
    if (!isRoot && (view.hidden || view.alpha <= 0.01)) return nil;
    if (!isRoot && SGClassNamed(view.class, @"PulseContainerView")) return nil;
    if ([view isKindOfClass:UIImageView.class]) {
        UIImage *image = ((UIImageView *)view).image;
        if (image && (!realOnly || isRealOwnAvatarImage(image))) return image;
    }
    for (UIView *sub in view.subviews) {
        UIImage *image = faceImageInView(sub, NO, realOnly);
        if (image) return image;
    }
    return nil;
}

static UIImage *scaledOwnAvatarForDisk(UIImage *image) {
    CGImageRef cg = image.CGImage;
    if (!cg) return image;
    CGFloat w = (CGFloat)CGImageGetWidth(cg);
    CGFloat h = (CGFloat)CGImageGetHeight(cg);
    CGFloat longest = MAX(w, h);
    if (longest <= kOwnAvatarMaxPixels) return image;
    CGFloat scale = kOwnAvatarMaxPixels / longest;
    CGSize target = CGSizeMake(MAX(1, round(w * scale)), MAX(1, round(h * scale)));
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 1;
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:target format:format];
    return [renderer imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        (void)ctx;
        [image drawInRect:(CGRect){CGPointZero, target}];
    }];
}

static void saveOwnAvatarToDisk(UIImage *image, NSString *account) {
    if (!image || !account.length) return;
    if ([sg_ownAvatarSavedAccount isEqualToString:account] && sg_ownAvatarSavedImage == image) return;
    NSString *path = ownAvatarDiskPath(account);
    if (!path.length) return;
    sg_ownAvatarSavedAccount = [account copy];
    sg_ownAvatarSavedImage = image;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        UIImage *sized = scaledOwnAvatarForDisk(image);
        NSData *data = UIImagePNGRepresentation(sized);
        if (!data.length) return;
        NSString *dir = path.stringByDeletingLastPathComponent;
        [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        NSError *writeError = nil;
        if ([data writeToFile:path options:NSDataWritingAtomic error:&writeError]) {
            SGFolderTrim([NSURL fileURLWithPath:dir], kOwnAvatarDiskBytes, nil);
        } else if (writeError) {
            SGLog(@"redesign home: own avatar cache write failed (%@)", SGErrorCode(writeError));
        }
    });
}

static void loadOwnAvatarFromDisk(NSString *account) {
    if (!account.length) return;
    // Read from disk at most once per account per launch.
    if ([sg_ownAvatarLoadedAccount isEqualToString:account]) return;
    sg_ownAvatarLoadedAccount = [account copy];
    NSString *path = ownAvatarDiskPath(account);
    if (!path.length) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        UIImage *diskImage = [UIImage imageWithContentsOfFile:path];
        UIImage *decoded = nil;
        if (diskImage) {
            UIImage *prepared = [diskImage imageByPreparingForDisplay];
            decoded = (prepared && prepared.CGImage) ? prepared : diskImage;
            SGFileUsed([NSURL fileURLWithPath:path]);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (![SGAccount() isEqualToString:account]) return;
            if (!decoded || sg_ownAvatarLive) return;
            if (!isRealOwnAvatarImage(decoded)) return;
            sg_ownAvatar = decoded;
            sg_ownAvatarAccount = [account copy];
            refreshOwnAvatarViews();
        });
    });
}

static void handleOwnAvatarAccountChanged(void) {
    NSString *account = SGAccount();
    if (!account.length) {
        BOOL had = sg_ownAvatar != nil;
        sg_ownAvatar = nil;
        sg_ownAvatarLive = NO;
        sg_ownAvatarAccount = nil;
        sg_ownAvatarLoadedAccount = nil;
        sg_ownAvatarSavedAccount = nil;
        sg_ownAvatarSavedImage = nil;
        sg_lastRejectedOwnAvatar = nil;
        sg_drawerFace = nil;
        if (had) refreshOwnAvatarViews();
        return;
    }
    BOOL sameAccount = [sg_ownAvatarAccount isEqualToString:account];
    if (!sameAccount) {
        if (!sg_ownAvatarHadAccount && sg_ownAvatarLive && sg_ownAvatar) {
            sg_ownAvatarAccount = [account copy];
            sg_ownAvatarLoadedAccount = [account copy];
            saveOwnAvatarToDisk(sg_ownAvatar, account);
        } else {
            BOOL had = sg_ownAvatar != nil;
            sg_ownAvatar = nil;
            sg_ownAvatarLive = NO;
            sg_ownAvatarAccount = [account copy];
            sg_ownAvatarSavedAccount = nil;
            sg_ownAvatarSavedImage = nil;
            sg_lastRejectedOwnAvatar = nil;
            // Drop any face captured under a prior account (keep a cold-start face captured before the first sign-in notice).
            if (sg_ownAvatarHadAccount) sg_drawerFace = nil;
            if (had) refreshOwnAvatarViews();
            loadOwnAvatarFromDisk(account);
        }
    } else if (!sg_ownAvatar) {
        loadOwnAvatarFromDisk(account);
    }
    sg_ownAvatarHadAccount = YES;
}

static void ensureOwnAvatarAccountObserver(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSNotificationCenter.defaultCenter addObserverForName:SGAccountChanged object:nil queue:nil
                                                    usingBlock:^(NSNotification *n) {
            (void)n;
            dispatch_async(dispatch_get_main_queue(), ^{ handleOwnAvatarAccountChanged(); });
        }];
        if (SGAccount().length) handleOwnAvatarAccountChanged();
    });
}

static BOOL adoptOwnAvatarFromFace(UIView *face, BOOL notify) {
    if (!face) return NO;
    if (sg_ownAvatarHadAccount && !SGAccount().length) return NO;
    BOOL initial = isInitialPlaceholderFace(face);
    UIImage *image = initial ? nil : faceImageInView(face, YES, YES);
    if (!image) return NO;
    UIImage *before = sg_ownAvatar;
    BOOL wasLive = sg_ownAvatarLive;
    NSString *account = SGAccount();
    if (wasLive && image == before && (!account.length || ([sg_ownAvatarAccount isEqualToString:account] && sg_ownAvatarSavedImage == image))) {
        return YES;
    }
    sg_ownAvatar = image;
    sg_ownAvatarLive = YES;
    if (account.length) {
        if (![sg_ownAvatarAccount isEqualToString:account]) sg_ownAvatarAccount = [account copy];
        sg_ownAvatarHadAccount = YES;
        saveOwnAvatarToDisk(image, account);
    }
    if (notify && image != before) refreshOwnAvatarViews();
    return YES;
}

static void watchFaceImageViewsIn(UIView *view, UIView *rootFace, BOOL isRoot) {
    if (!view || !rootFace) return;
    if (!isRoot && SGClassNamed(view.class, @"PulseContainerView")) return;
    if ([view isKindOfClass:UIImageView.class]) {
        UIImageView *imageView = (UIImageView *)view;
        NSHashTable<UIView *> *watchedFor = objc_getAssociatedObject(imageView, &kOwnAvatarWatchedKey);
        if (!watchedFor || watchedFor.anyObject != rootFace) {
            NSHashTable<UIView *> *holder = [NSHashTable weakObjectsHashTable];
            [holder addObject:rootFace];
            objc_setAssociatedObject(imageView, &kOwnAvatarWatchedKey, holder, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            __weak UIView *weakFace = rootFace;
            SGRObserveImage(imageView, &kOwnAvatarImageKey, ^(UIImageView *changed) {
                if (!NSThread.isMainThread) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        UIView *mainFace = weakFace;
                        if (mainFace) adoptOwnAvatarFromFace(mainFace, YES);
                    });
                    return;
                }
                if (!changed.image) return;
                UIView *strongFace = weakFace;
                if (!strongFace) return;
                if (adoptOwnAvatarFromFace(strongFace, YES)) return;
                // Spotify may set imageView.image right before unhiding it or hiding the initial label in the same turn.
                if (objc_getAssociatedObject(strongFace, &kOwnAvatarRecheckPendingKey)) return;
                objc_setAssociatedObject(strongFace, &kOwnAvatarRecheckPendingKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                dispatch_async(dispatch_get_main_queue(), ^{
                    UIView *laterFace = weakFace;
                    if (!laterFace) return;
                    objc_setAssociatedObject(laterFace, &kOwnAvatarRecheckPendingKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    adoptOwnAvatarFromFace(laterFace, YES);
                });
            });
        }
    }
    for (UIView *sub in view.subviews) {
        watchFaceImageViewsIn(sub, rootFace, NO);
    }
}

static UIImage *ownPicture(UIView *face) {
    ensureOwnAvatarAccountObserver();
    UIView *target = face ?: sg_drawerFace;
    if (target) {
        UIImage *before = sg_ownAvatar;
        watchFaceImageViewsIn(target, target, YES);
        if (adoptOwnAvatarFromFace(target, NO) && sg_ownAvatar != before) {
            refreshTabOverlays();
        }
    }
    if (sg_ownAvatar) return sg_ownAvatar;
    return target ? faceImageInView(target, YES, NO) : nil;
}

#pragma mark - the feed

static NSArray<SGFriendActivityItem *> *liveFriends(void) {
    NSMutableArray *live = [NSMutableArray array];
    for (SGFriendActivityItem *item in sg_friends) {
        if (item.listeningNow) [live addObject:item];
    }
    return live;
}


NSUInteger SGRHomeFriendsListening(void) {
    if (!sg_friendsOn || settingState(@selector(isViewOthersListeningActivityEnabled)) == 0) return 0;
    return liveFriends().count;
}

static void refreshFriends(BOOL force) {
    if (!sg_friendsOn || sg_friendsFetching) return;
    if (!force && sg_friendsFetched > 0 && CACurrentMediaTime() - sg_friendsFetched < kFriendsRefresh) return;
    sg_friendsFetching = YES;
    SGFriendsActivityFetch(^(SGFriendsActivityResult *result) {
        sg_friendsFetching = NO;
        sg_friendsFetched = CACurrentMediaTime();
        sg_friendsStatus = result.statusCode;
        // A failed fetch keeps the friends of the last one that worked.
        if (result.items || result.statusCode == 200) sg_friends = result.items ?: @[];
        if (sg_friends.count) prefetchFriendsPictures(sg_friends);
        static NSUInteger logged;
        if (logged < 6) {
            logged++;
            SGLog(@"redesign home: friends %lu (%lu now) status %ld via %@%@", (unsigned long)sg_friends.count,
                  (unsigned long)liveFriends().count, (long)result.statusCode, result.strategy,
                  result.errorText.length ? [@", " stringByAppendingString:result.errorText] : @"");
        }
        [NSNotificationCenter.defaultCenter postNotificationName:SGRHomeFriendsChanged object:nil];
    });
}

#pragma mark - the badge

static const CGFloat kBadgeFace = 18, kBadgeOverlap = 11, kBadgeRim = 1.5;
// The rim round each face and the +N: the capsule's glass reads near this dark grey over Home's black.
static UIColor *badgeRimColor(void) {
    return [UIColor colorWithWhite:0.16 alpha:1];
}

@interface SGRHomeFriendsBadge : UIView
@property (nonatomic, strong) NSMutableArray<UIImageView *> *faces;
@property (nonatomic, strong) UILabel *more;
@end

@implementation SGRHomeFriendsBadge
- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.userInteractionEnabled = NO;
    self.isAccessibilityElement = NO;
    _faces = [NSMutableArray array];
    for (NSUInteger i = 0; i < 2; i++) {
        UIImageView *face = [UIImageView new];
        face.contentMode = UIViewContentModeScaleAspectFill;
        face.clipsToBounds = YES;
        face.backgroundColor = [UIColor colorWithWhite:0.3 alpha:1];
        face.layer.cornerRadius = kBadgeFace / 2;
        face.layer.borderWidth = kBadgeRim;
        face.layer.borderColor = badgeRimColor().CGColor;
        [_faces addObject:face];
        [self addSubview:face];
    }
    _more = [UILabel new];
    _more.font = [UIFont systemFontOfSize:11 weight:UIFontWeightBold];
    _more.textColor = [UIColor colorWithRed:0.02 green:0.2 blue:0.17 alpha:1];
    _more.textAlignment = NSTextAlignmentCenter;
    _more.backgroundColor = [UIColor colorWithRed:0x1E / 255.0 green:0xD7 / 255.0 blue:0x60 / 255.0 alpha:1];
    _more.clipsToBounds = YES;
    _more.layer.cornerRadius = kBadgeFace / 2;
    _more.layer.borderWidth = kBadgeRim;
    _more.layer.borderColor = badgeRimColor().CGColor;
    [self addSubview:_more];
    return self;
}

// Shows up to two faces and the count past them; returns the width it takes (0 with nobody listening).
- (CGFloat)showFriends:(NSArray<SGFriendActivityItem *> *)live {
    NSUInteger shown = MIN(live.count, (NSUInteger)2);
    CGFloat x = 0;
    for (NSUInteger i = 0; i < self.faces.count; i++) {
        UIImageView *face = self.faces[i];
        face.hidden = i >= shown;
        if (face.hidden) continue;
        loadPicture(face, live[i].userImageURL);
        face.frame = CGRectMake(x, 0, kBadgeFace, kBadgeFace);
        x += kBadgeFace - kBadgeOverlap;
    }
    NSUInteger rest = live.count - shown;
    self.more.hidden = rest == 0;
    if (rest) {
        self.more.text = [NSString stringWithFormat:@"+%lu", (unsigned long)rest];
        CGFloat wide = MAX(kBadgeFace, ceil([self.more.text sizeWithAttributes:@{NSFontAttributeName : self.more.font}].width) + 8);
        x -= 3;  // the count overlaps the last face less than the faces overlap each other
        self.more.frame = CGRectMake(x, 0, wide, kBadgeFace);
        x += wide;
    } else if (shown) {
        x += kBadgeOverlap;
    }
    // The second face over the first and the count over both, as Spotify stacks its faces.
    for (UIImageView *face in self.faces) [self bringSubviewToFront:face];
    [self bringSubviewToFront:self.more];
    return shown ? x : 0;
}
@end

#pragma mark - the popover

static const CGFloat kPanelRadius = 26, kPanelMargin = 12, kPanelGap = 8;
// Spotify's drawer carousel to the point (mark 21, 4 Dec 2026): items 72 wide, 6 apart; a 57pt ring at the top with a
// 49pt face 4pt inside it; the cover 28pt, 3pt out past the ring's right and bottom; the name 11pt under the ring, the
// line under it, 15pt each.
static const CGFloat kItemWidth = 72, kItemRing = 57, kItemFace = 49, kItemCover = 28, kItemGap = 6, kItemTop = 18,
                     kItemBottom = 22;
static const CGFloat kRowHeight = 48;

static UIColor *spotifyGreen(void) {
    return [UIColor colorWithRed:0x1E / 255.0 green:0xD7 / 255.0 blue:0x60 / 255.0 alpha:1];
}

static const CGFloat kBarsSize = 12, kBarsGap = 3;
static const NSUInteger kBarsCount = 3;
static NSString *const kBarsAnimationKey = @"sgr.eq";

@interface SGRHomeFriendsBarsView : UIView
@property (nonatomic) BOOL active;
- (void)stop;
@end

@implementation SGRHomeFriendsBarsView {
    NSArray<CALayer *> *_bars;
    BOOL _observing;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.userInteractionEnabled = NO;
    self.isAccessibilityElement = NO;
    self.accessibilityElementsHidden = YES;
    self.tintColor = spotifyGreen();
    NSMutableArray<CALayer *> *bars = [NSMutableArray arrayWithCapacity:kBarsCount];
    CGColorRef color = (self.tintColor ?: spotifyGreen()).CGColor;
    for (NSUInteger i = 0; i < kBarsCount; i++) {
        CALayer *bar = [CALayer layer];
        bar.anchorPoint = CGPointMake(0.5, 1.0);
        bar.cornerRadius = 1.0;
        bar.backgroundColor = color;
        [self.layer addSublayer:bar];
        [bars addObject:bar];
    }
    _bars = [bars copy];
    [self layoutBars];
    return self;
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)tintColorDidChange {
    [super tintColorDidChange];
    CGColorRef color = (self.tintColor ?: spotifyGreen()).CGColor;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (CALayer *bar in _bars) bar.backgroundColor = color;
    [CATransaction commit];
}

- (void)layoutBars {
    // 3 bars of 2pt width and 2pt spacing centered in the 12x12 footprint, anchored along the baseline.
    static const CGFloat kBarWidth = 2.0, kBarSpacing = 2.0, kBarMaxHeight = 10.0;
    CGFloat w = self.bounds.size.width > 0 ? self.bounds.size.width : kBarsSize;
    CGFloat h = self.bounds.size.height > 0 ? self.bounds.size.height : kBarsSize;
    CGFloat totalW = kBarsCount * kBarWidth + (kBarsCount - 1) * kBarSpacing;
    CGFloat startX = floor((w - totalW) / 2.0);
    CGFloat bottomY = h - 1.0;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (NSUInteger i = 0; i < _bars.count; i++) {
        CALayer *bar = _bars[i];
        bar.bounds = CGRectMake(0, 0, kBarWidth, kBarMaxHeight);
        bar.position = CGPointMake(startX + i * (kBarWidth + kBarSpacing) + kBarWidth / 2.0, bottomY);
    }
    [CATransaction commit];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self layoutBars];
}

- (void)setActive:(BOOL)active {
    if (_active == active) return;
    _active = active;
    [self syncAnimation];
}

- (void)setHidden:(BOOL)hidden {
    if (self.hidden == hidden) return;
    [super setHidden:hidden];
    [self syncAnimation];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    if (_observing) {
        [center removeObserver:self name:NSProcessInfoPowerStateDidChangeNotification object:nil];
        [center removeObserver:self name:UIAccessibilityReduceMotionStatusDidChangeNotification object:nil];
        _observing = NO;
    }
    if (self.window) {
        [center addObserver:self selector:@selector(motionStateChanged) name:NSProcessInfoPowerStateDidChangeNotification object:nil];
        [center addObserver:self selector:@selector(motionStateChanged) name:UIAccessibilityReduceMotionStatusDidChangeNotification object:nil];
        _observing = YES;
    }
    [self syncAnimation];
}

- (void)motionStateChanged {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self syncAnimation]; });
        return;
    }
    [self syncAnimation];
}

- (void)stop {
    _active = NO;
    [self syncAnimation];
}

- (void)syncAnimation {
    static const CGFloat kStaticScales[kBarsCount] = { 0.55, 1.0, 0.72 };
    BOOL still = SGRReduceMotion() || NSProcessInfo.processInfo.lowPowerModeEnabled;
    BOOL shouldAnimate = self.window != nil && !self.hidden && _active && !still;
    if (!shouldAnimate) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        for (NSUInteger i = 0; i < _bars.count; i++) {
            CALayer *bar = _bars[i];
            [bar removeAllAnimations];
            bar.transform = CATransform3DMakeScale(1.0, kStaticScales[i], 1.0);
        }
        [CATransaction commit];
        return;
    }
    static NSArray<NSArray<NSNumber *> *> *kKeyValues;
    static NSArray<NSArray<NSNumber *> *> *kKeyTimes;
    static const CFTimeInterval kDurations[kBarsCount] = { 0.78, 0.62, 0.90 };
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        kKeyValues = @[
            @[ @0.35, @0.95, @0.45, @0.75, @0.35 ],
            @[ @0.85, @0.30, @1.00, @0.40, @0.85 ],
            @[ @0.50, @0.25, @0.80, @1.00, @0.50 ]
        ];
        kKeyTimes = @[
            @[ @0.0, @0.25, @0.55, @0.80, @1.0 ],
            @[ @0.0, @0.30, @0.60, @0.85, @1.0 ],
            @[ @0.0, @0.20, @0.50, @0.75, @1.0 ]
        ];
    });
    for (NSUInteger i = 0; i < _bars.count; i++) {
        CALayer *bar = _bars[i];
        if ([bar animationForKey:kBarsAnimationKey]) continue;
        CAKeyframeAnimation *anim = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale.y"];
        anim.values = kKeyValues[i];
        anim.keyTimes = kKeyTimes[i];
        anim.duration = kDurations[i];
        anim.repeatCount = HUGE_VALF;
        anim.removedOnCompletion = NO;
        if (@available(iOS 15.0, *)) {
            anim.preferredFrameRateRange = CAFrameRateRangeMake(15, 30, 30);
        }
        [bar addAnimation:anim forKey:kBarsAnimationKey];
    }
}
@end

@interface SGRHomeFriendsItem : UIControl
@property (nonatomic, strong) UIImageView *face, *cover;
@property (nonatomic, strong) UIView *ring;
@property (nonatomic, strong) UILabel *name, *detail;
@property (nonatomic, strong) SGRHomeFriendsBarsView *bars;
@property (nonatomic) BOOL listening;
@property (nonatomic, copy) void (^tapped)(void);
@end

@implementation SGRHomeFriendsItem
- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.isAccessibilityElement = YES;
    self.accessibilityTraits = UIAccessibilityTraitButton;
    _ring = [UIView new];
    _ring.userInteractionEnabled = NO;
    _ring.layer.borderWidth = 2;
    _ring.layer.cornerRadius = kItemRing / 2;
    [self addSubview:_ring];
    _face = [UIImageView new];
    _face.contentMode = UIViewContentModeScaleAspectFill;
    _face.clipsToBounds = YES;
    _face.layer.cornerRadius = kItemFace / 2;
    _face.backgroundColor = [UIColor colorWithWhite:0.22 alpha:1];
    _face.tintColor = UIColor.whiteColor;
    [self addSubview:_face];
    _cover = [UIImageView new];
    _cover.contentMode = UIViewContentModeScaleAspectFill;
    _cover.clipsToBounds = YES;
    _cover.layer.cornerRadius = 4;
    _cover.layer.borderWidth = 1.5;
    _cover.layer.borderColor = [UIColor colorWithWhite:0.12 alpha:1].CGColor;
    _cover.backgroundColor = [UIColor colorWithWhite:0.3 alpha:1];
    [self addSubview:_cover];
    _name = [UILabel new];
    _name.font = [UIFont systemFontOfSize:12 weight:UIFontWeightMedium];
    _name.textColor = UIColor.whiteColor;
    _name.textAlignment = NSTextAlignmentCenter;
    _name.lineBreakMode = NSLineBreakByTruncatingTail;
    [self addSubview:_name];
    _bars = [SGRHomeFriendsBarsView new];
    _bars.hidden = YES;
    [self addSubview:_bars];
    _detail = [UILabel new];
    _detail.font = [UIFont systemFontOfSize:12];
    _detail.textAlignment = NSTextAlignmentCenter;
    _detail.lineBreakMode = NSLineBreakByTruncatingTail;
    [self addSubview:_detail];
    [self addTarget:self action:@selector(fire) forControlEvents:UIControlEventTouchUpInside];
    return self;
}

- (void)setListening:(BOOL)listening {
    if (_listening == listening) return;
    _listening = listening;
    self.bars.hidden = !listening;
    self.bars.active = listening;
    [self setNeedsLayout];
}

- (void)fire {
    if (self.tapped) self.tapped();
}

- (BOOL)accessibilityActivate {
    [self fire];
    return YES;
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat w = self.bounds.size.width;
    CGRect ring = CGRectMake(round((w - kItemRing) / 2), 0, kItemRing, kItemRing);
    self.ring.frame = ring;
    self.face.frame = CGRectInset(ring, (kItemRing - kItemFace) / 2, (kItemRing - kItemFace) / 2);
    self.cover.frame = CGRectMake(CGRectGetMaxX(ring) + 3 - kItemCover, CGRectGetMaxY(ring) + 3 - kItemCover, kItemCover, kItemCover);
    self.name.frame = CGRectMake(0, CGRectGetMaxY(ring) + 11, w, 15);
    CGFloat detailY = CGRectGetMaxY(self.name.frame) + 2;
    if (!self.listening) {
        self.bars.hidden = YES;
        self.detail.textAlignment = NSTextAlignmentCenter;
        self.detail.frame = CGRectMake(0, detailY, w, 15);
        return;
    }
    self.bars.hidden = NO;
    BOOL rtl = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    CGFloat maxLabelW = MAX(0, w - kBarsSize - kBarsGap);
    CGFloat measuredW = self.detail.text.length ? ceil([self.detail sizeThatFits:CGSizeMake(CGFLOAT_MAX, 15)].width) : 0;
    CGFloat labelW = MIN(measuredW, maxLabelW);
    CGFloat totalW = labelW > 0 ? (kBarsSize + kBarsGap + labelW) : kBarsSize;
    CGFloat startX = MAX(0, floor((w - totalW) / 2));
    CGFloat barsY = detailY + floor((15 - kBarsSize) / 2);
    if (rtl) {
        self.detail.textAlignment = NSTextAlignmentRight;
        self.detail.frame = CGRectMake(startX, detailY, labelW, 15);
        self.bars.frame = CGRectMake(startX + (labelW > 0 ? labelW + kBarsGap : 0), barsY, kBarsSize, kBarsSize);
    } else {
        self.detail.textAlignment = NSTextAlignmentLeft;
        self.bars.frame = CGRectMake(startX, barsY, kBarsSize, kBarsSize);
        self.detail.frame = CGRectMake(startX + kBarsSize + kBarsGap, detailY, labelW, 15);
    }
}

- (void)setHighlighted:(BOOL)highlighted {
    [super setHighlighted:highlighted];
    [UIView animateWithDuration:0.15 animations:^{ self.alpha = highlighted ? 0.6 : 1; }];
}
@end

static CGFloat itemHeight(void) {
    return kItemRing + 11 + 15 + 2 + 15;
}

@class SGRHomeFriendsPopover;
// In the anchor's view: Home leaving the window (a page pushed over it, from a friend's sheet or a link, or another
// tab) takes the popover with it. A sheet presented over Home leaves it in the window, so the popover stays under it.
@interface SGRHomeFriendsWatch : UIView
@property (nonatomic, weak) SGRHomeFriendsPopover *popover;
@end

@interface SGRHomeFriendsDismissTap : UITapGestureRecognizer
@end
@implementation SGRHomeFriendsDismissTap
- (BOOL)canPreventGestureRecognizer:(UIGestureRecognizer *)other {
    (void)other;
    return NO;
}

- (BOOL)canBePreventedByGestureRecognizer:(UIGestureRecognizer *)preventingGestureRecognizer {
    (void)preventingGestureRecognizer;
    return NO;
}
@end

@interface SGRHomeFriendsPopover : UIView <UIGestureRecognizerDelegate>
@property (nonatomic, weak) UIView *anchor;   // the capsule's buttons, which the panel hangs under
@property (nonatomic, strong) SGRHomeFriendsWatch *watch;
@property (nonatomic) BOOL closing;
@property (nonatomic, weak) UIView *face;     // Spotify's avatar: its picture, and its button for the side drawer
@property (nonatomic, strong) UIView *panel, *glass, *rule;
@property (nonatomic, strong) UIScrollView *carousel;
@property (nonatomic, strong) UILabel *hint;
@property (nonatomic, strong) SGRSkeleton *skeleton;
@property (nonatomic, copy) NSString *skeletonKey;
@property (nonatomic, strong) UIControl *drawerRow;
@property (nonatomic, strong) SGRHomeFriendsDismissTap *outsideTap;
@property (nonatomic, strong) UIPanGestureRecognizer *outsidePan;
- (void)showPanel:(BOOL)shown;
- (void)dismiss;
- (void)detachOutsideGestures;
@end

static __weak SGRHomeFriendsPopover *sg_popover;
static CFTimeInterval sg_popoverClosedAt;

static void activateDrawerFace(UIView *face) {
    if (!face) return;
    __block UIControl *button = [face isKindOfClass:UIControl.class] ? (UIControl *)face : nil;
    if (!button) SGForEachView(face, ^(UIView *v) {
        if (!button && [v isKindOfClass:UIControl.class]) button = (UIControl *)v;
    });
    SGRActivate(button ?: face);
}

@implementation SGRHomeFriendsPopover
- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.accessibilityViewIsModal = YES;
    _outsideTap = [[SGRHomeFriendsDismissTap alloc] initWithTarget:self action:@selector(tappedOutside:)];
    _outsideTap.cancelsTouchesInView = NO;
    _outsideTap.delaysTouchesBegan = NO;
    _outsideTap.delaysTouchesEnded = NO;
    _outsideTap.delegate = self;
    _outsidePan = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(pannedOutside:)];
    _outsidePan.cancelsTouchesInView = NO;
    _outsidePan.delaysTouchesBegan = NO;
    _outsidePan.delaysTouchesEnded = NO;
    _outsidePan.delegate = self;

    _panel = [UIView new];
    _panel.layer.cornerRadius = kPanelRadius;
    _panel.layer.cornerCurve = kCACornerCurveContinuous;
    [self addSubview:_panel];
    static char kPanelGlassKey;
    _glass = SGGlassFor(_panel, &kPanelGlassKey);
    _glass.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    _glass.userInteractionEnabled = NO;

    _carousel = [UIScrollView new];
    _carousel.showsHorizontalScrollIndicator = NO;
    _carousel.alwaysBounceHorizontal = YES;
    // Clipped to the panel: the items scroll under its edges, never past them (mark 15). Each face's ring stays
    // inside its item, so nothing of an item is cut.
    _carousel.clipsToBounds = YES;
    [_panel addSubview:_carousel];

    _hint = [UILabel new];
    _hint.font = [UIFont systemFontOfSize:13];
    _hint.textColor = [UIColor colorWithWhite:1 alpha:0.6];
    _hint.numberOfLines = 3;
    _hint.hidden = YES;
    [_carousel addSubview:_hint];
    _skeleton = [SGRSkeleton new];
    _skeleton.shapeColor = [UIColor colorWithWhite:1 alpha:0.14];
    _skeleton.hidden = YES;
    [_carousel addSubview:_skeleton];

    _rule = [UIView new];
    _rule.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
    [_panel addSubview:_rule];

    _drawerRow = [UIControl new];
    _drawerRow.isAccessibilityElement = YES;
    _drawerRow.accessibilityTraits = UIAccessibilityTraitButton;
    _drawerRow.accessibilityLabel = SGL(@"Profile and settings");
    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"person.crop.circle"]];
    icon.tintColor = UIColor.whiteColor;
    icon.tag = 1;
    [_drawerRow addSubview:icon];
    UILabel *title = [UILabel new];
    title.text = SGL(@"Profile and settings");
    title.font = [UIFont systemFontOfSize:15];
    title.textColor = UIColor.whiteColor;
    title.tag = 2;
    [_drawerRow addSubview:title];
    UIImageView *chevron = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right"]];
    chevron.tintColor = [UIColor colorWithWhite:1 alpha:0.4];
    chevron.tag = 3;
    [_drawerRow addSubview:chevron];
    [_drawerRow addTarget:self action:@selector(openDrawer) forControlEvents:UIControlEventTouchUpInside];
    [_panel addSubview:_drawerRow];
    return self;
}

- (void)dealloc {
    [_outsideTap.view removeGestureRecognizer:_outsideTap];
    [_outsidePan.view removeGestureRecognizer:_outsidePan];
}

- (void)detachOutsideGestures {
    [self.outsideTap.view removeGestureRecognizer:self.outsideTap];
    [self.outsidePan.view removeGestureRecognizer:self.outsidePan];
}

- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event {
    if (self.closing) return nil;
    if (CGRectContainsPoint(self.panel.frame, point)) {
        return [super hitTest:point withEvent:event];
    }
    return nil;
}

// Taps inside the panel are the panel's; a tap or swipe anywhere else closes it while letting swipes scroll the page underneath.
- (void)tappedOutside:(UITapGestureRecognizer *)tap {
    if (self.closing || CGRectContainsPoint(self.panel.frame, [tap locationInView:self])) return;
    [self dismiss];
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldReceiveTouch:(UITouch *)touch {
    if (self.closing) return NO;
    CGPoint loc = [touch locationInView:self];
    if (CGRectContainsPoint(self.panel.frame, loc)) return NO;
    if (recognizer == self.outsideTap && self.anchor.window) {
        CGRect anchorRect = [self.anchor convertRect:self.anchor.bounds toView:self];
        if (CGRectContainsPoint(anchorRect, loc)) return NO;
    }
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer shouldRecognizeSimultaneouslyWithGestureRecognizer:(UIGestureRecognizer *)other {
    (void)other;
    return recognizer == self.outsidePan || recognizer == self.outsideTap;
}

- (void)pannedOutside:(UIPanGestureRecognizer *)pan {
    if (pan.state == UIGestureRecognizerStateBegan || pan.state == UIGestureRecognizerStateChanged) {
        [self dismiss];
    }
}

- (BOOL)accessibilityPerformEscape {
    [self dismiss];
    return YES;
}

// The panel comes and goes by its glass's effect and its contents' alpha, never an alpha on the glass or above it
// (SGRShowGlass): UIKit draws the material wrongly under a fading alpha.
- (void)showPanel:(BOOL)shown {
    SGRShowGlass(self.glass, shown);
    for (UIView *content in @[ self.carousel, self.rule, self.drawerRow ]) content.alpha = shown ? 1 : 0;
}

- (void)dismiss {
    if (self.closing) return;
    self.closing = YES;
    sg_popoverClosedAt = CACurrentMediaTime();
    for (UIView *sub in self.carousel.subviews) {
        if ([sub isKindOfClass:SGRHomeFriendsItem.class]) [((SGRHomeFriendsItem *)sub).bars stop];
    }
    [self detachOutsideGestures];
    self.watch.popover = nil;
    [self.watch removeFromSuperview];
    if (sg_popover == self) sg_popover = nil;
    [NSNotificationCenter.defaultCenter removeObserver:self];
    self.userInteractionEnabled = NO;
    [UIView animateWithDuration:0.18 animations:^{
        [self showPanel:NO];
        self.panel.transform = CGAffineTransformMakeScale(0.96, 0.96);
    } completion:^(BOOL done) {
        [self removeFromSuperview];
    }];
}

- (void)openDrawer {
    UIView *face = self.face ?: sg_drawerFace;
    [self dismiss];
    if (!face) return;
    activateDrawerFace(face);
}

- (void)layoutSubviews {
    [super layoutSubviews];
    UIView *anchor = self.anchor;
    CGRect capsule = anchor ? [anchor convertRect:anchor.bounds toView:self] : CGRectMake(0, 100, self.bounds.size.width, 44);
    CGFloat width = self.bounds.size.width - kPanelMargin * 2;
    CGFloat height = kItemTop + itemHeight() + kItemBottom + kRowHeight;
    self.panel.bounds = CGRectMake(0, 0, width, height);
    CGFloat centerY;
    if (CGRectGetMidY(capsule) > self.bounds.size.height * 0.5) {
        centerY = CGRectGetMinY(capsule) - kPanelGap - height / 2;
        CGFloat minCenterY = self.safeAreaInsets.top + kPanelMargin + height / 2;
        if (centerY < minCenterY) centerY = minCenterY;
    } else {
        centerY = CGRectGetMaxY(capsule) + kPanelGap + height / 2;
        CGFloat maxCenterY = self.bounds.size.height - self.safeAreaInsets.bottom - kPanelMargin - height / 2;
        if (centerY > maxCenterY) centerY = maxCenterY;
    }
    self.panel.center = CGPointMake(kPanelMargin + width / 2, centerY);
    self.glass.frame = self.panel.bounds;
    SGShapeGlass(self.glass, kPanelRadius, NO);
    self.carousel.frame = CGRectMake(0, kItemTop, width, itemHeight());
    self.rule.frame = CGRectMake(16, height - kRowHeight, width - 32, 1 / UIScreen.mainScreen.scale);
    self.drawerRow.frame = CGRectMake(0, height - kRowHeight, width, kRowHeight);
    BOOL rtl = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
    UIView *rowIcon = [self.drawerRow viewWithTag:1];
    UIView *rowTitle = [self.drawerRow viewWithTag:2];
    UIView *rowChevron = [self.drawerRow viewWithTag:3];
    rowIcon.frame = CGRectMake(rtl ? width - 18 - 22 : 18, (kRowHeight - 22) / 2, 22, 22);
    rowTitle.frame = CGRectMake(rtl ? 40 : 52, 0, width - 52 - 40, kRowHeight);
    rowChevron.frame = CGRectMake(rtl ? 30 - 9 : width - 30, (kRowHeight - 14) / 2, 9, 14);
    rowChevron.transform = rtl ? CGAffineTransformMakeScale(-1, 1) : CGAffineTransformIdentity;
    [self fill];
}

- (SGRHomeFriendsItem *)itemAt:(NSUInteger)index {
    NSUInteger found = 0;
    for (UIView *sub in self.carousel.subviews) {
        if (![sub isKindOfClass:SGRHomeFriendsItem.class]) continue;
        if (found++ == index) return (SGRHomeFriendsItem *)sub;
    }
    SGRHomeFriendsItem *item = [SGRHomeFriendsItem new];
    [self.carousel addSubview:item];
    return item;
}

// The carousel as the drawer has it, from what the feed and Spotify's settings say now.
- (void)fill {
    static BOOL dumped;
    if (!dumped) {
        dumped = YES;
        SGLog(@"[diag:friends] popover opens, settings seen %d (sharing %ld, others %ld), product state: %@", sg_settings != nil,
              (long)sg_sharing, (long)sg_viewOthers, SGListeningActivityProductStateDump() ?: @"not set yet");
    }
    NSUInteger index = 0;
    CGFloat x = 14;
    NSInteger sharing = settingState(@selector(isListeningActivityEnabled));
    SGRHomeFriendsItem *you = [self itemAt:index++];
    you.face.image = ownPicture(self.face);
    objc_setAssociatedObject(you.face, &kPictureURLKey, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
    // As Spotify's drawer draws you: sharing on, a green ring and a green On, and the cover of the track Spotify has
    // now at the corner; off, a dim face and a grey Off.
    you.face.alpha = sharing == 0 ? 0.5 : 1;
    you.ring.hidden = sharing == 0;
    you.ring.layer.borderColor = (sharing == 1 ? spotifyGreen() : [UIColor colorWithWhite:1 alpha:0.4]).CGColor;
    SGShownTrack *track = sharing == 1 ? SGShownTrackNow() : nil;
    if (!track.current) track = nil;
    you.cover.hidden = !track;
    objc_setAssociatedObject(you.cover, &kPictureURLKey, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
    if (track) {
        __weak UIImageView *cover = you.cover;
        NSString *uri = track.uri;
        objc_setAssociatedObject(cover, &kOwnTrackKey, uri, OBJC_ASSOCIATION_COPY_NONATOMIC);
        // Seed synchronously from the live player artwork when it matches the current track so it never pops in late.
        NSString *npURI = nil;
        UIImage *syncCover = SGRNowPlayingArtwork(&npURI, NULL);
        if (syncCover && npURI.length && [npURI isEqualToString:uri]) {
            cover.image = syncCover;
            cover.hidden = NO;
        }
        SGShownTrackArtwork(track, ^(UIImage *image) {
            if (![objc_getAssociatedObject(cover, &kOwnTrackKey) isEqualToString:uri]) return;
            if (image) {
                cover.image = image;
                cover.hidden = NO;
            } else if (!cover.image) {
                cover.hidden = YES;
            }
        });
    } else {
        objc_setAssociatedObject(you.cover, &kOwnTrackKey, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
    }
    you.listening = NO;
    you.name.text = SGL(@"Activity");
    you.detail.attributedText = nil;
    you.detail.text = sharing == 1 ? SGL(@"On") : sharing == 0 ? SGL(@"Off") : @"";
    you.detail.textColor = sharing == 1 ? spotifyGreen() : [UIColor colorWithWhite:1 alpha:0.6];
    [you setNeedsLayout];
    you.accessibilityLabel = sharing < 0 ? SGL(@"Your activity") : [NSString stringWithFormat:SGL(@"Your activity, %@"), you.detail.text];
    __weak SGRHomeFriendsPopover *weakSelf = self;
    you.tapped = ^{
        [weakSelf dismiss];
        openURI(@"spotify:listening-activity:settings");
    };
    you.frame = CGRectMake(x, 0, kItemWidth, itemHeight());
    x += kItemWidth + kItemGap;

    BOOL othersHidden = settingState(@selector(isViewOthersListeningActivityEnabled)) == 0;
    BOOL waiting = sg_friendsStatus < 0 || (sg_friendsFetching && !sg_friends);
    if (othersHidden || (!waiting && !sg_friends.count && sg_friendsStatus != 200)) {
        self.hint.hidden = NO;
        self.hint.text = othersHidden ? SGL(@"Friends' activity is off. Turn it on in sharing settings.")
                                      : SGL(@"Couldn't load your friends' activity.");
        self.hint.frame = CGRectMake(x, 4, 200, kItemFace);
        x += 200 + kItemGap;
    } else {
        self.hint.hidden = YES;
    }
    if (waiting && !othersHidden) {
        CGFloat avail = MAX(0, self.carousel.bounds.size.width - x - 14);
        NSUInteger slots = MAX((NSUInteger)3, (NSUInteger)floor((avail + kItemGap) / (kItemWidth + kItemGap)));
        CGFloat skWidth = (CGFloat)slots * kItemWidth + (CGFloat)(slots > 0 ? slots - 1 : 0) * kItemGap;
        CGRect skFrame = CGRectMake(x, 0, skWidth, itemHeight());
        NSString *key = [NSString stringWithFormat:@"%.0fx%.0f-%lu", skWidth, skFrame.size.height, (unsigned long)slots];
        self.skeleton.hidden = NO;
        if (!CGRectEqualToRect(self.skeleton.frame, skFrame)) self.skeleton.frame = skFrame;
        if (!self.skeleton.drawn || ![key isEqualToString:self.skeletonKey]) {
            [self.skeleton clear];
            self.skeletonKey = key;
            [self.skeleton addFriendSlotsFromX:0
                                         count:slots
                                     itemWidth:kItemWidth
                                           gap:kItemGap
                                      ringSize:kItemRing
                                      faceSize:kItemFace];
        }
        x += skWidth + kItemGap;
    } else {
        self.skeleton.hidden = YES;
    }

    if (!othersHidden) {
        for (SGFriendActivityItem *friend in sg_friends) {
            SGRHomeFriendsItem *item = [self itemAt:index++];
            loadPicture(item.face, friend.userImageURL);
            item.face.alpha = 1;
            BOOL now = friend.listeningNow;
            item.ring.hidden = !now;
            item.ring.layer.borderColor = spotifyGreen().CGColor;
            item.cover.hidden = !friend.trackImageURL.length;
            loadPicture(item.cover, friend.trackImageURL);
            item.name.text = friend.userName;
            NSString *track = friend.trackName ?: @"";
            item.listening = now;
            item.detail.attributedText = nil;
            if (now) {
                item.detail.text = track;
                item.detail.textColor = spotifyGreen();
            } else {
                NSString *ago = [friend relativeTimeText];
                item.detail.text = ago.length ? trackAndAgo(track, ago, item.detail.font, kItemWidth) : track;
                item.detail.textColor = [UIColor colorWithWhite:1 alpha:0.6];
            }
            [item setNeedsLayout];
            item.accessibilityLabel = [NSString stringWithFormat:@"%@, %@%@", friend.userName, now ? SGL(@"listening now, ") : @"", track];
            NSString *user = [friend.userURI hasPrefix:@"spotify:user:"] ? [friend.userURI substringFromIndex:13] : friend.userURI;
            item.tapped = ^{
                SGLog(@"redesign home: friends, the activity sheet of %@", user);
                openURI([@"spotify:listening-activity:details:" stringByAppendingString:user ?: @""]);
            };
            item.frame = CGRectMake(x, 0, kItemWidth, itemHeight());
            x += kItemWidth + kItemGap;
        }
    }

    SGRHomeFriendsItem *invite = [self itemAt:index++];
    objc_setAssociatedObject(invite.face, &kPictureURLKey, nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
    UIImageSymbolConfiguration *plus = [UIImageSymbolConfiguration configurationWithPointSize:24 weight:UIImageSymbolWeightRegular];
    invite.face.image = [UIImage systemImageNamed:@"plus" withConfiguration:plus];
    invite.face.contentMode = UIViewContentModeCenter;
    invite.face.alpha = 1;
    invite.ring.hidden = YES;
    invite.cover.hidden = YES;
    invite.listening = NO;
    invite.name.text = SGL(@"Invite friends");
    invite.detail.attributedText = nil;
    invite.detail.text = @"";
    [invite setNeedsLayout];
    invite.accessibilityLabel = SGL(@"Invite friends");
    invite.tapped = ^{
        [weakSelf dismiss];
        openURI(@"spotify:chat-add-friends");
    };
    invite.frame = CGRectMake(x, 0, kItemWidth, itemHeight());
    x += kItemWidth + 14;

    // A face that was the invite before keeps none of its centering.
    for (UIView *sub in self.carousel.subviews) {
        if (![sub isKindOfClass:SGRHomeFriendsItem.class]) continue;
        SGRHomeFriendsItem *item = (SGRHomeFriendsItem *)sub;
        if (item != invite) item.face.contentMode = UIViewContentModeScaleAspectFill;
    }
    // Items past the last one in use go.
    NSUInteger seen = 0;
    for (UIView *sub in [self.carousel.subviews copy]) {
        if ([sub isKindOfClass:SGRHomeFriendsItem.class] && seen++ >= index) {
            [((SGRHomeFriendsItem *)sub).bars stop];
            [sub removeFromSuperview];
        }
    }
    self.carousel.contentSize = CGSizeMake(x, itemHeight());
}

- (void)friendsChanged {
    [self setNeedsLayout];
}
@end

@implementation SGRHomeFriendsWatch
- (void)didMoveToWindow {
    [super didMoveToWindow];
    if (!self.window) [self.popover dismiss];
}
@end

static void openPopover(UIView *anchor, UIView *face) {
    UIWindow *window = anchor.window;
    if (!window || sg_popover) return;
    SGRHomeFriendsPopover *popover = [[SGRHomeFriendsPopover alloc] initWithFrame:window.bounds];
    popover.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    popover.anchor = anchor;
    popover.face = face;
    SGRHomeFriendsWatch *watch = [[SGRHomeFriendsWatch alloc] initWithFrame:CGRectZero];
    watch.userInteractionEnabled = NO;
    watch.isAccessibilityElement = NO;
    watch.popover = popover;
    popover.watch = watch;
    [anchor addSubview:watch];
    [window addSubview:popover];
    [window addGestureRecognizer:popover.outsideTap];
    [window addGestureRecognizer:popover.outsidePan];
    sg_popover = popover;
    // Posted on the main thread only (refreshFriends' completion), so no queue is needed.
    [NSNotificationCenter.defaultCenter addObserver:popover selector:@selector(friendsChanged) name:SGRHomeFriendsChanged object:nil];
    [popover layoutIfNeeded];
    [popover showPanel:NO];
    popover.panel.transform = CGAffineTransformMakeScale(0.94, 0.94);
    [UIView animateWithDuration:0.3 delay:0 usingSpringWithDamping:0.82 initialSpringVelocity:0 options:0 animations:^{
        [popover showPanel:YES];
        popover.panel.transform = CGAffineTransformIdentity;
    } completion:nil];
    UIAccessibilityPostNotification(UIAccessibilityScreenChangedNotification, popover.carousel);
    refreshFriends(YES);
}

#pragma mark - on the avatar

// Over Spotify's avatar, so its tap opens the popover instead of the side drawer (the drawer is the popover's last row).
@interface SGRHomeFriendsTarget : UIControl
@property (nonatomic, weak) UIView *face;
@end
@implementation SGRHomeFriendsTarget
- (BOOL)accessibilityActivate {
    [self sendActionsForControlEvents:UIControlEventTouchUpInside];
    return YES;
}
@end

static char kTargetKey, kBadgeKey, kHostFaceViewKey, kHostFaceRectKey, kHostRefreshKey, kFriendsRimKey, kFriendsRimHostKey;
static char kTabOverlayKey, kTabOverlayCircleKey;
static const CGFloat kFriendsRingWidth = 2, kFriendsRingGlow = 3;
static const CFTimeInterval kFriendsRingTurn = 2.2;
static NSHashTable<UIView *> *sg_friendsHosts;
static NSHashTable<UIView *> *sg_tabOverlays;

static void notifyFriendsHostsChanged(void);

static void refreshOwnAvatarViews(void) {
    refreshTabOverlays();
    SGRHomeFriendsPopover *popover = sg_popover;
    if (popover && !popover.closing) [popover setNeedsLayout];
}

static void ensureFriendsObserver(void) {
    // Posted on the main thread only (refreshFriends' completion).
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        [NSNotificationCenter.defaultCenter addObserverForName:SGRHomeFriendsChanged object:nil queue:nil usingBlock:^(NSNotification *n) {
            (void)n;
            notifyFriendsHostsChanged();
        }];
    });
}

void SGRHomeFriendsCaptureFace(UIView *face) {
    ensureOwnAvatarAccountObserver();
    if (!face) return;
    if (face.window || !sg_drawerFace) sg_drawerFace = face;
    watchFaceImageViewsIn(face, face, YES);
    adoptOwnAvatarFromFace(face, YES);
}

UIImage *SGRHomeFriendsOwnPicture(void) {
    ensureOwnAvatarAccountObserver();
    UIView *drawerFace = sg_drawerFace;
    if (!sg_ownAvatar && drawerFace) {
        watchFaceImageViewsIn(drawerFace, drawerFace, YES);
        adoptOwnAvatarFromFace(drawerFace, YES);
    }
    return sg_ownAvatar;
}

void SGRHomeFriendsToggleFromView(UIView *anchor) {
    if (sg_popover && !sg_popover.closing) {
        [sg_popover dismiss];
        return;
    }
    if (CACurrentMediaTime() - sg_popoverClosedAt < 0.2) return;
    UIView *drawerFace = sg_drawerFace;
    if (!sg_friendsOn) {
        if (drawerFace) activateDrawerFace(drawerFace);
        return;
    }
    if (!anchor.window) return;
    openPopover(anchor, drawerFace);
}

@interface SGRHomeFriendsTabOverlay : UIView
@property (nonatomic, strong) UIImageView *avatar;
@property (nonatomic, strong) UIView *ringHost;
@property (nonatomic, strong) SGRHomeFriendsBadge *badge;
@end

@implementation SGRHomeFriendsTabOverlay
- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.userInteractionEnabled = NO;
    self.isAccessibilityElement = NO;
    self.accessibilityElementsHidden = YES;
    self.clipsToBounds = NO;
    _ringHost = [UIView new];
    _ringHost.userInteractionEnabled = NO;
    _ringHost.clipsToBounds = NO;
    [self addSubview:_ringHost];
    _avatar = [UIImageView new];
    _avatar.userInteractionEnabled = NO;
    [self addSubview:_avatar];
    _badge = [SGRHomeFriendsBadge new];
    _badge.layer.zPosition = 102;
    [self addSubview:_badge];
    return self;
}
@end

static CGFloat tabAvatarCenterY(UIView *container, CGFloat avatarSize, BOOL isCircle) {
    CGRect bounds = container.bounds;
    if (isCircle) return CGRectGetMidY(bounds);
    __block CGFloat labelTop = CGFLOAT_MAX;
    SGForEachView(container, ^(UIView *v) {
        if (![v isKindOfClass:UILabel.class] || v.hidden || v.alpha <= 0.01) return;
        for (UIView *up = v.superview; up && up != container; up = up.superview) {
            if ([up isKindOfClass:SGRHomeFriendsTabOverlay.class]) return;
        }
        UILabel *label = (UILabel *)v;
        if (!label.text.length) return;
        CGRect f = [container convertRect:label.bounds fromView:label];
        if (CGRectGetMinY(f) > CGRectGetMidY(bounds) * 0.8 && CGRectGetMinY(f) < labelTop) {
            labelTop = CGRectGetMinY(f);
        }
    });
    if (labelTop < CGFLOAT_MAX) {
        CGFloat topSpace = MAX(0, labelTop - 2);
        return MAX(avatarSize / 2 + 2, topSpace / 2);
    }
    return CGRectGetMidY(bounds);
}

void SGRHomeFriendsLayoutTabOverlay(UIView *buttonOrPlatter, BOOL isCircle) {
    if (!buttonOrPlatter) return;
    if (!sg_tabOverlays) sg_tabOverlays = [NSHashTable weakObjectsHashTable];
    [sg_tabOverlays addObject:buttonOrPlatter];
    objc_setAssociatedObject(buttonOrPlatter, &kTabOverlayCircleKey, @(isCircle), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    ensureFriendsObserver();
    ensureOwnAvatarAccountObserver();
    UIView *drawerFace = sg_drawerFace;
    if (!sg_ownAvatar && drawerFace) {
        watchFaceImageViewsIn(drawerFace, drawerFace, YES);
        adoptOwnAvatarFromFace(drawerFace, NO);
    }

    SGRHomeFriendsTabOverlay *overlay = objc_getAssociatedObject(buttonOrPlatter, &kTabOverlayKey);
    if (!overlay) {
        overlay = [SGRHomeFriendsTabOverlay new];
        objc_setAssociatedObject(buttonOrPlatter, &kTabOverlayKey, overlay, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    if (overlay.superview != buttonOrPlatter) [buttonOrPlatter addSubview:overlay];
    [buttonOrPlatter bringSubviewToFront:overlay];
    overlay.hidden = NO;
    CGRect bounds = buttonOrPlatter.bounds;
    if (!CGRectEqualToRect(overlay.frame, bounds)) overlay.frame = bounds;
    if (bounds.size.width < 1 || bounds.size.height < 1) return;

    CGFloat avatarSize = isCircle ? 30 : 24;
    CGFloat centerX = CGRectGetMidX(bounds);
    CGFloat centerY = tabAvatarCenterY(buttonOrPlatter, avatarSize, isCircle);
    CGRect avatarFrame = CGRectMake(round(centerX - avatarSize / 2), round(centerY - avatarSize / 2), avatarSize, avatarSize);
    overlay.avatar.frame = avatarFrame;
    if (sg_ownAvatar) {
        if (overlay.avatar.image != sg_ownAvatar) overlay.avatar.image = sg_ownAvatar;
        overlay.avatar.contentMode = UIViewContentModeScaleAspectFill;
        overlay.avatar.layer.cornerRadius = avatarSize / 2;
        overlay.avatar.clipsToBounds = YES;
        overlay.avatar.tintColor = nil;
    } else {
        UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:avatarSize weight:UIImageSymbolWeightRegular];
        UIImage *fallback = [[UIImage systemImageNamed:@"person.crop.circle.fill" withConfiguration:cfg]
            imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        overlay.avatar.image = fallback;
        overlay.avatar.contentMode = UIViewContentModeScaleAspectFit;
        overlay.avatar.layer.cornerRadius = 0;
        overlay.avatar.clipsToBounds = NO;
        overlay.avatar.tintColor = UIColor.whiteColor;
    }

    NSArray *live = (sg_friendsOn && settingState(@selector(isViewOthersListeningActivityEnabled)) != 0) ? liveFriends() : @[];
    CGFloat wide = [overlay.badge showFriends:live];
    if (wide > 0) {
        CGFloat badgeX = CGRectGetMaxX(avatarFrame) + 4 - wide;
        CGFloat minX = isCircle ? 0 : -4;
        CGFloat maxX = (isCircle ? bounds.size.width : bounds.size.width + 4) - wide;
        if (maxX >= minX) badgeX = MIN(MAX(badgeX, minX), maxX);
        CGFloat badgeY = CGRectGetMaxY(avatarFrame) + 3 - kBadgeFace;
        if (badgeY + kBadgeFace > bounds.size.height) badgeY = bounds.size.height - kBadgeFace;
        overlay.badge.frame = CGRectMake(round(badgeX), round(badgeY), wide, kBadgeFace);
        overlay.badge.hidden = NO;
        [overlay bringSubviewToFront:overlay.badge];
    } else {
        overlay.badge.hidden = YES;
    }

    if (sg_friendsOn) {
        if (isCircle) {
            SGRHomeFriendsLayoutRing(overlay.ringHost, CGSizeZero, 0);
            SGRHomeFriendsLayoutRing(buttonOrPlatter, bounds.size, 1);
        } else {
            SGRHomeFriendsLayoutRing(buttonOrPlatter, CGSizeZero, 0);
            CGFloat ringSize = avatarSize + 6;
            overlay.ringHost.frame = CGRectMake(round(centerX - ringSize / 2), round(centerY - ringSize / 2), ringSize, ringSize);
            SGRHomeFriendsLayoutRing(overlay.ringHost, overlay.ringHost.bounds.size, 1);
        }
        refreshFriends(NO);
    } else {
        SGRHomeFriendsLayoutRing(buttonOrPlatter, CGSizeZero, 0);
        SGRHomeFriendsLayoutRing(overlay.ringHost, CGSizeZero, 0);
    }
}

void SGRHomeFriendsClearTabOverlay(UIView *buttonOrPlatter) {
    if (!buttonOrPlatter) return;
    SGRHomeFriendsTabOverlay *overlay = objc_getAssociatedObject(buttonOrPlatter, &kTabOverlayKey);
    if (overlay) {
        SGRHomeFriendsLayoutRing(overlay.ringHost, CGSizeZero, 0);
        overlay.hidden = YES;
        [overlay removeFromSuperview];
    }
    SGRHomeFriendsLayoutRing(buttonOrPlatter, CGSizeZero, 0);
    [sg_tabOverlays removeObject:buttonOrPlatter];
}

static void refreshTabOverlays(void) {
    for (UIView *v in sg_tabOverlays.allObjects) {
        if (!v.window || v.hidden) continue;
        BOOL isCircle = [objc_getAssociatedObject(v, &kTabOverlayCircleKey) boolValue];
        SGRHomeFriendsLayoutTabOverlay(v, isCircle);
    }
}

static void turnFriendsRing(CALayer *ring, BOOL turns) {
    CALayer *colors = ring.sublayers.firstObject;
    if (!turns) {
        [colors removeAnimationForKey:@"turn"];
        return;
    }
    if ([colors animationForKey:@"turn"]) return;
    CABasicAnimation *spin = [CABasicAnimation animationWithKeyPath:@"transform.rotation.z"];
    spin.fromValue = @0;
    spin.toValue = @(M_PI * 2);
    spin.duration = kFriendsRingTurn;
    spin.repeatCount = HUGE_VALF;
    spin.removedOnCompletion = NO;
    [colors addAnimation:spin forKey:@"turn"];
}

void SGRHomeFriendsLayoutRing(UIView *holder, CGSize size, CGFloat opacity) {
    if (!sg_friendsOn || !holder) return;
    NSNumber *prevOpacity = objc_getAssociatedObject(holder, &kFriendsRimHostKey);
    if (!prevOpacity || fabs(prevOpacity.doubleValue - opacity) >= 0.001) {
        objc_setAssociatedObject(holder, &kFriendsRimHostKey, @(opacity), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    CALayer *ring = objc_getAssociatedObject(holder, &kFriendsRimKey);
    BOOL active = SGRHomeFriendsListening() > 0 && size.width > 1 && size.height > 1;
    if (!active) {
        turnFriendsRing(ring, NO);
        ring.hidden = YES;
        return;
    }
    CAGradientLayer *colors;
    if (!ring) {
        ring = [CALayer layer];
        colors = [CAGradientLayer layer];
        colors.type = kCAGradientLayerConic;
        colors.startPoint = CGPointMake(0.5, 0.5);
        colors.endPoint = CGPointMake(0.5, 0);
        UIColor *green = spotifyGreen();
        UIColor *mint = [UIColor colorWithRed:0x7C / 255.0 green:1 blue:0xA8 / 255.0 alpha:1];
        UIColor *clear = [green colorWithAlphaComponent:0];
        colors.colors = @[(id)clear.CGColor, (id)clear.CGColor, (id)[green colorWithAlphaComponent:0.4].CGColor,
                          (id)green.CGColor, (id)mint.CGColor, (id)UIColor.whiteColor.CGColor, (id)clear.CGColor];
        colors.locations = @[@0, @0.45, @0.72, @0.88, @0.96, @0.98, @1];
        [ring addSublayer:colors];
        CAShapeLayer *outline = [CAShapeLayer layer];
        outline.fillColor = nil;
        outline.strokeColor = UIColor.whiteColor.CGColor;
        outline.lineWidth = kFriendsRingWidth;
        outline.shadowOpacity = 0.8;
        outline.shadowRadius = kFriendsRingGlow;
        outline.shadowOffset = CGSizeZero;
        ring.mask = outline;
        ring.zPosition = 101;
        objc_setAssociatedObject(holder, &kFriendsRimKey, ring, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    colors = (CAGradientLayer *)ring.sublayers.firstObject;
    if (ring.superlayer != holder.layer) [holder.layer addSublayer:ring];
    CGRect bounds = (CGRect){CGPointZero, size};
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    ring.hidden = NO;
    ring.opacity = (float)opacity;
    if (!CGRectEqualToRect(ring.frame, bounds)) {
        ring.frame = bounds;
        CGFloat side = hypot(size.width, size.height);
        colors.bounds = CGRectMake(0, 0, side, side);
        colors.position = CGPointMake(size.width / 2, size.height / 2);
        CAShapeLayer *outline = (CAShapeLayer *)ring.mask;
        outline.frame = bounds;
        CGRect line = CGRectInset(bounds, kFriendsRingWidth / 2, kFriendsRingWidth / 2);
        outline.path = [UIBezierPath bezierPathWithRoundedRect:line cornerRadius:line.size.height / 2].CGPath;
    }
    [CATransaction commit];
    turnFriendsRing(ring, opacity > 0.01f);
}

void SGRHomeFriendsRegisterRefresh(UIView *host, dispatch_block_t refresh) {
    if (!host) return;
    objc_setAssociatedObject(host, &kHostRefreshKey, [refresh copy], OBJC_ASSOCIATION_COPY_NONATOMIC);
}

BOOL SGRHomeFriendsOn(void) {
    return sg_friendsOn;
}

static void notifyFriendsHostsChanged(void) {
    for (UIView *h in sg_friendsHosts.allObjects) {
        if (!h.window) continue;
        NSHashTable<UIView *> *weakFace = objc_getAssociatedObject(h, &kHostFaceViewKey);
        UIView *faceView = weakFace.anyObject;
        NSValue *faceRect = objc_getAssociatedObject(h, &kHostFaceRectKey);
        if (faceView && faceRect) SGRHomeFriendsLayout(h, faceRect.CGRectValue, faceView);
        NSNumber *rimOpacity = objc_getAssociatedObject(h, &kFriendsRimHostKey);
        if (rimOpacity) SGRHomeFriendsLayoutRing(h, h.bounds.size, rimOpacity.doubleValue);
        dispatch_block_t refresh = objc_getAssociatedObject(h, &kHostRefreshKey);
        if (refresh) refresh();
    }
    refreshTabOverlays();
    // The capsule's green ring (HomeHeader.x) comes and goes with the friends listening now.
    SGRHomeHeaderRefresh();
}

void SGRHomeFriendsLayout(UIView *host, CGRect face, UIView *faceView) {
    if (!sg_friendsOn || !host) return;
    if (!sg_friendsHosts) sg_friendsHosts = [NSHashTable weakObjectsHashTable];
    [sg_friendsHosts addObject:host];

    SGRHomeFriendsTarget *target = objc_getAssociatedObject(host, &kTargetKey);
    SGRHomeFriendsBadge *badge = objc_getAssociatedObject(host, &kBadgeKey);
    if (!target) {
        target = [SGRHomeFriendsTarget new];
        target.isAccessibilityElement = YES;
        target.accessibilityTraits = UIAccessibilityTraitButton;
        target.accessibilityLabel = SGL(@"Friends' activity");
        __weak SGRHomeFriendsTarget *weakTarget = target;
        [target addAction:[UIAction actionWithHandler:^(UIAction *a) {
            SGRHomeFriendsTarget *strong = weakTarget;
            if (strong) openPopover(strong.superview, strong.face);
        }] forControlEvents:UIControlEventTouchUpInside];
        objc_setAssociatedObject(host, &kTargetKey, target, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        badge = [SGRHomeFriendsBadge new];
        objc_setAssociatedObject(host, &kBadgeKey, badge, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        ensureFriendsObserver();
    }
    if (target.superview != host) [host addSubview:target];
    if (badge.superview != host) [host addSubview:badge];
    // Keep badge and target above the revolving comet ring (zPosition = 101) when sharing a host capsule.
    if (badge.layer.zPosition != 102) badge.layer.zPosition = 102;
    if (target.layer.zPosition != 103) target.layer.zPosition = 103;

    NSHashTable<UIView *> *faceHolder = objc_getAssociatedObject(host, &kHostFaceViewKey);
    if (!faceHolder) {
        faceHolder = [NSHashTable weakObjectsHashTable];
        objc_setAssociatedObject(host, &kHostFaceViewKey, faceHolder, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    [faceHolder removeAllObjects];
    if (faceView) [faceHolder addObject:faceView];
    objc_setAssociatedObject(host, &kHostFaceRectKey, [NSValue valueWithCGRect:face], OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    target.face = faceView;
    target.hidden = !faceView;
    badge.hidden = !faceView;
    if (!faceView) return;
    SGRHomeFriendsCaptureFace(faceView);
    // Spotify's own green pulse round the avatar gives way to the capsule's turning segment. By alpha:
    // FriendsActivityGating.x hides and shows the container itself as the feed goes.
    SGForEachView(faceView, ^(UIView *v) {
        if (v.alpha != 0 && [NSStringFromClass(v.class) containsString:@"PulseContainerView"]) v.alpha = 0;
    });
    target.frame = CGRectInset(face, -6, -5);
    NSArray *live = settingState(@selector(isViewOthersListeningActivityEnabled)) == 0 ? @[] : liveFriends();
    CGFloat wide = [badge showFriends:live];
    BOOL onLeft = NO;
    if (host.bounds.size.width > 0) {
        CGFloat dx = CGRectGetMidX(face) - CGRectGetMidX(host.bounds);
        onLeft = fabs(dx) < 1
            ? (host.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft)
            : (dx < 0);
    }
    CGFloat badgeX = onLeft ? CGRectGetMinX(face) - 9 : CGRectGetMaxX(face) + 9 - wide;
    if (wide > 0) {
        if (host.bounds.size.width >= wide) {
            badgeX = MIN(MAX(badgeX, 0), host.bounds.size.width - wide);
        }
        if (host.window) {
            CGRect winInHost = [host.window convertRect:CGRectInset(host.window.bounds, 4, 0) toView:host];
            if (winInHost.size.width >= wide) {
                badgeX = MIN(MAX(badgeX, CGRectGetMinX(winInHost)), CGRectGetMaxX(winInHost) - wide);
            }
        }
    }
    badge.frame = CGRectMake(badgeX, CGRectGetMaxY(face) + 6 - kBadgeFace, MAX(wide, 1), kBadgeFace);
    badge.hidden = wide <= 0;
    target.accessibilityValue = live.count ? [NSString stringWithFormat:SGL(@"%lu listening now"), (unsigned long)live.count] : nil;
    [host bringSubviewToFront:badge];
    // The filter's menu fades the avatar out of the capsule; the faces on it go with it.
    SGRGlassGroupFollow(faceView, badge);
    refreshFriends(NO);
}

#pragma mark - a friend's sheet

// Jam's row in Spotify's sheet of a friend ("Listen together, from anywhere" and Join Jam) stood 58pt tall for a 31pt
// button: its Encore stack holds a bare UIView spacer between the line and the button, 87x58 (mark 16, 4 Dec 2026),
// with ~14pt of air above and below the button. What makes the spacer 58 tall is not in the tree; a height constraint
// of its own above 40 is brought down to the button's, and once a launch the constraints there are logged
// ([diag:friendsheet]) to prove it or show what does it.
static void tightenJam(UIView *root) {
    __block UIView *jam = nil;
    SGForEachView(root, ^(UIView *v) {
        NSString *name = NSStringFromClass(v.class);
        if (!jam && [name containsString:@"Jam_"] && [name containsString:@"ListeningActivityDetailsElementProps"]) jam = v;
    });
    if (!jam) return;
    __block UIView *spacer = nil, *button = nil;
    SGForEachView(jam, ^(UIView *v) {
        if (!spacer && v.class == UIView.class && !v.subviews.count && v.bounds.size.height > 40) spacer = v;
    });
    if (!spacer) return;
    // Join Jam: a control beside the spacer, never one that holds it (the row itself), whose height would only grow it.
    SGForEachView(jam, ^(UIView *v) {
        if (!button && [v isKindOfClass:UIControl.class] && ![spacer isDescendantOfView:v]) button = v;
    });
    CGFloat want = MIN(40, button ? MAX(31, ceil(button.bounds.size.height)) : 31);
    NSMutableArray<NSLayoutConstraint *> *mine = [NSMutableArray array];
    for (UIView *holder = spacer; holder && holder != jam.superview; holder = holder.superview) {
        for (NSLayoutConstraint *c in holder.constraints) {
            BOOL height = (c.firstItem == spacer && c.firstAttribute == NSLayoutAttributeHeight && !c.secondItem) ||
                          (c.secondItem == spacer && c.secondAttribute == NSLayoutAttributeHeight && !c.firstItem);
            if (c.firstItem == spacer || c.secondItem == spacer) [mine addObject:c];
            if (height && c.constant > 40 && want < c.constant) c.constant = want;
        }
    }
    static BOOL logged;
    if (!logged) {
        logged = YES;
        NSMutableArray<NSString *> *lines = [NSMutableArray array];
        for (NSLayoutConstraint *c in mine) [lines addObject:c.description];
        SGLog(@"[diag:friendsheet] jam %@ spacer %@ intrinsic %@ hugging %.0f/%.0f, stack %@ %@, constraints on the spacer: %@",
              NSStringFromCGRect(jam.frame), NSStringFromCGRect(spacer.frame), NSStringFromCGSize(spacer.intrinsicContentSize),
              [spacer contentHuggingPriorityForAxis:UILayoutConstraintAxisVertical],
              [spacer contentCompressionResistancePriorityForAxis:UILayoutConstraintAxisVertical],
              NSStringFromClass(spacer.superview.class), NSStringFromCGRect(spacer.superview.frame),
              lines.count ? [lines componentsJoinedByString:@" | "] : @"none");
    }
}

// The reactions row and Go to chat stayed with the chat flags off (mark 18, 4 Dec 2026), where the reply field went:
// they are not drawn from those flags. Spotify's chat does not work here, so they are put out of sight and reach by
// alpha (hidden crashes in Encore's stacks): the reactions row, and below the stack that holds it the view of Go to
// chat. Their room stays; once a launch, the stack's class is logged to see whether it can be given back.
static BOOL isBottomAttr(NSLayoutAttribute attr) {
    return attr == NSLayoutAttributeBottom || attr == NSLayoutAttributeBottomMargin;
}

static BOOL isBottomTarget(id item, UIView *parent) {
    return item == parent || item == parent.safeAreaLayoutGuide || item == parent.layoutMarginsGuide;
}

static BOOL releaseBottomConstraints(UIView *root, UIView *reactions) {
    if (!root || !reactions) return NO;
    BOOL released = NO;
    // Walk up from reactions to root, releasing bottom-pinning constraints on the root stack/wrappers
    // so the hidden (alpha = 0) chat row can overflow cleanly off the clipped bottom instead of crushing the card.
    for (UIView *child = reactions; child && child != root; child = child.superview) {
        UIView *parent = child.superview;
        if (!parent) break;
        BOOL isStackOrWrapper = SGClassNamed(child.class, @"StackView") || parent == root;
        if (!isStackOrWrapper) continue;
        for (NSLayoutConstraint *c in [parent.constraints copy]) {
            if (!c.active) continue;
            BOOL matchesFirst = (c.firstItem == child && isBottomAttr(c.firstAttribute) && isBottomTarget(c.secondItem, parent) && isBottomAttr(c.secondAttribute));
            BOOL matchesSecond = (c.secondItem == child && isBottomAttr(c.secondAttribute) && isBottomTarget(c.firstItem, parent) && isBottomAttr(c.firstAttribute));
            if (matchesFirst || matchesSecond) {
                c.active = NO;
                released = YES;
            }
        }
        if (released) {
            parent.clipsToBounds = YES;
            if (!root.clipsToBounds) root.clipsToBounds = YES;
        }
    }
    return released;
}

static CGFloat hideChat(UIView *root, UIView **outReactions) {
    __block UIView *reactions = nil;
    SGForEachView(root, ^(UIView *v) {
        if (!reactions && [NSStringFromClass(v.class) containsString:@"ReactionRowElement"]) reactions = v;
    });
    if (outReactions) *outReactions = reactions;
    if (!reactions) return 0;
    NSMutableArray<UIView *> *gone = [NSMutableArray arrayWithObject:reactions];
    UIView *inner = reactions.superview, *outer = inner.superview;
    if (!inner || !outer || reactions.bounds.size.height < 1 || CGRectGetHeight(inner.frame) < 1) return 0;
    for (UIView *v in outer.subviews) {
        // A plain view with a label and nothing to tap or of Jam's in it: Go to chat, never Jam's row.
        if (v == inner || v.class != UIView.class || CGRectGetMinY(v.frame) < CGRectGetMaxY(inner.frame) - 1) continue;
        __block BOOL label = NO, other = NO;
        SGForEachView(v, ^(UIView *part) {
            if ([part isKindOfClass:UILabel.class]) label = YES;
            if ([part isKindOfClass:UIControl.class] || [NSStringFromClass(part.class) containsString:@"Jam"]) other = YES;
        });
        if (label && !other) [gone addObject:v];
    }
    CGFloat height = 0;
    for (UIView *v in gone) {
        height += v.bounds.size.height;
        if (v.alpha != 0) v.alpha = 0;
        if (v.userInteractionEnabled) v.userInteractionEnabled = NO;
        v.accessibilityElementsHidden = YES;
    }
    static BOOL logged;
    if (!logged) {
        logged = YES;
        SGLog(@"[diag:friendsheet] chat out of sight: %lu views, reactions %@ in %@ < %@, outer %@ < %@",
              (unsigned long)gone.count, NSStringFromCGRect(reactions.frame), NSStringFromClass(inner.class),
              NSStringFromClass(inner.superclass), NSStringFromClass(outer.class), NSStringFromClass(outer.superclass));
    }
    return height;
}

// The sheet is as tall as its content, and the rows out of sight kept their room at its foot, an empty band (mark 18's
// tree: 69pt of reactions and 73pt of Go to chat in a 431pt sheet). Encore's stacks crash on hidden, so the rows
// stay; only shrink after releasing the bottom-pinning constraint so the track card is never crushed.
static void shrinkSheet(UIViewController *controller, UIView *reactions, CGFloat removed) {
    static NSString *const kDetent = @"spotifyglass.friendsheet";
    if (removed < 1) return;
    UIViewController *top = controller;
    while (top.parentViewController) top = top.parentViewController;
    UISheetPresentationController *sheet = top.presentingViewController ? top.sheetPresentationController : nil;
    UISheetPresentationControllerDetent *base = sheet.detents.firstObject;
    if (!base || [base.identifier isEqualToString:kDetent] || sheet.detents.count != 1) return;
    UIView *root = controller.viewIfLoaded;
    __block UIView *activity = nil;
    SGForEachView(root, ^(UIView *v) {
        if (!activity && [NSStringFromClass(v.class) containsString:@"UserActivityExtendedElement"]) activity = v;
    });
    if (activity && activity.bounds.size.height < 100) return;

    static char kReleasedKey;
    BOOL released = [objc_getAssociatedObject(sheet, &kReleasedKey) boolValue];
    if (!released) {
        released = releaseBottomConstraints(root, reactions);
        if (released) {
            objc_setAssociatedObject(sheet, &kReleasedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        } else {
            static BOOL loggedSkip;
            if (!loggedSkip) {
                loggedSkip = YES;
                SGLog(@"[diag:friendsheet] skip shrink: no bottom constraint found to release (removed %.0f)", removed);
            }
            return;
        }
    }
    // Spotify setting its detents again on every layout would have the two swap each pass: a few times a sheet, no more.
    static char kAppliedKey;
    NSInteger applied = [objc_getAssociatedObject(sheet, &kAppliedKey) integerValue];
    if (applied >= 3) return;
    objc_setAssociatedObject(sheet, &kAppliedKey, @(applied + 1), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UISheetPresentationControllerDetent *shorter =
        [UISheetPresentationControllerDetent customDetentWithIdentifier:kDetent
                                                                resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> context) {
        CGFloat full = [base resolvedValueInContext:context];
        return full > removed + 120 ? full - removed : full;
    }];
    [sheet animateChanges:^{
        sheet.detents = @[shorter];
        sheet.selectedDetentIdentifier = kDetent;
    }];
    SGLog(@"[diag:friendsheet] sheet %.0f shorter, base %@", removed, base.identifier);
}

%group SGRFriendSheet
%hook _TtC50ListeningActivity_ListeningActivityDetailsPageImpl38ListeningActivityDetailsViewController
- (void)viewDidLayoutSubviews {
    %orig;
    UIView *view = ((UIViewController *)self).viewIfLoaded;
    if (!view.window) return;
    tightenJam(view);
    UIView *reactions = nil;
    CGFloat removed = hideChat(view, &reactions);
    shrinkSheet((UIViewController *)self, reactions, removed);
}
%end
%end

%ctor {
    if (!SGRedesignedUI() || !SGRHomeLook() || !SGFlag(SGKeyListeningActivity, NO)) return;
    sg_friendsOn = YES;
    ensureOwnAvatarAccountObserver();
    if (objc_getClass("_TtC50ListeningActivity_ListeningActivityDetailsPageImpl38ListeningActivityDetailsViewController")) %init(SGRFriendSheet);
    Class settings = objc_getClass("_TtC30ListeningActivity_SettingsImpl29ListeningActivitySettingsImpl");
    SEL enabled = @selector(isListeningActivityEnabled), others = @selector(isViewOthersListeningActivityEnabled);
    if (settings && class_getInstanceMethod(settings, enabled))
        MSHookMessageEx(settings, enabled, (IMP)capturedIsEnabled, (IMP *)&orig_isEnabled);
    if (settings && class_getInstanceMethod(settings, others))
        MSHookMessageEx(settings, others, (IMP)capturedIsViewOthers, (IMP *)&orig_isViewOthers);
    SGLog(@"redesign home: friends popover on, Spotify's settings %@ (sharing %d, others %d)", settings ? @"found" : @"missing",
          settings && class_getInstanceMethod(settings, enabled), settings && class_getInstanceMethod(settings, others));
    // The feed's own live state moves the badge too: a passive read of the feed Spotify makes (FriendsActivityGating.x).
    [NSNotificationCenter.defaultCenter addObserverForName:SGFriendsActivityLiveChangedNotification object:nil queue:nil
                                                usingBlock:^(NSNotification *n) {
        dispatch_async(dispatch_get_main_queue(), ^{ refreshFriends(YES); });
    }];
    // Preload friends shortly after launch and refresh on foreground resume.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        refreshFriends(NO);
    });
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:nil
                                                usingBlock:^(NSNotification *n) {
        (void)n;
        dispatch_async(dispatch_get_main_queue(), ^{
            refreshFriends(NO);
            if (sg_friends.count) prefetchFriendsPictures(sg_friends);
        });
    }];
}
