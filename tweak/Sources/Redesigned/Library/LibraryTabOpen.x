// Library redesign: a tab of the bar that opens Your Library filtered (Playlists, Playlists by You) shows no list
// but the filtered one (issue #18).
//
// Spotify opens such a page with the whole library and applies the filter itself a third of a second later: on a
// tap of Playlists by You the list held 207 items for ~350 ms, then two reloadData from a layout pass took it to 58
// (combined #7, 5 Dec 2026, [diag:library-reload]; the same in the native look). So the rows were built, torn down and
// built again, the wrong list on screen in between.
//
// From the tab's tap, the new page's list is held out of sight (its header and chips show at once), and it comes in
// when what it holds changes from the first set it was given: the filtered set is in. Driven by that, not a clock:
//   - in within 300 ms: the rows just come in, nothing drawn in between (a placeholder that short reads as a flash);
//   - later: a skeleton of the rows, the list's own row geometry (80pt rows, a 64pt thumbnail and two text bars), from
//     300 ms on, kept at least 300 ms once shown, then crossfaded to the rows;
//   - covers are not waited for: each keeps Spotify's placeholder and fills in by itself.
// A filter whose set is the whole library never changes the count: then a safety net brings the list in at 1.2 s,
// and says so in the log.
// A chip tapped on the page is not held: Spotify's two reloads come ~15 ms apart there, a swap with no gap to cover.
#import "Core/SGCore.h"
#import "Redesigned/Kit/SGRKit.h"
#import "Library.h"

static const CFTimeInterval kTapToList = 1.5;      // the page's list appears this soon after the tap, or it is not the tab's
static const CFTimeInterval kSkeletonAfter = 0.3;
static const CFTimeInterval kSkeletonAtLeast = 0.3;
static const CFTimeInterval kSafetyNet = 1.2;
static const CGFloat kThumb = 64, kThumbLeading = 16, kTextGap = 12;

static CFTimeInterval sg_tappedAt = -1;
static NSString *sg_tappedURI;

static __weak UICollectionView *sg_held;
static CFTimeInterval sg_heldAt, sg_skeletonAt;
static NSInteger sg_firstCount;
static UIView *sg_skeleton;
// Moves on with every hold and reveal, so a reveal scheduled for one hold never acts on, or blocks, another.
static NSUInteger sg_holdTurn;

void SGRLibraryTabOpening(NSString *uri) {
    if (![uri isEqualToString:@"spotify:playlists"] && ![uri isEqualToString:@"spotify:playlists:by-you"]) return;
    sg_tappedAt = CACurrentMediaTime();
    sg_tappedURI = uri;
}

static NSInteger itemsIn(UICollectionView *list) {
    NSInteger items = 0;
    for (NSInteger s = 0; s < list.numberOfSections; s++) items += [list numberOfItemsInSection:s];
    return items;
}

static void reveal(NSString *why) {
    sg_holdTurn++;
    UICollectionView *list = sg_held;
    sg_held = nil;
    UIView *skeleton = sg_skeleton;
    sg_skeleton = nil;
    CFTimeInterval now = CACurrentMediaTime();
    SGLog(@"redesign library: %@ list in after %.0f ms, %@%@", sg_tappedURI, (now - sg_heldAt) * 1000, why,
          skeleton ? [NSString stringWithFormat:@", skeleton shown %.0f ms", (now - sg_skeletonAt) * 1000] : @"");
    NSTimeInterval fade = SGRReduceMotion() ? 0 : skeleton ? 0.2 : 0.12;
    [UIView animateWithDuration:fade delay:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        list.alpha = 1;
        skeleton.alpha = 0;
    } completion:^(BOOL finished) {
        [skeleton removeFromSuperview];
    }];
}

// Comes in now, or once the skeleton has been up kSkeletonAtLeast.
static void revealWhenAllowed(NSString *why) {
    if (!sg_skeleton) {
        reveal(why);
        return;
    }
    CFTimeInterval wait = sg_skeletonAt + kSkeletonAtLeast - CACurrentMediaTime();
    if (wait <= 0) {
        reveal(why);
        return;
    }
    static NSUInteger scheduledFor = NSUIntegerMax;
    if (scheduledFor == sg_holdTurn) return;
    scheduledFor = sg_holdTurn;
    NSUInteger turn = sg_holdTurn;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (sg_held && sg_holdTurn == turn) reveal(why);
    });
}

static UIView *bar(CGRect frame, UIColor *color) {
    UIView *view = [[UIView alloc] initWithFrame:frame];
    view.backgroundColor = color;
    view.layer.cornerRadius = MIN(SGRRadiusThumb, frame.size.height / 2);
    view.layer.cornerCurve = kCACornerCurveContinuous;
    return view;
}

