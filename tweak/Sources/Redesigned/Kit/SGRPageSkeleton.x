// Frame-0 push skeletons on SPNavigationController (issue #19).
//
// Spotify wraps album and playlist pages in Navigation_PageAPIIntegrationImpl.MusicAppPageHostingViewController
// -> Tome_PageTemplateImpl.LoadableTemplateViewController, which does not instantiate CreativeWorkTemplateView
// or FTPViewController until ~300-500 ms after the push starts and then crossfades the inner page in over
// ~300 ms. Mounting SGRFieldVeil + SGRSkeleton directly on the pushed host view during pushViewController:
// keeps the skeleton visible from frame 0 of the slide-in and opaque above the child crossfade until
// SGRArtworkField adopts it and performs the single-frame reveal.
#import "Core/SGCore.h"
#import "Shared/Navigation/Links.h"
#import "SGRField.h"
#import <objc/message.h>

static const CFTimeInterval kRecentNavAge = 0.45;
static BOOL sg_diagTapHasCover;
static CGSize sg_diagTapCoverSize;
static CFTimeInterval sg_diagTapAt;

static NSString *diagSafeURI(NSString *uri) {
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

static NSString *uriFromController(UIViewController *vc, int depth) {
    if (!vc || depth > 4) return nil;
    for (NSString *name in @[@"spt_pageURI", @"URI"]) {
        SEL selector = NSSelectorFromString(name);
        if (![vc respondsToSelector:selector]) continue;
        id value = ((id (*)(id, SEL))objc_msgSend)(vc, selector);
        NSString *uri = [value isKindOfClass:NSURL.class] ? ((NSURL *)value).absoluteString
                      : [value isKindOfClass:NSString.class] ? (NSString *)value : nil;
        if (uri.length) return uri;
    }
    for (UIViewController *child in vc.childViewControllers) {
        NSString *uri = uriFromController(child, depth + 1);
        if (uri.length) return uri;
    }
    return nil;
}

static NSString *stripQueryAndFragment(NSString *uri) {
    if (!uri.length) return nil;
    NSRange cut = [uri rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"?#"]];
    return cut.location == NSNotFound ? uri : [uri substringToIndex:cut.location];
}

static UIImage *coverFromTouchView(UIView *view) {
    UIImage *best = nil;
    CGFloat bestArea = 0;
    UIView *ancestor = view;
    for (int depth = 0; ancestor && depth < 6; depth++, ancestor = ancestor.superview) {
        if ([ancestor isKindOfClass:UIWindow.class] || [ancestor isKindOfClass:UICollectionView.class] || [ancestor isKindOfClass:UITableView.class]) break;
        __block UIImage *found = nil;
        __block CGFloat foundArea = 0;
        SGForEachView(ancestor, ^(UIView *v) {
            if (![v isKindOfClass:UIImageView.class]) return;
            UIImageView *iv = (UIImageView *)v;
            UIImage *img = iv.image;
            if (!img || !img.CGImage || iv.hidden || iv.alpha < 0.1) return;
            CGSize sz = iv.bounds.size;
            if (sz.width < 36 || sz.height < 36) return;
            CGFloat aspect = sz.width / sz.height;
            if (aspect < 0.7 || aspect > 1.4) return;
            CGFloat area = sz.width * sz.height;
            if (area > foundArea) {
                foundArea = area;
                found = img;
            }
        });
        if (found && foundArea > bestArea) {
            best = found;
            bestArea = foundArea;
            break;
        }
        if ([ancestor isKindOfClass:UICollectionViewCell.class] ||
            [ancestor isKindOfClass:UITableViewCell.class] ||
            [ancestor isKindOfClass:UIControl.class]) break;
    }
    return best;
}

%hook UIWindow
- (void)sendEvent:(UIEvent *)event {
    if (event.type == UIEventTypeTouches) {
        for (UITouch *touch in event.allTouches) {
            if (touch.phase == UITouchPhaseEnded && touch.tapCount > 0 && touch.view) {
                UIImage *cover = coverFromTouchView(touch.view);
                sg_diagTapHasCover = (cover != nil);
                sg_diagTapCoverSize = cover ? cover.size : CGSizeZero;
                sg_diagTapAt = CACurrentMediaTime();
                SGRFieldRecordTappedCover(cover);
                break;
            }
        }
    }
    %orig;
}
%end

%hook SPNavigationController
- (void)pushViewController:(UIViewController *)page animated:(BOOL)animated {
    %orig;
    if (!page) return;
    UIView *loaded = page.viewIfLoaded;
    if (loaded && SGRFieldExistsInSubtree(loaded)) return;
    NSString *uri = uriFromController(page, 0);
    BOOL fromController = (uri.length > 0);
    BOOL isHosting = SGClassNamed(page.class, @"MusicAppPageHostingViewController");
    NSString *clean = stripQueryAndFragment(uri);
    NSString *recent = (clean.length || isHosting) ? stripQueryAndFragment(SGConsumeRecentNavigatedURI(kRecentNavAge)) : nil;
    if (!clean.length) clean = recent;
    BOOL ran = clean.length ? SGRFieldRunPushSkeleton(page, clean, recent, ((UINavigationController *)self).view.bounds) : NO;
    if (clean.length || isHosting) {
        CFTimeInterval tapAge = sg_diagTapAt > 0 ? (CACurrentMediaTime() - sg_diagTapAt) : -1;
        SGLog(@"[DIAG:liked-veil] push uri=%@ nav=%@ src=%@ ran=%d tapCover=%d(%.0fx%.0f age=%.3fs)",
              diagSafeURI(clean), diagSafeURI(recent), fromController ? @"vc" : (clean.length ? @"recent" : @"none"),
              ran, sg_diagTapHasCover, sg_diagTapCoverSize.width, sg_diagTapCoverSize.height, tapAge);
    }
    if (!clean.length) return;
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
    SGRequireClasses(@[@"SPNavigationController"]);
}