// The rows the held list would show, in its own geometry: the height most of the cells it holds have (the whole
// library's, out of sight; the sort row above them is one cell of another height), else Spotify's 80pt. A list of
// cards (the grid) gets none: the rows would not be its shape.
static void showSkeleton(void) {
    UICollectionView *list = sg_held;
    if (!list.window || sg_skeleton) return;
    CGFloat rowHeight = 80;
    NSCountedSet<NSNumber *> *heights = [NSCountedSet set];
    NSUInteger wide = 0;
    for (UICollectionViewCell *cell in list.visibleCells) {
        [heights addObject:@(round(cell.bounds.size.height))];
        if (cell.bounds.size.width >= list.bounds.size.width * 0.8) wide++;
    }
    NSNumber *most = nil;
    for (NSNumber *height in heights) if (!most || [heights countForObject:height] > [heights countForObject:most]) most = height;
    if (most) {
        rowHeight = most.doubleValue;
        if (rowHeight < 70 || rowHeight > 90 || wide * 2 < list.visibleCells.count) {
            SGLog(@"redesign library: no skeleton for cells mostly %.0f tall, %lu of %lu full width", rowHeight,
                  (unsigned long)wide, (unsigned long)list.visibleCells.count);
            return;
        }
    }
    UIView *host = list.superview;
    if (!host) return;
    CGFloat top = CGRectGetMinY(list.frame) - list.contentOffset.y;
    CGRect frame = CGRectMake(CGRectGetMinX(list.frame), top, list.bounds.size.width, MAX(0, CGRectGetMaxY(list.frame) - top));
    UIView *skeleton = [[UIView alloc] initWithFrame:frame];
    skeleton.userInteractionEnabled = NO;
    skeleton.isAccessibilityElement = YES;
    skeleton.accessibilityLabel = @"Loading";
    skeleton.accessibilityTraits = UIAccessibilityTraitStaticText;
    UIColor *fill = [UIColor colorWithWhite:1 alpha:0.08];
    CGFloat width = frame.size.width, text = kThumbLeading + kThumb + kTextGap;
    NSUInteger rows = (NSUInteger)ceil(frame.size.height / rowHeight);
    for (NSUInteger i = 0; i < rows; i++) {
        CGFloat y = i * rowHeight, inset = (rowHeight - kThumb) / 2;
        [skeleton addSubview:bar(CGRectMake(kThumbLeading, y + inset, kThumb, kThumb), fill)];
        // Two lengths in turn, so the rows don't read as one block.
        CGFloat title = (width - text - kThumbLeading) * (i % 2 ? 0.55 : 0.72);
        [skeleton addSubview:bar(CGRectMake(text, y + rowHeight / 2 - 14, title, 12), fill)];
        [skeleton addSubview:bar(CGRectMake(text, y + rowHeight / 2 + 4, title * 0.55, 10), fill)];
    }
    [host insertSubview:skeleton aboveSubview:list];
    sg_skeleton = skeleton;
    sg_skeletonAt = CACurrentMediaTime();
    skeleton.alpha = 0;
    BOOL still = SGRReduceMotion();
    [UIView animateWithDuration:still ? 0 : 0.15 animations:^{ skeleton.alpha = 1; }];
    // A slow pulse, the platform's own placeholder motion; none with Reduce Motion.
    if (!still) {
        CABasicAnimation *pulse = [CABasicAnimation animationWithKeyPath:@"opacity"];
        pulse.fromValue = @1;
        pulse.toValue = @0.5;
        pulse.duration = 0.8;
        pulse.autoreverses = YES;
        pulse.repeatCount = HUGE_VALF;
        pulse.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        for (UIView *part in skeleton.subviews) [part.layer addAnimation:pulse forKey:@"pulse"];
    }
    SGLog(@"redesign library: %@ skeleton, rows of %.0f", sg_tappedURI, rowHeight);
}

static void hold(UICollectionView *list) {
    if (sg_held) reveal(@"another list held");
    sg_holdTurn++;
    NSUInteger turn = sg_holdTurn;
    sg_tappedAt = -1;
    sg_held = list;
    sg_heldAt = CACurrentMediaTime();
    sg_firstCount = -1;
    list.alpha = 0;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kSkeletonAfter * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (sg_held && sg_holdTurn == turn) showSkeleton();
    });
    // Also where the list came already filtered, or the filter keeps every item: the count never moves.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kSafetyNet * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (sg_held && sg_holdTurn == turn) reveal([NSString stringWithFormat:@"by the safety net, the set never changed from %ld", (long)sg_firstCount]);
    });
}

%hook UICollectionView
- (void)didMoveToWindow {
    %orig;
    if (!self.window || sg_tappedAt < 0 || ![self.accessibilityIdentifier isEqualToString:SGRLibraryListIdentifier]) return;
    if (CACurrentMediaTime() - sg_tappedAt > kTapToList) {
        sg_tappedAt = -1;
        return;
    }
    // Playlists by You lands on Spotify's Library tab: a list already there comes back into the window holding a set,
    // which no reload may follow. Only a new list, empty when it appears, is held (each open in the log was one).
    NSInteger items = itemsIn(self);
    if (items > 0) {
        SGLog(@"redesign library: %@ list came back with %ld items, not held", sg_tappedURI, (long)items);
        sg_tappedAt = -1;
        return;
    }
    hold(self);
}
// Every way the set arrives (reloadData, batch updates, a snapshot) lands in a layout pass.
- (void)layoutSubviews {
    %orig;
    if (self != sg_held) return;
    NSInteger items = itemsIn(self);
    // The first set is the first with anything in it (the list starts empty); after it, a filter that leaves nothing
    // is a change like any other.
    if (sg_firstCount < 0) {
        if (items > 0) sg_firstCount = items;
        return;
    }
    if (items != sg_firstCount) revealWhenAllowed([NSString stringWithFormat:@"the set went %ld -> %ld", (long)sg_firstCount, (long)items]);
}
- (void)willMoveToWindow:(UIWindow *)window {
    if (!window && self == sg_held) reveal(@"the list left the screen");
    %orig;
}
%end

%ctor {
    if (!SGRedesignedUI()) return;
    %init;
}
